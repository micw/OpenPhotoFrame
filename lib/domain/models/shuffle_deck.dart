import 'dart:math';

import 'photo_entry.dart';

/// A lazy shuffle: drawing uniformly from the remaining paths is equivalent
/// to shuffling up front, but new arrivals join the unfinished round naturally.
class ShuffleDeck {
  ShuffleDeck({Random? random}) : _random = random ?? Random();

  final Random _random;
  final _shown = <String>{};
  String? _last;

  void reset() {
    _shown.clear();
    _last = null;
  }

  /// Use the full snapshot, not the filtered list left after a decode error.
  /// A refresh may replace every PhotoEntry while retaining the same paths.
  PhotoEntry? pick(
    List<PhotoEntry> photos, {
    String? currentPath,
    Set<String> failedPaths = const {},
  }) {
    if (photos.isEmpty) return null;
    final available = {for (final photo in photos) photo.file.path: photo};
    _shown.removeWhere((path) => !available.containsKey(path));
    for (final path in failedPaths) {
      available.remove(path);
    }
    if (available.isEmpty) return null;
    if (available.length > 1) available.remove(currentPath ?? _last);
    final remaining = available.values
        .where((photo) => !_shown.contains(photo.file.path))
        .toList(growable: false);
    if (remaining.isNotEmpty) {
      return remaining[_random.nextInt(remaining.length)];
    }
    // Do not clear the old round until the first new frame actually loads.
    return available.values.elementAt(_random.nextInt(available.length));
  }

  /// Only a successful, still-current preload consumes a slot. Picking a path
  /// already in the set means no unshown, usable alternative remained.
  void shown(PhotoEntry photo, {bool newDraw = true}) {
    final path = photo.file.path;
    // Replaying history changes the visible photo but not round membership.
    _last = path;
    if (!newDraw) return;
    if (_shown.contains(path)) _shown.clear();
    _shown.add(path);
  }
}
