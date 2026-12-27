import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:image/image.dart' show decodeJpg;
import 'package:logging/logging.dart';

import '../../domain/interfaces/storage_provider.dart';
import '../../domain/interfaces/sync_provider.dart';
import 'icloud_album_source_config.dart';
import 'icloud_cloudkit_album_reader.dart';

export 'icloud_cloudkit_album_reader.dart' show ICloudAlbumSyncException;

typedef _LegacyDerivative = ({String key, String checksum});

class ICloudAlbumSyncService implements SyncProvider {
  static const _downloadIdleTimeout = Duration(minutes: 15);
  static final _legacyHost = RegExp(
    r'^(?:p[0-9]+-)?sharedstreams\.icloud\.com$',
  );
  static final _legacyPhotoId = RegExp(r'^[A-Za-z0-9_-]+$');

  ICloudAlbumSyncService({
    required ICloudAlbumSourceConfig config,
    required StorageProvider storageProvider,
    int timeoutSeconds = 60,
    Dio? dio,
  }) : _config = config,
       _storageProvider = storageProvider,
       _requestTimeout = Duration(seconds: timeoutSeconds),
       _dio = dio;

  final ICloudAlbumSourceConfig _config;
  final StorageProvider _storageProvider;
  final Duration _requestTimeout;
  final Dio? _dio;
  final _log = Logger('ICloudAlbumSyncService');

  @override
  String get id => 'icloud_album';

  @override
  Future<void> sync({
    bool deleteOrphanedFiles = false,
    SyncProgressCallback? onProgress,
  }) async {
    final albums = _config.enabledAlbums.toList();
    if (albums.isEmpty) return;
    final dir = await _storageProvider.getPhotoDirectory();
    await dir.create(recursive: true);
    final dio = _dio ?? Dio();
    try {
      final cloudKit = ICloudCloudKitAlbumReader(dio, _requestTimeout);
      final inventory = <String>{};
      final downloads = <String, AlbumDownload>{};
      final legacyAlbums = <(String, String, Map<String, _LegacyDerivative>)>[];
      var listedAlbums = 0;
      String? firstError;
      for (final (index, link) in albums.indexed) {
        final target = link.target;
        try {
          if (target == null) {
            throw const ICloudAlbumSyncException('Invalid shared album link');
          }
          switch (target.backend) {
            case ICloudAlbumBackend.cloudKit:
              final photos = await cloudKit.read(target.token);
              var skipped = 0;
              for (final entry in photos.entries) {
                inventory.add(entry.key);
                final download = entry.value;
                if (download == null) {
                  skipped++;
                } else {
                  downloads.putIfAbsent(entry.key, () => download);
                }
              }
              if (skipped > 0) {
                _log.warning(
                  'CloudKit album ${index + 1}: $skipped photos without a usable Medium JPEG',
                );
              }
            case ICloudAlbumBackend.sharedStreams:
              final (photos, host) = await _listLegacy(dio, target.token);
              inventory.addAll(photos.keys);
              legacyAlbums.add((
                target.token,
                host,
                {
                  for (final entry in photos.entries)
                    if (entry.value != null) entry.key: entry.value!,
                },
              ));
          }
          listedAlbums++;
        } catch (error) {
          final reason = error is ICloudAlbumSyncException
              ? error.message
              : 'Unexpected ${error.runtimeType}';
          firstError ??= reason;
          _log.warning('Could not list iCloud album ${index + 1}: $reason');
        }
      }
      if (listedAlbums == 0) {
        throw ICloudAlbumSyncException(
          'Could not list any configured album: $firstError',
        );
      }

      for (final (token, host, photos) in legacyAlbums) {
        final pending = photos.keys
            .where((key) => !downloads.containsKey(key))
            .toList();
        if (pending.isEmpty) continue;
        try {
          final data = await _legacyRequest(dio, host, token, 'webasseturls', {
            'photoGuids': pending,
          });
          final items = data['items'];
          if (items is! Map) {
            throw const ICloudAlbumSyncException(
              'Invalid legacy asset URL list',
            );
          }
          for (final key in pending) {
            final derivative = photos[key]!;
            // Iterate the album's GUIDs so photos with an identical checksum
            // can all get the same URL without losing a cache entry.
            final url =
                _legacyAssetUrl(items[derivative.checksum], derivative.key) ??
                _legacyAssetUrl(items[key], derivative.key, matchSize: true);
            if (url != null) {
              downloads[key] = (url: url, checksum: derivative.checksum);
            }
          }
        } catch (error) {
          final reason = error is ICloudAlbumSyncException
              ? error.message
              : 'Unexpected ${error.runtimeType}';
          _log.warning('Could not get legacy album download URLs: $reason');
        }
      }

      await _downloadPhotos(dio, dir, downloads, onProgress);
      if (deleteOrphanedFiles) {
        if (listedAlbums == albums.length) {
          await _deleteOrphans(dir, inventory);
        } else {
          _log.warning(
            'Skipping iCloud cleanup: at least one album listing is incomplete',
          );
        }
      }
    } finally {
      if (_dio == null) dio.close();
    }
  }

  Future<(Map<String, _LegacyDerivative?>, String)> _listLegacy(
    Dio dio,
    String token,
  ) async {
    var host = 'sharedstreams.icloud.com';
    for (var attempt = 0; attempt < 2; attempt++) {
      final response = await _postLegacy(dio, host, token, 'webstream', {
        'streamCtag': null,
      });
      if (response.statusCode == 330) {
        final redirected =
            response.headers.value('x-apple-mme-host') ??
            _legacyJson(response.data)?['X-Apple-MMe-Host'];
        if (redirected is! String || !_legacyHost.hasMatch(redirected)) {
          throw const ICloudAlbumSyncException(
            'Invalid legacy album partition',
          );
        }
        host = redirected;
        continue;
      }
      final photos = _legacyResponse(response, 'webstream')['photos'];
      if (photos is! List) {
        throw const ICloudAlbumSyncException('Invalid legacy album photo list');
      }
      final inventory = <String, _LegacyDerivative?>{};
      for (final photo in photos) {
        if (photo is! Map) {
          throw const ICloudAlbumSyncException('Invalid legacy photo record');
        }
        final type =
            photo['mediaAssetType'] ?? photo['type'] ?? photo['assetType'];
        if (type != null && type is! String) {
          throw const ICloudAlbumSyncException('Invalid legacy photo type');
        }
        final guid = photo['photoGuid'];
        if (guid is! String ||
            !_legacyPhotoId.hasMatch(guid) ||
            ICloudCloudKitAlbumReader.cacheKeyPattern.hasMatch(guid)) {
          throw const ICloudAlbumSyncException('Invalid legacy photo ID');
        }
        if (type is String && type.toLowerCase() != 'image') {
          // Keep known IDs even if Apple supplies an unrecognized media type.
          inventory.putIfAbsent(guid, () => null);
          continue;
        }
        inventory[guid] = _legacyDerivative(photo['derivatives']);
      }
      return (inventory, host);
    }
    throw const ICloudAlbumSyncException('Too many legacy album redirects');
  }

  static _LegacyDerivative? _legacyDerivative(Object? derivatives) {
    if (derivatives is! Map) return null;
    _LegacyDerivative? best;
    var bestEdge = 0;
    for (final entry in derivatives.entries) {
      final derivative = entry.value;
      if (derivative is! Map) continue;
      final checksum = derivative['checksum'];
      if (checksum is! String || checksum.isEmpty) continue;
      final width = int.tryParse(derivative['width'].toString()) ?? 0;
      final height = int.tryParse(derivative['height'].toString()) ?? 0;
      final edge = width > height ? width : height;
      if (edge > bestEdge) {
        best = (key: entry.key.toString(), checksum: checksum);
        bestEdge = edge;
      }
    }
    return best;
  }

  Future<Map<String, dynamic>> _legacyRequest(
    Dio dio,
    String host,
    String token,
    String operation,
    Map<String, dynamic> data,
  ) async => _legacyResponse(
    await _postLegacy(dio, host, token, operation, data),
    operation,
  );

  Future<Response<String>> _postLegacy(
    Dio dio,
    String host,
    String token,
    String operation,
    Map<String, dynamic> data,
  ) async {
    try {
      return await dio.postUri<String>(
        Uri.https(host, '/$token/sharedstreams/$operation'),
        data: jsonEncode(data),
        options: Options(
          contentType: 'application/json',
          responseType: ResponseType.plain,
          receiveTimeout: _requestTimeout,
          followRedirects: false,
          validateStatus: (status) => status != null,
        ),
      );
    } on DioException catch (error) {
      throw ICloudAlbumSyncException(
        'Legacy $operation request failed (${error.type.name})',
      );
    }
  }

  static Map<String, dynamic> _legacyResponse(
    Response<String> response,
    String operation,
  ) {
    if (response.statusCode != 200) {
      throw ICloudAlbumSyncException(
        'Legacy $operation returned HTTP ${response.statusCode}',
      );
    }
    final data = _legacyJson(response.data);
    if (data == null ||
        data['error'] != null ||
        data['serverErrorCode'] != null) {
      throw ICloudAlbumSyncException(
        'Legacy $operation returned an error or invalid data',
      );
    }
    return data;
  }

  static Map<String, dynamic>? _legacyJson(String? body) {
    if (body == null) return null;
    try {
      final data = jsonDecode(body);
      return data is Map<String, dynamic> ? data : null;
    } on FormatException {
      return null;
    }
  }

  static String? _legacyAssetUrl(
    Object? item,
    String key, {
    bool matchSize = false,
  }) {
    if (item is! Map) return null;
    for (final size in {
      key,
      if (!matchSize) ...['2048', '1024', '512', '342', '256'],
    }) {
      final derivative = item[size];
      if (derivative is Map) {
        final url = _legacyUrl(derivative);
        if (url != null) return url;
      }
    }
    return _legacyUrl(item);
  }

  static String? _legacyUrl(Map item) {
    for (final field in ['url', 'downloadURL', 'download_url']) {
      final value = item[field];
      if (value is String && value.isNotEmpty) {
        return value.startsWith('http') ? value : 'https://$value';
      }
    }
    final host = item['url_location'];
    final path = item['url_path'];
    if (host is String &&
        host.isNotEmpty &&
        path is String &&
        path.isNotEmpty) {
      return host.startsWith('http') ? '$host$path' : 'https://$host$path';
    }
    return null;
  }

  Future<void> _downloadPhotos(
    Dio dio,
    Directory dir,
    Map<String, AlbumDownload> downloads,
    SyncProgressCallback? onProgress,
  ) async {
    final pending = <MapEntry<String, AlbumDownload>>[];
    for (final entry in downloads.entries) {
      final file = File('${dir.path}/${entry.key}.jpg');
      if (await _matchesCachedPhoto(file, entry.value.checksum)) {
        continue;
      }
      pending.add(entry);
    }

    for (final (index, entry) in pending.indexed) {
      final freeMb = await _storageFreeMb(dir.path);
      if (freeMb != null && freeMb < 100) {
        _log.warning(
          'Storage low (${freeMb.toStringAsFixed(1)} MB free); stopping photo downloads',
        );
        break;
      }
      final key = entry.key;
      final cloudKit = ICloudCloudKitAlbumReader.cacheKeyPattern.hasMatch(key);
      final file = File('${dir.path}/$key.jpg');
      final part = File('${file.path}.part');
      final sidecar = File('${file.path}.key');
      final stagedKey = File('${sidecar.path}.part');
      onProgress?.call(
        SyncProgress(
          completedFiles: index,
          totalFiles: pending.length,
          currentFileLabel: key,
        ),
      );
      try {
        await dio.download(
          entry.value.url,
          part.path,
          options: Options(
            receiveTimeout: _downloadIdleTimeout,
            followRedirects: !cloudKit,
            validateStatus: (status) => status == 200,
          ),
          // Do not pass API headers or query parameters to the CDN.
        );
        if (cloudKit && !await _isCompleteJpeg(part.path)) {
          throw const ICloudAlbumSyncException(
            'CloudKit download is not a complete JPEG',
          );
        }
        await _installPhoto(
          part,
          file,
          sidecar,
          stagedKey,
          entry.value.checksum,
        );
      } catch (error) {
        for (final staged in [part, stagedKey]) {
          try {
            if (await staged.exists()) await staged.delete();
          } on FileSystemException {
            // The next sync can retry this download.
          }
        }
        final reason = switch (error) {
          ICloudAlbumSyncException() => error.message,
          DioException() =>
            error.response?.statusCode == null
                ? error.type.name
                : 'HTTP ${error.response!.statusCode}',
          _ => error.runtimeType.toString(),
        };
        _log.warning('Could not download iCloud photo $key: $reason');
        continue;
      }
      onProgress?.call(
        SyncProgress(
          completedFiles: index + 1,
          totalFiles: pending.length,
          currentFileLabel: key,
        ),
      );
    }
  }

  static Future<bool> _matchesCachedPhoto(File file, String checksum) async {
    try {
      if (!await file.exists()) return false;
      final sidecar = File('${file.path}.key');
      if (!await sidecar.exists()) return false;
      return await sidecar.readAsString() == checksum;
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  static Future<void> _installPhoto(
    File stagedPhoto,
    File photo,
    File sidecar,
    File stagedKey,
    String checksum,
  ) async {
    await stagedKey.writeAsString(checksum, flush: true);
    await stagedPhoto.setLastModified(DateTime.now());
    final type = await FileSystemEntity.type(sidecar.path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      // Invalidate the old checksum before changing the photo. If either
      // rename fails, the next sync sees a cache miss, not a stale checksum.
      await sidecar.delete();
    } else if (type != FileSystemEntityType.notFound) {
      throw const ICloudAlbumSyncException('Cache checksum path is not a file');
    }
    await stagedPhoto.rename(photo.path);
    await stagedKey.rename(sidecar.path);
  }

  static Future<bool> _isCompleteJpeg(String path) => Isolate.run(() {
    final bytes = File(path).readAsBytesSync();
    final size = bytes.length;
    // Reject truncation even if the decoder tolerates a missing end marker.
    return size > 4 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[size - 2] == 0xff &&
        bytes[size - 1] == 0xd9 &&
        decodeJpg(bytes) != null;
  });

  // Android toybox and desktop df both report 1K blocks with -k.
  static Future<double?> _storageFreeMb(String path) async {
    try {
      final result = await Process.run('df', ['-k', path]);
      final lines = (result.stdout as String).trim().split('\n');
      final parts = lines.last.trim().split(RegExp(r'\s+'));
      if (parts.length < 4) return null;
      final raw = parts[3].toUpperCase();
      final multiplier = raw.endsWith('G')
          ? 1024.0
          : raw.endsWith('M')
          ? 1.0
          : 1.0 / 1024;
      final value = double.tryParse(raw.replaceFirst(RegExp(r'[GMK]$'), ''));
      return value == null ? null : value * multiplier;
    } catch (_) {
      return null;
    }
  }

  Future<void> _deleteOrphans(Directory dir, Set<String> inventory) async {
    // iCloud writes only to the top-level photo directory.
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      final hasSidecar = name.endsWith('.jpg.key');
      if (!hasSidecar && !name.endsWith('.jpg')) continue;
      final key = name.substring(0, name.length - (hasSidecar ? 8 : 4));
      if (inventory.contains(key) || !_legacyPhotoId.hasMatch(key)) continue;
      final photo = File('${dir.path}/$key.jpg');
      final sidecar = File('${photo.path}.key');
      if (!hasSidecar &&
          !ICloudCloudKitAlbumReader.cacheKeyPattern.hasMatch(key) &&
          await FileSystemEntity.type(sidecar.path, followLinks: false) !=
              FileSystemEntityType.file) {
        continue;
      }
      try {
        if (await FileSystemEntity.type(photo.path, followLinks: false) ==
            FileSystemEntityType.file) {
          await photo.delete();
        }
        if (await FileSystemEntity.type(sidecar.path, followLinks: false) ==
            FileSystemEntityType.file) {
          await sidecar.delete();
        }
      } on FileSystemException {
        _log.warning('Could not delete orphaned iCloud photo $key');
      }
    }
  }
}
