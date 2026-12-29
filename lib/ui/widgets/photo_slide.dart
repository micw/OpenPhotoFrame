import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../../domain/models/photo_entry.dart';

class PhotoSlide extends StatelessWidget {
  final PhotoEntry photo;
  final Size screenSize;

  /// Shown behind the photo, from [renderBackground]. Black if null.
  final ui.Image? background;

  const PhotoSlide({super.key, required this.photo, required this.screenSize, this.background});

  /// The background is this much smaller than the screen. The blur hides it.
  static const _backgroundScale = 1 / 4;
  static const _blurSigma = 20.0;

  /// Draws a blurred, darkened copy of [photo] that covers [size], in logical
  /// pixels. Blurring once per photo matters: a live blur over the full screen
  /// drops fades to 10 frames per second on a PowerVR GE8300.
  static Future<ui.Image> renderBackground(ui.Image photo, Size size) async {
    final target = Offset.zero & (size * _backgroundScale);
    final width = target.width.ceil();
    final height = target.height.ceil();
    final photoSize = Size(photo.width.toDouble(), photo.height.toDouble());
    final fitted = applyBoxFit(BoxFit.cover, photoSize, target.size);
    final source = Alignment.center.inscribe(
      fitted.source,
      Offset.zero & photoSize,
    );
    const sigma = _blurSigma * _backgroundScale;

    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawImageRect(
        photo,
        source,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()
          ..filterQuality = FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.clamp,
          ),
      )
      ..drawColor(Colors.black.withValues(alpha: 0.4), BlendMode.srcATop);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  /// Creates a ResizeImage provider optimized for the screen size.
  /// This significantly speeds up decoding on slower devices.
  static ImageProvider createOptimizedProvider(File file, Size screenSize) {
    // Use the larger dimension to ensure the image covers the screen
    // Adding some buffer for quality (1.2x)
    final targetSize = (screenSize.longestSide * 1.2).toInt();
    return ResizeImage(
      FileImage(file),
      width: targetSize,
      height: targetSize,
      policy: ResizeImagePolicy.fit,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Use ResizeImage for faster decoding - loads image at screen resolution
    final imageProvider = createOptimizedProvider(photo.file, screenSize);

    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.black),
        if (background != null)
          RawImage(
            image: background,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.low,
          ),
        // 2. Main Image
        // Positioned.fill gives the Image tight (full-screen) constraints so
        // BoxFit.contain scales the photo up as well as down. A plain Center
        // would leave the Image at its intrinsic size, so smaller-than-screen
        // photos would not be scaled up. The image stays centered via the
        // default alignment.
        Positioned.fill(
          child: Image(
            image: imageProvider,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
          ),
        ),
      ],
    );
  }
}
