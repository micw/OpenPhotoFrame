import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/widgets/device_album_picker.dart';
import 'package:photo_manager/photo_manager.dart';

void main() {
  for (final all in [true, false]) {
    testWidgets(
      'a missing album stays selected until explicit choice (all=$all)',
      (tester) async {
        final changes = <String?>[];
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: DeviceAlbumPicker(
                selectedId: 'missing',
                albums: [
                  if (!all) AssetPathEntity(id: 'family', name: 'Family'),
                ],
                onChanged: changes.add,
                reload: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(changes, isEmpty);
        await tester.tap(find.text('Selected album unavailable'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(all ? 'All Photos' : 'Family').last);
        await tester.pumpAndSettle();
        expect(changes, [all ? null : 'family']);
      },
    );
  }
}
