import 'dart:convert';

import 'package:logging/logging.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/settings_store.dart';
import '../../l10n/app_localizations.dart';
import 'android_runtime_settings_sync.dart';
import 'icloud_album_source_config.dart';
import 'webdav_source_config.dart';

/// Another editor changed the same settings after this editor read them.
class SettingsConflictException implements Exception {
  const SettingsConflictException(this.keys, this.revision);

  final Set<String> keys;

  /// Pass this revision to replace the other editor's values.
  final String revision;
}

class SettingsValidationException implements Exception {
  const SettingsValidationException(this.errors);

  /// Error message for each rejected key.
  final Map<String, String> errors;

  @override
  String toString() =>
      errors.entries.map((e) => '${e.key}: ${e.value}').join('; ');
}

/// The primary config file could not be written. No setting changed.
class SettingsWriteException implements Exception {
  const SettingsWriteException(this.cause);

  final Object cause;

  @override
  String toString() => 'Could not write settings: $cause';
}

class SettingsSaveResult {
  const SettingsSaveResult({
    required this.revision,
    required this.changedKeys,
    this.warnings = const [],
  });

  final String revision;
  final Set<String> changedKeys;

  /// Settings were saved, but a secondary copy was not updated.
  final List<String> warnings;
}

typedef SettingText = String Function(AppLocalizations l10n);

/// Whole numbers from [min] to [max] in steps of [step].
class SettingRange {
  const SettingRange(this.min, this.max, [this.step = 1]);

  final int min;
  final int max;
  final int step;

  int get divisions => (max - min) ~/ step;

  /// The allowed value closest to [value].
  int snap(num value) =>
      min + ((value.clamp(min, max) - min) / step).round() * step;

  String? check(Object? v) =>
      v is int && v >= min && v <= max && (v - min) % step == 0
      ? null
      : 'Must be $min to $max${step == 1 ? '' : ' in steps of $step'}.';
}

class SettingOption {
  const SettingOption(this.value, this.label, {this.shortLabel});

  final String value;
  final SettingText label;

  /// Shown where [label] does not fit.
  final String? shortLabel;
}

/// One setting: its storage, allowed values and text for every editor.
class SettingField {
  SettingField(
    this.key,
    this.read,
    this.check, {
    String? storageKey,
    this.group,
    this.localOnly = false,
    this.checksConflicts = true,
    this.label,
    this.hint,
    this.toggleLabel,
  }) : storageKey = storageKey ?? key,
       range = null,
       options = const [];

  SettingField.range(
    this.key,
    this.read,
    SettingRange this.range, {
    required this.label,
    this.hint,
  }) : storageKey = key,
       check = range.check,
       options = const [],
       group = null,
       localOnly = false,
       checksConflicts = true,
       toggleLabel = null;

  SettingField.options(
    this.key,
    this.read,
    this.options, {
    this.label,
    this.group,
  }) : storageKey = key,
       check = _oneOf(options),
       range = null,
       localOnly = false,
       checksConflicts = true,
       hint = null,
       toggleLabel = null;

  final String key;
  final String storageKey;
  final Object? Function(ConfigProvider config) read;

  /// Returns an error message, or null if the value is allowed.
  final String? Function(Object? value) check;

  /// Fields in one group conflict with each other.
  final String? group;

  /// Only the frame's own settings screen may change this field.
  final bool localOnly;
  final bool checksConflicts;

  /// Null if the editors use different controls for this setting.
  final SettingText? label;
  final SettingText? hint;

  /// Label of the switch that turns an optional setting on.
  final SettingText? toggleLabel;
  final SettingRange? range;
  final List<SettingOption> options;

  /// The option for [value], or the first option if [value] is not supported.
  SettingOption option(String value) => options.firstWhere(
    (option) => option.value == value,
    orElse: () => options.first,
  );
}

String? _bool(Object? v) => v is bool ? null : 'Must be true or false.';

String? _string(Object? v) => v is String ? null : 'Must be text.';

String? _map(Object? v) => v is Map ? null : 'Must be an object.';

String? Function(Object?) _range(int min, int max) =>
    SettingRange(min, max).check;

String? Function(Object?) _nullable(String? Function(Object?) check) =>
    (v) => v == null ? null : check(v);

String? Function(Object?) _oneOf(List<SettingOption> options) =>
    (v) => options.any((option) => option.value == v) ? null : 'Not a supported option.';

String? _albums(Object? v) {
  final rows = v is Map ? v['albums'] : null;
  if (rows is! List) return 'Must contain a list of albums.';
  for (final row in rows) {
    if (row is! Map ||
        row['url'] is! String ||
        (row['url'] as String).trim().isEmpty) {
      return 'Every album needs a URL.';
    }
    if (row['description'] is! String? || row['enabled'] is! bool?) {
      return 'An album has an invalid description or enabled value.';
    }
  }
  return null;
}

final _corners = [
  SettingOption('bottomRight', (l) => l.positionBottomRight),
  SettingOption('bottomLeft', (l) => l.positionBottomLeft),
  SettingOption('topRight', (l) => l.positionTopRight),
  SettingOption('topLeft', (l) => l.positionTopLeft),
];
final _sizes = [
  SettingOption('small', (l) => l.sizeSmall, shortLabel: 'S'),
  SettingOption('medium', (l) => l.sizeMedium, shortLabel: 'M'),
  SettingOption('large', (l) => l.sizeLarge, shortLabel: 'L'),
];
const _remoteSources = {'', 'icloud_album', 'nextcloud_link'};

String _nextcloudUrl(ConfigProvider c) =>
    c.getSourceConfig('nextcloud_link')['url'] as String? ?? '';

/// The one definition of every setting that an editor can change.
final List<SettingField> _fields = [
  // Source
  SettingField.options(
    'active_source',
    (c) => c.activeSourceType,
    [
      SettingOption('', (l) => l.appFolder),
      SettingOption('device_photos', (l) => l.devicePhotos),
      SettingOption('icloud_album', (l) => l.icloudAlbum),
      SettingOption('nextcloud_link', (l) => l.nextcloud),
    ],
    group: 'source',
  ),
  SettingField(
    'custom_photo_path',
    (c) => c.customPhotoPath,
    _nullable(_string),
    group: 'source',
    localOnly: true,
  ),
  SettingField(
    'device_photos',
    (c) => {'albumId': c.getSourceConfig('device_photos')['albumId']},
    _map,
    storageKey: 'sources.device_photos',
    group: 'source',
    localOnly: true,
  ),
  SettingField(
    'icloud_album',
    (c) => {
      'albums': ICloudAlbumSourceConfig.fromMap(
        c.getSourceConfig('icloud_album'),
      ).albums.map((album) => album.toRow()).toList(),
    },
    _albums,
    storageKey: 'sources.icloud_album',
  ),
  // These three fields share one stored object. See [_storageChanges].
  SettingField(
    'nextcloud_link',
    (c) => c.getSourceConfig('nextcloud_link')..remove('cached_folders'),
    _map,
    group: 'nextcloud',
    localOnly: true,
  ),
  SettingField('nextcloud_url', _nextcloudUrl, _string, group: 'nextcloud'),
  SettingField(
    'nextcloud_cached_folders',
    (c) => c.getSourceConfig('nextcloud_link')['cached_folders'] ?? const [],
    (v) => v is List ? null : 'Must be a list.',
    localOnly: true,
    checksConflicts: false,
  ),
  // Slideshow
  SettingField.range(
    'slide_duration_seconds',
    (c) => c.slideDurationSeconds,
    const SettingRange(10, 3600, 10),
    label: (l) => l.slideDuration,
  ),
  SettingField.range(
    'transition_duration_ms',
    (c) => c.transitionDurationMs,
    const SettingRange(500, 5000, 100),
    label: (l) => l.transitionDuration,
  ),
  SettingField(
    'blur_borders',
    (c) => c.blurBorders,
    _bool,
    label: (l) => l.blurBorders,
    hint: (l) => l.blurBordersSubtitle,
  ),
  // Sync
  SettingField.range(
    'sync_interval_minutes',
    (c) => c.syncIntervalMinutes,
    const SettingRange(0, 180, 5),
    label: (l) => l.autoSyncInterval,
  ),
  SettingField.range(
    'sync_timeout_seconds',
    (c) => c.syncTimeoutSeconds,
    const SettingRange(15, 120, 15),
    label: (l) => l.syncTimeout,
    hint: (l) => l.syncTimeoutSubtitle,
  ),
  SettingField(
    'delete_orphaned_files',
    (c) => c.deleteOrphanedFiles,
    _bool,
    label: (l) => l.deleteOrphanedFiles,
    hint: (l) => l.deleteOrphanedFilesSubtitle,
  ),
  // Clock
  SettingField(
    'show_clock',
    (c) => c.showClock,
    _bool,
    label: (l) => l.showClock,
    hint: (l) => l.showClockSubtitle,
  ),
  SettingField.options(
    'clock_size',
    (c) => c.clockSize,
    _sizes,
    label: (l) => l.size,
  ),
  SettingField.options(
    'clock_position',
    (c) => c.clockPosition,
    _corners,
    label: (l) => l.position,
  ),
  // Photo info
  SettingField(
    'show_photo_info',
    (c) => c.showPhotoInfo,
    _bool,
    label: (l) => l.showPhotoInfo,
    hint: (l) => l.showPhotoInfoSubtitle,
  ),
  SettingField.options(
    'photo_info_position',
    (c) => c.photoInfoPosition,
    _corners,
    label: (l) => l.position,
  ),
  SettingField.options(
    'photo_info_size',
    (c) => c.photoInfoSize,
    [
      SettingOption('xsmall', (l) => l.sizeXSmall, shortLabel: 'XS'),
      ..._sizes,
    ],
    label: (l) => l.size,
  ),
  SettingField(
    'use_script_font',
    (c) => c.useScriptFontForMetadata,
    _bool,
    storageKey: 'use_script_font_for_metadata',
    label: (l) => l.useScriptFont,
    hint: (l) => l.useScriptFontSubtitle,
  ),
  SettingField(
    'geocoding_enabled',
    (c) => c.geocodingEnabled,
    _bool,
    label: (l) => l.resolveLocationNames,
    hint: (l) => l.resolveLocationNamesSubtitle,
  ),
  // Schedule
  SettingField(
    'schedule_enabled',
    (c) => c.scheduleEnabled,
    _bool,
    label: (l) => l.dayNightSchedule,
    hint: (l) => l.dayNightScheduleSubtitle,
  ),
  SettingField(
    'day_start_hour',
    (c) => c.dayStartHour,
    _range(0, 23),
    group: 'day_start',
    label: (l) => l.dayStartsAt,
  ),
  SettingField(
    'day_start_minute',
    (c) => c.dayStartMinute,
    _range(0, 59),
    group: 'day_start',
    label: (l) => l.dayStartsAt,
  ),
  SettingField(
    'night_start_hour',
    (c) => c.nightStartHour,
    _range(0, 23),
    group: 'night_start',
    label: (l) => l.nightStartsAt,
  ),
  SettingField(
    'night_start_minute',
    (c) => c.nightStartMinute,
    _range(0, 59),
    group: 'night_start',
    label: (l) => l.nightStartsAt,
  ),
  SettingField(
    'fri_sat_night_start_hour',
    (c) => c.fridaySaturdayNightStartHour,
    _nullable(_range(0, 23)),
    storageKey: 'friday_saturday_night_start_hour',
    group: 'fri_sat',
    label: (l) => l.differentNightTimeFridaysAndSaturdays,
    toggleLabel: (l) => l.differentNightTimeOnFridaysAndSaturdays,
  ),
  SettingField(
    'fri_sat_night_start_minute',
    (c) => c.fridaySaturdayNightStartMinute,
    _nullable(_range(0, 59)),
    storageKey: 'friday_saturday_night_start_minute',
    group: 'fri_sat',
    label: (l) => l.differentNightTimeFridaysAndSaturdays,
    toggleLabel: (l) => l.differentNightTimeOnFridaysAndSaturdays,
  ),
  // Display
  SettingField.options(
    'screen_orientation',
    (c) => c.screenOrientation,
    [
      SettingOption('auto', (l) => l.screenOrientationAuto),
      SettingOption('portraitUp', (l) => l.screenOrientationPortraitUp),
      SettingOption('portraitDown', (l) => l.screenOrientationPortraitDown),
      SettingOption('landscapeLeft', (l) => l.screenOrientationLandscapeLeft),
      SettingOption('landscapeRight', (l) => l.screenOrientationLandscapeRight),
    ],
    label: (l) => l.screenOrientation,
  ),
  SettingField(
    'use_native_screen_off',
    (c) => c.useNativeScreenOff,
    _bool,
    label: (l) => l.nativeScreenOff,
    hint: (l) => l.nativeScreenOffEnabledSubtitle,
  ),
  // Android
  SettingField(
    'autostart_on_boot',
    (c) => c.autostartOnBoot,
    _bool,
    label: (l) => l.startOnBoot,
    hint: (l) => l.startOnBootSubtitle,
  ),
  SettingField(
    'keep_alive_enabled',
    (c) => c.keepAliveEnabled,
    _bool,
    label: (l) => l.keepAppRunning,
    hint: (l) => l.keepAppRunningSubtitle,
  ),
  SettingField(
    'wifi_adb_enabled',
    (c) => c.wifiAdbEnabled,
    _bool,
    label: (l) => l.wifiAdb,
    hint: (l) => l.wifiAdbSubtitle,
  ),
  SettingField(
    'web_ui_password',
    (c) => c.webUiPassword,
    _string,
    label: (l) => l.webUiPassword,
    hint: (l) => l.webUiPasswordSubtitle,
  ),
  SettingField(
    'auto_update_enabled',
    (c) => c.autoUpdateEnabled,
    _bool,
    label: (l) => l.autoUpdateTitle,
    hint: (l) => l.autoUpdateSubtitle,
  ),
  SettingField(
    'auto_update_silent',
    (c) => c.autoUpdateSilent,
    _bool,
    localOnly: true,
    label: (l) => l.autoUpdateSilentTitle,
    hint: (l) => l.autoUpdateSilentSubtitle,
  ),
];

final Map<String, SettingField> _fieldsByKey = {for (final f in _fields) f.key: f};

/// The definition of the setting named [key].
SettingField settingField(String key) => _fieldsByKey[key]!;

const _nextcloudKeys = {
  'nextcloud_link',
  'nextcloud_url',
  'nextcloud_cached_folders',
};

/// Reads, validates and saves settings for every settings editor.
class SettingsService {
  SettingsService({
    required ConfigProvider config,
    required SettingsStore store,
    AndroidRuntimeSettingsSync? runtimeSync,
  }) : _config = config,
       _store = store,
       _runtimeSync = runtimeSync ?? AndroidRuntimeSettingsSync() {
    _observe();
  }

  static const _runtimeKeys = {
    'autostart_on_boot',
    'keep_alive_enabled',
    'wifi_adb_enabled',
  };

  final ConfigProvider _config;
  final SettingsStore _store;
  final AndroidRuntimeSettingsSync _runtimeSync;
  final _log = Logger('SettingsService');

  // Revisions from before an app restart must not match the new counter.
  final String _session = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  int _counter = 0;
  final Map<String, String> _known = {};
  final Map<String, int> _changedAt = {};
  final Map<String, Object?> _changedBy = {};
  bool _runtimeSyncPending = false;
  Future<void> _tail = Future.value();

  String get revision {
    _observe();
    return '$_session-$_counter';
  }

  /// Settings for the browser. Stored passwords are left out.
  Map<String, dynamic> readForBrowser() {
    final nextcloud = WebDavSourceConfig.fromMap(
      _config.getSourceConfig('nextcloud_link'),
    );
    return {
      for (final field in _fields)
        if (!field.localOnly && field.key != 'web_ui_password')
          field.key: field.read(_config),
      'nextcloud_url': WebDavSourceConfig.splitInlineCredentials(
        nextcloud.url,
      ).url,
      'nextcloud_url_locked': _hasNextcloudCredentials,
      'web_ui_password_set': _config.webUiPassword.isNotEmpty,
      'revision': revision,
    };
  }

  /// Saves [changes] if nobody else changed those settings since [revision].
  ///
  /// Either every change is saved or none is. [local] allows fields that only
  /// the frame may edit. Pass the same [editor] for repeated saves from one
  /// screen, so its own earlier saves do not count as conflicts.
  Future<SettingsSaveResult> apply({
    required String revision,
    required Map<String, Object?> changes,
    bool local = false,
    Object? editor,
  }) {
    final result = _tail.then(
      (_) => _apply(revision, changes, local: local, editor: editor),
    );
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<SettingsSaveResult> _apply(
    String baseRevision,
    Map<String, Object?> changes, {
    required bool local,
    required Object? editor,
  }) async {
    var changed = <String>{};
    final bool backupSaved;
    try {
      backupSaved = await _store.commitSettings(() {
        _observe();
        changed = _checkedChanges(
          baseRevision,
          changes,
          local: local,
          editor: editor,
        );
        return _storageChanges({for (final key in changed) key: changes[key]});
      });
    } on SettingsConflictException {
      rethrow;
    } on SettingsValidationException {
      rethrow;
    } catch (error) {
      throw SettingsWriteException(error);
    }

    _observe();
    for (final key in {
      ...changes.keys,
      if (changed.any(_nextcloudKeys.contains)) ..._nextcloudKeys,
    }) {
      _changedBy[key] = editor;
    }

    final warnings = <String>[
      if (!backupSaved) 'The backup copy of the settings could not be written.',
    ];
    if (_runtimeSyncPending || changed.any(_runtimeKeys.contains)) {
      try {
        await _runtimeSync.syncFromConfig(_config);
        _runtimeSyncPending = false;
      } catch (error, stack) {
        _runtimeSyncPending = true;
        _log.warning('Could not update Android startup settings', error, stack);
        warnings.add(
          'Android startup settings could not be updated. '
          'The next save or app restart tries again.',
        );
      }
    }
    return SettingsSaveResult(
      revision: this.revision,
      changedKeys: changed,
      warnings: warnings,
    );
  }

  /// Returns the keys whose values differ, after conflict and value checks.
  Set<String> _checkedChanges(
    String baseRevision,
    Map<String, Object?> changes, {
    required bool local,
    required Object? editor,
  }) {
    final errors = <String, String>{};
    final conflicts = <String>{};
    final changed = <String>{};
    final base = _parseRevision(baseRevision);

    for (final MapEntry(:key, :value) in changes.entries) {
      final field = _fieldsByKey[key];
      if (field == null) {
        errors[key] = 'Unknown setting.';
        continue;
      }
      if (field.localOnly && !local) {
        errors[key] = 'Change this setting on the frame.';
        continue;
      }
      // An unchanged value is always accepted, even if it is out of range.
      if (jsonEncode(value) == _known[key]) continue;
      final error = field.check(value) ?? (local ? null : _checkRemote(key, value));
      if (error != null) {
        errors[key] = error;
        continue;
      }
      changed.add(key);
      if (field.checksConflicts && _conflicts(field, base, changes, editor)) {
        conflicts.add(key);
      }
    }

    Object? next(String key) =>
        changes.containsKey(key) ? changes[key] : _fieldsByKey[key]!.read(_config);
    if ((changed.contains('fri_sat_night_start_hour') ||
            changed.contains('fri_sat_night_start_minute')) &&
        (next('fri_sat_night_start_hour') == null) !=
            (next('fri_sat_night_start_minute') == null)) {
      errors['fri_sat_night_start_hour'] = 'Set both the hour and the minute.';
    }

    if (errors.isNotEmpty) throw SettingsValidationException(errors);
    if (conflicts.isNotEmpty) {
      throw SettingsConflictException(conflicts, revision);
    }
    return changed;
  }

  bool _conflicts(
    SettingField field,
    int? base,
    Map<String, Object?> changes,
    Object? editor,
  ) {
    if (base == null) return true;
    return _fields
        .where(
          (other) =>
              other.key == field.key ||
              (field.group != null && other.group == field.group),
        )
        .any((other) {
          if ((_changedAt[other.key] ?? 0) <= base) return false;
          if (changes.containsKey(other.key) &&
              jsonEncode(changes[other.key]) == _known[other.key]) {
            return false;
          }
          return _changedBy[other.key] == null ||
              _changedBy[other.key] != editor;
        });
  }

  String? _checkRemote(String key, Object? value) {
    if (key == 'active_source' && !_remoteSources.contains(value)) {
      return 'Select this photo source on the frame.';
    }
    if (key == 'nextcloud_url') {
      // Otherwise a browser could send the stored password to another server.
      if (_hasNextcloudCredentials) {
        return 'This server uses a stored password. Change its URL on the frame.';
      }
      if (WebDavSourceConfig.splitInlineCredentials(value as String).username !=
          null) {
        return 'Enter server credentials on the frame.';
      }
    }
    return null;
  }

  bool get _hasNextcloudCredentials {
    final source = WebDavSourceConfig.fromMap(
      _config.getSourceConfig('nextcloud_link'),
    );
    return source.password.isNotEmpty ||
        WebDavSourceConfig.splitInlineCredentials(source.url).username != null;
  }

  Map<String, Object?> _storageChanges(Map<String, Object?> changes) {
    final result = <String, Object?>{};
    for (final MapEntry(:key, :value) in changes.entries) {
      if (_nextcloudKeys.contains(key)) continue;
      result[_fieldsByKey[key]!.storageKey] = key == 'icloud_album'
          ? ICloudAlbumSourceConfig.fromMap(
              Map<String, dynamic>.from(value as Map),
            ).toMap()
          : value;
    }
    if (changes.keys.any(_nextcloudKeys.contains)) {
      result['sources.nextcloud_link'] = <String, dynamic>{
        ..._config.getSourceConfig('nextcloud_link'),
        if (changes['nextcloud_link'] case final Map link)
          ...Map<String, dynamic>.from(link),
        if (changes['nextcloud_url'] case final String url) 'url': url.trim(),
        if (changes['nextcloud_cached_folders'] case final List folders)
          'cached_folders': folders,
      };
    }
    return result;
  }

  /// Records which settings changed, whichever code changed them.
  void _observe() {
    var next = _counter;
    for (final field in _fields) {
      final encoded = jsonEncode(field.read(_config));
      final known = _known[field.key];
      if (known == encoded) continue;
      _known[field.key] = encoded;
      if (known == null) continue;
      next = _counter + 1;
      _changedAt[field.key] = next;
      _changedBy.remove(field.key);
    }
    _counter = next;
  }

  /// Null if the revision is from an earlier app run or is not valid.
  int? _parseRevision(String value) {
    final prefix = '$_session-';
    return value.startsWith(prefix)
        ? int.tryParse(value.substring(prefix.length))
        : null;
  }
}
