import 'dart:convert';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const asset = 'assets/release_history.json';

  test('bundled releases are localized, unique and newest first', () async {
    final history = jsonDecode(await rootBundle.loadString(asset)) as List;
    final versions = <String>[];
    for (final entry in history) {
      versions.add(entry['version']);
      expect(entry['en'], isNotEmpty);
      expect(entry['de'], isNotEmpty);
      expect(entry['en'], isNot(entry['de']));
    }
    expect(versions, [
      '1.16.1',
      '1.16.0',
      '1.15.0',
      '1.14.1',
      '1.14.0',
      '1.13.2',
      '1.13.0',
      '1.12.1',
      '1.12.0',
      '1.11.0',
      '1.9.0',
      '1.8.1',
      '1.8.0',
      '1.7.0',
      '1.6.0',
      '1.5.0',
      '1.4.1',
      '1.4.0',
      '1.3.0',
      '1.2.1',
      '1.2.0',
      '1.1.0',
      '1.0.0',
    ]);
  });

  for (final (language, about, title, first, migration) in [
    (
      'en',
      'About',
      'Version history',
      'network libraries',
      'Back up local-only photos',
    ),
    (
      'de',
      'Über',
      'Versionsverlauf',
      'Netzwerkbibliotheken',
      'Sichere rein lokale Fotos',
    ),
  ]) {
    testWidgets('About opens the offline history in $language', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => '/documents',
      );
      PackageInfo.setMockInitialValues(
        appName: 'Test',
        packageName: 'test',
        version: '1',
        buildNumber: '1',
        buildSignature: '',
      );
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        ChangeNotifierProvider<ConfigProvider>(
          create: (_) => JsonConfigService(),
          child: MaterialApp(
            locale: Locale(language),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final category = find.byKey(const ValueKey('settings-about'));
      await tester.scrollUntilVisible(category.hitTestable(), 350);
      expect(find.text(about).hitTestable(), findsOneWidget);
      await tester.tap(category);
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pump();
      // Let the real bundle read finish outside the widget test's fake clock.
      await tester.runAsync(() => rootBundle.loadString(asset));
      await tester.pumpAndSettle();
      expect(find.text('1.16.1'), findsOneWidget);
      expect(find.textContaining(first), findsOneWidget);
      await tester.scrollUntilVisible(find.textContaining(migration), 250);
      expect(find.text('1.13.0'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text(about), findsOneWidget);
      expect(find.text(title).hitTestable(), findsOneWidget);
    });
  }
}
