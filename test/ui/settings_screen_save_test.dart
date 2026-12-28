import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/settings_store.dart';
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
  Future<void> triggerSync() async => syncs++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Server implements WebServerService {
  @override
  String? get serverUrl => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late JsonConfigService config;
  late _MemoryStore store;
  late SettingsService settings;
  late _Photos photos;

  Future<void> open(WidgetTester tester) async {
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

  Future<void> toggleBlur(WidgetTester tester) async {
    final blur = find.byIcon(Icons.blur_linear);
    await tester.scrollUntilVisible(blur, 100,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(blur);
    await tester.pumpAndSettle();
  }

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
}
