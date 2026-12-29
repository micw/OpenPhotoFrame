import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'local_storage_provider.dart';

/// One-time decision, independent of both the photo catalog and sync settings.
/// Run after loading config, before starting watchers or sync. Errors propagate:
/// the next startup must retry rather than sync against a partial collection.
class StorageMigration {
  StorageMigration(this._storage, {Directory? stateDirectory})
    : _stateDirectory = stateDirectory;

  final LocalStorageProvider _storage;
  final Directory? _stateDirectory;
  static const _done = 'complete';
  static final _photo = RegExp(r'\.(jpe?g|png|webp)$', caseSensitive: false);

  Future<void> run() async {
    try {
      await _migrate();
    } catch (_) {
      // A partial collection must never be reconciled with the server.
      _storage.suspendSync();
      rethrow;
    }
  }

  Future<void> _migrate() async {
    final initialKey = _storage.hasWebDavTarget ? _storage.sourceKey : null;
    final state = _stateDirectory ?? await getApplicationSupportDirectory();
    if (!state.isAbsolute) {
      throw StateError('Expected absolute state directory');
    }
    await state.create(recursive: true);
    final marker = File('${state.path}/storage-migration-v1');
    final type = await FileSystemEntity.type(marker.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      if (initialKey == null) return _write(marker, _done);
      // Freeze the collection and account before the first move. Even a
      // settings change or new manual photos during recovery can't retarget it.
      final manual = await _storage.getManualDirectory();
      final files = await _snapshot(manual);
      if (files.isEmpty) return _write(marker, _done);
      await _write(marker, jsonEncode({'source': initialKey, 'photos': files}));
    } else if (type != FileSystemEntityType.file) {
      throw FileSystemException(
        'Invalid storage migration marker',
        marker.path,
      );
    }

    final saved = await marker.readAsString();
    if (saved == _done) return;
    final plan = jsonDecode(saved) as Map<String, dynamic>;
    final target = await _storage.getWebDavDirectory(
      plan['source'] as String,
      create: true,
    );
    final manual = await _storage.getManualDirectory();
    await _requireDirectory(manual);
    for (final name in (plan['photos'] as List).cast<String>()) {
      await _move(manual, target, name);
    }
    await _write(marker, _done);
  }

  // Flush beside the marker, then publish by rename. A crash leaves either
  // the old complete plan or the new state, never a partially written plan.
  Future<void> _write(File marker, String value) async {
    final temp = File('${marker.path}.tmp');
    final type = await FileSystemEntity.type(temp.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw FileSystemException('Invalid migration staging file', temp.path);
    }
    await temp.writeAsString(value, flush: true);
    await temp.rename(marker.path);
  }

  Future<List<String>> _snapshot(Directory manual) async {
    if (await FileSystemEntity.type(manual.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return [];
    }
    await _requireDirectory(manual);
    final files = <String>[];
    final offset = manual.path.endsWith(Platform.pathSeparator)
        ? manual.path.length
        : manual.path.length + 1;
    await for (final entry in manual.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entry is File && _photo.hasMatch(entry.path)) {
        files.add(entry.path.substring(offset));
      }
    }
    return files..sort();
  }

  Future<void> _requireDirectory(Directory directory) async {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw FileSystemException(
        'Expected directory, not file or link',
        directory.path,
      );
    }
  }

  Future<void> _move(
    Directory manual,
    Directory target,
    String relative,
  ) async {
    final parts = relative.split(Platform.pathSeparator);
    if (!_photo.hasMatch(relative) ||
        parts.any(
          (part) =>
              part.isEmpty ||
              part == '.' ||
              part == '..' ||
              (Platform.isWindows &&
                  (part.contains('/') || part.contains(':'))),
        )) {
      throw const FormatException('Invalid migration path');
    }
    final name = parts.removeLast();
    for (final part in parts) {
      manual = Directory('${manual.path}/$part');
      await _requireDirectory(manual);
      target = Directory('${target.path}/$part');
      if (!await target.exists()) await target.create();
      await _requireDirectory(target);
    }
    final file = File('${manual.path}/$name');
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return; // already moved
    if (type != FileSystemEntityType.file) {
      throw FileSystemException('Expected a regular photo file', file.path);
    }

    // Both roots are siblings. Rename once, never copy/delete or replace an
    // existing entry (even a broken symlink or an identical-looking file).
    final dot = name.lastIndexOf('.');
    var path = '${target.path}/$name';
    var suffix = 1;
    while (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      path =
          '${target.path}/${name.substring(0, dot)} (migrated ${suffix++})${name.substring(dot)}';
    }
    file.renameSync(path);
  }
}
