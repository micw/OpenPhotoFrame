import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/models/slide_background.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingConfig extends JsonConfigService {
  final saves = <SlideBackground>[];
  final pending = Completer<void>();

  @override
  Future<void> save() {
    saves.add(slideBackground);
    return pending.future;
  }
}

Future<_RecordingConfig> _editSettings(WidgetTester tester) async {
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
  final config = _RecordingConfig()..slideBackground = SlideBackground.black;
  await tester.pumpWidget(
    ChangeNotifierProvider<ConfigProvider>.value(
      value: config,
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Text('Slideshow')),
      ),
    ),
  );
  await tester.pumpAndSettle();
  Navigator.of(
    tester.element(find.text('Slideshow')),
  ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
  await tester.pumpAndSettle();
  await tester.tap(
    find.widgetWithText(SwitchListTile, 'Soft photo background'),
  );
  await tester.pumpAndSettle();
  expect(config.slideBackground, SlideBackground.black);
  expect(config.saves, isEmpty);
  return config;
}

void main() {
  for (final appBar in [true, false]) {
    testWidgets(
      '${appBar ? 'App bar' : 'System'} back saves once before leaving Settings',
      (tester) async {
        final config = await _editSettings(tester);
        if (appBar) {
          await tester.tap(find.byIcon(Icons.arrow_back));
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
        expect(config.saves, [SlideBackground.softPhoto]);
        expect(find.byType(SettingsScreen), findsOneWidget);

        // Repeated back requests must not save or pop again.
        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
        config.pending.complete();
        await tester.pumpAndSettle();
        expect(find.text('Slideshow'), findsOneWidget);
        expect(config.saves, [SlideBackground.softPhoto]);
      },
    );
  }

  testWidgets(
    'A completed edge swipe saves once',
    (tester) async {
      final config = await _editSettings(tester);
      await tester.dragFrom(const Offset(1, 200), const Offset(700, 0));
      await tester.pumpAndSettle();
      expect(find.text('Slideshow'), findsOneWidget);
      expect(config.saves, [SlideBackground.softPhoto]);
      config.pending.complete();
      await tester.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('Back dismisses a dialog without saving or leaving Settings', (
    tester,
  ) async {
    final config = await _editSettings(tester);
    showDialog<void>(
      context: tester.element(find.byType(SettingsScreen)),
      builder: (_) => const AlertDialog(title: Text('Dialog')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Dialog'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Dialog'), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(config.saves, isEmpty);
    config.pending.complete();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Slideshow'), findsOneWidget);
    expect(config.saves, [SlideBackground.softPhoto]);
  });
}
