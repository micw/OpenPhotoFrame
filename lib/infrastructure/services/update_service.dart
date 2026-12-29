import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../../domain/interfaces/config_provider.dart';
import 'native_updater_service.dart';

/// A release available on GitHub.
class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.tag,
    required this.downloadUrl,
    required this.assetName,
    this.releaseNotes,
  });

  /// Semantic version without leading 'v' (e.g. "1.11.0").
  final String version;
  final String tag;
  final String downloadUrl;
  final String assetName;
  final String? releaseNotes;
}

typedef UpdatePromptCallback = void Function(UpdateInfo info);

enum UpdateCheckStatus {
  available,
  current,
  busy,
  installing,
  unsupported,
  unavailable,
  failed,
}

class UpdateCheckResult {
  const UpdateCheckResult(
    this.status, {
    this.update,
    this.needsConfirmation = false,
  });

  final UpdateCheckStatus status;
  final UpdateInfo? update;

  /// Whether Android will ask on the frame before it installs.
  final bool needsConfirmation;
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
    bool? isAndroid,
    Future<bool> Function(String apkPath)? installApk,
  }) : _installApk = installApk ?? _installNatively,
       _config = configProvider,
       _isAndroid = isAndroid ?? Platform.isAndroid,
       _dio =
           dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)));

  static const _owner = 'ferni7';
  static const _repo = 'OpenPhotoFrame';

  /// Periodic fallback interval while the app keeps running.
  static const _checkInterval = Duration(hours: 8);

  /// Minimum gap between opportunistic checks (app start / resume) so frequent
  /// restarts or wake-ups don't hammer GitHub.
  static const _minCheckGap = Duration(hours: 4);

  final ConfigProvider _config;
  final bool _isAndroid;
  final Dio _dio;
  final Future<bool> Function(String apkPath) _installApk;
  final _log = Logger('UpdateService');

  Timer? _timer;
  bool _busy = false;

  /// Invoked when a (non-silent) update should be presented to the user.
  UpdatePromptCallback? onUpdateAvailable;

  double? _downloadProgress;
  double? get downloadProgress => _downloadProgress;

  bool _installing = false;
  bool get isInstalling => _installing;

  bool _installFailed = false;

  /// Whether the last download or install failed.
  bool get installFailed => _installFailed;

  void start() {
    if (!_isAndroid) return;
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
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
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

  /// Checks GitHub for a newer release. Returns the update if a newer one is
  /// available (and not skipped), else null. Triggers the silent install or the
  /// prompt callback as configured.
  Future<UpdateInfo?> checkForUpdate({bool manual = false}) async =>
      (await _checkForUpdate(manual: manual, allowSilentInstall: true)).update;

  /// The browser shows the result, so the frame does not prompt.
  Future<UpdateCheckResult> checkForUpdateFromWeb() => _checkForUpdate(
    manual: true,
    allowSilentInstall: false,
    prompt: false,
  );

  /// Starts installing [version], which the user chose in the browser, and
  /// returns without waiting for it. If GitHub now has a different release,
  /// returns that one without installing it.
  Future<UpdateCheckResult> installFromWeb(String version) async {
    final result = await checkForUpdateFromWeb();
    final update = result.update;
    if (update == null || update.version != version) return result;
    final needsConfirmation = !await canInstallSilently();
    if (_installing) return const UpdateCheckResult(UpdateCheckStatus.busy);
    _log.info('Installing ${update.version}, requested in the browser');
    unawaited(downloadAndInstall(update));
    return UpdateCheckResult(
      UpdateCheckStatus.installing,
      update: update,
      needsConfirmation: needsConfirmation,
    );
  }

  Future<UpdateCheckResult> _checkForUpdate({
    required bool manual,
    required bool allowSilentInstall,
    bool prompt = true,
  }) async {
    if (!_isAndroid) {
      return const UpdateCheckResult(UpdateCheckStatus.unsupported);
    }
    if (!manual && !_config.autoUpdateEnabled) {
      return const UpdateCheckResult(UpdateCheckStatus.unavailable);
    }
    if (_busy || _installing) {
      return const UpdateCheckResult(UpdateCheckStatus.busy);
    }
    _busy = true;
    try {
      final info = await _fetchLatest();
      _config.autoUpdateLastCheck = DateTime.now();
      await _config.save();
      if (info == null) {
        return const UpdateCheckResult(UpdateCheckStatus.unavailable);
      }

      final pkg = await PackageInfo.fromPlatform();
      if (_compareVersions(info.version, pkg.version) <= 0) {
        _log.info(
          'No newer release (current ${pkg.version}, latest ${info.version})',
        );
        return const UpdateCheckResult(UpdateCheckStatus.current);
      }
      if (!manual && _config.autoUpdateSkippedVersion == info.version) {
        _log.info('Update ${info.version} was skipped by user');
        return const UpdateCheckResult(UpdateCheckStatus.unavailable);
      }

      if (allowSilentInstall &&
          _config.autoUpdateSilent &&
          await canInstallSilently()) {
        _log.info('Silently updating to ${info.version}');
        await downloadAndInstall(info);
      } else if (prompt) {
        onUpdateAvailable?.call(info);
      }
      return UpdateCheckResult(UpdateCheckStatus.available, update: info);
    } catch (e, st) {
      _log.warning('Update check failed', e, st);
      return const UpdateCheckResult(UpdateCheckStatus.failed);
    } finally {
      _busy = false;
    }
  }

  /// Whether updates can install without a prompt: as Device Owner, or as
  /// root on devices with /system/xbin/su.
  static Future<bool> canInstallSilently() async =>
      await NativeUpdaterService.canInstallAsRoot() ||
      await NativeUpdaterService.isDeviceOwner();

  Future<UpdateInfo?> _fetchLatest() async {
    final res = await _dio.get(
      'https://api.github.com/repos/$_owner/$_repo/releases/latest',
      options: Options(
        responseType: ResponseType.json,
        receiveTimeout: const Duration(seconds: 15),
        headers: {'Accept': 'application/vnd.github+json'},
      ),
    );

    final data = res.data as Map<String, dynamic>;
    final tag = '${data['tag_name'] ?? ''}';
    if (tag.isEmpty) return null;
    final version = tag.startsWith('v') ? tag.substring(1) : tag;

    final assets = (data['assets'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final abis = await NativeUpdaterService.getSupportedAbis();
    final asset = _pickAsset(assets, abis);
    if (asset == null) {
      _log.warning('No installable APK asset found in latest release');
      return null;
    }

    return UpdateInfo(
      version: version,
      tag: tag,
      downloadUrl: '${asset['browser_download_url']}',
      assetName: '${asset['name']}',
      releaseNotes: data['body'] as String?,
    );
  }

  /// Picks the APK asset matching the device ABI, falling back to a universal
  /// APK (no ABI tag) and finally the first APK.
  Map<String, dynamic>? _pickAsset(
    List<Map<String, dynamic>> assets,
    List<String> abis,
  ) {
    final apks = assets
        .where((a) => '${a['name']}'.toLowerCase().endsWith('.apk'))
        .toList();
    if (apks.isEmpty) return null;

    for (final abi in abis) {
      for (final apk in apks) {
        if ('${apk['name']}'.toLowerCase().contains(abi.toLowerCase())) {
          return apk;
        }
      }
    }
    for (final apk in apks) {
      final name = '${apk['name']}'.toLowerCase();
      if (!name.contains('arm') && !name.contains('x86')) return apk;
    }
    return apks.first;
  }

  /// Compares two dotted versions. Returns >0 if [a] is newer than [b].
  int _compareVersions(String a, String b) {
    List<int> parse(String v) => v
        .split(RegExp(r'[+\- ]'))
        .first
        .split('.')
        .map((part) => int.tryParse(part.trim()) ?? 0)
        .toList();

    final pa = parse(a);
    final pb = parse(b);
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < len; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  /// Remembers [info] as skipped so it is not prompted again.
  Future<void> skip(UpdateInfo info) async {
    _config.autoUpdateSkippedVersion = info.version;
    await _config.save();
  }

  /// Downloads the APK and triggers installation (silent or prompted).
  Future<bool> downloadAndInstall(UpdateInfo info) async {
    if (_installing) return false;
    _installing = true;
    _installFailed = false;
    _downloadProgress = 0;
    notifyListeners();
    var installed = false;
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${info.assetName}');
      await _dio.download(
        info.downloadUrl,
        file.path,
        // Without this, a stalled download blocks every later update.
        options: Options(receiveTimeout: const Duration(seconds: 60)),
        onReceiveProgress: (received, total) {
          if (total > 0) {
            _downloadProgress = received / total;
            notifyListeners();
          }
        },
      );
      _downloadProgress = null;
      notifyListeners();
      return installed = await _installApk(file.path);
    } catch (e, st) {
      _log.warning('Download/install failed', e, st);
      return false;
    } finally {
      _installing = false;
      _installFailed = !installed;
      _downloadProgress = null;
      notifyListeners();
    }
  }

  static Future<bool> _installNatively(String apkPath) async =>
      await NativeUpdaterService.canInstallAsRoot()
      ? await NativeUpdaterService.installApkAsRoot(apkPath)
      : await NativeUpdaterService.installApk(apkPath);
}
