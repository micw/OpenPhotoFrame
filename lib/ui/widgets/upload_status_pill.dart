import 'package:flutter/material.dart';
import '../../infrastructure/services/photo_upload_server.dart';

/// Live reassurance while a phone is sending photos: what is happening,
/// how far along it is, and that it is nearly done.
class UploadStatusPill extends StatelessWidget {
  final double scale;
  const UploadStatusPill({super.key, this.scale = 1.0});

  static String title(UploadStatus st) {
    switch (st.phase) {
      case 'connected':
        return 'Phone connected';
      case 'receiving':
        if (st.expected > 0) {
          final current = (st.done + 1).clamp(1, st.expected);
          if (st.done >= st.expected) return 'All ${st.expected} received';
          return 'Receiving photo $current of ${st.expected}';
        }
        return st.done > 0 ? 'Receiving photos (${st.done} so far)' : 'Receiving a photo';
      case 'finishing':
        return 'Nearly there';
      default:
        return '';
    }
  }

  static String subtitle(UploadStatus st) {
    switch (st.phase) {
      case 'connected':
        return 'Now choose your photos on the phone.';
      case 'receiving':
        if (st.expected > 1 && st.done == st.expected - 1) return 'Last one. Keep the phone page open.';
        return 'Keep the phone page open.';
      case 'finishing':
        return 'Adding your photos to the slideshow.';
      default:
        return '';
    }
  }

  static double progress(UploadStatus st) {
    if (st.phase == 'finishing') return 1;
    if (st.phase != 'receiving') return 0;
    if (st.expected > 0) return ((st.done + st.fraction.clamp(0.0, 1.0) * (st.done < st.expected ? 1 : 0)) / st.expected).clamp(0.0, 1.0);
    return st.fraction.clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<UploadStatus>(
      valueListenable: PhotoUploadServer.instance.status,
      builder: (context, st, _) {
        if (st.phase == 'idle') return const SizedBox.shrink();
        final showBar = st.phase != 'connected';
        return Container(
          width: 760 * scale,
          padding: EdgeInsets.symmetric(horizontal: 34 * scale, vertical: 22 * scale),
          decoration: BoxDecoration(
            color: const Color(0xFF1D4ED8),
            borderRadius: BorderRadius.circular(28 * scale),
            boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16)],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(st.phase == 'connected' ? Icons.phone_iphone : Icons.cloud_upload_outlined, color: Colors.white, size: 46 * scale),
                  SizedBox(width: 16 * scale),
                  Expanded(
                    child: Text(title(st), style: TextStyle(fontSize: 38 * scale, fontWeight: FontWeight.w600, color: Colors.white)),
                  ),
                ],
              ),
              SizedBox(height: 6 * scale),
              Text(subtitle(st), style: TextStyle(fontSize: 26 * scale, color: const Color(0xFFDCE6FF))),
              if (showBar) ...[
                SizedBox(height: 16 * scale),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: progress(st),
                    minHeight: 14 * scale,
                    backgroundColor: const Color(0xFF12307F),
                    valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
