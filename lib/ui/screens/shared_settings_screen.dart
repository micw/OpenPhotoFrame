import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../infrastructure/services/native_screen_control_service.dart';
import '../../infrastructure/services/photo_service.dart';
import '../../infrastructure/services/settings_bridge.dart';
import '../../infrastructure/services/settings_page.dart';
import '../../infrastructure/services/settings_service.dart';
import '../../infrastructure/services/update_service.dart';
import '../../l10n/app_localizations.dart';

/// Shows the same settings page as the browser, from files in the app. It needs
/// no network, web server or password.
///
/// Returns false if the page could not start or stopped working. Open it from
/// the full settings, so that they are there to go back to.
class SharedSettingsScreen extends StatefulWidget {
  const SharedSettingsScreen({super.key});

  static const startTimeout = Duration(seconds: 5);

  /// How long the page may take to answer the Back button.
  static const backTimeout = Duration(seconds: 2);

  @override
  State<SharedSettingsScreen> createState() => _SharedSettingsScreenState();
}

class _SharedSettingsScreenState extends State<SharedSettingsScreen>
    with WidgetsBindingObserver
    implements SettingsPageHost {
  final _log = Logger('SharedSettingsScreen');
  late final SettingsBridge _bridge;
  Map<String, Map<String, String>>? _files;
  MethodChannel? _channel;
  Timer? _startTimer;
  Timer? _backTimer;
  bool _ready = false;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bridge = SettingsBridge(
      settings: context.read<SettingsService>(),
      config: context.read<ConfigProvider>(),
      photos: context.read<PhotoService>(),
      updates: context.read<UpdateService>(),
      host: this,
    );
    _startTimer = Timer(
      SharedSettingsScreen.startTimeout,
      () => _fail('The settings page did not start in time'),
    );
    unawaited(_loadFiles());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _startTimer?.cancel();
    _backTimer?.cancel();
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The user may have changed a permission in Android's settings.
    if (state == AppLifecycleState.resumed) _send({'event': 'resumed'});
  }

  Future<void> _loadFiles() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final files = await loadFrameSettingsPage(
        rootBundle,
        version: info.version.trim(),
      );
      if (mounted) setState(() => _files = files);
    } catch (error) {
      _fail('Could not read the settings page: $error');
    }
  }

  Future<void> _start(int viewId) async {
    final channel = MethodChannel('openphotoframe/settings_page_$viewId');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'message':
          return _bridge.handle(call.arguments as String);
        case 'failed':
          _fail('The settings page stopped working');
      }
      return null;
    });
    try {
      await channel.invokeMethod<void>('start');
    } on PlatformException catch (error) {
      _fail('The settings page is not available: ${error.message}');
    } on MissingPluginException {
      _fail('The settings page is not available');
    }
  }

  void _send(Map<String, Object?> event) {
    if (!_ready) return;
    _channel
        ?.invokeMethod<void>('send', jsonEncode(event))
        .catchError((Object error) => _fail('Lost the settings page: $error'));
  }

  void _fail(String reason) {
    if (_closed || !mounted) return;
    _log.warning(reason);
    _leave(false);
  }

  void _leave(bool worked) {
    if (_closed || !mounted) return;
    _closed = true;
    _startTimer?.cancel();
    _backTimer?.cancel();
    final route = ModalRoute.of(context);
    Navigator.of(context)
      ..popUntil((other) => other == route) // closes any open question
      ..pop(worked);
  }

  void _back() {
    if (!_ready) return _leave(true);
    if (_backTimer?.isActive ?? false) return;
    _backTimer = Timer(SharedSettingsScreen.backTimeout, () async {
      // The page did not answer, so its edits cannot be saved.
      if (await _askAboutEdits(canSave: false) == false) _leave(true);
    });
    _send({'event': 'back'});
  }

  /// Returns true to save, false to discard, or null to keep editing.
  Future<bool?> _askAboutEdits({bool canSave = true}) {
    if (!mounted) return Future.value();
    final l10n = AppLocalizations.of(context)!;
    return showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.settingsNotSavedTitle),
        content: canSave
            ? null
            : const Text('The settings page is not responding.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: Text(l10n.settingsKeepEditing),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.settingsDiscardChanges),
          ),
          if (canSave)
            FilledButton(
              onPressed: () => Navigator.of(dialog).pop(true),
              child: Text(l10n.save),
            ),
        ],
      ),
    );
  }

  // --- SettingsPageHost ---

  @override
  void ready() {
    _startTimer?.cancel();
    if (mounted) setState(() => _ready = true);
  }

  @override
  Future<bool> confirm(String message) async {
    if (!mounted) return false;
    final l10n = AppLocalizations.of(context)!;
    final answer = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    return answer ?? false;
  }

  @override
  Future<void> request(SettingPermission permission) async {
    switch (permission) {
      case SettingPermission.deviceAdmin:
        await NativeScreenControlService.requestDeviceAdmin();
      case SettingPermission.notifications:
        final status = await Permission.notification.request();
        // Android does not ask again after a second refusal.
        if (status.isPermanentlyDenied) await openAppSettings();
    }
  }

  @override
  Future<bool> close({required bool unsaved}) async {
    _backTimer?.cancel();
    if (unsaved) {
      final save = await _askAboutEdits();
      if (save != false) return save ?? false;
    }
    _leave(true);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(leading: BackButton(onPressed: _back)),
        body: Stack(
          children: [
            if (files != null)
              AndroidView(
                viewType: 'openphotoframe/settings_page',
                creationParams: {
                  'files': files,
                  'policy': settingsPagePolicy,
                },
                creationParamsCodec: const StandardMessageCodec(),
                onPlatformViewCreated: _start,
                gestureRecognizers: {
                  Factory<OneSequenceGestureRecognizer>(
                    EagerGestureRecognizer.new,
                  ),
                },
              ),
            if (!_ready) const Center(child: CircularProgressIndicator()),
          ],
        ),
      ),
    );
  }
}
