import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/photo_repository.dart';
import 'package:open_photo_frame/domain/interfaces/playlist_strategy.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/interfaces/sync_provider.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';

class _Config extends JsonConfigService {
  @override
  Future<void> save() async => notifyListeners();
}

class _Storage extends Fake implements StorageProvider {
  @override
  bool isReadOnly = false;

  @override
  Stream<void> get onDirectoryChanged => const Stream.empty();
}

class _Photos extends Fake implements PhotoRepository {
  @override
  Future<void> initialize() async {}
  @override
  void dispose() {}
}

class _Strategy extends Fake implements PlaylistStrategy {}

class _Sync extends Fake implements ManagedPhotoSync {
  int cancellations = 0;
  @override
  bool get invalidated => false;
  @override
  void cancel() => cancellations++;
  int count = 0;
  Completer<void>? running;

  @override
  Future<void> sync({
    bool deleteOrphanedFiles = false,
    SyncProgressCallback? onProgress,
  }) async {
    count++;
    await running?.future;
  }
}

void main() {
  late PhotoService service;
  late _Config config;
  late _Sync sync;
  late _Storage storage;
  late DateTime now;
  late ValueNotifier<bool> power;
  setUp(() => power = ValueNotifier(false));
  Future<void> start(WidgetTester tester, DateTime initial) async {
    now = initial;
    config = _Config()
      ..scheduleEnabled = true
      ..syncIntervalMinutes = 15;
    storage = _Storage();
    sync = _Sync();
    service = PhotoService(
      powerPause: power,
      sourceKey: () => config.syncRequestKey(
        config.getSourceConfig('nextcloud_link')['url'] ?? '',
      ),
      syncProviderFactory: () => sync,
      configProvider: config,
      storageProvider: storage,
      repository: _Photos(),
      playlistStrategy: _Strategy(),
      now: () => now,
    );
    await service.initialize();
    await tester.pump(Duration.zero);
  }

  Future<void> advance(WidgetTester tester, Duration duration) async {
    now = now.add(duration);
    await tester.pump(duration);
    await tester.pump(Duration.zero);
  }

  testWidgets('power blocks startup and source fetch but not manual sync', (tester) async {
    power.value = true;
    await start(tester, DateTime(2026, 12, 29, 12));
    service.sourceConfigured();
    await advance(tester, const Duration(minutes: 15));
    expect(sync.count, 0);
    await service.triggerSync();
    expect(sync.count, 1);
    await advance(tester, const Duration(hours: 10));
    power.value = false;
    await tester.pump(Duration.zero);
    expect(sync.count, 1);
    await advance(tester, const Duration(hours: 10));
    expect(sync.count, 2);
    service.dispose();
  });

  testWidgets('power interrupts only automatic runs and retries when allowed', (tester) async {
    await start(tester, DateTime(2026, 12, 29, 12));
    sync.running = Completer<void>();
    await advance(tester, const Duration(minutes: 15));
    expect(sync.count, 2);
    power.value = true;
    expect(sync.cancellations, 1);
    power.value = false;
    sync.running!.complete();
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(sync.count, 3);
    sync.running = Completer<void>();
    final manual = service.triggerSync();
    power.value = true;
    expect(sync.cancellations, 1);
    sync.running!.complete();
    await manual;
    expect(service.syncStatus?.kind, SyncStatusKind.success);
    service.dispose();
  });

  testWidgets('a night start waits until day; duplicate resume is harmless', (
    tester,
  ) async {
    await start(tester, DateTime(2026, 12, 29, 22));
    service.sourceConfigured();
    await advance(tester, const Duration(hours: 9, minutes: 59));
    expect(sync.count, 0);
    await advance(tester, const Duration(minutes: 1));
    expect(sync.count, 1);
    service.recheckAutoSync();
    service.recheckAutoSync();
    await advance(tester, const Duration(minutes: 14));
    expect(sync.count, 1);
    await advance(tester, const Duration(minutes: 1));
    expect(sync.count, 2);
    service.dispose();
  });

  testWidgets('a due interval at bedtime waits for one morning catch-up', (
    tester,
  ) async {
    await start(tester, DateTime(2026, 12, 29, 21, 45));
    expect(sync.count, 1);
    await advance(tester, const Duration(minutes: 15));
    expect(sync.count, 1);
    // Wall time moved while Dart timers were suspended.
    now = DateTime(2026, 12, 30, 8, 2);
    service.recheckAutoSync();
    await tester.pump(Duration.zero);
    expect(sync.count, 2);
    service.dispose();
  });

  testWidgets(
    'a daytime source save fetches once even with periodic sync off',
    (tester) async {
      await start(tester, DateTime(2026, 12, 29, 7));
      config.syncIntervalMinutes = 0;
      await config.save();
      await advance(tester, const Duration(hours: 1));
      expect(sync.count, 0);
      service.sourceConfigured();
      await advance(tester, const Duration(hours: 1));
      expect(sync.count, 1);
      service.dispose();
    },
  );

  testWidgets('a sticky power check defers a daytime one-shot exactly once', (tester) async {
    power.value = true;
    await start(tester, DateTime(2026, 12, 29, 12));
    config.syncIntervalMinutes = 0;
    service.sourceConfigured();
    await advance(tester, const Duration(seconds: 1));
    expect(sync.count, 0);
    power.value = false;
    service.recheckAutoSync();
    await advance(tester, Duration.zero);
    expect(sync.count, 1);
    power.value = true;
    power.value = false;
    await advance(tester, const Duration(hours: 1));
    expect(sync.count, 1);
    service.dispose();
  });

  testWidgets('interrupted one-shot waits for morning with periodic sync off', (tester) async {
    await start(tester, DateTime(2026, 12, 29, 21));
    config.syncIntervalMinutes = 0;
    sync.running = Completer<void>();
    service.sourceConfigured();
    expect(sync.count, 2);
    power.value = true;
    expect(sync.cancellations, 1);
    await advance(tester, const Duration(hours: 1));
    power.value = false;
    sync.running!.complete();
    await advance(tester, Duration.zero);
    expect(sync.count, 2);
    await advance(tester, const Duration(hours: 10));
    expect(sync.count, 3);
    await advance(tester, const Duration(hours: 1));
    expect(sync.count, 3);
    service.dispose();
  });

  testWidgets('manual sync takes over a deferred initial fetch', (tester) async {
    power.value = true;
    await start(tester, DateTime(2026, 12, 29, 12));
    config.syncIntervalMinutes = 0;
    service.sourceConfigured();
    await service.triggerSyncAfterSave(() async => true);
    power.value = false;
    await advance(tester, const Duration(hours: 1));
    expect(sync.count, 1);
    service.dispose();
  });

  testWidgets('pending fetch cannot run against a changed source during save', (tester) async {
    power.value = true;
    await start(tester, DateTime(2026, 12, 29, 12));
    config.syncIntervalMinutes = 0;
    config.setSourceConfig('nextcloud_link', {'url': 'https://old.example'});
    service.sourceConfigured();
    config.setSourceConfig('nextcloud_link', {'url': 'https://new.example'});
    power.value = false;
    await advance(tester, Duration.zero);
    expect(sync.count, 0);
    service.sourceConfigured();
    await advance(tester, Duration.zero);
    expect(sync.count, 1);
    service.dispose();
  });

  for (final interval in [0, 15]) {
    for (final queued in [false, true]) {
      testWidgets('power returning during a same-URL folder save cannot fetch the draft ($interval min, queued=$queued)', (tester) async {
        power.value = true;
        await start(tester, DateTime(2026, 12, 29, 12));
        config.syncIntervalMinutes = interval;
        final source = {
          'url': 'https://photos.example',
          'folder_sync_mode': 'selected',
          'selected_folders': ['first'],
        };
        config.setSourceConfig('nextcloud_link', source);
        service.sourceConfigured();
        if (queued) power.value = false;
        // Settings publishes the draft before awaiting persistence.
        config.setSourceConfig('nextcloud_link', {
          ...source,
          'selected_folders': ['second'],
        });
        power.value = false;
        await advance(tester, Duration.zero);
        expect(sync.count, 0);
        await config.save();
        service.sourceConfigured();
        await advance(tester, Duration.zero);
        expect(sync.count, 1);
        service.dispose();
      });
    }
  }

  testWidgets('unrelated saves preserve the pending one-shot', (tester) async {
    power.value = true;
    await start(tester, DateTime(2026, 12, 29, 12));
    config.syncIntervalMinutes = 0;
    service.sourceConfigured();
    config.slideDurationSeconds = 15;
    await config.save();
    power.value = false;
    await advance(tester, Duration.zero);
    expect(sync.count, 1);
    service.dispose();
  });

  testWidgets('a replacement saved at night does not inherit the one-shot', (tester) async {
    power.value = true;
    await start(tester, DateTime(2026, 12, 29, 21));
    config.syncIntervalMinutes = 0;
    service.sourceConfigured();
    await advance(tester, const Duration(hours: 1));
    service.sourceConfigured();
    power.value = false;
    await advance(tester, const Duration(hours: 10));
    expect(sync.count, 0);
    service.dispose();
  });

  for (final success in [true, false]) {
    testWidgets(
      'manual save holds overdue timer until ${success ? 'success' : 'retry'}',
      (tester) async {
        await start(tester, DateTime(2026, 12, 29, 12));
        expect(sync.count, 1);
        final pending = Completer<bool>();
        final manual = service.triggerSyncAfterSave(() => pending.future);
        await advance(tester, const Duration(minutes: 15));
        // A listener recheck while the manual save is pending.
        await config.save();
        await advance(tester, const Duration(minutes: 1));
        expect(sync.count, 1);
        pending.complete(success);
        await manual;
        await advance(tester, Duration.zero);
        if (!success) {
          expect(sync.count, 1);
          await service.triggerSyncAfterSave(() async => true);
        }
        expect(sync.count, 2);
        await advance(tester, const Duration(minutes: 15));
        expect(sync.count, 3);
        service.dispose();
      },
    );
  }

  testWidgets('a source change waiting on an old sync rechecks bedtime', (
    tester,
  ) async {
    await start(tester, DateTime(2026, 12, 29, 21, 59));
    sync.running = Completer<void>();
    final manual = service.triggerSync();
    service.sourceConfigured();
    now = DateTime(2026, 12, 29, 22, 1);
    sync.running!.complete();
    await manual;
    await tester.pump(Duration.zero);
    expect(sync.count, 2);
    await advance(tester, const Duration(hours: 9, minutes: 59));
    expect(sync.count, 3);
    service.dispose();
  });

  testWidgets(
    'an old source finishing at 07:59 leaves the new one due at 08:00',
    (tester) async {
      await start(tester, DateTime(2026, 12, 30, 7, 59));
      sync.running = Completer<void>();
      final old = service.triggerSync();
      service.sourceConfigured();
      sync.running!.complete();
      await old;
      expect(sync.count, 1);
      await advance(tester, const Duration(minutes: 1));
      expect(sync.count, 2);
      service.dispose();
    },
  );

  testWidgets('a manual night sync resets the due time without reentrancy', (
    tester,
  ) async {
    await start(tester, DateTime(2026, 12, 30, 7, 58));
    sync.running = Completer<void>();
    final manual = service.triggerSync();
    await advance(tester, const Duration(minutes: 2));
    expect(sync.count, 1);
    sync.running!.complete();
    await manual;
    await advance(tester, const Duration(minutes: 14));
    expect(sync.count, 1);
    await advance(tester, const Duration(minutes: 1));
    expect(sync.count, 2);
    service.dispose();
  });

  testWidgets(
    'disabled interval, read-only storage and disposal suppress catch-up',
    (tester) async {
      await start(tester, DateTime(2026, 12, 30, 7, 58));
      config.syncIntervalMinutes = 0;
      await config.save();
      await advance(tester, const Duration(minutes: 2));
      expect(sync.count, 0);
      storage.isReadOnly = true;
      config.syncIntervalMinutes = 15;
      await config.save();
      await tester.pump(Duration.zero);
      expect(sync.count, 0);
      storage.isReadOnly = false;
      await config.save();
      service.dispose();
      await advance(tester, const Duration(hours: 2));
      expect(sync.count, 0);
    },
  );

  testWidgets('disabling the night schedule re-evaluates overdue work', (
    tester,
  ) async {
    await start(tester, DateTime(2026, 12, 30, 3));
    config.scheduleEnabled = false;
    await config.save();
    await tester.pump(Duration.zero);
    expect(sync.count, 1);
    service.dispose();
  });
}
