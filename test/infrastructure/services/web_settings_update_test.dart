import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/infrastructure/services/settings_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';
import 'package:open_photo_frame/infrastructure/services/web_server_service.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PackageInfo.setMockInitialValues(
    appName: 'Open Photo Frame',
    packageName: 'test.openphotoframe',
    version: '1.12.8',
    buildNumber: '24',
    buildSignature: '',
  );

  late Directory tempDir;
  late JsonConfigService config;
  late Dio dio;
  late UpdateService updater;
  late WebServerService server;
  late Uri base;
  late HttpClient client;
  late Future<Map<String, Object?>> Function() latest;
  late List<UpdateInfo> prompts;
  late int releaseRequests;
  late List<String> installs;
  late Future<ResponseBody> Function() download;
  late Future<bool> Function() install;

  const password = 'test-password';
  final authorization =
      'Basic ${base64.encode(utf8.encode('frame:$password'))}';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('web-settings-update-');
    config = JsonConfigService(
      defaultConfigLoader: () async => '{}',
      documentsDirectoryProvider: () async => tempDir,
    );
    await config.load();
    config.webUiPassword = password;
    config.autoUpdateEnabled = false;
    config.autoUpdateSilent = true;
    prompts = [];
    releaseRequests = 0;
    installs = [];
    download = () async => ResponseBody.fromString('apk', 200);
    install = () async => true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempDir.path,
        );
    latest = () async => _release('1.12.9');
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            if (request.uri == Uri.parse('https://example.org/frame.apk')) {
              try {
                handler.resolve(
                  Response(
                    requestOptions: request,
                    statusCode: 200,
                    data: await download(),
                  ),
                );
              } catch (error) {
                handler.reject(
                  DioException(requestOptions: request, error: error),
                );
              }
              return;
            }
            expect(request.uri.host, 'api.github.com');
            expect(
              request.uri.path,
              '/repos/ferni7/OpenPhotoFrame/releases/latest',
            );
            releaseRequests++;
            try {
              handler.resolve(
                Response(requestOptions: request, data: await latest()),
              );
            } catch (error) {
              handler.reject(
                DioException(requestOptions: request, error: error),
              );
            }
          },
        ),
      );
    updater = UpdateService(
      configProvider: config,
      dio: dio,
      isAndroid: true,
      installApk: (path) {
        installs.add(File(path).readAsStringSync());
        return install();
      },
    )..onUpdateAvailable = prompts.add;
    server = WebServerService(
      configProvider: config,
      photoService: _UnusedPhotoService(),
      storageProvider: _UnusedStorageProvider(),
      updateService: updater,
      settingsService: SettingsService(config: config, store: config),
    );
    await server.start(address: InternetAddress.loopbackIPv4, listenPort: 0);
    base = Uri(scheme: 'http', host: '127.0.0.1', port: server.boundPort!);
    client = _RealHttpClient().createHttpClient(null);
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    updater.dispose();
    dio.close();
    config.dispose();
    await tempDir.delete(recursive: true);
  });

  Future<({int code, String body, HttpHeaders headers})> request(
    String method,
    String path, {
    bool authenticate = true,
    String? origin,
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final req = await client.openUrl(method, base.resolve(path));
    if (authenticate) {
      req.headers.set(HttpHeaders.authorizationHeader, authorization);
    }
    if (origin != null) req.headers.set('origin', origin);
    headers.forEach(req.headers.set);
    if (body != null) req.write(body);
    final res = await req.close();
    return (
      code: res.statusCode,
      body: await utf8.decodeStream(res),
      headers: res.headers,
    );
  }

  test(
    'web settings shows the installed version and a manual update button',
    () async {
      final page = await request('GET', '/');
      expect(page.code, 200);
      expect(page.body, contains('<h1>Open Photo Frame 1.12.8</h1>'));
      expect(page.body, contains('Check for updates</button>'));
      expect('class="btn-p save"'.allMatches(page.body), hasLength(2));
      expect(page.body, isNot(contains('onclick=')));
      expect(page.body, isNot(contains('<style>')));
      expect(page.body, isNot(contains('@@')));
      expect(
        page.body,
        contains('id="slide-dur" min="10" max="3600" step="10">'),
      );
      expect(page.body, contains('min="0.5" max="5.0" step="0.1"> s'));
      expect(page.body, contains('<span>Sync timeout<small'));
      expect(
        page.body,
        contains('<option value="landscapeLeft">Landscape (left)</option>'),
      );
      expect(page.body, contains('value=""> App Folder</label>'));
      expect(page.body, contains('data-device-photos="Device Photos"'));
      expect(releaseRequests, 0);
    },
  );

  test('serves only the page files, with their types', () async {
    for (final (path, type) in [
      ('/', 'text/html; charset=utf-8'),
      ('/settings.css', 'text/css; charset=utf-8'),
      ('/settings.js', 'text/javascript; charset=utf-8'),
      ('/browser.js', 'text/javascript; charset=utf-8'),
    ]) {
      final file = await request('GET', path);
      expect(file.code, 200, reason: path);
      expect(file.headers.value('content-type'), type);
      expect(file.headers.value('cache-control'), 'no-store');
      expect(
        file.headers.value('content-security-policy'),
        contains("script-src 'self';"),
      );
      expect((await request('GET', path, authenticate: false)).code, 401);
    }
    for (final path in [
      '/index.html',
      '/album_preview.html',
      '/config.json',
      '/%2e%2e/config.json',
      '/settings.js/',
    ]) {
      expect((await request('GET', path)).code, 404, reason: path);
    }
  });

  test(
    'requires authentication and rejects checks from a different origin',
    () async {
      final noAuth = await request(
        'POST',
        '/api/update/check',
        authenticate: false,
      );
      expect(noAuth.code, 401);
      final foreign = await request(
        'POST',
        '/api/update/check',
        origin: 'http://other.example',
      );
      expect(foreign.code, 403);
      final get = await request('GET', '/api/update/check');
      expect(get.code, 404);
      expect(releaseRequests, 0);
    },
  );

  for (final hasPassword in [true, false]) {
    test('refuses other websites, password set: $hasPassword', () async {
      config.webUiPassword = hasPassword ? password : '';
      final revision =
          (jsonDecode((await request('GET', '/api/config')).body)
              as Map)['revision'];
      final before = config.slideDurationSeconds;
      final edit = jsonEncode({
        'revision': revision,
        'changes': {'slide_duration_seconds': before + 10},
      });
      for (final origin in [
        'http://other.example',
        'http://127.0.0.1:1',
        'http://127.0.0.1',
        'null',
      ]) {
        for (final (method, path) in [
          ('POST', '/api/config'),
          ('POST', '/api/sync'),
          ('POST', '/api/photos?filename=a.jpg'),
          ('POST', '/api/update/check'),
          ('POST', '/api/update/install'),
          ('GET', '/api/update'),
          ('GET', '/api/config'),
          ('GET', '/api/log'),
          ('OPTIONS', '/api/config'),
        ]) {
          final res = await request(
            method,
            path,
            origin: origin,
            body: method == 'POST' ? edit : null,
          );
          expect(res.code, 403, reason: '$origin $method $path');
          expect(res.headers.value('access-control-allow-origin'), isNull);
        }
      }
      expect(config.slideDurationSeconds, before);
      expect(releaseRequests, 0);

      final own = await request(
        'POST',
        '/api/config',
        origin: base.origin,
        body: edit,
      );
      expect(own.code, 200, reason: own.body);
      expect(config.slideDurationSeconds, before + 10);
      final read = await request('GET', '/api/config');
      expect(read.headers.value('access-control-allow-origin'), isNull);
    });
  }

  test('without a password, refuses public names for the frame', () async {
    config.webUiPassword = '';
    Future<int> code(String host, [Map<String, String> more = const {}]) async =>
        (await request(
          'GET',
          '/api/config',
          headers: {'host': host, ...more},
        )).code;

    for (final host in [
      'other.example:8080',
      'other.example.:8080',
      'local.example',
      '192.168.0.110.other.example',
    ]) {
      expect(await code(host), 403, reason: host);
      expect(
        await code(host, {'x-forwarded-host': '192.168.0.110:8080'}),
        403,
        reason: host,
      );
    }
    for (final host in [
      '192.168.0.110:8080',
      '[fe80::1]:8080',
      'localhost:8080',
      'photoframe:8080',
      'photoframe.local:8080',
      'photoframe.lan',
    ]) {
      expect(await code(host), 200, reason: host);
    }

    config.webUiPassword = password;
    expect(await code('frame.example'), 200);
  });

  test('accepts the page behind an HTTPS proxy', () async {
    for (final headers in [
      {'host': 'frame.example'},
      {'x-forwarded-host': 'frame.example', 'x-forwarded-proto': 'https'},
    ]) {
      final res = await request(
        'POST',
        '/api/update/check',
        origin: 'https://frame.example',
        headers: headers,
      );
      expect(res.code, 200, reason: '$headers');
    }
  });

  test('metrics stay open to scrapers under any name', () async {
    final res = await request(
      'GET',
      '/metrics',
      authenticate: false,
      headers: {'host': 'frame.example'},
    );
    expect(res.code, isNot(anyOf(401, 403)));
  });

  test(
    'manual web check works with automatic updates off and only reports',
    () async {
      final available = await request(
        'POST',
        '/api/update/check',
        origin: base.origin,
      );
      expect(available.code, 200);
      expect(jsonDecode(available.body), {
        'status': 'available',
        'version': '1.12.9',
      });
      expect(prompts, isEmpty);
      expect(installs, isEmpty);
      expect(config.autoUpdateEnabled, isFalse);
      expect(releaseRequests, 1);
    },
  );

  test('distinguishes current, missing APK, and failed checks', () async {
    latest = () async => _release('1.12.8');
    final current = await request('POST', '/api/update/check');
    expect(jsonDecode(current.body), {'status': 'current'});

    latest = () async => {'tag_name': 'v1.12.9', 'assets': []};
    final unavailable = await request('POST', '/api/update/check');
    expect(jsonDecode(unavailable.body), {'status': 'unavailable'});

    latest = () async => throw const SocketException('Test network failure');
    final failed = await request('POST', '/api/update/check');
    expect(jsonDecode(failed.body), {'status': 'failed'});
    expect(prompts, isEmpty);
  });

  Future<Map<String, Object?>> installVersion(Object? version) async {
    final res = await request(
      'POST',
      '/api/update/install',
      origin: base.origin,
      body: jsonEncode({'version': version}),
    );
    return {'code': res.code, ...jsonDecode(res.body) as Map};
  }

  Future<Map<String, Object?>> updateStatus() async =>
      jsonDecode((await request('GET', '/api/update')).body)
          as Map<String, Object?>;

  Future<void> installEnds() async {
    while (updater.isInstalling) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('installs the chosen version and reports progress', () async {
    final downloading = Completer<ResponseBody>();
    download = () => downloading.future;
    expect(await updateStatus(), {
      'installed_version': '1.12.8',
      'installing': false,
      'progress': null,
      'failed': false,
    });
    expect(await installVersion('1.12.9'), {
      'code': 200,
      'status': 'installing',
      'version': '1.12.9',
      'needs_confirmation': true, // no root or Device Owner in tests
    });
    expect(await updateStatus(), containsPair('installing', true));
    expect(await installVersion('1.12.9'), containsPair('status', 'busy'));
    expect(installs, isEmpty);

    downloading.complete(ResponseBody.fromString('apk', 200));
    await installEnds();
    expect(installs, ['apk']);
    expect(prompts, isEmpty);
    final status = await updateStatus();
    expect(status, containsPair('installing', false));
    expect(status, containsPair('failed', false));
  });

  test('installs only the release that the user saw', () async {
    latest = () async => _release('1.12.10');
    expect(await installVersion('1.12.9'), {
      'code': 200,
      'status': 'available',
      'version': '1.12.10',
    });
    latest = () async => _release('1.12.8');
    expect(await installVersion('1.12.8'), containsPair('status', 'current'));
    for (final version in [null, '', 7]) {
      expect(await installVersion(version), containsPair('code', 400));
    }
    final noJson = await request('POST', '/api/update/install', body: 'x');
    expect(noJson.code, 400);
    expect(installs, isEmpty);
  });

  test('reports a failed download or install, and can retry', () async {
    download = () async => throw const SocketException('Test failure');
    await installVersion('1.12.9');
    await installEnds();
    expect(await updateStatus(), containsPair('failed', true));
    expect(installs, isEmpty);

    download = () async => ResponseBody.fromString('apk', 200);
    install = () async => false;
    await installVersion('1.12.9');
    await installEnds();
    expect(await updateStatus(), containsPair('failed', true));

    install = () async => true;
    await installVersion('1.12.9');
    await installEnds();
    expect(await updateStatus(), containsPair('failed', false));
    expect(installs, hasLength(2));
  });

  test('installing needs the password', () async {
    for (final (method, path) in [
      ('POST', '/api/update/install'),
      ('GET', '/api/update'),
    ]) {
      expect((await request(method, path, authenticate: false)).code, 401);
    }
    expect((await request('GET', '/api/update/install')).code, 404);
    expect(releaseRequests, 0);
  });

  test('a concurrent browser check reports busy', () async {
    final fetching = Completer<void>();
    final release = Completer<Map<String, Object?>>();
    latest = () {
      fetching.complete();
      return release.future;
    };
    final first = request('POST', '/api/update/check');
    try {
      await fetching.future;
      final busy = await request('POST', '/api/update/check');
      expect(jsonDecode(busy.body), {'status': 'busy'});
      expect(releaseRequests, 1);
    } finally {
      release.complete(_release('1.12.8'));
      await first;
    }
  });
}

Map<String, Object?> _release(String version) => {
  'tag_name': 'v$version',
  'assets': [
    {
      'name': 'OpenPhotoFrame-$version.apk',
      'browser_download_url': 'https://example.org/frame.apk',
    },
  ],
};

class _UnusedPhotoService implements PhotoService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedStorageProvider implements StorageProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RealHttpClient extends HttpOverrides {}
