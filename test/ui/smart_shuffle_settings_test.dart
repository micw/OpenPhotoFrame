import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/models/playback_mode.dart';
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
  PlaybackMode? savedMode;
  PhotoSort? savedSort;
  bool? savedDescending;

  @override
  Future<void> save() async {
    saved = smartShuffle;
    savedMode = playbackMode;
    savedSort = photoSort;
    savedDescending = sortDescending;
  }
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

  Future<void> openSettings(WidgetTester tester, _Config config) async {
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
    await tester.tap(find.byKey(const ValueKey('settings-slideshow')));
    await tester.pumpAndSettle();
  }

  final criterion = find.byType(DropdownButtonFormField<PhotoSort>);
  final direction = find.byType(DropdownButtonFormField<bool>);

  testWidgets('Sorted keeps independent drafts and only saves on exit', (
    tester,
  ) async {
    final config = _Config()..photoSort = PhotoSort.fileName;
    await openSettings(tester, config);

    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    void expectNoSorting() {
      expect(criterion, findsNothing);
      expect(direction, findsNothing);
    }

    expectNoSorting();
    await tap(find.text('Smart Shuffle'));
    await tap(find.text('Sorted'));
    expect(find.text('File name').hitTestable(), findsOneWidget);
    expect(find.text('Ascending').hitTestable(), findsOneWidget);
    expect(preview, findsNothing);
    expect(find.text('Sort by'), findsOneWidget);
    expect(find.text('Direction'), findsOneWidget);
    await tap(criterion);
    for (final label in [
      'File name',
      'Folder and file name',
      'File type',
      'File modified',
      'Date added',
    ]) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    await tap(find.text('File type').last);
    await tap(direction);
    await tap(find.text('Descending').last);
    await tap(find.text('Shuffle'));
    expectNoSorting();
    await tap(find.text('Smart Shuffle').last);
    expectNoSorting();
    await tap(find.byType(DropdownButtonFormField<ShuffleTimeBasis>));
    await tap(find.text('File modified').last);
    await tap(find.text('Sorted').last);
    await tap(find.text('Apply'));
    expectNoSorting();
    expect(find.text('File type · Descending'), findsOneWidget);
    await tap(find.text('Sorted'));
    await tap(criterion);
    await tap(find.text('Date added').last);
    await tap(direction);
    await tap(find.text('Ascending').last);
    await tap(find.text('Cancel'));
    expect(find.text('File type · Descending'), findsOneWidget);
    expect(config.photoSort, PhotoSort.fileName);
    expect(config.sortDescending, isFalse);
    expect(config.savedMode, isNull);
    await tap(find.byIcon(Icons.arrow_back));
    expect(config.savedMode, isNull);
    await tap(find.byIcon(Icons.arrow_back));
    expect(config.savedMode, PlaybackMode.sorted);
    expect(config.savedSort, PhotoSort.fileType);
    expect(config.savedDescending, isTrue);
    expect(config.saved?.timeBasis, ShuffleTimeBasis.modified);
  });

  testWidgets(
    'preview edits the current settings draft; only Apply and leaving settings saves',
    (tester) async {
      final config = _Config()
        ..smartShuffle = const SmartShuffle(strength: 5, durationDays: 7);
      await openSettings(tester, config);
      expect(inline, findsNothing);
      final mode = find.byType(SegmentedButton<PlaybackMode>);
      expect(mode, findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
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
        await tester.ensureVisible(find.text('1 day'));
        await tester.pumpAndSettle();
        expect(find.text('1 day').hitTestable(), findsOneWidget);
      }

      Future<void> useModified() async {
        await tester.ensureVisible(basis);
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
      Future<void> selectMode(String label) async {
        final button = find.descendant(of: mode, matching: find.text(label));
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      void expectShuffle() {
        expect(find.textContaining('once per round'), findsOneWidget);
        expect(preview, findsNothing);
        expect(basis, findsNothing);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.text('Reset to defaults'), findsNothing);
      }

      await tester.tap(find.text('Smart Shuffle'));
      await tester.pumpAndSettle();
      await selectMode('Shuffle');
      expectShuffle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.text('Shuffle'), findsOneWidget);
      expect(find.text('100× · 1 day · File modified'), findsNothing);
      expect(mode, findsNothing);
      await tester.tap(find.text('Shuffle'));
      await tester.pumpAndSettle();
      expectShuffle();
      await selectMode('Smart Shuffle');
      expect(find.text('Time since modified'), findsOneWidget);
      expect(find.text('1.99×'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Shuffle'), findsOneWidget);
      expect(config.playbackMode, PlaybackMode.smartShuffle);
      expect(config.smartShuffle.strength, 5);
      expect(config.saved, isNull);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(config.saved, isNull);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(config.savedMode, PlaybackMode.shuffle);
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
            mode: PlaybackMode.smartShuffle,
            value: const SmartShuffle(),
            photoSort: PhotoSort.folderAndName,
            sortDescending: false,
            onChanged: (_, value, _, _) => applied = value,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shuffle'));
    await tester.pumpAndSettle();
    expect(find.textContaining('einmal pro Runde'), findsOneWidget);
    expect(preview, findsNothing);
    await tester.tap(find.text('Sortiert'));
    await tester.pumpAndSettle();
    expect(find.text('Sortieren nach'), findsOneWidget);
    expect(find.text('Ordner und Dateiname'), findsOneWidget);
    await tester.ensureVisible(direction);
    await tester.pumpAndSettle();
    await tester.tap(direction);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Absteigend').last);
    await tester.pumpAndSettle();
    expect(find.text('Absteigend').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('Smart Shuffle').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Smart Shuffle').last);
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
