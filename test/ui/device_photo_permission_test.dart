import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/settings_screen.dart';
import 'package:open_photo_frame/ui/widgets/device_album_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:provider/provider.dart';

class _Android {
  String sdk = '36';
  PermissionStatus status = PermissionStatus.denied;
  PermissionStatus? afterRequest;
  final checks = <int>[];
  final requests = <int>[];
  final albumTypes = <int>[];
  int settingsOpened = 0;
  bool failCheck = false;
  bool failListing = false;
  Completer<void>? pendingCheck;
  Completer<void>? pendingListing;

  Future<Object> permissions(MethodCall call) async {
    switch (call.method) {
      case 'checkPermissionStatus':
        checks.add(call.arguments as int);
        await pendingCheck?.future;
        if (failCheck) throw PlatformException(code: 'check failed');
        return status.index;
      case 'requestPermissions':
        final permission = (call.arguments as List).single as int;
        requests.add(permission);
        status = afterRequest ?? status;
        // Force a stale dialog result; the current grant must win.
        return {permission: PermissionStatus.denied.index};
      case 'openAppSettings':
        settingsOpened++;
        return true;
      default:
        throw UnsupportedError(call.method);
    }
  }

  Future<Object> photoManager(MethodCall call) async {
    switch (call.method) {
      case 'systemVersion':
        return sdk;
      case 'getAssetPathList':
        albumTypes.add(call.arguments['type'] as int);
        final name = 'Album ${albumTypes.length}';
        await pendingListing?.future;
        if (failListing) throw PlatformException(code: 'listing failed');
        return {
          'data': [
            {'id': 'saved', 'name': name, 'isAll': false},
          ],
        };
      default:
        throw UnsupportedError(call.method);
    }
  }
}

Future<void> _show(
  WidgetTester tester,
  _Android android, {
  bool active = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 2000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  tester.binding.defaultBinaryMessenger
    ..setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => '/documents',
    )
    ..setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      android.permissions,
    )
    ..setMockMethodCallHandler(
      const MethodChannel('com.fluttercandies/photo_manager'),
      android.photoManager,
    );
  PackageInfo.setMockInitialValues(
    appName: 'Test',
    packageName: 'test',
    version: '1',
    buildNumber: '1',
    buildSignature: '',
  );
  final config = JsonConfigService()
    ..activeSourceType = active ? 'device_photos' : ''
    ..setSourceConfig('device_photos', {'albumId': 'saved'});
  await tester.pumpWidget(
    ChangeNotifierProvider<ConfigProvider>.value(
      value: config,
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SettingsScreen(android: true),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('settings-sources')));
  await tester.pumpAndSettle();
}

Future<void> _resume(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'denial stops loading; retry accepts a partial grant and keeps selection',
    (tester) async {
      final android = _Android();
      await _show(tester, android);
      await tester.tap(find.text('Device Photos'));
      await tester.pumpAndSettle();
      expect(find.text('Loading albums...'), findsNothing);
      expect(find.text('Photo permission denied'), findsOneWidget);
      expect(android.albumTypes, isEmpty);
      await _resume(tester);
      expect(android.requests, [Permission.photos.value]);
      android.afterRequest = PermissionStatus.limited;
      await tester.tap(find.text('Refresh albums'));
      await tester.pumpAndSettle();
      expect(android.requests, [
        Permission.photos.value,
        Permission.photos.value,
      ]);
      expect(android.albumTypes, [RequestType.image.value]);
      expect(find.text('Album 1'), findsOneWidget);
    },
  );

  testWidgets('resume discards stale albums after access changes mid-listing', (
    tester,
  ) async {
    final pending = Completer<void>();
    final android = _Android()
      ..status = PermissionStatus.granted
      ..pendingListing = pending;
    await _show(tester, android);
    await tester.tap(find.text('Device Photos'));
    await tester.pump();
    expect(android.albumTypes, hasLength(1));
    android.status = PermissionStatus.denied;
    await _resume(tester);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(DeviceAlbumPicker), findsNothing);
    expect(find.text('Photo permission denied'), findsOneWidget);
    expect(android.requests, isEmpty);
  });

  testWidgets('returning from settings checks grants without prompting', (
    tester,
  ) async {
    final android = _Android()..status = PermissionStatus.permanentlyDenied;
    await _show(tester, android, active: true);
    await tester.tap(find.widgetWithText(TextButton, 'Settings'));
    await tester.pumpAndSettle();
    expect(android.settingsOpened, 1);
    android.status = PermissionStatus.granted;
    await _resume(tester);
    expect(find.text('Album 1'), findsOneWidget);
    android.status = PermissionStatus.denied;
    await _resume(tester);
    expect(find.byType(DeviceAlbumPicker), findsNothing);
    expect(find.text('Refresh albums'), findsOneWidget);
    expect(android.requests, isEmpty);
    expect(android.checks, List.filled(3, Permission.photos.value));
  });

  testWidgets(
    'permission and album errors remain retryable on legacy Android',
    (tester) async {
      final android = _Android()
        ..sdk = '32'
        ..failCheck = true;
      await _show(tester, android, active: true);
      expect(find.textContaining('check failed'), findsOneWidget);
      android
        ..failCheck = false
        ..afterRequest = PermissionStatus.granted
        ..failListing = true;
      await tester.tap(find.text('Refresh albums'));
      await tester.pumpAndSettle();
      expect(find.textContaining('listing failed'), findsOneWidget);
      android.failListing = false;
      await tester.tap(find.text('Refresh albums'));
      await tester.pumpAndSettle();
      expect(find.text('Album 2'), findsOneWidget);
      expect(android.requests, [Permission.storage.value]);
    },
  );

  testWidgets(
    'switching away and back discards a late listing; disposal cancels a prompt',
    (tester) async {
      final first = Completer<void>();
      final android = _Android()
        ..status = PermissionStatus.granted
        ..pendingListing = first;
      await _show(tester, android);
      await tester.tap(find.text('Device Photos'));
      await tester.pump();
      expect(find.text('Loading albums...'), findsOneWidget);
      await tester.tap(find.text('App Folder'));
      await tester.pumpAndSettle();
      android.pendingListing = null;
      await tester.tap(find.text('Device Photos'));
      await tester.pumpAndSettle();
      first.complete();
      await tester.pumpAndSettle();
      expect(find.text('Album 2'), findsOneWidget);
      final check = Completer<void>();
      android
        ..status = PermissionStatus.denied
        ..pendingCheck = check;
      await tester.tap(find.byTooltip('Refresh albums'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      check.complete();
      await tester.pumpAndSettle();
      expect(android.requests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
