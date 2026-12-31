import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/models/update_channel.dart';
import 'native_updater_service.dart';
import 'update_release.dart';

export 'update_release.dart' show UpdateInfo;

enum UpdateCheckStatus {
  checking,
  upToDate,
  available,
  downloading,
  preparingInstall,
  installStarted,
  installFailed,
  skipped,
  incompatible,
  failed,
  unavailable,
}

typedef UpdatePromptCallback = void Function(UpdateInfo info);

/// Inputs to the release check, replaceable by tests without installing an APK.
class UpdatePlatform {
  const UpdatePlatform();
  bool get supported => Platform.isAndroid;
  Future<Directory> temporaryDirectory() => getTemporaryDirectory();
  Future<bool> installApk(String path) => NativeUpdaterService.installApk(path);
  Future<String> installedVersion() async =>
      (await PackageInfo.fromPlatform()).version;
  Future<List<String>> supportedAbis() => NativeUpdaterService.getSupportedAbis();
  Future<bool> isDeviceOwner() => NativeUpdaterService.isDeviceOwner();
}

/// Opt-in self-update against GitHub releases.
///
/// Checks at most once per [_checkInterval], compares against the installed
/// version, and either installs silently (Device Owner + opt-in) or asks the
/// UI to prompt the user. Not included in Play Store builds.
class UpdateService extends ChangeNotifier with WidgetsBindingObserver {
  UpdateService({
    required ConfigProvider configProvider,
    Dio? dio,
    UpdatePlatform platform = const UpdatePlatform(),
  })  : _config = configProvider,
        _platform = platform,
        _dio = dio ?? Dio();

  static const _owner = 'micw';
  static const _repo = 'OpenPhotoFrame';

  /// Periodic fallback interval while the app keeps running.
  static const _checkInterval = Duration(hours: 8);

  /// Minimum gap between opportunistic checks (app start / resume) so frequent
  /// restarts or wake-ups don't hammer GitHub.
  static const _minCheckGap = Duration(hours: 4);

  final ConfigProvider _config;
  final UpdatePlatform _platform;
  bool _disposed = false;
  final Dio _dio;
  final _log = Logger('UpdateService');

  Timer? _timer;
  bool _busy = false;
  bool get isBusy => _busy || _installing;

  /// Invoked when a (non-silent) update should be presented to the user.
  UpdatePromptCallback? onUpdateAvailable;

  double? _downloadProgress;
  double? get downloadProgress => _downloadProgress;

  bool _installing = false;
  bool get isInstalling => _installing;

  void start() {
    if (!Platform.isAndroid) return;
    _timer?.cancel();
    // 8h periodic fallback while the app stays alive.
    _timer = Timer.periodic(_checkInterval, (_) => checkForUpdate());
    // Check on every resume (e.g. the frame waking from its night schedule),
    // and once at startup.
    WidgetsBinding.instance.addObserver(this);
    unawaited(_maybeCheckOpportunistic());
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (_timer != null) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_maybeCheckOpportunistic());
    }
  }

  /// A check triggered by app start or resume, throttled to at most once per
  /// [_minCheckGap] so restarts/wake-ups don't check too often.
  Future<void> _maybeCheckOpportunistic() async {
    if (!_config.autoUpdateEnabled) return;
    final last = _config.autoUpdateLastCheck;
    if (last != null && DateTime.now().difference(last) < _minCheckGap) {
      return;
    }
    await checkForUpdate();
  }

  UpdateCheckStatus? _status;
  UpdateChannel? _checkedChannel;
  UpdateCheckStatus? get lastStatus =>
      _checkedChannel == _config.autoUpdateChannel ? _status : null;

  /// Check the selected channel; a result from a previous choice is not
  /// applicable to the currently displayed channel.
  Future<UpdateInfo?> checkForUpdate({bool manual = false}) async {
    if (_disposed || _busy || (!manual && !_config.autoUpdateEnabled)) return null;
    final channel = _config.autoUpdateChannel;
    bool current() => !_disposed && channel == _config.autoUpdateChannel;
    _checkedChannel = channel;
    if (!_platform.supported) {
      _status = UpdateCheckStatus.unavailable;
      notifyListeners();
      return null;
    }
    _busy = true;
    _status = UpdateCheckStatus.checking;
    notifyListeners();
    try {
      final info = await _fetch(channel);
      if (!current()) return null;
      _config.autoUpdateLastCheck = DateTime.now();
      await _config.save();
      if (!current()) return null;
      if (info == null) {
        _status = UpdateCheckStatus.upToDate;
        return null;
      }
      if (!manual && _config.autoUpdateSkippedVersion == info.version) {
        _status = UpdateCheckStatus.skipped;
        return null;
      }
      final silent = _config.autoUpdateSilent && await _platform.isDeviceOwner();
      if (!current()) return null;
      if (silent) {
        _status = UpdateCheckStatus.downloading;
        final accepted = await downloadAndInstall(info);
        // Android has only committed the session, not confirmed installation.
        _status = accepted
            ? UpdateCheckStatus.installStarted
            : UpdateCheckStatus.installFailed;
      } else {
        _status = UpdateCheckStatus.available;
        onUpdateAvailable?.call(info);
      }
      return info;
    } on NoCompatibleApk {
      _status = UpdateCheckStatus.incompatible;
      return null;
    } catch (e, st) {
      _log.warning('Update check failed', e, st);
      _status = UpdateCheckStatus.failed;
      return null;
    } finally {
      _busy = false;
      if (!current()) _status = null;
      if (!_disposed) notifyListeners();
    }
  }

  Future<UpdateInfo?> _fetch(UpdateChannel channel) async {
    final development = channel == UpdateChannel.development;
    final endpoint = development ? 'tags/dev-latest' : 'latest';
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.github.com/repos/$_owner/$_repo/releases/$endpoint',
      options: Options(
        responseType: ResponseType.json,
        headers: {'Accept': 'application/vnd.github+json'},
        validateStatus: (status) =>
            status == 200 || (development && status == 404),
      ),
    );
    // The publisher retires dev-latest once a stable release supersedes it.
    // Other errors must not be presented as a successful stable check.
    if (development && res.statusCode == 404) {
      return _fetch(UpdateChannel.stable);
    }
    if (res.statusCode != 200 || res.data == null) {
      throw const FormatException('Missing release');
    }
    final abis = await _platform.supportedAbis();
    if (abis.isEmpty) throw StateError('Cannot determine device ABI');
    return selectUpdate(
      release: res.data!,
      channel: channel,
      installedVersion: await _platform.installedVersion(),
      abis: abis,
    );
  }

  /// Remembers [info] as skipped so it is not prompted again.
  Future<void> skip(UpdateInfo info) async {
    _config.autoUpdateSkippedVersion = info.version;
    await _config.save();
    _status = UpdateCheckStatus.skipped;
    if (!_disposed) notifyListeners();
  }

  /// Downloads the APK and triggers installation (silent or prompted).
  Future<bool> downloadAndInstall(UpdateInfo info) async {
    if (_disposed || _installing) return false;
    _installing = true;
    _downloadProgress = null;
    notifyListeners();
    try {
      final dir = await _platform.temporaryDirectory();
      final file = File('${dir.path}/${info.assetName}');
      await _dio.download(
        info.downloadUrl,
        file.path,
        onReceiveProgress: (received, total) {
          if (_disposed || total <= 0) return;
          final progress = (received / total).clamp(0.0, 1.0);
          if (_downloadProgress != null &&
              (progress * 100).floor() == (_downloadProgress! * 100).floor()) {
            return;
          }
          _downloadProgress = progress;
          notifyListeners();
        },
      );
      _downloadProgress = null;
      if (_status == UpdateCheckStatus.downloading) {
        _status = UpdateCheckStatus.preparingInstall;
      }
      if (!_disposed) notifyListeners();
      return await _platform.installApk(file.path);
    } catch (e, st) {
      _log.warning('Download/install failed', e, st);
      return false;
    } finally {
      _installing = false;
      _downloadProgress = null;
      if (!_disposed) notifyListeners();
    }
  }
}
