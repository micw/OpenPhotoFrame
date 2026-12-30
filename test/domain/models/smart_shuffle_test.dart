import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/smart_shuffle.dart';

void main() {
  test('each allowed combination decays smoothly toward the same baseline', () {
    for (final strength in SmartShuffle.strengths) {
      for (final days in SmartShuffle.durations) {
        final curve = SmartShuffle(strength: strength, durationDays: days);
        final bonus = strength - 1;
        expect(curve.weightAt(-1), strength);
        expect(curve.weightAt(0), strength);
        expect(curve.weightAt(days / 2), closeTo(1 + bonus * 0.1, 1e-10));
        expect(
          curve.weightAt(days.toDouble()),
          closeTo(1 + bonus * 0.01, 1e-10),
        );
        expect(curve.weightAt(days * 2.0), closeTo(1 + bonus * 0.0001, 1e-10));
        expect(curve.weightAt(100000), 1);
      }
    }
  });

  test('the default curve uses elapsed time with no plateau or cutoff', () {
    const curve = SmartShuffle();
    expect(curve.weightAt(0), 20);
    expect(curve.weightAt(0.5), lessThan(20));
    expect(curve.weightAt(15), closeTo(2.9, 1e-10));
    expect(curve.weightAt(30), closeTo(1.19, 1e-10));
    expect(curve.weightAt(31), greaterThan(1));
    expect(curve.weightAt(31), lessThan(curve.weightAt(30)));
  });
}
