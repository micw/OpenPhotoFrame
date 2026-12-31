import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/models/update_channel.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/dialogs/update_dialog.dart';
import 'package:open_photo_frame/ui/widgets/update_settings_section.dart';
import 'package:provider/provider.dart';

class _Config extends JsonConfigService {
  final saves = <(UpdateChannel, bool, bool)>[];
  bool failSave = false;

  @override
  Future<void> save() async {
    if (failSave) throw StateError('write failed');
    saves.add((autoUpdateChannel, autoUpdateEnabled, autoUpdateSilent));
    notifyListeners();
  }
}

class _Updates extends UpdateService {
  _Updates(this.config) : super(configProvider: config);

  final _Config config;
  int manualChecks = 0;
  @override
  double? downloadProgress;
  @override
  bool isBusy = false;

  UpdateChannel? _channel;
  UpdateCheckStatus? _status;

  @override
  UpdateCheckStatus? get lastStatus =>
      config.autoUpdateChannel == _channel ? _status : null;

  @override
  Future<UpdateInfo?> checkForUpdate({bool manual = false}) async {
    expect(manual, isTrue);
    expect(config.saves.single, (config.autoUpdateChannel, true, true));
    manualChecks++;
    report(UpdateCheckStatus.failed);
    return null;
  }

  void report(UpdateCheckStatus status) {
    _channel = config.autoUpdateChannel;
    _status = status;
    notifyListeners();
  }
}

void main() {
  late _Config config;
  late _Updates updates;

  setUp(() {
    config = _Config();
    updates = _Updates(config);
  });

  Future<void> showSettings(
    WidgetTester tester, {
    bool owner = false,
    String language = 'en',
    Future<bool> Function()? saveSettings,
  }) async {
    final draft = UpdateSettingsDraft(config);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConfigProvider>.value(value: config),
          ChangeNotifierProvider<UpdateService>.value(value: updates),
        ],
        child: MaterialApp(
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          initialRoute: '/settings',
          home: const SizedBox.shrink(),
          routes: {
            '/settings': (_) => Scaffold(
              body: SingleChildScrollView(
                child: UpdateSettingsSection(
                  draft: draft,
                  saveSettings: () async {
                    draft.applyTo(config);
                    await config.save();
                    return saveSettings == null || await saveSettings();
                  },
                  installedVersion: '1.13.0-dev-0042',
                  isDeviceOwner: owner,
                ),
              ),
            ),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a failed save stops a manual update check', (tester) async {
    config.autoUpdateEnabled = true;
    await showSettings(tester, saveSettings: () async => false);
    await tester.ensureVisible(find.text('Check now'));
    await tester.tap(find.text('Check now'));
    await tester.pumpAndSettle();
    expect(config.saves, hasLength(1));
    expect(updates.manualChecks, 0);
  });

  testWidgets('a failed skip shows a localized save error', (tester) async {
    config.failSave = true;
    await showSettings(tester, language: 'de');
    showUpdateDialog(
      tester.element(find.byType(UpdateSettingsSection)),
      const UpdateInfo(
        version: '2.0.0',
        tag: 'v2.0.0',
        assetName: 'test.apk',
        downloadUrl: '',
        channel: UpdateChannel.stable,
      ),
      updates,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Überspringen'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('nicht gespeichert'), findsOneWidget);
  });

  testWidgets(
    'manual checks are opt-in and silent install requires Device Owner',
    (tester) async {
      await showSettings(tester);
      expect(find.text('Installed version: 1.13.0-dev-0042'), findsOneWidget);
      expect(find.text('Check now'), findsNothing);
      await tester.tap(find.text('Automatic updates'));
      await tester.pumpAndSettle();
      expect(find.text('Check now'), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(find.textContaining('master may be unstable'), findsOneWidget);
      expect(
        tester
            .widget<RadioGroup<UpdateChannel>>(
              find.byType(RadioGroup<UpdateChannel>),
            )
            .groupValue,
        UpdateChannel.stable,
      );
    },
  );

  for (final (initial, target, label) in [
    (UpdateChannel.stable, UpdateChannel.development, 'Development (master)'),
    (UpdateChannel.development, UpdateChannel.stable, 'Stable (recommended)'),
  ]) {
    testWidgets(
      'switching to $label preserves silent install and only saves on Check now',
      (tester) async {
        config
          ..autoUpdateChannel = initial
          ..autoUpdateEnabled = true
          ..autoUpdateSilent = true
          ..autoUpdateLastCheck = DateTime(2026, 8, 15, 11, 25);
        updates.report(UpdateCheckStatus.upToDate);
        final saved = Completer<void>();
        await showSettings(
          tester,
          owner: true,
          saveSettings: () async {
            await saved.future;
            return true;
          },
        );
        expect(find.textContaining('11:25'), findsOneWidget);
        expect(find.text("You're up to date."), findsOneWidget);
        final silent = find.byType(CheckboxListTile);
        expect(tester.widget<CheckboxListTile>(silent).value, isTrue);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(tester.widget<CheckboxListTile>(silent).value, isTrue);
        expect(find.textContaining('11:25'), findsNothing);
        expect(find.text("You're up to date."), findsNothing);
        expect(config.saves, isEmpty);
        expect(config.autoUpdateChannel, initial);
        expect(config.autoUpdateSilent, isTrue);
        await tester.ensureVisible(find.text('Check now'));
        await tester.tap(find.text('Check now'));
        await tester.pumpAndSettle();
        expect(config.saves.single, (target, true, true));
        expect(updates.manualChecks, 0);
        saved.complete();
        await tester.pumpAndSettle();
        expect(updates.manualChecks, 1);
        expect(
          find.textContaining('Could not check for updates'),
          findsOneWidget,
        );
        expect(find.text("You're up to date."), findsNothing);
        expect(find.textContaining('Last successful check:'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'disabling resets the silent draft and system Back does not save',
    (tester) async {
      await showSettings(tester, owner: true);
      await tester.tap(find.text('Automatic updates'));
      await tester.pumpAndSettle();
      final silent = find.byType(CheckboxListTile);
      await tester.tap(silent);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(silent).value, isTrue);
      expect(config.autoUpdateEnabled, isFalse);
      expect(config.autoUpdateSilent, isFalse);
      await tester.tap(find.text('Automatic updates'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Automatic updates'));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(silent).value, isFalse);
      await tester.tap(find.text('Development (master)'));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(silent).value, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(UpdateSettingsSection), findsNothing);
      expect(config.autoUpdateChannel, UpdateChannel.stable);
      expect(config.autoUpdateEnabled, isFalse);
      expect(config.saves, isEmpty);
    },
  );

  testWidgets('silent progress replaces availability in the status line', (
    tester,
  ) async {
    config
      ..autoUpdateEnabled = true
      ..autoUpdateSilent = true;
    await showSettings(tester, language: 'de', owner: true);
    updates.isBusy = true;
    updates.report(UpdateCheckStatus.downloading);
    await tester.pump();
    final button = find.widgetWithText(OutlinedButton, 'Jetzt prüfen');
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    expect(find.text('Wird heruntergeladen…'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    updates.downloadProgress = 0.427;
    updates.report(UpdateCheckStatus.downloading);
    await tester.pump();
    expect(find.text('Update wird heruntergeladen … 42 %'), findsOneWidget);
    expect(find.text('Update verfügbar'), findsNothing);
    updates.report(UpdateCheckStatus.preparingInstall);
    await tester.pump();
    expect(find.text('Installation wird vorbereitet …'), findsOneWidget);
    expect(find.textContaining('42 %'), findsNothing);
    updates.isBusy = false;
    updates.report(UpdateCheckStatus.installStarted);
    await tester.pump();
    expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
    expect(find.text('Installation an Android übergeben.'), findsOneWidget);
    updates.report(UpdateCheckStatus.installFailed);
    await tester.pump();
    expect(find.textContaining('Update konnte nicht'), findsOneWidget);
    await tester.tap(find.text('Entwicklung (master)'));
    await tester.pump();
    expect(find.textContaining('Update konnte nicht'), findsNothing);
  });

  testWidgets(
    'German status distinguishes a previous successful check from a later error',
    (tester) async {
      config.autoUpdateEnabled = true;
      await showSettings(tester, language: 'de');
      expect(find.text('Stabil (empfohlen)'), findsOneWidget);
      expect(find.textContaining('instabil'), findsOneWidget);
      expect(find.text('Kein Prüfergebnis verfügbar.'), findsOneWidget);
      config.autoUpdateLastCheck = DateTime(2026, 8, 15, 11, 25);
      updates.report(UpdateCheckStatus.checking);
      await tester.pumpAndSettle();
      expect(find.text('Suche nach Updates…'), findsOneWidget);

      updates.report(UpdateCheckStatus.incompatible);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Letzte erfolgreiche Prüfung:'),
        findsOneWidget,
      );
      expect(find.textContaining('Keine kompatible APK'), findsOneWidget);
    },
  );
}
