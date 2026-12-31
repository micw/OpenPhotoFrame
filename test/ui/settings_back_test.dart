import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/models/slide_background.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingConfig extends JsonConfigService {
  final saves = <SlideBackground>[];
  var pending = Completer<void>();

  @override
  Future<void> save() {
    saves.add(slideBackground);
    return pending.future;
  }
}

class _Storage extends Fake implements StorageProvider {}

class _Photos extends Fake with ChangeNotifier implements PhotoService {
  int syncs = 0;
  int automatic = 0;
  @override
  void sourceConfigured() => automatic++;
  @override
  bool get isSyncing => false;
  @override
  Null get syncProgress => null;
  @override
  SyncStatus? get syncStatus => null;
  @override
  Future<void> triggerSyncAfterSave(Future<bool> Function() save) async {
    if (await save()) syncs++;
  }
}

Future<void> _returnToOverview(
  WidgetTester tester, {
  bool appBar = true,
}) async {
  if (appBar) {
    await tester.tap(find.byIcon(Icons.arrow_back));
  } else {
    await tester.binding.handlePopRoute();
  }
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('settings-sources')), findsOneWidget);
}

Future<_RecordingConfig> _editSettings(
  WidgetTester tester, {
  _Photos? photos,
  bool userPassword = false,
}) async {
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
  if (photos != null) config.activeSourceType = 'nextcloud_link';
  if (userPassword) {
    config.setSourceConfig('nextcloud_link', {'auth_mode': 'user_password'});
  }
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ConfigProvider>.value(value: config),
        Provider<StorageProvider>.value(value: _Storage()),
        if (photos != null)
          ChangeNotifierProvider<PhotoService>.value(value: photos),
      ],
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Text('Slideshow route')),
      ),
    ),
  );
  await tester.pumpAndSettle();
  Navigator.of(
    tester.element(find.text('Slideshow route')),
  ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('settings-slideshow')));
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
        await _returnToOverview(tester, appBar: appBar);
        expect(config.saves, isEmpty);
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
        expect(find.text('Slideshow route'), findsOneWidget);
        expect(config.saves, [SlideBackground.softPhoto]);
      },
    );
  }

  Future<void> editSource(
    WidgetTester tester, {
    String url = 'https://example.org/s/photos',
  }) async {
    await _returnToOverview(tester);
    await tester.tap(find.byKey(const ValueKey('settings-sources')));
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.keyboardType == TextInputType.url,
    );
    await tester.scrollUntilVisible(
      field,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(field, url);
    await tester.pumpAndSettle();
  }

  Future<void> syncNow(WidgetTester tester) async {
    final sync = find.text('Sync Now');
    await tester.scrollUntilVisible(
      sync,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(sync);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'switching pages keeps a WebDAV draft without exposing the URL in the menu',
    (tester) async {
      final photos = _Photos();
      final config = await _editSettings(tester, photos: photos);
      const link = 'https://example.org/s/private-share-token';
      await editSource(tester, url: link);
      await _returnToOverview(tester);
      expect(find.textContaining('private-share-token'), findsNothing);
      expect(config.saves, isEmpty);
      expect(photos.automatic, 0);
      await tester.tap(find.byKey(const ValueKey('settings-sources')));
      await tester.pumpAndSettle();
      expect(find.text(link), findsOneWidget);
      await _returnToOverview(tester);
      config.pending.complete();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(config.saves, [SlideBackground.softPhoto]);
      expect(photos.automatic, 1);
      expect(photos.syncs, 0);
    },
  );

  testWidgets('Sync Now then back requests only one manual sync', (
    tester,
  ) async {
    final photos = _Photos();
    final config = await _editSettings(tester, photos: photos);
    await editSource(tester);
    await syncNow(tester);
    expect(photos.syncs, 0);
    config.pending.complete();
    await tester.pumpAndSettle();
    expect(photos.syncs, 1);
    await _returnToOverview(tester);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('Slideshow route'), findsOneWidget);
    expect(photos.syncs, 1);
    expect(photos.automatic, 0);
  });

  testWidgets('Sync Now survives a completed swipe while saving', (
    tester,
  ) async {
    final photos = _Photos();
    final config = await _editSettings(tester, photos: photos);
    await editSource(tester);
    await syncNow(tester);
    await _returnToOverview(tester);
    await tester.dragFrom(const Offset(1, 200), const Offset(700, 0));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsNothing);
    expect(photos.syncs, 0);
    config.pending.complete();
    await tester.pumpAndSettle();
    expect(photos.syncs, 1);
    expect(photos.automatic, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('inline username whitespace does not block saving and leaving', (
    tester,
  ) async {
    final photos = _Photos();
    final config = await _editSettings(
      tester,
      photos: photos,
      userPassword: true,
    );
    await editSource(tester, url: 'https://%20alice:pw@example.org/dav');
    config.pending.complete();
    await _returnToOverview(tester);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('Slideshow route'), findsOneWidget);
    expect(config.getSourceConfig('nextcloud_link')['username'], 'alice');
    expect(photos.automatic, 1);
  });

  testWidgets('a stale manual save cannot sync a replacement source', (
    tester,
  ) async {
    final photos = _Photos();
    final config = await _editSettings(tester, photos: photos);
    await editSource(tester);
    await syncNow(tester);
    config.setSourceConfig('nextcloud_link', {
      'url': 'https://example.org/s/new',
    });
    config.pending.complete();
    await tester.pumpAndSettle();
    expect(photos.syncs, 0);
    expect(photos.automatic, 0);
  });

  testWidgets('failed Sync Now leaves the initial fetch due on exit', (
    tester,
  ) async {
    final photos = _Photos();
    final config = await _editSettings(tester, photos: photos);
    await editSource(tester);
    await syncNow(tester);
    expect(config.saves, [SlideBackground.softPhoto]);
    config.pending.completeError(StateError('write failed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not save settings'), findsOneWidget);
    expect(photos.syncs, 0);
    expect(photos.automatic, 0);
    config.pending = Completer<void>()..complete();
    await _returnToOverview(tester);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(photos.automatic, 1);
    expect(photos.syncs, 0);
  });

  testWidgets('a failed exit stays open and allows retry', (tester) async {
    final config = await _editSettings(tester);
    await _returnToOverview(tester, appBar: false);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    config.pending.completeError(StateError('write failed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not save settings'), findsOneWidget);
    expect(find.byType(SettingsScreen), findsOneWidget);

    config.pending = Completer<void>()..complete();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(config.saves, [
      SlideBackground.softPhoto,
      SlideBackground.softPhoto,
    ]);
    expect(find.text('Slideshow route'), findsOneWidget);
  });

  testWidgets(
    'a failed save after a completed swipe is visible on the slideshow',
    (tester) async {
      final config = await _editSettings(tester);
      await _returnToOverview(tester);
      await tester.dragFrom(const Offset(1, 200), const Offset(700, 0));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsNothing);
      config.pending.completeError(StateError('write failed'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not save settings'), findsOneWidget);
      expect(find.text('Slideshow route'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('A completed edge swipe saves once', (tester) async {
    final config = await _editSettings(tester);
    await _returnToOverview(tester);
    await tester.dragFrom(const Offset(1, 200), const Offset(700, 0));
    await tester.pumpAndSettle();
    expect(find.text('Slideshow route'), findsOneWidget);
    expect(config.saves, [SlideBackground.softPhoto]);
    config.pending.complete();
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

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
    expect(find.text('Soft photo background'), findsOneWidget);
    await _returnToOverview(tester, appBar: false);
    expect(config.saves, isEmpty);
    config.pending.complete();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Slideshow route'), findsOneWidget);
    expect(config.saves, [SlideBackground.softPhoto]);
  });
}
