import 'dart:async' show FutureOr;
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'local_storage_provider.dart';

/// Until the first-launch decision is durable, allowing settings changes could
/// bind the old collection to a different account on the next launch.
class StorageMigrationDecisionException implements Exception {
  const StorageMigrationDecisionException(this.cause);

  final Object cause;

  @override
  String toString() =>
      'Could not persist the storage migration decision: $cause';
}

enum MigrationPhase { searching, checking, moving }

/// Counts processed entries, including already completed moves on restart.
/// No filenames or account details leave the migration through this callback.
class MigrationProgress {
  const MigrationProgress(this.phase, {this.completed = 0, this.total});

  final MigrationPhase phase;
  final int completed;
  final int? total;
}

/// One-time decision, independent of both the photo catalog and sync settings.
/// Run after loading config, before starting watchers or sync. Errors propagate:
/// the next startup must retry rather than sync against a partial collection.
class StorageMigration {
  StorageMigration(this._storage, {Directory? stateDirectory, this.onProgress})
    : _stateDirectory = stateDirectory;

  final FutureOr<void> Function(MigrationProgress)? onProgress;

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

  // Bind both roots before inspecting the manual directory. Even listing it
  // may fail, and the next startup may have a different account selected.
  Future<File> _decision() async {
    final key = _storage.hasWebDavTarget ? _storage.sourceKey : null;
    final state = _stateDirectory ?? await getApplicationSupportDirectory();
    if (!state.isAbsolute) {
      throw StateError('Expected absolute state directory');
    }
    await state.create(recursive: true);
    final marker = File('${state.path}/storage-migration-v1');
    final type = await FileSystemEntity.type(marker.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      final decision = key == null
          ? _done
          : jsonEncode({
              'source': key,
              'manual': (await _storage.getManualDirectory()).path,
            });
      await _write(marker, decision);
    } else if (type != FileSystemEntityType.file) {
      throw FileSystemException(
        'Invalid storage migration marker',
        marker.path,
      );
    }
    return marker;
  }

  Future<void> _migrate() async {
    final File marker;
    try {
      marker = await _decision();
    } catch (error) {
      throw StorageMigrationDecisionException(error);
    }
    final saved = await marker.readAsString();
    if (saved == _done) return;
    await onProgress?.call(const MigrationProgress(MigrationPhase.searching));
    final plan = jsonDecode(saved);
    if (plan is! Map<String, dynamic> ||
        plan['source'] is! String ||
        plan['manual'] is! String ||
        plan.length != (plan.containsKey('photos') ? 3 : 2)) {
      throw const FormatException('Invalid storage migration plan');
    }
    final key = plan['source'] as String;
    final manual = await _storage.getManualDirectory();
    if (manual.path != plan['manual']) {
      throw StateError('Migration source directory changed');
    }
    final resuming = plan.containsKey('photos');
    if (!resuming) {
      final target = await _storage.getWebDavDirectory(key);
      final photos = await _snapshot(manual, target);
      if (photos.isEmpty) return _write(marker, _done);
      // One atomic plan, not a rewrite for every move. Each exact destination
      // then serves as the durable receipt for its own same-volume rename.
      plan['photos'] = photos;
      await _write(marker, jsonEncode(plan));
    }
    final moves = _validateMoves(plan['photos']);
    final target = await _storage.getWebDavDirectory(key, create: true);
    await _requireDirectory(manual);
    var processed = 0;
    Future<void> reportMoves() async => await onProgress?.call(
      MigrationProgress(
        MigrationPhase.moving,
        completed: processed,
        total: moves.length,
      ),
    );
    await reportMoves();
    for (final move in moves) {
      await _move(manual, target, move, resuming: resuming);
      processed++;
      await reportMoves();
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

  Future<Map<String, dynamic>> _snapshot(
    Directory manual,
    Directory target,
  ) async {
    if (await FileSystemEntity.type(manual.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return {};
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
    if (files.isEmpty) return {};
    await onProgress?.call(
      MigrationProgress(MigrationPhase.checking, total: files.length),
    );
    // Reserve all original names up front: an alternative generated for one
    // collision may itself be the name of a different legacy photo.
    final reserved = <String>{};
    for (final name in files) {
      var path = name.toLowerCase();
      while (reserved.add(path)) {
        final separator = path.lastIndexOf(Platform.pathSeparator);
        if (separator < 0) break;
        path = path.substring(0, separator);
      }
    }
    final photos = <String, dynamic>{};
    for (final relative in files..sort()) {
      final stat = await File('${manual.path}/$relative').stat();
      if (stat.type != FileSystemEntityType.file) {
        throw FileSystemException('Photo changed during snapshot', relative);
      }
      final dot = relative.lastIndexOf('.');
      var destination = relative;
      var suffix = 1;
      while (FileSystemEntity.typeSync(
                '${target.path}/$destination',
                followLinks: false,
              ) !=
              FileSystemEntityType.notFound ||
          (destination != relative &&
              reserved.contains(destination.toLowerCase()))) {
        destination =
            '${relative.substring(0, dot)} (migrated ${suffix++})${relative.substring(dot)}';
      }
      reserved.add(destination.toLowerCase());
      photos[relative] = {
        'to': destination.split(Platform.pathSeparator).last,
        'size': stat.size,
        'modified': stat.modified.microsecondsSinceEpoch,
        'digest': await _digest(File('${manual.path}/$relative')),
      };
      await onProgress?.call(
        MigrationProgress(
          MigrationPhase.checking,
          completed: photos.length,
          total: files.length,
        ),
      );
    }
    return photos;
  }

  // Stream once when planning. Only an interrupted attempt needs to reread
  // pending files, which may have been replaced with identical size and date.
  Future<String> _digest(File file) async =>
      (await sha256.bind(file.openRead()).single).toString();

  List<_Move> _validateMoves(Object? photos) {
    const invalid = FormatException('Invalid storage migration moves');
    if (photos is! Map<String, dynamic> || photos.isEmpty) throw invalid;
    final moves = <_Move>[];
    final destinations = <String>{};
    for (final entry in photos.entries) {
      final parts = entry.key.split(Platform.pathSeparator);
      final value = entry.value;
      if (value is! Map<String, dynamic> ||
          value.length != 4 ||
          value['digest'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['digest'] as String) ||
          value['to'] is! String ||
          value['size'] is! int ||
          value['modified'] is! int) {
        throw invalid;
      }
      final to = value['to'] as String;
      if (!_photo.hasMatch(entry.key) ||
          !_photo.hasMatch(to) ||
          to.contains(Platform.pathSeparator) ||
          [...parts, to].any(
            (part) =>
                part.isEmpty ||
                part == '.' ||
                part == '..' ||
                part.contains('\x00') ||
                (Platform.isWindows &&
                    (part.contains('/') || part.contains(':'))),
          )) {
        throw invalid;
      }
      final from = parts.removeLast();
      if (!destinations.add([...parts, to].join(Platform.pathSeparator))) {
        throw invalid;
      }
      moves.add((
        parents: parts,
        from: from,
        to: to,
        size: value['size'] as int,
        modified: value['modified'] as int,
        digest: value['digest'] as String,
      ));
    }
    return moves;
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
    _Move move, {
    required bool resuming,
  }) async {
    for (final part in move.parents) {
      target = Directory('${target.path}/$part');
      if (!await target.exists()) await target.create();
      await _requireDirectory(target);
    }
    final destination = '${target.path}/${move.to}';
    // Never re-adopt a new manual photo under a previously moved name, even
    // if it has exactly the same bytes and file timestamps as its predecessor.
    final receipt = await FileSystemEntity.type(
      destination,
      followLinks: false,
    );
    if (receipt == FileSystemEntityType.file) return;
    if (receipt != FileSystemEntityType.notFound) {
      throw FileSystemException(
        'Unexpected migration destination',
        destination,
      );
    }
    for (final part in move.parents) {
      manual = Directory('${manual.path}/$part');
      await _requireDirectory(manual);
    }
    final file = File('${manual.path}/${move.from}');
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.file) {
      throw FileSystemException('Expected a regular photo file', file.path);
    }
    final stat = await file.stat();
    // A pending path may have been replaced before its first move. Leave
    // anything that no longer matches the original snapshot in manual storage.
    if (stat.size != move.size ||
        stat.modified.microsecondsSinceEpoch != move.modified ||
        (resuming && await _digest(file) != move.digest)) {
      return;
    }
    if (FileSystemEntity.typeSync(destination, followLinks: false) ==
        FileSystemEntityType.notFound) {
      file.renameSync(destination);
    }
  }
}

typedef _Move = ({
  List<String> parents,
  String from,
  String to,
  int size,
  int modified,
  String digest,
});
