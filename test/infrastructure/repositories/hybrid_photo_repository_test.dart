import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/metadata_provider.dart';
import 'package:open_photo_frame/domain/interfaces/photo_catalog.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/models/update_channel.dart';
import 'package:open_photo_frame/domain/models/slide_background.dart';
import 'package:open_photo_frame/infrastructure/database/photo_dao.dart';
import 'package:open_photo_frame/infrastructure/repositories/hybrid_photo_repository.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:sqlite3/sqlite3.dart';

class FakeConfigProvider extends ChangeNotifier implements ConfigProvider {
  @override
  Future<void> load() async {}

  @override
  Future<void> save() async {}

  @override
  String activeSourceType = '';

  @override
  Map<String, dynamic> getSourceConfig(String type) => {};

  @override
  void setSourceConfig(String type, Map<String, dynamic> config) {}

  @override
  int get slideDurationSeconds => 600;

  @override
  set slideDurationSeconds(int value) {}

  @override
  int get transitionDurationMs => 2000;

  @override
  set transitionDurationMs(int value) {}

  @override
  SlideBackground slideBackground = SlideBackground.softPhoto;

  @override
  int get syncIntervalMinutes => 0;

  @override
  set syncIntervalMinutes(int value) {}

  @override
  bool get deleteOrphanedFiles => false;

  @override
  set deleteOrphanedFiles(bool value) {}

  @override
  DateTime? get lastSuccessfulSync => null;

  @override
  set lastSuccessfulSync(DateTime? value) {}

  @override
  bool get autostartOnBoot => false;

  @override
  set autostartOnBoot(bool value) {}

  @override
  bool get keepAliveEnabled => false;

  @override
  set keepAliveEnabled(bool value) {}

  @override
  UpdateChannel autoUpdateChannel = UpdateChannel.stable;
  @override
  bool get autoUpdateEnabled => false;
  @override
  set autoUpdateEnabled(bool value) {}
  @override
  bool get autoUpdateSilent => false;
  @override
  set autoUpdateSilent(bool value) {}
  @override
  String? get autoUpdateSkippedVersion => null;
  @override
  set autoUpdateSkippedVersion(String? value) {}
  @override
  DateTime? get autoUpdateLastCheck => null;
  @override
  set autoUpdateLastCheck(DateTime? value) {}

  @override
  bool get showClock => false;

  @override
  set showClock(bool value) {}

  @override
  String get clockSize => 'large';

  @override
  set clockSize(String value) {}

  @override
  String get clockPosition => 'bottomRight';

  @override
  set clockPosition(String value) {}

  @override
  bool get scheduleEnabled => false;

  @override
  set scheduleEnabled(bool value) {}

  @override
  int get dayStartHour => 8;

  @override
  set dayStartHour(int value) {}

  @override
  int get dayStartMinute => 0;

  @override
  set dayStartMinute(int value) {}

  @override
  int get nightStartHour => 22;

  @override
  set nightStartHour(int value) {}

  @override
  int get nightStartMinute => 0;

  @override
  set nightStartMinute(int value) {}

  @override
  int? get fridaySaturdayNightStartHour => null;

  @override
  set fridaySaturdayNightStartHour(int? value) {}

  @override
  int? get fridaySaturdayNightStartMinute => null;

  @override
  set fridaySaturdayNightStartMinute(int? value) {}

  @override
  bool get useNativeScreenOff => false;

  @override
  set useNativeScreenOff(bool value) {}

  @override
  String? get customPhotoPath => null;

  @override
  set customPhotoPath(String? value) {}

  @override
  bool get showPhotoInfo => false;

  @override
  set showPhotoInfo(bool value) {}

  @override
  String get photoInfoPosition => 'bottomRight';

  @override
  set photoInfoPosition(String value) {}

  @override
  String get photoInfoSize => 'large';

  @override
  set photoInfoSize(String value) {}

  @override
  bool get useScriptFontForMetadata => false;

  @override
  set useScriptFontForMetadata(bool value) {}

  @override
  bool get geocodingEnabled => false;

  @override
  set geocodingEnabled(bool value) {}

  @override
  String get screenOrientation => 'auto';

  @override
  set screenOrientation(String value) {}
}

class FakeStorageProvider implements StorageProvider {
  FakeStorageProvider(this._directory);

  Directory _directory;
  final _directoryChangedController = StreamController<void>.broadcast();

  Completer<Directory>? pending;

  @override
  Future<Directory> getPhotoDirectory() async => pending?.future ?? _directory;

  @override
  bool get isReadOnly => false;

  @override
  Stream<void> get onDirectoryChanged => _directoryChangedController.stream;

  void changeDirectory(Directory newDirectory) {
    _directory = newDirectory;
    _directoryChangedController.add(null);
  }

  void dispose() {
    _directoryChangedController.close();
  }
}

class FakeMetadataProvider implements MetadataProvider {
  @override
  Future<ExifMetadata> getExifMetadata(File file) async => const ExifMetadata();
}

// photo_manager cannot decode asset maps or resolve files on Linux.
class _Asset extends AssetEntity {
  _Asset(this.localFile)
    : super(
        id: '42',
        typeInt: 1,
        width: 640,
        height: 480,
        modifiedDateSecond: 123,
      );

  File? localFile;

  @override
  Future<File?> get file async => localFile;
}

class _DeviceRepository extends HybridPhotoRepository {
  _DeviceRepository({
    required super.storageProvider,
    required super.metadataProvider,
    required super.configProvider,
    required super.catalog,
    required super.sourceKey,
    required this.asset,
  });

  AssetEntity? asset;

  @override
  Future<List<AssetEntity>> loadMediaStoreAssets() async => [
    if (asset != null) asset!,
  ];
}

void main() {
  group('HybridPhotoRepository', () {
    late Directory tempDir;
    late FakeStorageProvider storageProvider;
    late HybridPhotoRepository repository;
    late FakeConfigProvider config;
    late PhotoDao catalog;
    late DateTime now;
    late String source;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'hybrid_photo_repo_test_',
      );
      storageProvider = FakeStorageProvider(tempDir);
      now = DateTime.utc(2026, 12, 1);
      source = 'manual';
      config = FakeConfigProvider();
      catalog = PhotoDao(sqlite3.openInMemory(), now: () => now);
      repository = HybridPhotoRepository(
        storageProvider: storageProvider,
        metadataProvider: FakeMetadataProvider(),
        configProvider: config,
        catalog: catalog,
        sourceKey: () => source,
      );
    });

    tearDown(() async {
      repository.dispose();
      storageProvider.dispose();
      catalog.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('initialize scans nested filesystem photos recursively', () async {
      final nestedFile = File('${tempDir.path}/nested/album/test.jpg');
      await nestedFile.parent.create(recursive: true);
      await nestedFile.writeAsString('nested image');

      await repository.initialize();

      expect(repository.photos.length, 1);
      expect(repository.photos.first.file.path, nestedFile.path);
    });

    test(
      'observes nested paths, preserving first discovery and remote state',
      () async {
        const key = "Über us/O'Neill #%.jpg";
        final file = File('${tempDir.path}/$key');
        await file.parent.create();
        await file.writeAsBytes([1, 2, 3]);
        await File('${tempDir.path}/pending.jpg.part').writeAsString('partial');
        final first = DateTime.utc(2015, 1, 2);
        await file.setLastModified(first);
        await repository.initialize();
        expect(catalog.firstSeenAt(source, key), first);
        expect(catalog.find(source, key)!.sizeBytes, 3);
        expect(catalog.find(source, 'pending.jpg.part'), isNull);
        now = first.add(const Duration(days: 1));
        catalog.synced(
          CatalogPhoto(
            source: source,
            key: key,
            sizeBytes: 1,
            modifiedAt: first,
            remoteSize: 1,
            etag: 'etag',
          ),
        );
        await repository.refresh();
        final observed = catalog.find(source, key)!;
        expect(observed.etag, 'etag');
        expect(observed.remoteSize, 1);
        expect(observed.sizeBytes, 3);
        expect(
          observed.modifiedAt.millisecondsSinceEpoch,
          file.statSync().modified.millisecondsSinceEpoch,
        );
        expect(catalog.firstSeenAt(source, key), first);
      },
    );

    test('an empty initial scan makes an older file added later new', () async {
      await repository.initialize();
      final file = await File(
        '${tempDir.path}/later.jpg',
      ).writeAsString('late');
      await file.setLastModified(DateTime.utc(2010));
      await repository.refresh();
      expect(catalog.firstSeenAt(source, 'later.jpg'), now);
      expect(repository.photos.single.date.toUtc(), DateTime.utc(2010));
      final first = now;
      expect(repository.photos.single.firstSeen, first);
      now = now.add(const Duration(days: 3));
      await file.writeAsString('changed');
      await file.setLastModified(DateTime.utc(2011));
      await repository.reinitialize();
      expect(repository.photos.single.firstSeen, first);
      expect(repository.photos.single.date.toUtc(), DateTime.utc(2011));
    });

    test('source change clears old entries before an empty scan finishes', () async {
      await File('${tempDir.path}/a.jpg').writeAsString('old');
      await repository.initialize();
      final empty = await Directory('${tempDir.path}/next').create();
      final pending = storageProvider.pending = Completer<Directory>();
      final cleared = repository.onPhotosChanged.first;
      source = 'other';
      final switched = repository.reinitialize();
      await cleared;
      expect(repository.photos, isEmpty);
      pending.complete(empty);
      await switched;
      expect(repository.photos, isEmpty);
    });

    test(
      'refresh invalidates only known replacements with equal stats',
      () async {
        final file = await File('${tempDir.path}/a.jpg').writeAsString('old');
        await file.setLastModified(now);
        await File('${tempDir.path}/b.jpg').writeAsString('other');
        await repository.initialize();
        final before = repository.photos;
        before.first.setExifMetadata(captureDate: now);
        await file.writeAsString('new');
        await file.setLastModified(before.first.date);
        await repository.refresh();
        expect(repository.photos.first, same(before.first));
        await repository.refresh(changedPaths: {file.absolute.path});
        expect(repository.photos.first, isNot(same(before.first)));
        expect(repository.photos.first.exifLoaded, isFalse);
        expect(repository.photos.last, same(before.last));
      },
    );

    test('a superseding scan retains pending invalidations', () async {
      final file = await File('${tempDir.path}/a.jpg').writeAsString('old');
      await repository.initialize();
      final original = repository.photos.single;
      final pending = storageProvider.pending = Completer<Directory>();
      final stale = repository.refresh(changedPaths: {file.absolute.path});
      storageProvider.pending = null;
      await repository.refresh();
      final replacement = repository.photos.single;
      expect(replacement, isNot(same(original)));
      pending.complete(tempDir);
      await stale;
      expect(repository.photos.single, same(replacement));
    });

    test('a warm refresh also falls back to the file date on read failure', () async {
      await repository.initialize();
      final file = await File('${tempDir.path}/old.jpg').writeAsString('old');
      await file.setLastModified(DateTime.utc(2010));
      await repository.refresh();
      final cached = repository.photos.single;
      expect(cached.firstSeen, now);
      catalog.close();
      await repository.refresh();
      expect(repository.photos.single, same(cached));
      expect(cached.firstSeen, cached.date);
    });

    test('a recording failure does not hide local photos', () async {
      await File('${tempDir.path}/a.jpg').writeAsString('image');
      catalog.close();
      await repository.initialize();
      expect(repository.photos.single.sizeBytes, 5);
      expect(repository.photos.single.firstSeen, repository.photos.single.date);
    });

    test('a stale directory lookup cannot publish after a switch', () async {
      final old = await Directory('${tempDir.path}/old').create();
      await File('${old.path}/old.jpg').writeAsString('old');
      final next = await Directory('${tempDir.path}/new').create();
      final file = await File('${next.path}/new.jpg').writeAsString('new');
      final pending = storageProvider.pending = Completer<Directory>();
      final stale = repository.initialize();
      storageProvider.pending = null;
      storageProvider.changeDirectory(next);
      source = 'other';
      await repository.reinitialize();
      pending.complete(old);
      await stale;
      expect(repository.photos.single.file.path, file.path);
      expect(catalog.find('manual', 'old.jpg'), isNull);
      expect(catalog.find(source, 'old.jpg'), isNull);
      expect(catalog.find(source, 'new.jpg')!.sizeBytes, 3);
    });

    test('dispose invalidates an outstanding directory lookup', () async {
      await File('${tempDir.path}/a.jpg').writeAsString('image');
      final pending = storageProvider.pending = Completer<Directory>();
      final stale = repository.initialize();
      repository.dispose();
      pending.complete(tempDir);
      await stale;
      expect(repository.photos, isEmpty);
      expect(catalog.find(source, 'a.jpg'), isNull);
    });

    test(
      'MediaStore observes the asset id and real bytes, not pixels',
      () async {
        config.activeSourceType = 'device_photos';
        source = 'device';
        repository.dispose();
        final file = await File(
          '${tempDir.path}/cache.jpg',
        ).writeAsString('image');
        repository = _DeviceRepository(
          storageProvider: storageProvider,
          metadataProvider: FakeMetadataProvider(),
          configProvider: config,
          catalog: catalog,
          sourceKey: () => source,
          asset: _Asset(file),
        );
        await repository.initialize();
        expect(repository.photos.single.sizeBytes, 5);
        expect(catalog.find(source, '42')!.sizeBytes, 5);
        expect(catalog.firstSeenAt(source, '42')!.millisecondsSinceEpoch, 123000);
        expect(repository.photos.single.firstSeen, catalog.firstSeenAt(source, '42'));
        expect(catalog.find(source, 'cache.jpg'), isNull);
      },
    );

    for (final listed in [true, false]) {
      test(
        'unavailable MediaStore ID vs genuinely empty album (listed=$listed)',
        () async {
          config.activeSourceType = 'device_photos';
          source = 'device';
          repository.dispose();
          final file = await File(
            '${tempDir.path}/cache.jpg',
          ).writeAsString('image');
          final asset = _Asset(file);
          final device = _DeviceRepository(
            storageProvider: storageProvider,
            metadataProvider: FakeMetadataProvider(),
            configProvider: config,
            catalog: catalog,
            sourceKey: () => source,
            asset: asset,
          );
          repository = device;
          asset.localFile = null;
          if (!listed) device.asset = null;
          await repository.initialize();
          expect(repository.photos, isEmpty);
          asset.localFile = file;
          device.asset = asset;
          await repository.refresh();
          expect(
            catalog.firstSeenAt(source, '42'),
            listed
                ? DateTime.fromMillisecondsSinceEpoch(123000, isUtc: true)
                : now,
          );
        },
      );
    }

    test('recursive watcher picks up nested filesystem changes', () async {
      await repository.initialize();
      expect(repository.photos, isEmpty);

      final nestedFile = File('${tempDir.path}/nested/new.png');
      final observed = repository.onPhotosChanged.firstWhere(
        (_) => repository.photos.any((photo) => photo.file.path == nestedFile.path),
      );
      // Publish the subtree in one event-loop turn. Some platforms only
      // report the new directory, not subsequent writes inside it.
      nestedFile.parent.createSync();
      nestedFile.writeAsStringSync('new image');
      await observed.timeout(const Duration(seconds: 5));

      expect(repository.photos.length, 1);
      expect(repository.photos.first.file.path, nestedFile.path);
    });
  });
}
