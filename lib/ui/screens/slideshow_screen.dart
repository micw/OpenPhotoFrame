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
import '../../domain/models/display_schedule.dart';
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
    this.now = DateTime.now,
    this.initialConfigLoadResult = const ConfigLoadResult.clean(),
  });

  final ConfigLoadResult initialConfigLoadResult;
  final DateTime Function() now;

  @override
  State<SlideshowScreen> createState() => _SlideshowScreenState();
}

class _SlideshowScreenState extends State<SlideshowScreen> with TickerProviderStateMixin, WidgetsBindingObserver {
  PhotoEntry? _currentPhoto;
  Timer? _timer;
  bool _isLoading = true;
  StreamSubscription? _photosSubscription;
  
  // App lifecycle state
  late final ConfigProvider _config;
  late final ValueListenable<bool>? _powerPause;
  bool get _powerPaused => _powerPause?.value ?? false;
  bool _foreground = false;
  bool _inSettings = false;
  bool _playing = false;
  bool _recheckDeviceAlbum = false;
  
  // Custom Stack for Transitions
  final List<_SlideItem> _slides = [];
  
  // Transaction ID to cancel outdated transitions
  int _transitionId = 0;
  PhotoEntry? _pendingPhoto;
  
  // Screen size for optimized image loading
  Size? _screenSize;

  // Display schedule
  Timer? _scheduleTimer;
  DateTime? _wakeAt;
  bool _nativeSleep = false;
  bool _nativeLocked = false;
  bool? _wakeHeld;
  Future<void> _displayUpdate = Future.value();

  bool get _isNight => _wakeAt != null;

  // A timer or a completed load can run before the boundary timer does.
  bool get _canPlay => mounted && _playing && !_powerPaused &&
      !DisplaySchedule.at(_config, widget.now()).isNight;

  // Current photo location name (from geocoding)
  String? _currentLocationName;

  @override
  void initState() {
    super.initState();
    // Register lifecycle observer
    WidgetsBinding.instance.addObserver(this);
    
    // Apply configured screen orientation
    _config = context.read<ConfigProvider>();
    SystemChrome.setPreferredOrientations(_getDeviceOrientations(_config.screenOrientation));
    _powerPause = context.read<PhotoService>().powerPause;
    _powerPause?.addListener(_onPowerChanged);
    _config.addListener(_onConfigChanged);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _refreshSchedule();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _initService();
      _initKeepAliveService();
      _showStartupConfigNoticeIfNeeded();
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
    
    _foreground = state == AppLifecycleState.resumed;
    // Android may suspend timers even with the settings route on top.
    if (_foreground) context.read<PhotoService>().recheckAutoSync();
    _refreshSchedule();
  }

  void _refreshSchedule() {
    _scheduleTimer?.cancel();
    // Native sleep can itself pause Android. Keep the wake check alive in
    // that case, but never start playback until the app really resumes.
    // A settings route opened over a dim display still needs the morning
    // wake (or schedule disable), but must never trigger a new sleep.
    if ((!_inSettings || _isNight) && (_foreground || _nativeLocked)) {
      final now = widget.now();
      final schedule = DisplaySchedule.at(_config, now);
      final next = schedule.nextTransition;
      if (next != null && (_foreground || schedule.isNight)) {
        final delay = next.difference(now);
        const minute = Duration(minutes: 1);
        // Also notice wall-clock changes, without drifting past a boundary.
        _scheduleTimer = Timer(delay < minute ? delay : minute, _refreshSchedule);
      }
      if (!_inSettings || !schedule.isNight) {
        _applyDisplay(schedule.isNight ? next : null);
      }
    }
    _refreshPlayback();
  }

  void _onPowerChanged() {
    // Never call a physical wake or override an armed sleep from a battery event.
    setState(() {
      if (_powerPaused) {
        _clearSlides();
        _currentPhoto = null;
        _isLoading = true;
      }
    });
    _refreshPlayback();
  }

  void _refreshPlayback() {
    _updateWakelock();
    final play = _foreground && !_inSettings && !_isNight && !_powerPaused &&
        !DisplaySchedule.at(_config, widget.now()).isNight && _photosSubscription != null;
    // A cold start may finish scanning while playback is still suspended.
    if (!play && (_isNight || !_foreground || _inSettings || _powerPaused) &&
        _config.activeSourceType == 'device_photos') {
      _recheckDeviceAlbum = true;
    }
    if (play == _playing) return;
    _playing = play;
    if (!play) {
      _timer?.cancel();
      _transitionId++;
      _pendingPhoto = null;
      if (_recheckDeviceAlbum) {
        setState(() {
          _clearSlides();
          _currentPhoto = null;
        });
      }
      return;
    }
    if (_recheckDeviceAlbum) {
      _recheckDeviceAlbum = false;
      // Access or album membership may have changed while we were away.
      // Clear cached entries synchronously before selecting another slide.
      context.read<PhotoService>().recheckDeviceAlbum();
    }
    // Android may have suspended the Dart timer during native sleep.
    context.read<PhotoService>().recheckAutoSync();
    // Changes while suspended were ignored. Resolve the visible photo
    // against the current repository once, even if it is now empty.
    _photosChanged(resuming: true);
  }

  void _applyDisplay(DateTime? wakeAt) {
    final native = wakeAt != null && _config.useNativeScreenOff;
    if (wakeAt != _wakeAt || native != _nativeSleep) {
      setState(() {
        _wakeAt = wakeAt;
        _nativeSleep = native;
        _nativeLocked = false;
        if (_isNight) {
          _clearSlides();
          _currentPhoto = null;
          _isLoading = true;
        }
      });
      // Serialize hardware operations: if sleep completes late, restore
      // the display afterwards rather than racing the two commands.
      _displayUpdate = _displayUpdate.then((_) async {
        if (!mounted || wakeAt != _wakeAt || native != _nativeSleep) return;
        final display = context.read<DisplayController>();
        if (wakeAt == null) {
          await _wakeDisplay(display);
        } else if (native && display is NativeDisplayController) {
          final result = await display.sleepUntil(wakeAt);
          if (!mounted || wakeAt != _wakeAt || !_nativeSleep) return;
          _nativeLocked = result.success && display.hasScheduledWake;
          // lockNow can deliver paused before this Future completes.
          _refreshSchedule();
        } else {
          await display.setMode(DisplayMode.off);
        }
      }).catchError((Object error, StackTrace stack) {
        _log.warning('Display update failed', error, stack);
      });
    } else if (!_isNight && !_powerPaused && _config.scheduleEnabled && NativeScreenControlService.isSupported) {
      _checkPhysicalDisplay();
    }
  }

  Future<void> _checkPhysicalDisplay() async {
    // On restart after a crash, the physical screen may still be off.
    if (await NativeScreenControlService.isScreenOn()) return;
    if (!mounted || !_foreground || _inSettings || _isNight || _powerPaused || !_config.scheduleEnabled) return;
    await _wakeDisplay(context.read<DisplayController>());
  }

  Future<void> _wakeDisplay(DisplayController display) async {
    if (display is NativeDisplayController) {
      await display.wakeNow();
    } else {
      await display.setMode(DisplayMode.normal);
    }
  }

  Future<void> _updateWakelock() async {
    // A black/dim overlay has no alarm to wake the device after OS sleep.
    final hold = _foreground && !_nativeLocked && !_powerPaused;
    if (_wakeHeld == hold) return;
    _wakeHeld = hold;
    try {
      await WakelockPlus.toggle(enable: hold);
    } catch (e) {
      _wakeHeld = null;
      _log.warning('Wakelock unavailable: $e');
    }
  }

  Future<void> _initService() async {
    final service = context.read<PhotoService>();
    
    await service.initialize();
    if (!mounted) return;

    _photosSubscription = service.onPhotosChanged.listen((_) => _photosChanged());
    _refreshSchedule();
  }

  void _photosChanged({bool resuming = false}) {
    if (!_canPlay) return;
    final service = context.read<PhotoService>();
    final current = _currentPhoto;
    final latest = current == null ? null : service.photoAtPath(current.file.path);
    if (current != null && identical(current, latest)) {
      if (resuming) {
        _startTimer();
        // A result received while inactive or in settings was discarded.
        if (!current.exifLoaded ||
            (current.hasLocation && _config.geocodingEnabled && _currentLocationName == null)) {
          _loadMetadata(_slides.last, locationOnly: current.exifLoaded);
        }
      }
      // A pending photo may have disappeared even if the visible one survived.
      if (_pendingPhoto != null && !service.containsPhoto(_pendingPhoto!)) {
        _transitionId++;
        _pendingPhoto = null;
      }
      return;
    }
    if (current == null && _pendingPhoto != null && service.containsPhoto(_pendingPhoto!)) return;
    _startTimer();
    _nextSlide(replacement: latest);
  }

  void _startTimer() {
    _timer?.cancel();
    final config = context.read<ConfigProvider>();
    final slideDuration = Duration(seconds: config.slideDurationSeconds);
    _timer = Timer.periodic(slideDuration, (timer) {
      if (_pendingPhoto == null) _nextSlide();
    });
  }

  Future<void> _nextSlide({SlideDirection? slideDirection, PhotoEntry? replacement}) async {
    if (!_canPlay) return;
    final service = context.read<PhotoService>();
    final id = ++_transitionId;
    final failedPaths = <String>{};
    var candidate = replacement;
    var backwards = slideDirection == SlideDirection.left;
    while (true) {
      candidate ??= backwards
          ? service.previousPhoto(failedPaths: failedPaths)
          : service.nextPhoto(failedPaths: failedPaths, currentPath: _currentPhoto?.file.path);
      // Even the last visible slide may have vanished before a watcher update.
      final photo = candidate ?? _currentPhoto;
      candidate = null;
      if (photo == null ||
          (identical(photo, _currentPhoto) && !service.containsPhoto(photo)) ||
          !failedPaths.add(photo.file.path)) {
        if (!backwards) break;
        // History and the current slide are unusable. Try unvisited photos
        // without retrying any failed path or restarting the history search.
        backwards = false;
        continue;
      }
      _pendingPhoto = photo;
      final loaded = await _preloadImage(photo, id);
      if (!_canPlay || id != _transitionId) return;
      if (!loaded || !service.containsPhoto(photo)) continue;

      _pendingPhoto = null;
      if (!identical(photo, _currentPhoto)) {
        service.confirmDisplay(photo);
        _transitionTo(photo, slideDirection: slideDirection);
      }
      return;
    }

    _pendingPhoto = null;
    _timer?.cancel();
    setState(() {
      _clearSlides();
      _currentPhoto = null;
      _isLoading = false;
    });
  }

  void _manualNavigation(bool forward) {
    if (!_canPlay) return;
    _startTimer();
    _nextSlide(slideDirection: forward ? SlideDirection.right : SlideDirection.left);
  }

  void _openSettings() {
    if (_inSettings || !_foreground) return;
    _inSettings = true;
    _refreshSchedule();
    
    Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const SettingsScreen()),
    ).then((_) {
      if (!mounted) return;
      _inSettings = false;
      // Restore immersive mode after returning from settings
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      
      // Re-apply configured screen orientation
      final config = context.read<ConfigProvider>();
      SystemChrome.setPreferredOrientations(_getDeviceOrientations(config.screenOrientation));
      
      _refreshSchedule();
    });
  }

  void _keepLatestSlide() {
    while (_slides.length > 1) {
      _slides.removeAt(0).controller.dispose();
    }
  }

  void _transitionTo(PhotoEntry photo, {SlideDirection? slideDirection}) {
    // Setting value cancels an interrupted animation and its completion
    // callback. Retire the older slide now and fully reveal the outgoing one.
    _keepLatestSlide();
    if (_slides.isNotEmpty) _slides.last.controller.value = 1.0;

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

    setState(() {
      _isLoading = false;
      _currentPhoto = photo;
      _currentLocationName = null;
      _slides.add(newItem);
    });
    _loadMetadata(newItem);

    // Start animation
    controller.forward().then((_) {
      if (!mounted || _slides.length < 2 || _slides.last != newItem) return;
      setState(_keepLatestSlide);
    });
  }

  void _loadMetadata(_SlideItem slide, {bool locationOnly = false}) {
    // A quick resume may precede the original request's completion.
    if (slide.loadingMetadata) return;
    slide.loadingMetadata = true;
    final pending = locationOnly ? _resolveLocation(slide) : _logPhotoMetadata(slide);
    pending.whenComplete(() => slide.loadingMetadata = false);
  }

  bool _isActiveSlide(_SlideItem slide) =>
      _canPlay && _slides.isNotEmpty && _slides.last == slide;

  /// Loads EXIF metadata lazily and logs it
  Future<void> _logPhotoMetadata(_SlideItem slide) async {
    final photo = slide.photo;

    // Load EXIF data lazily if not already loaded
    if (!photo.exifLoaded) {
      try {
        final metadataProvider = context.read<MetadataProvider>();
        final exif = await metadataProvider.getExifMetadata(photo.file);
        if (!_isActiveSlide(slide)) return;
        photo.setExifMetadata(
          captureDate: exif.captureDate,
          latitude: exif.location?.latitude,
          longitude: exif.location?.longitude,
        );
        // Trigger rebuild to show updated EXIF data in overlay
        if (mounted) setState(() {});
      } catch (e) {
        if (!_isActiveSlide(slide)) return;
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
    }
    _log.info(buffer.toString());
    if (photo.hasLocation && _config.geocodingEnabled) {
      await _resolveLocation(slide);
    }
  }

  Future<void> _resolveLocation(_SlideItem slide) async {
    final photo = slide.photo;
    final geocoder = context.read<GeocodingService?>() ?? _geocodingService;
    final location = await geocoder.getLocationName(photo.latitude!, photo.longitude!);
    if (!_isActiveSlide(slide)) return;
    if (location != null && _config.geocodingEnabled) {
      _log.info('Location: $location');
      setState(() => _currentLocationName = location);
    }
  }

  Future<bool> _preloadImage(PhotoEntry photo, int id) async {
    try {
      final provider = PhotoSlide.createOptimizedProvider(photo, _screenSize!);
      final exists = await photo.file.exists();
      if (!mounted || !_canPlay || id != _transitionId) return false;
      if (!exists) {
        // A watcher can miss deletion and reuse the entry after re-download.
        // Evict the resized frame, not just the underlying FileImage.
        await provider.evict();
        return false;
      }
      // Retention does not schedule a frame to release a precache listener.
      if (identical(photo, _currentPhoto)) return true;
      var loaded = true;
      // Keep the decoded frame alive until the slide has built its Images.
      await precacheImage(provider, context, onError: (error, stack) {
        loaded = false;
        _log.warning('Skipping unreadable photo: ${photo.file.path}', error, stack);
      });
      return loaded;
    } catch (error, stack) {
      _log.warning('Skipping unavailable photo: ${photo.file.path}', error, stack);
      return false;
    }
  }

  void _clearSlides() {
    for (final slide in _slides) {
      slide.controller.dispose();
    }
    _slides.clear();
  }

  @override
  void dispose() {
    // Remove lifecycle observer
    WidgetsBinding.instance.removeObserver(this);
    
    _powerPause?.removeListener(_onPowerChanged);
    _config.removeListener(_onConfigChanged);

    // Stop Keep Alive service if it was running
    KeepAliveService.stopService();
    
    _timer?.cancel();
    _photosSubscription?.cancel();
    _scheduleTimer?.cancel();
    _clearSlides();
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
    
    if (_isNight) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            final x = details.globalPosition.dx / mediaQuerySize.width;
            if (x >= 0.25 && x <= 0.75) _openSettings();
          },
        ),
      );
    }

    if (_powerPaused) {
      final strings = AppLocalizations.of(context)!;
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: TextButton.icon(
            onPressed: _openSettings,
            icon: const Icon(Icons.battery_saver_outlined),
            label: Text(strings.powerPausedSettings),
          ),
        ),
      );
    }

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
              twelveHour: config.clock12Hour,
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

  }

  void _onConfigChanged() {
    _refreshSchedule();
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
  bool loadingMetadata = false;
  final AnimationController controller;
  final SlideDirection? slideDirection; // null = fade, left/right = slide

  _SlideItem({required this.photo, required this.controller, this.slideDirection});
}

/// Direction for slide animation
enum SlideDirection { left, right }
