import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/interfaces/config_provider.dart';

/// Shared by playback and automatic sync. Does not control the physical display.
class PowerPause extends ValueNotifier<bool> {
  static const _channel = EventChannel('io.github.micw.openphotoframe/battery');
  static const _key = 'battery_protection_low';
  final ConfigProvider _config;
  final Stream<dynamic> Function() _events;
  final _log = Logger('PowerPause');
  SharedPreferences? _prefs;
  StreamSubscription<dynamic>? _subscription;
  Timer? _startup;
  bool _low = false;
  bool? _plugged;
  num? _percent;
  bool _listening = false;

  PowerPause(this._config, {Stream<dynamic> Function()? events})
    : _events = events ?? _channel.receiveBroadcastStream,
      super(false) {
    if (events != null || Platform.isAndroid) {
      _config.addListener(_configure);
      _configure();
    }
  }

  void _configure() {
    final enabled = _config.batteryProtection || _config.pauseUnplugged;
    if (!enabled) {
      _stop();
      _setLow(false);
      value = false;
    } else if (!_listening) {
      _listening = true;
      // Do not start a decode or sync before the sticky snapshot. A missing
      // platform channel must not leave the frame paused indefinitely.
      value = true;
      _startup = Timer(const Duration(seconds: 3), () => value = false);
      _listen();
    } else if (_startup == null) {
      _evaluate();
    }
  }

  Future<void> _listen() async {
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (error) {
      _log.warning('Battery state unavailable', error);
    }
    if (!_listening || _subscription != null) return;
    _low = _prefs?.get(_key) == true;
    _subscription = _events().listen(
      (event) {
        if (event == null) return; // No sticky snapshot: leave the timeout armed.
        _startup?.cancel();
        _startup = null;
        _percent = event['percent'] as num?;
        _plugged = event['plugged'] as bool?;
        _evaluate();
      },
      onError: (Object error) {
        _log.warning('Battery monitor unavailable', error);
        value = false;
      },
    );
  }

  void _evaluate() {
    // External power does not mean the battery is gaining charge.
    final percent = _percent;
    _setLow(
      _config.batteryProtection &&
          (percent == null ? _low : percent <= 20 || (_low && percent < 40)),
    );
    value = _low || (_config.pauseUnplugged && _plugged == false);
  }

  void _setLow(bool low) {
    if (_low == low) return;
    _low = low;
    _prefs?.setBool(_key, low).catchError((Object error) {
      _log.warning('Could not persist battery state', error);
      return false;
    });
  }

  void _stop() {
    _listening = false;
    _startup?.cancel();
    _startup = null;
    _subscription?.cancel();
    _subscription = null;
  }

  @override
  void dispose() {
    _config.removeListener(_configure);
    _stop();
    super.dispose();
  }
}
