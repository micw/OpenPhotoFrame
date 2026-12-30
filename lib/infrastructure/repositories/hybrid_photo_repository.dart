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

const PermissionRequestOption _devicePhotoPermissionRequest =
    PermissionRequestOption(
      androidPermission: AndroidPermission(
        type: RequestType.image,
        mediaLocation: false,
      ),
    );

/// A PhotoRepository that can switch between FileSystem and MediaStore sources.
/// 
/// - For 'app_folder' and 'local_folder': Uses FileSystem scanning
/// - For 'device_photos': Uses Android MediaStore API
class HybridPhotoRepository implements RefreshablePhotoRepository {
  final StorageProvider _storageProvider;
  final MetadataProvider _metadataProvider;
  final ConfigProvider _config;
  final _log = Logger('HybridPhotoRepository');

  final PhotoCatalog _catalog;
  final String Function() _sourceKey;
  final _photosController = StreamController<void>.broadcast();
  Map<String, PhotoEntry> _photos = {};
  final _changedPaths = <String>{};
  int _generation = 0;
  int _scanId = 0;
  StreamSubscription<FileSystemEvent>? _dirWatcher;
  void Function(dynamic)? _mediaStoreListener;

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
    if (listener != null) PhotoManager.removeChangeCallback(listener);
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
        if (_mediaStoreListener == null) {
          void onChange(dynamic call) {
            if (active()) unawaited(refresh());
          }
          PhotoManager.addChangeCallback(onChange);
          _mediaStoreListener = onChange;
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
        try {
          final firstSeen = _catalog.firstSeenForSource(source);
          for (final entry in next.entries) {
            entry.value.firstSeen = firstSeen[entry.key] ?? entry.value.date;
          }
        } catch (e) {
          // New entries already default to their file date. Cached entries
          // can keep the last known timestamp during a transient read error.
          _log.warning('Could not read photo discovery dates', e);
        }
      }
      _changedPaths.clear();
      _photos = next;
      _photosController.add(null);
    } catch (e) {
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
  Future<List<AssetEntity>?> loadMediaStoreAssets() async {
    // Request permission
    final permission = await PhotoManager.requestPermissionExtend(
      requestOption: _devicePhotoPermissionRequest,
    );
    if (!permission.hasAccess) {
      // Permission denial is not a successful initial scan of an empty album.
      _log.warning("Photo permission not granted");
      return null;
    }

    // Load selected album from config (persistence across restarts)
    final sourceConfig = _config.getSourceConfig('device_photos');
    final selectedAlbumId = sourceConfig['albumId'] as String?;
    _log.fine("Loaded album selection from config: $selectedAlbumId");

    // Get the selected album or use all photos
    List<AssetEntity> assets;

    // Common filter options for all album queries
    final filterOption = FilterOptionGroup(
      imageOption: const FilterOption(
        sizeConstraint: SizeConstraint(ignoreSize: true),
      ),
      orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
    );

    if (selectedAlbumId != null) {
      // Get specific album - must use same filterOption for proper SQL generation
      final albums = await PhotoManager.getAssetPathList(
        type: RequestType.image,
        filterOption: filterOption,
      );
      _log.fine("Available albums: ${albums.map((a) => '${a.name}(${a.id})').join(', ')}");

      // Find the selected album, or null if not found
      AssetPathEntity? album;
      try {
        album = albums.firstWhere((a) => a.id == selectedAlbumId);
        _log.fine("Found matching album: ${album.name}");
      } catch (e) {
        _log.warning("Selected album not found: $selectedAlbumId, falling back to all photos");
        album = null;
      }

      if (album != null) {
        final count = await album.assetCountAsync;
        _log.fine("Album '${album.name}' has $count photos");
        if (count > 0) {
          assets = await album.getAssetListRange(start: 0, end: count);
        } else {
          // Album is empty
          _log.info("Selected album is empty");
          return [];
        }
      } else {
        // Album not found - fall through to get all photos
        assets = await _getAllPhotos();
      }
    } else {
      assets = await _getAllPhotos();
    }

    _log.fine("Found ${assets.length} assets in MediaStore");

    return assets;
  }

  Future<Map<String, PhotoEntry>?> _scanMediaStore(int scanId, Set<String> unavailable) async {
    final assets = await loadMediaStoreAssets();
    if (assets == null) return null;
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

  /// Helper to get all photos from MediaStore
  Future<List<AssetEntity>> _getAllPhotos() async {
    final albums = await PhotoManager.getAssetPathList(
      type: RequestType.image,
      filterOption: FilterOptionGroup(
        imageOption: const FilterOption(
          sizeConstraint: SizeConstraint(ignoreSize: true),
        ),
        orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
      ),
    );
    
    if (albums.isEmpty) {
      _log.info("No photo albums found");
      return [];
    }
    
    // Use "Recent" or first album (contains all photos)
    final allPhotosAlbum = albums.first;
    final count = await allPhotosAlbum.assetCountAsync;
    return allPhotosAlbum.getAssetListRange(start: 0, end: count);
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
    final permission = await PhotoManager.requestPermissionExtend(
      requestOption: _devicePhotoPermissionRequest,
    );
    if (!permission.hasAccess) return [];
    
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
