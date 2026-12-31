import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../l10n/app_localizations.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/photo_repository.dart';
import '../../domain/interfaces/storage_provider.dart';
import '../../domain/interfaces/sync_provider.dart';
import '../../domain/models/update_channel.dart';
import '../../infrastructure/repositories/hybrid_photo_repository.dart';
import '../../infrastructure/services/photo_service.dart';
import '../../infrastructure/services/local_storage_provider.dart';
import '../../infrastructure/services/native_updater_service.dart';
import '../widgets/display_settings.dart';
import '../widgets/settings_layout.dart';
import '../widgets/update_settings_section.dart';
import '../widgets/device_album_picker.dart';
import '../../infrastructure/services/webdav_source_config.dart';
import '../../infrastructure/services/webdav_sync_service.dart';
import '../../infrastructure/services/autostart_service.dart';
import '../../infrastructure/services/native_screen_control_service.dart';
import '../../infrastructure/services/keep_alive_service.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../infrastructure/services/device_photo_access.dart';
import 'release_history_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.android});

  /// Platform override for exercising the Android layout in widget tests.
  final bool? android;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  static const TimeOfDay _defaultFridaySaturdayNightStartTime = TimeOfDay(
    hour: 23,
    minute: 0,
  );

  late final DisplaySettingsDraft _display;
  late String _syncType;
  late TextEditingController _nextcloudUrlController;
  late WebDavAuthMode _webdavAuthMode;
  late TextEditingController _webdavUserController;
  late TextEditingController _webdavPasswordController;
  late bool _webdavAllowInvalidCertificate;
  late int _syncIntervalMinutes;
  late bool _deleteOrphanedFiles;
  late bool _autostartOnBoot;
  late bool _keepAliveEnabled;
  late bool _batteryProtection;
  late bool _pauseUnplugged;
  late final UpdateSettingsDraft _updateSettings;
  bool _isDeviceOwner = false;
  
  // Display schedule settings
  late bool _scheduleEnabled;
  late TimeOfDay _dayStartTime;
  late TimeOfDay _nightStartTime;
  TimeOfDay? _fridaySaturdayNightStartTime;
  TimeOfDay? _lastFridaySaturdayNightStartTime;
  late bool _useNativeScreenOff;
  bool _deviceAdminEnabled = false;
  
  bool _isTestingConnection = false;
  String? _connectionTestResult;
  bool? _connectionTestSuccess;

  late WebDavFolderSyncMode _nextcloudFolderSyncMode;
  late Set<String> _selectedNextcloudFolders;
  List<WebDavFolder> _availableNextcloudFolders = [];
  // Number of locally synced images per folder path (relative). Used to show
  // "synced / total" in the picker.
  Map<String, int> _localFolderImageCounts = const {};
  bool _isLoadingNextcloudFolders = false;
  String? _nextcloudFolderLoadError;
  
  // Local folder path
  late String _localFolderPath;
  String _defaultFolderPath = '';
  String _appVersion = '';
  
  // Device photos album selection (Android only)
  List<AssetPathEntity> _availableAlbums = [];
  String? _selectedAlbumId;
  bool get _android => widget.android ?? Platform.isAndroid;
  bool _isLoadingAlbums = false;
  bool _checkingAlbumAccess = false;
  bool _photoPermissionDenied = false;
  Object? _albumError;
  int _albumLoad = 0;
  
  // Track original values to detect changes
  late String _originalSyncType;
  late WebDavSourceConfig _originalWebDavSourceConfig;
  
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    
    // Exit immersive mode to show status bar and navigation
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: [SystemUiOverlay.top, SystemUiOverlay.bottom],
    );
    
    // Allow all orientations in settings for easier configuration
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    
    final config = context.read<ConfigProvider>();
    _display = DisplaySettingsDraft(config);
    // Default sync type: app_folder on Android, local_folder on Desktop
    final defaultSyncType = _android ? 'app_folder' : 'local_folder';
    _syncType = config.activeSourceType.isEmpty ? defaultSyncType : config.activeSourceType;
    _localFolderPath = config.customPhotoPath ?? '';
    _syncIntervalMinutes = config.syncIntervalMinutes;
    _deleteOrphanedFiles = config.deleteOrphanedFiles;
    _autostartOnBoot = config.autostartOnBoot;
    _keepAliveEnabled = config.keepAliveEnabled;
    _batteryProtection = config.batteryProtection;
    _pauseUnplugged = config.pauseUnplugged;
    _updateSettings = UpdateSettingsDraft(config);
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final isOwner = await NativeUpdaterService.isDeviceOwner();
        if (mounted) {
          setState(() => _isDeviceOwner = isOwner);
        }
      });
    }
    // Display schedule settings
    _scheduleEnabled = config.scheduleEnabled;
    _dayStartTime = TimeOfDay(hour: config.dayStartHour, minute: config.dayStartMinute);
    _nightStartTime = TimeOfDay(hour: config.nightStartHour, minute: config.nightStartMinute);
    final fridaySaturdayNightStartHour = config.fridaySaturdayNightStartHour;
    final fridaySaturdayNightStartMinute = config.fridaySaturdayNightStartMinute;
    _fridaySaturdayNightStartTime =
        fridaySaturdayNightStartHour != null && fridaySaturdayNightStartMinute != null
        ? TimeOfDay(
            hour: fridaySaturdayNightStartHour,
            minute: fridaySaturdayNightStartMinute,
          )
        : null;
    _lastFridaySaturdayNightStartTime = _fridaySaturdayNightStartTime;
    _useNativeScreenOff = config.useNativeScreenOff;
    
    // Check Device Admin status
    _checkDeviceAdmin();
    
    final nextcloudConfig = WebDavSourceConfig.fromMap(
      config.getSourceConfig('nextcloud_link'),
    );
    _nextcloudUrlController = TextEditingController(
      text: nextcloudConfig.url,
    );
    _webdavAuthMode = nextcloudConfig.authMode;
    _webdavUserController = TextEditingController(text: nextcloudConfig.username);
    _webdavPasswordController = TextEditingController(
      text: nextcloudConfig.password,
    );
    _webdavAllowInvalidCertificate = nextcloudConfig.allowInvalidCertificate;
    _nextcloudFolderSyncMode = nextcloudConfig.folderSyncMode;
    _selectedNextcloudFolders = {...nextcloudConfig.normalizedSelectedFolders};
    // Restore the cached folder tree so the picker renders offline (no connection).
    // Fall back to the already-selected folders for configs saved before the
    // cache existed, so previously subscribed folders still show up offline.
    final cachedFileCounts = <String, int>{
      for (final folder in nextcloudConfig.cachedFolders)
        WebDavSourceConfig.normalizeFolderPath(folder.path): folder.fileCount,
    };
    final knownFolderPaths = <String>{
      ...cachedFileCounts.keys,
      ..._selectedNextcloudFolders,
    };
    _availableNextcloudFolders = (knownFolderPaths.toList()..sort())
        .map(
          (path) => WebDavFolder.fromPath(
            path,
            fileCount: cachedFileCounts[path] ?? 0,
          ),
        )
        .toList(growable: false);
    
    // Store original values for comparison on save
    _originalSyncType = _syncType;
    _originalWebDavSourceConfig = nextcloudConfig;
    
    // Load saved album selection for device_photos mode
    final devicePhotosConfig = config.getSourceConfig('device_photos');
    _selectedAlbumId = devicePhotosConfig['albumId'] as String?;
    
    if (_android && _syncType == 'device_photos') {
      _loadDeviceAlbums();
    }

    if (_syncType == 'nextcloud_link' &&
        nextcloudConfig.url.isNotEmpty &&
        _nextcloudFolderSyncMode == WebDavFolderSyncMode.selectedFolders) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _refreshLocalFolderImageCounts();
        _loadAvailableNextcloudFolders();
      });
    }
    
    // Load default folder path async
    _loadDefaultFolderPath();
    _loadAppVersion();
  }
  
  Future<void> _loadDefaultFolderPath() async {
    // Get the actual default directory (not custom path)
    // We need to compute it the same way StorageProvider does
    Directory? baseDir;
    String subDirName = 'photos'; // Default for Android/Sandbox

    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      // On Desktop, use a distinct folder name in Documents
      baseDir = await getApplicationDocumentsDirectory();
      subDirName = 'OpenPhotoFrame';
    } else if (Platform.isAndroid) {
      baseDir = await getExternalStorageDirectory();
    }
    
    baseDir ??= await getApplicationDocumentsDirectory();

    final dir = Directory('${baseDir.path}/$subDirName');
    
    if (mounted) {
      setState(() {
        _defaultFolderPath = dir.path;
      });
    }
  }

  Future<void> _loadAppVersion() async {
    final packageInfo = await PackageInfo.fromPlatform();
    final version = packageInfo.version.trim();

    if (mounted) {
      setState(() {
        _appVersion = version;
      });
    }
  }
  
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nextcloudUrlController.dispose();
    _webdavUserController.dispose();
    _webdavPasswordController.dispose();
    super.dispose();
  }
  
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Re-check Device Admin status when app resumes (e.g., after granting permission)
    if (state == AppLifecycleState.resumed) {
      _checkDeviceAdmin();
      // Returning from Android settings may change full or partial access.
      // The permission dialog can also cause a resume; never prompt here.
      if (_android && _syncType == 'device_photos' && !_checkingAlbumAccess) {
        _loadDeviceAlbums();
      }
    }
  }
  
  Future<bool> _saveSettings({bool manualSync = false}) async {
    final config = context.read<ConfigProvider>();
    // The app messenger outlives Settings after a completed iOS back swipe.
    final messenger = ScaffoldMessenger.of(context);
    final saveFailed = AppLocalizations.of(context)!.settingsSaveFailed;
    
    final syncType = _syncType;
    final newWebDavSourceConfig = _buildWebDavSourceConfig(
      url: _nextcloudUrlController.text.trim(),
    );
    
    _display.applyTo(config);
    // app_folder and local_folder both use empty activeSourceType (no sync)
    final isLocalMode = syncType == 'local_folder' || syncType == 'app_folder';
    final activeSourceType = isLocalMode ? '' : syncType;
    config.activeSourceType = activeSourceType;
    
    // Set custom photo path for local folder mode (Desktop only)
    if (_syncType == 'local_folder') {
      config.customPhotoPath = _localFolderPath.isNotEmpty ? _localFolderPath : null;
    } else {
      config.customPhotoPath = null;
    }
    config.syncIntervalMinutes = _syncIntervalMinutes;
    config.deleteOrphanedFiles = _deleteOrphanedFiles;
    config.autostartOnBoot = _autostartOnBoot;
    config.keepAliveEnabled = _keepAliveEnabled;
    config.batteryProtection = _batteryProtection;
    config.pauseUnplugged = _pauseUnplugged;
    _updateSettings.applyTo(config);
    // Display schedule settings
    config.scheduleEnabled = _scheduleEnabled;
    config.dayStartHour = _dayStartTime.hour;
    config.dayStartMinute = _dayStartTime.minute;
    config.nightStartHour = _nightStartTime.hour;
    config.nightStartMinute = _nightStartTime.minute;
    config.fridaySaturdayNightStartHour = _fridaySaturdayNightStartTime?.hour;
    config.fridaySaturdayNightStartMinute = _fridaySaturdayNightStartTime?.minute;
    config.useNativeScreenOff = _useNativeScreenOff;
    
    // Publish the full source configuration before the first asynchronous gap.
    if (_syncType == 'nextcloud_link') {
      config.setSourceConfig('nextcloud_link', newWebDavSourceConfig.toMap());
    }

    // A completed back gesture may dispose Settings while the save is pending.
    final photoService = !manualSync && syncType == 'nextcloud_link' &&
            newWebDavSourceConfig.url.isNotEmpty
        ? context.read<PhotoService>()
        : null;

    // Sync autostart setting to SharedPreferences for BootReceiver
    await AutostartService.setEnabled(_autostartOnBoot);
    
    // Sync keep alive setting to SharedPreferences for WakeReceiver
    await KeepAliveService.setEnabled(_keepAliveEnabled);
    
    try {
      await config.save();
    } catch (_) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(saveFailed)));
      }
      return false;
    }

    // Another save may have published a different source while we waited.
    // Never use a stale button press to sync that source outside its schedule.
    if (config.activeSourceType != activeSourceType) return false;
    if (syncType == 'nextcloud_link') {
      final current = WebDavSourceConfig.fromMap(config.getSourceConfig(syncType));
      if (!_nextcloudConfigsEqual(newWebDavSourceConfig, current)) return false;
      final changed = syncType != _originalSyncType ||
          !_nextcloudConfigsEqual(newWebDavSourceConfig, _originalWebDavSourceConfig);
      _originalWebDavSourceConfig = newWebDavSourceConfig;
      if (changed) photoService?.sourceConfigured();
    }
    _originalSyncType = syncType;
    return true;
  }

  bool _savingOnExit = false;

  Future<void> _saveAndClose({bool didPop = false}) async {
    if (_savingOnExit) return;
    final route = ModalRoute.of(context);
    if (!didPop && route?.isCurrent != true) return;

    _savingOnExit = true;
    try {
      if (!await _saveSettings()) return;
      if (!didPop && mounted && route?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } finally {
      _savingOnExit = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = AppLocalizations.of(context)!;
    final version = _appVersion.isEmpty ? '…' : _appVersion;
    return SettingsLayout(
      onExit: _saveAndClose,
      adminWarning: _android && _deviceAdminEnabled
          ? Column(children: _buildDeviceAdminWarning())
          : null,
      preview: _display.preview(text),
      summaries: {
        SettingsPage.sources: switch (_syncType) {
          'app_folder' => text.appFolder,
          'device_photos' => text.devicePhotos,
          'nextcloud_link' =>
            _webdavAuthMode == WebDavAuthMode.publicShare
                ? text.nextcloud
                : text.webdavAuthLogin,
          _ => text.localFolder,
        },
        SettingsPage.slideshow: _display.slideshowSummary(text),
        SettingsPage.overlays: _display.overlaysSummary(text),
        SettingsPage.schedule: _scheduleEnabled
            ? '${_formatTimeOfDay(_dayStartTime)}–${_formatTimeOfDay(_nightStartTime)}'
            : text.disabled,
        if (_android) ...{
          SettingsPage.system: _systemSummary(text),
          SettingsPage.updates: !_updateSettings.enabled
              ? text.disabled
              : _updateSettings.channel == UpdateChannel.stable
              ? text.autoUpdateStable
              : text.autoUpdateDevelopment,
        },
        SettingsPage.about: text.aboutSubtitle(version),
      },
      detail: (page) => switch (page) {
        SettingsPage.sources => _sourceSettings(text),
        SettingsPage.slideshow => SlideshowSettings(
          draft: _display,
          change: setState,
        ),
        SettingsPage.overlays => OverlaySettings(
          draft: _display,
          change: setState,
        ),
        SettingsPage.schedule => SettingsGroup([
          SwitchListTile(
            title: Text(text.dayNightSchedule),
            subtitle: Text(text.dayNightScheduleSubtitle),
            secondary: const Icon(Icons.nightlight_round),
            value: _scheduleEnabled,
            onChanged: (value) => setState(() => _scheduleEnabled = value),
          ),
          if (_scheduleEnabled) ..._buildScheduleSettings(),
        ]),
        SettingsPage.system => _systemSettings(text),
        SettingsPage.updates => SettingsGroup([
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: UpdateSettingsSection(
              draft: _updateSettings,
              saveSettings: _saveSettings,
              installedVersion: _appVersion,
              isDeviceOwner: _isDeviceOwner,
              onDraftChanged: () => setState(() {}),
            ),
          ),
        ]),
        SettingsPage.about => _about(text, version),
      },
    );
  }

  Widget _sourceSettings(AppLocalizations text) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsGroup([_buildSyncTypeSelector()]),
      if (_syncType == 'nextcloud_link') ...[
        SettingsHeading(
          _webdavAuthMode == WebDavAuthMode.publicShare
              ? text.nextcloud
              : text.webdavAuthLogin,
        ),
        SettingsGroup([
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: _buildNextcloudSettings(),
          ),
        ]),
        SettingsHeading(text.settingsSync),
        SettingsGroup([
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: _buildSyncIntervalSlider(),
          ),
          SwitchListTile(
            title: Text(text.deleteOrphanedFiles),
            subtitle: Text(text.deleteOrphanedFilesSubtitle),
            secondary: const Icon(Icons.delete_sweep),
            value: _deleteOrphanedFiles,
            onChanged: (value) => setState(() => _deleteOrphanedFiles = value),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              children: [
                _buildSyncNowButton(),
                const SizedBox(height: 8),
                _buildLastSyncInfo(),
              ],
            ),
          ),
        ]),
      ],
    ],
  );

  String _systemSummary(AppLocalizations text) {
    final active = [
      if (_autostartOnBoot) text.settingsAutostart,
      if (_keepAliveEnabled) text.settingsKeepAlive,
      if (_batteryProtection) text.batteryProtection,
      if (_pauseUnplugged) text.settingsPluggedOnly,
    ];
    return active.isEmpty ? text.settingsAllOff : active.join(' · ');
  }

  Widget _systemSettings(AppLocalizations text) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsHeading(text.settingsStartup),
      SettingsGroup([
        SwitchListTile(
          title: Text(text.startOnBoot),
          subtitle: Text(text.startOnBootSubtitle),
          value: _autostartOnBoot,
          onChanged: (value) => setState(() => _autostartOnBoot = value),
        ),
        SwitchListTile(
          title: Text(text.keepAppRunning),
          subtitle: Text(text.keepAppRunningSubtitle),
          value: _keepAliveEnabled,
          onChanged: _setKeepAlive,
        ),
      ]),
      SettingsHeading(text.settingsPower),
      SettingsGroup([
        SwitchListTile(
          title: Text(text.batteryProtection),
          subtitle: Text(text.batteryProtectionSubtitle),
          value: _batteryProtection,
          onChanged: (value) => setState(() => _batteryProtection = value),
        ),
        SwitchListTile(
          title: Text(text.pauseUnplugged),
          subtitle: Text(text.pauseUnpluggedSubtitle),
          value: _pauseUnplugged,
          onChanged: (value) => setState(() => _pauseUnplugged = value),
        ),
        if (_batteryProtection || _pauseUnplugged)
          ListTile(subtitle: Text(text.powerPauseHint)),
      ]),
    ],
  );

  Future<void> _setKeepAlive(bool value) async {
    if (value) {
      if (!await _showKeepAliveExplanation() || !mounted) return;
      if (await KeepAliveService.shouldRequestNotificationPermission()) {
        if (!mounted) return;
        final granted = await _requestNotificationPermission();
        if (!mounted) return;
        if (!granted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                AppLocalizations.of(context)!.notificationPermissionRequired,
              ),
            ),
          );
          return;
        }
      }
    }
    if (mounted) setState(() => _keepAliveEnabled = value);
  }

  Widget _about(AppLocalizations text, String version) => SettingsGroup([
    ListTile(
      title: Text(text.aboutSubtitle(version)),
      subtitle: const Text('© 2026 Michael Wyraz'),
    ),
    ListTile(
      leading: const Icon(Icons.history),
      title: Text(text.releaseHistory),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const ReleaseHistoryScreen()),
      ),
    ),
    ListTile(
      leading: const Icon(Icons.article_outlined),
      title: Text(MaterialLocalizations.of(context).viewLicensesButtonLabel),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => showLicensePage(
        context: context,
        applicationName: 'Open Photo Frame',
        applicationVersion: version,
        applicationLegalese: '© 2026 Michael Wyraz',
      ),
    ),
  ]);

  Widget _buildSyncTypeSelector() {
    final text = AppLocalizations.of(context)!;
    return RadioGroup<String>(
      groupValue: _syncType,
      onChanged: (value) {
        if (value == null) return;
        setState(() => _syncType = value);
        if (value == 'device_photos') _loadDeviceAlbums(request: true);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_android) ...[
            RadioListTile<String>(
              value: 'app_folder',
              title: Text(text.appFolder),
              subtitle: Text(text.appFolderSubtitle),
            ),
            if (_syncType == 'app_folder') _buildAppFolderInfo(),
            RadioListTile<String>(
              value: 'device_photos',
              title: Text(text.devicePhotos),
              subtitle: Text(text.devicePhotosSubtitle),
            ),
            if (_syncType == 'device_photos') _buildDevicePhotosSelector(),
          ] else ...[
            RadioListTile<String>(
              value: 'local_folder',
              title: Text(text.localFolder),
              subtitle: Text(text.localFolderSubtitle),
            ),
            if (_syncType == 'local_folder') _buildLocalFolderSelector(),
          ],
          RadioListTile<String>(
            value: 'nextcloud_link',
            title: Text(text.nextcloud),
            subtitle: Text(text.nextcloudSubtitle),
          ),
        ],
      ),
    );
  }

  /// Android only: Show app folder path with warning
  Widget _buildAppFolderInfo() {
    return Padding(
      padding: const EdgeInsets.only(left: 56, right: 16, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _getDefaultFolderPath(),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 16,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  AppLocalizations.of(context)!.appFolderWarning,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
  
  /// Android only: Device photos album selector using MediaStore
  Widget _buildDevicePhotosSelector() {
    return Padding(
      padding: const EdgeInsets.only(left: 56, right: 16, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_isLoadingAlbums)
            Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 8),
                Expanded(child: Text(AppLocalizations.of(context)!.loadingAlbums)),
              ],
            )
          else if (_photoPermissionDenied || _albumError != null) ...[
            Text(_photoPermissionDenied
                ? AppLocalizations.of(context)!.photoPermissionDenied
                : AppLocalizations.of(context)!.errorLoadingAlbums('$_albumError')),
            Wrap(
              children: [
                TextButton.icon(
                  onPressed: () => _loadDeviceAlbums(request: true),
                  icon: const Icon(Icons.refresh),
                  label: Text(AppLocalizations.of(context)!.refreshAlbums),
                ),
                if (_photoPermissionDenied)
                  TextButton.icon(
                    onPressed: _openPhotoSettings,
                    icon: const Icon(Icons.settings),
                    label: Text(AppLocalizations.of(context)!.settings),
                  ),
              ],
            ),
          ] else
            DeviceAlbumPicker(
              albums: _availableAlbums,
              selectedId: _selectedAlbumId,
              reload: () => _loadDeviceAlbums(request: true),
              onChanged: (id) {
                setState(() => _selectedAlbumId = id);
                _onAlbumSelected(id);
              },
            ),
        ],
      ),
    );
  }
  
  bool _currentAlbumLoad(int load) =>
      mounted && _syncType == 'device_photos' && load == _albumLoad;

  Future<void> _loadDeviceAlbums({bool request = false}) async {
    final load = ++_albumLoad;
    setState(() {
      _isLoadingAlbums = true;
      _checkingAlbumAccess = true;
      _albumError = null;
      _photoPermissionDenied = false;
      _availableAlbums = [];
    });
    try {
      final allowed = await hasDevicePhotoAccess(
        canRequest: request ? () => _currentAlbumLoad(load) : null,
      );
      if (!_currentAlbumLoad(load)) return;
      _checkingAlbumAccess = false;
      if (!allowed) {
        _photoPermissionDenied = true;
        return;
      }
      final albums = await PhotoManager.getAssetPathList(type: RequestType.image);
      if (_currentAlbumLoad(load)) _availableAlbums = albums;
    } catch (e) {
      if (_currentAlbumLoad(load)) _albumError = e;
    } finally {
      if (_currentAlbumLoad(load)) {
        setState(() {
          _checkingAlbumAccess = false;
          _isLoadingAlbums = false;
        });
      }
    }
  }

  Future<void> _openPhotoSettings() async {
    final load = _albumLoad;
    try {
      if (await openAppSettings()) return;
    } catch (_) {
      // Keep the retry and settings actions available if Android can't open it.
    }
    if (!mounted || !_currentAlbumLoad(load)) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context)!.photoPermissionDenied)),
    );
  }
  
  void _onAlbumSelected(String? albumId) {
    final photoRepo = context.read<PhotoRepository>();
    if (photoRepo is HybridPhotoRepository) {
      photoRepo.setSelectedAlbum(albumId);
    }
  }
  
  /// Desktop only: Local folder with Change button
  Widget _buildLocalFolderSelector() {
    // Show the actual path (either custom or default)
    final displayPath = _localFolderPath.isNotEmpty 
        ? _localFolderPath 
        : _getDefaultFolderPath();
    
    return Padding(
      padding: const EdgeInsets.only(left: 56, right: 16, bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              displayPath,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: _pickFolder,
            icon: const Icon(Icons.folder_open, size: 18),
            label: Text(AppLocalizations.of(context)!.change),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          if (_localFolderPath.isNotEmpty) ...[
            const SizedBox(width: 4),
            TextButton(
              onPressed: () {
                setState(() => _localFolderPath = '');
              },
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(AppLocalizations.of(context)!.reset),
            ),
          ],
        ],
      ),
    );
  }
  
  String _getDefaultFolderPath() {
    return _defaultFolderPath.isNotEmpty ? _defaultFolderPath : AppLocalizations.of(context)!.loading;
  }
  
  Future<void> _pickFolder() async {
    try {
      String? selectedDirectory = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Select Photo Folder',
      );
      
      if (mounted && selectedDirectory != null) {
        setState(() {
          _localFolderPath = selectedDirectory;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context)!.failedToPickFolder(e.toString()))),
        );
      }
    }
  }
  
  Widget _buildNextcloudSettings() {
    final localizations = AppLocalizations.of(context)!;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<WebDavAuthMode>(
            segments: [
              ButtonSegment(
                value: WebDavAuthMode.publicShare,
                label: Text(localizations.webdavAuthPublicShare),
              ),
              ButtonSegment(
                value: WebDavAuthMode.userPassword,
                label: Text(localizations.webdavAuthLogin),
              ),
            ],
            selected: {_webdavAuthMode},
            onSelectionChanged: (selection) {
              setState(() {
                _webdavAuthMode = selection.first;
                _connectionTestResult = null;
                _connectionTestSuccess = null;
                _availableNextcloudFolders = [];
                _nextcloudFolderLoadError = null;
              });
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nextcloudUrlController,
            decoration: InputDecoration(
              labelText: _webdavAuthMode == WebDavAuthMode.userPassword
                  ? localizations.webdavUrlLabel
                  : localizations.nextcloudPublicShareUrl,
              hintText: _webdavAuthMode == WebDavAuthMode.userPassword
                  ? localizations.webdavUrlHint
                  : localizations.nextcloudUrlHint,
              prefixIcon: const Icon(Icons.link),
              border: const OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            onChanged: (_) {
              setState(() {
                _connectionTestResult = null;
                _connectionTestSuccess = null;
                _availableNextcloudFolders = [];
                _nextcloudFolderLoadError = null;
              });
            },
          ),
          if (_webdavAuthMode == WebDavAuthMode.userPassword) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _webdavUserController,
              decoration: InputDecoration(
                labelText: localizations.webdavUsername,
                prefixIcon: const Icon(Icons.person),
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) {
                setState(() {
                  _connectionTestResult = null;
                  _connectionTestSuccess = null;
                });
              },
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _webdavPasswordController,
              obscureText: true,
              decoration: InputDecoration(
                labelText: localizations.webdavPassword,
                prefixIcon: const Icon(Icons.lock),
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) {
                setState(() {
                  _connectionTestResult = null;
                  _connectionTestSuccess = null;
                });
              },
            ),
          ],
          const SizedBox(height: 4),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _webdavAllowInvalidCertificate,
            title: Text(localizations.webdavAllowInvalidCertificate),
            subtitle: Text(
              localizations.webdavAllowInvalidCertificateWarning,
              style: const TextStyle(fontSize: 12, color: Colors.orange),
            ),
            onChanged: (value) {
              setState(() {
                _webdavAllowInvalidCertificate = value ?? false;
                _connectionTestResult = null;
                _connectionTestSuccess = null;
              });
            },
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _isTestingConnection ? null : _testConnection,
            icon: _isTestingConnection
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.wifi_find, size: 18),
            label: Text(_isTestingConnection ? AppLocalizations.of(context)!.testing : AppLocalizations.of(context)!.testConnection),
          ),
          if (_connectionTestResult != null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  _connectionTestSuccess! ? Icons.check_circle : Icons.error,
                  size: 16,
                  color: _connectionTestSuccess! ? Colors.green : Colors.red,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _connectionTestResult!,
                    style: TextStyle(
                      fontSize: 12,
                      color: _connectionTestSuccess! ? Colors.green : Colors.red,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          RadioListTile<WebDavFolderSyncMode>(
            title: Text(localizations.syncAllNextcloudFolders),
            subtitle: Text(localizations.syncAllNextcloudFoldersSubtitle),
            value: WebDavFolderSyncMode.all,
            groupValue: _nextcloudFolderSyncMode,
            onChanged: (value) {
              if (value == null) {
                return;
              }
              setState(() {
                _nextcloudFolderSyncMode = value;
              });
            },
          ),
          RadioListTile<WebDavFolderSyncMode>(
            title: Text(localizations.syncSelectedNextcloudFolders),
            subtitle: Text(localizations.syncSelectedNextcloudFoldersSubtitle),
            value: WebDavFolderSyncMode.selectedFolders,
            groupValue: _nextcloudFolderSyncMode,
            onChanged: (value) {
              if (value == null) {
                return;
              }
              setState(() {
                _nextcloudFolderSyncMode = value;
                if (_selectedNextcloudFolders.isEmpty) {
                  _selectedNextcloudFolders = {''};
                }
              });
            },
          ),
          if (_nextcloudFolderSyncMode == WebDavFolderSyncMode.selectedFolders) ...[
            const SizedBox(height: 8),
            _buildWebDavFolderSelection(),
          ],
        ],
      ),
    );
  }

  Widget _buildWebDavFolderSelection() {
    final localizations = AppLocalizations.of(context)!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: _isLoadingNextcloudFolders ? null : _loadAvailableNextcloudFolders,
          icon: _isLoadingNextcloudFolders
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.folder_open, size: 18),
          label: Text(
            _isLoadingNextcloudFolders
                ? localizations.loadingNextcloudFolders
                : localizations.loadNextcloudFolders,
          ),
        ),
        if (_nextcloudFolderLoadError != null) ...[
          const SizedBox(height: 8),
          Text(
            localizations.nextcloudFoldersLoadError(_nextcloudFolderLoadError!),
            style: const TextStyle(color: Colors.red, fontSize: 12),
          ),
        ],
        if (_availableNextcloudFolders.isEmpty && !_isLoadingNextcloudFolders) ...[
          const SizedBox(height: 8),
          Text(
            localizations.nextcloudFolderSelectionHint,
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
        if (_availableNextcloudFolders.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            localizations.nextcloudFolderSelectionHint,
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: Theme.of(context).dividerColor),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: _availableNextcloudFolders.map((folder) {
                final isSelected = _selectedNextcloudFolders.contains(folder.path);
                final displayName = folder.path.isEmpty
                    ? localizations.nextcloudShareRoot
                    : folder.name;

                return CheckboxListTile(
                  value: isSelected,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  contentPadding: EdgeInsets.only(
                    left: 12 + (folder.depth * 20),
                    right: 12,
                  ),
                  title: Text(displayName),
                  subtitle: folder.path.isEmpty
                      ? Text(localizations.nextcloudShareRootSubtitle)
                      : null,
                  secondary: _buildFolderSyncBadge(folder),
                  onChanged: (value) {
                    setState(() {
                      if (value ?? false) {
                        _selectedNextcloudFolders.add(folder.path);
                      } else {
                        _selectedNextcloudFolders.remove(folder.path);
                      }
                    });
                  },
                );
              }).toList(growable: false),
            ),
          ),
        ],
      ],
    );
  }
  
  Future<void> _testConnection() async {
    setState(() {
      _isTestingConnection = true;
      _connectionTestResult = null;
      _connectionTestSuccess = null;
    });
    
    final error = await WebDavSyncService.testConnection(
      _buildWebDavSourceConfig(url: _nextcloudUrlController.text.trim()),
    );
    
    if (mounted) {
      setState(() {
        _isTestingConnection = false;
        _connectionTestSuccess = error == null;
        _connectionTestResult = error == null
            ? AppLocalizations.of(context)!.connectionSuccessful
            : _localizeNextcloudError(error);
      });
    }
  }

  Future<void> _loadAvailableNextcloudFolders() async {
    final publicLink = _nextcloudUrlController.text.trim();
    if (publicLink.isEmpty) {
      setState(() {
        _nextcloudFolderLoadError = AppLocalizations.of(context)!.nextcloudErrorInvalidUrlEmpty;
        _availableNextcloudFolders = [];
      });
      return;
    }

    setState(() {
      _isLoadingNextcloudFolders = true;
      _nextcloudFolderLoadError = null;
    });

    try {
      final folders = await WebDavSyncService.listAvailableFolders(
        _buildWebDavSourceConfig(url: publicLink),
      );
      final availablePaths = folders.map((folder) => folder.path).toSet();

      if (!mounted) {
        return;
      }

      setState(() {
        _availableNextcloudFolders = folders;
        _selectedNextcloudFolders = _selectedNextcloudFolders
            .where(availablePaths.contains)
            .toSet();
      });
    } catch (e) {
      if (!mounted) {
        return;
      }

      setState(() {
        _nextcloudFolderLoadError = _localizeNextcloudError(e);
        // Keep the cached folder tree visible so the picker still works offline.
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingNextcloudFolders = false;
        });
      }
    }
  }

  /// Trailing badge for a folder row: "synced / total" with a check mark once
  /// every image in that folder is present locally.
  Widget _buildFolderSyncBadge(WebDavFolder folder) {
    final colorScheme = Theme.of(context).colorScheme;
    final total = folder.fileCount;
    final rawLocal = _localFolderImageCounts[folder.path] ?? 0;
    final local = total > 0 ? rawLocal.clamp(0, total) : rawLocal;
    final fullySynced = total > 0 && local >= total;
    final label = total > 0 ? '$local / $total' : '$rawLocal';
    final color = fullySynced ? Colors.green : colorScheme.onSurfaceVariant;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          fullySynced ? Icons.check_circle : Icons.cloud_download_outlined,
          size: 14,
          color: color,
        ),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 12, color: color)),
      ],
    );
  }

  /// Counts the locally synced images per folder so the picker can show
  /// "synced / total". Reads the local photo directory (works offline).
  Future<void> _refreshLocalFolderImageCounts() async {
    final storage = context.read<StorageProvider>();
    try {
      if (storage is! LocalStorageProvider) return;
      final source = _buildWebDavSourceConfig(
        url: _nextcloudUrlController.text.trim(),
      );
      final dir = await storage.getWebDavDirectory(
        LocalStorageProvider.webDavKey(source),
      );
      final counts = <String, int>{};
      if (await dir.exists()) {
        final prefixLength = dir.path.endsWith('/')
            ? dir.path.length
            : dir.path.length + 1;
        await for (final entity
            in dir.list(recursive: true, followLinks: false)) {
          if (entity is! File) {
            continue;
          }
          final name = entity.path.split('/').last;
          if (name.endsWith('.part') || !_isImageFileName(name)) {
            continue;
          }
          final relativePath = entity.path.length > prefixLength
              ? entity.path.substring(prefixLength)
              : '';
          final folder = WebDavSourceConfig.parentDirectoryOf(relativePath);
          counts[folder] = (counts[folder] ?? 0) + 1;
        }
      }

      if (!mounted) {
        return;
      }
      setState(() => _localFolderImageCounts = counts);
    } catch (_) {
      // Local counts are a nice-to-have; ignore failures (e.g. missing dir).
    }
  }

  bool _isImageFileName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp');
  }

  WebDavSourceConfig _buildWebDavSourceConfig({required String url}) {
    var resolvedUrl = url;
    var username = _webdavUserController.text.trim();
    var password = _webdavPasswordController.text;

    if (_webdavAuthMode == WebDavAuthMode.userPassword) {
      // Accept an inline `user:pass@host` URL; explicit fields take priority.
      final split = WebDavSourceConfig.splitInlineCredentials(url);
      resolvedUrl = split.url;
      if (username.isEmpty && split.username != null) username = split.username!.trim();
      if (password.isEmpty && split.password != null) password = split.password!;
    }

    final isUserPassword = _webdavAuthMode == WebDavAuthMode.userPassword;
    return WebDavSourceConfig(
      url: resolvedUrl,
      authMode: _webdavAuthMode,
      username: isUserPassword ? username : '',
      password: isUserPassword ? password : '',
      allowInvalidCertificate: _webdavAllowInvalidCertificate,
      folderSyncMode: _nextcloudFolderSyncMode,
      selectedFolders: _selectedNextcloudFolders.toList()..sort(),
      cachedFolders: _availableNextcloudFolders
          .map(
            (folder) => CachedWebDavFolder(
              path: folder.path,
              fileCount: folder.fileCount,
            ),
          )
          .toList(),
    );
  }

  bool _nextcloudConfigsEqual(
    WebDavSourceConfig left,
    WebDavSourceConfig right,
  ) {
    final leftFolders = left.normalizedSelectedFolders.toList()..sort();
    final rightFolders = right.normalizedSelectedFolders.toList()..sort();

    if (left.url != right.url ||
        left.authMode != right.authMode ||
        left.username != right.username ||
        left.password != right.password ||
        left.allowInvalidCertificate != right.allowInvalidCertificate ||
        left.folderSyncMode != right.folderSyncMode) {
      return false;
    }

    if (leftFolders.length != rightFolders.length) {
      return false;
    }

    for (var index = 0; index < leftFolders.length; index++) {
      if (leftFolders[index] != rightFolders[index]) {
        return false;
      }
    }

    return true;
  }
  
  Widget _buildSyncIntervalSlider() {
    // Values: 0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60
    final displayValue = _syncIntervalMinutes == 0 
        ? AppLocalizations.of(context)!.disabled 
        : '$_syncIntervalMinutes ${AppLocalizations.of(context)!.unitMinutes}';
    
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.schedule, size: 20),
            const SizedBox(width: 12),
            Expanded(child: Text(AppLocalizations.of(context)!.autoSyncInterval)),
            Text(
              displayValue,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        Slider(
          value: _syncIntervalMinutes.toDouble(),
          min: 0,
          max: 60,
          divisions: 12, // 0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60
          onChanged: (value) {
            // Snap to 5-minute steps
            final snapped = (value / 5).round() * 5;
            setState(() => _syncIntervalMinutes = snapped);
          },
        ),
      ],
    );
  }
  
  Widget _buildSyncNowButton() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Consumer<PhotoService>(
        builder: (context, photoService, _) {
          final syncProgress = photoService.syncProgress;
          final isSyncing = photoService.isSyncing;
          final progressValue = syncProgress?.fraction;
          final progressLabel = syncProgress?.counterLabel;
          final statusText = _localizeSyncStatus(photoService.syncStatus);
          final statusIsError = photoService.syncStatus?.kind == SyncStatusKind.error;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isSyncing) ...[
                _buildSyncProgressIndicator(
                  progressValue: progressValue,
                  label: progressLabel ?? AppLocalizations.of(context)!.syncing,
                ),
                if (syncProgress != null && syncProgress.folders.length > 1)
                  _buildSyncFolderBreakdown(syncProgress.folders),
              ] else
                ElevatedButton.icon(
                  onPressed: _triggerSync,
                  icon: const Icon(Icons.sync),
                  label: Text(AppLocalizations.of(context)!.syncNow),
                ),
              if (statusText != null) ...[
                const SizedBox(height: 8),
                Text(
                  statusText,
                  style: TextStyle(
                    color: statusIsError ? Colors.red : Colors.green,
                    fontSize: 12,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildSyncProgressIndicator({
    required double? progressValue,
    required String label,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return SizedBox(
      height: 48,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          fit: StackFit.expand,
          children: [
            LinearProgressIndicator(
              value: progressValue,
              backgroundColor: colorScheme.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation<Color>(colorScheme.primary),
            ),
            Center(
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: colorScheme.onPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSyncFolderBreakdown(List<SyncFolderProgress> folders) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final folder in folders)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      folder.folderPath.isEmpty
                          ? l10n.nextcloudShareRoot
                          : folder.folderPath,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    folder.counterLabel,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: folder.completedFiles >= folder.totalFiles
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String? _localizeSyncStatus(SyncStatus? status) {
    final l10n = AppLocalizations.of(context)!;
    if (status == null) {
      return null;
    }

    return switch (status.kind) {
      SyncStatusKind.success => l10n.syncCompletedSuccessfully,
      SyncStatusKind.cancelled => l10n.syncCancelled,
      SyncStatusKind.error => l10n.syncError(
        _localizeNextcloudError(status.error),
      ),
    };
  }

  String _localizeNextcloudError(Object? error) {
    final l10n = AppLocalizations.of(context)!;
    if (error is WebDavSyncException) {
      return switch (error.code) {
        WebDavSyncErrorCode.invalidShareLink =>
          l10n.nextcloudErrorInvalidShareLink,
        WebDavSyncErrorCode.shareInaccessible =>
          l10n.nextcloudErrorShareInaccessible,
        WebDavSyncErrorCode.connectionTimeout =>
          l10n.nextcloudErrorConnectionTimeout,
        WebDavSyncErrorCode.connectionFailed =>
          l10n.nextcloudErrorConnectionFailed,
        WebDavSyncErrorCode.downloadStalled =>
          l10n.nextcloudErrorDownloadStalled,
        WebDavSyncErrorCode.invalidUrlEmpty =>
          l10n.nextcloudErrorInvalidUrlEmpty,
        WebDavSyncErrorCode.invalidUrlScheme =>
          l10n.nextcloudErrorInvalidUrlScheme,
        WebDavSyncErrorCode.invalidUrlNoHost =>
          l10n.nextcloudErrorInvalidUrlNoHost,
        WebDavSyncErrorCode.invalidUrlFormat =>
          l10n.nextcloudErrorInvalidUrlFormat(error.details ?? ''),
        WebDavSyncErrorCode.unknown =>
          l10n.nextcloudErrorUnknown(error.details ?? error.cause?.toString() ?? ''),
      };
    }

    return l10n.nextcloudErrorUnknown(error?.toString() ?? '');
  }
  
  Widget _buildLastSyncInfo() {
    final config = context.read<ConfigProvider>();
    final lastSync = config.lastSuccessfulSync;
    final l10n = AppLocalizations.of(context)!;
    
    String text;
    if (lastSync == null) {
      text = l10n.neverSynced;
    } else {
      final now = DateTime.now();
      final diff = now.difference(lastSync);
      
      if (diff.inMinutes < 1) {
        text = l10n.lastSyncJustNow;
      } else if (diff.inMinutes < 60) {
        text = l10n.lastSyncMinutesAgo(diff.inMinutes);
      } else if (diff.inHours < 24) {
        text = l10n.lastSyncHoursAgo(diff.inHours);
      } else {
        // Format as date
        final dateStr = '${lastSync.day}.${lastSync.month}.${lastSync.year} '
               '${lastSync.hour.toString().padLeft(2, '0')}:'
               '${lastSync.minute.toString().padLeft(2, '0')}';
        text = l10n.lastSyncDate(dateStr);
      }
    }
    
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Colors.grey,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }
  
  Future<void> _triggerSync() async {
    // A completed back swipe may dispose Settings during the save. The
    // service can still finish the request without consulting this context.
    final photoService = context.read<PhotoService>();
    try {
      await photoService.triggerSyncAfterSave(() => _saveSettings(manualSync: true));
    } catch (_) {
      // PhotoService already exposes the sync result for the UI.
    } finally {
      // Refresh the per-folder "synced / total" counts after the sync.
      if (mounted) await _refreshLocalFolderImageCounts();
    }
  }
  
  // === Device Admin and Schedule Methods ===
  
  Future<void> _checkDeviceAdmin() async {
    if (!Platform.isAndroid) return;
    
    final enabled = await NativeScreenControlService.isDeviceAdminEnabled();
    if (mounted) {
      setState(() {
        _deviceAdminEnabled = enabled;
        // If Device Admin is not enabled but setting is on, turn it off
        if (!enabled && _useNativeScreenOff) {
          _useNativeScreenOff = false;
        }
      });
    }
  }
  
  Future<void> _requestDeviceAdmin() async {
    await NativeScreenControlService.requestDeviceAdmin();
    // Check again after a delay (user might grant permission)
    await Future.delayed(const Duration(seconds: 1));
    await _checkDeviceAdmin();
  }

  Future<void> _openDeviceAdminSettings() async {
    await NativeScreenControlService.openDeviceAdminSettings();
  }

  List<Widget> _buildDeviceAdminWarning() {
    return [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.orange.shade50,
          border: Border.all(color: Colors.orange.shade300),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.info_outline, color: Colors.orange.shade700),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    AppLocalizations.of(context)!.deviceAdminActive,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.orange.shade900,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              AppLocalizations.of(context)!.deviceAdminUninstallWarning,
              style: TextStyle(color: Colors.orange.shade900, fontSize: 13),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _openDeviceAdminSettings,
              icon: const Icon(Icons.settings, size: 18),
              label: Text(AppLocalizations.of(context)!.openDeviceAdminSettings),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.orange.shade700,
                side: BorderSide(color: Colors.orange.shade300),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 24),
    ];
  }
  
  List<Widget> _buildScheduleSettings() {
    return [
      // Day start time
      ListTile(
        leading: const Icon(Icons.wb_sunny),
        title: Text(AppLocalizations.of(context)!.dayStartsAt),
        trailing: TextButton(
          onPressed: () => _selectTime(isDay: true),
          child: Text(
            _formatTimeOfDay(_dayStartTime),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ),
      
      // Night start time
      ListTile(
        leading: const Icon(Icons.nights_stay),
        title: Text(AppLocalizations.of(context)!.nightStartsAt),
        trailing: TextButton(
          onPressed: () => _selectTime(isDay: false),
          child: Text(
            _formatTimeOfDay(_nightStartTime),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ),

      SwitchListTile(
        title: Text(
          AppLocalizations.of(context)!.differentNightTimeOnFridaysAndSaturdays,
        ),
        secondary: const Icon(Icons.schedule),
        value: _fridaySaturdayNightStartTime != null,
        onChanged: (_) => _toggleFridaySaturdayNightOverride(),
      ),

      if (_fridaySaturdayNightStartTime != null)
        ListTile(
          contentPadding: const EdgeInsets.only(left: 56, right: 16),
          title: Text(
            AppLocalizations.of(context)!.differentNightTimeFridaysAndSaturdays,
          ),
          trailing: TextButton(
            onPressed: _selectFridaySaturdayNightTime,
            child: Text(
              _formatTimeOfDay(_fridaySaturdayNightStartTime!),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ),
      
      // Native screen off (Android only)
      if (_android) ...[
        
        SwitchListTile(
          title: Text(AppLocalizations.of(context)!.nativeScreenOff),
          subtitle: Text(
            _deviceAdminEnabled
                ? AppLocalizations.of(context)!.nativeScreenOffEnabledSubtitle
                : AppLocalizations.of(context)!.nativeScreenOffDisabledSubtitle,
          ),
          secondary: const Icon(Icons.screen_lock_portrait),
          value: _useNativeScreenOff,
          onChanged: _deviceAdminEnabled
              ? (value) {
                  setState(() => _useNativeScreenOff = value);
                }
              : null, // Disabled if no Device Admin
        ),
        
        if (!_deviceAdminEnabled) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppLocalizations.of(context)!.deviceAdminExplanation,
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _requestDeviceAdmin,
                  icon: const Icon(Icons.admin_panel_settings, size: 18),
                  label: Text(AppLocalizations.of(context)!.grantDeviceAdmin),
                ),
              ],
            ),
          ),
        ],
        
        if (_deviceAdminEnabled && _useNativeScreenOff) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.check_circle, size: 16, color: Colors.green),
                    const SizedBox(width: 8),
                    Expanded(child: Text(
                      AppLocalizations.of(context)!.deviceAdminEnabled,
                      style: TextStyle(fontSize: 12, color: Colors.green[700]),
                    )),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.warning_amber, size: 16, color: Colors.orange),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AppLocalizations.of(context)!.screenLockWarning,
                        style: TextStyle(fontSize: 12, color: Colors.orange[700]),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    ];
  }
  
  Future<void> _selectTime({required bool isDay}) async {
    final initialTime = isDay ? _dayStartTime : _nightStartTime;
    final picked = await _pickTime(initialTime);

    if (picked != null && mounted) {
      setState(() {
        if (isDay) {
          _dayStartTime = picked;
        } else {
          _nightStartTime = picked;
        }
      });
    }
  }

  void _toggleFridaySaturdayNightOverride() {
    setState(() {
      if (_fridaySaturdayNightStartTime == null) {
        _fridaySaturdayNightStartTime =
            _lastFridaySaturdayNightStartTime ??
            _defaultFridaySaturdayNightStartTime;
      } else {
        _lastFridaySaturdayNightStartTime = _fridaySaturdayNightStartTime;
        _fridaySaturdayNightStartTime = null;
      }
    });
  }

  Future<void> _selectFridaySaturdayNightTime() async {
    final picked = await _pickTime(
      _fridaySaturdayNightStartTime ?? _defaultFridaySaturdayNightStartTime,
    );

    if (picked != null && mounted) {
      setState(() {
        _fridaySaturdayNightStartTime = picked;
        _lastFridaySaturdayNightStartTime = picked;
      });
    }
  }

  Future<TimeOfDay?> _pickTime(TimeOfDay initialTime) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: initialTime,
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        );
      },
    );

    return picked;
  }
  
  String _formatTimeOfDay(TimeOfDay time) {
    final hour = time.hour.toString().padLeft(2, '0');
    final minute = time.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }
  
  /// Show explanation dialog for Keep App Running feature
  Future<bool> _showKeepAliveExplanation() async {
    final l10n = AppLocalizations.of(context)!;
    return await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(l10n.keepAliveDialogTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.keepAliveWhatDoes,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 8),
                Text(l10n.keepAliveWhatDoesExplanation),
                SizedBox(height: 16),
                Text(
                  l10n.keepAliveWhyNeed,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 8),
                Text(l10n.keepAliveWhyNeedExplanation),
                SizedBox(height: 16),
                Text(
                  l10n.keepAliveWhatHappens,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 8),
                Text(l10n.keepAliveWhatHappensExplanation),
                SizedBox(height: 16),
                Text(
                  l10n.keepAliveDisableAnytime,
                  style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.enable),
            ),
          ],
        );
      },
    ) ?? false;
  }

  /// Request notification permission (Android 13+)
  Future<bool> _requestNotificationPermission() async {
    final status = await Permission.notification.request();
    return status.isGranted;
  }
}
