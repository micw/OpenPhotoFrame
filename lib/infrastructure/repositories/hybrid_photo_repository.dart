import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show protected;
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../domain/interfaces/photo_catalog.dart';
import '../../domain/interfaces/photo_repository.dart';
import '../../domain/interfaces/metadata_provider.dart';
import '../../domain/interfaces/storage_provider.dart';
import '../../domain/interfaces/config_provider.dart';
import '../../domain/models/photo_entry.dart';
import '../services/device_photo_access.dart';

/// A PhotoRepository that can switch between FileSystem and MediaStore sources.
/// 
/// - For 'app_folder' and 'local_folder': Uses FileSystem scanning
/// - For 'device_photos': Uses Android MediaStore API
class HybridPhotoRepository implements RefreshablePhotoRepository, SortedPosition {
  final StorageProvider _storageProvider;
  final MetadataProvider _metadataProvider;
  final ConfigProvider _config;
  final _log = Logger('HybridPhotoRepository');

  final PhotoCatalog _catalog;
  final String Function() _sourceKey;
  final _photosController = StreamController<void>.broadcast();
  Map<String, PhotoEntry> _photos = {};
  String? _snapshotSource;
  final _changedPaths = <String>{};
  int _generation = 0;
  int _scanId = 0;
  StreamSubscription<FileSystemEvent>? _dirWatcher;
  void Function(dynamic)? _mediaStoreListener;
  Timer? _mediaStoreRefresh;
  // PhotoManager's native observer and method channel are process-wide.
  static Future<void> _notifyUpdate = Future.value();

  HybridPhotoRepository({
    required StorageProvider storageProvider,
    required MetadataProvider metadataProvider,
    required ConfigProvider configProvider,
    required PhotoCatalog catalog,
    required String Function() sourceKey,
  })  : _storageProvider = storageProvider,
        _metadataProvider = metadataProvider,
        _config = configProvider,
        _catalog = catalog,
        _sourceKey = sourceKey;

  @override
  List<PhotoEntry> get photos => List.unmodifiable(_photos.values);

  @override
  PhotoEntry? get lastSortedPhoto {
    final source = _snapshotSource;
    if (source == null || _photos.isEmpty || source != _sourceKey()) return null;
    try {
      return _photos[_catalog.lastSortedKey(source)];
    } catch (error) {
      _log.warning('Could not restore sorted position', error);
      return null;
    }
  }

  @override
  void rememberSortedPhoto(PhotoEntry photo) {
    final source = _snapshotSource;
    if (source == null || source != _sourceKey()) return;
    for (final entry in _photos.entries) {
      if (!identical(entry.value, photo)) continue;
      try {
        _catalog.saveLastSortedKey(source, entry.key);
      } catch (error) {
        _log.warning('Could not save sorted position', error);
      }
      return;
    }
  }

  @override
  Stream<void> get onPhotosChanged => _photosController.stream;
  
  bool get _useMediaStore => _config.activeSourceType == 'device_photos';

  @override
  Future<void> initialize() => refresh();

  @override
  Future<void> reinitialize() async {
    final generation = ++_generation;
    ++_scanId;
    _photos = {};
    _changedPaths.clear();
    // Never leave the previous source visible while the next one is empty,
    // slow or inaccessible. This also invalidates pending slide preloads.
    if (!_photosController.isClosed) _photosController.add(null);
    await _cleanup();
    if (generation == _generation) await refresh();
  }

  Future<void> _cleanup() async {
    final watcher = _dirWatcher;
    _dirWatcher = null;
    final listener = _mediaStoreListener;
    _mediaStoreListener = null;
    _mediaStoreRefresh?.cancel();
    _mediaStoreRefresh = null;
    if (listener != null) {
      PhotoManager.removeChangeCallback(listener);
      await _setMediaStoreNotifications(false);
    }
    await watcher?.cancel();
  }

  Future<void>? _latestScan;

  /// Absolute paths of known replacements invalidate even same-size, same-time
  /// entries. If a watcher supersedes the scan, wait for its result instead.
  @override
  Future<void> refresh({
    Set<String> changedPaths = const {},
    String? onlySource,
  }) async {
    if (_photosController.isClosed) return;
    final generation = _generation;
    final source = _sourceKey();
    if (onlySource != null && source != onlySource) return;
    _changedPaths.addAll(changedPaths);
    var scan = _latestScan = _scan(generation, source);
    while (true) {
      await scan;
      if (generation != _generation || identical(scan, _latestScan)) return;
      scan = _latestScan!;
    }
  }

  Future<void> _scan(int generation, String source) async {
    final scanId = ++_scanId;
    bool active() => generation == _generation && source == _sourceKey();
    bool current() => scanId == _scanId && active();

    try {
      final Map<String, PhotoEntry> next;
      final webDav = _config.activeSourceType == 'nextcloud_link' &&
          (_config.customPhotoPath?.isEmpty ?? true);
      final bool accessible;
      final unavailable = <String>{};
      if (_useMediaStore) {
        if (supportsMediaStoreNotifications && _mediaStoreListener == null) {
          void onChange(dynamic call) {
            if (!active()) return;
            // Don't publish an outdated scan while waiting to refresh.
            ++_scanId;
            // Android can report several changes for one edit. Bound the wait
            // even if new events continue to arrive during a bulk import.
            _mediaStoreRefresh ??= Timer(const Duration(milliseconds: 150), () {
              _mediaStoreRefresh = null;
              if (active()) unawaited(refresh());
            });
          }
          PhotoManager.addChangeCallback(onChange);
          _mediaStoreListener = onChange;
          await _setMediaStoreNotifications(true);
          if (!current()) return;
        }
        final assets = await _scanMediaStore(scanId, unavailable);
        accessible = assets != null;
        next = assets ?? {};
      } else {
        final directory = await _storageProvider.getPhotoDirectory();
        if (!current()) return;
        if (_dirWatcher == null) _setupFileWatcher(directory, active);
        final files = await _scanFileSystem(directory, scanId, unavailable);
        // A suspended WebDAV source may be only partly migrated. Wait for
        // the next successful startup before marking its initial collection.
        accessible = files != null && !(webDav && _storageProvider.isReadOnly);
        next = files ?? {};
      }
      if (!current()) return;
      try {
        if (accessible) {
          _catalog.observeCollection(
            source,
            next.entries.map((entry) => CatalogPhoto(
              source: source,
              key: entry.key,
              sizeBytes: entry.value.sizeBytes,
              modifiedAt: entry.value.date,
            )),
            webDav: webDav,
            unavailable: unavailable,
          );
        }
      } catch (e) {
        _log.warning('Could not record photo observations', e);
      }
      if (next.isNotEmpty) {
        Map<String, DateTime> firstSeen = const {};
        try {
          firstSeen = _catalog.firstSeenForSource(source);
        } catch (e) {
          _log.warning('Could not read photo discovery dates', e);
        }
        for (final entry in next.entries) {
          entry.value.firstSeen = firstSeen[entry.key] ?? entry.value.date;
        }
      }
      _changedPaths.clear();
      _snapshotSource = source;
      _photos = next;
      _photosController.add(null);
    } catch (e) {
      // MediaStore can throw if access is revoked during an asset lookup.
      // A stale failure must not clear a newer selection.
      if (current() && _useMediaStore) {
        _photos = {};
        _photosController.add(null);
      }
      _log.severe('Error scanning photos', e);
    }
  }

  PhotoEntry? _unchanged(String key, File file, DateTime date, int size) {
    final cached = _photos[key];
    if (cached == null || cached.file.path != file.path ||
        cached.date != date || cached.sizeBytes != size ||
        _changedPaths.contains(file.path)) {
      return null;
    }
    return cached;
  }

  // ============================================================
  // FileSystem Mode (App Folder / Local Folder)
  // ============================================================

  void _setupFileWatcher(Directory localDir, bool Function() active) {
    try {
      _dirWatcher = localDir.watch(
        events: FileSystemEvent.all,
        recursive: true,
      ).listen((event) {
        bool shouldScan = false;
        
        if (event is FileSystemMoveEvent) {
          if (event.destination != null && !_isPartFile(event.destination!)) {
            shouldScan = true;
          }
          if (!_isPartFile(event.path)) {
            shouldScan = true;
          }
        } else {
          if (!_isPartFile(event.path)) {
            shouldScan = true;
          }
        }

        if (shouldScan && active()) {
          _log.info("File change detected: ${event.type} ${event.path}");
          unawaited(refresh());
        }
      }, onError: (Object error) {
        _log.warning('File watching failed', error);
      });
    } catch (e) {
      _log.warning("File watching not supported or failed", e);
    }
  }

  bool _isPartFile(String path) => path.endsWith('.part');

  Future<Map<String, PhotoEntry>?> _scanFileSystem(
    Directory directory,
    int scanId,
    Set<String> unavailable,
  ) async {
    if (!await directory.exists() || scanId != _scanId) return null;
    final files = directory
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .where((file) => _isImage(file.path))
        .toList()
      ..sort((left, right) => left.path.compareTo(right.path));
    final photos = <String, PhotoEntry>{};
    for (final file in files) {
      if (scanId != _scanId) break;
      // Strip only the listing root and native separators, not characters
      // such as backslashes in a Unix filename.
      final relative = file.path.substring(directory.path.length);
      final key = relative.replaceAll(Platform.pathSeparator, '/');
      final name = key.startsWith('/') ? key.substring(1) : key;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) {
        unavailable.add(name);
        continue;
      }
      photos[name] = _unchanged(name, file, stat.modified, stat.size) ??
          PhotoEntry(file: file, date: stat.modified, sizeBytes: stat.size);
    }
    return photos;
  }

  // ============================================================
  // MediaStore Mode (Device Photos)
  // ============================================================

  @protected
  bool get supportsMediaStoreNotifications => Platform.isAndroid;

  // A late stop must not disable the next album's listener (or vice versa).
  Future<void> _setMediaStoreNotifications(bool enabled) {
    return _notifyUpdate = _notifyUpdate.then((_) async {
      try {
        if (enabled) {
          await PhotoManager.startChangeNotify();
        } else {
          await PhotoManager.stopChangeNotify();
        }
      } catch (e) {
        _log.warning('Could not update MediaStore notifications', e);
      }
    });
  }

  @protected
  Future<List<AssetPathEntity>?> loadMediaStoreAlbums() async {
    // Only the settings picker should prompt, never a background/resume scan.
    if (!await hasDevicePhotoAccess()) {
      // Permission denial is not a successful initial scan of an empty album.
      _log.warning("Photo permission not granted");
      return null;
    }

    return PhotoManager.getAssetPathList(
      type: RequestType.image,
      filterOption: FilterOptionGroup(
        imageOption: const FilterOption(
          sizeConstraint: SizeConstraint(ignoreSize: true),
        ),
        orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
      ),
    );
  }

  Future<Map<String, PhotoEntry>?> _scanMediaStore(int scanId, Set<String> unavailable) async {
    final selectedId = _config.getSourceConfig('device_photos')['albumId'];
    final albums = await loadMediaStoreAlbums();
    if (albums == null || scanId != _scanId) return null;

    // Only a null selection permits the library-wide Recent album. A missing
    // selection is inaccessible, not an observed empty collection.
    final album = selectedId == null
        ? albums.firstOrNull
        : albums.where((album) => album.id == selectedId).firstOrNull;
    if (album == null) return selectedId == null ? {} : null;
    final count = await album.assetCountAsync;
    if (count == 0) return {};
    final assets = await album.getAssetListRange(start: 0, end: count);
    // Convert AssetEntity to PhotoEntry
    final newPhotos = <String, PhotoEntry>{};
    for (final asset in assets) {
      if (scanId != _scanId) break;
      final file = await asset.file;
      if (file == null) {
        unavailable.add(asset.id);
        continue;
      }
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) {
        unavailable.add(asset.id);
        continue;
      }
      final cached = _unchanged(asset.id, file, asset.modifiedDateTime, stat.size);
      if (cached != null) {
        newPhotos[asset.id] = cached;
      } else {
        // Get GPS coordinates from AssetEntity if available (fast - no file I/O)
        final latLng = await asset.latlngAsync();
        final hasLocation = latLng != null && (latLng.latitude != 0 || latLng.longitude != 0);

        // Keep the file date separate from the capture date and discovery time.
        final entry = PhotoEntry(
          file: file,
          date: asset.modifiedDateTime,
          sizeBytes: stat.size,
        );
        // Set EXIF data from MediaStore (already available, no need for lazy loading)
        entry.setExifMetadata(
          captureDate: asset.createDateTime,
          latitude: hasLocation ? latLng.latitude : null,
          longitude: hasLocation ? latLng.longitude : null,
        );
        newPhotos[asset.id] = entry;
      }
    }

    return newPhotos;
  }

  /// Set the album to scan (for Device Photos mode)
  void setSelectedAlbum(String? albumId) {
    // Store in config for persistence (including null for "all photos")
    _config.setSourceConfig('device_photos', {'albumId': albumId});
    // Trigger rescan with new album selection
    unawaited(reinitialize());
  }
  
  /// Get available albums (for UI picker)
  Future<List<AssetPathEntity>> getAvailableAlbums() async {
    if (!await hasDevicePhotoAccess()) return [];
    
    return PhotoManager.getAssetPathList(type: RequestType.image);
  }

  // ============================================================
  // Common
  // ============================================================

  bool _isImage(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') || 
           lower.endsWith('.jpeg') || 
           lower.endsWith('.png') || 
           lower.endsWith('.webp');
  }

  @override
  void dispose() {
    ++_generation;
    ++_scanId;
    unawaited(_cleanup());
    _photosController.close();
  }
}
