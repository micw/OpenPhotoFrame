import 'package:collection/collection.dart';
import 'package:path/path.dart' as path;

import 'photo_entry.dart';
import 'playback_mode.dart';

/// A total order makes navigation independent of the repository's scan order.
class PhotoOrder {
  const PhotoOrder(this.by, {required this.descending});

  final PhotoSort by;
  final bool descending;

  int compare(PhotoEntry a, PhotoEntry b) {
    final left = a.file.path;
    final right = b.file.path;
    if (left == right) return 0;
    int natural(String x, String y) =>
        compareNatural(x.toLowerCase(), y.toLowerCase());

    var result = switch (by) {
      PhotoSort.folderAndName => natural(
        path.dirname(left),
        path.dirname(right),
      ),
      PhotoSort.fileName => 0,
      PhotoSort.fileType => natural(
        path.extension(left),
        path.extension(right),
      ),
      PhotoSort.modified => a.date.compareTo(b.date),
      PhotoSort.firstSeen => a.firstSeen.compareTo(b.firstSeen),
    };
    if (result == 0) {
      result = natural(path.basename(left), path.basename(right));
    }
    if (result == 0) result = natural(left, right);
    // Distinguish files differing only in case even on a case-sensitive disk.
    if (result == 0) result = left.compareTo(right);
    return descending ? -result : result;
  }

  /// Find the next neighbor in one pass without sorting or mutating the list.
  /// A deleted current photo still supplies the insertion point for its successor.
  PhotoEntry? adjacent(
    List<PhotoEntry> photos, {
    PhotoEntry? current,
    bool backwards = false,
    Set<String> failedPaths = const {},
  }) {
    int order(PhotoEntry a, PhotoEntry b) =>
        backwards ? compare(b, a) : compare(a, b);
    PhotoEntry? first;
    PhotoEntry? next;
    for (final photo in photos) {
      if (failedPaths.contains(photo.file.path)) continue;
      if (first == null || order(photo, first) < 0) first = photo;
      if (current != null &&
          order(photo, current) > 0 &&
          (next == null || order(photo, next) < 0)) {
        next = photo;
      }
    }
    return next ?? first;
  }
}
