import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/infrastructure/services/storage_migration.dart';
import 'package:open_photo_frame/ui/screens/migration_screen.dart';

void main() {
  void useGerman(WidgetTester tester) {
    tester.platformDispatcher.localesTestValue = const [Locale('de', 'DE')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  }

  LinearProgressIndicator bar(WidgetTester tester) =>
      tester.widget(find.byType(LinearProgressIndicator));

  testWidgets('search is indeterminate and explains the one-time update', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MigrationScreen(
        progress: MigrationProgress(MigrationPhase.searching),
      ),
    );
    expect(find.text('Preparing photos'), findsOneWidget);
    expect(find.textContaining('one-time update'), findsOneWidget);
    expect(find.text('Looking for photos…'), findsOneWidget);
    expect(bar(tester).value, isNull);
    expect(find.textContaining('%'), findsNothing);
    expect(
      tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .debugShowCheckedModeBanner,
      isFalse,
    );
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).brightness,
      Brightness.dark,
    );
  });

  testWidgets('German counts and progress reflect the current phase only', (
    tester,
  ) async {
    useGerman(tester);
    await tester.pumpWidget(
      const MigrationScreen(
        progress: MigrationProgress(
          MigrationPhase.checking,
          completed: 750,
          total: 1000,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Fotos werden vorbereitet'), findsOneWidget);
    expect(find.text('Fotos werden geprüft…'), findsOneWidget);
    expect(find.text('750 von 1.000 verarbeitet · 75\u00a0%'), findsOneWidget);
    expect(bar(tester).value, 0.75);

    await tester.pumpWidget(
      const MigrationScreen(
        progress: MigrationProgress(
          MigrationPhase.moving,
          completed: 1,
          total: 4,
        ),
      ),
    );
    expect(find.text('Fotos werden neu geordnet…'), findsOneWidget);
    expect(find.text('1 von 4 verarbeitet · 25\u00a0%'), findsOneWidget);
    expect(bar(tester).value, 0.25);
  });

  testWidgets('large text scrolls in small landscape without overflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 240);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      const MigrationScreen(
        progress: MigrationProgress(
          MigrationPhase.moving,
          completed: 9999,
          total: 10000,
        ),
      ),
    );
    final count = find.text('9,999 of 10,000 processed · 99%');
    await tester.ensureVisible(count);
    await tester.pumpAndSettle();
    expect(count.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fatal startup error replaces progress with localized advice', (
    tester,
  ) async {
    useGerman(tester);
    await tester.pumpWidget(const MigrationScreen(progress: null));
    await tester.pumpAndSettle();
    expect(find.text('OpenPhotoFrame konnte nicht starten'), findsOneWidget);
    expect(find.textContaining('Speicherplatz'), findsOneWidget);
    expect(find.textContaining('starte die App neu'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.bySubtype<ButtonStyleButton>(), findsNothing);
  });
}
