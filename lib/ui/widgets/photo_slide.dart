import 'dart:io';
import 'package:flutter/material.dart';
import '../../domain/models/photo_entry.dart';

class PhotoSlide extends StatelessWidget {
  final PhotoEntry photo;
  final Size screenSize;
  final bool blurBorders;

  const PhotoSlide({super.key, required this.photo, required this.screenSize, required this.blurBorders});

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
        if (blurBorders) ...[
          // Soft background fill. The photo is decoded at a tiny size and
          // stretched to cover the screen, which looks like a blur but costs
          // a few kilobytes instead of a full-screen blur filter per slide
          // (the filter made memory grow until Android killed the app).
          Image(
            image: ResizeImage(
              FileImage(photo.file),
              width: 40,
              height: 40,
              policy: ResizeImagePolicy.fit,
            ),
            fit: BoxFit.cover,
            filterQuality: FilterQuality.high,
            gaplessPlayback: true,
          ),
          Container(color: Colors.black.withOpacity(0.35)),
        ] else
          Container(
            color: Colors.black,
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
