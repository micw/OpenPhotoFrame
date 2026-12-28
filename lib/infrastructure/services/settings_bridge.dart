import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';

import '../../domain/interfaces/config_provider.dart';
import 'photo_service.dart';
import 'settings_page.dart';
import 'settings_service.dart';
import 'update_service.dart';

/// What the settings page can ask the screen around it to do.
abstract interface class SettingsPageHost {
  /// The page has loaded the settings and can be used.
  void ready();

  Future<bool> confirm(String message);

  /// Asks Android for [permission]. The answer can arrive later.
  Future<void> request(SettingPermission permission);

  /// Closes the page, or asks what to do with [unsaved] edits. Returns true if
  /// the page must save them and close again.
  Future<bool> close({required bool unsaved});
}

/// Answers messages from the settings page that the frame shows.
///
/// Each message is `{id, action, data}`. Each reply has the same id, and either
/// a `result` or an `error`. Only the actions in [_run] exist.
class SettingsBridge {
  SettingsBridge({
    required SettingsService settings,
    required ConfigProvider config,
    required PhotoService photos,
    required UpdateService updates,
    required SettingsPageHost host,
  }) : _settings = settings,
       _config = config,
       _photos = photos,
       _updates = updates,
       _host = host;

  static const _maxLength = 1024 * 1024;
  static const _sourceKeys = {
    'active_source',
    'icloud_album',
    'nextcloud_url',
    'nextcloud_folders',
  };

  final SettingsService _settings;
  final ConfigProvider _config;
  final PhotoService _photos;
  final UpdateService _updates;
  final SettingsPageHost _host;
  final _log = Logger('SettingsBridge');

  /// Returns the reply, or null if [message] is not a valid request.
  Future<String?> handle(String message) async {
    if (message.length > _maxLength) return null;
    final Object? request;
    try {
      request = jsonDecode(message);
    } on FormatException {
      return null;
    }
    if (request is! Map) return null;
    final id = request['id'];
    final action = request['action'];
    final data = request['data'];
    if (id is! int || action is! String || data is! Map) return null;

    try {
      return jsonEncode({'id': id, 'result': await _run(action, data)});
    } on SettingsValidationException catch (error) {
      return jsonEncode({
        'id': id,
        'error': 'Some settings are not valid',
        'fields': error.errors,
      });
    } on SettingsWriteException catch (error) {
      _log.severe('Failed to save settings', error.cause);
      return jsonEncode({
        'id': id,
        'error': 'The frame could not write its settings file',
      });
    } on _BadRequest catch (error) {
      return jsonEncode({'id': id, 'error': error.message});
    } catch (error, stack) {
      _log.warning('Settings page action $action failed', error, stack);
      return jsonEncode({'id': id, 'error': 'The frame could not do this'});
    }
  }

  Future<Object?> _run(String action, Map<Object?, Object?> data) async {
    switch (action) {
      case 'load':
        return _settings.readForFramePage();
      case 'save':
        return _save(data, sync: false);
      case 'sync':
        return _save(data, sync: true);
      case 'status':
        return settingsPageStatus(_config, _photos);
      case 'check_update':
        final result = await _updates.checkForUpdateFromWeb();
        return {
          'status': result.status.name,
          if (result.update case final update?) 'version': update.version,
        };
      case 'confirm':
        return _host.confirm(_field<String>(data, 'message'));
      case 'allow':
        final key = _field<String>(data, 'setting');
        final permission = SettingPermission.forSetting(key);
        if (permission == null) {
          throw const _BadRequest('This setting needs no permission');
        }
        await _host.request(permission);
        return null;
      case 'ready':
        _host.ready();
        return null;
      case 'close':
        final save = await _host.close(unsaved: _field<bool>(data, 'unsaved'));
        return save ? 'save' : null;
    }
    throw const _BadRequest('Unknown action');
  }

  Future<Map<String, Object?>> _save(
    Map<Object?, Object?> data, {
    required bool sync,
  }) async {
    final SettingsSaveResult result;
    try {
      result = await _settings.apply(
        revision: _field<String>(data, 'revision'),
        changes: Map<String, Object?>.from(
          _field<Map<Object?, Object?>>(data, 'changes'),
        ),
        onFrame: true,
      );
    } on SettingsConflictException catch (error) {
      return {
        'conflicts': error.keys.toList(),
        'revision': error.revision,
      };
    }
    // Like the full settings, get photos from a changed source without waiting
    // for the next scheduled sync.
    final sourceChanged =
        result.changedKeys.any(_sourceKeys.contains) &&
        const {'icloud_album', 'nextcloud_link'}.contains(
          _config.activeSourceType,
        );
    final request = sync || sourceChanged ? _photos.requestSync() : null;
    if (request != null) {
      unawaited(
        request.done.catchError((Object error) {
          _log.warning('Sync from the settings page failed: $error');
        }),
      );
    }
    return {
      'revision': result.revision,
      'warnings': result.warnings,
      if (sync) 'sync': request!.outcome.name,
    };
  }

  static T _field<T>(Map<Object?, Object?> data, String name) {
    final value = data[name];
    if (value is T) return value;
    throw const _BadRequest('Invalid request');
  }
}

class _BadRequest implements Exception {
  const _BadRequest(this.message);

  final String message;
}
