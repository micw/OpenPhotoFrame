import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/infrastructure/services/settings_bridge.dart';
import 'package:open_photo_frame/infrastructure/services/settings_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';

/// Fails the test if the bridge uses it.
class _Unused implements PhotoService, UpdateService, SettingsPageHost {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected call: ${invocation.memberName}');
}

void main() {
  late Directory tempDir;
  late JsonConfigService config;
  late SettingsService settings;
  late SettingsBridge bridge;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('settings-bridge-');
    config = JsonConfigService(
      defaultConfigLoader: () async => '{"sources": {}}',
      documentsDirectoryProvider: () async => tempDir,
    );
    await config.load();
    settings = SettingsService(
      config: config,
      store: config,
      hasPermission: (_) async => false,
    );
    final unused = _Unused();
    bridge = SettingsBridge(
      settings: settings,
      config: config,
      photos: unused,
      updates: unused,
      host: unused,
    );
  });
  tearDown(() => tempDir.delete(recursive: true));

  Future<Map<String, dynamic>> send(String action, [Object? data]) async =>
      jsonDecode(
            (await bridge.handle(
              jsonEncode({'id': 7, 'action': action, 'data': data ?? {}}),
            ))!,
          )
          as Map<String, dynamic>;

  test('ignores messages that are not requests', () async {
    for (final message in [
      'x',
      '[]',
      '{}',
      '{"id":"1","action":"load","data":{}}',
      '{"id":1,"action":["load"],"data":{}}',
      '{"id":1,"action":"load"}',
      '{"id":1,"action":"load","data":{},"x":"${'a' * 1024 * 1024}"}',
    ]) {
      expect(await bridge.handle(message), isNull);
    }
  });

  test('refuses unknown actions and invalid data', () async {
    expect((await send('reboot'))['error'], 'Unknown action');
    for (final (action, data) in [
      ('save', {'changes': <String, Object?>{}}),
      ('save', {'revision': settings.revision, 'changes': 'x'}),
      ('sync', {'revision': 1, 'changes': <String, Object?>{}}),
      ('confirm', {'message': 1}),
      ('close', <String, Object?>{}),
    ]) {
      expect((await send(action, data))['error'], 'Invalid request');
    }
    for (final setting in ['wifi_adb_enabled', 'unknown']) {
      expect(
        (await send('allow', {'setting': setting}))['error'],
        'This setting needs no permission',
      );
    }
  });

  test('does not reveal or change what belongs to the full settings', () async {
    config
      ..webUiPassword = 'web-secret'
      ..setSourceConfig('nextcloud_link', {
        'url': 'https://a.example/s/1',
        'username': 'u',
        'password': 'dav-secret',
      });
    final loaded = await send('load');
    expect(jsonEncode(loaded), isNot(contains('secret')));
    final result = loaded['result'] as Map;
    expect(result['limits']['nextcloud_url']['reason'],
        contains('in the full settings'));
    expect(result['limits'], isNot(contains('wifi_adb_enabled')));
    expect(result['limits']['use_native_screen_off']['can_request'], true);

    for (final (key, value) in [
      ('auto_update_silent', true),
      ('custom_photo_path', '/sdcard'),
      ('device_photos', {'albumId': 'x'}),
      ('nextcloud_link', {'url': 'https://b.example'}),
      ('nextcloud_url', 'https://b.example/s/2'),
      ('active_source', 'device_photos'),
      ('use_native_screen_off', true),
      ('keep_alive_enabled', true),
    ]) {
      final reply = await send('save', {
        'revision': settings.revision,
        'changes': {key: value},
      });
      expect((reply['fields'] as Map).keys, [key], reason: key);
    }
    expect(config.getSourceConfig('nextcloud_link')['url'],
        'https://a.example/s/1');
    expect(config.autoUpdateSilent, false);
  });
}
