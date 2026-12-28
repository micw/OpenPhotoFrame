import 'dart:convert';

import 'package:logging/logging.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/settings_store.dart';
import '../../l10n/app_localizations.dart';
import 'android_runtime_settings_sync.dart';
import 'icloud_album_source_config.dart';
import 'keep_alive_service.dart';
import 'native_screen_control_service.dart';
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
  const SettingRange(this.min, this.max, [this.step = 1, int? sliderStep])
    : sliderStep = sliderStep ?? step;

  final int min;
  final int max;
  final int step;

  /// Sliders use this step. Typed values use [step].
  final int sliderStep;

  int get divisions => (max - min) ~/ sliderStep;

  /// The slider value closest to [value].
  int snap(num value) => _closest(value, sliderStep);

  /// The allowed value closest to [value].
  int closest(num value) => _closest(value, step);

  int _closest(num value, int step) =>
      min + ((value.clamp(min, max) - min) / step).round() * step;

  String? check(Object? v) =>
      v is int && v >= min && v <= max && (v - min) % step == 0
      ? null
      : 'Must be $min to $max${step == 1 ? '' : ' in steps of $step'}.';
}

/// What the browser may do with a setting.
enum BrowserAccess {
  edit,

  /// The browser shows the value, but only the frame can change it.
  view,

  /// The browser never receives the value.
  hidden,
}

/// Android permission that a setting needs before it can be turned on.
enum SettingPermission {
  deviceAdmin('Allow Device Admin on the frame before turning this on.'),
  notifications('Allow notifications on the frame before turning this on.');

  const SettingPermission(this.missing);

  /// Explains what to do when the permission is missing.
  final String missing;

  /// The permission that [key] needs, if any.
  static SettingPermission? forSetting(String key) =>
      _fieldsByKey[key]?.permission;

  Future<bool> isGranted() async => switch (this) {
    deviceAdmin => await NativeScreenControlService.isDeviceAdminEnabled(),
    notifications =>
      !await KeepAliveService.shouldRequestNotificationPermission(),
  };
}

const _changeOnFrame = 'Change this setting on the frame.';

/// Where to do what the settings page cannot.
String _elsewhere(bool onFrame) =>
    onFrame ? 'in the full settings' : 'on the frame';

String _changeUrlElsewhere(bool onFrame) =>
    'This server uses a stored password. '
    'Change its URL ${_elsewhere(onFrame)}.';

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
    this.browser = BrowserAccess.edit,
    this.permission,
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
       browser = BrowserAccess.edit,
       permission = null,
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
       browser = BrowserAccess.edit,
       permission = null,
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

  final BrowserAccess browser;

  /// Needed before this setting can be turned on.
  final SettingPermission? permission;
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

String? _folders(Object? v) =>
    v is Map &&
        v['all'] is bool &&
        v['selected'] is List &&
        (v['selected'] as List).every((folder) => folder is String)
    ? null
    : 'Must contain "all" and a list of selected folders.';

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

WebDavSourceConfig _nextcloudSource(ConfigProvider c) =>
    WebDavSourceConfig.fromMap(c.getSourceConfig('nextcloud_link'));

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
    browser: BrowserAccess.hidden,
  ),
  SettingField(
    'device_photos',
    (c) => {'albumId': c.getSourceConfig('device_photos')['albumId']},
    _map,
    storageKey: 'sources.device_photos',
    group: 'source',
    browser: BrowserAccess.hidden,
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
  // These four fields share one stored object. See [_storageChanges].
  SettingField(
    'nextcloud_link',
    (c) => c.getSourceConfig('nextcloud_link')..remove('cached_folders'),
    _map,
    group: 'nextcloud',
    browser: BrowserAccess.hidden,
  ),
  SettingField('nextcloud_url', _nextcloudUrl, _string, group: 'nextcloud'),
  SettingField(
    'nextcloud_folders',
    (c) {
      final source = _nextcloudSource(c);
      return {
        'all': source.syncAllFolders,
        'selected': source.normalizedSelectedFolders.toList()..sort(),
      };
    },
    _folders,
    group: 'nextcloud',
  ),
  SettingField(
    'nextcloud_cached_folders',
    (c) => c.getSourceConfig('nextcloud_link')['cached_folders'] ?? const [],
    (v) => v is List ? null : 'Must be a list.',
    browser: BrowserAccess.hidden,
    checksConflicts: false,
  ),
  // Slideshow
  SettingField.range(
    'slide_duration_seconds',
    (c) => c.slideDurationSeconds,
    const SettingRange(10, 3600, 1, 10),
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
    permission: SettingPermission.deviceAdmin,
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
    permission: SettingPermission.notifications,
  ),
  SettingField(
    'wifi_adb_enabled',
    (c) => c.wifiAdbEnabled,
    _bool,
    label: (l) => l.wifiAdb,
    hint: (l) => l.wifiAdbSubtitle,
    browser: BrowserAccess.view,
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
    browser: BrowserAccess.hidden,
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
  'nextcloud_folders',
  'nextcloud_cached_folders',
};

/// Reads, validates and saves settings for every settings editor.
class SettingsService {
  SettingsService({
    required ConfigProvider config,
    required SettingsStore store,
    AndroidRuntimeSettingsSync? runtimeSync,
    Future<bool> Function(SettingPermission permission)? hasPermission,
  }) : _config = config,
       _store = store,
       _runtimeSync = runtimeSync ?? AndroidRuntimeSettingsSync(),
       _hasPermission =
           hasPermission ?? ((permission) => permission.isGranted()) {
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
  final Future<bool> Function(SettingPermission permission) _hasPermission;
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

  /// Settings for the page in a browser. Stored passwords are left out.
  ///
  /// `limits` explains the settings that the page cannot fully change. A
  /// setting that is not `read_only` can still be turned off.
  Future<Map<String, dynamic>> readForBrowser() => _read(onFrame: false);

  /// Settings for the same page when the frame itself shows it. The page can
  /// ask for a missing permission if the limit has `can_request`.
  Future<Map<String, dynamic>> readForFramePage() => _read(onFrame: true);

  Future<Map<String, dynamic>> _read({required bool onFrame}) async {
    final limits = <String, Map<String, dynamic>>{
      for (final field in _fields)
        if (field.browser == BrowserAccess.view && !onFrame)
          field.key: {'reason': _changeOnFrame, 'read_only': true},
      for (final field in _fields)
        if (field.permission case final permission?)
          if (!await _hasPermission(permission))
            field.key: {
              'reason': permission.missing,
              'read_only': false,
              if (onFrame) 'can_request': true,
            },
    };
    // Read the values and the revision together, after every await.
    final nextcloud = _nextcloudSource(_config);
    if (_hasNextcloudCredentials) {
      limits['nextcloud_url'] = {
        'reason': _changeUrlElsewhere(onFrame),
        'read_only': true,
      };
    }
    return {
      for (final field in _fields)
        if (field.browser != BrowserAccess.hidden &&
            field.key != 'web_ui_password')
          field.key: field.read(_config),
      'nextcloud_url': WebDavSourceConfig.splitInlineCredentials(
        nextcloud.url,
      ).url,
      'nextcloud_known_folders': _knownFolders(nextcloud),
      'web_ui_password_set': _config.webUiPassword.isNotEmpty,
      'limits': limits,
      'revision': revision,
    };
  }

  /// Folders from the last scan on the frame, plus those already selected.
  List<Map<String, dynamic>> _knownFolders(WebDavSourceConfig source) {
    final counts = <String, int?>{
      for (final folder in source.normalizedSelectedFolders) folder: null,
      for (final folder in source.cachedFolders)
        WebDavSourceConfig.normalizeFolderPath(folder.path): folder.fileCount,
    };
    return [
      for (final path in counts.keys.toList()..sort())
        {'path': path, 'count': counts[path]},
    ];
  }

  /// Saves [changes] if nobody else changed those settings since [revision].
  ///
  /// Either every change is saved or none is. [local] allows every field, for
  /// the full settings screen. [onFrame] allows the fields that a browser may
  /// only view, for the settings page on the frame. Pass the same [editor] for repeated saves from one
  /// screen, so its own earlier saves do not count as conflicts.
  Future<SettingsSaveResult> apply({
    required String revision,
    required Map<String, Object?> changes,
    bool local = false,
    bool onFrame = false,
    Object? editor,
  }) {
    final result = _tail.then(
      (_) => _apply(
        revision,
        changes,
        local: local,
        onFrame: onFrame,
        editor: editor,
      ),
    );
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<SettingsSaveResult> _apply(
    String baseRevision,
    Map<String, Object?> changes, {
    required bool local,
    required bool onFrame,
    required Object? editor,
  }) async {
    final permissionErrors = await _missingPermissions(changes);
    var changed = <String>{};
    final bool backupSaved;
    try {
      backupSaved = await _store.commitSettings(() {
        _observe();
        changed = _checkedChanges(
          baseRevision,
          changes,
          local: local,
          onFrame: onFrame,
          editor: editor,
          permissionErrors: permissionErrors,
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

  /// An error for each setting that [changes] turns on without its permission.
  Future<Map<String, String>> _missingPermissions(
    Map<String, Object?> changes,
  ) async => {
    for (final key in changes.keys)
      if (_fieldsByKey[key]?.permission case final permission?)
        if (changes[key] == true && !await _hasPermission(permission))
          key: permission.missing,
  };

  /// Returns the keys whose values differ, after conflict and value checks.
  Set<String> _checkedChanges(
    String baseRevision,
    Map<String, Object?> changes, {
    required bool local,
    required bool onFrame,
    required Object? editor,
    required Map<String, String> permissionErrors,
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
      final allowed =
          local ||
          field.browser == BrowserAccess.edit ||
          (onFrame && field.browser == BrowserAccess.view);
      if (!allowed) {
        errors[key] = onFrame
            ? 'Change this setting in the full settings.'
            : _changeOnFrame;
        continue;
      }
      // An unchanged value is always accepted, even if it is out of range.
      if (jsonEncode(value) == _known[key]) continue;
      final error =
          field.check(value) ??
          permissionErrors[key] ??
          (local ? null : _checkPage(key, value, onFrame));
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

    if (!local &&
        changed.contains('nextcloud_url') &&
        changed.contains('nextcloud_folders')) {
      errors['nextcloud_folders'] = 'Save the new URL before choosing folders.';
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

  /// Limits on the settings page, in a browser and on the frame.
  String? _checkPage(String key, Object? value, bool onFrame) {
    final elsewhere = _elsewhere(onFrame);
    if (key == 'active_source' && !_remoteSources.contains(value)) {
      return 'Select this photo source $elsewhere.';
    }
    if (key == 'nextcloud_url') {
      // Otherwise a browser could send the stored password to another server.
      if (_hasNextcloudCredentials) {
        return _changeUrlElsewhere(onFrame);
      }
      if (WebDavSourceConfig.splitInlineCredentials(value as String).username !=
          null) {
        return 'Enter server credentials $elsewhere.';
      }
    }
    if (key == 'nextcloud_folders') {
      final selected = (value as Map)['selected'] as List;
      final known = _knownFolders(
        _nextcloudSource(_config),
      ).map((folder) => folder['path']);
      if (!selected.every(known.contains)) {
        return 'Load the folder list $elsewhere first.';
      }
      if (value['all'] == false && selected.isEmpty) {
        return 'Select at least one folder.';
      }
    }
    return null;
  }

  bool get _hasNextcloudCredentials {
    final source = _nextcloudSource(_config);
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
        if (changes['nextcloud_url'] case final String url) ...{
          'url': url.trim(),
          // These folders belong to the previous server.
          'folder_sync_mode': 'all',
          'selected_folders': const <String>[],
          'cached_folders': const <Object>[],
        } else if (changes['nextcloud_folders'] case final Map folders) ...{
          'folder_sync_mode': folders['all'] == true ? 'all' : 'selected',
          'selected_folders': folders['selected'],
        },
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
