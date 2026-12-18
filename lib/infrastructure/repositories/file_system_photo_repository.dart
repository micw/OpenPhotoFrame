import 'dart:async';
import 'dart:io';
import 'package:logging/logging.dart';

import '../../domain/interfaces/photo_repository.dart';
import '../../domain/interfaces/metadata_provider.dart';
import '../../domain/interfaces/storage_provider.dart';
import '../../domain/models/photo_entry.dart';

class FileSystemPhotoRepository implements PhotoRepository {
  final StorageProvider _storageProvider;
  final MetadataProvider _metadataProvider;
  final _log = Logger('FileSystemPhotoRepository');

  List<PhotoEntry> _photos = [];
  final _photosController = StreamController<void>.broadcast();
  static const _rescanDelay = Duration(milliseconds: 500);
  StreamSubscription? _dirWatcher;
  Timer? _rescanTimer;
  Future<void>? _activeScan;
  bool _rescanRequested = false;

  FileSystemPhotoRepository({
    required StorageProvider storageProvider,
    required MetadataProvider metadataProvider,
  })  : _storageProvider = storageProvider,
        _metadataProvider = metadataProvider;

  @override
  List<PhotoEntry> get photos => List.unmodifiable(_photos);

  @override
  Stream<void> get onPhotosChanged => _photosController.stream;

  @override
  Future<void> initialize() async {
    _log.info("Initializing FileSystemPhotoRepository...");
    await _scanLocalPhotos();
    _setupFileWatcher();
  }
  
  @override
  Future<void> reinitialize() async {
    _log.info("Reinitializing FileSystemPhotoRepository (directory changed)...");
    
    // 1. Stop existing file watcher
    await _dirWatcher?.cancel();
    _dirWatcher = null;
    _rescanTimer?.cancel();
    _rescanTimer = null;

    // 2. Clear current photos (don't notify yet - wait for scan to complete)
    _photos = [];
    
    // 3. Scan new directory and setup new watcher
    // _scanLocalPhotos will notify listeners after scan is complete
    await _scanLocalPhotos();
    _setupFileWatcher();
  }

  void _setupFileWatcher() async {
    try {
      final localDir = await _storageProvider.getPhotoDirectory();
      _dirWatcher = localDir.watch(
        events: FileSystemEvent.all,
        recursive: true,
      ).listen((event) {
        // Downloads also create .part and .key files; only image and
        // directory changes affect the photo list.
        final relevant = event.isDirectory ||
            _isImage(event.path) ||
            (event is FileSystemMoveEvent &&
                event.destination != null &&
                _isImage(event.destination!));

        if (relevant) {
          _log.fine("File change detected: ${event.type} ${event.path}");
          // A sync writes files in bursts; scan once after the burst ends.
          _rescanTimer?.cancel();
          _rescanTimer = Timer(_rescanDelay, _scanLocalPhotos);
        }
      });
    } catch (e) {
      _log.warning("File watching not supported or failed", e);
    }
  }

  /// Runs one scan at a time. A request made during a scan runs one more
  /// scan after it, so the last change is always picked up.
  Future<void> _scanLocalPhotos() {
    final active = _activeScan;
    if (active != null) {
      _rescanRequested = true;
      return active;
    }
    return _activeScan = _runScans();
  }

  Future<void> _runScans() async {
    try {
      do {
        _rescanRequested = false;
        await _scanLocalPhotosOnce();
      } while (_rescanRequested);
    } finally {
      _activeScan = null;
    }
  }

  Future<void> _scanLocalPhotosOnce() async {
    try {
      final localDir = await _storageProvider.getPhotoDirectory();
      _log.fine("Scanning photos in: ${localDir.path}");

      if (!await localDir.exists()) {
        _log.info("Photo directory does not exist yet.");
        _photos = [];
        _photosController.add(null);
        return;
      }

      final files = (await localDir
          .list(recursive: true, followLinks: false)
          .where((entity) => entity is File)
          .cast<File>()
          .toList())
        ..sort((left, right) => left.path.compareTo(right.path));
      final newPhotos = <PhotoEntry>[];
      // Reuse existing PhotoEntry instances to preserve runtime state
      // (lastShown, weight, exif) across rescans.
      final existingByPath = {for (final p in _photos) p.file.path: p};

      for (var file in files) {
        if (_isImage(file.path)) {
          final existing = existingByPath[file.path];

          if (existing != null) {
            newPhotos.add(existing);
          } else {
            // New file - only get file stats (EXIF loaded lazily when displayed)
            final stat = await file.stat();
            newPhotos.add(PhotoEntry(
              file: file,
              date: stat.modified,
              sizeBytes: stat.size,
            ));
          }
        }
      }
      
      _photos = newPhotos;
      _log.info("Scanned ${_photos.length} photos.");
      _photosController.add(null); // Notify listeners
      
    } catch (e) {
      _log.severe("Error scanning photos", e);
    }
  }

  bool _isImage(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') || 
           lower.endsWith('.jpeg') || 
           lower.endsWith('.png') || 
           lower.endsWith('.webp');
  }

  @override
  void dispose() {
    _dirWatcher?.cancel();
    _rescanTimer?.cancel();
    _photosController.close();
  }
}
