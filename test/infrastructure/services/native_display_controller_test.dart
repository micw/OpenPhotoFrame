import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/display_controller.dart';
import 'package:open_photo_frame/infrastructure/services/native_display_controller.dart';

class _Alarm implements ScreenAlarm {
  final calls = <String>[];
  bool admin = true;
  bool allowed = true;
  Completer<bool>? scheduling;
  bool canLock = true;

  @override
  Future<bool> hasAdmin() async => admin;
  @override
  Future<bool> schedule(DateTime time) async {
    calls.add('schedule');
    return scheduling?.future ?? allowed;
  }

  @override
  Future<bool> lock() async {
    calls.add('lock');
    return canLock;
  }

  @override
  Future<bool> cancel() async {
    calls.add('cancel');
    return true;
  }

  @override
  Future<bool> wake() async {
    calls.add('wake');
    return true;
  }
}

void main() {
  late _Alarm alarm;
  late NativeDisplayController display;
  final morning = DateTime(2030, 1, 1, 8);
  setUp(() {
    alarm = _Alarm();
    display = NativeDisplayController(alarm: alarm);
  });

  test('dim-only requests cannot lock even with admin privileges', () async {
    await display.setMode(DisplayMode.off);
    await display.setBrightness(0);
    await display.setMode(DisplayMode.normal);
    expect(alarm.calls, ['cancel', 'cancel']);
    expect(display.hasScheduledWake, isFalse);
  });

  test('no alarm permission means dimming without a lock', () async {
    alarm.allowed = false;
    await display.sleepUntil(morning);
    expect(alarm.calls, ['schedule']);
    expect(display.currentMode, DisplayMode.off);
    expect(display.hasScheduledWake, isFalse);
  });

  test('revoked admin falls back without scheduling or locking', () async {
    alarm.admin = false;
    await display.sleepUntil(morning);
    expect(alarm.calls, ['cancel']);
    expect(display.hasScheduledWake, isFalse);
  });

  test('overlapping requests share the same scheduled wake and lock', () async {
    final pending = alarm.scheduling = Completer<bool>();
    final first = display.sleepUntil(morning);
    await Future<void>.delayed(Duration.zero);
    expect(alarm.calls, ['schedule']);
    final second = display.sleepUntil(morning);
    pending.complete(true);
    await Future.wait([first, second]);
    expect(alarm.calls, ['schedule', 'lock']);
    expect(display.hasScheduledWake, isTrue);
  });

  test('failed lock falls back without cancelling a different alarm', () async {
    alarm.canLock = false;
    await display.sleepUntil(morning);
    expect(alarm.calls, ['schedule', 'lock']);
    expect(display.hasScheduledWake, isFalse);
  });

  test('night alarm outlives the activity', () async {
    await display.sleepUntil(morning);
    expect(display.hasScheduledWake, isTrue);
    display.dispose();
    expect(alarm.calls, ['schedule', 'lock']);
  });

  test('explicit wake does not wake twice', () async {
    await display.sleepUntil(morning);
    await display.wakeNow();
    expect(alarm.calls, ['schedule', 'lock', 'cancel', 'wake']);
    expect(display.hasScheduledWake, isFalse);
    expect(display.currentMode, DisplayMode.normal);
  });
}
