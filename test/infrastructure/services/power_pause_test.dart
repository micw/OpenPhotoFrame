import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/power_pause.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Config extends JsonConfigService {
  void changed() => notifyListeners();
}

void main() {
  late _Config config;
  late StreamController<Map<String, Object?>> events;
  late PowerPause power;
  PowerPause start() => PowerPause(config, events: () => events.stream);
  void send(num? percent, bool? plugged) =>
      events.add({'percent': percent, 'plugged': plugged});

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    config = _Config();
    events = StreamController.broadcast(sync: true);
    power = start();
  });
  tearDown(() {
    power.dispose();
    config.dispose();
    events.close();
  });

  testWidgets(
    'no monitoring by default; missing snapshot cannot block startup',
    (tester) async {
      expect(power.value, isFalse);
      expect(events.hasListener, isFalse);
      config
        ..pauseUnplugged = true
        ..changed();
      expect(power.value, isTrue);
      await tester.pump(const Duration(seconds: 4));
      expect(power.value, isFalse);
      send(90, false);
      expect(power.value, isTrue);
      config
        ..pauseUnplugged = false
        ..changed();
      expect(power.value, isFalse);
      expect(events.hasListener, isFalse);
    },
  );

  testWidgets('20/40 hysteresis survives restart and a weak charger', (
    tester,
  ) async {
    config
      ..batteryProtection = true
      ..changed();
    await tester.pump();
    send(21, false);
    expect(power.value, isFalse);
    send(20, true);
    expect(power.value, isTrue);
    await tester.pump();
    power.dispose();
    power = start();
    await tester.pump();
    send(39.9, true);
    expect(power.value, isTrue);
    send(null, true);
    expect(power.value, isTrue);
    send(40, false);
    expect(power.value, isFalse);
    power.dispose();
    power = start();
    await tester.pump();
    send(30, true);
    expect(power.value, isFalse);
  });

  testWidgets('unplugged and low battery are independent vetoes', (
    tester,
  ) async {
    config
      ..pauseUnplugged = true
      ..changed();
    await tester.pump();
    send(10, true);
    expect(power.value, isFalse);
    config
      ..batteryProtection = true
      ..changed();
    expect(power.value, isTrue);
    send(45, false);
    expect(power.value, isTrue);
    send(23, true);
    expect(power.value, isFalse);
    send(18, false);
    send(25, true);
    expect(power.value, isTrue);
    config
      ..batteryProtection = false
      ..changed();
    expect(power.value, isFalse);
    config
      ..batteryProtection = true
      ..changed();
    expect(power.value, isFalse);
  });
}
