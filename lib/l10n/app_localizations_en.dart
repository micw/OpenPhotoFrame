// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get migrationTitle => 'Preparing photos';

  @override
  String get migrationExplanation =>
      'This one-time update to your photo library may take a few minutes.';

  @override
  String get migrationSearching => 'Looking for photos…';

  @override
  String get migrationChecking => 'Checking photos…';

  @override
  String get migrationMoving => 'Organizing photos…';

  @override
  String migrationProgress(int completed, int total, int percent) {
    final intl.NumberFormat completedNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String completedString = completedNumberFormat.format(completed);
    final intl.NumberFormat totalNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String totalString = totalNumberFormat.format(total);

    return '$completedString of $totalString processed · $percent%';
  }

  @override
  String get startupErrorTitle => 'OpenPhotoFrame couldn’t start';

  @override
  String get startupErrorAdvice =>
      'Check that your device has enough free storage, then restart the app.';

  @override
  String get settings => 'Settings';

  @override
  String get settingsSaveFailed => 'Could not save settings. Please try again.';

  @override
  String get settingsSources => 'Photo sources';

  @override
  String get settingsOverlays => 'Overlays';

  @override
  String get settingsSchedule => 'Schedule';

  @override
  String get settingsSystem => 'System & Energy';

  @override
  String get settingsUpdates => 'Updates';

  @override
  String get settingsMedia => 'Photos & playback';

  @override
  String get settingsDevice => 'Device & app';

  @override
  String get settingsStartup => 'Startup & operation';

  @override
  String get settingsPower => 'Power saving';

  @override
  String get settingsPlayback => 'Playback';

  @override
  String get settingsAppearance => 'Appearance';

  @override
  String get settingsSync => 'Sync';

  @override
  String get settingsPreviewLabel => 'Open photo preview';

  @override
  String get settingsOverlayConflict =>
      'Clock and photo info may overlap in the slideshow.';

  @override
  String get settingsNoOverlays => 'Hidden';

  @override
  String get settingsClock12 => '12 h';

  @override
  String get settingsClock24 => '24 h';

  @override
  String get settingsDateLocation => 'Date & location';

  @override
  String get settingsPhotoDate => 'Date';

  @override
  String get settingsAutostart => 'Autostart';

  @override
  String get settingsKeepAlive => 'Keep alive';

  @override
  String get settingsPluggedOnly => 'Plugged in only';

  @override
  String get settingsAllOff => 'Autostart & battery protection off';

  @override
  String get settingsSizeSmall => 'Small';

  @override
  String get settingsSizeMedium => 'Medium';

  @override
  String get settingsSizeLarge => 'Large';

  @override
  String get settingsTopLeft => 'Top left';

  @override
  String get settingsTopRight => 'Top right';

  @override
  String get settingsBottomLeft => 'Bottom left';

  @override
  String get settingsBottomRight => 'Bottom right';

  @override
  String get settingsClose => 'Save and close settings';

  @override
  String get settingsBack => 'Back to overview';

  @override
  String get sectionSlideshow => 'Slideshow';

  @override
  String get slideDuration => 'Slide Duration';

  @override
  String get transitionDuration => 'Transition Duration';

  @override
  String get softPhotoBackground => 'Soft photo background';

  @override
  String get softPhotoBackgroundHint =>
      'Fill empty space with a blurred copy of the photo instead of black.';

  @override
  String get playbackMode => 'Playback mode';

  @override
  String get sorted => 'Sorted';

  @override
  String get sortBy => 'Sort by';

  @override
  String get sortFileName => 'File name';

  @override
  String get sortFolderAndName => 'Folder and file name';

  @override
  String get sortFileType => 'File type';

  @override
  String get sortDirection => 'Direction';

  @override
  String get ascending => 'Ascending';

  @override
  String get descending => 'Descending';

  @override
  String get shuffle => 'Shuffle';

  @override
  String get shuffleExplanation =>
      'All photos have equal weight. Each photo appears once per round in random order. The order is reshuffled after each round.';

  @override
  String get smartShuffle => 'Smart Shuffle';

  @override
  String get smartShuffleBasis => 'Calculate age from';

  @override
  String get smartShuffleAdded => 'Date added';

  @override
  String get smartShuffleModified => 'File modified';

  @override
  String get smartShuffleTimeSinceModified => 'Time since modified';

  @override
  String get smartShuffleStrength => 'Strength';

  @override
  String get smartShuffleDuration => 'Bonus duration';

  @override
  String smartShuffleDays(num days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days days',
      one: '1 day',
      zero: 'At start',
    );
    return '$_temp0';
  }

  @override
  String smartShuffleWeeks(num weeks) {
    String _temp0 = intl.Intl.pluralLogic(
      weeks,
      locale: localeName,
      other: '$weeks weeks',
      one: '1 week',
    );
    return '$_temp0';
  }

  @override
  String smartShuffleYears(num years) {
    String _temp0 = intl.Intl.pluralLogic(
      years,
      locale: localeName,
      other: '$years years',
      one: '1 year',
    );
    return '$_temp0';
  }

  @override
  String get smartShuffleExplanation =>
      'More recent dates get more weight. The bonus fades exponentially. After the selected duration, 99% of the bonus is gone.';

  @override
  String get smartShuffleWeightHint =>
      'Weights are relative to the base weight (1×). A weight of 2× doesn’t mean a photo will appear twice as often. Repeat protection still applies.';

  @override
  String get smartShuffleTimeSinceAdded => 'Time since added';

  @override
  String get smartShuffleWeight => 'Weight';

  @override
  String get resetDefaults => 'Reset to defaults';

  @override
  String get apply => 'Apply';

  @override
  String get unitMinutes => 'min';

  @override
  String get unitSeconds => 'sec';

  @override
  String get sectionClock => 'Clock';

  @override
  String get showClock => 'Show Clock';

  @override
  String get clock12Hour => '12-hour clock (AM/PM)';

  @override
  String get showClockSubtitle => 'Display time on slideshow';

  @override
  String get size => 'Size';

  @override
  String get position => 'Position';

  @override
  String get sectionPhotoInfo => 'Photo Information';

  @override
  String get showPhotoInfo => 'Show Photo Info';

  @override
  String get showPhotoInfoSubtitle => 'Display date and location on slideshow';

  @override
  String get useScriptFont => 'Use Script Font';

  @override
  String get useScriptFontSubtitle =>
      'Display metadata in elegant handwritten style';

  @override
  String get resolveLocationNames => 'Resolve Location Names';

  @override
  String get resolveLocationNamesSubtitle =>
      'Use OpenStreetMap to convert GPS coordinates to place names';

  @override
  String get nominatimHint =>
      'This sends the photo’s GPS coordinates to Nominatim (OpenStreetMap).';

  @override
  String get sectionPhotoSource => 'Photo Source';

  @override
  String get appFolder => 'App Folder';

  @override
  String get appFolderSubtitle => 'Photos stored in app folder';

  @override
  String get appFolderWarning =>
      'Copy photos to this folder. They will be deleted when uninstalling the app.';

  @override
  String get devicePhotos => 'Device Photos';

  @override
  String get devicePhotosSubtitle => 'Show photos from your device';

  @override
  String get localFolder => 'Local Folder';

  @override
  String get localFolderSubtitle => 'Use photos from a local folder';

  @override
  String get nextcloud => 'Nextcloud';

  @override
  String get nextcloudSubtitle => 'Sync from Nextcloud public share link';

  @override
  String get loading => 'Loading...';

  @override
  String get loadingAlbums => 'Loading albums...';

  @override
  String get tapToLoadAlbums => 'Tap to load device photo albums';

  @override
  String get load => 'Load';

  @override
  String get photoAlbum => 'Photo Album';

  @override
  String get allPhotos => 'All Photos';

  @override
  String get albumUnavailable => 'Selected album unavailable';

  @override
  String get refreshAlbums => 'Refresh albums';

  @override
  String get change => 'Change';

  @override
  String get reset => 'Reset';

  @override
  String get photoPermissionDenied => 'Photo permission denied';

  @override
  String errorLoadingAlbums(String error) {
    return 'Error loading albums: $error';
  }

  @override
  String failedToPickFolder(String error) {
    return 'Failed to pick folder: $error';
  }

  @override
  String get selectPhotoFolder => 'Select Photo Folder';

  @override
  String get nextcloudPublicShareUrl => 'Nextcloud Public Share URL';

  @override
  String get nextcloudUrlHint => 'https://cloud.example.com/s/abc123';

  @override
  String get webdavAuthPublicShare => 'Public share';

  @override
  String get webdavAuthLogin => 'WebDAV login';

  @override
  String get webdavUrlLabel => 'WebDAV URL';

  @override
  String get webdavUrlHint =>
      'https://cloud.example.com/remote.php/dav/files/user/';

  @override
  String get webdavUsername => 'Username';

  @override
  String get webdavPassword => 'Password';

  @override
  String get webdavAllowInvalidCertificate => 'Accept invalid certificate';

  @override
  String get webdavAllowInvalidCertificateWarning =>
      'Insecure: only for self-signed certificates on trusted networks.';

  @override
  String get testConnection => 'Test Connection';

  @override
  String get testing => 'Testing...';

  @override
  String get connectionSuccessful => 'Connection successful!';

  @override
  String get syncAllNextcloudFolders => 'All folders';

  @override
  String get syncAllNextcloudFoldersSubtitle =>
      'Sync images from the share root and every subfolder';

  @override
  String get syncSelectedNextcloudFolders => 'Selected folders';

  @override
  String get syncSelectedNextcloudFoldersSubtitle =>
      'Choose the folders whose direct images should be used';

  @override
  String get loadNextcloudFolders => 'Load folders';

  @override
  String get loadingNextcloudFolders => 'Loading folders...';

  @override
  String get nextcloudFolderSelectionHint =>
      'Select the share root and any subfolders you want to include.';

  @override
  String get nextcloudShareRoot => 'Share root';

  @override
  String get nextcloudShareRootSubtitle =>
      'Images directly in the shared root folder';

  @override
  String nextcloudFolderPhotoCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count photos',
      one: '1 photo',
    );
    return '$_temp0';
  }

  @override
  String nextcloudFoldersLoadError(String error) {
    return 'Error loading folders: $error';
  }

  @override
  String get autoSyncInterval => 'Auto-Sync Interval';

  @override
  String get disabled => 'Disabled';

  @override
  String get deleteOrphanedFiles => 'Delete orphaned files';

  @override
  String get deleteOrphanedFilesSubtitle =>
      'Remove local files that are no longer on server';

  @override
  String get syncNow => 'Sync Now';

  @override
  String get syncing => 'Syncing...';

  @override
  String get syncCompletedSuccessfully => 'Sync completed successfully!';

  @override
  String get syncCancelled => 'Sync cancelled.';

  @override
  String syncError(String error) {
    return 'Error: $error';
  }

  @override
  String get nextcloudErrorInvalidShareLink =>
      'The Nextcloud share link is no longer valid.';

  @override
  String get nextcloudErrorShareInaccessible =>
      'The Nextcloud share is no longer accessible.';

  @override
  String get nextcloudErrorConnectionTimeout =>
      'Connection to Nextcloud timed out.';

  @override
  String get nextcloudErrorConnectionFailed =>
      'Could not connect to Nextcloud. Check internet connection and share link.';

  @override
  String get nextcloudErrorDownloadStalled =>
      'Download timed out after 15 minutes without receiving data.';

  @override
  String get nextcloudErrorInvalidUrlEmpty => 'URL is empty.';

  @override
  String get nextcloudErrorInvalidUrlScheme =>
      'Invalid URL scheme. Use http or https.';

  @override
  String get nextcloudErrorInvalidUrlNoHost => 'Invalid URL. Host is missing.';

  @override
  String nextcloudErrorInvalidUrlFormat(String error) {
    return 'Invalid URL format: $error';
  }

  @override
  String nextcloudErrorUnknown(String error) {
    return 'Nextcloud sync failed: $error';
  }

  @override
  String get neverSynced => 'Never synced';

  @override
  String get lastSyncJustNow => 'Last sync: Just now';

  @override
  String lastSyncMinutesAgo(int minutes) {
    return 'Last sync: $minutes min ago';
  }

  @override
  String lastSyncHoursAgo(int hours) {
    return 'Last sync: $hours hours ago';
  }

  @override
  String lastSyncDate(String date) {
    return 'Last sync: $date';
  }

  @override
  String get sectionDisplaySchedule => 'Display Schedule';

  @override
  String get dayNightSchedule => 'Day/Night Schedule';

  @override
  String get dayNightScheduleSubtitle => 'Turn off display at night';

  @override
  String get dayStartsAt => 'Day starts at';

  @override
  String get nightStartsAt => 'Night starts at';

  @override
  String get differentNightTimeOnFridaysAndSaturdays =>
      'Different night time on Fridays and Saturdays';

  @override
  String get differentNightTimeFridaysAndSaturdays =>
      'Night starts on Fridays and Saturdays at';

  @override
  String get nativeScreenOff => 'Native Screen Off';

  @override
  String get nativeScreenOffEnabledSubtitle =>
      'Use Device Admin to completely turn off screen';

  @override
  String get nativeScreenOffDisabledSubtitle =>
      'Requires Device Admin permission';

  @override
  String get deviceAdminExplanation =>
      'Device Admin permission is required to fully turn off the screen. Without it, the display will only be dimmed.';

  @override
  String get grantDeviceAdmin => 'Grant Device Admin';

  @override
  String get deviceAdminEnabled =>
      'Device Admin enabled - screen will turn off completely';

  @override
  String get screenLockWarning =>
      'Important: Screen lock (PIN/Pattern/Password) must be disabled for automatic wake-up to work. Go to Settings → Security → Screen lock → None.';

  @override
  String get deviceAdminActive => 'Device Admin Active';

  @override
  String get deviceAdminUninstallWarning =>
      'To uninstall this app, you must first disable Device Admin permission in Android settings.';

  @override
  String get openDeviceAdminSettings => 'Open Device Admin Settings';

  @override
  String get sectionAndroid => 'Android';

  @override
  String get startOnBoot => 'Start on Boot';

  @override
  String get startOnBootSubtitle => 'Automatically start app when device boots';

  @override
  String get keepAppRunning => 'Keep App Running';

  @override
  String get keepAppRunningSubtitle =>
      'Prevent app from being stopped on low memory';

  @override
  String get batteryProtection => 'Battery protection';

  @override
  String get batteryProtectionSubtitle =>
      'Pause at 20% or less, even when plugged in. Resume at 40% or more.';

  @override
  String get pauseUnplugged => 'Pause when unplugged';

  @override
  String get pauseUnpluggedSubtitle =>
      'Resume when power is connected, unless battery protection still applies.';

  @override
  String get powerPauseHint =>
      'Pauses the slideshow and automatic sync. Playback resumes only during the day with the app in the foreground. You may need to wake the screen yourself.';

  @override
  String get powerPausedSettings => 'Paused to save power · Open settings';

  @override
  String get notificationPermissionRequired =>
      'Notification permission is required for Keep App Running';

  @override
  String get autoUpdateTitle => 'Automatic updates';

  @override
  String get autoUpdateSubtitle =>
      'Check GitHub for new versions and install them';

  @override
  String get autoUpdateFdroidNote =>
      'Only for installs from GitHub. If you installed via F-Droid, leave this off and update through F-Droid.';

  @override
  String get autoUpdateSilentTitle => 'Install without confirmation';

  @override
  String get autoUpdateSilentSubtitle =>
      'Device Owner detected: updates can be installed silently in the background.';

  @override
  String get autoUpdatePromptNote =>
      'When an update is available, you\'ll be asked before it is installed.';

  @override
  String autoUpdateInstalled(String version) {
    return 'Installed version: $version';
  }

  @override
  String get autoUpdateChannel => 'Update channel';

  @override
  String get autoUpdateStable => 'Stable (recommended)';

  @override
  String get autoUpdateDevelopment => 'Development (master)';

  @override
  String get autoUpdateDevelopmentWarning =>
      'Builds from master may be unstable.';

  @override
  String autoUpdateLastCheck(String time) {
    return 'Last successful check: $time';
  }

  @override
  String get autoUpdateNoResult => 'No check result available.';

  @override
  String get autoUpdateChecking => 'Checking for updates…';

  @override
  String get autoUpdateSkipped => 'You skipped this update.';

  @override
  String get autoUpdateIncompatible =>
      'No compatible APK was found for this device.';

  @override
  String get autoUpdateFailed =>
      'Could not check for updates. Try again later.';

  @override
  String get autoUpdateUnavailable => 'Updates are unavailable on this device.';

  @override
  String get autoUpdateCheckNow => 'Check now';

  @override
  String get autoUpdateUpToDate => 'You\'re up to date.';

  @override
  String get updateAvailableTitle => 'Update available';

  @override
  String updateAvailableMessage(String version) {
    return 'Version $version is available. Download and install it now?';
  }

  @override
  String get updateDownloading => 'Downloading…';

  @override
  String get updateSkip => 'Skip';

  @override
  String get updateDownloadInstall => 'Download & install';

  @override
  String get keepAliveDialogTitle => 'Keep App Running';

  @override
  String get keepAliveWhatDoes => 'What does this do?';

  @override
  String get keepAliveWhatDoesExplanation =>
      'This feature keeps the photo frame app running continuously, even when the device is low on memory.';

  @override
  String get keepAliveWhyNeed => 'Why would I need this?';

  @override
  String get keepAliveWhyNeedExplanation =>
      'On older devices with limited RAM, Android may stop the app to free up memory. This prevents that by running the app as a foreground service.';

  @override
  String get keepAliveWhatHappens => 'What will happen?';

  @override
  String get keepAliveWhatHappensExplanation =>
      '• A small notification will appear in the status bar\n• The app will be less likely to be stopped by Android\n• On Android 13+, you\'ll need to grant notification permission';

  @override
  String get keepAliveDisableAnytime =>
      'You can disable this at any time from the settings.';

  @override
  String get cancel => 'Cancel';

  @override
  String get enable => 'Enable';

  @override
  String get about => 'About';

  @override
  String get releaseHistory => 'Version history';

  @override
  String get releaseHistoryUnavailable => 'Could not load the version history.';

  @override
  String aboutSubtitle(String version) {
    return 'Open Photo Frame v$version';
  }

  @override
  String get noPhotosFound => 'No photos found';

  @override
  String get tapCenterToOpenSettings => 'Tap center of screen to open settings';

  @override
  String get screenOrientation => 'Screen Orientation';

  @override
  String get screenOrientationAuto => 'Automatic (Sensor)';

  @override
  String get screenOrientationPortraitUp => 'Portrait';

  @override
  String get screenOrientationPortraitDown => 'Portrait (upside down)';

  @override
  String get screenOrientationLandscapeLeft => 'Landscape (left)';

  @override
  String get screenOrientationLandscapeRight => 'Landscape (right)';
}
