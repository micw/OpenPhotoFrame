import 'dart:async';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../infrastructure/services/photo_upload_server.dart';
import '../widgets/upload_status_pill.dart';

/// Shows a QR code that opens the frame's own "add photos" page on a phone.
class AddPhotosScreen extends StatefulWidget {
  const AddPhotosScreen({super.key});

  @override
  State<AddPhotosScreen> createState() => _AddPhotosScreenState();
}

class _AddPhotosScreenState extends State<AddPhotosScreen> {
  String? _address;
  bool _loaded = false;
  Timer? _closeTimer;
  Timer? _retryTimer;
  late int _startCount;

  @override
  void initState() {
    super.initState();
    _startCount = PhotoUploadServer.instance.received.value;
    PhotoUploadServer.instance.received.addListener(_onReceived);
    PhotoUploadServer.instance.status.addListener(_onStatus);
    _load();
    _retryTimer = Timer.periodic(const Duration(seconds: 10), (_) => _load());
    _armClose();
  }

  void _armClose() {
    _closeTimer?.cancel();
    // Go back to the photos by itself after 5 quiet minutes.
    _closeTimer = Timer(const Duration(minutes: 5), () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  void _onReceived() {
    _armClose();
    if (mounted) setState(() {});
  }

  void _onStatus() {
    _armClose();
  }

  Future<void> _load() async {
    await PhotoUploadServer.instance.start();
    final a = await PhotoUploadServer.instance.address();
    if (mounted && (a != _address || !_loaded)) {
      setState(() {
        _address = a;
        _loaded = true;
      });
    }
  }

  @override
  void dispose() {
    PhotoUploadServer.instance.received.removeListener(_onReceived);
    PhotoUploadServer.instance.status.removeListener(_onStatus);
    _closeTimer?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }

  Widget _step(String n, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: const BoxDecoration(color: Color(0xFF3B82F6), shape: BoxShape.circle),
            child: Text(n, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: Colors.white)),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(text, style: const TextStyle(fontSize: 30, height: 1.25, color: Color(0xFFF2F5FA))),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF10141B),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 70, vertical: 40),
          child: Row(
            children: [
              // QR code
              Expanded(
                flex: 4,
                child: Center(
                  child: _address == null
                      ? Text(
                          _loaded ? 'The frame is not on Wi-Fi right now.\nPhotos already on the frame keep playing.' : '',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 28, color: Color(0xFFC3CBDB)),
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(22),
                              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24)),
                              child: QrImageView(data: _address!, size: 430, backgroundColor: Colors.white),
                            ),
                            const SizedBox(height: 18),
                            Text(_address!, style: const TextStyle(fontSize: 24, color: Color(0xFFC3CBDB))),
                          ],
                        ),
                ),
              ),
              const SizedBox(width: 60),
              // Steps
              Expanded(
                flex: 5,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Add photos', style: TextStyle(fontSize: 58, fontWeight: FontWeight.w600, color: Color(0xFFF2F5FA))),
                    const SizedBox(height: 18),
                    _step('1', 'Join the same Wi-Fi as this frame on your phone.'),
                    _step('2', 'Point your phone camera at the square and tap the link.'),
                    _step('3', 'Choose your photos. They join the slideshow in about a minute.'),
                    const SizedBox(height: 22),
                    const UploadStatusPill(scale: 0.95),
                    const SizedBox(height: 22),
                    ElevatedButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF263042),
                        foregroundColor: const Color(0xFFF2F5FA),
                        padding: const EdgeInsets.symmetric(horizontal: 44, vertical: 22),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      ),
                      child: const Text('Back to photos', style: TextStyle(fontSize: 30)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
