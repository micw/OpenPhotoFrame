import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/interfaces/config_provider.dart';
import 'package:open_photo_frame/domain/interfaces/photo_repository.dart';
import 'package:open_photo_frame/domain/interfaces/playlist_strategy.dart';
import 'package:open_photo_frame/domain/interfaces/storage_provider.dart';
import 'package:open_photo_frame/domain/models/photo_entry.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/photo_service.dart';
import 'package:open_photo_frame/l10n/app_localizations.dart';
import 'package:open_photo_frame/ui/screens/slideshow_screen.dart';
import 'package:open_photo_frame/ui/widgets/photo_slide.dart';
import 'package:provider/provider.dart';

class _Repository extends Fake implements PhotoRepository {
  final changes = StreamController<void>.broadcast();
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

class _Storage extends Fake implements StorageProvider {}

class _Service extends PhotoService {
  _Service(_Repository repository, ConfigProvider config)
    : super(
        repository: repository,
        configProvider: config,
        playlistStrategy: _Playlist(),
        storageProvider: _Storage(),
        syncProviderFactory: () => throw UnimplementedError(),
      );

  // Use real history and selection without starting background sync.
  @override
  Future<void> initialize() async {}
}

class _File extends Fake implements File {
  _File(this.path);
  @override
  final String path;
  bool present = true;
  int attempts = 0;
  @override
  Future<bool> exists() async {
    attempts++;
    return present;
  }

  @override
  Future<int> length() async => throw FileSystemException('Unreadable', path);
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
  late JsonConfigService config;
  late PhotoEntry a, b, c;
  setUp(() {
    config = JsonConfigService()
      ..slideDurationSeconds = 10
      ..transitionDurationMs = 100
      ..showClock = false
      ..keepAliveEnabled = false;
    repository = _Repository();
    service = _Service(repository, config);
    a = _photo('a.jpg');
    b = _photo('b.jpg');
    c = _photo('c.jpg');
    repository.photos.addAll([a, b, c]);
  });
  tearDown(() {
    service.dispose();
    config.dispose();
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

  Future<void> start(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    addTearDown(imageCache.clear);
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConfigProvider>.value(value: config),
          ChangeNotifierProvider<PhotoService>.value(value: service),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SlideshowScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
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
}
