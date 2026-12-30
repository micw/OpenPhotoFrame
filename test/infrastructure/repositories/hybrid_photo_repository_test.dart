import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/metadata_provider.dart';
import 'package:open_photo_frame/domain/interfaces/photo_catalog.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/models/update_channel.dart';
import 'package:open_photo_frame/domain/models/playback_mode.dart';
import 'package:open_photo_frame/domain/models/slide_background.dart';
import 'package:open_photo_frame/domain/models/smart_shuffle.dart';
import 'package:open_photo_frame/infrastructure/database/photo_dao.dart';
import 'package:open_photo_frame/infrastructure/repositories/hybrid_photo_repository.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:sqlite3/sqlite3.dart';

class FakeConfigProvider extends ChangeNotifier implements ConfigProvider {
  @override
  bool clock12Hour = false;

  @override
  Future<void> load() async {}

  @override
  Future<void> save() async {}

  @override
  String activeSourceType = '';

  Map<String, dynamic> sourceConfig = {};

  @override
  Map<String, dynamic> getSourceConfig(String type) => sourceConfig;

  @override
  void setSourceConfig(String type, Map<String, dynamic> config) {
    sourceConfig = config;
  }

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
  PlaybackMode playbackMode = PlaybackMode.smartShuffle;

  @override
  PhotoSort photoSort = PhotoSort.folderAndName;

  @override
  bool sortDescending = false;

  @override
  SmartShuffle smartShuffle = const SmartShuffle();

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
  bool batteryProtection = false;
  @override
  bool pauseUnplugged = false;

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

  final File? localFile;

  @override
  Future<File?> get file async => localFile;
}

class _Album extends AssetPathEntity {
  _Album(String id, this.asset, {this.pending}) : super(id: id, name: id);

  final AssetEntity? asset;
  final Completer<int>? pending;
  final queried = Completer<void>();

  @override
  Future<int> get assetCountAsync async {
    if (!queried.isCompleted) queried.complete();
    return pending?.future ?? (asset == null ? 0 : 1);
  }

  @override
  Future<List<AssetEntity>> getAssetListRange({
    required int start,
    required int end,
  }) async => [asset!];
}

class _DeviceRepository extends HybridPhotoRepository {
  _DeviceRepository({
    required super.storageProvider,
    required super.metadataProvider,
    required super.configProvider,
    required super.catalog,
    required super.sourceKey,
    required this.albums,
  });

  List<_Album>? albums;

  @override
  bool supportsMediaStoreNotifications = false;

  int scans = 0;

  @override
  Future<List<AssetPathEntity>?> loadMediaStoreAlbums() async {
    scans++;
    return albums;
  }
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

    testWidgets('device scans check image access without prompting', (tester) async {
      config.activeSourceType = 'device_photos';
      var status = PermissionStatus.denied;
      final methods = <String>[];
      final albums = <int>[];
      tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/permissions/methods'),
          (call) async {
            methods.add('${call.method}:${call.arguments}');
            return status.index;
          },
        )
        ..setMockMethodCallHandler(
          const MethodChannel('com.fluttercandies/photo_manager'),
          (call) async {
            if (call.method == 'systemVersion') return '36';
            if (call.method != 'getAssetPathList') throw UnsupportedError(call.method);
            albums.add(call.arguments['type'] as int);
            return {'data': []};
          },
        );
      await repository.initialize();
      expect(albums, isEmpty);
      status = PermissionStatus.limited;
      await repository.refresh();
      status = PermissionStatus.granted;
      await repository.refresh();
      expect(albums, List.filled(2, RequestType.image.value));
      expect(methods, List.filled(3, 'checkPermissionStatus:${Permission.photos.value}'));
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

    _DeviceRepository useDevice(List<_Album>? albums, {String? selected}) {
      config.activeSourceType = 'device_photos';
      config.setSourceConfig('device_photos', {'albumId': selected});
      source = 'device';
      repository.dispose();
      final device = _DeviceRepository(
        storageProvider: storageProvider,
        metadataProvider: FakeMetadataProvider(),
        configProvider: config,
        catalog: catalog,
        sourceKey: () => source,
        albums: albums,
      );
      repository = device;
      return device;
    }

    group('MediaStore notifications', () {
      const channel = MethodChannel('com.fluttercandies/photo_manager');
      const notifications = MethodChannel('com.fluttercandies/photo_manager/notify');
      late TestDefaultBinaryMessenger messenger;
      late List<bool> updates;

      setUp(() {
        TestWidgetsFlutterBinding.ensureInitialized();
        messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        updates = [];
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'notify');
          updates.add(call.arguments['notify'] as bool);
          return null;
        });
      });

      tearDown(() => messenger.setMockMethodCallHandler(channel, null));

      Future<void> change() async {
        await messenger.handlePlatformMessage(
          notifications.name,
          notifications.codec.encodeMethodCall(const MethodCall('change')),
          null,
        );
      }

      test('native changes refresh once and drop cached photos on access loss', () async {
        final file = await File('${tempDir.path}/cache.jpg').writeAsString('image');
        final device = useDevice([_Album('family', _Asset(file))], selected: 'family')
          ..supportsMediaStoreNotifications = true;
        await device.initialize();
        expect(device.photos, hasLength(1));
        expect(updates, [true]);
        final pending = Completer<int>();
        final slow = _Album('family', _Asset(file), pending: pending);
        device.albums = [slow];
        final stale = device.refresh();
        await slow.queried.future;
        device.albums = null;
        final changed = device.onPhotosChanged.first;
        await change();
        await change();
        pending.complete(1);
        await stale;
        await changed.timeout(const Duration(seconds: 2));
        expect(device.photos, isEmpty);
        expect(device.scans, 3);

        await change();
        await device.reinitialize();
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(device.scans, 4);
        expect(updates, [true, false, true]);
        final stopped = PhotoManager.notifyStream.first;
        device.dispose();
        expect(await stopped, isFalse);
        expect(updates, [true, false, true, false]);
      });

      test('a late native start is stopped before the next start', () async {
        final starting = Completer<void>();
        final proceed = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          updates.add(call.arguments['notify'] as bool);
          if (updates.length == 1) {
            starting.complete();
            await proceed.future;
          }
          return null;
        });
        final device = useDevice([])..supportsMediaStoreNotifications = true;
        final stale = device.initialize();
        await starting.future;
        final next = device.reinitialize();
        await Future<void>.delayed(Duration.zero);
        expect(updates, [true]);
        proceed.complete();
        await Future.wait([stale, next]);
        expect(updates, [true, false, true]);
        expect(device.scans, 1);
        final stopped = PhotoManager.notifyStream.first;
        device.dispose();
        expect(await stopped, isFalse);
      });

      test('missing native channel does not block scans or break cleanup', () async {
        messenger.setMockMethodCallHandler(channel, null);
        final device = useDevice([])..supportsMediaStoreNotifications = true;
        await device.initialize();
        await device.reinitialize();
        expect(device.scans, 2);
        device.dispose();
      });
    });

    for (final denied in [true, false]) {
      test('inaccessible selection never initializes or widens (denied=$denied)', () async {
        final file = await File('${tempDir.path}/cache.jpg').writeAsString('image');
        final all = _Album('recent', _Asset(file));
        final missing = denied ? null : [all];
        final device = useDevice(missing, selected: 'family');
        await device.initialize();
        expect(device.photos, isEmpty);
        expect(config.sourceConfig['albumId'], 'family');

        device.albums = [all, _Album('family', _Asset(file))];
        await device.refresh();
        expect(device.photos.single.firstSeen, device.photos.single.date.toUtc());
        expect(all.queried.isCompleted, isFalse);

        device.albums = missing;
        await device.refresh();
        expect(device.photos, isEmpty);
        expect(all.queried.isCompleted, isFalse);
      });
    }

    test('a failed asset query clears cached device photos and notifies', () async {
      final file = await File('${tempDir.path}/cache.jpg').writeAsString('image');
      final album = _Album('family', _Asset(file));
      final device = useDevice([album], selected: album.id);
      await device.initialize();
      expect(device.photos, hasLength(1));
      final changed = device.onPhotosChanged.first;
      final pending = Completer<int>();
      final failed = _Album(album.id, album.asset, pending: pending);
      device.albums = [failed];
      final scan = device.refresh();
      await failed.queried.future;
      pending.completeError(StateError('lost access'));
      await scan;
      expect(device.photos, isEmpty);
      await changed;
    });

    test('a stale all-photos scan cannot replace an empty selection', () async {
      final file = await File('${tempDir.path}/cache.jpg').writeAsString('image');
      final all = _Album('recent', _Asset(file));
      final device = useDevice([all, _Album('family', null)]);
      await device.initialize();
      expect(device.photos, hasLength(1));
      final pending = Completer<int>();
      final slow = _Album(all.id, all.asset, pending: pending);
      device.albums = [slow];
      final stale = device.refresh();
      await slow.queried.future;
      final empty = _Album('family', null);
      device.albums = [all, empty];
      final changed = device.onPhotosChanged.take(2).toList();
      device.setSelectedAlbum('family');
      expect(device.photos, isEmpty);
      await changed;
      pending.complete(1);
      await stale;
      expect(device.photos, isEmpty);
      expect(empty.queried.isCompleted, isTrue);
    });

    test('sorted resume uses the asset ID and never opens a stale path', () async {
      final file = await File('${tempDir.path}/cache.jpg').writeAsString('image');
      final device = useDevice([_Album('family', _Asset(file))], selected: 'family');
      await device.initialize();
      final first = device.photos.single;
      device.rememberSortedPhoto(first);
      expect(catalog.lastSortedKey(source), '42');
      final other = await File('${tempDir.path}/new.jpg').writeAsString('fresh');
      device.albums = [_Album('family', _Asset(other))];
      await device.reinitialize();
      expect(device.lastSortedPhoto?.file.path, other.path);
      source = 'another album';
      expect(device.lastSortedPhoto, isNull);
      device.rememberSortedPhoto(device.photos.single);
      expect(catalog.lastSortedKey(source), isNull);
      device.albums = null;
      await device.reinitialize();
      expect(device.lastSortedPhoto, isNull);
    });

    test(
      'MediaStore observes the asset id and real bytes, not pixels',
      () async {
        final file = await File(
          '${tempDir.path}/cache.jpg',
        ).writeAsString('image');
        useDevice([_Album('recent', _Asset(file))]);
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
          final file = await File(
            '${tempDir.path}/cache.jpg',
          ).writeAsString('image');
          final asset = _Asset(null);
          final album = _Album('family', listed ? asset : null);
          final device = useDevice([album], selected: album.id);
          await repository.initialize();
          expect(repository.photos, isEmpty);
          device.albums = [_Album(album.id, _Asset(file))];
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
