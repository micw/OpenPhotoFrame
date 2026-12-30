import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import '../../domain/interfaces/config_provider.dart';
import '../../domain/models/playback_mode.dart';
import '../../domain/models/slide_background.dart';
import '../../domain/models/smart_shuffle.dart';
import '../../domain/models/update_channel.dart';

enum ConfigLoadState {
  clean,
  recoveredFromBackup,
  resetToDefaults,
}

class ConfigLoadResult {
  const ConfigLoadResult._(
    this.state, {
    this.primaryError,
    this.backupError,
  });

  const ConfigLoadResult.clean()
    : this._(ConfigLoadState.clean);

  const ConfigLoadResult.recoveredFromBackup({Object? primaryError})
    : this._(
        ConfigLoadState.recoveredFromBackup,
        primaryError: primaryError,
      );

  const ConfigLoadResult.resetToDefaults({
    Object? primaryError,
    Object? backupError,
  }) : this._(
         ConfigLoadState.resetToDefaults,
         primaryError: primaryError,
         backupError: backupError,
       );

  final ConfigLoadState state;
  final Object? primaryError;
  final Object? backupError;

  bool get requiresUserNotice => state != ConfigLoadState.clean;
}

class JsonConfigService extends ConfigProvider {
  JsonConfigService({
    Future<String> Function()? defaultConfigLoader,
    Future<Directory> Function()? documentsDirectoryProvider,
  }) : _defaultConfigLoader =
           defaultConfigLoader ??
           (() => rootBundle.loadString('assets/config.json')),
       _documentsDirectoryProvider =
           documentsDirectoryProvider ?? getApplicationDocumentsDirectory;

  final _log = Logger('JsonConfigService');
  final Future<String> Function() _defaultConfigLoader;
  final Future<Directory> Function() _documentsDirectoryProvider;
  Map<String, dynamic> _config = {};
  File? _configFile;
  Future<void> _saveTail = Future<void>.value();
  bool _loading = false;
  bool _disposed = false;
  ConfigLoadResult _lastLoadResult = const ConfigLoadResult.clean();

  ConfigLoadResult get lastLoadResult => _lastLoadResult;

  @override
  Future<void> load() async {
    if (_disposed || _loading) throw StateError('Cannot load config now');
    _loading = true;
    try {
      // A reload (including any repair) must not race accepted saves.
      await _saveTail;
      // 1. Load asset config as base (contains all defaults)
      final defaultJsonString = await _defaultConfigLoader();
      _config = _decodeConfigJson(defaultJsonString, source: 'assets/config.json');
      _lastLoadResult = const ConfigLoadResult.clean();
      _log.info("Loaded default config from assets");
      
      // 2. Determine user config path
      final dir = await _documentsDirectoryProvider();
      // Use a subfolder on Desktop to keep things tidy
      final configDir = (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
          ? Directory('${dir.path}/OpenPhotoFrame')
          : dir;
          
      if (!await configDir.exists()) {
        await configDir.create(recursive: true);
      }

      _configFile = File('${configDir.path}/config.json');
      final backupFile = _backupFileFor(_configFile!);

      // 3. Load user config and merge over defaults
      if (await _configFile!.exists()) {
        _log.info("Loading user config from ${_configFile!.path}");
        _lastLoadResult = await _loadUserConfigWithRecovery(
          primaryFile: _configFile!,
          backupFile: backupFile,
        );
      } else {
        _log.info("No user config found at ${_configFile!.path}");
      }

      _log.info("Config loaded successfully. Active source: $activeSourceType");
    } catch (e) {
      _configFile = null;
      _log.severe("Failed to load config", e);
      rethrow;
    } finally {
      _loading = false;
    }
  }

  Future<ConfigLoadResult> _loadUserConfigWithRecovery({
    required File primaryFile,
    required File backupFile,
  }) async {
    try {
      final userConfig = await _readConfigFile(primaryFile);
      _mergeConfig(_config, userConfig);
      return const ConfigLoadResult.clean();
    } catch (primaryError) {
      _log.warning(
        'Failed to read config from ${primaryFile.path}. Trying backup...',
        primaryError,
      );

      if (await backupFile.exists()) {
        try {
          final backupConfig = await _readConfigFile(backupFile);
          _mergeConfig(_config, backupConfig);
          await _repairConfigFilesIfPossible(primaryFile: primaryFile, backupFile: backupFile);
          return ConfigLoadResult.recoveredFromBackup(primaryError: primaryError);
        } catch (backupError) {
          _log.warning(
            'Failed to read backup config from ${backupFile.path}. Falling back to defaults...',
            backupError,
          );
          await _repairConfigFilesIfPossible(primaryFile: primaryFile, backupFile: backupFile);
          return ConfigLoadResult.resetToDefaults(
            primaryError: primaryError,
            backupError: backupError,
          );
        }
      }

      _log.warning(
        'No backup config found at ${backupFile.path}. Falling back to defaults...',
      );
      await _repairConfigFilesIfPossible(primaryFile: primaryFile, backupFile: backupFile);
      return ConfigLoadResult.resetToDefaults(primaryError: primaryError);
    }
  }

  Future<Map<String, dynamic>> _readConfigFile(File file) async {
    final jsonString = await file.readAsString();
    return _decodeConfigJson(jsonString, source: file.path);
  }

  Map<String, dynamic> _decodeConfigJson(String jsonString, {required String source}) {
    if (jsonString.trim().isEmpty) {
      throw FormatException('Config file is empty: $source');
    }

    final decoded = json.decode(jsonString);
    if (decoded is! Map) {
      throw FormatException('Config root must be an object: $source');
    }

    return Map<String, dynamic>.from(decoded as Map);
  }
  
  /// Recursively merges [overlay] into [base], modifying [base] in place.
  void _mergeConfig(Map<String, dynamic> base, Map<String, dynamic> overlay) {
    for (final key in overlay.keys) {
      if (base[key] is Map<String, dynamic> && overlay[key] is Map<String, dynamic>) {
        _mergeConfig(base[key] as Map<String, dynamic>, overlay[key] as Map<String, dynamic>);
      } else {
        base[key] = overlay[key];
      }
    }
  }

  File _backupFileFor(File file) => File('${file.path}.bak');

  Future<void> _repairConfigFilesIfPossible({
    required File primaryFile,
    required File backupFile,
  }) async {
    try {
      await _persistSnapshot(primaryFile, backupFile, _snapshot());
    } catch (e) {
      _log.warning('Failed to repair config files after recovery', e);
    }
  }

  String _snapshot() => const JsonEncoder.withIndent('  ').convert(_config);

  Future<void> _persistSnapshot(
    File primaryFile,
    File backupFile,
    String jsonString,
  ) async {
    await _writeConfigAtomically(primaryFile, jsonString);
    await _writeConfigAtomically(backupFile, jsonString);
  }

  Future<void> _writeConfigAtomically(File file, String jsonString) async {
    await file.parent.create(recursive: true);
    final tempFile = File('${file.path}.tmp');
    if (await tempFile.exists()) {
      await tempFile.delete();
    }
    await tempFile.writeAsString(jsonString, flush: true);
    await tempFile.rename(file.path);
  }

  /// Saves the call-time snapshot. If updating the backup fails, the primary
  /// may already be current; the caller can retry without reverting edits.
  @override
  Future<void> save() async {
    final file = _configFile;
    if (_disposed || _loading || file == null) {
      throw StateError('Saving requires a loaded, active config service');
    }
    try {
      final snapshot = _snapshot();
      final write = _saveTail.then(
        (_) => _persistSnapshot(file, _backupFileFor(file), snapshot),
      );
      // Only the queue absorbs failures. Each caller awaits its own write.
      _saveTail = write.catchError((Object _) {});
      await write;
      _log.info("Config saved successfully");
      if (!_disposed) notifyListeners();
    } catch (e) {
      _log.severe("Failed to save config", e);
      rethrow;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  // Invalidate a running sync immediately, not only after asynchronous save().
  int _syncRevision = 0;
  int get syncRevision => _syncRevision;

  // Storage is shared across credential and folder edits; deferred requests are not.
  String syncRequestKey(String sourceKey) => '$sourceKey:$syncRevision';

  @override
  String get activeSourceType => _config['active_source'] ?? '';
  
  @override
  set activeSourceType(String value) {
    if (value != activeSourceType) _syncRevision++;
    _config['active_source'] = value;
  }

  @override
  Map<String, dynamic> getSourceConfig(String type) {
    final sources = _config['sources'] as Map<String, dynamic>?;
    return Map<String, dynamic>.from(sources?[type] ?? {});
  }
  
  @override
  void setSourceConfig(String type, Map<String, dynamic> config) {
    if (type == 'nextcloud_link') {
      final before = getSourceConfig(type)..remove('cached_folders');
      final after = Map.of(config)..remove('cached_folders');
      if (jsonEncode(before) != jsonEncode(after)) _syncRevision++;
    }
    _config['sources'] ??= <String, dynamic>{};
    (_config['sources'] as Map<String, dynamic>)[type] = config;
  }
  
  // Slideshow settings with defaults
  @override
  int get slideDurationSeconds => _config['slide_duration_seconds'] ?? 600;
  
  @override
  set slideDurationSeconds(int value) {
    _config['slide_duration_seconds'] = value;
  }
  
  @override
  int get transitionDurationMs => _config['transition_duration_ms'] ?? 2000;
  
  @override
  set transitionDurationMs(int value) {
    _config['transition_duration_ms'] = value;
  }

  @override
  SlideBackground get slideBackground => _config['blur_borders'] == false
      ? SlideBackground.black
      : SlideBackground.softPhoto;

  @override
  set slideBackground(SlideBackground value) {
    _config['blur_borders'] = value == SlideBackground.softPhoto;
  }

  @override
  PlaybackMode get playbackMode => switch (_config['playback_mode']) {
    'shuffle' => PlaybackMode.shuffle,
    'sorted' => PlaybackMode.sorted,
    _ => PlaybackMode.smartShuffle,
  };

  @override
  set playbackMode(PlaybackMode value) {
    _config['playback_mode'] = switch (value) {
      PlaybackMode.smartShuffle => 'smart_shuffle',
      PlaybackMode.shuffle => 'shuffle',
      PlaybackMode.sorted => 'sorted',
    };
  }

  @override
  PhotoSort get photoSort => switch (_config['photo_sort']) {
    'file_name' => PhotoSort.fileName,
    'file_type' => PhotoSort.fileType,
    'modified' => PhotoSort.modified,
    'first_seen' => PhotoSort.firstSeen,
    _ => PhotoSort.folderAndName,
  };

  @override
  set photoSort(PhotoSort value) {
    _config['photo_sort'] = switch (value) {
      PhotoSort.fileName => 'file_name',
      PhotoSort.folderAndName => 'folder_and_name',
      PhotoSort.fileType => 'file_type',
      PhotoSort.modified => 'modified',
      PhotoSort.firstSeen => 'first_seen',
    };
  }

  @override
  bool get sortDescending => _config['sort_descending'] == true;

  @override
  set sortDescending(bool value) {
    _config['sort_descending'] = value;
  }

  @override
  SmartShuffle get smartShuffle => SmartShuffle.fromJson(_config['smart_shuffle']);

  @override
  set smartShuffle(SmartShuffle value) {
    _config['smart_shuffle'] = value.toJson();
  }

  // Sync settings
  @override
  int get syncIntervalMinutes => _config['sync_interval_minutes'] ?? 15;
  
  @override
  set syncIntervalMinutes(int value) {
    _config['sync_interval_minutes'] = value;
  }
  
  @override
  bool get deleteOrphanedFiles => _config['delete_orphaned_files'] ?? true;
  
  @override
  set deleteOrphanedFiles(bool value) {
    if (value != deleteOrphanedFiles) _syncRevision++;
    _config['delete_orphaned_files'] = value;
  }
  
  @override
  DateTime? get lastSuccessfulSync {
    final timestamp = _config['last_successful_sync'];
    if (timestamp == null) return null;
    return DateTime.tryParse(timestamp);
  }
  
  @override
  set lastSuccessfulSync(DateTime? value) {
    _config['last_successful_sync'] = value?.toIso8601String();
  }
  
  @override
  bool get autostartOnBoot => _config['autostart_on_boot'] ?? false;
  
  @override
  set autostartOnBoot(bool value) {
    _config['autostart_on_boot'] = value;
  }
  
  @override
  bool get keepAliveEnabled => _config['keep_alive_enabled'] ?? false;

  @override
  set keepAliveEnabled(bool value) {
    _config['keep_alive_enabled'] = value;
  }

  @override
  bool get batteryProtection => _config['battery_protection'] == true;

  @override
  set batteryProtection(bool value) => _config['battery_protection'] = value;

  @override
  bool get pauseUnplugged => _config['pause_unplugged'] == true;

  @override
  set pauseUnplugged(bool value) => _config['pause_unplugged'] = value;

  // Auto-update settings
  @override
  UpdateChannel get autoUpdateChannel =>
      _config['auto_update_channel'] == UpdateChannel.development.name
          ? UpdateChannel.development
          : UpdateChannel.stable;

  @override
  set autoUpdateChannel(UpdateChannel value) {
    _config['auto_update_channel'] = value.name;
  }

  @override
  bool get autoUpdateEnabled => _config['auto_update_enabled'] ?? false;

  @override
  set autoUpdateEnabled(bool value) {
    _config['auto_update_enabled'] = value;
  }

  @override
  bool get autoUpdateSilent => _config['auto_update_silent'] ?? false;

  @override
  set autoUpdateSilent(bool value) {
    _config['auto_update_silent'] = value;
  }

  @override
  String? get autoUpdateSkippedVersion => _config['auto_update_skipped_version'];

  @override
  set autoUpdateSkippedVersion(String? value) {
    if (value == null) {
      _config.remove('auto_update_skipped_version');
    } else {
      _config['auto_update_skipped_version'] = value;
    }
  }

  @override
  DateTime? get autoUpdateLastCheck {
    final timestamp = _config['auto_update_last_check'];
    if (timestamp == null) return null;
    return DateTime.tryParse(timestamp);
  }

  @override
  set autoUpdateLastCheck(DateTime? value) {
    if (value == null) {
      _config.remove('auto_update_last_check');
    } else {
      _config['auto_update_last_check'] = value.toIso8601String();
    }
  }

  // Clock display settings
  @override
  bool get showClock => _config['show_clock'] ?? true;
  
  @override
  set showClock(bool value) {
    _config['show_clock'] = value;
  }
  
  @override
  bool get clock12Hour => _config['clock_12_hour'] == true;

  @override
  set clock12Hour(bool value) => _config['clock_12_hour'] = value;

  @override
  String get clockSize => _config['clock_size'] ?? 'large';
  
  @override
  set clockSize(String value) {
    _config['clock_size'] = value;
  }
  
  @override
  String get clockPosition => _config['clock_position'] ?? 'bottomRight';
  
  @override
  set clockPosition(String value) {
    _config['clock_position'] = value;
  }
  
  // Display schedule settings (day/night mode)
  @override
  bool get scheduleEnabled => _config['schedule_enabled'] ?? false;
  
  @override
  set scheduleEnabled(bool value) {
    _config['schedule_enabled'] = value;
  }
  
  @override
  int get dayStartHour => _config['day_start_hour'] ?? 8;
  
  @override
  set dayStartHour(int value) {
    _config['day_start_hour'] = value;
  }
  
  @override
  int get dayStartMinute => _config['day_start_minute'] ?? 0;
  
  @override
  set dayStartMinute(int value) {
    _config['day_start_minute'] = value;
  }
  
  @override
  int get nightStartHour => _config['night_start_hour'] ?? 22;
  
  @override
  set nightStartHour(int value) {
    _config['night_start_hour'] = value;
  }
  
  @override
  int get nightStartMinute => _config['night_start_minute'] ?? 0;
  
  @override
  set nightStartMinute(int value) {
    _config['night_start_minute'] = value;
  }

  @override
  int? get fridaySaturdayNightStartHour => _config['friday_saturday_night_start_hour'];

  @override
  set fridaySaturdayNightStartHour(int? value) {
    if (value == null) {
      _config.remove('friday_saturday_night_start_hour');
    } else {
      _config['friday_saturday_night_start_hour'] = value;
    }
  }

  @override
  int? get fridaySaturdayNightStartMinute => _config['friday_saturday_night_start_minute'];

  @override
  set fridaySaturdayNightStartMinute(int? value) {
    if (value == null) {
      _config.remove('friday_saturday_night_start_minute');
    } else {
      _config['friday_saturday_night_start_minute'] = value;
    }
  }
  
  @override
  bool get useNativeScreenOff => _config['use_native_screen_off'] ?? false;
  
  @override
  set useNativeScreenOff(bool value) {
    _config['use_native_screen_off'] = value;
  }
  
  // Custom photo directory (for "local folder" mode)
  @override
  String? get customPhotoPath => _config['custom_photo_path'];
  
  @override
  set customPhotoPath(String? value) {
    if (value != customPhotoPath) _syncRevision++;
    if (value == null) {
      _config.remove('custom_photo_path');
    } else {
      _config['custom_photo_path'] = value;
    }
  }
  
  // Photo info overlay settings
  @override
  bool get showPhotoInfo => _config['show_photo_info'] ?? false;
  
  @override
  set showPhotoInfo(bool value) {
    _config['show_photo_info'] = value;
  }
  
  @override
  String get photoInfoPosition => _config['photo_info_position'] ?? 'topLeft';
  
  @override
  set photoInfoPosition(String value) {
    _config['photo_info_position'] = value;
  }
  
  @override
  String get photoInfoSize => _config['photo_info_size'] ?? 'small';
  
  @override
  set photoInfoSize(String value) {
    _config['photo_info_size'] = value;
  }
  
  @override
  bool get useScriptFontForMetadata => _config['use_script_font_for_metadata'] ?? false;
  
  @override
  set useScriptFontForMetadata(bool value) {
    _config['use_script_font_for_metadata'] = value;
  }
  
  // Geocoding settings
  @override
  bool get geocodingEnabled => _config['geocoding_enabled'] ?? false;
  
  @override
  set geocodingEnabled(bool value) {
    _config['geocoding_enabled'] = value;
  }
  
  // Screen orientation settings
  @override
  String get screenOrientation => _config['screen_orientation'] ?? 'auto';
  
  @override
  set screenOrientation(String value) {
    _config['screen_orientation'] = value;
  }
}
