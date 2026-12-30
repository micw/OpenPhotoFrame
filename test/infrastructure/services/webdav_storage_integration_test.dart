import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/metadata_provider.dart';
import 'package:open_photo_frame/infrastructure/database/photo_dao.dart';
import 'package:open_photo_frame/infrastructure/repositories/hybrid_photo_repository.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/local_storage_provider.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/infrastructure/services/storage_migration.dart';
import 'package:open_photo_frame/infrastructure/services/webdav_remote_client.dart';
import 'package:open_photo_frame/infrastructure/services/webdav_source_config.dart';
import 'package:open_photo_frame/infrastructure/services/webdav_sync_service.dart';
import 'package:open_photo_frame/infrastructure/strategies/weighted_freshness_strategy.dart';
import 'package:sqlite3/sqlite3.dart';

import 'webdav_sync_service_test.dart' show FakeWebDavRemoteClient;

class _Metadata extends Fake implements MetadataProvider {}

void main() {
  late Directory root, manual;
  late LocalStorageProvider storage;
  late JsonConfigService config;
  late PhotoDao dao;
  late HybridPhotoRepository repository;
  late PhotoService player;
  late FakeWebDavRemoteClient remote;
  late List<WebDavRemoteEntry> listing;
  late Map<String, List<int>> bytes;
  final time = DateTime.utc(2026, 1, 1);
  final discovered = DateTime.utc(2026, 12, 30);

  void select(String token) {
    config.activeSourceType = 'nextcloud_link';
    config.setSourceConfig(
      'nextcloud_link',
      WebDavSourceConfig(url: 'https://host/s/$token').toMap(),
    );
  }

  WebDavRemoteEntry version(String tag) => WebDavRemoteEntry(
    path: '/p.jpg',
    name: 'p.jpg',
    isDirectory: false,
    modifiedAt: time,
    sizeBytes: 3,
    etag: tag,
  );

  Future<void> upgrade() async {
    await StorageMigration(
      storage,
      stateDirectory: Directory('${root.path}/state'),
    ).run();
  }

  WebDavSyncService session() {
    final revision = config.syncRevision;
    return WebDavSyncService.fromConfig(
      WebDavSourceConfig.fromMap(config.getSourceConfig('nextcloud_link')),
      storage,
      catalog: dao,
      // Synthetic byte sequences; production decoding is tested separately.
      validateDownload: (_) async {},
      sourceKey: storage.sourceKey,
      isCurrent: () => config.syncRevision == revision && !storage.isReadOnly,
      clientFactory:
          ({
            required String webDavUrl,
            required String user,
            required String password,
            bool allowInvalidCertificate = false,
          }) => remote,
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('opf-webdav-integration-');
    manual = await Directory('${root.path}/photos').create();
    config = JsonConfigService(
      defaultConfigLoader: () async => '{}',
      documentsDirectoryProvider: () async => root,
    );
    await config.load();
    storage = LocalStorageProvider(
      configProvider: config,
      manualDirectory: manual,
    );
    dao = PhotoDao(sqlite3.openInMemory(), now: () => discovered);
    repository = HybridPhotoRepository(
      storageProvider: storage,
      metadataProvider: _Metadata(),
      configProvider: config,
      catalog: dao,
      sourceKey: () => storage.sourceKey,
    );
    player = PhotoService(
      repository: repository,
      storageProvider: storage,
      syncProviderFactory: session,
      playlistStrategy: WeightedFreshnessStrategy(),
      configProvider: config,
    );
    bytes = {
      '/p.jpg': [1, 2, 3],
    };
    listing = [version('a')];
    remote = FakeWebDavRemoteClient(
      directories: {'/': listing},
      fileContents: bytes,
    );
  });

  tearDown(() async {
    player.dispose();
    storage.dispose();
    config.dispose();
    dao.close();
    await root.delete(recursive: true);
  });

  test(
    'initial remote collection keeps file dates, later old uploads are new',
    () async {
      select('a');
      await upgrade();
      await repository.initialize();
      expect(repository.photos, isEmpty);
      remote.failedDirectory = '/';
      await expectLater(
        player.triggerSync(),
        throwsA(isA<WebDavSyncException>()),
      );
      remote.failedDirectory = null;
      await player.triggerSync();
      final key = storage.sourceKey;
      expect(dao.firstSeenAt(key, 'p.jpg'), time);
      listing.add(
        WebDavRemoteEntry(
          path: '/old.jpg',
          name: 'old.jpg',
          isDirectory: false,
          modifiedAt: DateTime.utc(2010),
          sizeBytes: 3,
        ),
      );
      bytes['/old.jpg'] = [1, 2, 3];
      await player.triggerSync();
      expect(dao.firstSeenAt(key, 'old.jpg'), discovered);
      expect(dao.firstSeenAt(key, 'p.jpg'), time);
      final photos = repository.photos;
      final late = photos.singleWhere((p) => p.file.path.endsWith('/old.jpg'));
      final initial = photos.singleWhere((p) => p.file.path.endsWith('/p.jpg'));
      expect(late.date.toUtc(), DateTime.utc(2010));
      expect(late.firstSeen, discovered);
      expect(initial.firstSeen, time);
      WeightedFreshnessStrategy(now: () => discovered).nextPhoto(photos);
      expect(late.weight, 51);
      expect(initial.weight, closeTo(1 + 50 / 364, 1e-9));
    },
  );

  test('an empty successful WebDAV listing completes initialization', () async {
    select('a');
    await upgrade();
    listing.clear();
    await player.triggerSync();
    listing.add(version('later'));
    await player.triggerSync();
    expect(dao.firstSeenAt(storage.sourceKey, 'p.jpg'), discovered);
  });

  test(
    'an offline migrated collection is seeded before the first sync',
    () async {
      select('a');
      final local = await File(
        '${manual.path}/local.jpg',
      ).writeAsString('image');
      await local.setLastModified(time);
      final older = DateTime.utc(2010);
      final nested = File('${manual.path}/archive/old.jpg');
      await nested.parent.create();
      await nested.writeAsString('old');
      await nested.setLastModified(older);
      await upgrade();
      await repository.initialize();
      expect(dao.firstSeenAt(storage.sourceKey, 'archive/old.jpg'), older);
      expect(dao.firstSeenAt(storage.sourceKey, 'local.jpg'), time);
      expect(remote.readDirCalls, isEmpty);
      config.deleteOrphanedFiles = false;
      await player.triggerSync();
      expect(dao.firstSeenAt(storage.sourceKey, 'local.jpg'), time);
      expect(dao.firstSeenAt(storage.sourceKey, 'p.jpg'), discovered);
    },
  );

  test(
    'a partial offline move cannot consume the initial collection',
    () async {
      select('a');
      final directory = await storage.getPhotoDirectory();
      final file = await File(
        '${directory.path}/partial.jpg',
      ).writeAsString('old');
      await file.setLastModified(time);
      storage.suspendSync();
      await repository.initialize();
      expect(repository.photos.single.file.path, file.path);
      expect(dao.firstSeenAt(storage.sourceKey, 'partial.jpg'), isNull);
    },
  );

  test('later WebDAV selection cannot clean the manual folder', () async {
    final original = await File('${manual.path}/p.jpg').writeAsString('mine');
    await upgrade();
    select('a');
    await upgrade();
    await player.triggerSync();
    expect(repository.photos.single.file.readAsBytesSync(), bytes['/p.jpg']);
    listing.clear();
    await player.triggerSync();
    expect(repository.photos, isEmpty);
    expect(await original.readAsString(), 'mine');
  });

  for (final delete in [false, true]) {
    test('only normal sync cleans offline imports (delete=$delete)', () async {
      select('a');
      config.deleteOrphanedFiles = delete;
      await File('${manual.path}/mine.jpg').writeAsString('offline');
      await upgrade();
      final imported = File(
        '${(await storage.getPhotoDirectory()).path}/mine.jpg',
      );
      expect(await imported.readAsString(), 'offline');
      expect(remote.readDirCalls, isEmpty);
      listing.clear();
      await player.triggerSync();
      expect(await imported.exists(), !delete);
      config.deleteOrphanedFiles = true;
      await player.triggerSync();
      expect(await imported.exists(), isFalse);
    });
  }

  test(
    'source change during download does not publish or clean either account',
    () async {
      select('a');
      await upgrade();
      final oldRoot = await storage.getPhotoDirectory();
      final old = await File('${oldRoot.path}/old.jpg').writeAsString('keep');
      remote.afterWrite = () => select('b');
      await player.triggerSync();
      expect(player.syncStatus!.kind, SyncStatusKind.cancelled);
      expect(config.lastSuccessfulSync, isNull);
      expect(await old.exists(), isTrue);
      expect(await File('${oldRoot.path}/p.jpg').exists(), isFalse);
      remote.afterWrite = null;
      await player.triggerSync();
      expect(repository.photos.single.file.parent.path, isNot(oldRoot.path));
      expect(await old.exists(), isTrue);
    },
  );

  test('an interrupted sync still refreshes committed replacements', () async {
    select('a');
    await upgrade();
    await player.triggerSync();
    final old = repository.photos.single;
    listing[0] = version('b');
    bytes['/p.jpg'] = [4, 5, 6];
    listing.add(
      const WebDavRemoteEntry(
        path: '/z.jpg',
        name: 'z.jpg',
        isDirectory: false,
      ),
    );
    remote.afterWrite = () {
      if (remote.downloadedPaths.last == '/z.jpg')
        config.deleteOrphanedFiles = false;
    };
    await player.triggerSync();
    expect(player.syncStatus!.kind, SyncStatusKind.cancelled);
    expect(repository.photos.single, isNot(same(old)));
    expect(repository.photos.single.file.readAsBytesSync(), [4, 5, 6]);
  });

  test(
    'an ETag-only server repairs a truncated file after observation',
    () async {
      select('a');
      await upgrade();
      listing[0] = const WebDavRemoteEntry(
        path: '/p.jpg',
        name: 'p.jpg',
        isDirectory: false,
        etag: 'a',
      );
      await player.triggerSync();
      final file = repository.photos.single.file;
      await file.writeAsBytes([1]);
      await repository.refresh();
      expect(dao.find(storage.sourceKey, 'p.jpg')!.sizeBytes, 1);
      await player.triggerSync();
      expect(file.readAsBytesSync(), [1, 2, 3]);
      expect(remote.downloadedPaths, hasLength(2));
    },
  );

  test(
    'same-size same-time replacement refreshes the snapshot and preserves first discovery',
    () async {
      select('a');
      await upgrade();
      await player.triggerSync();
      final old = repository.photos.single;
      final first = dao.firstSeenAt(storage.sourceKey, 'p.jpg');
      expect(first, isNotNull);
      bytes['/p.jpg'] = [4, 5, 6];
      listing[0] = version('b');
      await player.triggerSync();
      final updated = repository.photos.single;
      expect(updated, isNot(same(old)));
      expect(updated.firstSeen, first);
      expect(updated.file.readAsBytesSync(), [4, 5, 6]);
      expect(dao.firstSeenAt(storage.sourceKey, 'p.jpg'), first);
      await player.triggerSync();
      expect(remote.downloadedPaths, hasLength(2));
    },
  );
}
