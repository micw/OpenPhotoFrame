import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/ui/widgets/clock_overlay.dart';

void main() {
  testWidgets('the clock defaults to 24 hours and follows AM/PM boundaries', (
    tester,
  ) async {
    var now = DateTime(2026, 1, 1, 0, 5);
    Widget clock({bool twelveHour = false}) => Directionality(
      textDirection: TextDirection.ltr,
      child: ClockOverlay(
        size: 'large',
        position: 'bottomRight',
        twelveHour: twelveHour,
        now: () => now,
      ),
    );
    await tester.pumpWidget(clock());
    expect(find.text('00:05'), findsOneWidget);
    await tester.pumpWidget(clock(twelveHour: true));
    expect(find.text('12:05 AM'), findsOneWidget);
    for (final (hour, expected) in [
      (1, '1:05 AM'),
      (11, '11:05 AM'),
      (12, '12:05 PM'),
      (23, '11:05 PM'),
      (0, '12:05 AM'),
    ]) {
      now = DateTime(2026, 1, 1, hour, 5);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(expected), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
