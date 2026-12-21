import 'dart:io';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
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
import 'add_photos_screen.dart';
import '../widgets/upload_status_pill.dart';
import '../../infrastructure/services/photo_upload_server.dart';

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
  
  // Display off state for black overlay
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
  DateTime? _nightAwakeSince;
  bool _nightTouched = false;
  bool _overlayOpen = false;

  Future<void> _applyScheduleState() async {
    final config = context.read<ConfigProvider>();
    if (!config.scheduleEnabled) return;
    
    final now = DateTime.now();
    // Clock not set (no internet after a power cut): the time of day is
    // unknown, so never turn the screen off. Night mode resumes once the
    // clock has been set from the network.
    if (now.year < 2026) {
      print('📺 Clock not set (year ${now.year}), schedule paused');
      if (_isDisplayOff) await _restoreDisplay();
      return;
    }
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
    
    if (isNight && !_isDisplayOff) {
      // Switch to night mode (screen off)
      print('📺 Switching to NIGHT mode (screen off), wake at $nextTransition');
      
      if (config.useNativeScreenOff && nativeController != null) {
        await nativeController.sleepUntil(nextTransition);
      } else {
        await displayController.setMode(DisplayMode.off);
      }
      if (mounted) setState(() => _isDisplayOff = true);
      _nightTouched = false;
      // Free decoded photos for the night
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      
    } else if (!isNight && _isDisplayOff) {
      // Switch to day mode (screen on)
      print('📺 Switching to DAY mode (screen on)');
      
      if (nativeController != null) {
        await nativeController.wakeNow();
      } else {
        await displayController.setMode(DisplayMode.normal);
      }
      if (mounted) setState(() => _isDisplayOff = false);
    } else if (isNight && _isDisplayOff && config.useNativeScreenOff && nativeController != null && NativeScreenControlService.isSupported) {
      // Night mode, but something woke the screen (a touch on the power button,
      // another app, a restart). Let it be used for a few minutes, then turn
      // the screen off again so the frame never stays lit all night.
      final screenOn = await NativeScreenControlService.isScreenOn();
      if (!screenOn) {
        if (_nightAwakeSince != null && mounted) {
          setState(() => _nightAwakeSince = null);
        }
      } else {
        if (_nightAwakeSince == null) {
          // Someone woke the frame at night: show the photos (not a black
          // screen) and say that it will turn itself off again.
          if (mounted) setState(() => _nightAwakeSince = DateTime.now());
          _startTimer();
        }
        final awakeFor = DateTime.now().difference(_nightAwakeSince ?? DateTime.now());
        // If nobody touches the frame it was not a person who woke it (a
        // restart or another app did): go dark again after 2 minutes.
        // A touch means someone is using it: allow 10 minutes.
        final limit = (_nightTouched || _overlayOpen) ? const Duration(minutes: 10) : const Duration(minutes: 2);
        if (awakeFor >= limit) {
          _nightTouched = false;
          print('📺 Screen was woken during the night - turning it off again');
          if (mounted) setState(() => _nightAwakeSince = null);
          await nativeController.sleepUntil(nextTransition);
        }
      }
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
    // Built-in "add photos" page for phones on the same Wi-Fi
    PhotoUploadServer.instance.start();
    PhotoUploadServer.instance.received.addListener(_onPhotoReceived);
    PhotoUploadServer.instance.onBatchEnd = () {
      _receivedTimer?.cancel();
      _showReceived(0);
    };
    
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
    // While the screen is off (night mode) do not load new photos. Nothing is
    // drawn then, so every photo loaded would stay in memory; over a night
    // that used up all memory about every two hours and Android restarted
    // everything, which also lit the screen.
    if (_isDisplayOff && _nightAwakeSince == null) return;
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

  // ---- Confirmation when photos arrive from a phone ----
  Timer? _receivedTimer;
  Timer? _bannerTimer;
  int _receivedBatch = 0;
  String? _banner;
  bool _addPhotosOpen = false;

  void _onPhotoReceived() {
    _receivedBatch++;
    _receivedTimer?.cancel();
    // Wait until the phone has been quiet for a few seconds (end of a batch)
    // Fallback when the phone never says it has finished (page closed early)
    _receivedTimer = Timer(const Duration(seconds: 8), () => _showReceived(0));
  }

  void _showReceived(int tries) {
    if (!mounted) return;
    final path = PhotoUploadServer.instance.lastSavedPath;
    final service = context.read<PhotoService>();
    final entry = path == null ? null : service.showPhotoByPath(path);
    if (entry == null && tries < 25) {
      // Not in the photo list yet - try again shortly
      _receivedTimer = Timer(const Duration(milliseconds: 700), () => _showReceived(tries + 1));
      return;
    }
    final n = _receivedBatch;
    if (n == 0) return;
    _receivedBatch = 0;
    PhotoUploadServer.instance.resetStatus();
    if (_addPhotosOpen) Navigator.of(context).maybePop();
    if (entry != null) {
      _transitionTo(entry);
      _startTimer();
    }
    setState(() => _banner = n == 1 ? '1 new photo added' : '$n new photos added');
    _bannerTimer?.cancel();
    _bannerTimer = Timer(const Duration(seconds: 15), () {
      if (mounted) setState(() => _banner = null);
    });
  }

  void _openAddPhotos() {
    _overlayOpen = true;
    _addPhotosOpen = true;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const AddPhotosScreen()),
    ).then((_) {
      _overlayOpen = false;
      _addPhotosOpen = false;
      if (_nightAwakeSince != null) _nightAwakeSince = DateTime.now();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    });
  }

  /// True when a tap landed on the clock corner.
  bool _tapIsOnClock(Offset pos, Size size, ConfigProvider config) {
    if (!config.showClock) return false;
    final right = config.clockPosition.endsWith('Right');
    final bottom = config.clockPosition.startsWith('bottom');
    final inX = right ? pos.dx > size.width * 0.70 : pos.dx < size.width * 0.30;
    final inY = bottom ? pos.dy > size.height * 0.68 : pos.dy < size.height * 0.32;
    return inX && inY;
  }

  void _openMenu() {
    showDialog<String>(
      context: context,
      barrierColor: Colors.black54,
      builder: (ctx) {
        Widget btn(String label, IconData icon, String value, Color color) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: ElevatedButton.icon(
                onPressed: () => Navigator.of(ctx).pop(value),
                icon: Icon(icon, size: 44),
                label: Text(label, style: const TextStyle(fontSize: 34)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 44, vertical: 34),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                ),
              ),
            );
        // Close by itself so the frame never stays stuck on a menu
        Future.delayed(const Duration(seconds: 15), () {
          if (ctx.mounted && Navigator.of(ctx).canPop()) Navigator.of(ctx).maybePop();
        });
        return Dialog(
          backgroundColor: const Color(0xFF10141B),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
          child: Padding(
            padding: const EdgeInsets.all(36),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    btn('Add photos', Icons.add_photo_alternate_outlined, 'add', const Color(0xFF3B82F6)),
                    btn('Wi-Fi', Icons.wifi, 'wifi', const Color(0xFF263042)),
                    btn('Settings', Icons.settings_outlined, 'settings', const Color(0xFF263042)),
                  ],
                ),
                if (_currentPhoto != null) ...[
                  const SizedBox(height: 22),
                  TextButton.icon(
                    onPressed: () => Navigator.of(ctx).pop('remove'),
                    icon: const Icon(Icons.delete_outline, size: 30, color: Color(0xFF8896B5)),
                    label: const Text('Remove this photo',
                        style: TextStyle(fontSize: 26, color: Color(0xFF8896B5))),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    ).then((v) {
      if (!mounted) return;
      if (v == 'add') _openAddPhotos();
      if (v == 'settings') _openSettings();
      if (v == 'wifi') const MethodChannel('frame/system').invokeMethod('openWifi').catchError((_) => null);
      if (v == 'remove') _removeCurrentPhoto();
    });
  }

  /// Takes the photo on screen out of the slideshow after a yes. The file is
  /// moved to a hidden .removed folder beside it, so it can be brought back.
  Future<void> _removeCurrentPhoto() async {
    final photo = _currentPhoto;
    if (photo == null) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black54,
      builder: (ctx) {
        Future.delayed(const Duration(seconds: 20), () {
          if (ctx.mounted && Navigator.of(ctx).canPop()) Navigator.of(ctx).maybePop(false);
        });
        return AlertDialog(
          backgroundColor: const Color(0xFF10141B),
          title: const Text('Remove this photo from the frame?',
              style: TextStyle(fontSize: 32, color: Color(0xFFF2F5FA))),
          content: const Text('It will stop showing in the slideshow.',
              style: TextStyle(fontSize: 24, color: Color(0xFFC3CBDB))),
          actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Remove', style: TextStyle(fontSize: 26, color: Color(0xFFFFB4A8))),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF3B82F6),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
              ),
              child: const Text('Keep it', style: TextStyle(fontSize: 26)),
            ),
          ],
        );
      },
    );
    if (ok != true || !mounted) return;
    try {
      final f = photo.file;
      final bin = Directory('${f.parent.path}/.removed');
      if (!await bin.exists()) await bin.create(recursive: true);
      await f.rename('${bin.path}/${f.uri.pathSegments.last}');
      print('Removed photo ${f.path}');
    } catch (e) {
      print('Remove failed: $e');
    }
    if (mounted) _nextSlide();
  }

  void _openSettings() {
    _timer?.cancel(); // Stop auto-advance while in settings
    _overlayOpen = true;
    
    Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const SettingsScreen()),
    ).then((_) {
      _overlayOpen = false;
      if (_nightAwakeSince != null) _nightAwakeSince = DateTime.now();
      // Restore immersive mode after returning from settings
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      
      // Re-apply configured screen orientation
      final config = context.read<ConfigProvider>();
      SystemChrome.setPreferredOrientations(_getDeviceOrientations(config.screenOrientation));
      
      // Restart timer when returning from settings
      _startTimer();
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
    PhotoUploadServer.instance.received.removeListener(_onPhotoReceived);
    _receivedTimer?.cancel();
    _bannerTimer?.cancel();
    _scheduleSubscription?.cancel();
    _scheduleTimer?.cancel();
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
              screenSize: _screenSize!,
              blurBorders: config.blurBorders,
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

          // 2a. Live progress while a phone is sending photos
          if (_banner == null)
            const Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: EdgeInsets.only(top: 36),
                child: UploadStatusPill(),
              ),
            ),

          // 2b. "New photos added" confirmation
          if (_banner != null)
            Align(
              alignment: Alignment.topCenter,
              child: Container(
                margin: const EdgeInsets.only(top: 36),
                padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 18),
                decoration: BoxDecoration(
                  color: const Color(0xFF1F9D55),
                  borderRadius: BorderRadius.circular(48),
                  boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16)],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.check_circle, color: Colors.white, size: 48),
                    const SizedBox(width: 16),
                    Text(_banner!, style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w600, color: Colors.white)),
                  ],
                ),
              ),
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
                if (_nightAwakeSince != null) {
                  _nightAwakeSince = DateTime.now();
                  _nightTouched = true;
                }
                
                if (_tapIsOnClock(details.globalPosition, MediaQuery.of(context).size, config)) {
                  print("Action: Tap Clock -> Add photos");
                  _openAddPhotos();
                } else if (dx > width * 0.75) {
                  print("Action: Tap Next");
                  _manualNavigation(true); // Right 25% -> Next
                } else if (dx < width * 0.25) {
                  print("Action: Tap Previous");
                  _manualNavigation(false); // Left 25% -> Previous
                } else {
                  print("Action: Open Menu");
                  _openMenu();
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
          if (_isDisplayOff && _nightAwakeSince != null && _banner == null)
            Align(
              alignment: Alignment.bottomLeft,
              child: Container(
                margin: const EdgeInsets.all(36),
                padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
                decoration: BoxDecoration(color: Colors.black.withOpacity(0.6), borderRadius: BorderRadius.circular(36)),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.nightlight_round, color: Colors.white, size: 34),
                    SizedBox(width: 12),
                    Text('Night mode: the screen turns itself off again in a few minutes',
                        style: TextStyle(fontSize: 28, color: Colors.white)),
                  ],
                ),
              ),
            ),
          if (_isDisplayOff && _nightAwakeSince == null)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(color: Colors.black),
              ),
            ),
        ],
      ),
    );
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
