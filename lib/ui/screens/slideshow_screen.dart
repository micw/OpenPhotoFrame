import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:light_sensor/light_sensor.dart';
import '../../l10n/app_localizations.dart';
import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/display_controller.dart';
import '../../domain/interfaces/metadata_provider.dart';
import '../../infrastructure/services/photo_service.dart';
import '../../infrastructure/services/native_display_controller.dart';
import '../../infrastructure/services/native_screen_control_service.dart';
import '../../infrastructure/services/geocoding_service.dart';
import '../../infrastructure/services/keep_alive_service.dart';
import '../../domain/models/photo_entry.dart';
import '../widgets/photo_slide.dart';
import '../widgets/clock_overlay.dart';
import '../widgets/photo_info_overlay.dart';
import '../../infrastructure/services/json_config_service.dart';
import 'settings_screen.dart';

final _log = Logger('SlideshowScreen');
final _geocodingService = GeocodingService();

/// Convert screen orientation setting to DeviceOrientation list
List<DeviceOrientation> _getDeviceOrientations(String orientation) {
  switch (orientation) {
    case 'portraitUp':
      return [DeviceOrientation.portraitUp];
    case 'portraitDown':
      return [DeviceOrientation.portraitDown];
    case 'landscapeLeft':
      return [DeviceOrientation.landscapeLeft];
    case 'landscapeRight':
      return [DeviceOrientation.landscapeRight];
    case 'auto':
    default:
      return DeviceOrientation.values; // All orientations
  }
}

class SlideshowScreen extends StatefulWidget {
  const SlideshowScreen({
    super.key,
    this.initialConfigLoadResult = const ConfigLoadResult.clean(),
  });

  final ConfigLoadResult initialConfigLoadResult;

  @override
  State<SlideshowScreen> createState() => _SlideshowScreenState();
}

class _SlideshowScreenState extends State<SlideshowScreen> with TickerProviderStateMixin, WidgetsBindingObserver {
  PhotoEntry? _currentPhoto;
  Timer? _timer;
  bool _isLoading = true;
  StreamSubscription? _photosSubscription;
  
  // App lifecycle state
  bool _isPaused = false;
  
  // Custom Stack for Transitions
  final List<_SlideItem> _slides = [];
  
  // Transaction ID to cancel outdated transitions
  int _transitionId = 0;
  
  // Screen size for optimized image loading
  Size? _screenSize;

  // Display schedule
  StreamSubscription? _scheduleSubscription;
  Timer? _scheduleTimer;
  bool _scheduleWasEnabled = false; // Track previous state for detecting changes

  // Sensor based dark screen options
  int _sensorValue = 1000;
  StreamSubscription? _lightSubscription;
  Timer? _lightUpdateTimer;
  late bool _darkScreenEnabled;
  late int _darkThreshold;
  late int _lightThreshold;
  late int _darkScreenOnDelay;
  late int _darkScreenOffDelay;
  Timer? _darkScreenHysteresisTimer;

  // Display off state for black overlay
  bool _scheduleWantsDark = false;
  bool _sensorWantsDark = false;
  bool _isDisplayOff = false;

  // Current photo location name (from geocoding)
  String? _currentLocationName;

  @override
  void initState() {
    super.initState();
    // Register lifecycle observer
    WidgetsBinding.instance.addObserver(this);
    
    // Apply configured screen orientation
    final config = context.read<ConfigProvider>();
    SystemChrome.setPreferredOrientations(_getDeviceOrientations(config.screenOrientation));
    
    // Keep screen on (Safe implementation for Linux/Dev)
    _enableWakelock();
    
    // Initialize Service
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initService();
      _initKeepAliveService();
      _initLightSensor();
      _showStartupConfigNoticeIfNeeded();
      // Schedule init is now handled reactively in build() via _updateDisplaySchedule()
    });
  }

  void _showStartupConfigNoticeIfNeeded() {
    if (!mounted || !widget.initialConfigLoadResult.requiresUserNotice) {
      return;
    }

    final message = _buildStartupConfigNoticeMessage();
    if (message == null) {
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 10),
      ),
    );
  }

  String? _buildStartupConfigNoticeMessage() {
    final isGerman = Localizations.localeOf(context).languageCode == 'de';

    switch (widget.initialConfigLoadResult.state) {
      case ConfigLoadState.clean:
        return null;
      case ConfigLoadState.recoveredFromBackup:
        return isGerman
            ? 'Konfiguration war defekt. Das Backup wurde gelesen. Die Anwendung startet mit der letzten gespeicherten Version.'
            : 'The config was corrupted. The backup was loaded. The app started with the last saved version.';
      case ConfigLoadState.resetToDefaults:
        return isGerman
            ? 'Konfiguration war defekt. Kein lesbares Backup gefunden. Die Anwendung startet unkonfiguriert.'
            : 'The config was corrupted. No readable backup was found. The app started unconfigured.';
    }
  }
  
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
        _pauseSlideshow();
        break;
      case AppLifecycleState.resumed:
        // Always re-check schedule when app comes to foreground
        // This is critical for wake-ups where activity might already be running
        final config = context.read<ConfigProvider>();
        if (config.scheduleEnabled) {
          _applyScheduleState();
        }
        
        // Resume slideshow if it was paused
        _resumeSlideshow();
        break;
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        // App is being terminated or hidden, do nothing special
        break;
    }
  }
  
  /// Pause slideshow when app goes to background
  void _pauseSlideshow() {
    // Don't pause if already paused or if display is off (night mode)
    if (_isPaused || _isDisplayOff) return;
    _isPaused = true;
    
    print('⏸️ App paused - stopping timers and wakelock');
    _timer?.cancel();
    _scheduleTimer?.cancel();
    WakelockPlus.disable();
  }
  
  /// Resume slideshow when app comes back to foreground
  void _resumeSlideshow() {
    if (!_isPaused) return;
    _isPaused = false;
    
    print('▶️ App resumed - restarting timers and wakelock');
    _enableWakelock();
    
    // Restart slideshow timer if we have photos
    if (_currentPhoto != null) {
      _startTimer();
    }
    
    // IMPORTANT: Always re-apply schedule state when resuming
    // This ensures correct state after wake-ups (even if timer hasn't fired yet)
    final config = context.read<ConfigProvider>();
    if (config.scheduleEnabled) {
      _applyScheduleState();
      _scheduleTimer?.cancel();
      _scheduleTimer = Timer.periodic(const Duration(minutes: 1), (_) {
        _applyScheduleState();
      });
    }
  }

  /// Update display schedule based on config settings.
  /// Called from build() to react to config changes.
  void _updateDisplaySchedule(ConfigProvider config) {
    final scheduleEnabled = config.scheduleEnabled;
    
    // Detect state change
    if (scheduleEnabled != _scheduleWasEnabled) {
      print('📺 Schedule enabled changed: $_scheduleWasEnabled -> $scheduleEnabled');
      _scheduleWasEnabled = scheduleEnabled;
      
      if (scheduleEnabled) {
        // Schedule was just enabled - start timer
        print('📺 Display schedule enabled: Day ${config.dayStartHour}:${config.dayStartMinute.toString().padLeft(2, '0')}, Night ${config.nightStartHour}:${config.nightStartMinute.toString().padLeft(2, '0')}');
        
        // Cancel any existing timer
        _scheduleTimer?.cancel();
        
        // Check initial state and apply
        _applyScheduleState();
        
        // Check every minute for schedule changes
        _scheduleTimer = Timer.periodic(const Duration(minutes: 1), (_) {
          _applyScheduleState();
        });
      } else {
        // Schedule was just disabled - stop timer and restore display
        print('📺 Display schedule disabled');
        _scheduleTimer?.cancel();
        _scheduleTimer = null;
        
        // Restore display to normal if it was off
        if (_isDisplayOff) {
          _restoreDisplay();
        }
      }
    }
  }
  
  /// Restore display to normal mode
  Future<void> _restoreDisplay() async {
    final displayController = context.read<DisplayController>();
    final nativeController = displayController is NativeDisplayController 
        ? displayController 
        : null;
    
    print('📺 Restoring display to normal');
    if (nativeController != null) {
      await nativeController.wakeNow();
    } else {
      await displayController.setMode(DisplayMode.normal);
    }
    if (mounted) setState(() => _isDisplayOff = false);
  }
  
  /// Apply current schedule state (day/night) based on time
  Future<void> _applyScheduleState() async {
    final config = context.read<ConfigProvider>();
    if (!config.scheduleEnabled) return;
    
    final now = DateTime.now();
    final dayStart = DateTime(now.year, now.month, now.day, config.dayStartHour, config.dayStartMinute);
    final nightStart = _effectiveNightStartFor(now, config);
    
    // Determine if we're in day or night mode
    bool isNight;
    DateTime nextTransition;
    
    if (nightStart.isAfter(dayStart)) {
      // Normal case: day is before night (e.g., 8:00 - 22:00)
      isNight = now.isBefore(dayStart) || !now.isBefore(nightStart);
      if (isNight) {
        // We're in night mode, next transition is day start
        nextTransition = now.isBefore(dayStart) ? dayStart : dayStart.add(const Duration(days: 1));
      } else {
        // We're in day mode, next transition is night start
        nextTransition = nightStart;
      }
    } else {
      // Inverted case: night starts before day (e.g., 22:00 - 8:00 next day)
      isNight = !now.isBefore(nightStart) && now.isBefore(dayStart);
      if (isNight) {
        nextTransition = dayStart;
      } else {
        nextTransition = nightStart;
      }
    }
    
    final displayController = context.read<DisplayController>();
    final nativeController = displayController is NativeDisplayController 
        ? displayController 
        : null;

    _scheduleWantsDark = isNight;

    if (isNight && !_isDisplayOff) {
      // Switch to night mode (screen off)
      print('📺 Switching to NIGHT mode (screen off), wake at $nextTransition');
      
      if (config.useNativeScreenOff && nativeController != null) {
        await nativeController.sleepUntil(nextTransition);
      } else {
        await displayController.setMode(DisplayMode.off);
      }
      if (mounted) setState(() => _isDisplayOff = true);

    } else if (!isNight && _isDisplayOff && !_sensorWantsDark) {
      // Switch to day mode (screen on)
      print('📺 Switching to DAY mode (screen on)');
      
      if (nativeController != null) {
        await nativeController.wakeNow();
      } else {
        await displayController.setMode(DisplayMode.normal);
      }
      if (mounted) setState(() => _isDisplayOff = false);
    } else if (!isNight && !_isDisplayOff && NativeScreenControlService.isSupported) {
      // Day mode and we think display is on - verify actual screen state.
      // This handles the case where the app was restarted after a crash
      // and _isDisplayOff is false (default) but the screen is actually off.
      final screenOn = await NativeScreenControlService.isScreenOn();
      if (!screenOn) {
        print('📺 Screen is physically off but should be on (e.g. after crash) - waking up');
        if (nativeController != null) {
          await nativeController.wakeNow();
        } else {
          await displayController.setMode(DisplayMode.normal);
        }
      }
    }
  }

  DateTime _effectiveNightStartFor(DateTime date, ConfigProvider config) {
    final hasFridaySaturdayOverride = config.fridaySaturdayNightStartHour != null &&
        config.fridaySaturdayNightStartMinute != null;
    final useFridaySaturdayOverride = hasFridaySaturdayOverride &&
        (date.weekday == DateTime.friday || date.weekday == DateTime.saturday);

    final hour = useFridaySaturdayOverride
        ? config.fridaySaturdayNightStartHour!
        : config.nightStartHour;
    final minute = useFridaySaturdayOverride
        ? config.fridaySaturdayNightStartMinute!
        : config.nightStartMinute;

    return DateTime(date.year, date.month, date.day, hour, minute);
  }

  Future<void> _enableWakelock() async {
    try {
      await WakelockPlus.enable();
    } catch (e) {
      print("Wakelock not supported or failed on this platform (ignoring): $e");
    }
  }

  Future<void> _initService() async {
    final service = context.read<PhotoService>();
    
    // Listen for updates (photo list changed due to sync or directory change)
    _photosSubscription = service.onPhotosChanged.listen((_) {
      if (mounted) {
        final photoService = context.read<PhotoService>();
        
        // Only react if the current photo is no longer in the list
        // This handles: directory change, photo deleted
        // This ignores: new photos added via sync (current photo still valid)
        if (_currentPhoto != null && photoService.containsPhoto(_currentPhoto!)) {
          // Current photo still exists - do nothing, keep displaying it
          return;
        }
        
        // Current photo is gone (or we have none) - try to get a new one
        final next = photoService.nextPhoto();
        if (next != null) {
          _transitionTo(next);
          _startTimer();
        } else if (_currentPhoto != null) {
          // No photos available anymore - show empty state
          setState(() {
            _currentPhoto = null;
            _isLoading = false;
          });
        }
      }
    });

    await service.initialize();
    
    // Initial check
    final firstPhoto = service.nextPhoto();
    if (mounted) {
      if (firstPhoto != null) {
        _transitionTo(firstPhoto);
        _startTimer();
      } else {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _startTimer() {
    _timer?.cancel();
    final config = context.read<ConfigProvider>();
    final slideDuration = Duration(seconds: config.slideDurationSeconds);
    _timer = Timer.periodic(slideDuration, (timer) {
      _nextSlide();
    });
  }

  void _nextSlide() {
    final service = context.read<PhotoService>();
    final photo = service.nextPhoto();
    
    if (photo != null && photo.file.path != _currentPhoto?.file.path) {
      _transitionTo(photo);
    }
  }

  void _manualNavigation(bool forward) {
    _timer?.cancel(); // Stop auto-advance
    
    final service = context.read<PhotoService>();
    final photo = forward ? service.nextPhoto() : service.previousPhoto();
    
    if (photo != null) {
      // Slide direction: next = slide from right, previous = slide from left
      _transitionTo(photo, slideDirection: forward ? SlideDirection.right : SlideDirection.left);
    }
    
    // Restart timer after interaction
    _startTimer();
  }

  void _openSettings() {
    _timer?.cancel(); // Stop auto-advance while in settings

    //Cancel dark screen timers and restore the screen
    _darkScreenHysteresisTimer?.cancel();
    _lightSubscription?.cancel();
    _lightUpdateTimer?.cancel();
    _restoreDisplay();

    Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const SettingsScreen()),
    ).then((_) {
      // Restore immersive mode after returning from settings
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      
      // Re-apply configured screen orientation
      final config = context.read<ConfigProvider>();
      SystemChrome.setPreferredOrientations(_getDeviceOrientations(config.screenOrientation));
      
      // Restart timer when returning from settings
      _startTimer();
      _updateLightSensor(config); // sensor config must be updated
      _initLightSensor(); // restart sensor screen subscription and timers
      _applyDisplayState(); // update the display state
    });
  }

  Future<void> _transitionTo(PhotoEntry photo, {SlideDirection? slideDirection}) async {
    // Increment transaction ID - this invalidates any pending transitions
    final myTransitionId = ++_transitionId;
    
    // Ensure we have screen size (might not be available on first call)
    if (_screenSize == null) {
      // Fallback: use a reasonable default until MediaQuery is available
      _screenSize = const Size(1920, 1080);
    }
    
    // Preload the image before starting the transition
    // Use ResizeImage for faster decoding on slower devices
    final imageProvider = PhotoSlide.createOptimizedProvider(photo.file, _screenSize!);
    try {
      await _preloadImage(imageProvider);
    } catch (e) {
      print('Failed to preload image: $e');
      // Continue anyway - the image might still load
    }

    // Check if this transition is still valid (not superseded by a newer one)
    if (!mounted || myTransitionId != _transitionId) {
      return; // A newer transition was started, abort this one
    }

    // Force all existing slides to 100% opacity immediately
    // This ensures that if a slide is mid-animation, it becomes fully visible
    // so the new slide can cleanly fade in over it.
    for (var slide in _slides) {
      if (slide.controller.isAnimating) {
        slide.controller.stop();
      }
      slide.controller.value = 1.0;
    }

    // Create controller for new slide
    // Slide animation is faster (300ms) than fade (configurable)
    final config = context.read<ConfigProvider>();
    final duration = slideDirection != null
        ? const Duration(milliseconds: 300)
        : Duration(milliseconds: config.transitionDurationMs);
    
    final controller = AnimationController(
      vsync: this,
      duration: duration,
    );

    final newItem = _SlideItem(
      photo: photo,
      controller: controller,
      slideDirection: slideDirection,
    );

    // Log EXIF metadata when displaying a photo
    _logPhotoMetadata(photo);

    setState(() {
      _isLoading = false;
      _currentPhoto = photo;
      _slides.add(newItem);
    });

    // Start animation
    controller.forward().then((_) {
      // When finished, remove all slides below this one to save memory
      if (mounted && _slides.contains(newItem)) {
        setState(() {
          while (_slides.first != newItem) {
            _slides.first.controller.dispose();
            _slides.removeAt(0);
          }
        });
      }
    });
  }

  /// Loads EXIF metadata lazily and logs it
  Future<void> _logPhotoMetadata(PhotoEntry photo) async {
    final config = context.read<ConfigProvider>();
    
    // Reset location name for new photo
    if (mounted) {
      setState(() => _currentLocationName = null);
    }
    
    // Load EXIF data lazily if not already loaded
    if (!photo.exifLoaded) {
      try {
        final metadataProvider = context.read<MetadataProvider>();
        final exif = await metadataProvider.getExifMetadata(photo.file);
        photo.setExifMetadata(
          captureDate: exif.captureDate,
          latitude: exif.location?.latitude,
          longitude: exif.location?.longitude,
        );
        // Trigger rebuild to show updated EXIF data in overlay
        if (mounted) setState(() {});
      } catch (e) {
        _log.warning('Failed to load EXIF for ${photo.file.path}: $e');
        photo.setExifMetadata(); // Mark as loaded (with no data)
      }
    }
    
    final fileName = photo.file.path.split('/').last;
    final buffer = StringBuffer('Displaying: $fileName');
    
    buffer.write(' | File date: ${photo.date}');
    
    if (photo.hasCaptureDate) {
      buffer.write(' | Capture date: ${photo.captureDate}');
    }
    
    if (photo.hasLocation) {
      buffer.write(' | GPS: (${photo.latitude!.toStringAsFixed(4)}, ${photo.longitude!.toStringAsFixed(4)})');
      
      // Reverse geocode only if enabled in settings
      if (config.geocodingEnabled) {
        _geocodingService.getLocationName(photo.latitude!, photo.longitude!).then((location) {
          if (location != null) {
            _log.info('Location: $location');
            // Update UI with location name
            if (mounted && _currentPhoto == photo) {
              setState(() => _currentLocationName = location);
            }
          }
        });
      }
    }
    
    _log.info(buffer.toString());
  }

  /// Preloads an image and waits for it to be fully decoded
  Future<void> _preloadImage(ImageProvider provider) {
    final completer = Completer<void>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        completer.complete();
        stream.removeListener(listener);
      },
      onError: (error, stackTrace) {
        completer.completeError(error, stackTrace);
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }

  @override
  void dispose() {
    // Remove lifecycle observer
    WidgetsBinding.instance.removeObserver(this);
    
    // Remove config listener
    try {
      context.read<ConfigProvider>().removeListener(_onConfigChanged);
    } catch (e) {
      // Ignore if context is already disposed
    }
    
    // Stop Keep Alive service if it was running
    KeepAliveService.stopService();
    
    _timer?.cancel();
    _photosSubscription?.cancel();
    _scheduleSubscription?.cancel();
    _scheduleTimer?.cancel();
    _lightSubscription?.cancel();
    _lightUpdateTimer?.cancel();
    _darkScreenHysteresisTimer?.cancel();
    for (var slide in _slides) {
      slide.controller.dispose();
    }
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Cache screen size for optimized image loading
    // IMPORTANT: Use physical pixels (multiply by devicePixelRatio)
    final mediaQuerySize = MediaQuery.of(context).size;
    final devicePixelRatio = MediaQuery.of(context).devicePixelRatio;
    final physicalSize = Size(
      mediaQuerySize.width * devicePixelRatio,
      mediaQuerySize.height * devicePixelRatio,
    );
    if (_screenSize != physicalSize) {
      if (kDebugMode) {
        print('Screen size changed: ${_screenSize?.width?.toInt()}x${_screenSize?.height?.toInt()} -> ${physicalSize.width.toInt()}x${physicalSize.height.toInt()} (logical: ${mediaQuerySize.width.toInt()}x${mediaQuerySize.height.toInt()}, dpr: $devicePixelRatio)');
      }
      _screenSize = physicalSize;
    }
    final config = context.watch<ConfigProvider>();
    
    // React to schedule config changes
    _updateDisplaySchedule(config);

    _updateLightSensor(config);

    if (_isLoading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (_slides.isEmpty) {
      return Scaffold(
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _openSettings,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.photo_library_outlined, size: 64, color: Colors.white54),
                SizedBox(height: 16),
                Text(
                  AppLocalizations.of(context)!.noPhotosFound,
                  style: TextStyle(color: Colors.white, fontSize: 20),
                ),
                SizedBox(height: 8),
                Text(
                  AppLocalizations.of(context)!.tapCenterToOpenSettings,
                  style: TextStyle(color: Colors.white54, fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Content Layer (Custom Stack)
          ..._slides.map((slide) {
            final child = PhotoSlide(
              key: ValueKey(slide.photo.file.path),
              photo: slide.photo,
              background: config.slideBackground,
              screenSize: _screenSize!,
            );
            
            // Use slide animation for manual navigation, fade for auto-advance
            if (slide.slideDirection != null) {
              // Slide from right (next) or left (previous)
              final beginOffset = slide.slideDirection == SlideDirection.right
                  ? const Offset(1.0, 0.0)  // Start from right
                  : const Offset(-1.0, 0.0); // Start from left
              
              return SlideTransition(
                position: Tween<Offset>(
                  begin: beginOffset,
                  end: Offset.zero,
                ).animate(CurvedAnimation(
                  parent: slide.controller,
                  curve: Curves.easeOutCubic,
                )),
                child: child,
              );
            } else {
              // Fade transition for auto-advance
              return FadeTransition(
                opacity: slide.controller,
                child: child,
              );
            }
          }).toList(),

          // 2. Clock Overlay
          if (config.showClock)
            ClockOverlay(
              key: ValueKey('clock_${config.clockSize}_${config.clockPosition}'),
              size: config.clockSize,
              position: config.clockPosition,
            ),

          // 3. Photo Info Overlay
          if (config.showPhotoInfo && _currentPhoto != null)
            PhotoInfoOverlay(
              key: ValueKey('photo_info_${_currentPhoto!.file.path}_${config.photoInfoPosition}_${config.photoInfoSize}_${config.useScriptFontForMetadata}'),
              photo: _currentPhoto!,
              position: config.photoInfoPosition,
              size: config.photoInfoSize,
              locationName: config.geocodingEnabled ? _currentLocationName : null,
              useScriptFont: config.useScriptFontForMetadata,
            ),

          // 4. Touch Layer (Invisible, on top)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (details) {
                final width = MediaQuery.of(context).size.width;
                final dx = details.globalPosition.dx;
                print("Tap detected at x=$dx (Screen width: $width)");
                
                if (dx > width * 0.75) {
                  print("Action: Tap Next");
                  _manualNavigation(true); // Right 25% -> Next
                } else if (dx < width * 0.25) {
                  print("Action: Tap Previous");
                  _manualNavigation(false); // Left 25% -> Previous
                } else {
                  print("Action: Open Settings");
                  _openSettings();
                }
              },
              onHorizontalDragEnd: (details) {
                final velocity = details.primaryVelocity!;
                print("Drag ended with velocity: $velocity");
                
                if (velocity < 0) {
                  print("Action: Swipe Left -> Next");
                  _manualNavigation(true); // Swipe Left -> Next
                } else if (velocity > 0) {
                  print("Action: Swipe Right -> Previous");
                  _manualNavigation(false); // Swipe Right -> Previous
                }
              },
            ),
          ),
          
          // 5. Black overlay when display is "off" (for LCD displays)
          // Uses IgnorePointer so touch events pass through to the layer below
          if (_isDisplayOff)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(color: Colors.black),
              ),
            ),
        ],
      ),
    );
  }

  void _updateLightSensor(ConfigProvider config) {
    _darkScreenEnabled = config.darkScreenEnabled;
    _darkThreshold = config.darkScreenThreshold;
    _lightThreshold = _darkThreshold + config.darkScreenOffset;
    _darkScreenOnDelay = config.darkScreenOnDelay;
    _darkScreenOffDelay = config.darkScreenOffDelay;
  }

  Future<void> _initLightSensor() async {
    if(_darkScreenEnabled) {
      final hasSensor = await LightSensor.hasSensor();
      if (!hasSensor) return;

      _lightSubscription = LightSensor.luxStream().listen((lux) {
        _sensorValue = lux; // lightweight subscription
      });

      _lightUpdateTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        _applyLightValue();
      });
    }
  }

  void _applyLightValue() {
    // See what the desired value for _sensorWantsDark would be
    bool newValue;
    if (_sensorValue < _darkThreshold) {
      newValue = true;
    } else if (_sensorValue > _lightThreshold) {
      newValue = false;
    } else {
      return; // Hysteresis - do nothing
    }

    // Is this different from the current state?
    if (newValue != _sensorWantsDark) {
      // If the timer is null assign a new timer
      _darkScreenHysteresisTimer ??= Timer(Duration(
          seconds: newValue ? _darkScreenOffDelay : _darkScreenOnDelay), () {
        _darkScreenHysteresisTimer = null;
        _sensorWantsDark = newValue;
        _applyDisplayState();
      });
    } else {
      // If this is the current state and there is a timer stop it
      if(_darkScreenHysteresisTimer != null) {
        _darkScreenHysteresisTimer?.cancel();
        _darkScreenHysteresisTimer = null;
      }
    }
  }

  void _applyDisplayState() {
    final shouldBeOff = _scheduleWantsDark || (_sensorWantsDark && _darkScreenEnabled);

    if (shouldBeOff == _isDisplayOff || !mounted) return;

    if (shouldBeOff) {
      final displayController = context.read<DisplayController>();
      displayController.setMode(DisplayMode.off);
      setState(() => _isDisplayOff = true);
    } else {
      _restoreDisplay();
    }
  }

  /// Initialize Keep Alive service based on config
  Future<void> _initKeepAliveService() async {
    final config = context.read<ConfigProvider>();
    if (config.keepAliveEnabled) {
      await KeepAliveService.startService();
    }
    
    // Listen to config changes to start/stop service
    config.addListener(_onConfigChanged);
  }

  /// Handle config changes for Keep Alive service
  void _onConfigChanged() {
    final config = context.read<ConfigProvider>();
    final shouldRun = config.keepAliveEnabled;
    
    // Start or stop service based on config
    if (shouldRun) {
      KeepAliveService.startService();
    } else {
      KeepAliveService.stopService();
    }
  }
}

class _SlideItem {
  final PhotoEntry photo;
  final AnimationController controller;
  final SlideDirection? slideDirection; // null = fade, left/right = slide

  _SlideItem({required this.photo, required this.controller, this.slideDirection});
}

/// Direction for slide animation
enum SlideDirection { left, right }
