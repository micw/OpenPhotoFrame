import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/playback_mode.dart';
import 'package:open_photo_frame/domain/models/slide_background.dart';
import 'package:open_photo_frame/domain/models/smart_shuffle.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('json_config_service_test_');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  JsonConfigService createService() {
    return JsonConfigService(
      defaultConfigLoader: () async => json.encode({
        'slide_duration_seconds': 600,
        'transition_duration_ms': 2000,
        'blur_borders': true,
        'sync_interval_minutes': 15,
        'delete_orphaned_files': true,
        'active_source': '',
        'sources': {
          'nextcloud_link': {
            'url': '',
            'folder_sync_mode': 'all',
            'selected_folders': <String>[],
          },
        },
      }),
      documentsDirectoryProvider: () async => tempDir,
    );
  }

  test('legacy clock stays 24-hour unless explicitly switched to AM/PM', () async {
    final config = createService();
    await config.load();
    expect(config.clock12Hour, isFalse);
    config.clock12Hour = true;
    await config.save();
    final reopened = createService();
    await reopened.load();
    expect(reopened.clock12Hour, isTrue);
  });

  Directory configDirectory() {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      return Directory('${tempDir.path}/OpenPhotoFrame');
    }
    return tempDir;
  }

  File configFile() => File('${configDirectory().path}/config.json');
  File backupFile() => File('${configFile().path}.bak');

  test('legacy config uses smart shuffle defaults without migration', () async {
    await configDirectory().create(recursive: true);
    const legacy = '{"slide_duration_seconds":42}';
    await configFile().writeAsString(legacy);
    final service = createService();
    await service.load();

    expect(service.playbackMode, PlaybackMode.smartShuffle);
    expect(service.photoSort, PhotoSort.folderAndName);
    expect(service.sortDescending, isFalse);
    expect(service.smartShuffle.timeBasis, ShuffleTimeBasis.firstSeen);
    expect(service.smartShuffle.strength, 20);
    expect(service.smartShuffle.durationDays, 30);
    expect(service.slideDurationSeconds, 42);
    expect(await configFile().readAsString(), legacy);
  });

  test('invalid playback modes fall back to smart shuffle', () async {
    await configDirectory().create(recursive: true);
    for (final stored in [null, false, 'unknown']) {
      await configFile().writeAsString(jsonEncode({'playback_mode': stored}));
      final service = createService();
      await service.load();
      expect(service.lastLoadResult.state, ConfigLoadState.clean);
      expect(service.playbackMode, PlaybackMode.smartShuffle);
    }
  });

  test('playback mode round trips without resetting smart shuffle', () async {
    final service = createService();
    await service.load();
    service.smartShuffle = const SmartShuffle(strength: 5);
    for (final (mode, stored) in [
      (PlaybackMode.sorted, 'sorted'),
      (PlaybackMode.shuffle, 'shuffle'),
      (PlaybackMode.smartShuffle, 'smart_shuffle'),
    ]) {
      service.playbackMode = mode;
      await service.save();
      final saved = jsonDecode(await configFile().readAsString());
      expect(saved['playback_mode'], stored);
      await service.load();
      expect(service.playbackMode, mode);
      expect(service.smartShuffle.strength, 5);
    }
  });

  test('sort field and direction round trip', () async {
    final service = createService();
    await service.load();
    service.playbackMode = PlaybackMode.sorted;
    for (final sort in PhotoSort.values) {
      for (final descending in [true, false]) {
        service.photoSort = sort;
        service.sortDescending = descending;
        await service.save();
        final reopened = createService();
        await reopened.load();
        expect(reopened.photoSort, sort);
        expect(reopened.sortDescending, descending);
      }
    }
  });

  test('invalid sort settings fall back independently', () async {
    await configDirectory().create(recursive: true);
    for (final (field, direction, sort, descending) in [
      ('unknown', true, PhotoSort.folderAndName, true),
      (42, null, PhotoSort.folderAndName, false),
      ('first_seen', 'true', PhotoSort.firstSeen, false),
    ]) {
      await configFile().writeAsString(jsonEncode({
        'playback_mode': 'sorted',
        'photo_sort': field,
        'sort_descending': direction,
      }));
      final service = createService();
      await service.load();
      expect(service.lastLoadResult.state, ConfigLoadState.clean);
      expect(service.playbackMode, PlaybackMode.sorted);
      expect(service.photoSort, sort);
      expect(service.sortDescending, descending);
    }
  });

  test('invalid smart shuffle values fall back independently', () async {
    await configDirectory().create(recursive: true);
    for (final (stored, strength, days) in [
      (false, 20, 30),
      ({'strength': '5', 'duration_days': 7}, 20, 7),
      ({'strength': 5, 'duration_days': -1, 'time_basis': 'other'}, 5, 30),
    ]) {
      await configFile().writeAsString(jsonEncode({'smart_shuffle': stored}));
      final service = createService();
      await service.load();

      expect(service.lastLoadResult.state, ConfigLoadState.clean);
      expect(service.smartShuffle.timeBasis, ShuffleTimeBasis.firstSeen);
      expect(service.smartShuffle.strength, strength);
      expect(service.smartShuffle.durationDays, days);
    }
  });

  test('smart shuffle round trips as a nested object', () async {
    final service = createService();
    await service.load();
    service.smartShuffle = const SmartShuffle(
      strength: 50,
      durationDays: 14,
      timeBasis: ShuffleTimeBasis.modified,
    );
    await service.save();

    final saved = jsonDecode(await configFile().readAsString());
    expect(saved['smart_shuffle'], {
      'strength': 50,
      'duration_days': 14,
      'time_basis': 'modified',
    });
    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.smartShuffle.timeBasis, ShuffleTimeBasis.modified);
    expect(reloaded.smartShuffle.strength, 50);
    expect(reloaded.smartShuffle.durationDays, 14);
  });

  test('battery options default off and persist separately', () async {
    final config = createService();
    await config.load();
    expect(config.batteryProtection, isFalse);
    expect(config.pauseUnplugged, isFalse);
    config.batteryProtection = true;
    await config.save();
    await config.load();
    expect(config.batteryProtection, isTrue);
    expect(config.pauseUnplugged, isFalse);
    config.batteryProtection = false;
    config.pauseUnplugged = true;
    await config.save();
    await config.load();
    expect(config.batteryProtection, isFalse);
    expect(config.pauseUnplugged, isTrue);
  });

  test('missing background preference defaults to soft', () async {
    final service = JsonConfigService(
      defaultConfigLoader: () async => '{}',
      documentsDirectoryProvider: () async => tempDir,
    );
    await service.load();
    expect(service.slideBackground, SlideBackground.softPhoto);
  });

  test('existing black background survives upgrades and later changes', () async {
    await configDirectory().create(recursive: true);
    await configFile().writeAsString('{"blur_borders":false}');
    final service = createService();
    await service.load();
    expect(service.slideBackground, SlideBackground.black);

    for (final (background, stored) in [
      (SlideBackground.softPhoto, true),
      (SlideBackground.black, false),
    ]) {
      service.slideBackground = background;
      await service.save();
      final saved = json.decode(await configFile().readAsString());
      expect(saved['blur_borders'], stored);
      final reloaded = createService();
      await reloaded.load();
      expect(reloaded.slideBackground, background);
    }
  });

  test('load falls back to backup when config is unreadable', () async {
    await configDirectory().create(recursive: true);
    await configFile().writeAsString('');
    await backupFile().writeAsString(json.encode({
      'sync_interval_minutes': 7,
      'active_source': 'nextcloud_link',
    }));

    final service = createService();

    await service.load();

    expect(service.lastLoadResult.state, ConfigLoadState.recoveredFromBackup);
    expect(service.syncIntervalMinutes, 7);
    expect(service.activeSourceType, 'nextcloud_link');

    final repairedConfig = json.decode(await configFile().readAsString()) as Map<String, dynamic>;
    expect(repairedConfig['sync_interval_minutes'], 7);
    expect(repairedConfig['active_source'], 'nextcloud_link');
    expect(await backupFile().readAsString(), await configFile().readAsString());
  });

  test('load falls back to defaults when config and backup are unreadable', () async {
    await configDirectory().create(recursive: true);
    await configFile().writeAsString('');
    await backupFile().writeAsString('{');

    final service = createService();

    await service.load();

    expect(service.lastLoadResult.state, ConfigLoadState.resetToDefaults);
    expect(service.syncIntervalMinutes, 15);
    expect(service.activeSourceType, '');

    final repairedConfig = json.decode(await configFile().readAsString()) as Map<String, dynamic>;
    expect(repairedConfig['sync_interval_minutes'], 15);
    expect(repairedConfig['active_source'], '');
    expect(await backupFile().readAsString(), await configFile().readAsString());
  });

  test('overlapping saves publish matching snapshots in call order', () async {
    final service = createService();
    await service.load();
    final published = <int>[];
    service.addListener(() {
      final primary = configFile().readAsStringSync();
      expect(backupFile().readAsStringSync(), primary);
      published.add(jsonDecode(primary)['sync_interval_minutes'] as int);
    });

    final saves = <Future<void>>[];
    for (final interval in [10, 20, 30]) {
      service.syncIntervalMinutes = interval;
      saves.add(service.save());
    }
    service.syncIntervalMinutes = 40; // Not part of any queued snapshot.
    await Future.wait(saves);

    expect(published, [10, 20, 30]);
    expect(service.syncIntervalMinutes, 40);
    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.syncIntervalMinutes, 30);
  });

  for (final backup in [false, true]) {
    final target = backup ? 'backup' : 'primary';
    test('failed $target write preserves backup and allows retry', () async {
      final service = createService();
      await service.load();
      await service.save();
      final original = await backupFile().readAsString();
      var notifications = 0;
      service.addListener(() => notifications++);

      // A directory cannot be opened as the staging file, even as root.
      final file = backup ? backupFile() : configFile();
      final blocker = await Directory('${file.path}.tmp').create();
      service.syncIntervalMinutes = 42;
      await expectLater(service.save(), throwsA(isA<FileSystemException>()));
      expect(notifications, 0);
      expect(await backupFile().readAsString(), original);
      expect(jsonDecode(original)['sync_interval_minutes'], 15);
      final primary = jsonDecode(await configFile().readAsString());
      expect(primary['sync_interval_minutes'], backup ? 42 : 15);

      await blocker.delete();
      await service.save();
      expect(notifications, 1);
      final saved = await configFile().readAsString();
      expect(await backupFile().readAsString(), saved);
      expect(jsonDecode(saved)['sync_interval_minutes'], 42);
    });
  }

  test('reload waits for saves and rejects saves while loading', () async {
    final service = createService();
    await expectLater(service.save(), throwsStateError);
    await service.load();
    service.syncIntervalMinutes = 31;
    final saved = service.save();
    final reload = service.load();
    await expectLater(service.save(), throwsStateError);
    await Future.wait([saved, reload]);
    expect(service.syncIntervalMinutes, 31);
  });

  test('dispose drains accepted saves without notifying listeners', () async {
    final service = createService();
    await service.load();
    final saved = service.save();
    service.dispose();
    await saved;
    expect(await backupFile().readAsString(), await configFile().readAsString());
    await expectLater(service.save(), throwsStateError);
  });

  test('save updates primary and backup config atomically from memory', () async {
    final service = createService();

    await service.load();
    service.syncIntervalMinutes = 23;
    service.activeSourceType = 'nextcloud_link';

    await service.save();

    final mainConfig = await configFile().readAsString();
    final backupConfig = await backupFile().readAsString();

    expect(mainConfig, backupConfig);

    final decoded = json.decode(mainConfig) as Map<String, dynamic>;
    expect(decoded['sync_interval_minutes'], 23);
    expect(decoded['active_source'], 'nextcloud_link');
  });
}