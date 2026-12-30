import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/display_controller.dart';
import 'package:open_photo_frame/domain/interfaces/metadata_provider.dart';
import 'package:open_photo_frame/domain/interfaces/photo_repository.dart';
import 'package:open_photo_frame/domain/interfaces/playlist_strategy.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/models/photo_entry.dart';
import 'package:open_photo_frame/domain/models/playback_mode.dart';
import 'package:open_photo_frame/domain/models/shuffle_deck.dart';
import 'package:open_photo_frame/infrastructure/services/geocoding_service.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/native_display_controller.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/slideshow_screen.dart';
import 'package:open_photo_frame/ui/widgets/photo_info_overlay.dart';
import 'package:open_photo_frame/ui/widgets/photo_slide.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

class _Config extends JsonConfigService {
  // In-memory fixture: closing Settings does not need a real config file.
  @override
  Future<void> save() async {}

  void changed() => notifyListeners();
}

class _Display extends Fake implements NativeDisplayController {
  final sleeps = <DateTime>[];
  int wakes = 0;
  int dims = 0;
  @override
  bool hasScheduledWake = true;
  @override
  Future<DisplayControlResult> sleepUntil(DateTime wakeTime) async {
    sleeps.add(wakeTime);
    return const DisplayControlResult.success();
  }

  @override
  Future<void> wakeNow() async => wakes++;
  @override
  Future<DisplayControlResult> setMode(DisplayMode mode) async {
    expect(mode, DisplayMode.off);
    dims++;
    return const DisplayControlResult.success();
  }
}

class _Metadata extends Fake implements MetadataProvider, GeocodingService {
  final exif = <Completer<ExifMetadata>>[];
  final locations = <Completer<String?>>[];

  @override
  Future<ExifMetadata> getExifMetadata(File file) {
    exif.add(Completer<ExifMetadata>());
    return exif.last.future;
  }

  @override
  Future<String?> getLocationName(double latitude, double longitude) {
    locations.add(Completer<String?>());
    return locations.last.future;
  }
}

class _Repository extends Fake implements PhotoRepository {
  final changes = StreamController<void>.broadcast();
  int reloads = 0;
  @override
  Future<void> reinitialize() async {
    reloads++;
    photos.clear();
    changes.add(null);
  }
  @override
  final photos = <PhotoEntry>[];
  @override
  Stream<void> get onPhotosChanged => changes.stream;
  @override
  void dispose() => changes.close();
}

class _Playlist extends Fake implements PlaylistStrategy {
  @override
  PhotoEntry? nextPhoto(List<PhotoEntry> photos) => photos.isEmpty
      ? null
      : photos.firstWhere(
          (p) => p.lastShown == null,
          orElse: () => photos.first,
        );
}

class _First extends Fake implements Random {
  @override
  int nextInt(int max) => 0;
}

class _Storage extends Fake implements StorageProvider {}

class _Service extends PhotoService {
  _Service(_Repository repository, ConfigProvider config, ValueNotifier<bool> power)
    : super(
        powerPause: power,
        repository: repository,
        configProvider: config,
        playlistStrategy: _Playlist(),
        shuffleDeck: ShuffleDeck(random: _First()),
        storageProvider: _Storage(),
        syncProviderFactory: () => throw UnimplementedError(),
      );

  // Use real history and selection without starting background sync.
  int syncRechecks = 0;
  @override
  void recheckAutoSync() => syncRechecks++;

  Completer<void>? initializing;
  @override
  Future<void> initialize() async => initializing?.future;
}

class _File extends Fake implements File {
  _File(this.path);
  @override
  final String path;
  bool present = true;
  Completer<bool>? pendingExists;
  int reads = 0;
  int attempts = 0;
  @override
  Future<bool> exists() async {
    attempts++;
    return pendingExists?.future ?? present;
  }

  @override
  Future<int> length() async {
    reads++;
    throw FileSystemException('Unreadable', path);
  }
}

PhotoEntry _photo(String path) =>
    PhotoEntry(file: _File(path), date: DateTime(2026), sizeBytes: 1)
      ..setExifMetadata();

// Control the exact frame at which FileImage resolves, including cache hits
// for files that have since been deleted. Uncached files fail in length().
Future<void> _cache(
  PhotoEntry photo, {
  Future<void>? pending,
  int width = 1,
}) async {
  final provider = PhotoSlide.createOptimizedProvider(
    photo,
    const Size(800, 600),
  );
  final key = await provider.obtainKey(ImageConfiguration.empty);
  Future<ImageInfo> frame() async {
    await pending;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.red, BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width, 1);
    picture.dispose();
    return ImageInfo(image: image);
  }

  imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(frame()));
}

void main() {
  late _Repository repository;
  late _Service service;
  late ValueNotifier<bool> power;
  late _Config config;
  late _Display display;
  late DateTime now;
  late int wakeToggles;
  late PhotoEntry a, b, c;
  setUp(() {
    display = _Display();
    now = DateTime(2026, 1, 1, 21, 59, 55);
    wakeToggles = 0;
    config = _Config()
      ..slideDurationSeconds = 10
      ..transitionDurationMs = 100
      ..showClock = false
      ..keepAliveEnabled = false;
    repository = _Repository();
    power = ValueNotifier(false);
    service = _Service(repository, config, power);
    a = _photo('a.jpg');
    b = _photo('b.jpg');
    c = _photo('c.jpg');
    repository.photos.addAll([a, b, c]);
  });
  tearDown(() {
    service.dispose();
    config.dispose();
  });

  test('sorted mode follows the displayed photo, not a pending draw or old history', () {
    service.confirmDisplay(service.nextPhoto()!);
    service.confirmDisplay(service.nextPhoto()!);
    service.confirmDisplay(service.previousPhoto()!);
    config
      ..playbackMode = PlaybackMode.sorted
      ..sortDescending = true;
    expect(service.nextPhoto(), c);
    // No confirmation: the interrupted preload must not advance the cursor.
    expect(service.nextPhoto(), c);
    service.confirmDisplay(c);
    expect(service.previousPhoto(), a);
    config.sortDescending = false;
    expect(service.nextPhoto(), a);
    config.playbackMode = PlaybackMode.shuffle;
    expect(service.nextPhoto(currentPath: c.file.path), a);
  });

  test('a replacement at the same path anchors the updated date order', () {
    config
      ..playbackMode = PlaybackMode.sorted
      ..photoSort = PhotoSort.firstSeen;
    a.firstSeen = DateTime.utc(2010);
    b.firstSeen = DateTime.utc(2020);
    c.firstSeen = DateTime.utc(2022);
    service.confirmDisplay(service.nextPhoto()!);
    repository.photos[0] = _photo('a.jpg')..firstSeen = DateTime.utc(2021);
    expect(service.nextPhoto(), c);
    expect(service.previousPhoto(), b);
  });

  test('switching to Shuffle drops forward history and avoids the current photo', () {
    expect(service.nextPhoto(), a);
    expect(service.nextPhoto(), b);
    expect(service.previousPhoto(), a);
    config.playbackMode = PlaybackMode.shuffle;
    repository.photos
      ..remove(c)
      ..insert(0, c);
    final next = service.nextPhoto(currentPath: a.file.path)!;
    expect(next, c);
    service.confirmDisplay(next);
    expect(service.previousPhoto(), a);
    expect(service.nextPhoto(), c);
    expect(service.nextPhoto(currentPath: c.file.path), a);
  });

  test('rechecking the same album preserves the unfinished round', () async {
    config
      ..activeSourceType = 'device_photos'
      ..playbackMode = PlaybackMode.shuffle;
    final first = service.nextPhoto()!;
    service.confirmDisplay(first);
    final second = service.nextPhoto()!;
    service.confirmDisplay(second);
    service.recheckDeviceAlbum();
    expect(service.nextPhoto(), isNull);
    repository.photos.addAll([_photo('a.jpg'), _photo('b.jpg'), c]);
    expect(service.nextPhoto(), c);
  });

  test('an album recheck after going back avoids repeating the visible photo', () {
    config
      ..activeSourceType = 'device_photos'
      ..playbackMode = PlaybackMode.shuffle;
    repository.photos.remove(c);
    service.confirmDisplay(service.nextPhoto()!);
    service.confirmDisplay(service.nextPhoto()!);
    final previous = service.previousPhoto()!;
    expect(previous, a);
    service.confirmDisplay(previous);
    service.recheckDeviceAlbum();
    final replacement = _photo('b.jpg');
    repository.photos.addAll([_photo('a.jpg'), replacement]);
    expect(service.nextPhoto(), replacement);
  });

  test('PhotoService prunes deleted history in both directions', () {
    expect(service.nextPhoto(), a);
    expect(service.nextPhoto(), b);
    expect(service.nextPhoto(), c);
    repository.photos.remove(b);
    expect(service.previousPhoto(), a);
    expect(service.nextPhoto(), c);
    repository.photos.clear();
    expect(service.previousPhoto(), isNull);
    expect(service.nextPhoto(), isNull);
  });

  test(
    'PhotoService skips removed forward history and preserves the cursor',
    () {
      for (final photo in [a, b, c]) {
        expect(service.nextPhoto(), photo);
      }
      expect(service.previousPhoto(), b);
      expect(service.previousPhoto(), a);
      repository.photos.remove(b);
      expect(service.nextPhoto(), c);
      repository.photos.remove(c);
      expect(service.previousPhoto(), a);
    },
  );

  Future<void> start(
    WidgetTester tester, {
    _Metadata? metadata,
    bool settle = true,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    addTearDown(imageCache.clear);
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
      (_) async {
        wakeToggles++;
        return const StandardMessageCodec().encodeMessage([null]);
      },
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<DisplayController>.value(value: display),
          if (metadata != null) ...[
            Provider<MetadataProvider>.value(value: metadata),
            Provider<GeocodingService>.value(value: metadata),
          ],
          ChangeNotifierProvider<ConfigProvider>.value(value: config),
          ChangeNotifierProvider<PhotoService>.value(value: service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SlideshowScreen(now: () => now),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  void visible(WidgetTester tester, PhotoEntry photo) {
    expect(tester.widget<PhotoSlide>(find.byType(PhotoSlide)).photo, photo);
    expect(
      tester
          .widgetList<RawImage>(find.byType(RawImage))
          .every((w) => w.image != null),
      isTrue,
    );
  }

  Iterable<PhotoEntry> liveSlides(WidgetTester tester) => tester
      .widgetList<PhotoSlide>(find.byType(PhotoSlide))
      .map((slide) => slide.photo);

  testWidgets('sorted playback uses live neighbors after additions and deletion', (tester) async {
    config.playbackMode = PlaybackMode.sorted;
    repository.photos
      ..clear()
      ..addAll([c, a]);
    for (final photo in [a, b, c]) {
      await _cache(photo);
    }
    await start(tester);
    visible(tester, a);
    repository.photos.add(b);
    repository.changes.add(null);
    await tester.pumpAndSettle();
    visible(tester, a);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    visible(tester, b);
    repository.photos.remove(b);
    repository.changes.add(null);
    await tester.pumpAndSettle();
    visible(tester, c);
    await tester.tapAt(const Offset(750, 300));
    await tester.pumpAndSettle();
    visible(tester, a);
    await tester.tapAt(const Offset(50, 300));
    await tester.pumpAndSettle();
    visible(tester, c);
  });

  testWidgets('sorted mode skips a broken neighbor in either direction', (tester) async {
    config.playbackMode = PlaybackMode.sorted;
    await _cache(a);
    await _cache(c);
    await start(tester);
    visible(tester, a);
    await tester.tapAt(const Offset(750, 300));
    await tester.pumpAndSettle();
    visible(tester, c);
    await tester.tapAt(const Offset(50, 300));
    await tester.pumpAndSettle();
    visible(tester, a);
    expect((b.file as _File).attempts, 2);
  });

  testWidgets('shuffle keeps round progress through history and collection changes', (tester) async {
    config.playbackMode = PlaybackMode.shuffle;
    for (final photo in repository.photos) {
      await _cache(photo);
    }
    await start(tester);
    visible(tester, a);
    Future<void> go(double x, PhotoEntry expected) async {
      await tester.tapAt(Offset(x, 300));
      await tester.pumpAndSettle();
      visible(tester, expected);
    }
    await go(750, b);
    await go(50, a);
    await go(750, b);
    final added = _photo('new.jpg');
    await _cache(added);
    repository.photos..remove(c)..add(added);
    repository.changes.add(null);
    await tester.pumpAndSettle();
    visible(tester, b);
    await go(750, added);
    await go(750, a);
    await go(750, b);
    await go(750, added);
  });

  testWidgets('an interrupted preload does not consume a shuffle slot', (tester) async {
    config.playbackMode = PlaybackMode.shuffle;
    final pending = Completer<void>();
    await _cache(a);
    await _cache(b, pending: pending.future);
    await _cache(c);
    await start(tester);
    await tester.tapAt(const Offset(750, 300));
    await tester.pump();
    expect((b.file as _File).attempts, 1);
    await tester.tapAt(const Offset(750, 300));
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    visible(tester, b);
    await tester.tapAt(const Offset(750, 300));
    await tester.pumpAndSettle();
    visible(tester, c);
  });

  testWidgets('shuffle skips unreadable files without dropping the remaining round', (tester) async {
    config.playbackMode = PlaybackMode.shuffle;
    await _cache(a);
    await _cache(c);
    await start(tester);
    visible(tester, a);
    await tester.tapAt(const Offset(750, 300));
    await tester.pumpAndSettle();
    visible(tester, c);
    expect((b.file as _File).attempts, 1);
    await tester.tapAt(const Offset(50, 300));
    await tester.pumpAndSettle();
    visible(tester, a);
  });

  testWidgets('rapid navigation keeps only the latest pair of slides', (tester) async {
    for (final photo in repository.photos) {
      await _cache(photo);
    }
    await start(tester);
    var outgoing = a;
    for (final incoming in [b, c, b, c, b, c]) {
      final back = outgoing == c;
      await tester.tapAt(Offset(back ? 50 : 750, 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(liveSlides(tester), [outgoing, incoming]);
      outgoing = incoming;
    }
    await tester.pumpAndSettle();
    visible(tester, c);
  });

  testWidgets('five-second fades stay bounded at five-second intervals', (tester) async {
    config
      ..slideDurationSeconds = 5
      ..transitionDurationMs = 5000;
    for (final photo in repository.photos) {
      await _cache(photo);
    }
    await start(tester, settle: false);
    await tester.pump(const Duration(seconds: 5));
    expect(liveSlides(tester), [a, b]);
    await tester.pump(const Duration(seconds: 5));
    expect(liveSlides(tester), [b, c]);
    await tester.pump(const Duration(seconds: 4));
    expect(liveSlides(tester), [b, c]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

  test('history resolves replacements in both directions', () {
    expect(service.nextPhoto(), a);
    expect(service.nextPhoto(), b);
    final replacementA = _photo(a.file.path);
    final replacementB = _photo(b.file.path);
    repository.photos[0] = replacementA;
    repository.photos[1] = replacementB;
    expect(service.previousPhoto(), replacementA);
    expect(service.nextPhoto(), replacementB);
  });

  testWidgets('resume discards a cached device album before selecting again', (tester) async {
    config.activeSourceType = 'device_photos';
    await _cache(a);
    await start(tester);
    visible(tester, a);
    expect(repository.reloads, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(repository.reloads, 1);
    expect(find.byType(PhotoSlide), findsNothing);
    expect(service.previousPhoto(), isNull);
    expect((a.file as _File).attempts, 1);
  });

  testWidgets('timer clears a deleted sole slide before the watcher updates', (
    tester,
  ) async {
    repository.photos.removeRange(1, 3);
    await _cache(a);
    await start(tester);
    visible(tester, a);
    (a.file as _File).present = false;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoSlide), findsNothing);
    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
  });

  testWidgets(
    'a missed deletion evicts the frame even if the entry is reused',
    (tester) async {
      repository.photos.removeRange(1, 3);
      await _cache(a);
      await start(tester);
      visible(tester, a);
      (a.file as _File).present = false;
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoSlide), findsNothing);

      (a.file as _File).present = true;
      await _cache(a, width: 2);
      repository.changes.add(null);
      await tester.pumpAndSettle();
      visible(tester, a);
      expect(
        tester.widgetList<RawImage>(find.byType(RawImage)).first.image!.width,
        2,
      );
    },
  );

  testWidgets('back from a deleted first slide tries unvisited photos', (
    tester,
  ) async {
    repository.photos.remove(c);
    await _cache(a);
    await _cache(b);
    await start(tester);
    visible(tester, a);
    (a.file as _File).present = false;
    await tester.tapAt(const Offset(50, 300));
    await tester.pumpAndSettle();
    visible(tester, b);
    expect((a.file as _File).attempts, 2);
  });

  for (final removeFirst in [false, true]) {
    testWidgets(
      'same-path replacement displays a fresh frame (remove first: $removeFirst)',
      (tester) async {
        repository.photos.removeRange(1, 3);
        await _cache(a);
        await start(tester);
        visible(tester, a);
        expect(
          tester.widgetList<RawImage>(find.byType(RawImage)).first.image!.width,
          1,
        );
        if (removeFirst) {
          repository.photos.clear();
          repository.changes.add(null);
          await tester.pumpAndSettle();
          expect(find.byType(PhotoSlide), findsNothing);
        }
        final replacement = _photo(a.file.path);
        await _cache(replacement, width: 2);
        repository.photos
          ..clear()
          ..add(replacement);
        repository.changes.add(null);
        await tester.pumpAndSettle();
        visible(tester, replacement);
        expect(
          tester
              .widgetList<RawImage>(find.byType(RawImage))
              .map((w) => w.image!.width),
          everyElement(2),
        );
      },
    );
  }

  testWidgets(
    'automatic advance skips missing cached and unreadable photos in one tick',
    (tester) async {
      final d = _photo('d.jpg');
      repository.photos.add(d);
      await _cache(a);
      await _cache(b);
      await _cache(d);
      await start(tester);
      visible(tester, a);
      (b.file as _File).present = false;
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      visible(tester, d);
      expect((c.file as _File).attempts, 1);
    },
  );

  testWidgets(
    'previous skips missing history and still permits forward navigation',
    (tester) async {
      for (final photo in repository.photos) {
        await _cache(photo);
      }
      await start(tester);
      for (final photo in [b, c]) {
        await tester.tapAt(const Offset(750, 300));
        await tester.pumpAndSettle();
        visible(tester, photo);
      }
      (b.file as _File).present = false;
      await tester.tapAt(const Offset(50, 300));
      await tester.pumpAndSettle();
      visible(tester, a);
      await tester.tapAt(const Offset(750, 300));
      await tester.pumpAndSettle();
      visible(tester, c);
      expect((b.file as _File).attempts, 2);
    },
  );

  testWidgets('all invalid stops at empty state and recovers on change', (
    tester,
  ) async {
    await start(tester);
    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    for (final photo in repository.photos) {
      expect((photo.file as _File).attempts, 1);
    }
    await _cache(a);
    repository.changes.add(null);
    await tester.pumpAndSettle();
    visible(tester, a);
  });

  testWidgets('failed alternatives preserve the current slide until removed', (
    tester,
  ) async {
    await _cache(a);
    await start(tester);
    await tester.tapAt(const Offset(750, 300));
    await tester.pumpAndSettle();
    visible(tester, a);
    repository.photos.clear();
    repository.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoSlide), findsNothing);
    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
  });

  testWidgets('empty sync clears both slides during a transition', (
    tester,
  ) async {
    await _cache(a);
    await _cache(b);
    await start(tester);
    await tester.tapAt(const Offset(750, 300));
    await tester.pump();
    expect(find.byType(PhotoSlide), findsNWidgets(2));
    repository.photos.clear();
    repository.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoSlide), findsNothing);
    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
  });

  testWidgets(
    'empty replacement source invalidates the visible and pending slides',
    (tester) async {
      await _cache(a);
      final pending = Completer<void>();
      await _cache(b, pending: pending.future);
      await start(tester);
      await tester.tapAt(const Offset(750, 300));
      await tester.pump();
      expect((b.file as _File).attempts, 1);
      repository.photos.clear();
      repository.changes.add(null);
      await tester.pump();
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.byType(PhotoSlide), findsNothing);
      expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
    },
  );

  testWidgets(
    'sync invalidates a delayed preload while current slide survives',
    (tester) async {
      await _cache(a);
      final pending = Completer<void>();
      await _cache(b, pending: pending.future);
      await start(tester);
      await tester.tapAt(const Offset(750, 300));
      await tester.pump();
      expect((b.file as _File).attempts, 1);
      repository.photos.remove(b);
      repository.changes.add(null);
      await tester.pump();
      pending.complete();
      await tester.pumpAndSettle();
      visible(tester, a);
    },
  );

  testWidgets(
    'native fallback keeps display awake and ignores delayed init at night',
    (tester) async {
      service.initializing = Completer<void>();
      display.hasScheduledWake = false;
      now = DateTime(2026, 1, 1, 23);
      config
        ..scheduleEnabled = true
        ..useNativeScreenOff = true;
      await start(tester);
      service.initializing!.complete();
      await tester.tapAt(const Offset(750, 300));
      await tester.pump(const Duration(minutes: 1));
      expect(a.lastShown, isNull);
      expect(wakeToggles, 1);
      await _cache(a);
      now = DateTime(2026, 1, 2, 8);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      visible(tester, a);
      expect((a.file as _File).attempts, 1);
    },
  );

  testWidgets('a cold night start revalidates the device album before playback', (tester) async {
    now = DateTime(2026, 1, 1, 23);
    config
      ..activeSourceType = 'device_photos'
      ..scheduleEnabled = true;
    await _cache(a);
    await start(tester);
    expect(repository.reloads, 0);
    now = DateTime(2026, 1, 2, 8);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(repository.reloads, 1);
    expect(find.byType(PhotoSlide), findsNothing);
    expect((a.file as _File).attempts, 0);
  });

  testWidgets(
    'cold native night wakes once but waits for foreground playback',
    (tester) async {
      now = DateTime(2026, 1, 1, 23);
      config
        ..scheduleEnabled = true
        ..useNativeScreenOff = true;
      await start(tester);
      expect(display.sleeps, [DateTime(2026, 1, 2, 8)]);
      expect(
        wakeToggles,
        2,
      ); // enable until native sleep confirmed, then release
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(repository.photos.every((p) => p.lastShown == null), isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      repository.photos.removeRange(0, 2);
      await _cache(c);
      repository.changes.add(null);
      now = DateTime(2026, 1, 2, 8);
      await tester.pump(const Duration(minutes: 1));
      expect(display.wakes, 1);
      expect(c.lastShown, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      visible(tester, c);
      expect((c.file as _File).attempts, 1);
      expect(display.wakes, 1);
      expect(wakeToggles, 3);
    },
  );

  testWidgets(
    'night invalidates pending frame and ignores repository changes until day',
    (tester) async {
      config.scheduleEnabled = true;
      await _cache(a);
      final pending = Completer<void>();
      await _cache(b, pending: pending.future);
      await _cache(c);
      await start(tester);
      visible(tester, a);
      await tester.tapAt(const Offset(750, 300));
      await tester.pump();
      expect((b.file as _File).attempts, 1);
      now = DateTime(2026, 1, 1, 22);
      await tester.pump(const Duration(seconds: 5));
      expect(display.dims, 1);
      expect(wakeToggles, 1); // dim-only must not allow the device to sleep
      pending.complete();
      await tester.pumpAndSettle();
      repository.photos.removeRange(0, 2);
      repository.changes.add(null);
      await tester.pump(const Duration(minutes: 2));
      expect(find.byType(PhotoSlide), findsNothing);
      expect((c.file as _File).attempts, 0);
      config
        ..nightStartHour = 23
        ..changed();
      await tester.pumpAndSettle();
      visible(tester, c);
      expect(display.wakes, 1);
      expect((c.file as _File).attempts, 1);
    },
  );

  testWidgets('late existence check cannot launch decode or select a retry', (
    tester,
  ) async {
    await _cache(a);
    await start(tester);
    final file = b.file as _File;
    file.pendingExists = Completer<bool>();
    await tester.pump(const Duration(seconds: 10));
    expect(file.attempts, 1);
    now = DateTime(2026, 1, 1, 23);
    config
      ..scheduleEnabled = true
      ..changed();
    file.pendingExists!.complete(true);
    await tester.pumpAndSettle();
    expect(file.reads, 0);
    expect(c.lastShown, isNull);
    repository.photos.removeRange(0, 2);
    await _cache(c);
    config
      ..scheduleEnabled = false
      ..changed();
    await tester.pumpAndSettle();
    visible(tester, c);
  });

  Future<void> openSettings(WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => '/documents',
    );
    PackageInfo.setMockInitialValues(
      appName: 'Test',
      packageName: 'test',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    await tester.tapAt(const Offset(400, 300));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
  }

  testWidgets('cold power pause allows settings without starting playback', (tester) async {
    power.value = true;
    await start(tester);
    expect(find.byIcon(Icons.battery_saver_outlined), findsOneWidget);
    await openSettings(tester);
    power.value = false;
    await tester.pumpAndSettle();
    expect((a.file as _File).attempts, 0);
    expect(display.wakes, 0);
  });

  testWidgets('power recovery waits for the foreground and never wakes Android', (tester) async {
    power.value = true;
    await _cache(a);
    await start(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    power.value = false;
    await tester.pump(const Duration(minutes: 1));
    expect((a.file as _File).attempts, 0);
    expect(wakeToggles, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    visible(tester, a);
    expect(wakeToggles, 2);
    expect(display.wakes, 0);
  });

  testWidgets('power pause stops pending decode, releases lock and respects night', (tester) async {
    config
      ..scheduleEnabled = true
      ..useNativeScreenOff = true;
    await _cache(a);
    await start(tester);
    visible(tester, a);
    final file = b.file as _File;
    file.pendingExists = Completer<bool>();
    await tester.tapAt(const Offset(750, 300));
    await tester.pump();
    expect(file.attempts, 1);
    power.value = true;
    file.pendingExists!.complete(true);
    repository.changes.add(null);
    await tester.pumpAndSettle();
    expect(file.reads, 0);
    expect(wakeToggles, 2);
    expect(find.byType(PhotoSlide), findsNothing);
    now = DateTime(2026, 1, 1, 22);
    await tester.pump(const Duration(seconds: 5));
    power.value = false;
    await tester.pump(const Duration(minutes: 1));
    expect(display.sleeps, [DateTime(2026, 1, 2, 8)]);
    expect(display.wakes, 0);
    expect(wakeToggles, 2);
    expect(c.lastShown, isNull);
  });

  for (final disable in [false, true]) {
    testWidgets(
      'settings restores dim display on ${disable ? 'disable' : 'morning'} without playing',
      (tester) async {
        now = DateTime(2026, 1, 1, 23);
        config.scheduleEnabled = true;
        await start(tester);
        expect(display.dims, 1);
        await openSettings(tester);
        expect(display.wakes, 0);
        if (disable) {
          config
            ..scheduleEnabled = false
            ..changed();
        } else {
          now = DateTime(2026, 1, 2, 8);
        }
        await tester.pump(const Duration(minutes: 1));
        expect(display.wakes, 1);
        expect(find.byIcon(Icons.arrow_back), findsOneWidget);
        now = DateTime(2026, 1, 2, 23);
        config
          ..scheduleEnabled = true
          ..useNativeScreenOff = true
          ..changed();
        await tester.pump(const Duration(minutes: 1));
        expect(display.sleeps, isEmpty);
        expect(display.dims, 1);
        expect(a.lastShown, isNull);
      },
    );
  }

  testWidgets('same slide recovers discarded EXIF and location only once', (
    tester,
  ) async {
    config
      ..showPhotoInfo = true
      ..geocodingEnabled = true;
    final photo = PhotoEntry(
      file: _File('exif.jpg'),
      date: DateTime(2026),
      sizeBytes: 1,
    );
    repository.photos
      ..clear()
      ..add(photo);
    final metadata = _Metadata();
    await _cache(photo);
    await start(tester, metadata: metadata);
    const exif = ExifMetadata(location: GpsCoordinates(10, 20));
    void lifecycle(AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);
    lifecycle(AppLifecycleState.inactive);
    metadata.exif.single.complete(exif);
    await tester.pump();
    expect(photo.exifLoaded, isFalse);
    expect(metadata.locations, isEmpty);
    lifecycle(AppLifecycleState.resumed);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    expect(metadata.exif, hasLength(2));
    metadata.exif.last.complete(exif);
    await tester.pumpAndSettle();
    expect(photo.hasLocation, isTrue);
    await openSettings(tester);
    metadata.locations.single.complete('Dropped');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(metadata.locations, hasLength(2));
    metadata.locations.last.complete('Berlin');
    await tester.pumpAndSettle();
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    visible(tester, photo);
    expect(
      tester
          .widget<PhotoInfoOverlay>(find.byType(PhotoInfoOverlay))
          .locationName,
      'Berlin',
    );
    expect(metadata.exif, hasLength(2));
    expect(metadata.locations, hasLength(2));
    expect((photo.file as _File).attempts, 1);
  });

  testWidgets('settings and background block timer and watcher restart', (
    tester,
  ) async {
    await _cache(a);
    await _cache(b);
    await start(tester);
    await openSettings(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final beforeResume = service.syncRechecks;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(service.syncRechecks, beforeResume + 1);
    repository.photos.remove(a);
    repository.changes.add(null);
    await tester.pump(const Duration(minutes: 1));
    expect(b.lastShown, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    expect(b.lastShown, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    visible(tester, b);
    expect((b.file as _File).attempts, 1);
  });
}
