import 'dart:math' as math;

enum ShuffleTimeBasis { firstSeen, modified }

/// The age bonus before repeat protection. Age is elapsed time, not calendar
/// days: the bonus starts decaying immediately and 1% remains at durationDays.
class SmartShuffle {
  static const strengths = [2, 3, 5, 10, 15, 20, 30, 50, 100];
  static const durations = [1, 3, 7, 14, 30, 60, 90, 180, 365];

  final int strength;
  final int durationDays;
  final ShuffleTimeBasis timeBasis;

  const SmartShuffle({
    this.strength = 20,
    this.durationDays = 30,
    this.timeBasis = ShuffleTimeBasis.firstSeen,
  }) : assert(strength >= 1),
       assert(durationDays > 0);

  factory SmartShuffle.fromJson(Object? value) {
    const defaults = SmartShuffle();
    if (value is! Map) return defaults;
    final strength = value['strength'];
    final days = value['duration_days'];
    return SmartShuffle(
      timeBasis: value['time_basis'] == 'modified'
          ? ShuffleTimeBasis.modified
          : ShuffleTimeBasis.firstSeen,
      strength: strength is int && strengths.contains(strength)
          ? strength
          : defaults.strength,
      durationDays: days is int && durations.contains(days)
          ? days
          : defaults.durationDays,
    );
  }

  Map<String, Object> toJson() => {
    'time_basis': timeBasis == ShuffleTimeBasis.modified
        ? 'modified'
        : 'first_seen',
    'strength': strength,
    'duration_days': durationDays,
  };

  SmartShuffle copyWith({
    int? strength,
    int? durationDays,
    ShuffleTimeBasis? timeBasis,
  }) => SmartShuffle(
    timeBasis: timeBasis ?? this.timeBasis,
    strength: strength ?? this.strength,
    durationDays: durationDays ?? this.durationDays,
  );

  double weightAt(double ageDays) {
    if (ageDays <= 0) return strength.toDouble();
    return 1.0 + (strength - 1) * math.pow(0.01, ageDays / durationDays);
  }
}
