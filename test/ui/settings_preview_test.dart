import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/widgets/clock_overlay.dart';
import 'package:open_photo_frame/ui/widgets/photo_info_overlay.dart';
import 'package:open_photo_frame/ui/widgets/settings_preview.dart';

Widget _preview({
  String language = 'en',
  bool clock = true,
  bool info = true,
  bool location = true,
  String infoPosition = 'topRight',
}) => MaterialApp(
  locale: Locale(language),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(3)),
    child: child!,
  ),
  home: Center(
    child: SizedBox(
      width: 200,
      height: 88,
      child: SettingsPreview(
        showClock: clock,
        clock12Hour: true,
        clockSize: 'large',
        clockPosition: 'topRight',
        showPhotoInfo: info,
        photoInfoSize: 'large',
        photoInfoPosition: infoPosition,
        useScriptFont: true,
        geocodingEnabled: location,
        previewLabel: language == 'de' ? 'Bildvorschau öffnen' : 'Open preview',
      ),
    ),
  ),
);

void main() {
  testWidgets('small preview follows locale, overlay and location settings', (
    tester,
  ) async {
    await tester.pumpWidget(
      _preview(language: 'de', infoPosition: 'bottomLeft'),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Bildvorschau öffnen'), findsOneWidget);
    expect(tester.getSize(find.byType(SettingsPreview)), const Size(200, 88));
    final date = find.text('12. Juli 2026');
    expect(tester.widget<Text>(date).style!.fontFamily, 'RougeScript');
    expect(find.text('Walchensee'), findsOneWidget);
    expect(find.textContaining('überdecken'), findsNothing);
    final clock = tester.widget<ClockOverlay>(find.byType(ClockOverlay));
    expect(clock.twelveHour, isTrue);
    expect(clock.size, 'large');
    final center = tester.getCenter(find.byType(SettingsPreview));
    expect(tester.getCenter(date).dx, lessThan(center.dx));
    expect(tester.getCenter(date).dy, greaterThan(center.dy));

    await tester.pumpWidget(_preview(clock: false, location: false));
    await tester.pumpAndSettle();
    expect(find.text('July 12, 2026'), findsOneWidget);
    expect(find.text('Walchensee'), findsNothing);
    expect(find.byType(ClockOverlay), findsNothing);
    await tester.pumpWidget(_preview(clock: false, info: false));
    expect(find.byType(PhotoInfoLines), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shared corner fits thumbnail and full screen; tap or back closes',
    (tester) async {
      await tester.pumpWidget(_preview());
      await tester.pumpAndSettle();
      final open = find.byTooltip('Open preview');
      final clock = find.descendant(
        of: find.byType(ClockOverlay),
        matching: find.byType(Text),
      );
      final date = find.text('July 12, 2026');
      void checkCorner() {
        expect(find.textContaining('may overlap'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(
          tester.getBottomRight(clock).dy,
          lessThanOrEqualTo(tester.getTopRight(date).dy),
        );
        expect(
          tester.getTopRight(clock).dx,
          closeTo(tester.getTopRight(date).dx, .01),
        );
      }

      checkCorner();
      for (final back in [false, true]) {
        await tester.tap(open);
        await tester.pumpAndSettle();
        expect(open, findsNothing);
        expect(
          tester.getSize(find.byType(Image)),
          tester.view.physicalSize / tester.view.devicePixelRatio,
        );
        expect(find.text('Walchensee'), findsOneWidget);
        checkCorner();
        if (back) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tapAt(tester.getCenter(find.byType(Image)));
        }
        await tester.pumpAndSettle();
        expect(open, findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );
}
