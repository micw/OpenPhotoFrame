import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/infrastructure/services/settings_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/shared_settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

class _Photos extends ChangeNotifier implements PhotoService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Updates extends ChangeNotifier implements UpdateService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}


void main() {
  late List<String> events;
  late MethodChannel channel;
  bool? result;
  var returned = false;

  Future<void> open(WidgetTester tester, {bool starts = true}) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    PackageInfo.setMockInitialValues(
      appName: 'a',
      packageName: 'a',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    rootBundle.clear(); // cached files belong to the previous test
    events = [];
    returned = false;
    result = null;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'resize') {
        final size = call.arguments as Map;
        return {'width': size['width'], 'height': size['height']};
      }
      if (call.method != 'create') return null;
      final id = (call.arguments as Map)['id'] as int;
      channel = MethodChannel('openphotoframe/settings_page_$id');
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'start' && !starts) {
          throw PlatformException(code: 'unavailable', message: 'No WebView');
        }
        if (call.method == 'send') events.add(call.arguments as String);
        return null;
      });
      return 0;
    });
    final config = JsonConfigService();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConfigProvider>.value(value: config),
          ChangeNotifierProvider<PhotoService>(create: (_) => _Photos()),
          ChangeNotifierProvider<UpdateService>(create: (_) => _Updates()),
          Provider<SettingsService>.value(
            value: SettingsService(config: config, store: config),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => const SharedSettingsScreen(),
                  ),
                );
                returned = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Sends a message from the page. The reply is not awaited.
  Future<void> message(
    WidgetTester tester,
    String action, [
    Map<String, Object?> data = const {},
  ]) async {
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(
          'message',
          jsonEncode({'id': 1, 'action': action, 'data': data}),
        ),
      ),
      (_) {},
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  void screenTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

  screenTest('returns to the full settings if the page cannot start', (
    tester,
  ) async {
    await open(tester, starts: false);
    await tester.pumpAndSettle();
    expect(returned, true);
    expect(result, false);
  });

  screenTest('returns to the full settings if the page stays silent', (
    tester,
  ) async {
    await open(tester);
    expect(returned, false);
    await tester.pump(SharedSettingsScreen.startTimeout);
    await tester.pump(const Duration(seconds: 1));
    expect(returned, true);
    expect(result, false);
  });

  screenTest('Back asks before discarding edits', (tester) async {
    await open(tester);
    await message(tester, 'ready');
    await tester.pump(SharedSettingsScreen.startTimeout);
    expect(returned, false);

    await tester.tap(find.byType(BackButton));
    await tester.pump();
    expect(events, ['{"event":"back"}']);
    await message(tester, 'close', {'unsaved': true});
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(returned, false);

    await message(tester, 'close', {'unsaved': true});
    await tester.tap(find.text('Discard my changes'));
    await tester.pumpAndSettle();
    expect(returned, true);
    expect(result, true);
  });

  screenTest('Back still works if the page stops answering', (tester) async {
    await open(tester);
    await message(tester, 'ready');
    await tester.tap(find.byType(BackButton));
    await tester.pump(SharedSettingsScreen.backTimeout);
    await tester.pumpAndSettle();
    expect(find.text('The settings page is not responding.'), findsOneWidget);
    await tester.tap(find.text('Discard my changes'));
    await tester.pumpAndSettle();
    expect(returned, true);
  });

  screenTest('a crash closes an open question and the page', (tester) async {
    await open(tester);
    await message(tester, 'ready');
    await message(tester, 'confirm', {'message': 'Replace?'});
    expect(find.text('Replace?'), findsOneWidget);
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('failed')),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('Replace?'), findsNothing);
    expect(returned, true);
    expect(result, false);
  });
}
