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
      if (version == 1) {
        _transaction(() {
          _db.execute('ALTER TABLE photos ADD COLUMN synced_size INTEGER');
          _db.execute(
            'ALTER TABLE photos ADD COLUMN synced_modified_ms INTEGER',
          );
          _db.userVersion = _schemaVersion;
        });
      } else if (version == 0) {
        _transaction(() {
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
          _db.userVersion = _schemaVersion;
        });
      }
    } catch (_) {
      _db.close();
      rethrow;
    }
  }

  static const _schemaVersion = 2;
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
  void observe(Iterable<CatalogPhoto> photos) {
    final now = _now().millisecondsSinceEpoch;
    _transaction(() {
      final statement = _db.prepare('''$_upsert
        WHERE photos.size_bytes != excluded.size_bytes OR photos.modified_ms != excluded.modified_ms
      ''');
      try {
        for (final photo in photos) {
          statement.execute(_values(photo, now, remote: false));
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
