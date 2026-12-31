import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/models/update_channel.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:open_photo_frame/ui/widgets/clock_overlay.dart';
import 'package:open_photo_frame/ui/widgets/settings_layout.dart';
import 'package:open_photo_frame/ui/widgets/settings_preview.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Config extends JsonConfigService {
  int saves = 0;
  @override
  Future<void> save() async => saves++;
}

void main() {
  late _Config config;
  Future<void> open(
    WidgetTester t,
    Size size, {
    String language = 'de',
    bool android = true,
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = size * 2;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => '/documents',
    );
    PackageInfo.setMockInitialValues(
      appName: 'Test',
      packageName: 'test',
      version: '1.16.1',
      buildNumber: '25',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({});
    config = _Config()
      ..showClock = true
      ..showPhotoInfo = true
      ..geocodingEnabled = true;
    await t.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConfigProvider>.value(value: config),
          ChangeNotifierProvider(
            create: (_) => UpdateService(configProvider: config),
          ),
        ],
        child: MaterialApp(
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          initialRoute: '/settings',
          home: const Scaffold(body: Text('Frame')),
          routes: {'/settings': (_) => SettingsScreen(android: android)},
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder category(SettingsPage page) =>
      find.byKey(ValueKey('settings-${page.name}'));
  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  for (final lang in ['de', 'en']) {
    testWidgets(
      'wide $lang: seven pages, shared system & energy and one save',
      (t) async {
        await open(t, const Size(960, 544), language: lang);
        final text = AppLocalizations.of(
          t.element(find.byType(SettingsScreen)),
        )!;
        expect(find.text(text.appFolder), findsWidgets);
        for (final page in SettingsPage.values) {
          expect(category(page), findsOneWidget);
          await tap(t, category(page));
          expect(t.widget<ListTile>(category(page)).selected, isTrue);
          if (page == SettingsPage.system) {
            expect(
              find.text(lang == 'de' ? 'System & Energie' : 'System & Energy'),
              findsNWidgets(2),
            );
            expect(find.text(text.settingsStartup), findsOneWidget);
            expect(find.text(text.settingsPower), findsOneWidget);
            expect(find.byType(SwitchListTile), findsNWidgets(4));
            await tap(t, find.text(text.startOnBoot));
            await tap(t, find.text(text.batteryProtection));
            expect(
              find.text(
                '${text.settingsAutostart} · ${text.batteryProtection}',
              ),
              findsOneWidget,
            );
          }
          if (page == SettingsPage.updates) {
            await tap(t, find.text(text.autoUpdateTitle));
            await tap(t, find.text(text.autoUpdateDevelopment));
            expect(
              find.descendant(
                of: category(page),
                matching: find.text(text.autoUpdateDevelopment),
              ),
              findsOneWidget,
            );
          }
          if (page == SettingsPage.slideshow) {
            expect(find.byType(SettingsPreview), findsNothing);
          }
          expect(t.takeException(), isNull);
        }
        expect(config.saves, 0);
        expect(config.autoUpdateEnabled, isFalse);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('Frame'), findsOneWidget);
        expect(config.saves, 1);
        expect(config.autostartOnBoot, isTrue);
        expect(config.batteryProtection, isTrue);
        expect(config.autoUpdateEnabled, isTrue);
        expect(config.autoUpdateChannel, UpdateChannel.development);
      },
    );
  }
  testWidgets(
    'an open choice or playback dialog survives a breakpoint change',
    (t) async {
      await open(t, const Size(600, 888));
      await tap(t, category(SettingsPage.overlays));
      await tap(t, find.text('Größe').first);
      t.view.physicalSize = const Size(1920, 1088);
      await t.pumpAndSettle();
      await tap(t, find.text('Mittel').last);
      expect(t.widget<ClockOverlay>(find.byType(ClockOverlay)).size, 'medium');
      await tap(t, category(SettingsPage.slideshow));
      await tap(t, find.text('Smart Shuffle'));
      await tap(t, find.text('Shuffle'));
      t.view.physicalSize = const Size(1200, 1776);
      await t.pumpAndSettle();
      await tap(t, find.text('Übernehmen'));
      expect(find.text('Shuffle'), findsOneWidget);
      expect(config.saves, 0);
    },
  );

  testWidgets('rotation keeps the active page and the unsaved overlay draft', (
    t,
  ) async {
    await open(t, const Size(600, 888));
    await tap(t, category(SettingsPage.overlays));
    await tap(t, find.text('12-Stunden-Uhr (AM/PM)'));
    expect(config.clock12Hour, isFalse);
    expect(
      t.widget<ClockOverlay>(find.byType(ClockOverlay)).twelveHour,
      isTrue,
    );
    t.view.physicalSize = const Size(1680, 1100);
    await t.pumpAndSettle();
    expect(
      t.widget<ListTile>(category(SettingsPage.overlays)).selected,
      isTrue,
    );
    await tap(t, category(SettingsPage.schedule));
    await tap(t, category(SettingsPage.overlays));
    t.view.physicalSize = const Size(1678, 1200);
    await t.pumpAndSettle();
    expect(category(SettingsPage.overlays), findsNothing);
    expect(
      t.widget<ClockOverlay>(find.byType(ClockOverlay)).twelveHour,
      isTrue,
    );
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(config.saves, 0);
    expect(find.textContaining('12 h ·'), findsOneWidget);
    await tap(t, find.byIcon(Icons.arrow_back));
    expect(config.clock12Hour, isTrue);
    expect(config.saves, 1);
  });
  for (final size in [
    const Size(960, 544),
    const Size(600, 888),
    const Size(640, 340),
  ]) {
    testWidgets('overlay switch remains anchored at $size', (t) async {
      await open(t, size);
      await tap(t, category(SettingsPage.overlays));
      final toggle = find.text('Foto-Info anzeigen');
      final preview = find.byType(SettingsPreview);
      final before = t.getTopLeft(preview);
      final position = Scrollable.of(t.element(toggle)).position;
      final offset = (t.getTopLeft(toggle).dy - size.height * .55).clamp(
        0.0,
        position.maxScrollExtent,
      );
      expect(offset, greaterThan(0));
      position.jumpTo(offset);
      await t.pumpAndSettle();
      if (size.height > 400) {
        expect(t.getTopLeft(preview), before);
      } else {
        expect(t.getTopLeft(preview).dy, lessThan(before.dy));
      }
      final y = t.getCenter(toggle).dy;
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(find.text('Ortsnamen auflösen'), findsNothing);
      expect(t.getCenter(toggle).dy, closeTo(y, .1));
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(t.getCenter(toggle).dy, closeTo(y, .1));
      expect(
        find.text(
          'GPS-Koordinaten mithilfe von OpenStreetMap in Ortsnamen umwandeln',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Nominatim'), findsOneWidget);
      expect(config.saves, 0);
    });
  }
  testWidgets(
    'size, position and orientation update the draft, not the live frame',
    (t) async {
      await open(t, const Size(960, 544));
      await tap(t, category(SettingsPage.overlays));
      await tap(t, find.text('Größe').first);
      await tap(t, find.text('Mittel').last);
      await tap(t, find.text('Position').first);
      await tap(t, find.text('Oben rechts').last);
      final clock = t.widget<ClockOverlay>(find.byType(ClockOverlay));
      expect(clock.position, 'topRight');
      expect(clock.size, 'medium');
      await tap(t, category(SettingsPage.slideshow));
      await tap(t, find.text('Bildschirmausrichtung'));
      await tap(t, find.text('Hochformat'));
      expect(config.screenOrientation, 'auto');
      expect(config.saves, 0);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(config.clockPosition, 'topRight');
      expect(config.clockSize, 'medium');
      expect(config.screenOrientation, 'portraitUp');
      expect(config.saves, 1);
    },
  );

  testWidgets('desktop exposes local folders but no Android-only settings', (
    t,
  ) async {
    await open(t, const Size(1000, 700), android: false);
    expect(category(SettingsPage.system), findsNothing);
    expect(category(SettingsPage.updates), findsNothing);
    expect(find.text('Lokaler Ordner'), findsWidgets);
    expect(find.text('Geräte-Fotos'), findsNothing);
  });
  testWidgets('small phone with large text can navigate every page', (t) async {
    await open(t, const Size(340, 650), scale: 1.6);
    for (final page in SettingsPage.values) {
      await tap(t, category(page));
      expect(t.takeException(), isNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
    }
    expect(config.saves, 0);
  });
}
