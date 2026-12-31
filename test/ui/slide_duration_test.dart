import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Config extends JsonConfigService {
  int? savedSeconds;

  @override
  Future<void> save() async {
    savedSeconds = slideDurationSeconds;
  }
}

void main() {
  late _Config config;

  Future<void> showSettings(
    WidgetTester tester, {
    String language = 'en',
  }) async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'OpenPhotoFrame',
      packageName: 'test',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => '/test',
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<ConfigProvider>.value(
        value: config,
        child: MaterialApp(
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          initialRoute: '/settings',
          home: const SizedBox.shrink(),
          routes: {'/settings': (_) => const SettingsScreen()},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-slideshow')));
    await tester.pumpAndSettle();
  }

  Future<void> exitSettings(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(config.savedSeconds, isNull);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
  }

  Slider duration(WidgetTester tester) =>
      tester.widget<Slider>(find.byType(Slider).first);

  setUp(() => config = _Config());

  testWidgets(
    'all 35 positions include every legacy minute and the 10 min default',
    (tester) async {
      await showSettings(tester);
      expect(duration(tester).value, 26);
      expect(duration(tester).divisions, 34);
      expect(duration(tester).max, 34);
      final labels = [
        for (var n = 1; n <= 11; n++) '${n * 5} sec',
        '1 min',
        '1 min 15 sec',
        '1 min 30 sec',
        '1 min 45 sec',
        '2 min',
        '2 min 15 sec',
        '2 min 30 sec',
        '2 min 45 sec',
        for (var n = 3; n <= 15; n++) '$n min',
        '20 min',
        '25 min',
        '30 min',
      ];
      for (final (index, label) in labels.indexed) {
        duration(tester).onChanged!(index.toDouble());
        await tester.pump();
        expect(duration(tester).value, index);
        expect(find.text(label), findsOneWidget);
      }
      await exitSettings(tester);
      expect(config.savedSeconds, 1800);
    },
  );

  testWidgets('German units and sub-minute save', (tester) async {
    config.slideDurationSeconds = 75;
    await showSettings(tester, language: 'de');
    expect(find.text('1 Min 15 Sek'), findsOneWidget);
    duration(tester).onChanged!(0);
    await tester.pump();
    expect(find.text('5 Sek'), findsOneWidget);
    await exitSettings(tester);
    expect(config.savedSeconds, 5);
  });

  testWidgets('custom seconds survive an unrelated save', (tester) async {
    config.slideDurationSeconds = 83;
    await showSettings(tester);
    expect(duration(tester).value, 13);
    expect(find.text('1 min 23 sec'), findsOneWidget);
    final transition = tester.widget<Slider>(find.byType(Slider).at(1));
    expect((transition.min, transition.max, transition.divisions), (0.5, 5, 9));
    transition.onChanged!(3.5);
    await tester.pump();
    await exitSettings(tester);
    expect(config.transitionDurationMs, 3500);
    expect(config.savedSeconds, 83);
  });
}
