import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/display_schedule.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';

void main() {
  late JsonConfigService config;
  setUp(() {
    config = JsonConfigService()
      ..scheduleEnabled = true
      ..dayStartHour = 8
      ..nightStartHour = 22;
  });
  tearDown(() => config.dispose());

  void check(DateTime now, bool night, DateTime? next) {
    final schedule = DisplaySchedule.at(config, now);
    expect(schedule.isNight, night, reason: '$now');
    expect(schedule.nextTransition, next, reason: '$now');
  }

  test('disabled and equal times are always day', () {
    config.scheduleEnabled = false;
    check(DateTime(2026, 3, 28, 23), false, null);
    config
      ..scheduleEnabled = true
      ..nightStartHour = 8;
    check(DateTime(2026, 3, 28, 23), false, null);
  });

  test('night is inclusive, day is exclusive; wake on the next local date', () {
    for (final month in [3, 10]) {
      final date = month == 3 ? 28 : 24; // European DST weekends in 2026
      final day = DateTime(2026, month, date + 1, 8);
      check(DateTime(2026, month, date, 22), true, day);
      check(DateTime(2026, month, date + 1, 7, 59), true, day);
      check(day, false, DateTime(2026, month, date + 1, 22));
    }
  });

  test('both override fields are required, only on Friday and Saturday', () {
    config.fridaySaturdayNightStartHour = 23;
    check(DateTime(2026, 1, 2, 22), true, DateTime(2026, 1, 3, 8));
    config.fridaySaturdayNightStartMinute = 15;
    for (final date in [2, 3]) {
      check(
        DateTime(2026, 1, date, 22),
        false,
        DateTime(2026, 1, date, 23, 15),
      );
      check(
        DateTime(2026, 1, date, 23, 15),
        true,
        DateTime(2026, 1, date + 1, 8),
      );
    }
    check(DateTime(2026, 1, 4, 22), true, DateTime(2026, 1, 5, 8));
  });

  test('inverted hours look ahead to the next date and its override', () {
    config
      ..nightStartHour = 4
      ..fridaySaturdayNightStartHour = 5
      ..fridaySaturdayNightStartMinute = 0;
    check(DateTime(2026, 1, 1, 8), false, DateTime(2026, 1, 2, 5));
    check(DateTime(2026, 1, 2, 5), true, DateTime(2026, 1, 2, 8));
    config.nightStartHour = 22;
    check(DateTime(2026, 1, 1, 23), true, DateTime(2026, 1, 2));
  });
}
