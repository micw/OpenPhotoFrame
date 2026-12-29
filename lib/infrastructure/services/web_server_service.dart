import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'native_screen_control_service.dart';

import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/storage_provider.dart';
import '../../l10n/app_localizations.dart';
import 'icloud_album_source_config.dart';
import 'log_redaction.dart';
import 'photo_service.dart';
import 'settings_service.dart';
import 'update_service.dart';
import 'webdav_source_config.dart';

class WebServerService {
  static const int port = 8080;

  WebServerService({
    required ConfigProvider configProvider,
    required PhotoService photoService,
    required StorageProvider storageProvider,
    required UpdateService updateService,
    required SettingsService settingsService,
    AssetBundle? assets,
  })  : _config = configProvider,
        _photoService = photoService,
        _storageProvider = storageProvider,
        _updateService = updateService,
        _settings = settingsService,
        _assets = assets ?? rootBundle;

  final ConfigProvider _config;
  final PhotoService _photoService;
  final StorageProvider _storageProvider;
  final UpdateService _updateService;
  final SettingsService _settings;
  final AssetBundle _assets;
  final _log = Logger('WebServerService');

  HttpServer? _server;
  String? _lanIp;
  StreamSubscription<LogRecord>? _logSub;
  final DateTime _startTime = DateTime.now();

  static const int _maxLogEntries = 500;
  final List<Map<String, String>> _logBuffer = [];

  Set<String> _runningPackages = {};
  DateTime? _lastProcessScan;
  bool _processScanInFlight = false;

  String? get lanIp => _lanIp;
  int? get boundPort => _server?.port;
  String? get serverUrl => _lanIp != null && boundPort != null
      ? 'http://$_lanIp:$boundPort'
      : null;

  Future<void> start({InternetAddress? address, int listenPort = port}) async {
    // Capture all app log records into a rolling buffer
    _logSub = Logger.root.onRecord.listen((r) {
      final entry = <String, String>{
        't': r.time.toIso8601String(),
        'l': r.level.name,
        'm': redactSecrets(r.message),
      };
      if (r.error != null) entry['e'] = redactSecrets(r.error.toString());
      _logBuffer.add(entry);
      if (_logBuffer.length > _maxLogEntries) _logBuffer.removeAt(0);
    });

    try {
      await refreshLanIp();
      _server = await HttpServer.bind(address ?? InternetAddress.anyIPv4, listenPort);
      _log.info('Web settings server on port $boundPort (LAN: $_lanIp)');
      _handleRequests();
    } catch (e) {
      _log.severe('Failed to start web server on port $listenPort: $e');
    }
  }

  Future<void> stop() async {
    await _logSub?.cancel();
    _logSub = null;
    await _server?.close(force: true);
    _server = null;
  }

  void _handleRequests() {
    _server?.listen((HttpRequest request) async {
      try {
        await _route(request);
      } catch (e, st) {
        _log.warning(
            'Error handling ${request.method} ${request.uri.path}', e, st);
        _sendError(request, 500, 'Internal server error');
      }
    });
  }

  Future<void> _route(HttpRequest request) async {
    final method = request.method;
    final path = request.uri.path;

    if (path != '/metrics') {
      if (!_isTrustedHost(request)) {
        _sendError(
          request,
          403,
          "Open this page with the frame's IP address, or set a web UI "
              'password on the frame.',
        );
        return;
      }
      if (_isFromAnotherSite(request)) {
        _sendError(request, 403, 'Requests from other websites are not allowed');
        return;
      }
    }

    // /metrics stays open so Prometheus keeps scraping without credentials. It
    // exposes only counters and gauges — no album URLs, tokens or log lines.
    // Everything else, including /api/config and /api/log, requires the password
    // when one is set.
    if (path != '/metrics' && !_isAuthorized(request)) {
      _sendUnauthorized(request);
      return;
    }

    if (method == 'GET' && path == '/') {
      await _serveSettings(request);
    } else if (method == 'GET' && _pageAssets.containsKey(path)) {
      _sendPage(
        request,
        _pageAssets[path]!,
        await _assets.loadString('assets/settings$path'),
      );
    } else if (method == 'GET' && path == '/api/config') {
      _sendJson(request, await _settings.readForBrowser());
    } else if (method == 'POST' && path == '/api/config') {
      await _handleSaveConfig(request);
    } else if (method == 'GET' && path == '/api/status') {
      _sendJson(request, _buildStatusMap());
    } else if (method == 'POST' && path == '/api/sync') {
      await _handleTriggerSync(request);
    } else if (method == 'POST' && path == '/api/update/check') {
      _sendUpdateResult(request, await _updateService.checkForUpdateFromWeb());
    } else if (method == 'POST' && path == '/api/update/install') {
      await _handleUpdateInstall(request);
    } else if (method == 'GET' && path == '/api/update') {
      _sendJson(request, {
        'installed_version': await _installedVersion(),
        'installing': _updateService.isInstalling,
        'progress': _updateService.downloadProgress,
        'failed': _updateService.installFailed,
      });
    } else if (method == 'POST' && path == '/api/photos') {
      await _handleUploadPhoto(request);
    } else if (method == 'GET' && path == '/api/log') {
      _sendJson(request, {'entries': List<Map<String, String>>.from(_logBuffer.reversed)});
    } else if (method == 'GET' && path == '/metrics') {
      await _serveMetrics(request);
    } else {
      _sendError(request, 404, 'Not found');
    }
  }

  // ---------------------------------------------------------------------------
  // Requests from other websites
  // ---------------------------------------------------------------------------

  /// Browsers send Origin with every POST. Clients such as curl omit it.
  /// The scheme is ignored because an HTTPS proxy may forward plain HTTP.
  static bool _isFromAnotherSite(HttpRequest request) {
    final origins = request.headers['origin'];
    if (origins == null) return false;
    final origin = origins.length == 1 ? Uri.tryParse(origins.single) : null;
    if (origin == null || origin.host.isEmpty) return true;
    return origin.authority != _hostHeader(request)?.authority &&
        origin.authority != request.requestedUri.authority;
  }

  /// A website can point its own domain at the frame's address, and its
  /// requests then look like the frame's own. Without a password, accept only
  /// IP addresses and names that public DNS cannot provide. With a password,
  /// the browser does not send it to a different domain.
  bool _isTrustedHost(HttpRequest request) {
    if (_config.webUiPassword.isNotEmpty) return true;
    // X-Forwarded-Host is ignored here because such a page could set it.
    final host = _hostHeader(request)?.host.replaceFirst(RegExp(r'\.$'), '');
    if (host == null || host.isEmpty) return false;
    return InternetAddress.tryParse(host) != null ||
        !host.contains('.') ||
        _localSuffixes.any(host.endsWith);
  }

  static const _localSuffixes = [
    '.local', '.localhost', '.localdomain', '.lan', '.home', '.home.arpa',
    '.internal', '.fritz.box', //
  ];

  static Uri? _hostHeader(HttpRequest request) {
    final values = request.headers[HttpHeaders.hostHeader];
    if (values == null || values.length != 1) return null;
    return Uri.tryParse('http://${values.single}');
  }

  // ---------------------------------------------------------------------------
  // Authentication
  // ---------------------------------------------------------------------------

  /// HTTP Basic auth against [ConfigProvider.webUiPassword]. Any username is
  /// accepted — only the password is checked. An empty configured password
  /// disables authentication entirely.
  bool _isAuthorized(HttpRequest request) {
    final expected = _config.webUiPassword;
    if (expected.isEmpty) return true;

    final header = request.headers.value(HttpHeaders.authorizationHeader);
    if (header == null || !header.toLowerCase().startsWith('basic ')) return false;

    String decoded;
    try {
      decoded = utf8.decode(base64.decode(header.substring(6).trim()));
    } catch (_) {
      return false;
    }
    final sep = decoded.indexOf(':');
    if (sep < 0) return false;

    return _constantTimeEquals(decoded.substring(sep + 1), expected);
  }

  /// Compares without leaking length or position through timing. Not critical on
  /// a LAN device, but cheap.
  static bool _constantTimeEquals(String a, String b) {
    final ab = utf8.encode(a);
    final bb = utf8.encode(b);
    var diff = ab.length ^ bb.length;
    for (var i = 0; i < ab.length && i < bb.length; i++) {
      diff |= ab[i] ^ bb[i];
    }
    return diff == 0;
  }

  void _sendUnauthorized(HttpRequest request) {
    request.response
      ..statusCode = HttpStatus.unauthorized
      ..headers.set(HttpHeaders.wwwAuthenticateHeader,
          'Basic realm="OpenPhotoFrame", charset="UTF-8"')
      ..headers.contentType = ContentType.text
      ..write('Unauthorized');
    request.response.close();
  }

  // ---------------------------------------------------------------------------
  // Handlers
  // ---------------------------------------------------------------------------

  Future<void> _handleSaveConfig(HttpRequest request) async {
    final result = await _applySettings(request, required: true);
    if (result == null) return;
    // Like the frame's settings screen, get photos from a changed source now.
    final startSync =
        result.changedKeys.any(_sourceKeys.contains) &&
        _isRemoteSourceConfigured;
    _sendJson(request, {
      ..._saveResponse(result),
      if (startSync) 'sync': _requestSync(),
    });
  }

  static const _sourceKeys = {
    'active_source',
    'icloud_album',
    'nextcloud_url',
    'nextcloud_folders',
  };

  bool get _isRemoteSourceConfigured {
    final type = _config.activeSourceType;
    final source = _config.getSourceConfig(type);
    return switch (type) {
      'icloud_album' => ICloudAlbumSourceConfig.fromMap(source).isValid,
      'nextcloud_link' => WebDavSourceConfig.fromMap(source).url.isNotEmpty,
      _ => false,
    };
  }

  /// Requests a sync without waiting for it. Returns the outcome's name.
  String _requestSync() {
    final sync = _photoService.requestSync();
    unawaited(
      sync.done.catchError((Object e) {
        _log.warning('Web-triggered sync error: $e');
      }),
    );
    return sync.outcome.name;
  }

  Map<String, dynamic> _saveResponse(SettingsSaveResult result) => {
    'ok': true,
    'revision': result.revision,
    'warnings': result.warnings,
  };

  /// Saves the edits in the request body. On failure, sends the error response
  /// and returns null.
  Future<SettingsSaveResult?> _applySettings(
    HttpRequest request, {
    required bool required,
  }) async {
    final body = await utf8.decodeStream(request);
    Object? decoded;
    try {
      decoded = body.trim().isEmpty && !required
          ? {'revision': _settings.revision, 'changes': <String, Object?>{}}
          : jsonDecode(body);
    } on FormatException {
      _sendError(request, 400, 'Invalid JSON');
      return null;
    }
    if (decoded is! Map ||
        decoded['revision'] is! String ||
        decoded['changes'] is! Map) {
      // Pages from before revisions send the whole form, which can undo
      // changes made elsewhere.
      _sendError(request, 409, 'This page is out of date. Reload it.');
      return null;
    }

    try {
      return await _settings.apply(
        revision: decoded['revision'] as String,
        changes: Map<String, Object?>.from(decoded['changes'] as Map),
      );
    } on SettingsValidationException catch (error) {
      _sendError(request, 400, 'Some settings are not valid', {
        'fields': error.errors,
      });
    } on SettingsConflictException catch (error) {
      _sendError(request, 409, 'These settings changed on the frame', {
        'conflicts': error.keys.toList(),
        'revision': error.revision,
      });
    } on SettingsWriteException catch (error) {
      _log.severe('Failed to save settings', error.cause);
      _sendError(request, 500, 'The frame could not write its settings file');
    }
    return null;
  }

  Map<String, dynamic> _buildStatusMap() {
    final lastSync = _config.lastSuccessfulSync;
    return {
      'photo_count': _photoService.photoCount,
      'is_syncing': _photoService.isSyncing,
      'last_sync_iso': lastSync?.toIso8601String(),
      'last_sync_result': _photoService.syncStatus?.kind.name,
    };
  }

  /// Saves any edits in the request body, then requests one sync. A failed
  /// save does not start a sync.
  Future<void> _handleTriggerSync(HttpRequest request) async {
    final result = await _applySettings(request, required: false);
    if (result == null) return;
    _sendJson(request, {..._saveResponse(result), 'sync': _requestSync()});
  }

  Future<String> _installedVersion() async {
    try {
      return (await PackageInfo.fromPlatform()).version.trim();
    } catch (error) {
      _log.warning('Could not read the installed version', error);
      return '';
    }
  }

  Future<void> _serveSettings(HttpRequest request) async {
    final version = await _installedVersion();
    final suffix = version.isEmpty ? '' : ' ${const HtmlEscape().convert(version)}';
    final template = await _assets.loadString('assets/settings/index.html');
    _sendPage(
      request,
      ContentType.html,
      _addSettingText(template).replaceAll('@@APP_VERSION@@', suffix),
    );
  }

  /// The only files served besides the page itself.
  static final Map<String, ContentType> _pageAssets = {
    '/settings.css': ContentType('text', 'css', charset: 'utf-8'),
    '/settings.js': ContentType('text', 'javascript', charset: 'utf-8'),
    '/browser.js': ContentType('text', 'javascript', charset: 'utf-8'),
  };

  /// Fills in labels, ranges and options from the setting definitions.
  /// The rest of the page is English, so these are too.
  static String _addSettingText(String template) {
    final l10n = lookupAppLocalizations(const Locale('en'));
    String text(SettingText? value) =>
        const HtmlEscape().convert(value!(l10n));
    return template.replaceAllMapped(
      RegExp(r'@@(\w+):(\w+)(?:/(\w*))?@@'),
      (match) {
        final field = settingField(match[2]!);
        return switch (match[1]) {
          'label' => text(field.label),
          'hint' => text(field.hint),
          'toggle' => text(field.toggleLabel),
          'option' => text(field.option(match[3]!).label),
          'range' =>
            'min="${field.range!.min}" max="${field.range!.max}" '
                'step="${field.range!.sliderStep}"',
          // The same range for a number box in seconds.
          'seconds' => _secondsRange(field),
          'options' => [
            for (final option in field.options)
              '<option value="${option.value}">${text(option.label)}</option>',
          ].join(),
          _ => throw StateError('Unknown placeholder ${match[0]}'),
        };
      },
    );
  }

  static String _secondsRange(SettingField field) {
    final range = field.range!;
    final perSecond = field.key.endsWith('_ms') ? 1000 : 1;
    return 'min="${range.min / perSecond}" max="${range.max / perSecond}" '
        'step="${range.step / perSecond}"';
  }

  /// The body names the version that the user saw. The frame looks up the
  /// download itself, so a request cannot choose what gets installed.
  Future<void> _handleUpdateInstall(HttpRequest request) async {
    Object? body;
    try {
      body = jsonDecode(await utf8.decodeStream(request));
    } on FormatException {
      body = null;
    }
    final version = body is Map ? body['version'] : null;
    if (version is! String || version.isEmpty) {
      _sendError(request, 400, 'Missing version');
      return;
    }
    _sendUpdateResult(request, await _updateService.installFromWeb(version));
  }

  void _sendUpdateResult(HttpRequest request, UpdateCheckResult result) =>
      _sendJson(request, {
        'status': result.status.name,
        if (result.update case final update?) 'version': update.version,
        if (result.needsConfirmation) 'needs_confirmation': true,
      });

  Future<void> _handleUploadPhoto(HttpRequest request) async {
    final filename = request.uri.queryParameters['filename'] ?? '';
    if (filename.isEmpty || filename.contains('/') || filename.contains('..')) {
      _sendError(request, 400, 'Missing or invalid filename parameter');
      return;
    }

    final dir = await _storageProvider.getPhotoDirectory();
    await dir.create(recursive: true);

    final bytes = await request.fold<List<int>>(
      [],
      (acc, chunk) => acc..addAll(chunk),
    );

    await File('${dir.path}/$filename').writeAsBytes(bytes);
    _log.info('Uploaded photo: $filename (${bytes.length} bytes)');
    _sendJson(request, {'ok': true, 'filename': filename});
  }

  // ---------------------------------------------------------------------------
  // Prometheus metrics
  // ---------------------------------------------------------------------------

  static bool _isPackageName(String name) {
    if (!name.contains('.')) return false;
    const knownTlds = {'com', 'net', 'io', 'org', 'android', 'uk', 'au', 'de', 'fr', 'co'};
    return knownTlds.contains(name.split('.').first);
  }

  Future<void> _refreshProcessStatus() async {
    final now = DateTime.now();
    if (_lastProcessScan != null && now.difference(_lastProcessScan!).inSeconds < 60) return;
    // Only ever run one scan at a time. Without this a slow scan lets every
    // subsequent scrape start another one on top of it.
    if (_processScanInFlight) return;
    // Mark the attempt up front, not on success. If the scan hangs, the throttle
    // above must still hold it off — otherwise the stuck scans pile up and the
    // forks starve the device.
    _lastProcessScan = now;
    _processScanInFlight = true;
    // /proc is mounted with hidepid=2 on Android — the app can only see its own PID
    // without root. Use su to list process names as root.
    //
    // This deliberately runs a single `ps` rather than walking /proc/[0-9]*/cmdline:
    // the old shell loop forked two processes per PID (~520 on this hardware) every
    // scan, which was enough process churn to wedge a low-end frame.
    try {
      final result = await Process.run(
        '/system/xbin/su',
        ['0', 'ps', '-A', '-o', 'NAME'],
      ).timeout(const Duration(seconds: 10));
      final found = <String>{};
      for (final line in (result.stdout as String).split('\n')) {
        final base = line.trim().split(':').first;
        if (_isPackageName(base)) found.add(base);
      }
      _runningPackages = found;
    } on TimeoutException {
      _log.warning('Process scan timed out after 10s; keeping previous results');
    } catch (e) {
      _log.fine('Process scan error: $e');
    } finally {
      _processScanInFlight = false;
    }
  }

  Future<void> _serveMetrics(HttpRequest request) async {
    final buf = StringBuffer();

    void gauge(String name, String help, num value) {
      buf.writeln('# HELP $name $help');
      buf.writeln('# TYPE $name gauge');
      buf.writeln('$name $value');
    }

    void counter(String name, String help, num value) {
      buf.writeln('# HELP $name $help');
      buf.writeln('# TYPE $name counter');
      buf.writeln('${name}_total $value');
    }

    final uptime = DateTime.now().difference(_startTime).inSeconds;
    gauge('opf_uptime_seconds', 'Seconds since the app started', uptime);

    // Dart process memory
    gauge('opf_process_rss_bytes', 'Resident set size of the app process', ProcessInfo.currentRss);

    // Flutter image cache
    final cache = PaintingBinding.instance.imageCache;
    gauge('opf_image_cache_bytes', 'Bytes currently used by Flutter image cache', cache.currentSizeBytes);
    gauge('opf_image_cache_max_bytes', 'Maximum bytes allowed in Flutter image cache', cache.maximumSizeBytes);
    gauge('opf_image_cache_count', 'Images currently in Flutter image cache', cache.currentSize);
    gauge('opf_image_cache_max_count', 'Maximum images allowed in Flutter image cache', cache.maximumSize);

    // Photos
    gauge('opf_photo_count', 'Photos available in local storage', _photoService.photoCount);
    gauge('opf_sync_in_progress', '1 if a sync is currently running', _photoService.isSyncing ? 1 : 0);
    counter('opf_sync', 'Successful syncs completed', _photoService.syncCount);
    counter('opf_sync_error', 'Syncs that ended in an error', _photoService.syncErrorCount);

    final lastSync = _config.lastSuccessfulSync;
    if (lastSync != null) {
      gauge('opf_last_sync_timestamp_seconds', 'Unix timestamp of last successful sync',
          lastSync.millisecondsSinceEpoch / 1000.0);
    }

    // Slideshow
    counter('opf_photo_display', 'Total photo display events since app start', _photoService.photoDisplayCount);
    final lastShown = _photoService.lastPhotoShownAt;
    if (lastShown != null) {
      gauge('opf_last_photo_shown_timestamp_seconds',
          'Unix timestamp of the last time a photo was displayed', lastShown.millisecondsSinceEpoch / 1000.0);
    }

    // Per-photo display counts and modification dates
    final photos = _photoService.allPhotos;
    if (photos.isNotEmpty) {
      buf.writeln('# HELP opf_photo_display_count_total Times each photo has been shown since app start');
      buf.writeln('# TYPE opf_photo_display_count_total counter');
      for (final photo in photos) {
        final name = photo.file.path.split('/').last.replaceAll('"', '');
        final freshnessTs = (photo.date.millisecondsSinceEpoch / 1000).floor();
        buf.writeln('opf_photo_display_count_total{photo="$name",freshness_date="$freshnessTs"} ${photo.displayCount}');
      }
    }

    // Android / JVM memory (no-op on non-Android)
    final androidMem = await NativeScreenControlService.getMemoryInfo();
    if (androidMem.isNotEmpty) {
      gauge('opf_android_system_avail_mem_bytes', 'Available system memory reported by Android', androidMem['system_avail_mem_bytes'] ?? 0);
      gauge('opf_android_system_total_mem_bytes', 'Total system memory reported by Android', androidMem['system_total_mem_bytes'] ?? 0);
      gauge('opf_android_low_mem_threshold_bytes', 'Android OOM threshold — system is in low-memory state below this', androidMem['system_low_mem_threshold_bytes'] ?? 0);
      gauge('opf_android_low_memory', '1 if Android reports the system is in a low-memory state', androidMem['system_low_memory'] ?? 0);
      gauge('opf_jvm_total_bytes', 'JVM total heap size', androidMem['jvm_total_bytes'] ?? 0);
      gauge('opf_jvm_free_bytes', 'JVM free heap', androidMem['jvm_free_bytes'] ?? 0);
      gauge('opf_jvm_max_bytes', 'JVM maximum heap size', androidMem['jvm_max_bytes'] ?? 0);
      gauge('opf_native_heap_allocated_bytes', 'Native heap bytes currently allocated', androidMem['native_heap_allocated_bytes'] ?? 0);
      gauge('opf_native_heap_size_bytes', 'Native heap total size', androidMem['native_heap_size_bytes'] ?? 0);
      final jiffies = androidMem['process_cpu_jiffies_total'] ?? 0;
      // Jiffies run at 100Hz on Android → divide by 100 for CPU seconds
      counter('opf_process_cpu_seconds', 'Total CPU time used by the app process', jiffies / 100.0);
    }

    // Storage
    if (androidMem.containsKey('storage_total_bytes')) {
      gauge('opf_storage_total_bytes', 'Total bytes on the storage partition used by photos', androidMem['storage_total_bytes']!);
      gauge('opf_storage_free_bytes', 'Free bytes on the storage partition', androidMem['storage_free_bytes'] ?? 0);
      gauge('opf_storage_avail_bytes', 'Available bytes on the storage partition for app use', androidMem['storage_avail_bytes'] ?? 0);
    }

    try {
      final photoDir = await _storageProvider.getPhotoDirectory();
      if (await photoDir.exists()) {
        var photoBytes = 0;
        await for (final entity in photoDir.list()) {
          if (entity is File) photoBytes += await entity.length();
        }
        gauge('opf_photo_storage_bytes', 'Bytes used by downloaded photos on disk', photoBytes);
      }
    } catch (_) {}

    // Thermal zones
    final thermal = await NativeScreenControlService.getThermalInfo();
    if (thermal.isNotEmpty) {
      buf.writeln('# HELP opf_thermal_zone_celsius Temperature of each Android thermal zone');
      buf.writeln('# TYPE opf_thermal_zone_celsius gauge');
      for (final entry in thermal.entries) {
        buf.writeln('opf_thermal_zone_celsius{zone="${entry.key}"} ${entry.value}');
      }
    }

    // Running Android processes — refreshed at most once per 60s
    await _refreshProcessStatus();
    if (_runningPackages.isNotEmpty) {
      buf.writeln('# HELP opf_process_running 1 if the named Android process is currently running');
      buf.writeln('# TYPE opf_process_running gauge');
      for (final pkg in _runningPackages) {
        buf.writeln('opf_process_running{process="$pkg"} 1');
      }
    }

    // eMMC I/O errors from kernel ring buffer, with per-sector labels.
    final ioErrors = await _fetchEmmcIoErrors();
    if (ioErrors != null) {
      buf.writeln('# HELP opf_emmc_io_errors_total eMMC I/O error events reported by the kernel since last boot');
      buf.writeln('# TYPE opf_emmc_io_errors_total counter');
      if (ioErrors.isEmpty) {
        buf.writeln('opf_emmc_io_errors_total{dev="none",sector="none"} 0');
      } else {
        // Aggregate by (dev, sector) so each bad sector gets its own label set.
        final counts = <(String, String), int>{};
        for (final e in ioErrors) {
          final key = (e.dev, e.sector);
          counts[key] = (counts[key] ?? 0) + 1;
        }
        for (final entry in counts.entries) {
          final dev = entry.key.$1;
          final sector = entry.key.$2;
          buf.writeln('opf_emmc_io_errors_total{dev="$dev",sector="$sector"} ${entry.value}');
        }
      }
    }

    request.response
      ..statusCode = 200
      ..headers.set('Content-Type', 'text/plain; version=0.0.4; charset=utf-8')
      ..write(buf.toString());
    await request.response.close();
  }

  // ---------------------------------------------------------------------------
  // eMMC health
  // ---------------------------------------------------------------------------

  // Tracks which error lines have already been logged so we don't spam on every scrape.
  static final Set<String> _loggedEmmcErrors = {};
  static final _emmcLog = Logger('WebServerService.emmc');

  // Returns parsed eMMC errors: list of (dev, sector, rawLine) records.
  // Also logs new errors so sector numbers survive in logcat before the
  // device potentially becomes unresponsive.
  static Future<List<({String dev, String sector, String raw})>?> _fetchEmmcIoErrors() async {
    try {
      final result = await Process.run('dmesg', []);
      final lines = (result.stdout as String).split('\n');
      final errors = <({String dev, String sector, String raw})>[];
      for (final line in lines) {
        if (!line.contains('I/O error') || !line.contains('mmcblk')) continue;
        final devMatch    = RegExp(r'dev\s+(\S+?)(?:,|$)').firstMatch(line);
        final sectorMatch = RegExp(r'sector\s+(\d+)').firstMatch(line);
        final dev    = devMatch?.group(1)    ?? 'unknown';
        final sector = sectorMatch?.group(1) ?? 'unknown';
        errors.add((dev: dev, sector: sector, raw: line.trim()));
        if (_loggedEmmcErrors.add(line)) {
          _emmcLog.warning('eMMC I/O error — dev=$dev sector=$sector: $line');
        }
      }
      return errors;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Response helpers
  // ---------------------------------------------------------------------------

  void _sendJson(HttpRequest req, Map<String, dynamic> data) {
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(jsonEncode(data));
    req.response.close();
  }

  void _sendPage(HttpRequest req, ContentType type, String body) {
    req.response
      ..statusCode = 200
      ..headers.contentType = type
      // An app update must not leave an old script in the browser.
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set('X-Content-Type-Options', 'nosniff')
      ..headers.set(
        'Content-Security-Policy',
        "default-src 'none'; script-src 'self'; connect-src 'self'; "
            "style-src 'self' 'unsafe-inline'; form-action 'none'; "
            "base-uri 'none'; frame-ancestors 'none'",
      )
      ..write(body);
    req.response.close();
  }

  void _sendError(
    HttpRequest req,
    int code,
    String message, [
    Map<String, dynamic> details = const {},
  ]) {
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': message, ...details}));
    req.response.close();
  }

  // ---------------------------------------------------------------------------
  // Network
  // ---------------------------------------------------------------------------

  /// Looks up the LAN IP again. Wi-Fi may connect after the app starts, and the
  /// address can change while the app runs.
  Future<void> refreshLanIp() async {
    _lanIp = await _findLanIp();
  }

  Future<String?> _findLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('192.168.') ||
              ip.startsWith('10.') ||
              ip.startsWith('172.')) {
            return ip;
          }
        }
      }
    } catch (e) {
      _log.warning('Could not determine LAN IP: $e');
    }
    return null;
  }
}
