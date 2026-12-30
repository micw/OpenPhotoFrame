import 'package:sqlite3/sqlite3.dart';

import '../../domain/interfaces/photo_catalog.dart';

/// Owns [Database] from construction, including if initialization fails.
class PhotoDao implements PhotoCatalog {
  PhotoDao(this._db, {DateTime Function()? now}) : _now = now ?? DateTime.now {
    try {
      final version = _db.userVersion;
      if (version > _schemaVersion) {
        throw UnsupportedError('Unsupported photo catalog version: $version');
      }
      if (version < _schemaVersion) {
        _transaction(() {
          if (version == 1) {
            _db.execute('ALTER TABLE photos ADD COLUMN synced_size INTEGER');
            _db.execute(
              'ALTER TABLE photos ADD COLUMN synced_modified_ms INTEGER',
            );
          } else if (version == 0) {
            _db.execute('''
              CREATE TABLE photos (
                source TEXT NOT NULL,
                source_key TEXT NOT NULL,
                size_bytes INTEGER NOT NULL,
                modified_ms INTEGER NOT NULL,
                first_seen_ms INTEGER NOT NULL,
                remote_modified_ms INTEGER,
                remote_size INTEGER,
                etag TEXT,
                synced_size INTEGER,
                synced_modified_ms INTEGER,
                PRIMARY KEY (source, source_key)
              ) WITHOUT ROWID
            ''');
          }
          if (version < 3) _initializeCollections();
          _db.execute('ALTER TABLE initialized_sources ADD COLUMN last_sorted_key TEXT');
          _db.userVersion = _schemaVersion;
        });
      }
    } catch (_) {
      _db.close();
      rethrow;
    }
  }

  static const _schemaVersion = 4;

  void _initializeCollections() {
    _db.execute('''
      CREATE TABLE initialized_sources (source TEXT PRIMARY KEY) WITHOUT ROWID;
      INSERT INTO initialized_sources SELECT DISTINCT source FROM photos;
      CREATE TABLE pending_initial_import (
        source TEXT NOT NULL, source_key TEXT NOT NULL, remote INTEGER NOT NULL,
        PRIMARY KEY (source, source_key)
      ) WITHOUT ROWID;
    ''');

    // Whichever inserts first (sync or the file watcher) consumes the key in
    // the same statement. Rescans and replacements never fire this trigger.
    _db.execute('''
      CREATE TRIGGER initial_photo AFTER INSERT ON photos
      WHEN EXISTS (SELECT 1 FROM pending_initial_import
                   WHERE source = NEW.source AND source_key = NEW.source_key)
      BEGIN
        UPDATE photos SET first_seen_ms = NEW.modified_ms
        WHERE source = NEW.source AND source_key = NEW.source_key;
        DELETE FROM pending_initial_import
        WHERE source = NEW.source AND source_key = NEW.source_key;
      END
    ''');
  }

  final Database _db;
  final DateTime Function() _now;

  void _transaction(void Function() operation) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      operation();
      _db.execute('COMMIT');
    } catch (_) {
      if (!_db.autocommit) _db.execute('ROLLBACK');
      rethrow;
    }
  }

  static DateTime _date(int value) =>
      DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);

  @override
  CatalogPhoto? find(String source, String key) {
    final rows = _db.select(
      'SELECT * FROM photos WHERE source = ? AND source_key = ?',
      [source, key],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final remote = row['remote_modified_ms'] as int?;
    final synced = row['synced_modified_ms'] as int?;
    return CatalogPhoto(
      source: source,
      key: key,
      sizeBytes: row['size_bytes'] as int,
      modifiedAt: _date(row['modified_ms'] as int),
      remoteModifiedAt: remote == null ? null : _date(remote),
      remoteSize: row['remote_size'] as int?,
      etag: row['etag'] as String?,
      syncedSize: row['synced_size'] as int?,
      syncedModifiedAt: synced == null ? null : _date(synced),
    );
  }

  @override
  DateTime? firstSeenAt(String source, String key) {
    final rows = _db.select(
      'SELECT first_seen_ms FROM photos WHERE source = ? AND source_key = ?',
      [source, key],
    );
    return rows.isEmpty ? null : _date(rows.single['first_seen_ms'] as int);
  }

  @override
  Map<String, DateTime> firstSeenForSource(String source) {
    final rows = _db.select(
      'SELECT source_key, first_seen_ms FROM photos WHERE source = ?',
      [source],
    );
    return {
      for (final row in rows)
        row['source_key'] as String: _date(row['first_seen_ms'] as int),
    };
  }

  @override
  String? lastSortedKey(String source) {
    final rows = _db.select(
      'SELECT last_sorted_key FROM initialized_sources WHERE source = ?',
      [source],
    );
    return rows.isEmpty ? null : rows.single['last_sorted_key'] as String?;
  }

  @override
  void saveLastSortedKey(String source, String key) {
    // Playback must never initialize an unscanned source.
    _db.execute(
      'UPDATE initialized_sources SET last_sorted_key = ?1 '
      'WHERE source = ?2 AND last_sorted_key IS NOT ?1',
      [key, source],
    );
  }

  bool _initialize(String source) => _db
      .select(
        '''INSERT INTO initialized_sources (source) VALUES (?)
       ON CONFLICT DO NOTHING RETURNING source''',
        [source],
      )
      .isNotEmpty;

  @override
  void beginWebDavImport(String source, Iterable<String> keys) {
    _transaction(() {
      if (!_initialize(source)) {
        _discardMissingKeys(source, keys, remote: true);
        return;
      }
      final insert = _db.prepare('''
        INSERT INTO pending_initial_import VALUES (?, ?, 1) ON CONFLICT DO NOTHING
      ''');
      try {
        for (final key in keys) {
          insert.execute([source, key]);
        }
      } finally {
        insert.close();
      }
      // Individual observations before initialization already have a date.
      _db.execute(
        '''
        DELETE FROM pending_initial_import WHERE source = ?1
        AND source_key IN (SELECT source_key FROM photos WHERE source = ?1)
      ''',
        [source],
      );
    });
  }

  // Once a key disappears from a complete listing, a later file at that
  // path is a new discovery, even if the original was never downloaded.
  void _discardMissingKeys(
    String source,
    Iterable<String> keys, {
    required bool remote,
  }) {
    final pending = _db.select(
      'SELECT source_key FROM pending_initial_import WHERE source = ? AND remote = ?',
      [source, remote ? 1 : 0],
    );
    if (pending.isEmpty) return;
    final missing = pending.map((row) => row['source_key'] as String).toSet()
      ..removeAll(keys);
    if (missing.isEmpty) return;
    final delete = _db.prepare(
      'DELETE FROM pending_initial_import WHERE source = ? AND source_key = ?',
    );
    try {
      for (final key in missing) {
        delete.execute([source, key]);
      }
    } finally {
      delete.close();
    }
  }

  static const _upsert = '''
    INSERT INTO photos (source, source_key, size_bytes, modified_ms, first_seen_ms,
                        remote_modified_ms, remote_size, etag, synced_size, synced_modified_ms)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(source, source_key) DO UPDATE SET
      size_bytes = excluded.size_bytes, modified_ms = excluded.modified_ms
  ''';

  List<Object?> _values(CatalogPhoto photo, int now, {required bool remote}) =>
      [
        photo.source,
        photo.key,
        photo.sizeBytes,
        photo.modifiedAt.millisecondsSinceEpoch,
        now,
        if (remote) ...[
          photo.remoteModifiedAt?.millisecondsSinceEpoch,
          photo.remoteSize,
          photo.etag,
          photo.sizeBytes,
          photo.modifiedAt.millisecondsSinceEpoch,
        ] else ...[
          null,
          null,
          null,
          null,
          null,
        ],
      ];

  @override
  void observe(Iterable<CatalogPhoto> photos) => _observe(photos);

  @override
  void observeCollection(
    String source,
    Iterable<CatalogPhoto> photos, {
    required bool webDav,
    Set<String> unavailable = const {},
  }) => _observe(
    photos,
    source: source,
    webDav: webDav,
    unavailable: unavailable,
  );

  void _observe(
    Iterable<CatalogPhoto> photos, {
    String? source,
    bool webDav = false,
    Set<String> unavailable = const {},
  }) {
    final now = _now().millisecondsSinceEpoch;
    _transaction(() {
      final batch = photos.toList(growable: false);
      if (source != null && webDav && batch.isEmpty && unavailable.isEmpty) {
        _discardMissingKeys(source, const [], remote: false);
        return;
      }
      final initial = source != null && _initialize(source);
      if (source != null && initial && unavailable.isNotEmpty) {
        final pending = _db.prepare(
          'INSERT INTO pending_initial_import VALUES (?, ?, 0)',
        );
        try {
          for (final key in unavailable) {
            pending.execute([source, key]);
          }
        } finally {
          pending.close();
        }
      } else if (source != null && !initial) {
        _discardMissingKeys(
          source,
          batch.map((p) => p.key).followedBy(unavailable),
          remote: false,
        );
      }
      if (batch.isEmpty) return;
      final statement = _db.prepare('''$_upsert
        WHERE photos.size_bytes != excluded.size_bytes OR photos.modified_ms != excluded.modified_ms
      ''');
      try {
        for (final photo in batch) {
          if (source != null && photo.source != source) {
            throw ArgumentError('Photo does not belong to collection');
          }
          final seen = initial ? photo.modifiedAt.millisecondsSinceEpoch : now;
          statement.execute(_values(photo, seen, remote: false));
        }
      } finally {
        statement.close();
      }
    });
  }

  @override
  void synced(CatalogPhoto photo) {
    _db.execute('''$_upsert,
        remote_modified_ms = excluded.remote_modified_ms,
        remote_size = excluded.remote_size, etag = excluded.etag,
        synced_size = excluded.synced_size, synced_modified_ms = excluded.synced_modified_ms
      ''', _values(photo, _now().millisecondsSinceEpoch, remote: true));
  }

  @override
  void remove(String source, String key) {
    _db.execute('DELETE FROM photos WHERE source = ? AND source_key = ?', [
      source,
      key,
    ]);
  }

  @override
  void close() => _db.close();
}
