import 'dart:ui';
import 'package:flutter/material.dart';
import '../../domain/models/photo_entry.dart';
import '../../domain/models/slide_background.dart';

// FileImage normally keys the cache by path, which survives deletion and
// re-download. Each repository entry represents one version of that path.
class _PhotoFileImage extends FileImage {
  _PhotoFileImage(this.photo) : super(photo.file);

  final PhotoEntry photo;

  @override
  bool operator ==(Object other) =>
      other is _PhotoFileImage && identical(photo, other.photo);

  @override
  int get hashCode => identityHashCode(photo);
}

class PhotoSlide extends StatelessWidget {
  final PhotoEntry photo;
  final Size screenSize;
  final SlideBackground background;

  const PhotoSlide({
    super.key,
    required this.photo,
    required this.screenSize,
    this.background = SlideBackground.softPhoto,
  });

  /// Creates a ResizeImage provider optimized for the screen size.
  /// This significantly speeds up decoding on slower devices.
  static ImageProvider createOptimizedProvider(PhotoEntry photo, Size screenSize) {
    // Use the larger dimension to ensure the image covers the screen
    // Adding some buffer for quality (1.2x)
    final targetSize = (screenSize.longestSide * 1.2).toInt();
    return ResizeImage(
      _PhotoFileImage(photo),
      width: targetSize,
      height: targetSize,
      policy: ResizeImagePolicy.fit,
    );
  }

  List<Widget> _backgroundLayers(ImageProvider imageProvider) {
    return switch (background) {
      SlideBackground.black => const [ColoredBox(color: Colors.black)],
      SlideBackground.softPhoto => [
        Image(image: imageProvider, fit: BoxFit.cover, gaplessPlayback: true),
        BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: const ColoredBox(color: Color(0x66000000)),
        ),
      ],
    };
  }

  @override
  Widget build(BuildContext context) {
    // Use ResizeImage for faster decoding - loads image at screen resolution
    final imageProvider = createOptimizedProvider(photo, screenSize);

    return Stack(
      fit: StackFit.expand,
      children: [
        ..._backgroundLayers(imageProvider),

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
