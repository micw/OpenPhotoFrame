import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/photo_entry.dart';
import 'package:open_photo_frame/domain/models/photo_order.dart';
import 'package:open_photo_frame/domain/models/playback_mode.dart';

PhotoEntry entry(String path, {int modified = 1, int added = 1}) => PhotoEntry(
  file: File(path),
  date: DateTime.utc(2020, 1, modified),
  sizeBytes: 1,
)..firstSeen = DateTime.utc(2025, 1, added);

void main() {
  final a = entry('album10/Bild2.JPG', modified: 3, added: 2);
  final b = entry('album2/Bild10.jpg', modified: 1, added: 4);
  final c = entry('album2/bild2.JPG', modified: 4, added: 1);
  final d = entry('album10/Bild1.png', modified: 2, added: 3);
  final library = List<PhotoEntry>.unmodifiable([a, b, c, d]);

  final expected = {
    PhotoSort.fileName: [d, c, a, b],
    PhotoSort.folderAndName: [c, b, d, a],
    PhotoSort.fileType: [c, a, b, d],
    PhotoSort.modified: [b, d, a, c],
    PhotoSort.firstSeen: [c, a, d, b],
  };
  for (final by in PhotoSort.values) {
    for (final descending in [false, true]) {
      test('$by descending=$descending navigates both ways and wraps', () {
        final order = PhotoOrder(by, descending: descending);
        final sequence = expected[by]!;
        final forward = descending ? sequence.reversed.toList() : sequence;
        expect(order.adjacent(library), forward.first);
        expect(order.adjacent(library, backwards: true), forward.last);
        for (var i = 0; i < forward.length; i++) {
          final current = forward[i];
          expect(
            order.adjacent(library, current: current),
            forward[(i + 1) % forward.length],
          );
          expect(
            order.adjacent(library, current: current, backwards: true),
            forward[(i - 1) % forward.length],
          );
        }
      });
    }
  }

  test('equal keys use a deterministic name and path tie-breaker', () {
    final left = entry('a/img2.jpg');
    final right = entry('a/Img2.jpg');
    final last = entry('b/img2.jpg');
    for (final by in PhotoSort.values) {
      final order = PhotoOrder(by, descending: false);
      expect([left, last, right]..sort(order.compare), [right, left, last]);
      expect([last, right, left]..sort(order.compare), [right, left, last]);
    }
  });

  test('natural order supports leading zeroes and numbers larger than int', () {
    final names = [
      'file10',
      'File2',
      'file02',
      'file111111111111111111111111111',
    ];
    final photos = names.map(entry).toList();
    photos.sort(
      const PhotoOrder(PhotoSort.fileName, descending: false).compare,
    );
    expect(photos.map((e) => e.file.path), [
      names[1],
      names[2],
      names[0],
      names[3],
    ]);
  });

  test('removed anchors and failed candidates work in both directions', () {
    const order = PhotoOrder(PhotoSort.firstSeen, descending: false);
    expect(order.adjacent([b, c, d], current: a), d);
    expect(order.adjacent([b, c, d], current: a, backwards: true), c);
    expect(order.adjacent(library, current: a, failedPaths: {d.file.path}), b);
    expect(
      order.adjacent(
        library,
        current: a,
        backwards: true,
        failedPaths: {c.file.path},
      ),
      b,
    );
    expect(order.adjacent([a], current: a), a);
    expect(order.adjacent([a], failedPaths: {a.file.path}), isNull);
    expect(order.adjacent([]), isNull);
  });
}
