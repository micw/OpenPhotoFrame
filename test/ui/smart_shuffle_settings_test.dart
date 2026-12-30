import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/models/smart_shuffle.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:open_photo_frame/ui/widgets/smart_shuffle_settings.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Config extends JsonConfigService {
  SmartShuffle? saved;

  @override
  Future<void> save() async => saved = smartShuffle;
}

void main() {
  final inline = find.descendant(
    of: find.byType(SmartShuffleSettings),
    matching: find.byType(Slider),
  );
  final preview = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(Slider),
  );

  testWidgets(
    'preview edits the current settings draft; only Apply and leaving settings saves',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      PackageInfo.setMockInitialValues(
        appName: 'Test',
        packageName: 'test',
        version: '1',
        buildNumber: '1',
        buildSignature: '',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => '/test',
      );
      final config = _Config()
        ..smartShuffle = const SmartShuffle(strength: 5, durationDays: 7);
      await tester.pumpWidget(
        ChangeNotifierProvider<ConfigProvider>.value(
          value: config,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const SizedBox.shrink(),
            initialRoute: '/settings',
            routes: {'/settings': (_) => const SettingsScreen()},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(inline, findsNothing);
      expect(find.text('5× · 1 week · Date added'), findsOneWidget);
      final basis = find.byType(DropdownButtonFormField<ShuffleTimeBasis>);
      expect(basis, findsNothing);

      Future<void> openPreview() async {
        await tester.tap(find.text('Smart Shuffle'));
        await tester.pumpAndSettle();
        expect(preview, findsNWidgets(2));
        expect(basis, findsOneWidget);
        expect(
          tester.widget<Slider>(preview.first).value,
          SmartShuffle.strengths.indexOf(5),
        );
        expect(
          tester.widget<Slider>(preview.last).value,
          SmartShuffle.durations.indexOf(7),
        );
        expect(find.text('Time since added'), findsOneWidget);
        expect(find.text('1 day').hitTestable(), findsOneWidget);
      }

      Future<void> useModified() async {
        await tester.tap(basis);
        await tester.pumpAndSettle();
        await tester.tap(find.text('File modified').last);
        await tester.pumpAndSettle();
        expect(find.text('Time since modified'), findsOneWidget);
      }

      await openPreview();
      await useModified();
      await tester.ensureVisible(find.text('Reset to defaults'));
      await tester.tap(find.text('Reset to defaults'));
      await tester.pumpAndSettle();
      expect(find.text('Time since added'), findsOneWidget);
      expect(
        tester.widget<Slider>(preview.first).value,
        SmartShuffle.strengths.indexOf(const SmartShuffle().strength),
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('5× · 1 week · Date added'), findsOneWidget);

      await openPreview();
      await useModified();
      final strength = tester.widget<Slider>(preview.first);
      expect(strength.divisions, SmartShuffle.strengths.length - 1);
      expect(
        tester.widget<Slider>(preview.last).divisions,
        SmartShuffle.durations.length - 1,
      );
      strength.onChanged!(strength.max);
      await tester.pump();
      tester.widget<Slider>(preview.last).onChanged!(0);
      await tester.pumpAndSettle();
      const expected = SmartShuffle(
        strength: 100,
        durationDays: 1,
        timeBasis: ShuffleTimeBasis.modified,
      );
      final bars = tester.widgetList<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bars.map((bar) => bar.value), [
        for (final age in [0, 1, 3, 7, 14, 21, 30, 60, 90, 180, 365, 730])
          expected.weightAt(age.toDouble()) / expected.weightAt(0),
      ]);
      expect(find.text('1.99×'), findsOneWidget);
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.text('100× · 1 day · File modified'), findsOneWidget);
      expect(inline, findsNothing);
      expect(config.smartShuffle.strength, 5);
      expect(config.saved, isNull);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(config.saved?.toJson(), expected.toJson());
    },
  );

  testWidgets('German preview scrolls to the oldest row on narrow screens', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SmartShuffle? applied;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SmartShuffleSettings(
            value: const SmartShuffle(),
            onChanged: (value) => applied = value,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();
    expect(find.text('Sofort'), findsOneWidget);
    expect(find.text('1,19×'), findsOneWidget);
    await tester.ensureVisible(find.text('2 Jahre'));
    await tester.pumpAndSettle();
    expect(find.text('2 Jahre').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Übernehmen'));
    await tester.pumpAndSettle();
    expect(applied, isNotNull);
  });
}
