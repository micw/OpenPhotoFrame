// Runs the settings page in Chrome against the real web server.
//
// Set CHROME_PATH if Chrome is not in a standard place.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/photo_repository.dart';
import 'package:open_photo_frame/domain/interfaces/playlist_strategy.dart';
import 'package:open_photo_frame/domain/interfaces/settings_store.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/interfaces/sync_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/infrastructure/services/settings_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';
import 'package:open_photo_frame/infrastructure/services/web_server_service.dart';
import 'package:package_info_plus/package_info_plus.dart';

final _chromePath = [
  Platform.environment['CHROME_PATH'],
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/usr/bin/google-chrome',
  '/usr/bin/chromium',
].nonNulls.where((path) => File(path).existsSync()).firstOrNull;

void main() {
  if (_chromePath == null) {
    test('settings page', () {}, skip: 'Chrome not found. Set CHROME_PATH.');
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // allow real connections

  late _Chrome chrome;
  late Directory tempDir;
  late JsonConfigService config;
  late WebServerService server;
  late _Page page;
  late int syncs;
  late bool failWrites;
  late Set<SettingPermission> granted;
  late _Updater updater;

  setUpAll(() async => chrome = await _Chrome.start(_chromePath!));
  tearDownAll(() => chrome.stop());

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('settings-page-');
    config = JsonConfigService(
      defaultConfigLoader: () async => '{"sources": {}}',
      documentsDirectoryProvider: () async => tempDir,
    );
    await config.load();
    syncs = 0;
    failWrites = false;
    granted = {...SettingPermission.values};
    updater = _Updater(config);
    _setInstalledVersion('1.0.0');
    final photos = PhotoService(
      syncProviderFactory: () => _Sync(() => syncs++),
      playlistStrategy: _Unused(),
      repository: _Unused(),
      configProvider: config,
      storageProvider: _Unused(),
    );
    server = WebServerService(
      configProvider: config,
      photoService: photos,
      storageProvider: _Unused(),
      updateService: updater,
      settingsService: SettingsService(
        config: config,
        store: _Store(config, () => failWrites),
        hasPermission: (permission) async => granted.contains(permission),
      ),
    );
    await server.start(address: InternetAddress.loopbackIPv4, listenPort: 0);
  });

  tearDown(() async {
    await page.close();
    await server.stop();
    await pumpEventQueue();
    await config.save();
    await tempDir.delete(recursive: true);
  });

  Future<void> open() async {
    page = await chrome.open('http://127.0.0.1:${server.boundPort}/');
    await page.until('baseline!==null');
  }

  /// Clicks [selector] and returns the message that the page shows.
  Future<String> click(String selector) async {
    await page.run("toast('','ok');document.querySelector('$selector').click()");
    await page.until("document.getElementById('toast').textContent!==''");
    return await page.run("document.getElementById('toast').textContent")
        as String;
  }

  Future<void> check(String id, bool value) => page.run(
    "{const e=document.getElementById('$id');if(e.checked!==$value)e.click()}",
  );

  Future<void> type(String id, String value) => page.run(
    "{const e=document.getElementById('$id');e.value='$value';"
    "e.dispatchEvent(new Event('input'))}",
  );

  test('both Save buttons save, and keep a source set on the frame', () async {
    config.activeSourceType = 'device_photos';
    config.setSourceConfig('device_photos', {'albumId': 'a1'});
    config.syncIntervalMinutes = 7; // not on the slider
    await open();
    expect(await page.run("document.getElementById('src-frame-name').textContent"),
        'Device Photos (set on the frame)');
    await check('blur-borders', false);
    expect(await click('header .save'), 'Settings saved');
    await check('show-clock', false);
    expect(await click('section .save'), 'Settings saved');
    expect(config.blurBorders, false);
    expect(config.showClock, false);
    expect(config.activeSourceType, 'device_photos');
    expect(config.getSourceConfig('device_photos'), {'albumId': 'a1'});
    expect(config.syncIntervalMinutes, 7);
    expect(syncs, 0);
    expect(page.errors, isEmpty);
  });

  test('an old single album is kept when another is added', () async {
    const first = 'https://www.icloud.com/sharedalbum/#A';
    const second = 'https://photos.icloud.com/shared/album/B';
    config.activeSourceType = 'icloud_album';
    config.setSourceConfig('icloud_album', {'album_url': first});
    await open();
    await page.run("document.getElementById('add-album').click();"
        "document.querySelector('#album-list>:last-child input').value='$second'");
    expect(await click('header .save'), 'Settings saved. Sync started');
    List<Object?> urls() {
      final value = settingField('icloud_album').read(config) as Map;
      return [for (final album in value['albums'] as List) album['url']];
    }

    expect(urls(), [first, second]);
    await page.run("document.querySelector('#album-list button').click()");
    expect(await click('header .save'), 'Settings saved. Sync started');
    expect(urls(), [second]);
  });

  test('durations can be typed or set with the slider', () async {
    await open();
    await type('slide-sec', '45');
    await type('trans-sec', '0.7');
    expect(await click('header .save'), 'Settings saved');
    expect(config.slideDurationSeconds, 45);
    expect(config.transitionDurationMs, 700);
    await type('slide-dur', '120');
    await type('trans-dur', '1500');
    expect(await page.run("document.getElementById('slide-sec').value"), '120');
    expect(await click('header .save'), 'Settings saved');
    expect(config.slideDurationSeconds, 120);
    expect(config.transitionDurationMs, 1500);
  });

  test('a rejected value saves nothing and does not sync', () async {
    await open();
    await check('blur-borders', false);
    await type('slide-sec', '5');
    final message = await click('#sync-now');
    expect(message, contains('slide duration seconds: Must be 10 to 3600.'));
    expect(config.blurBorders, true);
    expect(syncs, 0);
    expect(await page.run("document.getElementById('slide-sec').value"), '5');
  });

  test('a failed write keeps the edits, and a retry syncs once', () async {
    await open();
    await check('blur-borders', false);
    failWrites = true;
    expect(await click('#sync-now'), contains('could not write'));
    expect(syncs, 0);
    expect(await page.run("document.getElementById('blur-borders').checked"),
        false);
    failWrites = false;
    expect(await click('#sync-now'), 'Sync started');
    expect(config.blurBorders, false);
    expect(syncs, 1);
  });

  test('a conflict asks before replacing a change', () async {
    await open();
    await type('slide-sec', '30');
    config.slideDurationSeconds = 20;
    await page.run('window.confirm=()=>false');
    expect(await click('header .save'), contains('Nothing was saved'));
    expect(config.slideDurationSeconds, 20);
    await page.run('window.confirm=()=>true');
    expect(await click('header .save'), 'Settings saved');
    expect(config.slideDurationSeconds, 30);
  });

  test('refreshing the status keeps unsaved edits', () async {
    await open();
    await type('slide-sec', '30');
    await page.run('loadStatus()');
    expect(await page.run("document.getElementById('slide-sec').value"), '30');
    await server.stop();
    await page.run('loadStatus()');
    expect(await page.run("document.getElementById('s-error').textContent"),
        'The frame is not responding');
    expect(await click('header .save'), contains('Save failed'));
    expect(await page.run("document.getElementById('slide-sec').value"), '30');
  });

  test('settings that need the frame are disabled with a reason', () async {
    granted = {};
    config.keepAliveEnabled = true;
    await open();
    Future<Object?> state(String id) => page.run(
      "(e=>[e.disabled,e.checked,document.getElementById('$id-note').textContent])"
      "(document.getElementById('$id'))",
    );
    expect(await state('wifi-adb'),
        [true, true, 'Change this setting on the frame.']);
    expect(await state('native-off'),
        [true, false, SettingPermission.deviceAdmin.missing]);
    // It is on, so it can be turned off.
    expect(await state('keep-alive'),
        [false, true, SettingPermission.notifications.missing]);
    await check('keep-alive', false);
    expect(await click('header .save'), 'Settings saved');
    expect(config.keepAliveEnabled, false);
    expect((await state('keep-alive') as List).first, true);
  });

  test('WebDAV folders come from the last scan on the frame', () async {
    config.activeSourceType = 'nextcloud_link';
    config.setSourceConfig('nextcloud_link', {
      'url': 'https://cloud.example/s/abc',
      'cached_folders': [
        {'path': 'a<b>', 'count': 3},
      ],
    });
    await open();
    await page.run("document.querySelector('[name=nc-mode][value=selected]').click()");
    expect(await click('header .save'), contains('Select at least one folder'));
    expect(await page.run("document.getElementById('nc-folder-list').textContent"),
        'a<b> (3)');
    await page.run("document.querySelector('#nc-folder-list input').click()");
    expect(await click('header .save'), 'Settings saved. Sync started');
    expect(config.getSourceConfig('nextcloud_link')['selected_folders'], ['a<b>']);
    // Folders belong to the saved URL.
    await type('nc-url', 'https://other.example/s/x');
    expect(await page.run("document.getElementById('nc-folders').offsetParent"),
        null);
    expect(await click('header .save'), 'Settings saved. Sync started');
    expect(config.getSourceConfig('nextcloud_link')['folder_sync_mode'], 'all');
  });

  test('saving a changed photo source syncs once', () async {
    await open();
    await page.run("document.querySelector('#opt-icloud input').click()");
    expect(await click('header .save'), 'Settings saved'); // no album yet
    expect(syncs, 0);

    await page.run("document.querySelector('#album-list input').value="
        "'https://www.icloud.com/sharedalbum/#A'");
    expect(await click('header .save'), 'Settings saved. Sync started');
    expect(syncs, 1);

    await check('blur-borders', !config.blurBorders);
    expect(await click('header .save'), 'Settings saved');
    expect(syncs, 1);

    await page.run("document.querySelector('#opt-none input').click()");
    expect(await click('header .save'), 'Settings saved');
    expect(syncs, 1);
  });

  Future<void> updateText(String text) => page.until(
    "document.getElementById('update-status').textContent.includes('$text')",
  );
  Future<Object?> installButton() => page.run(
    "installButton.offsetParent===null||installButton.disabled"
    "?null:installButton.textContent",
  );

  test('installs an update and shows its progress', () async {
    await open();
    expect(await installButton(), isNull);
    await page.run('checkButton.click()');
    await updateText('Version 1.0.1 is available.');
    expect(await installButton(), 'Install 1.0.1');

    updater.progress = 0.42;
    await page.run('installButton.click()');
    await updateText('Downloading… 42%');
    expect(await installButton(), isNull);
    expect(updater.installs, ['1.0.1']);

    updater
      ..isInstalling = false
      ..installFailed = true;
    await updateText('Could not install version 1.0.1. Try again.');
    expect(await installButton(), 'Install 1.0.1');

    await page.run('installButton.click()');
    await updateText('Downloading');
    final port = server.boundPort!;
    await server.stop();
    await updateText('Waiting for the frame to restart');
    _setInstalledVersion('1.0.1');
    await server.start(address: InternetAddress.loopbackIPv4, listenPort: port);
    await updateText('Version 1.0.1 is installed. Reload this page.');
    expect(await installButton(), isNull);
    expect(updater.installs, ['1.0.1', '1.0.1']);
    expect(page.errors, isEmpty);
  });

  test('asks for confirmation on frames that need it', () async {
    updater.needsConfirmation = true;
    await open();
    await page.run('checkButton.click()');
    await updateText('is available');
    await page.run('installButton.click()');
    await updateText('Downloading');
    updater.isInstalling = false;
    await updateText('Confirm the install on the frame.');
    expect(await installButton(), 'Install 1.0.1'); // in case they decline
  });

  test('has a control for every setting that a browser may see', () async {
    await open();
    await type('web-ui-password', 'x'); // sent only when typed
    final keys = await page.run('Object.keys(collect())') as List;
    expect(keys.toSet(), {
      for (final field in settingFields)
        if (field.browser != BrowserAccess.hidden) field.key,
    });
  });
}

class _Store implements SettingsStore {
  _Store(this.config, this.fail);
  final JsonConfigService config;
  final bool Function() fail;

  @override
  Future<bool> commitSettings(SettingsCommitPlan plan) =>
      config.commitSettings(() {
        final changes = plan();
        if (fail()) throw const FileSystemException('disk full');
        return changes;
      });
}

void _setInstalledVersion(String version) => PackageInfo.setMockInitialValues(
  appName: 'Open Photo Frame',
  packageName: 'test.openphotoframe',
  version: version,
  buildNumber: '1',
  buildSignature: '',
);

/// Offers version 1.0.1. The test decides how its install goes.
class _Updater extends UpdateService {
  _Updater(JsonConfigService config) : super(configProvider: config);

  static const _update = UpdateInfo(
    version: '1.0.1',
    tag: 'v1.0.1',
    downloadUrl: '',
    assetName: '',
  );

  final installs = <String>[];
  bool needsConfirmation = false;
  double progress = 0;

  @override
  bool isInstalling = false;

  @override
  bool installFailed = false;

  @override
  double? get downloadProgress => isInstalling ? progress : null;

  @override
  Future<UpdateCheckResult> checkForUpdateFromWeb() async =>
      const UpdateCheckResult(UpdateCheckStatus.available, update: _update);

  @override
  Future<UpdateCheckResult> installFromWeb(String version) async {
    installs.add(version);
    isInstalling = true;
    installFailed = false;
    return UpdateCheckResult(
      UpdateCheckStatus.installing,
      update: _update,
      needsConfirmation: needsConfirmation,
    );
  }
}

class _Sync implements SyncProvider {
  _Sync(this.onSync);
  final void Function() onSync;

  @override
  Future<void> sync({
    bool deleteOrphanedFiles = false,
    void Function(SyncProgress progress)? onProgress,
  }) async => onSync();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Unused implements PlaylistStrategy, PhotoRepository, StorageProvider {
  @override
  List<Never> get photos => const [];

  @override
  bool get isReadOnly => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Headless Chrome, controlled through its DevTools connection.
class _Chrome {
  _Chrome(this._process, this._profile, this._port);

  final Process _process;
  final Directory _profile;
  final int _port;

  static Future<_Chrome> start(String path) async {
    final profile = await Directory.systemTemp.createTemp('settings-chrome-');
    final process = await Process.start(path, [
      '--headless=new',
      '--disable-gpu',
      '--no-first-run',
      '--remote-debugging-port=0',
      '--user-data-dir=${profile.path}',
      if (Platform.environment['CI'] != null) '--no-sandbox',
      'about:blank',
    ]);
    unawaited(process.stdout.drain<void>());
    final port = Completer<int>();
    process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          final match = RegExp(r'ws://[^:]+:(\d+)/').firstMatch(line);
          if (match != null && !port.isCompleted) {
            port.complete(int.parse(match[1]!));
          }
        });
    return _Chrome(
      process,
      profile,
      await port.future.timeout(const Duration(seconds: 20)),
    );
  }

  Future<_Page> open(String url) async {
    final client = HttpClient();
    final request = await client.openUrl(
      'PUT',
      Uri.parse('http://127.0.0.1:$_port/json/new?$url'),
    );
    final body = await utf8.decodeStream(await request.close());
    client.close();
    final target = jsonDecode(body) as Map<String, dynamic>;
    final page = _Page(
      await WebSocket.connect(target['webSocketDebuggerUrl'] as String),
    );
    await page._send('Runtime.enable');
    return page;
  }

  Future<void> stop() async {
    _process.kill();
    await _process.exitCode;
    for (var attempt = 0; ; attempt++) {
      try {
        await _profile.delete(recursive: true);
        return;
      } on FileSystemException {
        // Chrome's helper processes can still be writing.
        if (attempt == 10) return;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  }
}

class _Page {
  _Page(this._socket) {
    _socket.listen((data) {
      final message = jsonDecode(data as String) as Map<String, dynamic>;
      if (message['method'] == 'Runtime.exceptionThrown') {
        errors.add(jsonEncode(message['params']));
      }
      _replies.remove(message['id'])?.complete(message);
    });
  }

  final WebSocket _socket;
  final _replies = <int, Completer<Map<String, dynamic>>>{};
  final errors = <String>[];
  int _id = 0;

  Future<Map<String, dynamic>> _send(
    String method, [
    Map<String, Object?> params = const {},
  ]) {
    final reply = _replies[++_id] = Completer();
    _socket.add(jsonEncode({'id': _id, 'method': method, 'params': params}));
    return reply.future.timeout(const Duration(seconds: 10));
  }

  /// Evaluates [script] and waits for its promise, if it returns one.
  Future<Object?> run(String script) async {
    final reply = await _send('Runtime.evaluate', {
      'expression': script,
      'awaitPromise': true,
      'returnByValue': true,
    });
    final result = reply['result'] as Map<String, dynamic>?;
    if (result == null || result['exceptionDetails'] != null) {
      fail('$script\n${jsonEncode(reply)}');
    }
    return (result['result'] as Map<String, dynamic>)['value'];
  }

  Future<void> until(String condition) async {
    for (var attempt = 0; attempt < 200; attempt++) {
      final met = await run(
        "document.readyState==='complete'&&typeof baseline!=='undefined'&&($condition)",
      );
      if (met == true) return;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    fail('Timed out waiting for: $condition');
  }

  Future<void> close() async {
    await _send('Page.close');
    await _socket.close();
  }
}
