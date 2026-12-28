import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/settings_store.dart';
import 'directory_sync.dart';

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

class JsonConfigService extends ConfigProvider implements SettingsStore {
  JsonConfigService({
    Future<String> Function()? defaultConfigLoader,
    Future<Directory> Function()? documentsDirectoryProvider,
    Future<void> Function(Directory directory) syncDirectory = syncDirectory,
  }) : _defaultConfigLoader =
           defaultConfigLoader ??
           (() => rootBundle.loadString('assets/config.json')),
       _documentsDirectoryProvider =
           documentsDirectoryProvider ?? getApplicationDocumentsDirectory,
       _syncDirectory = syncDirectory;

  final _log = Logger('JsonConfigService');
  final Future<String> Function() _defaultConfigLoader;
  final Future<Directory> Function() _documentsDirectoryProvider;
  final Future<void> Function(Directory directory) _syncDirectory;
  Map<String, dynamic> _config = {};
  File? _configFile;
  ConfigLoadResult _lastLoadResult = const ConfigLoadResult.clean();

  // Every write to the config files waits for the previous one.
  Future<void> _writeTail = Future.value();

  ConfigLoadResult get lastLoadResult => _lastLoadResult;

  @override
  Future<void> load() async {
    try {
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
      _log.severe("Failed to load config", e);
      rethrow;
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
      await _persistCurrentConfig(primaryFile: primaryFile, backupFile: backupFile);
    } catch (e) {
      _log.warning('Failed to repair config files after recovery', e);
    }
  }

  Future<void> _persistCurrentConfig({
    required File primaryFile,
    required File backupFile,
  }) async {
    final jsonString = const JsonEncoder.withIndent('  ').convert(_config);
    await _writePrimary(primaryFile, jsonString);
    await _writeConfigAtomically(backupFile, jsonString);
  }

  /// Writes [file] so that a power cut after this call cannot undo it.
  Future<void> _writePrimary(File file, String jsonString) async {
    await _writeConfigAtomically(file, jsonString);
    try {
      await _syncDirectory(file.parent);
    } catch (e) {
      // The file is written, but an immediate power cut could still undo it.
      _log.warning('Could not flush the config directory', e);
    }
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

  Future<T> _exclusive<T>(Future<T> Function() write) {
    final result = _writeTail.then((_) => write());
    _writeTail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<bool> commitSettings(SettingsCommitPlan plan) => _exclusive(() async {
    final primaryFile = _configFile;
    if (primaryFile == null) {
      throw StateError('Config file not initialized');
    }
    final changes = plan();
    if (changes.isEmpty) return true;

    final candidate = json.decode(json.encode(_config)) as Map<String, dynamic>;
    _applyChanges(candidate, changes);
    final jsonString = const JsonEncoder.withIndent('  ').convert(candidate);
    await _writePrimary(primaryFile, jsonString);

    // Apply to the live map, which may hold newer values such as a sync time.
    _applyChanges(_config, changes);
    var backupSaved = true;
    try {
      await _writeConfigAtomically(_backupFileFor(primaryFile), jsonString);
    } catch (e) {
      backupSaved = false;
      _log.warning('Failed to write backup config', e);
    }
    _log.info("Settings saved successfully");
    notifyListeners();
    return backupSaved;
  });

  static void _applyChanges(
    Map<String, dynamic> config,
    Map<String, Object?> changes,
  ) {
    const sourcePrefix = 'sources.';
    for (final MapEntry(:key, :value) in changes.entries) {
      if (key.startsWith(sourcePrefix)) {
        final sources = config['sources'] ??= <String, dynamic>{};
        (sources as Map<String, dynamic>)[key.substring(sourcePrefix.length)] =
            value;
      } else if (value == null) {
        config.remove(key);
      } else {
        config[key] = value;
      }
    }
  }

  @override
  Future<void> save() => _exclusive(_save);

  Future<void> _save() async {
    if (_configFile == null) {
      _log.warning("Cannot save config: config file not initialized");
      return;
    }
    try {
      await _persistCurrentConfig(
        primaryFile: _configFile!,
        backupFile: _backupFileFor(_configFile!),
      );
      _log.info("Config saved successfully");
      notifyListeners(); // Notify UI to rebuild with new config values
    } catch (e) {
      _log.severe("Failed to save config", e);
    }
  }

  @override
  String get webUiPassword => _config['web_ui_password'] ?? '';

  @override
  set webUiPassword(String value) {
    _config['web_ui_password'] = value;
  }

  @override
  String get activeSourceType => _config['active_source'] ?? '';
  
  @override
  set activeSourceType(String value) {
    _config['active_source'] = value;
  }

  @override
  Map<String, dynamic> getSourceConfig(String type) {
    final sources = _config['sources'] as Map<String, dynamic>?;
    return Map<String, dynamic>.from(sources?[type] ?? {});
  }
  
  @override
  void setSourceConfig(String type, Map<String, dynamic> config) {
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
  bool get blurBorders => _config['blur_borders'] ?? true;

  @override
  set blurBorders(bool value) {
    _config['blur_borders'] = value;
  }


  // Sync settings
  @override
  int get syncIntervalMinutes => _config['sync_interval_minutes'] ?? 15;

  @override
  set syncIntervalMinutes(int value) {
    _config['sync_interval_minutes'] = value;
  }

  @override
  int get syncTimeoutSeconds => _config['sync_timeout_seconds'] ?? 60;

  @override
  set syncTimeoutSeconds(int value) {
    _config['sync_timeout_seconds'] = value;
  }

  @override
  bool get deleteOrphanedFiles => _config['delete_orphaned_files'] ?? true;
  
  @override
  set deleteOrphanedFiles(bool value) {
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
  bool get wifiAdbEnabled => _config['wifi_adb_enabled'] ?? true;

  @override
  set wifiAdbEnabled(bool value) {
    _config['wifi_adb_enabled'] = value;
  }

  // Auto-update settings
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
