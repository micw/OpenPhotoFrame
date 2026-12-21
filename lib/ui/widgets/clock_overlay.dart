import 'dart:async';
import 'package:flutter/material.dart';

/// A beautiful clock overlay widget with customizable size and position.
class ClockOverlay extends StatefulWidget {
  final String size; // 'small', 'medium', 'large'
  final String position; // 'bottomRight', 'bottomLeft', 'topRight', 'topLeft'

  const ClockOverlay({
    super.key,
    required this.size,
    required this.position,
  });

  @override
  State<ClockOverlay> createState() => _ClockOverlayState();
}

class _ClockOverlayState extends State<ClockOverlay> {
  late Timer _timer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    // Update every 5 seconds (the clock shows minutes only)
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      final now = DateTime.now();
      if (now.minute != _now.minute || now.hour != _now.hour) {
        setState(() => _now = now);
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  double get _fontSize {
    switch (widget.size) {
      case 'small':
        return 32;
      case 'large':
        return 150; // readable from across the room
      case 'medium':
      default:
        return 48;
    }
  }

  Alignment get _alignment {
    switch (widget.position) {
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
    switch (widget.position) {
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

  @override
  Widget build(BuildContext context) {
    final timeString = '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}';
    
    const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    final dateString = '${days[_now.weekday - 1]} ${_now.day} ${months[_now.month - 1]}';
    final right = widget.position.endsWith('Right');
    const shadows = [
      Shadow(offset: Offset(2, 2), blurRadius: 10, color: Colors.black87),
      Shadow(offset: Offset(-1, -1), blurRadius: 6, color: Colors.black54),
    ];

    return Align(
      alignment: _alignment,
      child: Padding(
        padding: _padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: right ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Text(
              timeString,
              style: TextStyle(
                fontSize: _fontSize,
                height: 1.0,
                fontWeight: FontWeight.w400,
                color: Colors.white,
                shadows: shadows,
              ),
            ),
            if (widget.size == 'large')
              Text(
                dateString,
                style: TextStyle(
                  fontSize: _fontSize * 0.36,
                  height: 1.2,
                  fontWeight: FontWeight.w400,
                  color: Colors.white,
                  shadows: shadows,
                ),
              ),
            if (widget.size == 'large')
              Text(
                'Tap here to add photos',
                style: TextStyle(
                  fontSize: _fontSize * 0.17,
                  height: 1.5,
                  fontWeight: FontWeight.w400,
                  color: Colors.white.withOpacity(0.8),
                  shadows: shadows,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
