import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/photo_catalog.dart';
import 'package:open_photo_frame/infrastructure/database/photo_dao.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  final discovered = DateTime.utc(2026, 12, 1);
  final modified = DateTime.utc(2021, 1, 1, 12, 13, 14, 123);
  const key = "Über uns/O'Neill.jpg";
  CatalogPhoto photo(String source, {int bytes = 100}) => CatalogPhoto(
    source: source,
    key: key,
    sizeBytes: bytes,
    modifiedAt: modified,
    remoteModifiedAt: modified,
    remoteSize: 100,
    etag: 'etag',
  );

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
    expect(db.userVersion, 2);
    expect(dao.firstSeenAt('s', 'p.jpg')!.millisecondsSinceEpoch, 5);
    expect(dao.find('s', 'p.jpg')!.syncedSize, isNull);
    dao.synced(photo('s'));
    dao.observe([photo('s', bytes: 42)]);
    expect(dao.find('s', key)!.syncedSize, 100);
    expect(dao.find('s', key)!.sizeBytes, 42);
  });

  test('a newer schema is not silently downgraded', () {
    final db = sqlite3.openInMemory()..userVersion = 3;
    expect(() => PhotoDao(db), throwsUnsupportedError);
  });
}
