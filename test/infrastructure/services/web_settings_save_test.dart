import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:open_photo_frame/domain/interfaces/photo_repository.dart';
import 'package:open_photo_frame/domain/interfaces/playlist_strategy.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/interfaces/sync_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/infrastructure/services/settings_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';
import 'package:open_photo_frame/infrastructure/services/web_server_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late JsonConfigService config;
  late PhotoService photos;
  late _Storage storage;
  late WebServerService server;
  late HttpClient client;
  late List<Completer<void>> syncs;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('web-settings-save-');
    config = JsonConfigService(
      defaultConfigLoader: () async => '{"sources": {}}',
      documentsDirectoryProvider: () async => tempDir,
    );
    await config.load();
    syncs = [];
    storage = _Storage();
    photos = PhotoService(
      syncProviderFactory: () => _Sync(syncs),
      playlistStrategy: _Unused(),
      repository: _Unused(),
      configProvider: config,
      storageProvider: storage,
    );
    server = WebServerService(
      configProvider: config,
      photoService: photos,
      storageProvider: storage,
      updateService: UpdateService(configProvider: config, isAndroid: false),
      settingsService: SettingsService(config: config, store: config),
    );
    await server.start(address: InternetAddress.loopbackIPv4, listenPort: 0);
    client = _RealHttpClient().createHttpClient(null);
  });

  tearDown(() async {
    for (final sync in syncs) {
      if (!sync.isCompleted) sync.complete();
    }
    // A finished sync saves its time. Wait for that write.
    await pumpEventQueue();
    await config.save();
    client.close(force: true);
    await server.stop();
    await tempDir.delete(recursive: true);
  });

  Future<({int code, Map<String, dynamic> json})> call(
    String method,
    String path, {
    Object? body,
    String? password,
  }) async {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.boundPort}$path'),
    );
    if (password != null) {
      request.headers.set(
        'authorization',
        'Basic ${base64.encode(utf8.encode('u:$password'))}',
      );
    }
    if (body != null) request.write(jsonEncode(body));
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    return (
      code: response.statusCode,
      json: text.startsWith('{')
          ? jsonDecode(text) as Map<String, dynamic>
          : <String, dynamic>{},
    );
  }

  Future<String> revision() async =>
      (await call('GET', '/api/config')).json['revision'] as String;

  test('saves only the edited fields', () async {
    final opened = await revision();
    config.showClock = false;
    final result = await call('POST', '/api/config', body: {
      'revision': opened,
      'changes': {'blur_borders': false},
    });
    expect(result.code, 200);
    expect(config.blurBorders, false);
    expect(config.showClock, false);
    expect(syncs, isEmpty);
  });

  test('rejects whole-form saves from an old page', () async {
    final result = await call('POST', '/api/config', body: {
      'active_source': '',
      'blur_borders': false,
    });
    expect(result.code, 409);
    expect(result.json['error'], contains('Reload'));
    expect(config.blurBorders, true);
  });

  test('refuses frame-only settings in direct requests, and does not sync',
      () async {
    config.setSourceConfig('nextcloud_link', {
      'url': 'https://cloud.example/dav',
      'auth_mode': 'user_password',
      'username': 'user',
      'password': 'secret',
    });
    for (final MapEntry(:key, :value) in {
      'wifi_adb_enabled': false,
      'auto_update_silent': true,
      'nextcloud_link': {'url': 'https://evil.example/dav'},
      'nextcloud_url': 'https://evil.example/dav',
      'custom_photo_path': '/',
      'use_native_screen_off': true, // no Device Admin here
    }.entries) {
      for (final path in ['/api/config', '/api/sync']) {
        final result = await call('POST', path, body: {
          'revision': await revision(),
          'changes': {key: value},
        });
        expect(result.code, 400, reason: key);
        expect(result.json['fields'], contains(key));
      }
    }
    expect(syncs, isEmpty);
    expect(config.wifiAdbEnabled, true);
    expect(jsonEncode((await call('GET', '/api/config')).json),
        isNot(contains('secret')));
  });

  test('the log hides credentials and share links', () async {
    Logger('test').warning(
      'Sync https://user:secret@cloud.example/dav',
      'https://cloud.example/s/TOKEN1 '
          'https://www.icloud.com/sharedalbum/#TOKEN2 '
          'https://photos.icloud.com/shared/album/TOKEN3',
    );
    final log = jsonEncode((await call('GET', '/api/log')).json);
    expect(log, contains('https://***@cloud.example/dav'));
    expect(log, isNot(matches('secret|TOKEN')));
  });

  test('reports invalid fields and conflicts, and does not sync', () async {
    final opened = await revision();
    final invalid = await call('POST', '/api/sync', body: {
      'revision': opened,
      'changes': {'sync_interval_minutes': 999},
    });
    expect(invalid.code, 400);
    expect(invalid.json['fields'], contains('sync_interval_minutes'));

    config.blurBorders = false;
    final conflict = await call('POST', '/api/sync', body: {
      'revision': opened,
      'changes': {'blur_borders': true},
    });
    expect(conflict.code, 409);
    expect(conflict.json['conflicts'], ['blur_borders']);
    expect(syncs, isEmpty);
  });

  test('one request can change the password and sync once', () async {
    final result = await call('POST', '/api/sync', body: {
      'revision': await revision(),
      'changes': {'web_ui_password': 'new'},
    });
    expect(result.code, 200);
    expect(result.json['sync'], 'started');
    expect(syncs, hasLength(1));
    expect((await call('GET', '/api/config')).code, 401);
    expect((await call('GET', '/api/config', password: 'new')).code, 200);
  });

  test('joins a running sync, and queues one more after an edit', () async {
    expect((await call('POST', '/api/sync')).json['sync'], 'started');
    expect((await call('POST', '/api/sync')).json['sync'], 'joined');
    final edited = await call('POST', '/api/sync', body: {
      'revision': await revision(),
      'changes': {'sync_timeout_seconds': 90},
    });
    expect(edited.json['sync'], 'queued');
    expect((await call('POST', '/api/sync')).json['sync'], 'queued');
    expect(syncs, hasLength(1));

    final followUp = photos.triggerSync();
    syncs.first.complete();
    while (syncs.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect((await call('POST', '/api/sync')).json['sync'], 'joined');
    syncs.last.complete();
    await followUp;
    expect(syncs, hasLength(2));
    expect((await call('GET', '/api/status')).json['last_sync_result'],
        'success');
  });

  test('reports a skipped sync for a read-only folder', () async {
    storage.isReadOnly = true;
    expect((await call('POST', '/api/sync')).json['sync'], 'skipped');
    expect(syncs, isEmpty);
  });
}

class _Sync implements SyncProvider {
  _Sync(this.syncs);
  final List<Completer<void>> syncs;

  @override
  Future<void> sync({
    bool deleteOrphanedFiles = false,
    void Function(SyncProgress progress)? onProgress,
  }) {
    final completer = Completer<void>();
    syncs.add(completer);
    return completer.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Storage implements StorageProvider {
  @override
  bool isReadOnly = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Unused implements PlaylistStrategy, PhotoRepository {
  @override
  List<Never> get photos => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RealHttpClient extends HttpOverrides {}
