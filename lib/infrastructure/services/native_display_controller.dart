import 'dart:io';
import 'package:screen_brightness/screen_brightness.dart';
import '../../domain/interfaces/display_controller.dart';
import 'native_screen_control_service.dart';

/// Android operations needed to arm a wake-up before a native lock.
class ScreenAlarm {
  const ScreenAlarm();

  Future<bool> hasAdmin() => NativeScreenControlService.isDeviceAdminEnabled();
  Future<bool> schedule(DateTime time) => NativeScreenControlService.scheduleWakeUp(time);
  Future<bool> lock() => NativeScreenControlService.turnScreenOff();
  Future<bool> cancel() => NativeScreenControlService.cancelScheduledWakeUp();
  Future<bool> wake() => NativeScreenControlService.wakeScreenNow();
}

/// Generic off means minimum brightness. Only [sleepUntil] may lock Android,
/// and only after AlarmManager has accepted the corresponding wake-up.
class NativeDisplayController implements DisplayController {
  final ScreenBrightness _screenBrightness;
  final ScreenAlarm _alarm;
  
  DisplayMode _currentMode = DisplayMode.normal;
  double _dimmedBrightness = 0.1;
  bool _deviceAdminEnabled = false;
  bool _nativeSleep = false;
  bool get hasScheduledWake => _nativeSleep;
  
  NativeDisplayController({
    ScreenBrightness? screenBrightness,
    ScreenAlarm alarm = const ScreenAlarm(),
  }) : _alarm = alarm,
       _screenBrightness = screenBrightness ?? ScreenBrightness() {
    _checkDeviceAdmin();
  }
  
  Future<void> _checkDeviceAdmin() async {
    _deviceAdminEnabled = await _alarm.hasAdmin();
    print('📺 Device Admin enabled: $_deviceAdminEnabled');
  }
  
  @override
  DisplayMode get currentMode => _currentMode;
  
  @override
  double get dimmedBrightness => _dimmedBrightness;
  
  @override
  set dimmedBrightness(double value) {
    _dimmedBrightness = value.clamp(0.0, 1.0);
  }
  
  @override
  bool get supportsScreenOff => _deviceAdminEnabled;
  
  /// Refresh the Device Admin status.
  Future<void> refreshDeviceAdminStatus() async {
    await _checkDeviceAdmin();
  }
  
  /// Request Device Admin permission.
  Future<void> requestDeviceAdmin() async {
    await NativeScreenControlService.requestDeviceAdmin();
  }
  
  /// Check if Device Admin is currently enabled.
  bool get isDeviceAdminEnabled => _deviceAdminEnabled;
  
  @override
  Future<DisplayControlResult> setMode(DisplayMode mode) async {
    switch (mode) {
      case DisplayMode.normal:
        return _setNormalMode();
      case DisplayMode.dimmed:
        return _setDimmedMode();
      case DisplayMode.off:
        await _alarm.cancel();
        _nativeSleep = false;
        return _setOffMode();
    }
  }
  
  Future<DisplayControlResult> _setNormalMode() async {
    print('📺 Setting mode: NORMAL');
    
    if (_nativeSleep) {
      await _alarm.cancel();
      await _alarm.wake();
      _nativeSleep = false;
    }

    // Reset brightness to system
    try {
      if (_isPlatformSupported) {
        await _screenBrightness.resetApplicationScreenBrightness();
      }
      _currentMode = DisplayMode.normal;
      return const DisplayControlResult.success(actualBrightness: null);
    } catch (e) {
      return DisplayControlResult.failure('Failed to reset brightness: $e');
    }
  }
  
  Future<DisplayControlResult> _setDimmedMode() async {
    print('📺 Setting mode: DIMMED (brightness: $_dimmedBrightness)');
    
    try {
      if (_isPlatformSupported) {
        await _screenBrightness.setApplicationScreenBrightness(_dimmedBrightness);
      }
      _currentMode = DisplayMode.dimmed;
      return DisplayControlResult.success(actualBrightness: _dimmedBrightness);
    } catch (e) {
      return DisplayControlResult.failure('Failed to set dimmed mode: $e');
    }
  }
  
  Future<DisplayControlResult> _setOffMode() async {
    print('📺 Setting mode: OFF (Device Admin: $_deviceAdminEnabled)');
    
    // Fallback: set brightness to 0
    try {
      if (_isPlatformSupported) {
        await _screenBrightness.setApplicationScreenBrightness(0.0);
      }
      _currentMode = DisplayMode.off;
      return const DisplayControlResult.success(actualBrightness: 0.0);
    } catch (e) {
      return DisplayControlResult.failure('Failed to set off mode: $e');
    }
  }
  
  Future<DisplayControlResult>? _pendingSleep;
  DateTime? _pendingTime;

  /// Lifecycle and schedule callbacks can request sleep in the same frame.
  /// Share one lock permission per deadline, serializing changed deadlines.
  Future<DisplayControlResult> sleepUntil(DateTime wakeTime) {
    final pending = _pendingSleep;
    if (pending != null) {
      if (_pendingTime == wakeTime) return pending;
      return pending.then((_) => sleepUntil(wakeTime));
    }
    _pendingTime = wakeTime;
    return _pendingSleep = _sleep(wakeTime).whenComplete(() {
      _pendingSleep = null;
      _pendingTime = null;
    });
  }

  Future<DisplayControlResult> _sleep(DateTime wakeTime) async {
    print('📺 Sleeping until: $wakeTime');
    
    await _checkDeviceAdmin();
    if (!_deviceAdminEnabled) return setMode(DisplayMode.off);
    if (!await _alarm.schedule(wakeTime)) {
      // Do not cancel an existing alarm on a failed replacement.
      _nativeSleep = false;
      return _setOffMode();
    }
    if (!await _alarm.lock()) {
      // Android cancels its own failed lock. A stale/duplicate request must
      // not cancel another activity's successfully armed wake-up.
      _nativeSleep = false;
      return _setOffMode();
    }
    _nativeSleep = true;
    _currentMode = DisplayMode.off;
    return const DisplayControlResult.success(actualBrightness: 0.0);
  }

  /// Explicit recovery also works after process death, with no Dart state.
  Future<void> wakeNow() async {
    await _alarm.cancel();
    await _alarm.wake();
    _nativeSleep = false;
    await _setNormalMode();
  }

  @override
  Future<DisplayControlResult> setBrightness(double brightness) async {
    final clampedBrightness = brightness.clamp(0.0, 1.0);
    
    if (clampedBrightness == 0.0) {
      return setMode(DisplayMode.off);
    }
    
    try {
      if (_isPlatformSupported) {
        await _screenBrightness.setApplicationScreenBrightness(clampedBrightness);
      }
      
      if (clampedBrightness <= _dimmedBrightness) {
        _currentMode = DisplayMode.dimmed;
      } else {
        _currentMode = DisplayMode.normal;
      }
      
      return DisplayControlResult.success(actualBrightness: clampedBrightness);
    } catch (e) {
      return DisplayControlResult.failure('Failed to set brightness: $e');
    }
  }
  
  @override
  Future<double> getCurrentBrightness() async {
    if (!_isPlatformSupported) {
      return 1.0;
    }
    
    try {
      final appBrightness = await _screenBrightness.application;
      if (appBrightness >= 0) {
        return appBrightness;
      }
      return await _screenBrightness.system;
    } catch (e) {
      return 1.0;
    }
  }
  
  bool get _isPlatformSupported {
    return Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
  }
  
  @override
  void dispose() {
    if (_isPlatformSupported && _currentMode != DisplayMode.normal) {
      _screenBrightness.resetApplicationScreenBrightness();
    }
    // A scheduled wake belongs to Android, not the current Flutter activity.
  }
}
