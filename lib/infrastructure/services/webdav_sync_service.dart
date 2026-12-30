import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:logging/logging.dart';
import '../../domain/interfaces/photo_catalog.dart';
import '../../domain/interfaces/sync_provider.dart';
import '../../domain/interfaces/storage_provider.dart';
import 'webdav_remote_client.dart';
import 'webdav_source_config.dart';

class WebDavSyncException implements Exception {
  const WebDavSyncException(
    this.code, {
    this.statusCode,
    this.cause,
    this.details,
  });

  final WebDavSyncErrorCode code;
  final int? statusCode;
  final Object? cause;
  final String? details;

  @override
  String toString() => switch (code) {
    WebDavSyncErrorCode.invalidShareLink =>
      'The Nextcloud share link is no longer valid.',
    WebDavSyncErrorCode.shareInaccessible =>
      'The Nextcloud share is no longer accessible.',
    WebDavSyncErrorCode.connectionTimeout =>
      'Connection to Nextcloud timed out.',
    WebDavSyncErrorCode.connectionFailed =>
      'Could not connect to Nextcloud. Check internet connection and share link.',
    WebDavSyncErrorCode.downloadStalled =>
      'Download timed out after 15 minutes without receiving data.',
    WebDavSyncErrorCode.invalidUrlEmpty => 'URL is empty.',
    WebDavSyncErrorCode.invalidUrlScheme =>
      'Invalid URL scheme. Use http or https.',
    WebDavSyncErrorCode.invalidUrlNoHost =>
      'Invalid URL. Host is missing.',
    WebDavSyncErrorCode.invalidUrlFormat =>
      'Invalid URL format: ${details ?? cause}',
    WebDavSyncErrorCode.unknown =>
      'Nextcloud sync failed: ${details ?? cause}',
  };
}

enum WebDavSyncErrorCode {
  invalidShareLink,
  shareInaccessible,
  connectionTimeout,
  connectionFailed,
  downloadStalled,
  invalidUrlEmpty,
  invalidUrlScheme,
  invalidUrlNoHost,
  invalidUrlFormat,
  unknown,
}

class WebDavFolder {
  const WebDavFolder({
    required this.path,
    required this.depth,
    this.fileCount = 0,
  });

  /// Rebuilds a folder from a (relative) path, deriving the tree depth.
  /// Used to restore the cached folder tree without a server connection.
  factory WebDavFolder.fromPath(String path, {int fileCount = 0}) {
    final normalized = WebDavSourceConfig.normalizeFolderPath(path);
    return WebDavFolder(
      path: normalized,
      depth: normalized.isEmpty ? 0 : normalized.split('/').length,
      fileCount: fileCount,
    );
  }

  final String path;
  final int depth;

  /// Number of image files directly in this folder (excludes subfolders).
  final int fileCount;

  String get name {
    if (path.isEmpty) {
      return '';
    }
    final separatorIndex = path.lastIndexOf('/');
    if (separatorIndex == -1) {
      return path;
    }
    return path.substring(separatorIndex + 1);
  }
}

class WebDavSyncService implements ManagedPhotoSync {
  static const Duration _downloadIdleTimeout = Duration(minutes: 15);

  final String webDavUrl;
  final String user;
  final String password;
  final String remotePath;
  final PhotoCatalog? catalog;
  @override
  final String? sourceKey;
  final bool Function()? isCurrent;
  bool _cancelled = false;

  @override
  final Set<String> changedPaths = {};

  @override
  bool get invalidated => _cancelled || isCurrent?.call() == false;

  @override
  void cancel() => _cancelled = true;

  final StorageProvider _storageProvider;
  final WebDavRemoteClientFactory _clientFactory;
  final Future<void> Function(File) _validateDownload;
  final WebDavSourceConfig _sourceConfig;
  final _log = Logger('WebDavSyncService');

  WebDavSyncService({
    required this.webDavUrl,
    required this.user,
    required this.password,
    required StorageProvider storageProvider,
    this.remotePath = '/',
    this.catalog,
    this.sourceKey,
    this.isCurrent,
    Future<void> Function(File) validateDownload = _decodeDownload,
    WebDavRemoteClientFactory clientFactory = createWebDavRemoteClientImpl,
    WebDavSourceConfig sourceConfig = const WebDavSourceConfig(),
  })  : _storageProvider = storageProvider,
        _clientFactory = clientFactory,
        _validateDownload = validateDownload,
        _sourceConfig = sourceConfig;

  /// Factory for Public Share Links
  /// Link format: https://cloud.example.com/s/TOKEN
  factory WebDavSyncService.fromPublicLink(
    String link,
    StorageProvider storageProvider, {
    PhotoCatalog? catalog,
    String? sourceKey,
    bool Function()? isCurrent,
    Future<void> Function(File) validateDownload = _decodeDownload,
    WebDavRemoteClientFactory clientFactory = createWebDavRemoteClientImpl,
    WebDavSourceConfig? sourceConfig,
  }) {
    final share = NextcloudPublicShare.fromPublicLink(link);

    return WebDavSyncService(
      webDavUrl: share.webDavUrl,
      user: share.user,
      password: share.password,
      storageProvider: storageProvider,
      catalog: catalog,
      sourceKey: sourceKey,
      isCurrent: isCurrent,
      validateDownload: validateDownload,
      clientFactory: clientFactory,
      sourceConfig: (sourceConfig ?? const WebDavSourceConfig()).copyWith(
        url: link,
      ),
    );
  }

  /// Builds a service from a stored config, handling both auth modes
  /// (Nextcloud public share link or a plain WebDAV URL with username/password).
  factory WebDavSyncService.fromConfig(
    WebDavSourceConfig config,
    StorageProvider storageProvider, {
    PhotoCatalog? catalog,
    String? sourceKey,
    bool Function()? isCurrent,
    Future<void> Function(File) validateDownload = _decodeDownload,
    WebDavRemoteClientFactory clientFactory = createWebDavRemoteClientImpl,
  }) {
    final target = resolveTarget(config);
    return WebDavSyncService(
      webDavUrl: target.webDavUrl,
      user: target.user,
      password: target.password,
      storageProvider: storageProvider,
      catalog: catalog,
      sourceKey: sourceKey,
      isCurrent: isCurrent,
      validateDownload: validateDownload,
      clientFactory: clientFactory,
      sourceConfig: config,
    );
  }

  /// Resolves the effective WebDAV endpoint and credentials for [config].
  static ({String webDavUrl, String user, String password}) resolveTarget(
    WebDavSourceConfig config,
  ) {
    if (config.authMode == WebDavAuthMode.userPassword) {
      return (
        webDavUrl: config.url,
        user: config.username,
        password: config.password,
      );
    }
    final share = NextcloudPublicShare.fromPublicLink(config.url);
    return (
      webDavUrl: share.webDavUrl,
      user: share.user,
      password: share.password,
    );
  }

  @override
  String get id => 'nextcloud_public';

  static String describeError(Object error) {
    if (error is WebDavSyncException) {
      return error.toString();
    }

    if (error is TimeoutException) {
      return const WebDavSyncException(
        WebDavSyncErrorCode.downloadStalled,
      ).toString();
    }

    if (error is SocketException) {
      return const WebDavSyncException(
        WebDavSyncErrorCode.connectionFailed,
      ).toString();
    }

    if (error is DioException) {
      final statusCode = error.response?.statusCode;
      if (statusCode == 401 || statusCode == 404) {
        return const WebDavSyncException(
          WebDavSyncErrorCode.invalidShareLink,
        ).toString();
      }
      if (statusCode == 403) {
        return const WebDavSyncException(
          WebDavSyncErrorCode.shareInaccessible,
        ).toString();
      }

      if (error.type == DioExceptionType.connectionTimeout) {
        return const WebDavSyncException(
          WebDavSyncErrorCode.connectionTimeout,
        ).toString();
      }
      if (error.type == DioExceptionType.connectionError) {
        return const WebDavSyncException(
          WebDavSyncErrorCode.connectionFailed,
        ).toString();
      }
      if (error.type == DioExceptionType.receiveTimeout) {
        return const WebDavSyncException(
          WebDavSyncErrorCode.downloadStalled,
        ).toString();
      }
    }

    return WebDavSyncException(
      WebDavSyncErrorCode.unknown,
      cause: error,
      details: error.toString(),
    ).toString();
  }

  static WebDavSyncException normalizeError(Object error) {
    if (error is WebDavSyncException) {
      return error;
    }

    final statusCode = error is DioException ? error.response?.statusCode : null;
    if (error is TimeoutException) {
      return WebDavSyncException(
        WebDavSyncErrorCode.downloadStalled,
        statusCode: statusCode,
        cause: error,
      );
    }

    if (error is SocketException) {
      return WebDavSyncException(
        WebDavSyncErrorCode.connectionFailed,
        statusCode: statusCode,
        cause: error,
      );
    }

    if (error is DioException) {
      if (statusCode == 401 || statusCode == 404) {
        return WebDavSyncException(
          WebDavSyncErrorCode.invalidShareLink,
          statusCode: statusCode,
          cause: error,
        );
      }
      if (statusCode == 403) {
        return WebDavSyncException(
          WebDavSyncErrorCode.shareInaccessible,
          statusCode: statusCode,
          cause: error,
        );
      }
      if (error.type == DioExceptionType.connectionTimeout) {
        return WebDavSyncException(
          WebDavSyncErrorCode.connectionTimeout,
          statusCode: statusCode,
          cause: error,
        );
      }
      if (error.type == DioExceptionType.connectionError) {
        return WebDavSyncException(
          WebDavSyncErrorCode.connectionFailed,
          statusCode: statusCode,
          cause: error,
        );
      }
      if (error.type == DioExceptionType.receiveTimeout) {
        return WebDavSyncException(
          WebDavSyncErrorCode.downloadStalled,
          statusCode: statusCode,
          cause: error,
        );
      }
    }

    return WebDavSyncException(
      WebDavSyncErrorCode.unknown,
      statusCode: statusCode,
      cause: error,
      details: error.toString(),
    );
  }

  /// Tests the connection to the WebDAV server.
  /// Returns null on success, or an error message on failure.
  static Future<WebDavSyncException?> testConnection(
    WebDavSourceConfig config, {
    WebDavRemoteClientFactory clientFactory = createWebDavRemoteClientImpl,
  }) async {
    final log = Logger('WebDavSyncService');

    if (config.url.isEmpty) {
      return const WebDavSyncException(WebDavSyncErrorCode.invalidUrlEmpty);
    }

    try {
      final uri = Uri.parse(config.url);

      if (uri.scheme != 'http' && uri.scheme != 'https') {
        return const WebDavSyncException(WebDavSyncErrorCode.invalidUrlScheme);
      }

      if (uri.host.isEmpty) {
        return const WebDavSyncException(WebDavSyncErrorCode.invalidUrlNoHost);
      }
      final target = resolveTarget(config);

      log.info("Testing connection to ${target.webDavUrl}");

      final client = clientFactory(
        webDavUrl: target.webDavUrl,
        user: target.user,
        password: target.password,
        allowInvalidCertificate: config.allowInvalidCertificate,
      );

      // Try to read root directory - this validates the connection
      await client.readDir('/');

      log.info("Connection test successful");
      return null; // Success

    } on FormatException catch (e) {
      return WebDavSyncException(
        WebDavSyncErrorCode.invalidUrlFormat,
        cause: e,
        details: e.message,
      );
    } catch (e, stackTrace) {
      final normalizedError = normalizeError(e);
      log.warning("Connection test failed", normalizedError, stackTrace);
      return normalizedError;
    }
  }

  static Future<List<WebDavFolder>> listAvailableFolders(
    WebDavSourceConfig config, {
    WebDavRemoteClientFactory clientFactory = createWebDavRemoteClientImpl,
  }) async {
    try {
      final target = resolveTarget(config);
      final client = clientFactory(
        webDavUrl: target.webDavUrl,
        user: target.user,
        password: target.password,
        allowInvalidCertificate: config.allowInvalidCertificate,
      );

      final folders = await _collectRemoteFolders(
        client,
        remoteDirectoryPath: '/',
        relativeDirectoryPath: '',
      );
      folders.sort((left, right) => left.path.compareTo(right.path));
      return folders;
    } catch (e) {
      throw normalizeError(e);
    }
  }

  @override
  Future<void> sync({
    bool deleteOrphanedFiles = false,
    SyncProgressCallback? onProgress,
  }) async {
    changedPaths.clear();
    _log.info('Starting WebDAV sync (deleteOrphaned: $deleteOrphanedFiles)');

    final client = _clientFactory(
      webDavUrl: webDavUrl,
      user: user,
      password: password,
      allowInvalidCertificate: _sourceConfig.allowInvalidCertificate,
    );

    try {
      _checkCurrent();
      if (_storageProvider.isReadOnly ||
          (catalog != null && sourceKey == null) ||
          !_hasValidSelection()) {
        throw StateError('Invalid WebDAV sync target or folder selection');
      }
      final localDir = await _storageProvider.getPhotoDirectory();
      _checkCurrent();
      _checkRoot(localDir);
      _log.info("Syncing to local directory: ${localDir.path}");

      _log.info("Listing remote files...");
      final remoteFiles = await _collectRemoteImages(
        client,
        remoteDirectoryPath: remotePath,
        relativeDirectoryPath: '',
      );
      remoteFiles.sort((left, right) => left.relativePath.compareTo(right.relativePath));

      // An empty local cache is not evidence that the remote source is empty.
      // Freeze the first complete listing before watchers can see downloads.
      _checkCurrent();
      catalog?.beginWebDavImport(
        sourceKey!,
        remoteFiles.where((file) => file.sizeBytes != 0).map((file) => file.relativePath),
      );
      final pendingDownloads = <_RemoteImage>[];
      for (final remoteFile in remoteFiles) {
        _checkCurrent();
        final file = File(_checkedPath(localDir, remoteFile.relativePath));
        // An explicitly empty resource is present, but not a usable image.
        // Keep its path for cleanup without replacing or adopting a local copy.
        // Unknown lengths still go through normal download validation.
        if (remoteFile.sizeBytes == 0) {
          _log.warning('Skipping a WebDAV image listed as zero bytes.');
          continue;
        }
        final stat = await file.stat();
        _checkCurrent();
        final known = catalog?.find(sourceKey!, remoteFile.relativePath);
        if (remoteFile.needsDownload(stat, known)) {
          pendingDownloads.add(remoteFile);
        } else if (remoteFile.hasNewMetadata(known)) {
          // Adopt existing (including offline-migrated) files in place.
          _record(remoteFile, stat, previous: known);
        }
      }

      // Group pending downloads by their (selected) folder so we can report a
      // per-folder x/y breakdown. Order follows the sorted download order.
      final folderOrder = <String>[];
      final folderTotals = <String, int>{};
      for (final remoteFile in pendingDownloads) {
        final folder = WebDavSourceConfig.parentDirectoryOf(
          remoteFile.relativePath,
        );
        if (!folderTotals.containsKey(folder)) {
          folderOrder.add(folder);
        }
        folderTotals[folder] = (folderTotals[folder] ?? 0) + 1;
      }
      final folderCompleted = {for (final folder in folderOrder) folder: 0};

      List<SyncFolderProgress> folderSnapshot() => [
        for (final folder in folderOrder)
          SyncFolderProgress(
            folderPath: folder,
            completedFiles: folderCompleted[folder]!,
            totalFiles: folderTotals[folder]!,
          ),
      ];

      if (pendingDownloads.isNotEmpty) {
        onProgress?.call(
          SyncProgress(
            completedFiles: 0,
            totalFiles: pendingDownloads.length,
            currentFileLabel: pendingDownloads.first.relativePath,
            folders: folderSnapshot(),
          ),
        );
      }

      final remoteRelativePaths = remoteFiles
          .map((remoteFile) => remoteFile.relativePath)
          .toSet();

      for (var index = 0; index < pendingDownloads.length; index++) {
        final remoteFile = pendingDownloads[index];
        _checkCurrent();
        final folder = WebDavSourceConfig.parentDirectoryOf(
          remoteFile.relativePath,
        );

        onProgress?.call(
          SyncProgress(
            completedFiles: index,
            totalFiles: pendingDownloads.length,
            currentFileLabel: remoteFile.relativePath,
            folders: folderSnapshot(),
          ),
        );

        _log.info(
          'Downloading ${index + 1}/${pendingDownloads.length}...',
        );

        await _download(client, localDir, remoteFile);
        folderCompleted[folder] = (folderCompleted[folder] ?? 0) + 1;

        onProgress?.call(
          SyncProgress(
            completedFiles: index + 1,
            totalFiles: pendingDownloads.length,
            currentFileLabel: remoteFile.relativePath,
            folders: folderSnapshot(),
          ),
        );
      }
      
      _checkCurrent();
      if (deleteOrphanedFiles) {
        await _deleteOrphanedLocalFiles(
          localDirectory: localDir,
          remoteRelativePaths: remoteRelativePaths,
        );
      }
      
      _log.info("Sync completed.");
    } on _SyncInvalidated {
      _log.info('Stopped obsolete WebDAV sync.');
    } catch (e, stackTrace) {
      final normalizedError = normalizeError(e);
      _log.severe("Sync failed", normalizedError, stackTrace);
      throw normalizedError;
    }
  }

  static bool _validName(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains(RegExp(r'[/\\\x00]'));

  bool _hasValidSelection() {
    if (_sourceConfig.syncAllFolders) return true;
    final folders = _sourceConfig.normalizedSelectedFolders;
    return folders.isNotEmpty &&
        folders.every(
          (folder) => folder.isEmpty || folder.split('/').every(_validName),
        );
  }

  void _checkCurrent() {
    if (invalidated) throw const _SyncInvalidated();
  }

  static void _checkRoot(Directory root) {
    if (FileSystemEntity.typeSync(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw FileSystemException('Invalid WebDAV root', root.path);
    }
  }

  // Relative names come from validated, single-component directory entries.
  // Refuse existing symlinks at any depth, including dangling links.
  static String _checkedPath(Directory root, String relativePath) {
    _checkRoot(root);
    var path = root.path;
    for (final name in relativePath.split('/')) {
      path = '$path/$name';
      if (FileSystemEntity.isLinkSync(path)) {
        throw FileSystemException('Link in WebDAV path', path);
      }
    }
    return path;
  }

  void _record(_RemoteImage image, FileStat stat, {CatalogPhoto? previous}) {
    catalog?.synced(
      CatalogPhoto(
        source: sourceKey!,
        key: image.relativePath,
        sizeBytes: stat.size,
        modifiedAt: stat.modified,
        remoteSize: image.sizeBytes ?? previous?.remoteSize,
        remoteModifiedAt: image.modifiedAt ?? previous?.remoteModifiedAt,
        etag: image.etag ?? previous?.etag,
      ),
    );
  }

  // A complete HTTP response can still be an error page or a broken image.
  // Decode a tiny first frame without copying the encoded file into Dart.
  static Future<void> _decodeDownload(File file) async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      codec = await descriptor.instantiateCodec(targetWidth: 1, targetHeight: 1);
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  Future<void> _download(
    WebDavRemoteClient client,
    Directory root,
    _RemoteImage image,
  ) async {
    _checkCurrent();
    _checkRoot(root);
    // A private staging directory prevents concurrent runs or stale .part
    // symlinks from sharing a destination. Stay on the same filesystem.
    final staging = root.createTempSync('.sync-');
    final part = File('${staging.path}/photo.part');
    try {
      await client.downloadFile(
        image.remotePath,
        part.path,
        idleTimeout: _downloadIdleTimeout,
      );
      _checkCurrent();
      _checkRoot(root);
      _checkRoot(staging);
      if (FileSystemEntity.isLinkSync(part.path)) {
        throw FileSystemException('Invalid staging file', part.path);
      }
      if (image.modifiedAt != null) {
        await part.setLastModified(image.modifiedAt!);
      }
      final stat = await part.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size <= 0 ||
          (image.sizeBytes != null && stat.size != image.sizeBytes)) {
        throw const FormatException('Incomplete WebDAV download');
      }
      await _validateDownload(part);

      // No await between checking the active source, publishing and recording.
      _checkCurrent();
      final target = File(_checkedPath(root, image.relativePath));
      target.parent.createSync(recursive: true);
      part.renameSync(target.path);
      changedPaths.add(target.path);
      _record(image, stat);
    } finally {
      _checkRoot(root);
      _checkRoot(staging);
      if (part.existsSync()) part.deleteSync();
      staging.deleteSync();
    }
  }

  static bool _isImage(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') || 
           lower.endsWith('.jpeg') || 
           lower.endsWith('.png') || 
           lower.endsWith('.webp');
  }

  Future<List<_RemoteImage>> _collectRemoteImages(
    WebDavRemoteClient client, {
    required String remoteDirectoryPath,
    required String relativeDirectoryPath,
  }) async {
    _checkCurrent();
    final entries = await client.readDir(remoteDirectoryPath);
    _checkCurrent();
    final images = <_RemoteImage>[];
    final names = <String>{};
    final parent = remoteDirectoryPath.endsWith('/')
        ? remoteDirectoryPath
        : '$remoteDirectoryPath/';
    for (final entry in entries) {
      final name = entry.name;
      if (!_validName(name) ||
          !names.add(name) ||
          (entry.path != '$parent$name' &&
              !(entry.isDirectory && entry.path == '$parent$name/'))) {
        throw const FormatException('Invalid WebDAV directory entry');
      }
      final entryRelativePath = relativeDirectoryPath.isEmpty
          ? name
          : '$relativeDirectoryPath/$name';
      if (entry.isDirectory) {
        images.addAll(
          await _collectRemoteImages(
            client,
            remoteDirectoryPath: entry.path,
            relativeDirectoryPath: entryRelativePath,
          ),
        );
        continue;
      }

      if (!_isImage(entry.name) || !_sourceConfig.includesRelativeFile(entryRelativePath)) {
        continue;
      }

      images.add(
        _RemoteImage(
          remotePath: entry.path,
          relativePath: entryRelativePath,
          modifiedAt: entry.modifiedAt,
          sizeBytes: entry.sizeBytes,
          etag: entry.etag,
        ),
      );
    }

    return images;
  }

  Future<void> _deleteOrphanedLocalFiles({
    required Directory localDirectory,
    required Set<String> remoteRelativePaths,
  }) async {
    _log.info('Checking for orphaned local files...');
    _checkRoot(localDirectory);
    final localEntities = await localDirectory.list(recursive: true, followLinks: false).toList();
    _checkCurrent();

    for (final entity in localEntities.whereType<File>()) {
      final relativePath = _relativePath(localDirectory, entity);
      if (!_isImage(relativePath)) {
        continue;
      }

      if (remoteRelativePaths.contains(relativePath)) {
        continue;
      }

      _log.info('Deleting orphaned file: $relativePath');
      _checkCurrent();
      File(_checkedPath(localDirectory, relativePath)).deleteSync();
      changedPaths.add(entity.path);
      catalog?.remove(sourceKey!, relativePath);
    }

    final directories = localEntities.whereType<Directory>().toList()
      ..sort((left, right) => right.path.length.compareTo(left.path.length));
    for (final directory in directories) {
      if (directory.path == localDirectory.path || !await directory.exists()) {
        continue;
      }

      if (await directory.list(followLinks: false).isEmpty) {
        _checkCurrent();
        _checkedPath(localDirectory, _relativePath(localDirectory, directory));
        directory.deleteSync();
      }
    }
  }

  /// Lists the folder named by [relativeDirectoryPath] and all its descendants,
  /// counting the image files directly contained in each. The PROPFIND response
  /// already carries the file entries, so the counts come for free (no extra
  /// requests beyond the directory listing we do anyway).
  static Future<List<WebDavFolder>> _collectRemoteFolders(
    WebDavRemoteClient client, {
    required String remoteDirectoryPath,
    required String relativeDirectoryPath,
  }) async {
    final entries = await client.readDir(remoteDirectoryPath);

    var imageCount = 0;
    final subDirectories = <WebDavRemoteEntry>[];
    for (final entry in entries) {
      if (entry.isDirectory) {
        subDirectories.add(entry);
      } else if (_isImage(entry.name)) {
        imageCount++;
      }
    }

    final folders = <WebDavFolder>[
      WebDavFolder.fromPath(relativeDirectoryPath, fileCount: imageCount),
    ];

    for (final entry in subDirectories) {
      folders.addAll(
        await _collectRemoteFolders(
          client,
          remoteDirectoryPath: entry.path,
          relativeDirectoryPath: _joinRelativePath(
            relativeDirectoryPath,
            entry.name,
          ),
        ),
      );
    }

    return folders;
  }

  static String _joinRelativePath(String directoryPath, String name) {
    final normalizedDirectory = WebDavSourceConfig.normalizeFolderPath(directoryPath);
    if (normalizedDirectory.isEmpty) {
      return name;
    }
    return '$normalizedDirectory/$name';
  }

  static String _relativePath(Directory baseDirectory, FileSystemEntity file) {
    var relativePath = file.path.substring(baseDirectory.path.length);
    if (relativePath.startsWith(Platform.pathSeparator)) {
      relativePath = relativePath.substring(1);
    }
    return relativePath.replaceAll(Platform.pathSeparator, '/');
  }
}

class _SyncInvalidated implements Exception {
  const _SyncInvalidated();
}

class _RemoteImage {
  const _RemoteImage({
    required this.remotePath,
    required this.relativePath,
    this.modifiedAt,
    this.sizeBytes,
    this.etag,
  });

  final String remotePath;
  final String relativePath;
  final DateTime? modifiedAt;
  final int? sizeBytes;
  final String? etag;

  bool needsDownload(FileStat local, CatalogPhoto? known) {
    if (local.type != FileSystemEntityType.file || local.size <= 0) return true;
    if (sizeBytes != null && local.size != sizeBytes) return true;
    // WebDAV HTTP dates have second precision. The previous downloader also
    // applied this timestamp, so an upgrade need not fetch the whole library.
    if (modifiedAt != null &&
        local.modified.millisecondsSinceEpoch ~/ 1000 !=
            modifiedAt!.millisecondsSinceEpoch ~/ 1000) {
      return true;
    }
    if (known == null) return false;
    return (known.syncedSize ?? known.sizeBytes) != local.size ||
        (known.syncedModifiedAt ?? known.modifiedAt).millisecondsSinceEpoch !=
            local.modified.millisecondsSinceEpoch ||
        (sizeBytes != null &&
            known.remoteSize != null &&
            sizeBytes != known.remoteSize) ||
        (etag != null && known.etag != null && etag != known.etag) ||
        (modifiedAt != null &&
            known.remoteModifiedAt != null &&
            !modifiedAt!.isAtSameMomentAs(known.remoteModifiedAt!));
  }

  bool hasNewMetadata(CatalogPhoto? known) =>
      known == null ||
      known.syncedSize == null ||
      (sizeBytes != null && known.remoteSize == null) ||
      (etag != null && known.etag == null) ||
      (modifiedAt != null && known.remoteModifiedAt == null);
}
