import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/infrastructure/services/android_runtime_settings_sync.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/settings_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';

class _RuntimeWriter implements AndroidRuntimeSettingsWriter {
  bool fail = false;
  int calls = 0;
  bool? autostart;

  @override
  Future<void> setAutostartEnabled(bool enabled) async {
    calls++;
    if (fail) throw StateError('no preferences');
    autostart = enabled;
  }

  @override
  Future<void> setKeepAliveEnabled(bool enabled) async {}

  @override
  Future<void> setWifiAdbEnabled(bool enabled) async {}
}

void main() {
  late Directory tempDir;
  late JsonConfigService config;
  late _RuntimeWriter runtime;
  late SettingsService settings;
  late Set<SettingPermission> granted;

  File file([String suffix = '']) {
    final desktop = Platform.isLinux || Platform.isWindows || Platform.isMacOS;
    return File(
      '${tempDir.path}${desktop ? '/OpenPhotoFrame' : ''}/config.json$suffix',
    );
  }

  Map<String, dynamic> stored([String suffix = '']) =>
      jsonDecode(file(suffix).readAsStringSync()) as Map<String, dynamic>;

  SettingsService createService() => SettingsService(
    config: config,
    store: config,
    runtimeSync: AndroidRuntimeSettingsSync(writer: runtime),
    hasPermission: (permission) async => granted.contains(permission),
  );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('settings-service-');
    config = JsonConfigService(
      defaultConfigLoader: () async => '{"sources": {}}',
      documentsDirectoryProvider: () async => tempDir,
    );
    await config.load();
    runtime = _RuntimeWriter();
    granted = {...SettingPermission.values};
    settings = createService();
  });

  tearDown(() => tempDir.delete(recursive: true));

  Future<SettingsSaveResult> save(
    Map<String, Object?> changes, {
    String? revision,
    bool local = false,
    Object? editor,
  }) => settings.apply(
    revision: revision ?? settings.revision,
    changes: changes,
    local: local,
    editor: editor,
  );

  Matcher conflictOn(Set<String> keys) => throwsA(
    isA<SettingsConflictException>().having((e) => e.keys, 'keys', keys),
  );

  Matcher rejects(String key) => throwsA(
    isA<SettingsValidationException>().having(
      (e) => e.errors.keys,
      'keys',
      contains(key),
    ),
  );

  test('every option and range limit has a definition that can be saved',
      () async {
    final ranges = {
      'slide_duration_seconds': (10, 3600, 359),
      'transition_duration_ms': (500, 5000, 45),
      'sync_interval_minutes': (0, 180, 36),
      'sync_timeout_seconds': (15, 120, 7),
    };
    for (final MapEntry(:key, value: (min, max, divisions))
        in ranges.entries) {
      final range = settingField(key).range!;
      expect((range.min, range.max, range.divisions), (min, max, divisions));
      for (final value in [min, max]) {
        await save({key: value});
        expect(settingField(key).read(config), value);
      }
      await expectLater(save({key: max + range.step}), rejects(key));
      expect(
        range.snap(min + range.sliderStep * 1.4),
        min + range.sliderStep,
      );
      expect(range.snap(max + 1000), max);
    }
    for (final key in [
      'active_source',
      'clock_size',
      'clock_position',
      'photo_info_size',
      'photo_info_position',
      'screen_orientation',
    ]) {
      final options = settingField(key).options;
      expect(options, isNotEmpty);
      for (final option in options) {
        await save({key: option.value}, local: true);
        expect(settingField(key).read(config), option.value);
      }
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        expect(
          options.map((option) => option.label(l10n)).toSet(),
          hasLength(options.length),
        );
      }
      await expectLater(save({key: 'other'}, local: true), rejects(key));
    }
    expect(
      settingField('sync_timeout_seconds')
          .label!(lookupAppLocalizations(const Locale('de'))),
      'Sync-Timeout',
    );
  });

  test('an unrelated save keeps Device Photos and a disabled album', () async {
    config.activeSourceType = 'device_photos';
    config.setSourceConfig('device_photos', {'albumId': 'a1'});
    config.setSourceConfig('icloud_album', {
      'albums': [
        {'url': 'https://www.icloud.com/sharedalbum/#A', 'enabled': false},
      ],
    });
    await save({'blur_borders': false});
    expect(stored()['blur_borders'], false);
    expect(stored()['active_source'], 'device_photos');
    expect(stored()['sources']['device_photos'], {'albumId': 'a1'});
    expect(stored()['sources']['icloud_album']['albums'][0]['enabled'], false);
  });

  test('the browser cannot select a source that needs the frame', () async {
    await expectLater(save({'active_source': 'device_photos'}),
        rejects('active_source'));
    await save({'active_source': 'device_photos'}, local: true);
    expect(config.activeSourceType, 'device_photos');
  });

  test('typed durations can be more exact than the sliders', () async {
    await save({'slide_duration_seconds': 45, 'transition_duration_ms': 700});
    expect(config.slideDurationSeconds, 45);
    final range = settingField('slide_duration_seconds').range!;
    expect([range.closest(44.6), range.closest(3), range.snap(44)], [45, 10, 40]);
    await expectLater(save({'transition_duration_ms': 750}),
        rejects('transition_duration_ms'));
  });

  test('the browser can see Wi-Fi ADB but not change it', () async {
    for (final value in [true, false]) {
      config.wifiAdbEnabled = !value;
      await expectLater(
        save({'wifi_adb_enabled': value}),
        rejects('wifi_adb_enabled'),
      );
    }
    final values = await settings.readForBrowser();
    expect(values['wifi_adb_enabled'], true);
    expect(values['limits']['wifi_adb_enabled']['read_only'], true);
    expect(values, isNot(contains('auto_update_silent')));
    await save({'wifi_adb_enabled': false}, local: true);
    expect(config.wifiAdbEnabled, false);
  });

  test('a setting cannot be turned on without its Android permission',
      () async {
    for (final (key, permission) in [
      ('use_native_screen_off', SettingPermission.deviceAdmin),
      ('keep_alive_enabled', SettingPermission.notifications),
    ]) {
      for (final local in [false, true]) {
        granted.remove(permission);
        await expectLater(
          save({key: true, 'show_clock': false}, local: local),
          rejects(key),
        );
        expect(config.showClock, true);
        final limits = (await settings.readForBrowser())['limits'] as Map;
        expect(limits[key], {'reason': permission.missing, 'read_only': false});

        granted.add(permission);
        await save({key: true}, local: local);
        expect((await settings.readForBrowser())['limits'], isNot(contains(key)));

        // It can still be turned off after the permission is removed.
        granted.remove(permission);
        await save({key: true, 'blur_borders': false}, local: local);
        await save({key: false, 'blur_borders': true}, local: local);
        expect(settingField(key).read(config), false);
        granted.add(permission);
      }
    }
  });

  group('WebDAV folders in the browser', () {
    setUp(() {
      config.setSourceConfig('nextcloud_link', {
        'url': 'https://cloud.example/s/abc',
        'folder_sync_mode': 'selected',
        'selected_folders': ['old'],
        'cached_folders': [
          {'path': 'a', 'count': 3},
          {'path': '', 'count': 1},
        ],
      });
    });

    test('can be selected from the last scan', () async {
      final values = await settings.readForBrowser();
      expect(values['nextcloud_folders'], {'all': false, 'selected': ['old']});
      expect(values['nextcloud_known_folders'], [
        {'path': '', 'count': 1},
        {'path': 'a', 'count': 3},
        {'path': 'old', 'count': null},
      ]);
      await save({
        'nextcloud_folders': {'all': false, 'selected': ['a', '']},
      });
      final source = config.getSourceConfig('nextcloud_link');
      expect(source['selected_folders'], ['a', '']);
      expect(source['url'], 'https://cloud.example/s/abc');
      expect(source['cached_folders'], hasLength(2));
    });

    test('must be known and not empty', () async {
      for (final folders in [
        {'all': false, 'selected': ['unknown']},
        {'all': false, 'selected': <String>[]},
        {'all': false},
        'a',
      ]) {
        await expectLater(
          save({'nextcloud_folders': folders}),
          rejects('nextcloud_folders'),
        );
      }
    });

    test('are reset when the browser changes the server', () async {
      const url = 'https://other.example/s/xyz';
      await expectLater(
        save({
          'nextcloud_url': url,
          'nextcloud_folders': {'all': false, 'selected': ['a']},
        }),
        rejects('nextcloud_folders'),
      );
      await save({'nextcloud_url': url});
      final values = await settings.readForBrowser();
      expect(values['nextcloud_folders'], {'all': true, 'selected': <String>[]});
      expect(values['nextcloud_known_folders'], isEmpty);
    });

    test('conflict with a change on the frame', () async {
      final opened = settings.revision;
      await save({
        'nextcloud_link': {'selected_folders': ['a']},
      }, local: true);
      await expectLater(
        save({
          'nextcloud_folders': {'all': true, 'selected': <String>[]},
        }, revision: opened),
        conflictOn({'nextcloud_folders'}),
      );
    });
  });

  test('a rejected value prevents the whole save', () async {
    await expectLater(
      save({'blur_borders': false, 'sync_interval_minutes': 7}),
      rejects('sync_interval_minutes'),
    );
    expect(config.blurBorders, true);
    expect(file().existsSync(), false);
    await expectLater(save({'no_such_setting': 1}), rejects('no_such_setting'));
    await expectLater(save({'day_start_hour': 'invalid'}),
        rejects('day_start_hour'));
    await expectLater(save({'fri_sat_night_start_hour': 23}),
        rejects('fri_sat_night_start_hour'));
    await expectLater(save({'auto_update_silent': true}),
        rejects('auto_update_silent'));
  });

  test('a 120-minute interval is valid and odd stored values survive', () async {
    await save({'sync_interval_minutes': 120});
    expect(stored()['sync_interval_minutes'], 120);
    config.syncIntervalMinutes = 7;
    await save({'sync_interval_minutes': 7, 'show_clock': false});
    expect(stored()['sync_interval_minutes'], 7);
  });

  test('two editors conflict only on the same setting', () async {
    final opened = settings.revision;
    await save({'blur_borders': false}, revision: opened);
    await save({'show_clock': false}, revision: opened);
    await expectLater(
      save({'blur_borders': true}, revision: opened),
      throwsA(isA<SettingsConflictException>()),
    );
    // Saving the value it already has is not a conflict.
    await save({'blur_borders': false}, revision: opened);
    expect(config.blurBorders, false);
  });

  test('the user can replace the other editor\'s value', () async {
    final opened = settings.revision;
    await save({'slide_duration_seconds': 20}, revision: opened);
    late SettingsConflictException conflict;
    try {
      await save({'slide_duration_seconds': 30}, revision: opened);
      fail('Expected a conflict');
    } on SettingsConflictException catch (e) {
      conflict = e;
    }
    await save({'slide_duration_seconds': 30}, revision: conflict.revision);
    expect(config.slideDurationSeconds, 30);
  });

  test('an hour and its minute conflict with each other', () async {
    final opened = settings.revision;
    await save({'day_start_hour': 6}, revision: opened);
    await expectLater(save({'day_start_minute': 30}, revision: opened),
        conflictOn({'day_start_minute'}));
  });

  test('an editor does not conflict with its own earlier saves', () async {
    final editor = Object();
    final opened = settings.revision;
    for (final url in ['https://a.example/s/1', 'https://b.example/s/2']) {
      await save(
        {'nextcloud_link': {'url': url}, 'slide_duration_seconds': 50},
        revision: opened,
        local: true,
        editor: editor,
      );
    }
    await save({'nextcloud_url': 'https://c.example/s/3'});
    await expectLater(
      save(
        {'nextcloud_link': {'url': 'https://d.example/s/4'}},
        revision: opened,
        local: true,
        editor: editor,
      ),
      conflictOn({'nextcloud_link'}),
    );
  });

  test('sync times are not edits, and direct writers are detected', () async {
    final opened = settings.revision;
    config.lastSuccessfulSync = DateTime(2026);
    await config.save();
    expect(settings.revision, opened);
    config.showClock = !config.showClock;
    await expectLater(
      save({'show_clock': !config.showClock}, revision: opened),
      conflictOn({'show_clock'}),
    );
  });

  test('a revision from before a restart conflicts', () async {
    final opened = settings.revision;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    settings = createService();
    await expectLater(save({'blur_borders': false}, revision: opened),
        conflictOn({'blur_borders'}));
  });

  test('overlapping settings and sync writes are all kept', () async {
    final opened = settings.revision;
    final writes = <Future<void>>[
      save({'show_clock': false}, revision: opened),
      save({'blur_borders': false}, revision: opened),
    ];
    config.lastSuccessfulSync = DateTime.utc(2026, 12, 28);
    writes.add(config.save());
    writes.add(save({'geocoding_enabled': true}, revision: opened));
    config.autoUpdateLastCheck = DateTime.utc(2026, 12, 27);
    writes.add(config.save());
    await Future.wait(writes);
    for (final suffix in ['', '.bak']) {
      expect(stored(suffix), containsPair('show_clock', false));
      expect(stored(suffix), containsPair('blur_borders', false));
      expect(stored(suffix), containsPair('geocoding_enabled', true));
      expect(stored(suffix)['last_successful_sync'], startsWith('2026-12-28'));
      expect(stored(suffix)['auto_update_last_check'], startsWith('2026-12-27'));
    }
  });

  group('write failures', () {
    test('primary: nothing changes and the revision stays', () async {
      final opened = settings.revision;
      var notified = 0;
      config.addListener(() => notified++);
      await Directory('${file().path}.tmp').create(recursive: true);
      await File('${file().path}.tmp/block').writeAsString('');
      await expectLater(save({'blur_borders': false}),
          throwsA(isA<SettingsWriteException>()));
      expect(config.blurBorders, true);
      expect(settings.revision, opened);
      expect(notified, 0);
    });

    test('backup: saves with a warning, and the next save repairs it', () async {
      final block = Directory('${file('.bak').path}.tmp');
      await block.create(recursive: true);
      await File('${block.path}/block').writeAsString('');
      final result = await save({'blur_borders': false});
      expect(result.warnings, hasLength(1));
      expect(stored()['blur_borders'], false);
      expect(file('.bak').existsSync(), false);
      await block.delete(recursive: true);
      expect((await save({'show_clock': false})).warnings, isEmpty);
      expect(stored('.bak'), stored());
    });

    test('startup settings: saves with a warning, then retries', () async {
      runtime.fail = true;
      final result = await save({'autostart_on_boot': true});
      expect(result.warnings, hasLength(1));
      expect(stored()['autostart_on_boot'], true);
      runtime.fail = false;
      expect((await save({'show_clock': false})).warnings, isEmpty);
      expect(runtime.autostart, true);
      final calls = runtime.calls;
      await save({'show_clock': true});
      expect(runtime.calls, calls);
    });
  });

  group('credentials', () {
    setUp(() {
      config.webUiPassword = 'web-secret';
      config.setSourceConfig('nextcloud_link', {
        'url': 'https://user:inline-secret@cloud.example/dav',
        'auth_mode': 'user_password',
        'username': 'user',
        'password': 'dav-secret',
        'cached_folders': [
          {'path': 'x', 'count': 1},
        ],
      });
    });

    test('are left out of the browser settings', () async {
      final values = await settings.readForBrowser();
      expect(jsonEncode(values), isNot(contains('secret')));
      expect(values['web_ui_password_set'], true);
      expect(values['limits']['nextcloud_url']['read_only'], true);
    });

    test('survive unrelated saves and cannot be sent elsewhere', () async {
      await save({'show_clock': false});
      await expectLater(save({'nextcloud_url': 'https://evil.example/dav'}),
          rejects('nextcloud_url'));
      expect(config.webUiPassword, 'web-secret');
      expect(config.getSourceConfig('nextcloud_link')['password'], 'dav-secret');
    });

    test('a frame edit keeps the cached folders', () async {
      await save({'nextcloud_link': {'password': 'new'}}, local: true);
      final source = config.getSourceConfig('nextcloud_link');
      expect(source['password'], 'new');
      expect(source['cached_folders'], hasLength(1));
    });

    test('the web UI password can be replaced and cleared', () async {
      await save({'web_ui_password': 'other'});
      expect(stored()['web_ui_password'], 'other');
      await save({'web_ui_password': ''});
      expect((await settings.readForBrowser())['web_ui_password_set'], false);
    });
  });

  test('the browser page shows settings in the defined order', () {
    final page = File('assets/settings/index.html').readAsStringSync();
    final shown = {
      for (final match in RegExp(
        r'@@(?:label|toggle|option):(\w+)',
      ).allMatches(page))
        match[1]!,
    };
    expect(shown.length, greaterThan(20));
    expect(shown.toList(), [
      for (final field in settingFields)
        if (shown.contains(field.key)) field.key,
    ]);
  });
}
