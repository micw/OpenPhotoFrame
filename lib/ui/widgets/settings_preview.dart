import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import 'clock_overlay.dart';
import 'photo_info_overlay.dart';

/// A parent-sized thumbnail with an offline, full-screen slideshow preview.
class SettingsPreview extends StatelessWidget {
  const SettingsPreview({
    super.key,
    required this.showClock,
    required this.clock12Hour,
    required this.clockSize,
    required this.clockPosition,
    required this.showPhotoInfo,
    required this.photoInfoSize,
    required this.photoInfoPosition,
    required this.useScriptFont,
    required this.geocodingEnabled,
    required this.previewLabel,
  });

  final bool showClock;
  final bool clock12Hour;
  final String clockSize;
  final String clockPosition;
  final bool showPhotoInfo;
  final String photoInfoSize;
  final String photoInfoPosition;
  final bool useScriptFont;
  final bool geocodingEnabled;
  final String previewLabel;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: previewLabel,
    child: Semantics(
      button: true,
      child: Material(
        color: Colors.black,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(context),
          child: _frame(context, thumbnail: true),
        ),
      ),
    ),
  );

  void _open(BuildContext context) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (context) => Material(
          color: Colors.black,
          child: Semantics(
            button: true,
            label: MaterialLocalizations.of(context).closeButtonLabel,
            child: InkWell(
              onTap: () => Navigator.pop(context),
              child: _frame(context, thumbnail: false),
            ),
          ),
        ),
      ),
    );
  }

  Widget _frame(BuildContext context, {required bool thumbnail}) => Stack(
    fit: StackFit.expand,
    children: [
      Image.asset(
        'assets/preview/bergsee.jpg',
        fit: thumbnail ? BoxFit.cover : BoxFit.contain,
        alignment: const Alignment(0, -.25),
        excludeFromSemantics: true,
      ),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black26,
              Colors.transparent,
              Colors.transparent,
              Colors.black26,
            ],
          ),
        ),
      ),
      if (thumbnail) ...[
        // Scale the overlay padding along with the text, not the photo.
        LayoutBuilder(
          builder: (context, constraints) => FittedBox(
            child: SizedBox(
              width: constraints.maxWidth * 2,
              height: constraints.maxHeight * 2,
              child: MediaQuery.withNoTextScaling(
                child: _overlays(context, thumbnail: true),
              ),
            ),
          ),
        ),
        const Center(
          child: CircleAvatar(
            radius: 23,
            backgroundColor: Color(0x60000000),
            child: Icon(
              Icons.fullscreen_rounded,
              size: 29,
              color: Colors.white,
            ),
          ),
        ),
      ] else
        SafeArea(child: _overlays(context, thumbnail: false)),
    ],
  );

  static Alignment _corner(String position) => switch (position) {
    'topLeft' => Alignment.topLeft,
    'topRight' => Alignment.topRight,
    'bottomLeft' => Alignment.bottomLeft,
    _ => Alignment.bottomRight,
  };

  Widget _overlays(BuildContext context, {required bool thumbnail}) {
    final clock = _corner(clockPosition);
    final info = _corner(photoInfoPosition);
    final corners = {if (showClock) clock, if (showPhotoInfo) info};
    final sameRow = corners.length == 2 && clock.y == info.y;
    final stacked = showClock && showPhotoInfo && clock == info;
    return Stack(
      fit: StackFit.expand,
      children: [
        // A shared corner is stacked for readability only in the preview.
        // The slideshow itself paints the overlays independently.
        if (stacked)
          FractionallySizedBox(
            alignment: Alignment(-clock.x, -clock.y),
            widthFactor: .55,
            heightFactor: .8,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment(-clock.x, -clock.y),
              child: Container(
                width: thumbnail ? 340 : 260,
                margin: const EdgeInsets.all(16),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  AppLocalizations.of(context)!.settingsOverlayConflict,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: thumbnail ? 26 : 16,
                  ),
                ),
              ),
            ),
          ),
        for (final corner in corners)
          // Fit each group as a unit so even a shared corner never wraps or
          // overlaps. Leave the center of the thumbnail free for the button.
          FractionallySizedBox(
            alignment: corner,
            widthFactor: sameRow ? .5 : (thumbnail && stacked ? .4 : 1),
            heightFactor: thumbnail && !stacked
                ? .35
                : (corners.length == 2 && !sameRow ? .5 : 1),
            child: FittedBox(
              alignment: corner,
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: corner.x < 0
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.end,
                children: [
                  if (showClock && corner == clock)
                    ClockOverlay(
                      size: clockSize,
                      position: clockPosition,
                      twelveHour: clock12Hour,
                    ),
                  if (showPhotoInfo && corner == info)
                    PhotoInfoLines(
                      date: DateFormat.yMMMMd(
                        Localizations.localeOf(context).toString(),
                      ).format(DateTime(2026, 7, 12)),
                      locationName: geocodingEnabled ? 'Walchensee' : null,
                      position: photoInfoPosition,
                      size: photoInfoSize,
                      useScriptFont: useScriptFont,
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
