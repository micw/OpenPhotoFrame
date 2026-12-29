import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/local_storage_provider.dart';
import 'package:open_photo_frame/infrastructure/services/storage_migration.dart';
import 'package:open_photo_frame/infrastructure/services/webdav_source_config.dart';

void main() {
  late Directory temp;
  late Directory manual;
  late Directory state;
  late JsonConfigService config;
  late LocalStorageProvider storage;

  const share = WebDavSourceConfig(url: 'https://cloud.example/s/SecretShare');
  const login = WebDavSourceConfig(
    authMode: WebDavAuthMode.userPassword,
    url: 'https://cloud.example/dav',
    username: 'Alice',
    password: 'SecretPassword',
  );

  void select(WebDavSourceConfig source) {
    config.activeSourceType = 'nextcloud_link';
    config.customPhotoPath = null;
    config.setSourceConfig('nextcloud_link', source.toMap());
  }

  Future<void> migrate() =>
      StorageMigration(storage, stateDirectory: state).run();
  File photo(Directory dir, String path) => File('${dir.path}/$path');
  Future<File> put(Directory dir, String path, [String? text]) async {
    final file = photo(dir, path);
    await file.parent.create(recursive: true);
    return file.writeAsString(text ?? path);
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('opf-migration-');
    manual = Directory('${temp.path}/OpenPhotoFrame');
    state = Directory('${temp.path}/support');
    config = JsonConfigService(
      documentsDirectoryProvider: () async => temp,
      defaultConfigLoader: () async => '{}',
    );
    await config.load();
    storage = LocalStorageProvider(
      configProvider: config,
      manualDirectory: manual,
    );
  });

  tearDown(() async {
    storage.dispose();
    config.dispose();
    await temp.delete(recursive: true);
  });

  test(
    'identity isolates accounts, servers, paths and shares, not password or selected folders',
    () {
      final key = LocalStorageProvider.webDavKey(login);
      expect(key, matches(r'^webdav-[0-9a-f]{64}$'));
      for (final same in [
        login.copyWith(
          url: 'HTTPS://CLOUD.EXAMPLE:443/dav/',
          password: 'changed',
        ),
        login.copyWith(
          url: 'https://Alice:new@cloud.example/dav',
          username: '',
        ),
        login.copyWith(
          folderSyncMode: WebDavFolderSyncMode.selectedFolders,
          selectedFolders: ['chosen'],
          allowInvalidCertificate: true,
        ),
      ]) {
        expect(LocalStorageProvider.webDavKey(same), key);
      }
      final keys = [
        login,
        login.copyWith(username: 'Bob'),
        login.copyWith(url: 'https://other.example/dav'),
        login.copyWith(url: 'https://cloud.example:8080/dav'),
        login.copyWith(url: 'https://cloud.example/DAV'),
        share,
        share.copyWith(url: 'https://cloud.example/s/OtherShare'),
      ].map(LocalStorageProvider.webDavKey);
      expect(keys.toSet(), hasLength(keys.length));
    },
  );

  test(
    'notify on same-mode account or album switch, not password rotation',
    () async {
      final changes = <String>[];
      final subscription = storage.onDirectoryChanged.listen(
        (_) => changes.add(storage.sourceKey),
      );
      addTearDown(subscription.cancel);
      select(login);
      await config.save();
      await pumpEventQueue();
      select(login.copyWith(password: 'changed'));
      await config.save();
      await pumpEventQueue();
      expect(changes, hasLength(1));
      select(login.copyWith(username: 'Bob'));
      await config.save();
      await pumpEventQueue();
      config.activeSourceType = 'device_photos';
      await config.save();
      await pumpEventQueue();
      config.setSourceConfig('device_photos', {'albumId': 'other'});
      await config.save();
      await pumpEventQueue();
      expect(changes.toSet(), hasLength(4));
    },
  );

  test(
    'writable roots are siblings; a pending resolution cannot switch to manual',
    () async {
      expect(
        await storage.getPhotoDirectory().then((dir) => dir.path),
        manual.path,
      );
      select(share);
      final first = storage.getPhotoDirectory();
      config.activeSourceType = '';
      final dir = await first;
      expect(dir.parent.parent.path, manual.parent.path);
      expect(dir.parent.path, isNot(manual.path));
      expect(dir.path, isNot(contains('SecretShare')));
      select(login);
      expect((await storage.getPhotoDirectory()).path, isNot(dir.path));
      select(share);
      expect((await storage.getPhotoDirectory()).path, dir.path);
    },
  );

  for (final deletion in [false, true]) {
    test(
      'offline migration moves the entire image collection (delete=$deletion)',
      () async {
        select(
          login.copyWith(
            folderSyncMode: WebDavFolderSyncMode.selectedFolders,
            selectedFolders: ['chosen'],
          ),
        );
        config.deleteOrphanedFiles = deletion;
        const images = [
          'chosen/a.jpg',
          'other/More Photos/a.JPEG',
          'local.WeBp',
          'other/ü.png',
        ];
        const others = [
          'config.json',
          'config.json.bak',
          'other/image.jpg.part',
          'notes.txt',
        ];
        for (final name in [...images, ...others]) {
          await put(manual, name);
        }
        await migrate();
        final destination = await storage.getPhotoDirectory();
        for (final name in images) {
          expect(await photo(destination, name).readAsString(), name);
          expect(await photo(manual, name).exists(), isFalse);
        }
        for (final name in others) {
          expect(await photo(manual, name).readAsString(), name);
          expect(await photo(destination, name).exists(), isFalse);
        }
        final added = await put(manual, 'new.png');
        select(share);
        await migrate();
        expect(await added.exists(), isTrue);
      },
    );
  }

  for (final mode in ['fresh', 'manual', 'custom', 'device_photos']) {
    test(
      'first run in $mode never adopts manual photos on later WebDAV selection',
      () async {
        if (mode != 'fresh') await put(manual, 'before.jpg');
        if (mode == 'custom') {
          config.customPhotoPath = '${temp.path}/external';
          expect(storage.isReadOnly, isTrue);
          expect(await (await storage.getPhotoDirectory()).exists(), isFalse);
        }
        if (mode == 'device_photos') {
          config.activeSourceType = 'device_photos';
          expect(storage.isReadOnly, isTrue);
          await expectLater(storage.getPhotoDirectory(), throwsStateError);
        }
        await migrate();
        expect(await (await storage.getWebDavRoot()).exists(), isFalse);
        final later = await put(manual, 'later.jpg');
        select(share);
        await migrate();
        expect(await later.exists(), isTrue);
        if (mode != 'fresh') {
          expect(await photo(manual, 'before.jpg').exists(), isTrue);
        }
      },
    );
  }

  test(
    'failure after conflict preserves files; restart resumes only the original plan',
    () async {
      select(share);
      final original = await storage.getPhotoDirectory();
      await put(manual, 'a.jpg', 'incoming');
      await put(manual, 'z/b.jpg');
      await put(original, 'a.jpg', 'existing');
      await put(original, 'a (migrated 1).jpg', 'another');
      final blocker = await put(original, 'z');
      await expectLater(migrate(), throwsA(isA<FileSystemException>()));
      expect(storage.isReadOnly, isTrue);
      expect((await storage.getPhotoDirectory()).path, original.path);
      expect(await photo(manual, 'a.jpg').exists(), isFalse);
      expect(await photo(manual, 'z/b.jpg').exists(), isTrue);
      final marker = state.listSync().whereType<File>().single;
      expect(await marker.readAsString(), isNot(contains('SecretShare')));
      await blocker.rename('${original.path}/old-z');
      await put(manual, 'later.jpg');
      storage.dispose();
      select(login);
      storage = LocalStorageProvider(
        configProvider: config,
        manualDirectory: manual,
      );
      await migrate();
      await migrate();
      expect(await photo(original, 'a.jpg').readAsString(), 'existing');
      expect(
        await photo(original, 'a (migrated 1).jpg').readAsString(),
        'another',
      );
      expect(
        await photo(original, 'a (migrated 2).jpg').readAsString(),
        'incoming',
      );
      expect(await photo(original, 'a (migrated 3).jpg').exists(), isFalse);
      expect(await photo(original, 'z/b.jpg').readAsString(), 'z/b.jpg');
      expect(await photo(manual, 'later.jpg').exists(), isTrue);
      expect(
        await (await storage.getWebDavDirectory(storage.sourceKey)).exists(),
        isFalse,
      );
    },
  );

  test(
    'resume keeps a real photo whose name is also a collision suffix',
    () async {
      select(share);
      final target = await storage.getPhotoDirectory();
      await put(target, 'a.jpg', 'existing');
      await put(manual, 'a (migrated 1).jpg', 'first');
      await put(manual, 'a (z)/b.jpg');
      await put(manual, 'a.jpg', 'second');
      final blocker = await put(target, 'a (z)');
      await expectLater(migrate(), throwsA(isA<FileSystemException>()));
      expect(await photo(target, 'a (migrated 1).jpg').readAsString(), 'first');
      expect(await photo(manual, 'a.jpg').readAsString(), 'second');
      await blocker.rename('${target.path}/not-a-folder');
      await migrate();
      expect(await photo(target, 'a.jpg').readAsString(), 'existing');
      expect(await photo(target, 'a (migrated 1).jpg').readAsString(), 'first');
      expect(
        await photo(target, 'a (migrated 2).jpg').readAsString(),
        'second',
      );
    },
  );

  test(
    'a redirected manual root cannot import another collection',
    () async {
      final outside = Directory('${temp.path}/outside');
      final file = await put(outside, 'original.jpg');
      final redirected = Directory('${temp.path}/redirected');
      await Link(redirected.path).create(outside.path);
      storage.dispose();
      storage = LocalStorageProvider(
        configProvider: config,
        manualDirectory: redirected,
      );
      select(share);
      await expectLater(migrate(), throwsA(isA<FileSystemException>()));
      expect(await file.exists(), isTrue);
      expect(await (await storage.getWebDavRoot()).exists(), isFalse);
    },
    skip: Platform.isWindows,
  );

  test('corrupt marker fails closed, never re-decides', () async {
    await migrate();
    final marker = state.listSync().whereType<File>().single;
    await marker.writeAsString('{');
    final file = await put(manual, 'later.jpg');
    select(share);
    await expectLater(migrate(), throwsFormatException);
    expect(await file.exists(), isTrue);
  });

  test(
    'source links are skipped, nested destination links cannot redirect a move',
    () async {
      select(share);
      final destination = await storage.getPhotoDirectory();
      final file = await put(manual, 'nested/a.jpg');
      final outside = await Directory('${temp.path}/outside').create();
      await Link('${manual.path}/alias.jpg').create(file.path);
      await Link('${destination.path}/nested').create(outside.path);
      await expectLater(migrate(), throwsA(isA<FileSystemException>()));
      expect(await file.exists(), isTrue);
      expect(await outside.list().isEmpty, isTrue);
      expect(await Link('${manual.path}/alias.jpg').exists(), isTrue);
    },
    skip: Platform.isWindows,
  );

  test(
    'a redirected WebDAV root cannot point sync at manual photos',
    () async {
      select(share);
      await put(manual, 'photo.jpg');
      await Link((await storage.getWebDavRoot()).path).create(manual.path);
      await expectLater(
        storage.getPhotoDirectory(),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(migrate(), throwsA(isA<FileSystemException>()));
      expect(await photo(manual, 'photo.jpg').exists(), isTrue);
    },
    skip: Platform.isWindows,
  );
}
