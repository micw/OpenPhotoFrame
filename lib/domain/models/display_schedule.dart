import '../interfaces/config_provider.dart';

/// The display period at a local wall-clock instant.
class DisplaySchedule {
  final bool isNight;
  final DateTime? nextTransition;

  const DisplaySchedule._(this.isNight, this.nextTransition);

  factory DisplaySchedule.at(ConfigProvider config, DateTime now) {
    if (!config.scheduleEnabled) return const DisplaySchedule._(false, null);

    // Rebuild local calendar dates rather than adding 24 hours across DST.
    // The Friday/Saturday override belongs to the date being evaluated, so
    // midnight itself can change the state if the hours switch order.
    bool? current;
    for (var offset = 0; offset <= 7; offset++) {
      final date = DateTime(now.year, now.month, now.day + offset);
      final override =
          (date.weekday == DateTime.friday ||
              date.weekday == DateTime.saturday) &&
          config.fridaySaturdayNightStartHour != null &&
          config.fridaySaturdayNightStartMinute != null;
      final day = DateTime(
        date.year,
        date.month,
        date.day,
        config.dayStartHour,
        config.dayStartMinute,
      );
      final night = DateTime(
        date.year,
        date.month,
        date.day,
        override ? config.fridaySaturdayNightStartHour! : config.nightStartHour,
        override
            ? config.fridaySaturdayNightStartMinute!
            : config.nightStartMinute,
      );

      bool nightAt(DateTime time) => night.isAfter(day)
          ? time.isBefore(day) || !time.isBefore(night)
          : !time.isBefore(night) && time.isBefore(day);

      current ??= nightAt(now);
      for (final boundary in [date, day, night]..sort()) {
        if (boundary.isAfter(now) && nightAt(boundary) != current) {
          return DisplaySchedule._(current, boundary);
        }
      }
    }
    // Equal day and night starts all week mean continuous daylight.
    return const DisplaySchedule._(false, null);
  }
}
