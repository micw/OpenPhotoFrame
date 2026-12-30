import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/photo_entry.dart';
import 'package:open_photo_frame/domain/models/shuffle_deck.dart';

PhotoEntry photo(String path) =>
    PhotoEntry(file: File(path), date: DateTime.utc(2000), sizeBytes: 1);

void main() {
  for (final size in [1, 2, 7, 880]) {
    test('$size photos appear once each across three rounds', () {
      final deck = ShuffleDeck(random: Random(106));
      final library = List.generate(size, (i) => photo('$i.jpg'));
      String? last;
      for (var round = 0; round < 3; round++) {
        final seen = <String>{};
        for (var i = 0; i < size; i++) {
          final next = deck.pick(library)!;
          if (size > 1) expect(next.file.path, isNot(last));
          expect(seen.add(next.file.path), isTrue);
          deck.shown(next);
          last = next.file.path;
        }
        expect(seen, hasLength(size));
      }
    });
  }

  test(
    'a rescan preserves progress, skips deletions and mixes in arrivals',
    () {
      final deck = ShuffleDeck(random: Random(42));
      final library = ['a/1', 'b/1', '2', '3'].map(photo).toList();
      final first = deck.pick(library)!;
      deck.shown(first);
      library.removeWhere((p) => p != first && p.file.path == '2');
      final updated = [
        for (final p in library.reversed) photo(p.file.path),
        photo('new'),
      ];
      final left = updated.where((p) => p.file.path != first.file.path).toSet();
      while (left.isNotEmpty) {
        final next = deck.pick(updated)!;
        expect(left.remove(next), isTrue);
        deck.shown(next);
      }
    },
  );

  test('a new photo can be the next draw before a new round starts', () {
    final a = photo('a'), b = photo('b'), c = photo('c');
    final deck = ShuffleDeck()
      ..shown(a)
      ..shown(b);
    expect(deck.pick([a, b, c]), c);
    expect(deck.pick([a, b, c]), c, reason: 'preloading is not a display');
    deck.shown(c);
    expect(deck.pick([a, b, c]), isNot(c));
  });

  test(
    'a failed rollover does not consume photos or discard the old round',
    () {
      final a = photo('a'), b = photo('b'), c = photo('c');
      final deck = ShuffleDeck()
        ..shown(a)
        ..shown(b);
      expect(deck.pick([a, b, c], failedPaths: {'c'}), a);
      expect(deck.pick([a, b, c]), c);
      expect(deck.pick([a, b], failedPaths: {'a', 'b'}), isNull);
      expect(deck.pick([]), isNull);
    },
  );
}
