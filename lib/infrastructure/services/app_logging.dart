import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

/// Install once, before binding initialization, so all app callbacks (including
/// runApp) use the same zone. Only debug builds get free-form diagnostics.
Future<void> runWithAppLogging(
  Future<void> Function() start, {
  bool debug = kDebugMode,
}) {
  Logger.root.level = debug ? Level.ALL : Level.INFO;
  final output = Zone.current.print;
  if (debug) {
    Logger.root.onRecord.listen((record) {
      output('${record.level.name}: ${record.time}: ${record.message}');
      if (record.error != null) output('ERROR: ${record.error}');
      if (record.stackTrace != null) output('${record.stackTrace}');
    });
    return start();
  }

  return runZoned(() {
    Logger.root.onRecord.listen((record) {
      final status = _releaseStatus(record);
      if (status != null) output(status);
    });
    debugPrint = (message, {wrapWidth}) {};
    FlutterError.onError = (details) => output('ERROR: Flutter framework');
    PlatformDispatcher.instance.onError = (error, stack) {
      output('ERROR: Unhandled application error');
      return true; // Do not let the engine print the exception and stack.
    };
    return start();
  }, zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}));
}

final _downloadCounts = RegExp(r'^Downloading [0-9]+/[0-9]+\.\.\.$');

// Match complete statuses, never prefixes. Even logger and level names may
// contain arbitrary text. Never format errors, stacks, or unknown messages.
String? _releaseStatus(LogRecord record) {
  const statuses = {
    'Initializing PhotoService...',
    'Photo directory changed, reinitializing...',
    'Connection test successful',
    'Connection test failed',
    'Listing remote files...',
    'Sync completed successfully',
    'Sync was cancelled',
    'Sync failed',
    'Initial sync failed',
    'Scheduled sync failed, will retry on next interval',
    'Photo permission not granted',
    'Error scanning photos',
    'Storage unavailable',
    'Cannot prepare storage',
    'Retrying migration on next start',
    'Using temporary photo catalog',
    'Config saved successfully',
    'Failed to load config',
    'Failed to save config',
    'Update check failed',
    'Download/install failed',
  };
  final severity = record.level >= Level.SEVERE
      ? 'ERROR'
      : record.level >= Level.WARNING
      ? 'WARNING'
      : 'INFO';
  if (statuses.contains(record.message) ||
      (record.loggerName == 'WebDavSyncService' &&
          _downloadCounts.hasMatch(record.message))) {
    return '$severity: ${record.message}';
  }
  if (record.level < Level.WARNING) return null;
  const components = {
    'SlideshowScreen',
    'ExifMetadataProvider',
    'GeocodingService',
    'PhotoService',
    'WebDavSyncService',
    'HybridPhotoRepository',
    'FileSystemPhotoRepository',
    'JsonConfigService',
    'NativeUpdaterService',
  };
  return '$severity: ${components.contains(record.loggerName) ? record.loggerName : 'Application'}';
}
