import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/photo_entry.dart';
import 'package:open_photo_frame/domain/models/smart_shuffle.dart';
import 'package:open_photo_frame/infrastructure/strategies/weighted_freshness_strategy.dart';

class _TestRandom implements Random {
  _TestRandom(this.draw);

  final double Function() draw;

  @override
  double nextDouble() => draw();

  @override
  int nextInt(int max) => throw UnsupportedError('Expected weighted selection');

  @override
  bool nextBool() => throw UnsupportedError('Expected weighted selection');
}

void main() {
  final now = DateTime.utc(2025, 1, 1);

  WeightedFreshnessStrategy makeStrategy({
    double? draw,
    int strength = 20,
    int samples = 1,
  }) {
    // Sweep the midpoint of each equal-sized slice of the unit interval.
    var index = 0;
    return WeightedFreshnessStrategy(
      now: () => now,
      random: _TestRandom(() => draw ?? ((index++ % samples) + 0.5) / samples),
      settings: () => SmartShuffle(strength: strength),
    );
  }

  group('WeightedFreshnessStrategy', () {
    late WeightedFreshnessStrategy strategy;

    setUp(() {
      strategy = makeStrategy();
    });

    // Helper: Create dummy photos with specific dates
    List<PhotoEntry> createPhotos(int count, {int dayOffset = 0}) {
      return List.generate(count, (i) {
        final date = now.subtract(Duration(days: dayOffset + i));
        return PhotoEntry(
          file: File('/fake/photo_$i.jpg'),
          date: date,
          sizeBytes: 1024,
        );
      });
    }

    test('should return null when no photos available', () {
      final result = strategy.nextPhoto([]);
      expect(result, isNull);
    });

    test('weights a single photo by first seen', () {
      final photo = createPhotos(1, dayOffset: 365).single
        ..firstSeen = now.subtract(const Duration(days: 1));
      expect(strategy.nextPhoto([photo]), same(photo));
      expect(photo.lastShown, now);
      expect(photo.weight, closeTo(17.2962220732, 1e-8));
    });

    test('prefers a newly added old file over a recently modified one', () {
      final existing = createPhotos(1).single
        ..firstSeen = now.subtract(const Duration(days: 7));
      final added = PhotoEntry(
        file: File('/fake/old.jpg'),
        date: DateTime.utc(2000),
        sizeBytes: 1024,
      )..firstSeen = now;

      expect(makeStrategy(draw: 0.5).nextPhoto([existing, added]), same(added));
      expect(existing.weight, closeTo(7.48764286, 1e-8));
      expect(added.weight, 20);
      expect(added.date, DateTime.utc(2000));
    });

    test('changing the time basis reverses the preference without rewriting dates', () {
      final old = now.subtract(const Duration(days: 365));
      final recentEdit = createPhotos(1).single..firstSeen = old;
      final newArrival = createPhotos(1, dayOffset: 365).single..firstSeen = now;
      final photos = [recentEdit, newArrival];
      for (final basis in ShuffleTimeBasis.values) {
        final active = WeightedFreshnessStrategy(
          settings: () => SmartShuffle(timeBasis: basis),
          now: () => now,
          random: _TestRandom(() => 0.5),
        );
        final byArrival = basis == ShuffleTimeBasis.firstSeen;
        expect(active.nextPhoto(photos), same(byArrival ? newArrival : recentEdit));
        active.nextPhoto([newArrival]);
        expect(newArrival.weight, closeTo(byArrival ? 20 : 1, 1e-8));
      }
      expect(newArrival.firstSeen, now);
      expect(newArrival.date, old);
    });

    test('should prefer newer photos without excluding old ones', () {
      final photos = createPhotos(5);
      final oldPhotos = createPhotos(5, dayOffset: 365);
      final allPhotos = [...photos, ...oldPhotos];

      // The first five photos own about 94% of the weighted interval,
      // not the 50% they would receive under uniform selection.
      expect(makeStrategy(draw: 0.93).nextPhoto(allPhotos), same(photos.last));
      expect(makeStrategy(draw: 0.945).nextPhoto(allPhotos), same(oldPhotos.first));
    });

    test('should respect count-based cooldown', () {
      final photos = createPhotos(10);
      
      // Select first photo
      final first = strategy.nextPhoto(photos);
      expect(first, isNotNull);
      
      // The very next selection should NOT be the same photo (hard cooldown)
      final second = strategy.nextPhoto(photos);
      expect(second, isNotNull);
      expect(identical(second, first), isFalse,
          reason: 'Recently selected photo should be in cooldown');
    });

    test('should apply cooldown fallback with small collections', () {
      final photos = createPhotos(2);
      
      // With only 2 photos, both should eventually be selected
      final selections = <PhotoEntry>{};
      for (int i = 0; i < 10; i++) {
        final photo = strategy.nextPhoto(photos);
        if (photo != null) selections.add(photo);
      }

      expect(selections.length, equals(2),
          reason: 'Both photos should be selected eventually even with cooldown');
    });

    test('uses file dates when no first-seen dates are assigned', () {
      final today = createPhotos(1, dayOffset: 0).first;
      final yesterday = createPhotos(1, dayOffset: 1).first;
      final oneWeekAgo = createPhotos(1, dayOffset: 7).first;
      final oneYearAgo = createPhotos(1, dayOffset: 365).first;

      final photos = [today, yesterday, oneWeekAgo, oneYearAgo];
      
      // Trigger weight calculation by selecting
      strategy.nextPhoto(photos);

      expect(today.weight, 20);
      expect(yesterday.weight, closeTo(17.2962220732, 1e-8));
      expect(oneWeekAgo.weight, closeTo(7.48764286, 1e-8));
      expect(oneYearAgo.weight, closeTo(1, 1e-8));
    });

    test('should handle edge case: only one photo', () {
      final photos = createPhotos(1);

      // Should return that photo every time
      for (int i = 0; i < 5; i++) {
        final result = strategy.nextPhoto(photos);
        expect(result, equals(photos.first));
      }
    });

    test('should distribute selection across all photos eventually', () {
      final photos = createPhotos(10);
      final strategy = makeStrategy(samples: 20);
      final selectionCount = <PhotoEntry, int>{};

      // Sweep the interval once with cooldown active.
      for (int i = 0; i < 20; i++) {
        final photo = strategy.nextPhoto(photos);
        if (photo != null) {
          selectionCount[photo] = (selectionCount[photo] ?? 0) + 1;
        }
      }

      // All photos should have been selected at least once
      expect(selectionCount.length, equals(10),
          reason: 'All photos should be selected at least once over 20 iterations');
      
      // Each photo should have been selected at least a few times
      for (final count in selectionCount.values) {
        expect(count, greaterThan(0));
      }
    });

    test('uses the configured strength', () {
      final recent = createPhotos(1).single;
      final old = createPhotos(1, dayOffset: 100).single;
      final photos = [recent, old];

      // The same draw falls inside the recent photo's share at strength 100
      // (~99%), but outside it at strength 10 (~91%).
      final high = makeStrategy(strength: 100, draw: 0.95);
      final low = makeStrategy(strength: 10, draw: 0.95);
      expect(high.nextPhoto(photos), same(recent));
      expect(low.nextPhoto(photos), same(old));
    });

    test('changes take effect on the next draw without resetting history', () {
      var settings = const SmartShuffle();
      var reads = 0;
      final active = WeightedFreshnessStrategy(
        settings: () {
          reads++;
          return settings;
        },
        now: () => now,
        random: _TestRandom(() => 0),
      );
      final photos = createPhotos(3);
      expect(active.nextPhoto(photos), same(photos[0]));
      expect(photos[0].weight, 20);
      settings = const SmartShuffle(strength: 5, durationDays: 1);
      expect(active.nextPhoto(photos), same(photos[1]));
      expect(photos[1].weight, closeTo(1.04, 1e-9));
      expect(reads, 2);
    });

    test('a one-day bonus decays within the day', () {
      final photo = createPhotos(1).single;
      var clock = now;
      final active = WeightedFreshnessStrategy(
        settings: () => const SmartShuffle(durationDays: 1),
        now: () => clock,
      );
      active.nextPhoto([photo]);
      expect(photo.weight, 20);
      clock = now.add(const Duration(hours: 12));
      active.nextPhoto([photo]);
      expect(photo.weight, closeTo(2.9, 1e-9));
    });

    test('clamps a future first-seen date to age zero', () {
      final photo = createPhotos(1, dayOffset: 365).single
        ..firstSeen = now.add(const Duration(days: 10));
      strategy.nextPhoto([photo]);
      expect(photo.weight, 20);
    });
  });

  group('WeightedFreshnessStrategy - Adaptive Count-based Cooldown', () {
    test('should prevent immediate repetition with small collection (5 photos)', () {
      final strategy = makeStrategy();
      final photos = List.generate(5, (i) {
        return PhotoEntry(
          file: File('/fake/photo_$i.jpg'),
          date: now.subtract(Duration(days: i)),
          sizeBytes: 1024,
        );
      });

      // Select first photo
      final first = strategy.nextPhoto(photos);
      expect(first, isNotNull);

      // Next selection should NOT be the same photo
      final second = strategy.nextPhoto(photos);
      expect(second, isNotNull);
      expect(identical(second, first), isFalse,
          reason: 'Should not select the same photo twice in a row');
    });

    test('should ensure good rotation with 5 photos over 20 selections', () {
      final strategy = makeStrategy(samples: 20);
      final photos = List.generate(5, (i) {
        return PhotoEntry(
          file: File('/fake/photo_$i.jpg'),
          date: now.subtract(Duration(days: i)),
          sizeBytes: 1024,
        );
      });

      final selections = <PhotoEntry>[];
      for (int i = 0; i < 20; i++) {
        final photo = strategy.nextPhoto(photos);
        if (photo != null) selections.add(photo);
      }

      // All 5 photos should have been selected at least once
      final uniquePhotos = selections.toSet();
      expect(uniquePhotos.length, equals(5),
          reason: 'All 5 photos should be selected at least once over 20 iterations');

      // Check for immediate repetitions (same photo twice in a row)
      int immediateRepeats = 0;
      for (int i = 1; i < selections.length; i++) {
        if (identical(selections[i], selections[i - 1])) {
          immediateRepeats++;
        }
      }
      expect(immediateRepeats, equals(0),
          reason: 'No photo should be selected twice in a row');
    });

    test('should handle 1 photo gracefully (no alternative)', () {
      final strategy = makeStrategy();
      final photos = [
        PhotoEntry(
          file: File('/fake/only.jpg'),
          date: now,
          sizeBytes: 1024,
        )
      ];

      // Should return the same photo every time (no alternative)
      for (int i = 0; i < 5; i++) {
        final photo = strategy.nextPhoto(photos);
        expect(photo, equals(photos.first));
      }
    });

    test('should prevent early repetition with 20 photos', () {
      final strategy = makeStrategy(samples: 15);
      final photos = List.generate(20, (i) {
        return PhotoEntry(
          file: File('/fake/photo_$i.jpg'),
          date: now.subtract(Duration(days: i)),
          sizeBytes: 1024,
        );
      });

      final selections = <PhotoEntry>[];
      for (int i = 0; i < 15; i++) {
        final photo = strategy.nextPhoto(photos);
        if (photo != null) selections.add(photo);
      }

      // Check that photos don't repeat within a small window
      // With adaptive cooldown and weighted preference for new photos,
      // we expect at least 8 different photos in first 15 selections
      final uniquePhotos = selections.toSet().length;
      
      expect(uniquePhotos, greaterThanOrEqualTo(8),
          reason: 'Should show at least 8 different photos in first 15 selections');
    });

    test('should scale cooldown with 100 photos', () {
      final strategy = makeStrategy(samples: 50);
      final photos = List.generate(100, (i) {
        return PhotoEntry(
          file: File('/fake/photo_$i.jpg'),
          date: now.subtract(Duration(days: i)),
          sizeBytes: 1024,
        );
      });

      final selections = <PhotoEntry>[];
      for (int i = 0; i < 50; i++) {
        final photo = strategy.nextPhoto(photos);
        if (photo != null) selections.add(photo);
      }

      // With 100 photos and adaptive cooldown (~25-30), should see high diversity
      final uniquePhotos = selections.toSet().length;
      
      expect(uniquePhotos, greaterThanOrEqualTo(30),
          reason: 'With 100 photos, should show at least 30 different ones in 50 selections');

      // Check for any immediate repetitions
      int immediateRepeats = 0;
      for (int i = 1; i < selections.length; i++) {
        if (identical(selections[i], selections[i - 1])) {
          immediateRepeats++;
        }
      }
      expect(immediateRepeats, equals(0),
          reason: 'With 100 photos, should never repeat immediately');
    });

    test('should apply soft cooldown penalty to recently shown photos', () {
      final strategy = makeStrategy(draw: 0.08);
      final photos = List.generate(10, (i) {
        return PhotoEntry(
          file: File('/fake/photo_$i.jpg'),
          date: now,
          sizeBytes: 1024,
        );
      });

      // The first photo leaves hard cooldown after one other selection.
      expect(strategy.nextPhoto(photos), same(photos[0]));
      expect(strategy.nextPhoto(photos), same(photos[1]));

      // At history index 1 of 8 its share drops from 1/9 to about 4.6%.
      // The same 8% draw now skips it and the hard-excluded second photo.
      expect(strategy.nextPhoto(photos), same(photos[2]));
      expect(photos[0].weight, closeTo(20 * 0.3875, 1e-9));
      expect(photos[2].weight, 20);
    });

    test('should balance equal-age photos even with cooldown', () {
      final photos = List.generate(10, (i) {
        return PhotoEntry(
          file: File('/fake/photo_$i.jpg'),
          date: now, // All same age = same base weight
          sizeBytes: 1024,
        );
      });

      // Hold history fixed while probing each of the nine equal intervals.
      // Each photo must be selectable exactly once unless hard-excluded.
      for (final excluded in photos) {
        final eligible = photos.where((photo) => photo != excluded).toList();
        for (var i = 0; i < eligible.length; i++) {
          final strategy = makeStrategy(draw: (i + 0.5) / eligible.length);
          strategy.nextPhoto([excluded]);
          expect(strategy.nextPhoto(photos), same(eligible[i]));
        }
      }
    });
  });
}
