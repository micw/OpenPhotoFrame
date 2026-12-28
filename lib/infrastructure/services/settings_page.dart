import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../l10n/app_localizations.dart';
import 'photo_service.dart';
import 'settings_service.dart';

/// Content-Security-Policy for the settings page.
const settingsPagePolicy =
    "default-src 'none'; script-src 'self'; connect-src 'self'; "
    "style-src 'self' 'unsafe-inline'; form-action 'none'; "
    "base-uri 'none'; frame-ancestors 'none'";

/// Fills in the version, the script that connects the page to the frame, and
/// the text, ranges and options from the setting definitions.
String renderSettingsPage(
  String template, {
  required String version,
  required String adapter,
}) {
  // The rest of the page is English, so the setting text is too.
  final l10n = lookupAppLocalizations(const Locale('en'));
  const escape = HtmlEscape();
  String text(SettingText? value) => escape.convert(value!(l10n));
  return template
      .replaceAllMapped(RegExp(r'@@(\w+):(\w+)(?:/(\w*))?@@'), (match) {
        final field = settingField(match[2]!);
        return switch (match[1]) {
          'label' => text(field.label),
          'hint' => text(field.hint),
          'toggle' => text(field.toggleLabel),
          'option' => text(field.option(match[3]!).label),
          'range' =>
            'min="${field.range!.min}" max="${field.range!.max}" '
                'step="${field.range!.sliderStep}"',
          // The same range for a number box in seconds.
          'seconds' => _secondsRange(field),
          'options' => [
            for (final option in field.options)
              '<option value="${option.value}">${text(option.label)}</option>',
          ].join(),
          _ => throw StateError('Unknown placeholder ${match[0]}'),
        };
      })
      .replaceAll('@@ADAPTER@@', adapter)
      .replaceAll(
        '@@APP_VERSION@@',
        version.isEmpty ? '' : ' ${escape.convert(version)}',
      );
}

String _secondsRange(SettingField field) {
  final range = field.range!;
  final perSecond = field.key.endsWith('_ms') ? 1000 : 1;
  return 'min="${range.min / perSecond}" max="${range.max / perSecond}" '
      'step="${range.step / perSecond}"';
}

/// Every file of the page that the frame shows, keyed by URL path.
Future<Map<String, Map<String, String>>> loadFrameSettingsPage(
  AssetBundle assets, {
  required String version,
}) async {
  Future<String> read(String name) => assets.loadString('assets/settings/$name');
  return {
    '/': {
      'type': 'text/html',
      'body': renderSettingsPage(
        await read('index.html'),
        version: version,
        adapter: 'frame.js',
      ),
    },
    '/settings.css': {'type': 'text/css', 'body': await read('settings.css')},
    '/settings.js': {
      'type': 'text/javascript',
      'body': await read('settings.js'),
    },
    '/frame.js': {'type': 'text/javascript', 'body': await read('frame.js')},
  };
}

/// Photo count and sync state for the bar at the top of the page.
Map<String, dynamic> settingsPageStatus(
  ConfigProvider config,
  PhotoService photos,
) => {
  'photo_count': photos.photoCount,
  'is_syncing': photos.isSyncing,
  'last_sync_iso': config.lastSuccessfulSync?.toIso8601String(),
  'last_sync_result': photos.syncStatus?.kind.name,
};
