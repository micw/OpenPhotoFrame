import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:open_photo_frame/domain/interfaces/photo_catalog.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/infrastructure/database/photo_dao.dart';
import 'package:open_photo_frame/infrastructure/services/webdav_remote_client.dart';
import 'package:open_photo_frame/infrastructure/services/webdav_source_config.dart';
import 'package:open_photo_frame/infrastructure/services/webdav_sync_service.dart';
import 'package:sqlite3/sqlite3.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
  '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class FakeStorageProvider implements StorageProvider {
  FakeStorageProvider(this.directory);

  final Directory directory;

  @override
  Future<Directory> getPhotoDirectory() async => directory;

  @override
  bool get isReadOnly => false;

  @override
  Stream<void> get onDirectoryChanged => const Stream.empty();
}

class FakeWebDavRemoteClient implements WebDavRemoteClient {
  FakeWebDavRemoteClient({
    Map<String, List<WebDavRemoteEntry>> directories = const {},
    Map<String, List<int>> fileContents = const {},
    this.readDirError,
  })  : _directories = directories,
        _fileContents = fileContents;

  final Map<String, List<WebDavRemoteEntry>> _directories;
  final Map<String, List<int>> _fileContents;
  final Object? readDirError;
  final List<String> readDirCalls = [];
  final List<String> downloadedPaths = [];
  void Function()? afterWrite;
  String? failedDirectory;

  @override
  Future<List<WebDavRemoteEntry>> readDir(String path) async {
    readDirCalls.add(path);
    if (path == failedDirectory) throw const SocketException('offline');
    if (readDirError != null) {
      throw readDirError!;
    }
    return List<WebDavRemoteEntry>.from(_directories[path] ?? const []);
  }

  @override
  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    void Function(int count, int total)? onProgress,
    Duration? idleTimeout,
  }) async {
    downloadedPaths.add(remotePath);
    final file = File(localPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(_fileContents[remotePath] ?? _png);
    afterWrite?.call();
  }
}

void main() {
  group('WebDavSourceConfig', () {
    test('normalizes root and nested folders', () {
      final config = WebDavSourceConfig.fromMap({
        'url': 'https://cloud.example.com/s/abc',
        'folder_sync_mode': 'selected',
        'selected_folders': ['/', 'albums//summer/'],
      });

      expect(config.syncAllFolders, isFalse);
      expect(config.normalizedSelectedFolders, {'', 'albums/summer'});
      expect(config.includesDirectory(''), isTrue);
      expect(config.includesDirectory('albums/summer'), isTrue);
      expect(config.includesDirectory('albums'), isFalse);
      expect(config.includesRelativeFile('albums/summer/photo.jpg'), isTrue);
      expect(config.includesRelativeFile('albums/photo.jpg'), isFalse);
    });

    test('splitInlineCredentials extracts user:pass@host', () {
      final split = WebDavSourceConfig.splitInlineCredentials(
        'https://alice:s3cr%40t@cloud.example.com/dav/',
      );
      expect(split.url, 'https://cloud.example.com/dav/');
      expect(split.username, 'alice');
      expect(split.password, 's3cr@t'); // %40 decoded
    });

    test('splitInlineCredentials leaves plain URLs untouched', () {
      final split = WebDavSourceConfig.splitInlineCredentials(
        'https://cloud.example.com/dav/',
      );
      expect(split.url, 'https://cloud.example.com/dav/');
      expect(split.username, isNull);
      expect(split.password, isNull);
    });

    test('resolveTarget uses url + credentials in userPassword mode', () {
      const config = WebDavSourceConfig(
        url: 'https://cloud.example.com/remote.php/dav/files/bob/',
        authMode: WebDavAuthMode.userPassword,
        username: 'bob',
        password: 'pw',
      );
      final target = WebDavSyncService.resolveTarget(config);
      expect(target.webDavUrl, 'https://cloud.example.com/remote.php/dav/files/bob/');
      expect(target.user, 'bob');
      expect(target.password, 'pw');
    });

    test('resolveTarget derives webdav endpoint from a public share link', () {
      const config = WebDavSourceConfig(
        url: 'https://cloud.example.com/s/abc123',
      );
      final target = WebDavSyncService.resolveTarget(config);
      expect(target.webDavUrl, 'https://cloud.example.com/public.php/webdav');
      expect(target.user, 'abc123');
      expect(target.password, '');
    });

    for (final suffix in ['/s/AbC123/', '/index.php/s/AbC123']) {
      test('resolveTarget preserves the installation URL before $suffix', () {
        const installation = 'https://cloud.example.com:8443/apps/my%20cloud';
        final target = WebDavSyncService.resolveTarget(
          WebDavSourceConfig(url: '$installation$suffix?path=/photos#preview'),
        );
        expect(target.webDavUrl, '$installation/public.php/webdav');
        expect(target.user, 'AbC123');
        expect(target.password, '');
      });
    }

    test('resolveTarget keeps the root endpoint for legacy proxy links', () {
      for (final origin in ['https://host', 'https://host:8443']) {
        for (final suffix in ['/share/TOKEN', '/share/TOKEN//']) {
          final target = WebDavSyncService.resolveTarget(
            WebDavSourceConfig(url: '$origin$suffix'),
          );
          expect(target.webDavUrl, '$origin/public.php/webdav');
          expect(target.user, 'TOKEN');
          expect(target.password, '');
        }
      }
    });

    test('resolveTarget rejects missing tokens and malformed share routes', () {
      for (final path in ['/', '/s/', '/s/token/download', '/nc/index.php/s']) {
        expect(
          () => WebDavSyncService.resolveTarget(
            WebDavSourceConfig(url: 'https://cloud.example.com$path'),
          ),
          throwsFormatException,
        );
      }
    });
  });

  group('WebDavSyncService', () {
    late Directory tempDir;
    late FakeStorageProvider storageProvider;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('nextcloud_sync_test_');
      storageProvider = FakeStorageProvider(tempDir);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('fromPublicLink extracts webdav url and token', () {
      final service = WebDavSyncService.fromPublicLink(
        'https://cloud.example.com/s/abc123',
        storageProvider,
        clientFactory: ({
          required String webDavUrl,
          required String user,
          required String password,
          bool allowInvalidCertificate = false,
        }) {
          return FakeWebDavRemoteClient();
        },
      );

      expect(service.webDavUrl, 'https://cloud.example.com/public.php/webdav');
      expect(service.user, 'abc123');
      expect(service.password, '');
    });

    test(
      'real PROPFIND distinguishes empty, partial and optional properties',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        const directory = '''
        <response><href>/dav/</href><propstat>
          <prop><resourcetype><collection/></resourcetype></prop>
          <status>HTTP/1.1 200 OK</status>
        </propstat></response>''';
        const file = '''
        <response><href>/dav/a%20b.jpg</href><propstat>
          <prop><resourcetype/><getcontentlength>3</getcontentlength>
            <getetag>"v1"</getetag>
            <getlastmodified>Fri, 02 Jan 2026 12:00:00 GMT</getlastmodified></prop>
          <status>HTTP/1.1 200 OK</status>
        </propstat><propstat><prop><displayname/></prop>
          <status>HTTP/1.1 404 Not Found</status>
        </propstat></response>''';
        var body = '$directory$file';
        server.listen((request) async {
          await request.drain<void>();
          request.response
            ..statusCode = 207
            ..write('<multistatus xmlns="DAV:">$body</multistatus>');
          await request.response.close();
        });
        final client = WebDavRemoteClientImpl(
          webDavUrl: 'http://127.0.0.1:${server.port}/dav/',
          user: '',
          password: '',
        );
        final entry = (await client.readDir('/')).single;
        expect(entry.name, 'a b.jpg');
        expect(entry.etag, '"v1"');
        expect(entry.sizeBytes, 3);
        expect(entry.modifiedAt, DateTime.utc(2026, 1, 2, 12));
        body =
            '$directory<response><href>/dav/hidden/</href>'
            '<status>HTTP/1.1 403 Forbidden</status></response>';
        await expectLater(client.readDir('/'), throwsFormatException);
        body = '';
        await expectLater(client.readDir('/'), throwsFormatException);
        body = directory;
        expect(await client.readDir('/'), isEmpty);
      },
    );

    test('testConnection lists the root directory', () async {
      final client = FakeWebDavRemoteClient(
        directories: {
          '/': const [
            WebDavRemoteEntry(
              path: '/folder/',
              name: 'folder',
              isDirectory: true,
            ),
          ],
        },
      );

      final error = await WebDavSyncService.testConnection(
        const WebDavSourceConfig(url: 'https://cloud.example.com/s/abc123'),
        clientFactory: ({
          required String webDavUrl,
          required String user,
          required String password,
          bool allowInvalidCertificate = false,
        }) {
          expect(webDavUrl, 'https://cloud.example.com/public.php/webdav');
          expect(user, 'abc123');
          expect(password, '');
          return client;
        },
      );

      expect(error, isNull);
      expect(client.readDirCalls, ['/']);
    });

    test('listAvailableFolders returns root and nested folders', () async {
      final client = FakeWebDavRemoteClient(
        directories: {
          '/': const [
            WebDavRemoteEntry(
              path: '/albums/',
              name: 'albums',
              isDirectory: true,
            ),
            WebDavRemoteEntry(
              path: '/cover.jpg',
              name: 'cover.jpg',
              isDirectory: false,
            ),
          ],
          '/albums/': const [
            WebDavRemoteEntry(
              path: '/albums/summer/',
              name: 'summer',
              isDirectory: true,
            ),
          ],
          '/albums/summer/': const [],
        },
      );

      final folders = await WebDavSyncService.listAvailableFolders(
        const WebDavSourceConfig(url: 'https://cloud.example.com/s/abc123'),
        clientFactory: ({
          required String webDavUrl,
          required String user,
          required String password,
          bool allowInvalidCertificate = false,
        }) => client,
      );

      expect(folders.map((folder) => folder.path), ['', 'albums', 'albums/summer']);
      expect(folders.map((folder) => folder.depth), [0, 1, 2]);
    });

    test('sync downloads root and nested images with relative paths', () async {
      final modifiedAt = DateTime(2026, 5, 18, 12, 0);
      final client = FakeWebDavRemoteClient(
        directories: {
          '/': [
            WebDavRemoteEntry(
              path: '/root.jpg',
              name: 'root.jpg',
              isDirectory: false,
              modifiedAt: modifiedAt,
            ),
            const WebDavRemoteEntry(
              path: '/albums/',
              name: 'albums',
              isDirectory: true,
            ),
          ],
          '/albums/': const [
            WebDavRemoteEntry(
              path: '/albums/nested.png',
              name: 'nested.png',
              isDirectory: false,
            ),
            WebDavRemoteEntry(
              path: '/albums/notes.txt',
              name: 'notes.txt',
              isDirectory: false,
            ),
          ],
        },
      );

      final service = WebDavSyncService.fromPublicLink(
        'https://cloud.example.com/s/abc123',
        storageProvider,
        clientFactory: ({
          required String webDavUrl,
          required String user,
          required String password,
          bool allowInvalidCertificate = false,
        }) => client,
      );

      await service.sync();

      final rootFile = File('${tempDir.path}/root.jpg');
      final nestedFile = File('${tempDir.path}/albums/nested.png');
      expect(await rootFile.exists(), isTrue);
      expect(await nestedFile.exists(), isTrue);
      expect(File('${tempDir.path}/albums/notes.txt').existsSync(), isFalse);
        expect(
          client.downloadedPaths,
          unorderedEquals(['/root.jpg', '/albums/nested.png']),
        );
      expect(await rootFile.lastModified(), modifiedAt);
    });

      test('sync logs download progress counts for pending files only', () async {
        final existingFile = File('${tempDir.path}/already-here.jpg');
        await existingFile.writeAsString('existing');

        final client = FakeWebDavRemoteClient(
          directories: {
            '/': const [
              WebDavRemoteEntry(
                path: '/already-here.jpg',
                name: 'already-here.jpg',
                isDirectory: false,
              ),
              WebDavRemoteEntry(
                path: '/first.jpg',
                name: 'first.jpg',
                isDirectory: false,
              ),
              WebDavRemoteEntry(
                path: '/second.jpg',
                name: 'second.jpg',
                isDirectory: false,
              ),
            ],
          },
        );

        final service = WebDavSyncService.fromPublicLink(
          'https://cloud.example.com/s/abc123',
          storageProvider,
          clientFactory: ({
            required String webDavUrl,
            required String user,
            required String password,
            bool allowInvalidCertificate = false,
          }) => client,
        );

        final recordedMessages = <String>[];
        Logger.root.level = Level.ALL;
        final subscription = Logger.root.onRecord.listen((record) {
          if (record.loggerName == 'WebDavSyncService') {
            recordedMessages.add(record.message);
          }
        });

        try {
          await service.sync();
        } finally {
          await subscription.cancel();
        }

        expect(client.downloadedPaths, ['/first.jpg', '/second.jpg']);
        expect(
          recordedMessages,
          containsAllInOrder([
            'Downloading 1/2...',
            'Downloading 2/2...',
          ]),
        );
      });

    test('sync only downloads images from selected folders', () async {
      final client = FakeWebDavRemoteClient(
        directories: {
          '/': const [
            WebDavRemoteEntry(
              path: '/root.jpg',
              name: 'root.jpg',
              isDirectory: false,
            ),
            WebDavRemoteEntry(
              path: '/albums/',
              name: 'albums',
              isDirectory: true,
            ),
          ],
          '/albums/': const [
            WebDavRemoteEntry(
              path: '/albums/pick-me.jpg',
              name: 'pick-me.jpg',
              isDirectory: false,
            ),
            WebDavRemoteEntry(
              path: '/albums/sub/',
              name: 'sub',
              isDirectory: true,
            ),
          ],
          '/albums/sub/': const [
            WebDavRemoteEntry(
              path: '/albums/sub/skip-me.jpg',
              name: 'skip-me.jpg',
              isDirectory: false,
            ),
          ],
        },
      );

      final service = WebDavSyncService.fromPublicLink(
        'https://cloud.example.com/s/abc123',
        storageProvider,
        clientFactory: ({
          required String webDavUrl,
          required String user,
          required String password,
          bool allowInvalidCertificate = false,
        }) => client,
        sourceConfig: const WebDavSourceConfig(
          url: 'https://cloud.example.com/s/abc123',
          folderSyncMode: WebDavFolderSyncMode.selectedFolders,
          selectedFolders: ['albums'],
        ),
      );

      await service.sync();

      expect(File('${tempDir.path}/root.jpg').existsSync(), isFalse);
      expect(File('${tempDir.path}/albums/pick-me.jpg').existsSync(), isTrue);
      expect(File('${tempDir.path}/albums/sub/skip-me.jpg').existsSync(), isFalse);
      expect(client.downloadedPaths, ['/albums/pick-me.jpg']);
    });

    group('catalog reconciliation', () {
      late PhotoDao catalog;
      late FakeWebDavRemoteClient client;
      late File local;
      late File orphan;
      late List<WebDavRemoteEntry> root;
      late Map<String, List<int>> contents;
      late bool current;
      final date = DateTime.utc(2026, 1, 2, 12);
      const config = WebDavSourceConfig(url: 'https://cloud.example.com/s/abc');
      const folder = WebDavRemoteEntry(
        path: '/album/',
        name: 'album',
        isDirectory: true,
      );

      WebDavSyncService service([WebDavSourceConfig source = config]) =>
          WebDavSyncService.fromConfig(
            source,
            storageProvider,
            catalog: catalog,
            sourceKey: 'active',
            isCurrent: () => current,
            validateDownload: (_) async {}, // Metadata tests use text payloads.
            clientFactory:
                ({
                  required String webDavUrl,
                  required String user,
                  required String password,
                  bool allowInvalidCertificate = false,
                }) => client,
          );

      WebDavRemoteEntry version({
        String tag = 'a',
        DateTime? time,
        int size = 3,
      }) => WebDavRemoteEntry(
        path: '/p.jpg',
        name: 'p.jpg',
        isDirectory: false,
        sizeBytes: size,
        modifiedAt: time ?? date,
        etag: tag,
      );

      setUp(() async {
        catalog = PhotoDao(sqlite3.openInMemory());
        addTearDown(catalog.close);
        current = true;
        local = File('${tempDir.path}/p.jpg');
        orphan = await File('${tempDir.path}/old.jpg').writeAsString('offline');
        root = [version()];
        contents = {'/p.jpg': utf8.encode('new')};
        client = FakeWebDavRemoteClient(
          directories: {'/': root},
          fileContents: contents,
        );
      });

      test('listed empty images do not block later downloads or repairs', () async {
        await local.writeAsBytes([]);
        root[0] = version(size: 0);
        contents['/p.jpg'] = [];
        root.add(const WebDavRemoteEntry(
          path: '/q.jpg', name: 'q.jpg', isDirectory: false, sizeBytes: 0,
        ));
        contents['/q.jpg'] = [];
        root.add(const WebDavRemoteEntry(
          path: '/z.jpg', name: 'z.jpg', isDirectory: false, sizeBytes: 3,
        ));
        contents['/z.jpg'] = utf8.encode('end');
        await service().sync(
          deleteOrphanedFiles: true,
          onProgress: (progress) => expect(progress.totalFiles, 1),
        );
        expect(client.downloadedPaths, ['/z.jpg']);
        expect(await local.length(), 0);
        expect(catalog.find('active', 'p.jpg'), isNull);
        expect(File('${tempDir.path}/q.jpg').existsSync(), isFalse);
        expect(File('${tempDir.path}/z.jpg').readAsStringSync(), 'end');
        expect(orphan.existsSync(), isFalse);

        root[0] = version(tag: 'fixed');
        contents['/p.jpg'] = utf8.encode('new');
        await service().sync();
        expect(client.downloadedPaths, ['/z.jpg', '/p.jpg']);
        expect(await local.readAsString(), 'new');
        expect(catalog.find('active', 'p.jpg')!.etag, 'fixed');
      });

      test('a zero-byte listing protects a good copy during cleanup', () async {
        await service().sync();
        root[0] = version(tag: 'empty', size: 0);
        contents['/p.jpg'] = [];
        await service().sync(deleteOrphanedFiles: true);
        expect(client.downloadedPaths, ['/p.jpg']);
        expect(await local.readAsString(), 'new');
        expect(catalog.find('active', 'p.jpg')!.etag, 'a');
        expect(orphan.existsSync(), isFalse);
      });

      for (final size in <int?>[null, 3]) {
        test('unexpected empty GET fails safely (listed size: $size)', () async {
          await service().sync();
          root[0] = WebDavRemoteEntry(
            path: '/p.jpg', name: 'p.jpg', isDirectory: false,
            sizeBytes: size, etag: 'b',
          );
          contents['/p.jpg'] = [];
          await expectLater(
            service().sync(deleteOrphanedFiles: true),
            throwsA(isA<WebDavSyncException>()),
          );
          expect(await local.readAsString(), 'new');
          expect(catalog.find('active', 'p.jpg')!.etag, 'a');
          expect(orphan.existsSync(), isTrue);
        });
      }

      test('invalid replacements preserve the last decoded PNG and catalog', () async {
        WebDavRemoteEntry png(String tag, int? size) => WebDavRemoteEntry(
          path: '/p.png',
          name: 'p.png',
          isDirectory: false,
          sizeBytes: size,
          modifiedAt: date,
          etag: tag,
        );
        WebDavSyncService sync() => WebDavSyncService.fromConfig(
          config,
          storageProvider,
          catalog: catalog,
          sourceKey: 'active',
          clientFactory: ({
            required String webDavUrl,
            required String user,
            required String password,
            bool allowInvalidCertificate = false,
          }) => client,
        );

        root[0] = png('good', _png.length);
        contents['/p.png'] = _png;
        await sync().sync();
        final file = File('${tempDir.path}/p.png');
        final firstSeen = catalog.firstSeenAt('active', 'p.png');
        for (final (entry, bytes) in [
          (png('corrupt', _png.length), List<int>.filled(_png.length, 0)),
          (png('html', null), utf8.encode('<html>Please sign in</html>')),
        ]) {
          root[0] = entry;
          contents['/p.png'] = bytes;
          final attempt = sync();
          await expectLater(
            attempt.sync(deleteOrphanedFiles: true),
            throwsA(isA<WebDavSyncException>()),
          );
          expect(attempt.changedPaths, isEmpty);
          expect(await file.readAsBytes(), _png);
          final known = catalog.find('active', 'p.png')!;
          expect(known.etag, 'good');
          expect(known.remoteSize, _png.length);
          expect(known.remoteModifiedAt, date);
          expect(catalog.firstSeenAt('active', 'p.png'), firstSeen);
          expect(
            tempDir.listSync().map((e) => e.path),
            unorderedEquals([file.path, orphan.path]),
          );
        }
        expect(client.downloadedPaths, hasLength(3));
      });

      test(
        'adopts an existing file, tracks changes and preserves discovery',
        () async {
          await local.writeAsString('old');
          await local.setLastModified(date);
          catalog.observe([
            CatalogPhoto(
              source: 'active',
              key: 'p.jpg',
              sizeBytes: 3,
              modifiedAt: date,
            ),
          ]);
          final firstSeen = catalog.firstSeenAt('active', 'p.jpg');
          await service().sync();
          expect(catalog.find('active', 'p.jpg')!.etag, 'a');
          expect(client.downloadedPaths, isEmpty);

          root[0] = version(tag: 'b');
          await service().sync();
          expect(await local.readAsString(), 'new');
          await service().sync();
          expect(client.downloadedPaths, hasLength(1));
          final later = date.add(const Duration(seconds: 1));
          root[0] = version(tag: 'b', time: later);
          await service().sync();
          expect((await local.lastModified()).toUtc(), later);
          contents['/p.jpg'] = utf8.encode('longer');
          root[0] = version(tag: 'b', time: later, size: 6);
          await service().sync();
          expect(client.downloadedPaths, hasLength(3));
          expect(catalog.find('active', 'p.jpg')!.remoteSize, 6);
          await local.writeAsString('short');
          await service().sync();
          await local.delete();
          await service().sync();
          expect(client.downloadedPaths, hasLength(5));
          expect(catalog.firstSeenAt('active', 'p.jpg'), firstSeen);
        },
      );

      test(
        'empty remote cleans migrated and synced items only when enabled',
        () async {
          await service().sync();
          final photo = CatalogPhoto(
            source: 'other',
            key: 'p.jpg',
            sizeBytes: 3,
            modifiedAt: date,
          );
          catalog.observe([photo]);
          root.clear();
          await service().sync();
          expect(orphan.existsSync(), isTrue);
          expect(local.existsSync(), isTrue);
          expect(catalog.find('active', 'p.jpg'), isNotNull);
          await service().sync(deleteOrphanedFiles: true);
          expect(orphan.existsSync(), isFalse);
          expect(local.existsSync(), isFalse);
          expect(catalog.find('active', 'p.jpg'), isNull);
          expect(catalog.find('other', 'p.jpg'), isNotNull);
        },
      );

      for (final failure in ['throw', 'truncated', 'invalidated']) {
        test(
          '$failure after writing keeps previous file, metadata and orphan',
          () async {
            await service().sync();
            root[0] = version(tag: 'b');
            contents['/p.jpg'] = utf8.encode(
              failure == 'truncated' ? 'x' : 'two',
            );
            client.afterWrite = () {
              expect(local.readAsStringSync(), 'new');
              if (failure == 'throw') throw const SocketException('offline');
              if (failure == 'invalidated') current = false;
            };
            final attempt = service().sync(deleteOrphanedFiles: true);
            if (failure == 'invalidated') {
              await attempt;
            } else {
              await expectLater(attempt, throwsA(isA<WebDavSyncException>()));
            }
            expect(await local.readAsString(), 'new');
            expect(catalog.find('active', 'p.jpg')!.etag, 'a');
            expect(
              tempDir.listSync().map((e) => e.path),
              unorderedEquals([orphan.path, local.path]),
            );
          },
        );
      }

      test('invalidation on last progress event prevents cleanup', () async {
        await service().sync(
          deleteOrphanedFiles: true,
          onProgress: (progress) {
            if (progress.completedFiles == progress.totalFiles) current = false;
          },
        );
        expect(current, isFalse);
        expect(orphan.existsSync(), isTrue);
      });

      test('deselected images stay until cleanup is enabled', () async {
        await service().sync();
        final selected = config.copyWith(
          folderSyncMode: WebDavFolderSyncMode.selectedFolders,
          selectedFolders: ['album'],
        );
        root.add(folder);
        root[0] = version(tag: 'changed');
        await service(selected).sync();
        expect(catalog.find('active', 'p.jpg')!.etag, 'a');
        expect(local.existsSync(), isTrue);
        await service(selected).sync(deleteOrphanedFiles: true);
        expect(local.existsSync(), isFalse);
        expect(catalog.find('active', 'p.jpg'), isNull);
        expect(client.downloadedPaths, hasLength(1));
      });

      test('failed subtree or unsafe child prevents all cleanup', () async {
        root.add(folder);
        client.failedDirectory = '/album/';
        await expectLater(
          service().sync(deleteOrphanedFiles: true),
          throwsA(isA<WebDavSyncException>()),
        );
        expect(client.downloadedPaths, isEmpty);
        expect(orphan.existsSync(), isTrue);
        root[1] = const WebDavRemoteEntry(
          path: '/../p.jpg',
          name: '../p.jpg',
          isDirectory: false,
        );
        await expectLater(
          service().sync(deleteOrphanedFiles: true),
          throwsA(isA<WebDavSyncException>()),
        );
        expect(client.downloadedPaths, isEmpty);
        expect(orphan.existsSync(), isTrue);
      });

      test(
        'symlink into another source is never used for download or cleanup',
        () async {
          final other = await Directory.systemTemp.createTemp('other_source_');
          addTearDown(() => other.delete(recursive: true));
          final original = await File(
            '${other.path}/p.jpg',
          ).writeAsString('other');
          await Link('${tempDir.path}/album').create(other.path);
          client = FakeWebDavRemoteClient(
            directories: {
              '/': [folder],
              '/album/': const [
                WebDavRemoteEntry(
                  path: '/album/p.jpg',
                  name: 'p.jpg',
                  isDirectory: false,
                  sizeBytes: 3,
                ),
              ],
            },
          );
          await expectLater(
            service().sync(deleteOrphanedFiles: true),
            throwsA(isA<WebDavSyncException>()),
          );
          expect(client.downloadedPaths, isEmpty);
          expect(await original.readAsString(), 'other');
          expect(orphan.existsSync(), isTrue);
        },
      );

      test('no selection is not a successful empty scan', () async {
        final none = config.copyWith(
          folderSyncMode: WebDavFolderSyncMode.selectedFolders,
        );
        await expectLater(
          service(none).sync(deleteOrphanedFiles: true),
          throwsA(isA<WebDavSyncException>()),
        );
        expect(orphan.existsSync(), isTrue);
        await service(
          none.copyWith(selectedFolders: ['']),
        ).sync(deleteOrphanedFiles: true);
        expect(local.existsSync(), isTrue);
        expect(orphan.existsSync(), isFalse);
      });
    });

    test('sync deletes orphaned files using relative paths', () async {
      final orphanFile = File('${tempDir.path}/albums/orphan.jpg');
      await orphanFile.parent.create(recursive: true);
      await orphanFile.writeAsString('orphan');
      final keepFile = File('${tempDir.path}/albums/keep.jpg');
      await keepFile.writeAsString('old');
      final orphanRootFile = File('${tempDir.path}/root.jpg');
      await orphanRootFile.writeAsString('orphan-root');

      final client = FakeWebDavRemoteClient(
        directories: {
          '/': const [
            WebDavRemoteEntry(
              path: '/albums/',
              name: 'albums',
              isDirectory: true,
            ),
          ],
          '/albums/': const [
            WebDavRemoteEntry(
              path: '/albums/keep.jpg',
              name: 'keep.jpg',
              isDirectory: false,
            ),
          ],
        },
      );

      final service = WebDavSyncService.fromPublicLink(
        'https://cloud.example.com/s/abc123',
        storageProvider,
        clientFactory: ({
          required String webDavUrl,
          required String user,
          required String password,
          bool allowInvalidCertificate = false,
        }) => client,
      );

      await service.sync(deleteOrphanedFiles: true);

      expect(keepFile.existsSync(), isTrue);
      expect(orphanFile.existsSync(), isFalse);
      expect(orphanRootFile.existsSync(), isFalse);
    });
  });
}