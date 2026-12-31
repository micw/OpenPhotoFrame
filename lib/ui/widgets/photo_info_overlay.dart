import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../domain/models/photo_entry.dart';

/// Overlay widget that displays photo metadata (date, location).
class PhotoInfoOverlay extends StatelessWidget {
  final PhotoEntry photo;
  final String position; // 'bottomRight', 'bottomLeft', 'topRight', 'topLeft'
  final String size; // 'small', 'medium', 'large'
  final String? locationName; // Resolved location name from geocoding
  final bool useScriptFont; // Use Rouge Script for metadata

  const PhotoInfoOverlay({
    super.key,
    required this.photo,
    required this.position,
    this.size = 'small',
    this.locationName,
    this.useScriptFont = false,
  });

  String _formatDate(DateTime date) {
    // Get platform locale (e.g. "de_DE.UTF-8" on Linux)
    final platformLocale = Platform.localeName;
    // Extract language code (e.g. "de_DE" from "de_DE.UTF-8")
    final localeCode = platformLocale.split('.').first.replaceAll('-', '_');
    final format = DateFormat.yMMMMd(localeCode);
    return format.format(date);
  }

  @override
  Widget build(BuildContext context) => PhotoInfoLines(
    date: photo.captureDate == null ? null : _formatDate(photo.captureDate!),
    locationName: locationName,
    position: position,
    size: size,
    useScriptFont: useScriptFont,
  );
}

/// Shared rendering for slideshow metadata and the offline settings sample.
class PhotoInfoLines extends StatelessWidget {
  const PhotoInfoLines({
    super.key,
    required this.date,
    required this.locationName,
    required this.position,
    required this.size,
    required this.useScriptFont,
  });

  final String? date;
  final String? locationName;
  final String position;
  final String size;
  final bool useScriptFont;

  Alignment get _alignment {
    switch (position) {
      case 'bottomLeft':
        return Alignment.bottomLeft;
      case 'topRight':
        return Alignment.topRight;
      case 'topLeft':
        return Alignment.topLeft;
      case 'bottomRight':
      default:
        return Alignment.bottomRight;
    }
  }

  EdgeInsets get _padding {
    const base = 24.0;
    switch (position) {
      case 'bottomLeft':
        return const EdgeInsets.only(left: base, bottom: base);
      case 'topRight':
        return const EdgeInsets.only(right: base, top: base);
      case 'topLeft':
        return const EdgeInsets.only(left: base, top: base);
      case 'bottomRight':
      default:
        return const EdgeInsets.only(right: base, bottom: base);
    }
  }

  CrossAxisAlignment get _crossAxisAlignment {
    switch (position) {
      case 'bottomLeft':
      case 'topLeft':
        return CrossAxisAlignment.start;
      case 'bottomRight':
      case 'topRight':
      default:
        return CrossAxisAlignment.end;
    }
  }

  @override
  Widget build(BuildContext context) {
    final infoLines = [
      ?date,
      if (locationName != null && locationName!.isNotEmpty) locationName!,
    ];

    if (infoLines.isEmpty) {
      return const SizedBox.shrink();
    }

    return Align(
      alignment: _alignment,
      child: Padding(
        padding: _padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: _crossAxisAlignment,
          children: infoLines.map((line) => _buildTextLine(line)).toList(),
        ),
      ),
    );
  }

  double get _fontSize {
    switch (size) {
      case 'large':
        return 48;
      case 'medium':
        return 39;
      case 'small':
      default:
        return 30;
    }
  }

  Widget _buildTextLine(String text) {
    return Text(
      text,
      style: TextStyle(
        fontFamily: useScriptFont ? 'RougeScript' : null,
        fontSize: _fontSize,
        fontWeight: FontWeight.w400,
        color: Colors.white,
        shadows: const [
          // Shadow for readability on any background
          Shadow(offset: Offset(1, 1), blurRadius: 4, color: Colors.black54),
          Shadow(offset: Offset(-1, -1), blurRadius: 4, color: Colors.black26),
        ],
      ),
    );
  }
}
