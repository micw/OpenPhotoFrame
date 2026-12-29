import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' show Image, encodeJpg;
import 'package:logging/logging.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/infrastructure/services/icloud_album_source_config.dart';
import 'package:open_photo_frame/infrastructure/services/icloud_album_sync_service.dart';

const _legacy = 'https://www.icloud.com/sharedalbum/#legacy';
const _legacyPath = 'https://www.icloud.com/photos/legacy';
const _cloudKit = 'https://photos.icloud.com/shared/album/new-album';
const _cloudKitSecond = 'https://photos.icloud.com/shared/album/other-album';
const _credential = 'fake private & credential';
final _jpeg = encodeJpg(Image(width: 2, height: 2));

void main() {
  test('parses both backends and round-trips mixed configuration', () {
    final config = ICloudAlbumSourceConfig.fromLinkText('''
      # Full-line comment
      $_legacy # Legacy inline comment
      $_legacyPath
      $_cloudKit/?locale=en#view
    ''');
    expect(config.isValid, isTrue);
    expect(config.albums.map((album) => album.target?.backend), [
      ICloudAlbumBackend.sharedStreams,
      ICloudAlbumBackend.sharedStreams,
      ICloudAlbumBackend.cloudKit,
    ]);
    expect(config.albums.map((album) => album.token), [
      'legacy',
      'legacy',
      'new-album',
    ]);
    expect(
      ICloudAlbumSourceConfig.fromMap(config.toMap()).linksText,
      config.linksText,
    );
    expect(ICloudAlbumSourceConfig.fromMap({'album_url': _legacy}).toMap(), {
      'album_url': _legacy,
    });
    expect(
      ICloudAlbumSourceConfig.fromMap({
        'album_urls': ['# comment', _legacy, _cloudKit],
      }).isValid,
      isTrue,
    );
    expect(
      const IcloudAlbumLink('https://www.icloud.com/photos/#legacy').isValid,
      isTrue,
    );
    expect(
      const IcloudAlbumLink('https://www.icloud.com/photos/path#legacy').token,
      'legacy',
    );
    expect(const IcloudAlbumLink('$_cloudKit#view').token, 'new-album');
    for (final url in [
      'https://icloud.com.example.org/photos/foo',
      'http://photos.icloud.com/shared/album/foo',
      'https://photos.icloud.com/shared/album/foo/extra',
      'https://photos.icloud.com/shared/album/#foo',
      'https://www.icloud.com/photos/foo%2Fbar',
    ]) {
      expect(
        ICloudAlbumSourceConfig.fromLinkText('$_legacy\n$url').isValid,
        isFalse,
        reason: url,
      );
    }
  });

  late Directory dir;
  late _AppleFixture apple;
  late Dio dio;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('icloud-sync-test-');
    apple = _AppleFixture();
    dio = Dio()..httpClientAdapter = apple;
  });

  tearDown(() async {
    dio.close();
    await dir.delete(recursive: true);
  });

  Future<void> sync(String links, {bool deleteOrphans = false}) {
    return ICloudAlbumSyncService(
      config: ICloudAlbumSourceConfig.fromLinkText(links),
      storageProvider: _TestStorage(dir),
      dio: dio,
    ).sync(deleteOrphanedFiles: deleteOrphans);
  }

  Future<List<File>> photos() async => (await dir.list().toList())
      .whereType<File>()
      .where((f) => f.path.endsWith('.jpg'))
      .toList();

  Future<void> cached(String key, {bool sidecar = true}) async {
    await File('${dir.path}/$key.jpg').writeAsString('cached: $key');
    if (sidecar) {
      await File('${dir.path}/$key.jpg.key').writeAsString('cached checksum');
    }
  }

  test(
    'syncs a mix and preserves legacy filenames, selection and duplicate checksums',
    () async {
      apple.legacyPhotos = [_legacyRecord('guid-a'), _legacyRecord('guid-b')];
      apple.legacyItems = {
        'same-big-checksum': {
          'url_location': 'legacy.icloud.com',
          'url_path': '/big.jpg',
        },
        'small-checksum': {'url': 'https://legacy.icloud.com/small.jpg'},
      };
      apple.pages = {
        'zone-a': [
          _page([_asset('photo', 'master', medium: 'edited')], next: 'next'),
          _page([_master('master', medium: 'medium')]),
        ],
      };
      await sync('$_legacy\n$_cloudKit');
      expect(await File('${dir.path}/guid-a.jpg').exists(), isTrue);
      expect(await File('${dir.path}/guid-b.jpg').exists(), isTrue);
      expect(
        await File('${dir.path}/guid-a.jpg.key').readAsString(),
        'same-big-checksum',
      );
      expect(
        apple.downloads.map((uri) => uri.path),
        unorderedEquals(['/edited/photo.jpg', '/big.jpg', '/big.jpg']),
      );
      expect(apple.queryBodies.map((body) => body['continuationMarker']), [
        null,
        'next',
      ]);
      expect(
        apple.requests.where((r) => r.uri.host == 'sharedstreams.icloud.com'),
        hasLength(1),
      );
      expect(
        apple.requests.where(
          (r) => r.uri.host == 'p42-sharedstreams.icloud.com',
        ),
        hasLength(2),
      );
      expect(await photos(), hasLength(3));

      apple.downloads.clear();
      await sync('$_legacyPath\n$_cloudKit');
      expect(apple.downloads, isEmpty);
    },
  );

  test('album rows preserve descriptions and switches across both editors', () {
    final old = ICloudAlbumSourceConfig.fromMap({
      'album_urls': ['$_legacy # Travel #2026', _cloudKit],
    });
    final rows = old.albums.map((a) => a.toRow()).toList();
    expect(rows.first, {
      'url': _legacy,
      'description': 'Travel #2026',
      'enabled': true,
    });
    rows.first['enabled'] = false;
    final saved = ICloudAlbumSourceConfig.fromMap({'albums': rows}).toMap();
    final reloaded = ICloudAlbumSourceConfig.fromMap(saved);
    expect(reloaded.enabledAlbums.single.url, _cloudKit);
    expect(
      ICloudAlbumSourceConfig.fromLinkText(reloaded.linksText).toMap(),
      saved,
    );
  });

  test('all albums disabled skips requests and orphan cleanup', () async {
    await cached('paused');
    await sync('! $_legacy\n! $_cloudKit', deleteOrphans: true);
    expect(apple.requests, isEmpty);
    expect(await photos(), hasLength(1));
  });

  test('small photos without a Medium JPEG use the original', () async {
    Map<String, Object?> sized(
      Map<String, Object?> record,
      String resource,
      int width,
      int height, {
      String type = 'public.jpeg',
      bool edited = false,
    }) {
      final name = record['recordName'];
      Map<String, Object?> file(String kind) => _field({
        'downloadURL':
            'https://cvws-h2.icloud-content.com/$name-$kind/'
            r'${f}',
        'fileChecksum': '$name-$kind',
      });
      (record['fields'] as Map<String, Object?>).addAll({
        if (edited) 'adjustmentType': _field('com.apple.photo'),
        '${resource}Res': file('full'),
        '${resource}FileType': _field(type),
        '${resource}Width': _field(width),
        '${resource}Height': _field(height),
        'resJPEGThumbRes': file('thumb'),
        'resJPEGThumbFileType': _field('public.jpeg'),
      });
      return record;
    }

    apple.pages = {
      'zone-a': [
        _page([
          sized(_master('jpeg'), 'resOriginal', 2048, 1536),
          _asset('a', 'jpeg'),
          sized(
            _master('heic'),
            'resOriginal',
            640,
            480,
            type: 'public.heic',
          ),
          _asset('b', 'heic'),
          sized(_master('has-medium', medium: 'medium'), 'resOriginal', 9, 9),
          _asset('c', 'has-medium'),
          // Large photos wait for their Medium JPEG.
          sized(_master('large'), 'resOriginal', 2049, 1536),
          _asset('d', 'large'),
          sized(_master('before-edit'), 'resOriginal', 800, 600),
          sized(
            _asset('edited', 'before-edit'),
            'resJPEGFull',
            700,
            600,
            edited: true,
          ),
          sized(_master('before-edit-2'), 'resOriginal', 800, 600),
          (_asset('no-edited-file', 'before-edit-2')
            ..['fields'] = {
              'masterRef': _field({'recordName': 'before-edit-2'}),
              'adjustmentType': _field('com.apple.photo'),
            }),
        ]),
      ],
    };
    await sync(_cloudKit);
    expect(
      apple.downloads.map((uri) => uri.pathSegments.first),
      unorderedEquals(['jpeg-full', 'heic-thumb', 'medium', 'edited-full']),
    );
    expect(await photos(), hasLength(4));
  });

  test('downloads only Medium JPEG, including Live Photo stills', () async {
    apple.pages = {
      'zone-a': [
        _page([
          _master('still', medium: 'medium'),
          _asset(
            'live',
            'still',
            medium: 'unsupported',
            fileType: 'public.heic',
          ),
          _master('no-jpeg'),
          _asset('skip', 'no-jpeg'),
          _master(
            'bad-host',
            medium: 'unsafe',
            host: 'icloud-content.com.example.org',
          ),
          _asset('unsafe', 'bad-host'),
          _master(
            'video-master',
            medium: 'video',
            type: 'com.apple.quicktime-movie',
          ),
          _asset('movie', 'video-master', duration: 4),
        ]),
      ],
    };
    await sync(_cloudKit);
    expect(apple.downloads.map((uri) => uri.path), ['/medium/photo.jpg']);
    expect(
      (await photos()).single.uri.pathSegments.last,
      startsWith('icloud-ck-'),
    );
    final cdn = apple.requests.singleWhere(
      (options) => options.method == 'GET',
    );
    expect(cdn.followRedirects, isFalse);
    expect(cdn.uri.queryParameters, {'signature': 'fake-signature'});
    expect(cdn.headers.containsKey('Origin'), isFalse);
  });

  test(
    'scopes cache identity by zone and deduplicates links to the same zone',
    () async {
      apple.pages = {
        'zone-a': [
          _page([
            _master('master', medium: 'first'),
            _asset('same-id', 'master'),
          ]),
        ],
        'zone-b': [
          _page([
            _master('master', medium: 'second'),
            _asset('same-id', 'master'),
          ]),
        ],
      };
      await sync('$_cloudKit\n$_cloudKit?duplicate=yes\n$_cloudKitSecond');
      expect(await photos(), hasLength(2));
      expect(
        apple.downloads.map((uri) => uri.path),
        unorderedEquals(['/first/photo.jpg', '/second/photo.jpg']),
      );
    },
  );

  test(
    'keeps cache when Medium JPEG is missing or replacement fails',
    () async {
      void setPhoto(String? medium) {
        apple.pages = {
          'zone-a': [
            _page([
              _master('master', medium: medium),
              _asset('photo', 'master'),
            ]),
          ],
        };
      }

      setPhoto('old');
      await sync(_cloudKit);
      final photo = (await photos()).single;
      final sidecar = File('${photo.path}.key');
      final original = await photo.readAsBytes();
      expect(await sidecar.readAsString(), 'old');

      setPhoto(null);
      await sync(_cloudKit, deleteOrphans: true);
      expect(await photo.readAsBytes(), original);
      expect(apple.downloads, hasLength(1));

      setPhoto('new');
      for (final response in [
        ResponseBody.fromString('not a jpeg', 200),
        ResponseBody.fromBytes(_jpeg.sublist(0, _jpeg.length - 2), 200),
        ResponseBody.fromBytes([0xff, 0xd8, 0xff, 0xe0, 0xff, 0xd9], 200),
        _json({}, 403),
        _json({}, 302),
      ]) {
        apple.nextDownload = response;
        await sync(_cloudKit, deleteOrphans: true);
        expect(await photo.readAsBytes(), original);
        expect(await sidecar.readAsString(), 'old');
        expect(await File('${photo.path}.part').exists(), isFalse);
      }
      await sync(_cloudKit, deleteOrphans: true);
      expect(await sidecar.readAsString(), 'new');
    },
  );

  test(
    'a checksum staging failure preserves the existing cache pair',
    () async {
      apple.legacyPhotos = [_legacyRecord('legacy-photo')];
      apple.legacyItems = {
        'same-big-checksum': {
          'url': 'https://legacy.icloud.com/replacement.jpg',
        },
      };
      await cached('legacy-photo');
      final photo = File('${dir.path}/legacy-photo.jpg');
      final sidecar = File('${photo.path}.key');
      await Directory('${sidecar.path}.part').create();

      await sync(_legacy);

      expect(await photo.readAsString(), 'cached: legacy-photo');
      expect(await sidecar.readAsString(), 'cached checksum');
      expect(await File('${photo.path}.part').exists(), isFalse);
    },
  );

  test('an unreadable checksum is a cache miss and sync continues', () async {
    apple.legacyPhotos = [_legacyRecord('first'), _legacyRecord('second')];
    apple.legacyItems = {
      'same-big-checksum': {'url': 'https://legacy.icloud.com/replacement.jpg'},
    };
    await cached('first');
    final firstKey = File('${dir.path}/first.jpg.key');
    await firstKey.writeAsBytes([0xff]);

    await sync(_legacy);

    expect(apple.downloads, hasLength(2));
    expect(await firstKey.readAsString(), 'same-big-checksum');
    expect(
      await File('${dir.path}/second.jpg.key').readAsString(),
      'same-big-checksum',
    );
  });

  test(
    'an unrecognized legacy type keeps its photo in the mixed inventory',
    () async {
      await cached('legacy-photo');
      await cached('removed-photo');
      apple.legacyPhotos = [
        {'photoGuid': 'legacy-photo', 'type': ''},
      ];
      apple.pages = {
        'zone-a': [
          _page([
            _master('master', medium: 'medium'),
            _asset('photo', 'master'),
          ]),
        ],
      };

      await sync('$_legacy\n$_cloudKit', deleteOrphans: true);

      expect(await File('${dir.path}/legacy-photo.jpg').exists(), isTrue);
      expect(await File('${dir.path}/removed-photo.jpg').exists(), isFalse);
      expect(apple.downloads.map((uri) => uri.path), ['/medium/photo.jpg']);
    },
  );

  test(
    'malformed legacy listing does not block CloudKit or permit cleanup',
    () async {
      await cached('legacy-orphan');
      apple.legacyPhotos = null;
      apple.pages = {
        'zone-a': [
          _page([
            _master('master', medium: 'medium'),
            _asset('photo', 'master'),
          ]),
        ],
      };
      await sync('$_legacy\n$_cloudKit', deleteOrphans: true);
      expect(await photos(), hasLength(2));
      expect(apple.downloads, hasLength(1));
    },
  );

  test(
    'keeps legacy inventory even without usable derivatives or URLs',
    () async {
      await cached('missing-derivative');
      await cached('missing-url');
      apple.legacyPhotos = [
        {'photoGuid': 'missing-derivative'},
        _legacyRecord('missing-url'),
      ];
      apple.legacyAssetStatus = 503;
      await sync(_legacy, deleteOrphans: true);
      expect(await photos(), hasLength(2));
    },
  );

  test(
    'valid empty plus failed listing preserves cache; all empty removes owned files only',
    () async {
      final ckKey = 'icloud-ck-${'a' * 64}';
      await cached('legacy-orphan');
      await cached(ckKey, sidecar: false);
      await cached('web-upload', sidecar: false);
      await cached('webdav-photo', sidecar: false);
      apple.pages = {
        'zone-a': [
          {'serverErrorCode': 'ACCESS_DENIED'},
        ],
      };
      await sync('$_legacy\n$_cloudKit', deleteOrphans: true);
      expect(await photos(), hasLength(4));

      apple.pages = {
        'zone-a': [_page([])],
      };
      await sync('$_legacy\n$_cloudKit', deleteOrphans: true);
      expect(
        (await photos()).map((file) => file.uri.pathSegments.last),
        unorderedEquals(['web-upload.jpg', 'webdav-photo.jpg']),
      );
      expect(await File('${dir.path}/legacy-orphan.jpg.key').exists(), isFalse);
    },
  );

  test(
    'checks CloudKit responses, pagination, and partition before downloading',
    () async {
      for (final pages in <List<Map<String, Object?>>>[
        [
          {'serverErrorCode': 'INTERNAL_ERROR'},
        ],
        [
          {'records': null},
        ],
        [
          _page([_asset('photo', 'missing-master')]),
        ],
        [_page([], next: 'repeat'), _page([], next: 'repeat')],
      ]) {
        apple.pages = {'zone-a': pages};
        await expectLater(
          sync(_cloudKit),
          throwsA(isA<ICloudAlbumSyncException>()),
        );
      }
      apple.requests.clear();
      apple.partition = 'https://ckdatabasews.icloud.com.example.org';
      await expectLater(
        sync(_cloudKit),
        throwsA(isA<ICloudAlbumSyncException>()),
      );
      expect(apple.requests, hasLength(1));
      expect(apple.downloads, isEmpty);
    },
  );

  test(
    'redacts share tokens and anonymous credentials from logs and errors',
    () async {
      final logs = <String>[];
      final subscription = Logger.root.onRecord.listen(
        (record) => logs.add(record.message),
      );
      addTearDown(subscription.cancel);
      apple.queryError = true;
      try {
        await sync(_cloudKit);
        fail('A failed listing must report an error');
      } on ICloudAlbumSyncException catch (error) {
        expect(error.toString(), contains('CloudKit list request failed'));
        logs.add(error.toString());
      }
      expect(logs.join('\n'), isNot(contains('new-album')));
      expect(logs.join('\n'), isNot(contains('credential')));
      expect(logs.join('\n'), isNot(contains('publicAccessAuthToken')));
    },
  );
}

class _TestStorage implements StorageProvider {
  _TestStorage(this.dir);
  final Directory dir;

  @override
  bool get isReadOnly => false;

  @override
  Stream<void> get onDirectoryChanged => const Stream.empty();

  @override
  Future<Directory> getPhotoDirectory() async => dir;
}

Map<String, Object?> _field(Object value) => {'value': value};

Map<String, Object?> _resources(
  String? name, {
  String fileType = 'public.jpeg',
  String host = 'cvws-h2.icloud-content.com',
}) => {
  'resOriginalRes': _field({
    'downloadURL': 'https://$host/original.heic',
    'fileChecksum': 'original',
  }),
  'resJPEGThumbRes': _field({
    'downloadURL': 'https://$host/thumb.jpg',
    'fileChecksum': 'thumb',
  }),
  if (name != null) ...{
    'resJPEGMedRes': _field({
      'downloadURL':
          'https://$host/$name/'
          r'${f}?signature=fake-signature',
      'fileChecksum': name,
    }),
    'resJPEGMedFileType': _field(fileType),
  },
};

Map<String, Object?> _master(
  String name, {
  String? medium,
  String type = 'public.heic',
  String host = 'cvws-h2.icloud-content.com',
}) => {
  'recordName': name,
  'recordType': 'CPLMaster',
  'fields': {'itemType': _field(type), ..._resources(medium, host: host)},
};

Map<String, Object?> _asset(
  String name,
  String master, {
  String? medium,
  int duration = 0,
  String fileType = 'public.jpeg',
}) => {
  'recordName': name,
  'recordType': 'CPLAsset',
  'fields': {
    'masterRef': _field({'recordName': master}),
    'duration': _field(duration),
    if (medium != null) ..._resources(medium, fileType: fileType),
  },
};

Map<String, Object?> _page(
  List<Map<String, Object?>> records, {
  String? next,
}) => {'records': records, if (next != null) 'continuationMarker': next};

Map<String, Object?> _legacyRecord(String key) => {
  'photoGuid': key,
  'derivatives': {
    '1024': {'width': 1024, 'height': 800, 'checksum': 'small-checksum'},
    '1537': {'width': 1152, 'height': 1537, 'checksum': 'same-big-checksum'},
  },
};

ResponseBody _json(Object data, [int status = 200]) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

class _AppleFixture implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final queryBodies = <Map<String, dynamic>>[];
  final downloads = <Uri>[];
  String partition = 'https://p42-ckdatabasews.icloud.com:443';
  bool queryError = false;
  ResponseBody? nextDownload;
  List<Map<String, Object?>>? legacyPhotos = [];
  Map<String, Object?> legacyItems = {};
  int legacyAssetStatus = 200;
  Map<String, List<Map<String, Object?>>> pages = {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final uri = options.uri;
    if (options.method == 'GET') {
      downloads.add(uri);
      final override = nextDownload;
      nextDownload = null;
      return override ?? ResponseBody.fromBytes(_jpeg, 200);
    }
    final body = jsonDecode(options.data as String) as Map<String, dynamic>;
    if (uri.path.endsWith('/public/records/resolve')) {
      expect(uri.host, 'ckdatabasews.icloud.com');
      expect(options.followRedirects, isFalse);
      expect(options.contentType, 'text/plain');
      final shortGuid = (body['shortGUIDs'] as List).single['value'];
      final zone = shortGuid == 'other-album' ? 'zone-b' : 'zone-a';
      return _json({
        'results': [
          {
            'zoneID': {
              'zoneName': zone,
              'ownerRecordName': 'owner',
              'zoneType': 'REGULAR_CUSTOM_ZONE',
            },
            'anonymousPublicAccess': {
              'token': _credential,
              'databasePartition': partition,
            },
          },
        ],
      });
    }
    if (uri.path.endsWith('/shared/records/query')) {
      expect(uri.host, 'p42-ckdatabasews.icloud.com');
      expect(options.followRedirects, isFalse);
      expect(uri.queryParameters['publicAccessAuthToken'], _credential);
      expect(
        body['query']['recordType'],
        'CPLAssetAndMasterByAssetDateWithoutHiddenOrDeleted',
      );
      queryBodies.add(body);
      if (queryError) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          message: 'Failed URL $uri',
        );
      }
      final zone = body['zoneID']['zoneName'] as String;
      final entries = pages[zone] ?? [_page([])];
      return _json(
        body['continuationMarker'] == null ? entries.first : entries.last,
      );
    }
    if (uri.host == 'sharedstreams.icloud.com' &&
        uri.path.endsWith('/webstream')) {
      return _json({'X-Apple-MMe-Host': 'p42-sharedstreams.icloud.com'}, 330);
    }
    if (uri.host == 'p42-sharedstreams.icloud.com' &&
        uri.path.endsWith('/webstream')) {
      return _json({'photos': legacyPhotos});
    }
    if (uri.host == 'p42-sharedstreams.icloud.com' &&
        uri.path.endsWith('/webasseturls')) {
      return _json({'items': legacyItems}, legacyAssetStatus);
    }
    throw StateError('Unexpected test request');
  }

  @override
  void close({bool force = false}) {}
}
