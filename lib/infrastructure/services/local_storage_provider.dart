import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/storage_provider.dart';
import 'webdav_source_config.dart';

class LocalStorageProvider implements StorageProvider {
  LocalStorageProvider({
    required ConfigProvider configProvider,
    Directory? manualDirectory,
  }) : _config = configProvider,
       _manualDirectory = manualDirectory {
    _lastKey = sourceKey;
    _config.addListener(_onConfigChanged);
  }

  final ConfigProvider _config;
  final Directory? _manualDirectory;
  final _directoryChangedController = StreamController<void>.broadcast();
  late String _lastKey;

  bool get _devicePhotos => _config.activeSourceType == 'device_photos';
  bool get _custom => _config.customPhotoPath?.isNotEmpty ?? false;

  bool _syncSuspended = false;

  /// Migration failed. Keep the selected root readable but block all syncs
  /// (including manual syncs and later settings changes) until a fresh start.
  void suspendSync() => _syncSuspended = true;

  @override
  bool get isReadOnly => _syncSuspended || _custom || _devicePhotos;

  bool get isWebDav =>
      !_custom && !_devicePhotos && _config.activeSourceType == 'nextcloud_link';

  WebDavSourceConfig get _webDav =>
      WebDavSourceConfig.fromMap(_config.getSourceConfig('nextcloud_link'));

  bool get hasWebDavTarget => isWebDav && _webDav.url.isNotEmpty;

  static String _digest(Object? value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  /// Stable across restarts, password rotation and changes to folder selection.
  /// Only the digest is used on disk; public-share URLs themselves are secrets.
  String get sourceKey {
    if (_devicePhotos) {
      final album = _config.getSourceConfig('device_photos')['albumId'];
      return 'device-${_digest(album)}';
    }
    if (_custom) return 'custom-${_digest(_config.customPhotoPath)}';
    if (!isWebDav) return 'manual';

    return webDavKey(_webDav);
  }

  static String webDavKey(WebDavSourceConfig config) {
    final login = config.authMode == WebDavAuthMode.userPassword;
    final credentials = WebDavSourceConfig.splitInlineCredentials(config.url);
    final uri = Uri.tryParse(credentials.url);
    // Uri normalizes scheme, host, default ports and escaped unreserved chars.
    // Keep case-sensitive path components (including the public share token).
    final identity = [
      config.authMode.name,
      uri?.scheme,
      uri?.host,
      uri?.port,
      uri?.path.replaceFirst(RegExp(r'/+$'), '') ?? credentials.url,
      if (login) uri?.query,
      if (login)
        config.username.isEmpty ? credentials.username : config.username,
    ];
    return 'webdav-${_digest(identity)}';
  }

  void _onConfigChanged() {
    final key = sourceKey;
    if (key == _lastKey) return;
    _lastKey = key;
    _directoryChangedController.add(null);
  }

  @override
  Stream<void> get onDirectoryChanged => _directoryChangedController.stream;

  @override
  Future<Directory> getPhotoDirectory() async {
    // Capture the source before awaiting any platform calls. An in-flight
    // WebDAV request must never resolve to the manual directory on a switch.
    if (_devicePhotos) throw StateError('MediaStore has no photo directory');
    if (_custom) return _absolute(Directory(_config.customPhotoPath!));
    if (isWebDav) return getWebDavDirectory(sourceKey, create: true);
    return _directory(await getManualDirectory(), create: true);
  }

  /// The original shared directory stays at the same path for manual photos.
  /// Resolving it doesn't create it (e.g. on a read-only first launch).
  Future<Directory> getManualDirectory() async {
    if (_manualDirectory != null) return _absolute(_manualDirectory);
    final desktop = Platform.isLinux || Platform.isWindows || Platform.isMacOS;
    final external = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : null;
    final base = external ?? await getApplicationDocumentsDirectory();
    return Directory(
      '${_absolute(base).path}/${desktop ? 'OpenPhotoFrame' : 'photos'}',
    );
  }

  Future<Directory> getWebDavRoot() async {
    final manual = await getManualDirectory();
    return Directory('${manual.parent.path}/OpenPhotoFrame-WebDAV');
  }

  /// Also used to resume a migration to a previously selected account.
  Future<Directory> getWebDavDirectory(
    String key, {
    bool create = false,
  }) async {
    if (!RegExp(r'^webdav-[a-f0-9]{64}$').hasMatch(key)) {
      throw const FormatException('Invalid WebDAV source key');
    }
    final root = await _directory(await getWebDavRoot(), create: create);
    return _directory(Directory('${root.path}/$key'), create: create);
  }

  static Directory _absolute(Directory dir) {
    if (!dir.isAbsolute) {
      throw StateError('Expected absolute storage directory');
    }
    return dir;
  }

  static Future<Directory> _directory(
    Directory dir, {
    required bool create,
  }) async {
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      if (create) await dir.create();
    } else if (type != FileSystemEntityType.directory) {
      throw FileSystemException('Not a storage directory', dir.path);
    }
    return dir;
  }

  void dispose() {
    _config.removeListener(_onConfigChanged);
    _directoryChangedController.close();
  }
}
