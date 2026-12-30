import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/photo_catalog.dart';
import 'package:open_photo_frame/infrastructure/database/photo_dao.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  final discovered = DateTime.utc(2026, 12, 1);
  final modified = DateTime.utc(2021, 1, 1, 12, 13, 14, 123);
  const key = "Über uns/O'Neill.jpg";
  CatalogPhoto photo(
    String source, {
    int bytes = 100,
    String name = key,
    DateTime? date,
  }) => CatalogPhoto(
    source: source,
    key: name,
    sizeBytes: bytes,
    modifiedAt: date ?? modified,
    remoteModifiedAt: modified,
    remoteSize: 100,
    etag: 'etag',
  );

  Map<String, DateTime> observations(PhotoDao dao, String source) => {
    for (final name in [
      key,
      '1',
      '2',
      '3',
      '4',
      'a',
      'b',
      'c',
      'watcher',
      'pending',
      'new',
      'discarded',
    ])
      if (dao.firstSeenAt(source, name) case final stamp?) name: stamp,
  };

  test('builds the bundled SQLite source rather than a host binary', () {
    expect(sqlite3.version.libVersion, '3.55.0');
  });

  test('a key belongs to a source; removal never affects another source', () {
    final dao = PhotoDao(sqlite3.openInMemory());
    addTearDown(dao.close);
    dao.observe([photo('manual'), photo('webdav', bytes: 42)]);
    expect(dao.find('webdav', key)!.sizeBytes, 42);
    expect(dao.find('manual', key)!.etag, isNull);
    dao.remove('webdav', key);
    expect(dao.find('webdav', key), isNull);
    expect(dao.firstSeenAt('webdav', key), isNull);
    expect(dao.find('manual', key)!.sizeBytes, 100);
  });

  test(
    'first discovery and sync information survive rescans and restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('opf-catalog-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/photos.sqlite';
      final initial = PhotoDao(sqlite3.open(path), now: () => discovered);
      initial.observe([photo('source')]);
      initial.close();
      final reopened = PhotoDao(
        sqlite3.open(path),
        now: () => discovered.add(const Duration(days: 3)),
      );
      addTearDown(reopened.close);
      reopened.synced(photo('source'));
      reopened.observe([photo('source', bytes: 123)]);
      final stored = reopened.find('source', key)!;
      expect(stored.sizeBytes, 123);
      expect(stored.modifiedAt, modified);
      expect(stored.remoteSize, 100);
      expect(stored.remoteModifiedAt, modified);
      expect(stored.etag, 'etag');
      expect(reopened.firstSeenAt('source', key), discovered);
      reopened.synced(
        CatalogPhoto(
          source: 'source',
          key: key,
          sizeBytes: 123,
          modifiedAt: modified,
        ),
      );
      expect(reopened.find('source', key)!.etag, isNull);
      expect(reopened.firstSeenAt('source', key), discovered);
    },
  );

  test('an interrupted observation does not commit a partial batch', () {
    final dao = PhotoDao(sqlite3.openInMemory());
    addTearDown(dao.close);
    Iterable<CatalogPhoto> interrupted() sync* {
      yield photo('first');
      throw StateError('interrupted');
    }

    expect(() => dao.observe(interrupted()), throwsStateError);
    expect(dao.find('first', key), isNull);
    dao.observe([photo('second')]);
    expect(dao.find('second', key), isNotNull);
  });

  test(
    'collection initialization is atomic and first seen survives replacement',
    () {
      final dao = PhotoDao(sqlite3.openInMemory(), now: () => discovered);
      addTearDown(dao.close);
      final older = DateTime.utc(2017);
      final archive = [photo('s'), photo('s', name: 'b', date: older)];
      expect(
        () => dao.observeCollection('s', [
          ...archive,
          photo('other'),
        ], webDav: false),
        throwsArgumentError,
      );
      expect(observations(dao, 's'), isEmpty);
      dao.observeCollection('s', archive, webDav: false);
      dao.observeCollection('s', [
        photo('s', date: older),
        archive.last,
        photo('s', name: 'c'),
      ], webDav: false);
      expect(dao.find('s', key)!.modifiedAt, older);
      expect(observations(dao, 's'), {
        key: modified,
        'b': older,
        'c': discovered,
      });
    },
  );

  test(
    'empty collections and migrated WebDAV caches persist across restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('opf-empty-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/photos.sqlite';
      final initial = PhotoDao(sqlite3.open(path), now: () => discovered);
      initial.observeCollection('local', [], webDav: false);
      initial.observeCollection('remote', [], webDav: true);
      initial.beginWebDavImport('remote', []);
      initial.observeCollection('cache', [photo('cache')], webDav: true);
      initial.close();
      final dao = PhotoDao(sqlite3.open(path), now: () => discovered);
      addTearDown(dao.close);
      dao.observeCollection('local', [photo('local')], webDav: false);
      expect(dao.firstSeenAt('local', key), discovered);
      expect(dao.firstSeenAt('cache', key), modified);
      for (final source in ['remote', 'cache']) {
        dao.beginWebDavImport(source, ['added']);
        dao.synced(photo(source, name: 'added'));
        expect(dao.firstSeenAt(source, 'added'), discovered);
      }
    },
  );

  test(
    'only outstanding initial WebDAV keys are backdated after interruption',
    () async {
      final dir = await Directory.systemTemp.createTemp('opf-remote-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/photos.sqlite';
      final initial = PhotoDao(sqlite3.open(path), now: () => discovered);
      initial.observeCollection('s', [], webDav: true);
      Iterable<String> interrupted() sync* {
        yield 'discarded';
        throw StateError('interrupted');
      }

      expect(
        () => initial.beginWebDavImport('s', interrupted()),
        throwsStateError,
      );
      initial.beginWebDavImport('s', [key, 'pending', 'watcher', 'pending']);
      expect(observations(initial, 's'), isEmpty);
      initial.synced(photo('s'));
      initial.close();
      final dao = PhotoDao(sqlite3.open(path), now: () => discovered);
      addTearDown(dao.close);
      dao.beginWebDavImport('s', [key, 'pending', 'watcher', 'new']);
      dao.observeCollection('s', [
        photo('s'),
        photo('s', name: 'watcher'),
      ], webDav: true);
      dao.synced(photo('s', name: 'watcher', date: discovered));
      dao.synced(photo('s', name: 'pending'));
      dao.synced(photo('s', name: 'new'));
      dao.synced(photo('s', name: 'discarded'));
      expect(observations(dao, 's'), {
        key: modified,
        'watcher': modified,
        'pending': modified,
        'new': discovered,
        'discarded': discovered,
      });
      expect(dao.find('s', 'watcher')!.syncedModifiedAt, discovered);
      dao.remove('s', 'watcher');
      dao.synced(photo('s', name: 'watcher'));
      expect(dao.firstSeenAt('s', 'watcher'), discovered);
    },
  );

  test('prune pending keys only against their originating collection', () {
    final dao = PhotoDao(sqlite3.openInMemory(), now: () => discovered);
    addTearDown(dao.close);
    dao.observeCollection('cache', [], webDav: true, unavailable: {key});
    dao.beginWebDavImport('cache', []);
    dao.observeCollection('cache', [photo('cache')], webDav: true);
    expect(dao.firstSeenAt('cache', key), modified);
    dao.beginWebDavImport('remote', [key]);
    dao.observeCollection('remote', [], webDav: true);
    dao.synced(photo('remote'));
    expect(dao.firstSeenAt('remote', key), modified);
    dao.observeCollection('removed', [], webDav: true, unavailable: {key});
    dao.observeCollection('removed', [], webDav: true);
    dao.observeCollection('removed', [photo('removed')], webDav: true);
    expect(dao.firstSeenAt('removed', key), discovered);
  });

  test('later complete listings retire only abandoned pending keys', () {
    final dao = PhotoDao(sqlite3.openInMemory(), now: () => discovered);
    addTearDown(dao.close);
    dao.beginWebDavImport('s', ['a', 'b']);
    dao.beginWebDavImport('s', ['a']);
    dao.beginWebDavImport('s', ['a', 'b']);
    dao.synced(photo('s', name: 'b'));
    dao.synced(photo('s', name: 'a'));
    expect(observations(dao, 's'), {'a': modified, 'b': discovered});
    Iterable<String> unused() sync* {
      throw StateError('should not iterate after initial import');
    }

    dao.beginWebDavImport('s', unused());
  });

  test('upgrading a v1 catalog retains existing discovery dates', () {
    final db = sqlite3.openInMemory();
    db.execute('''CREATE TABLE photos (source TEXT, source_key TEXT,
        size_bytes INTEGER, modified_ms INTEGER, first_seen_ms INTEGER,
        remote_modified_ms INTEGER, remote_size INTEGER, etag TEXT,
        PRIMARY KEY (source, source_key)) WITHOUT ROWID''');
    db.userVersion = 1;
    db.execute("INSERT INTO photos VALUES ('s','p.jpg',3,4,5,NULL,NULL,NULL)");
    final dao = PhotoDao(db);
    addTearDown(dao.close);
    expect(db.userVersion, 4);
    expect(dao.firstSeenAt('s', 'p.jpg')!.millisecondsSinceEpoch, 5);
    expect(dao.find('s', 'p.jpg')!.syncedSize, isNull);
    dao.synced(photo('s'));
    dao.observe([photo('s', bytes: 42)]);
    expect(dao.find('s', key)!.syncedSize, 100);
    expect(dao.find('s', key)!.sizeBytes, 42);
  });

  for (final version in [1, 2]) {
    test(
      'v$version preserves even identical first-seen times across upgrade and reopen',
      () async {
        final dir = await Directory.systemTemp.createTemp('opf-legacy-');
        addTearDown(() => dir.delete(recursive: true));
        final path = '${dir.path}/photos.sqlite';
        final db = sqlite3.open(path)..userVersion = version;
        db.execute('''
        CREATE TABLE photos (source TEXT, source_key TEXT,
          size_bytes INTEGER, modified_ms INTEGER, first_seen_ms INTEGER,
          remote_modified_ms INTEGER, remote_size INTEGER, etag TEXT,
          PRIMARY KEY (source, source_key)) WITHOUT ROWID;
        INSERT INTO photos VALUES
          ('a','1',3,20,10,7,9,'etag'), ('a','2',3,21,10,NULL,NULL,NULL),
          ('a','3',3,1,15,NULL,NULL,NULL), ('a','4',3,2,15,NULL,NULL,NULL),
          ('b','1',3,1,10,NULL,NULL,NULL), ('b','2',3,2,12,NULL,NULL,NULL),
          ('b','3',3,3,12,NULL,NULL,NULL),
          ('c','1',3,4,50,NULL,NULL,NULL), ('c','2',3,5,50,NULL,NULL,NULL);
      ''');
        if (version == 2) {
          db.execute('''
          ALTER TABLE photos ADD COLUMN synced_size INTEGER;
          ALTER TABLE photos ADD COLUMN synced_modified_ms INTEGER;
          UPDATE photos SET synced_size = 6, synced_modified_ms = 8;
        ''');
        }
        final dao = PhotoDao(db, now: () => discovered);
        expect(db.userVersion, 4);
        final stored = dao.find('a', '1')!;
        expect(stored.etag, 'etag');
        expect(stored.remoteSize, 9);
        expect(stored.remoteModifiedAt!.millisecondsSinceEpoch, 7);
        expect(stored.syncedSize, version == 2 ? 6 : null);
        expect(
          stored.syncedModifiedAt?.millisecondsSinceEpoch,
          version == 2 ? 8 : null,
        );
        dao.observeCollection('b', [photo('b')], webDav: false);
        expect(dao.firstSeenAt('b', key), discovered);
        dao.close();
        final reopened = PhotoDao(sqlite3.open(path));
        addTearDown(reopened.close);
        Map<String, int> times(String source) => observations(
          reopened,
          source,
        ).map((key, date) => MapEntry(key, date.millisecondsSinceEpoch));
        expect(times('a'), {'1': 10, '2': 10, '3': 15, '4': 15});
        expect(times('b'), {
          '1': 10,
          '2': 12,
          '3': 12,
          key: discovered.millisecondsSinceEpoch,
        });
        expect(times('c'), {'1': 50, '2': 50});
      },
    );
  }

  test('v3 adds one nullable position per source without reinitializing', () {
    final db = sqlite3.openInMemory()..userVersion = 3;
    db.execute('''
      CREATE TABLE initialized_sources (source TEXT PRIMARY KEY) WITHOUT ROWID;
      INSERT INTO initialized_sources VALUES ('a'), ('b');
    ''');
    final dao = PhotoDao(db);
    addTearDown(dao.close);
    expect(db.userVersion, 4);
    expect(dao.lastSortedKey('a'), isNull);
    dao.saveLastSortedKey('a', 'folder/first.jpg');
    dao.saveLastSortedKey('b', '42');
    dao.saveLastSortedKey('a', "folder/O'Neill.jpg");
    expect(dao.lastSortedKey('a'), "folder/O'Neill.jpg");
    expect(dao.lastSortedKey('b'), '42');
    dao.saveLastSortedKey('unknown', 'ignored');
    expect(dao.lastSortedKey('unknown'), isNull);
    expect(db.select('SELECT * FROM initialized_sources'), hasLength(2));
  });

  test('a newer schema is not silently downgraded', () {
    final db = sqlite3.openInMemory()..userVersion = 5;
    expect(() => PhotoDao(db), throwsUnsupportedError);
  });
}
