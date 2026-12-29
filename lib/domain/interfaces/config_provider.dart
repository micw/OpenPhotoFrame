import 'package:flutter/foundation.dart';

import '../models/slide_background.dart';

abstract class ConfigProvider extends ChangeNotifier {
  Future<void> load();
  Future<void> save();
  
  // Source settings
  String get activeSourceType;
  set activeSourceType(String value);
  Map<String, dynamic> getSourceConfig(String type);
  void setSourceConfig(String type, Map<String, dynamic> config);
  
  // Slideshow settings
  int get slideDurationSeconds; // How long each slide is shown
  set slideDurationSeconds(int value);
  
  int get transitionDurationMs; // Fade transition duration
  set transitionDurationMs(int value);

  SlideBackground get slideBackground;
  set slideBackground(SlideBackground value);

  // Sync settings
  int get syncIntervalMinutes; // 0 = disabled, otherwise interval in minutes
  set syncIntervalMinutes(int value);
  
  bool get deleteOrphanedFiles; // Delete local files not on server
  set deleteOrphanedFiles(bool value);
  
  DateTime? get lastSuccessfulSync; // Timestamp of last successful sync
  set lastSuccessfulSync(DateTime? value);
  
  // Android specific settings
  bool get autostartOnBoot; // Start app when device boots (Android only)
  set autostartOnBoot(bool value);
  
  bool get keepAliveEnabled; // Keep app running with foreground service (Android only)
  set keepAliveEnabled(bool value);

  // Auto-update settings (GitHub releases; opt-in, not for Play Store)
  bool get autoUpdateEnabled; // Periodically check GitHub for new releases
  set autoUpdateEnabled(bool value);

  bool get autoUpdateSilent; // Install silently without prompt (requires Device Owner)
  set autoUpdateSilent(bool value);

  String? get autoUpdateSkippedVersion; // Version the user chose to skip
  set autoUpdateSkippedVersion(String? value);

  DateTime? get autoUpdateLastCheck; // Timestamp of last update check
  set autoUpdateLastCheck(DateTime? value);

  // Clock display settings
  bool get showClock; // Show clock overlay
  set showClock(bool value);
  
  String get clockSize; // 'small', 'medium', 'large'
  set clockSize(String value);
  
  String get clockPosition; // 'bottomRight', 'bottomLeft', 'topRight', 'topLeft'
  set clockPosition(String value);
  
  // Display schedule settings (day/night mode)
  bool get scheduleEnabled; // Enable day/night schedule
  set scheduleEnabled(bool value);
  
  int get dayStartHour; // Hour when day mode starts (0-23), default 8
  set dayStartHour(int value);
  
  int get dayStartMinute; // Minute when day mode starts (0-59), default 0
  set dayStartMinute(int value);
  
  int get nightStartHour; // Hour when night mode starts (0-23), default 22
  set nightStartHour(int value);
  
  int get nightStartMinute; // Minute when night mode starts (0-59), default 0
  set nightStartMinute(int value);

  int? get fridaySaturdayNightStartHour; // Null = use regular night start time
  set fridaySaturdayNightStartHour(int? value);

  int? get fridaySaturdayNightStartMinute; // Null = use regular night start time
  set fridaySaturdayNightStartMinute(int? value);
  
  bool get useNativeScreenOff; // Use Device Admin lockNow() for true screen off (Android)
  set useNativeScreenOff(bool value);

  // black Screen in Darkness
  bool get darkScreenEnabled; // Enable dark screen in darkness
  set darkScreenEnabled(bool value);

  int get darkScreenThreshold; // Threshold for dark screen
  set darkScreenThreshold(int value);

  int get darkScreenOffset; // Offset for hysteresis
  set darkScreenOffset(int value);

  int get darkScreenOnDelay; // Delay for screen on on light
  set darkScreenOnDelay(int value);

  int get darkScreenOffDelay; // Delay for screen off on darkness
  set darkScreenOffDelay(int value);

  // Custom photo directory (for "local folder" mode)
  String? get customPhotoPath; // null = use internal app folder, otherwise external path
  set customPhotoPath(String? value);
  
  // Photo info overlay settings
  bool get showPhotoInfo; // Show photo info overlay (date, location)
  set showPhotoInfo(bool value);
  
  String get photoInfoPosition; // 'bottomRight', 'bottomLeft', 'topRight', 'topLeft'
  set photoInfoPosition(String value);
  
  String get photoInfoSize; // 'small', 'medium', 'large'
  set photoInfoSize(String value);
  
  bool get useScriptFontForMetadata; // Use handwritten script font (Rouge Script) for metadata
  set useScriptFontForMetadata(bool value);
  
  // Geocoding settings
  bool get geocodingEnabled; // Enable reverse geocoding for GPS coordinates
  set geocodingEnabled(bool value);
  
  // Screen orientation settings
  // Values: 'auto', 'portraitUp', 'portraitDown', 'landscapeLeft', 'landscapeRight'
  String get screenOrientation;
  set screenOrientation(String value);
}
