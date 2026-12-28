import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/settings_store.dart';
import 'package:open_photo_frame/domain/interfaces/sync_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/infrastructure/services/settings_service.dart';
import 'package:open_photo_frame/infrastructure/services/web_server_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

/// Applies commits in memory, because widget tests cannot wait for file writes.
class _MemoryStore implements SettingsStore {
  _MemoryStore(this.config);
  final JsonConfigService config;
  final commits = <Map<String, Object?>>[];
  bool fail = false;

  @override
  Future<bool> commitSettings(SettingsCommitPlan plan) async {
    final changes = plan();
    if (fail) throw const FileSystemException('disk full');
    commits.add(changes);
    if (changes['blur_borders'] case final bool v) config.blurBorders = v;
    if (changes['show_clock'] case final bool v) config.showClock = v;
    return true;
  }
}

class _Photos extends ChangeNotifier implements PhotoService {
  int syncs = 0;

  @override
  SyncStatus? get syncStatus => null;

  @override
  SyncProgress? get syncProgress => null;

  @override
  bool get isSyncing => false;

  @override
  Future<void> triggerSync() async => syncs++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Server implements WebServerService {
  /// Null until the address is looked up, as when Wi-Fi connects late.
  @override
  String? serverUrl;

  @override
  Future<void> refreshLanIp() async => serverUrl = 'http://192.0.2.1:8080';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late JsonConfigService config;
  late _MemoryStore store;
  late SettingsService settings;
  late _Photos photos;

  Future<void> open(WidgetTester tester, {double width = 800}) async {
    // Tall enough to show every setting without scrolling.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 6000);
    addTearDown(tester.view.reset);
    PackageInfo.setMockInitialValues(
      appName: 'a',
      packageName: 'a',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => Directory.systemTemp.path,
    );
    config = JsonConfigService();
    config
      ..syncIntervalMinutes = 7
      ..transitionDurationMs = 2300
      ..slideDurationSeconds = 5
      ..setSourceConfig('nextcloud_link', {'url': 'https://a.example/s/1'})
      ..activeSourceType = 'icloud_album'
      ..setSourceConfig('icloud_album', {
        'album_url': 'https://www.icloud.com/sharedalbum/#A',
      });
    store = _MemoryStore(config);
    settings = SettingsService(config: config, store: store);
    photos = _Photos();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConfigProvider>.value(value: config),
          ChangeNotifierProvider<PhotoService>.value(value: photos),
          Provider<SettingsService>.value(value: settings),
          Provider<WebServerService>.value(value: _Server()),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
  }

  /// The slider or text box of the setting with [icon].
  Finder control(IconData icon, Type type) => find.descendant(
    of: find
        .ancestor(of: find.byIcon(icon), matching: find.byType(Column))
        .first,
    matching: find.byType(type),
  );

  Future<void> toggleBlur(WidgetTester tester) async {
    final blur = find.byIcon(Icons.blur_linear);
    await tester.scrollUntilVisible(blur, 100,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(blur);
    await tester.pumpAndSettle();
  }

  testWidgets('has every setting', (tester) async {
    await open(tester);
    final screen = tester.state(find.byType(SettingsScreen)) as dynamic;
    expect((screen.currentValues() as Map).keys.toSet(), {
      for (final field in settingFields)
        // On the frame these two are part of nextcloud_link.
        if (!const {'nextcloud_url', 'nextcloud_folders'}.contains(field.key))
          field.key,
    });
  });

  testWidgets('looks up the web address when settings opens', (tester) async {
    await open(tester);
    expect(find.textContaining('http://192.0.2.1:8080'), findsOneWidget);
  });

  testWidgets('shows settings in the defined order', (tester) async {
    await open(tester);
    for (final icon in [
      Icons.access_time,
      Icons.info_outline,
      Icons.nightlight_round,
    ]) {
      final toggle = find.widgetWithIcon(SwitchListTile, icon);
      if (!tester.widget<SwitchListTile>(toggle).value) {
        await tester.tap(toggle);
        await tester.pumpAndSettle();
      }
    }
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final positions = <String, double>{};
    for (final field in settingFields) {
      final text = (field.toggleLabel ?? field.label)?.call(l10n);
      if (text == null) continue;
      final label = find.text(text);
      // Skips labels that several settings share, and Android settings.
      if (label.evaluate().length != 1) continue;
      positions[field.key] = tester.getTopLeft(label).dy;
    }
    expect(positions.length, greaterThan(12));
    final sorted = positions.keys.toList()
      ..sort((a, b) => positions[a]!.compareTo(positions[b]!));
    expect(sorted, positions.keys.toList());
  });

  testWidgets('Back without edits writes nothing', (tester) async {
    await open(tester);
    await back(tester);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(store.commits, isEmpty);
    expect(photos.syncs, 0);
  });

  testWidgets('Back saves only the edit and does not sync', (tester) async {
    await open(tester);
    config.showClock = false; // changed in the browser meanwhile
    await toggleBlur(tester);
    await back(tester);
    expect(store.commits, [
      {'blur_borders': false},
    ]);
    expect(config.showClock, false);
    expect(photos.syncs, 0);
  });

  testWidgets('sliders show stored values and save allowed steps',
      (tester) async {
    await open(tester);
    expect(find.widgetWithText(TextField, '10'), findsOneWidget); // stored as 5
    expect(find.widgetWithText(TextField, '2.3'), findsOneWidget);
    final interval = find.byIcon(Icons.schedule);
    await tester.scrollUntilVisible(interval, 100,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('7 min'), findsOneWidget);
    final slider = control(Icons.schedule, Slider);
    tester.widget<Slider>(slider).onChanged!(26.4);
    await tester.pump();
    expect(find.text('25 min'), findsOneWidget);
    await back(tester);
    expect(store.commits, [
      {'sync_interval_minutes': 25},
    ]);
  });

  testWidgets('durations can be typed in seconds', (tester) async {
    await open(tester);
    final slide = control(Icons.timer, TextField);
    final transition = control(Icons.blur_on, TextField);
    double slider(IconData icon) =>
        tester.widget<Slider>(control(icon, Slider)).value;

    await tester.enterText(slide, '95');
    await tester.enterText(transition, '0,7');
    await tester.pump();
    expect(find.text('1m 35s'), findsOneWidget);
    expect([slider(Icons.timer), slider(Icons.blur_on)], [95, 700]);
    // The box shows the closest allowed value after the user leaves it.
    expect(find.widgetWithText(TextField, '0,7'), findsOneWidget);
    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '0.7'), findsOneWidget);
    expect(store.commits, [
      {'slide_duration_seconds': 95, 'transition_duration_ms': 700},
    ]);

    await tester.enterText(slide, '2');
    await back(tester);
    expect(store.commits.last, {'slide_duration_seconds': 10});
  });

  testWidgets('the slider updates the typed value', (tester) async {
    await open(tester);
    tester.widget<Slider>(control(Icons.timer, Slider)).onChanged!(118);
    await tester.pump();
    expect(find.widgetWithText(TextField, '120'), findsOneWidget);
  });

  testWidgets('a conflict lets the user keep editing or replace',
      (tester) async {
    await open(tester);
    await toggleBlur(tester); // true -> false
    // The browser changed it twice, so the value is the same but newer.
    config.blurBorders = false;
    settings.revision;
    config.blurBorders = true;
    settings.revision;
    await back(tester);
    expect(find.text('Settings not saved'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(config.blurBorders, true);

    await back(tester);
    await tester.tap(find.text('Use my changes'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsNothing);
    expect(config.blurBorders, false);
  });

  testWidgets('a failed write keeps the edits on screen', (tester) async {
    await open(tester);
    await toggleBlur(tester);
    store.fail = true;
    await back(tester);
    expect(find.textContaining('disk full'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    store.fail = false;
    await back(tester);
    expect(jsonEncode(store.commits), '[{"blur_borders":false}]');
  });

  testWidgets('both Save buttons save and stay on the screen', (tester) async {
    await open(tester);
    await toggleBlur(tester);
    final top = find.descendant(
      of: find.byType(AppBar),
      matching: find.text('Save'),
    );
    await tester.tap(top);
    await tester.pumpAndSettle();
    expect(find.text('Settings saved'), findsOneWidget);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(config.blurBorders, false);

    await toggleBlur(tester);
    final bottom = find.descendant(
      of: find.byType(ListView),
      matching: find.text('Save'),
    );
    await tester.scrollUntilVisible(bottom, 300,
        scrollable: find.byType(Scrollable).first);
    // Let the message close, because it covers the end of the list.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(bottom);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(config.blurBorders, true);

    await back(tester);
    expect(store.commits, hasLength(2));
  });

  testWidgets('Save shows the browser value after the user picks it',
      (tester) async {
    await open(tester);
    await toggleBlur(tester); // true -> false
    config.blurBorders = false;
    settings.revision;
    config.blurBorders = true;
    settings.revision;
    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use the browser changes'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    final blur = tester.widget<SwitchListTile>(
      find.ancestor(
        of: find.byIcon(Icons.blur_linear),
        matching: find.byType(SwitchListTile),
      ),
    );
    expect(blur.value, true);

    // The reloaded screen can be edited and saved without another conflict.
    await toggleBlur(tester);
    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    expect(find.text('Settings not saved'), findsNothing);
    expect(config.blurBorders, false);
  });

  testWidgets('Save cannot discard edits after a failed write', (tester) async {
    await open(tester);
    await toggleBlur(tester);
    store.fail = true;
    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    expect(find.text('Discard my changes'), findsNothing);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Settings saved'), findsNothing);
  });

  for (final width in [800.0, 600.0]) {
    testWidgets('albums are edited in rows, $width wide', (tester) async {
      await open(tester, width: width);
      final add = find.text('Add album');
      await tester.scrollUntilVisible(add, 100,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      Finder field(String label) => find.widgetWithText(TextField, label);

      expect(field('Album URL'), findsOneWidget);
      expect(find.text('https://www.icloud.com/sharedalbum/#A'), findsOneWidget);
      await tester.enterText(field('Description'), 'Family');
      await tester.ensureVisible(find.byTooltip('Enabled'));
      await tester.tap(find.byTooltip('Enabled'));
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.enterText(field('Album URL').last, 'https://example.org/x');
      await tester.pumpAndSettle();
      expect(find.textContaining('Enter a valid'), findsOneWidget);
      const second = 'https://photos.icloud.com/shared/album/B';
      await tester.enterText(field('Album URL').last, second);
      await tester.pumpAndSettle();
      expect(find.textContaining('Enter a valid'), findsNothing);
      expect(tester.takeException(), isNull);

      Object? albums() => ((tester.state(find.byType(SettingsScreen)) as dynamic)
          .currentValues() as Map)['icloud_album'];
      expect(albums(), {
        'albums': [
          {
            'url': 'https://www.icloud.com/sharedalbum/#A',
            'description': 'Family',
            'enabled': false,
          },
          {'url': second, 'description': '', 'enabled': true},
        ],
      });

      await tester.ensureVisible(find.byTooltip('Remove album').first);
      await tester.tap(find.byTooltip('Remove album').first);
      await tester.pumpAndSettle();
      expect(albums(), {
        'albums': [
          {'url': second, 'description': '', 'enabled': true},
        ],
      });
      await tester.tap(find.widgetWithIcon(FilledButton, Icons.save).first);
      await tester.pumpAndSettle();
      expect(store.commits.single.keys, ['sources.icloud_album']);
      expect(photos.syncs, 1);
    });
  }
}
