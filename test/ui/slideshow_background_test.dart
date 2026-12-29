import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/models/photo_entry.dart';
import 'package:open_photo_frame/domain/models/slide_background.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:open_photo_frame/ui/widgets/photo_slide.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('black replaces only the soft background on an existing slide', (
    tester,
  ) async {
    final photo = PhotoEntry(
      file: File('assets/icon.png'),
      date: DateTime(2026),
      sizeBytes: 0,
    );
    const size = Size(800, 600);
    final provider = PhotoSlide.createOptimizedProvider(photo.file, size);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => precacheImage(provider, tester.element(find.byType(SizedBox))),
    );

    Future<void> show(PhotoSlide slide) async {
      await tester.pumpWidget(
        Directionality(textDirection: TextDirection.ltr, child: slide),
      );
      final foreground = find.byWidgetPredicate(
        (w) => w is Image && w.fit == BoxFit.contain,
      );
      expect(tester.widget<Image>(foreground).image, provider);
      expect(tester.getSize(foreground), size);
    }

    await show(PhotoSlide(photo: photo, screenSize: size));
    expect(find.byType(BackdropFilter), findsOneWidget);
    final cover = find.byWidgetPredicate(
      (w) => w is Image && w.fit == BoxFit.cover,
    );
    expect(tester.widget<Image>(cover).image, provider);

    await show(
      PhotoSlide(
        photo: photo,
        screenSize: size,
        background: SlideBackground.black,
      ),
    );
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(Image), findsOneWidget);
    final background = find.byType(ColoredBox);
    expect(tester.widget<ColoredBox>(background).color, Colors.black);
    expect(tester.getSize(background), size);
  });

  testWidgets('settings loads black and saves a switch back to soft', (
    tester,
  ) async {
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
    final config = JsonConfigService()..slideBackground = SlideBackground.black;
    await tester.pumpWidget(
      ChangeNotifierProvider<ConfigProvider>.value(
        value: config,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.widgetWithText(SwitchListTile, 'Soft photo background');
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(config.slideBackground, SlideBackground.softPhoto);
  });
}
