import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:open_photo_frame/infrastructure/services/app_logging.dart';

void main() {
  test('release console only emits reviewed operational status', () async {
    final lines = <String>[];
    final dispatcher = PlatformDispatcher.instance;
    final oldHandler = dispatcher.onError;
    final oldFlutterHandler = FlutterError.onError;
    final oldPrint = debugPrint;
    final oldLevel = Logger.root.level;
    addTearDown(() {
      dispatcher.onError = oldHandler;
      FlutterError.onError = oldFlutterHandler;
      debugPrint = oldPrint;
      Logger.root.clearListeners();
      Logger.root.level = oldLevel;
    });

    const photo = '/synthetic-folder/synthetic-photo.jpg';
    const location = 'Synthetic Town (12.34567, 76.54321)';
    const url = 'https://fake:secret@example.invalid/s/share-id?token=private';
    final error = Exception('$url\nAuthorization: Bearer synthetic-token');
    final stack = StackTrace.fromString('at $photo');
    await runZoned(
      () => runWithAppLogging(() async {
        final sync = Logger('WebDavSyncService');
        sync.info('Testing connection to $url');
        sync.info('Sync completed successfully: $photo');
        sync.info('Downloading 2/5...\n$photo');
        sync.info('Downloading 2/5...');
        sync.info('Sync completed successfully');
        sync.severe('Sync failed', error, stack);
        Logger('SlideshowScreen').info('Location: $location');
        Logger('SlideshowScreen').warning('Skipping $photo', error, stack);
        Logger('GeocodingService').warning('Error for $location: $error');
        Logger('synthetic-logger').log(const Level('secret-level', 900), url);
        await Future<void>.delayed(Duration.zero);
        // ignore: avoid_print
        print('Error scheduling wake-up: $error');
        debugPrint(photo);
        FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stack),
        );
        expect(dispatcher.onError!(error, stack), isTrue);
      }, debug: false),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, [
      'INFO: Downloading 2/5...',
      'INFO: Sync completed successfully',
      'ERROR: Sync failed',
      'WARNING: SlideshowScreen',
      'WARNING: GeocodingService',
      'WARNING: Application',
      'ERROR: Flutter framework',
      'ERROR: Unhandled application error',
    ]);
  });
}
