import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/display_controller.dart';
import 'package:open_photo_frame/domain/interfaces/metadata_provider.dart';
import 'package:open_photo_frame/domain/models/photo_entry.dart';
import 'package:open_photo_frame/infrastructure/services/file_metadata_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/slideshow_screen.dart';
import 'package:open_photo_frame/ui/widgets/photo_slide.dart';
import 'package:provider/provider.dart';

void main() {
  /// A photo with a red left half and a blue right half.
  img.Image redAndBlue(int width, int height) {
    final image = img.Image(width: width, height: height);
    for (final pixel in image) {
      final red = pixel.x < width / 2;
      pixel.setRgb(red ? 255 : 0, 0, red ? 0 : 255);
    }
    return image;
  }

  testWidgets('blurs and darkens a small copy that covers the screen', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (final (width, height) in [(400, 300), (300, 400), (900, 200)]) {
        final codec = await ui.instantiateImageCodec(
          img.encodePng(redAndBlue(width, height)),
        );
        final photo = (await codec.getNextFrame()).image;
        final background = await PhotoSlide.renderBackground(
          photo,
          const Size(1000, 600),
        );
        expect((background.width, background.height), (250, 150));
        final bytes = (await background.toByteData())!;
        List<int> pixel(int x, int y) => [
          for (var i = 0; i < 4; i++) bytes.getUint8((y * 250 + x) * 4 + i),
        ];
        // 60% brightness and no gaps, up to the edges and corners.
        for (final y in [0, 75, 149]) {
          expect(pixel(0, y)[0], closeTo(153, 3), reason: '$width x $height');
          expect(pixel(0, y)[3], 255);
          expect(pixel(249, y)[2], closeTo(153, 3));
          expect(pixel(249, y)[3], 255);
        }
        // The hard line between the colors is now a gradient.
        expect(pixel(122, 75)[2], greaterThan(20));
        expect(pixel(127, 75)[0], greaterThan(20));
        photo.dispose();
        background.dispose();
      }
    });
  });

  testWidgets('each slide reuses one background, and follows the setting', (
    tester,
  ) async {
    late Directory dir;
    final photos = <PhotoEntry>[];
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('slideshow-');
      for (var i = 0; i < 3; i++) {
        final file = File('${dir.path}/$i.jpg');
        await file.writeAsBytes(img.encodeJpg(redAndBlue(40 + i, 30)));
        photos.add(PhotoEntry(file: file, date: DateTime(2026), sizeBytes: 1));
      }
    });
    addTearDown(() => dir.deleteSync(recursive: true));
    final config = JsonConfigService()
      ..slideDurationSeconds = 30
      ..transitionDurationMs = 1000
      ..blurBorders = true;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConfigProvider>.value(value: config),
          ChangeNotifierProvider<PhotoService>.value(value: _Photos(photos)),
          Provider<MetadataProvider>.value(value: FileMetadataProvider()),
          Provider<DisplayController>.value(value: _Display()),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SlideshowScreen(),
        ),
      ),
    );

    // Images decode in real time, outside the test's clock.
    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    void setBlur(bool value) {
      config.blurBorders = value;
      // Saving does this in the app.
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      config.notifyListeners();
    }

    List<PhotoSlide> slides() =>
        tester.widgetList<PhotoSlide>(find.byType(PhotoSlide)).toList();

    await settle();
    final first = slides().single.background!;
    expect(find.byType(BackdropFilter), findsNothing);

    // During the fade both slides keep the image that they started with.
    await tester.pump(const Duration(seconds: 30));
    await settle();
    expect(slides(), hasLength(2));
    expect(slides().first.background, same(first));
    final second = slides().last.background!;
    expect(second, isNot(same(first)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(slides().last.background, same(second));

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(slides().single.background, same(second));
    expect(first.debugDisposed, isTrue);

    setBlur(false);
    await tester.pump();
    expect(slides().single.background, isNull);

    // A photo that appeared with blur off gets its background when it is
    // switched on.
    await tester.pump(const Duration(seconds: 30));
    await settle();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(slides().single.background, isNull);
    setBlur(true);
    await settle();
    final third = slides().single.background!;

    await tester.pumpWidget(const SizedBox());
    expect(second.debugDisposed, isTrue);
    expect(third.debugDisposed, isTrue);
  });
}

class _Photos extends ChangeNotifier implements PhotoService {
  _Photos(this.photos);
  final List<PhotoEntry> photos;
  int _next = 0;

  @override
  Stream<void> get onPhotosChanged => const Stream.empty();

  @override
  Future<void> initialize() async {}

  @override
  PhotoEntry? nextPhoto() => photos[_next++ % photos.length];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Display implements DisplayController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
