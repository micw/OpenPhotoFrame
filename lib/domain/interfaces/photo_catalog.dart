/// Metadata only. File ownership and existence never follow from a catalog row.
class CatalogPhoto {
  const CatalogPhoto({
    required this.source,
    required this.key,
    required this.sizeBytes,
    required this.modifiedAt,
    this.remoteModifiedAt,
    this.remoteSize,
    this.etag,
    this.syncedSize,
    this.syncedModifiedAt,
  });

  final String source;
  final String key;
  final int sizeBytes;
  final DateTime modifiedAt;
  final DateTime? remoteModifiedAt;
  final int? remoteSize;
  final String? etag;

  /// Local file stats at the last successful sync, unaffected by rescans.
  final int? syncedSize;
  final DateTime? syncedModifiedAt;
}

abstract interface class PhotoCatalog {
  CatalogPhoto? find(String source, String key);
  DateTime? firstSeenAt(String source, String key);

  /// One relative path or MediaStore ID per source, never a playback history.
  String? lastSortedKey(String source);
  void saveLastSortedKey(String source, String key);

  /// Bulk lookup by relative path or MediaStore ID for a playback snapshot.
  Map<String, DateTime> firstSeenForSource(String source);

  /// Record individual discoveries without initializing a collection.
  void observe(Iterable<CatalogPhoto> photos);

  /// Record a complete local snapshot. Initial files use their modification
  /// dates. Track listed but unreadable entries until they can be opened.
  /// An empty WebDAV cache waits for the first complete remote listing.
  void observeCollection(
    String source,
    Iterable<CatalogPhoto> photos, {
    required bool webDav,
    Set<String> unavailable = const {},
  });

  /// Pass each complete listing before publishing any downloads. The first
  /// defines the archive; later listings only retire missing pending keys.
  void beginWebDavImport(String source, Iterable<String> keys);

  /// Record a successfully synchronized file, including its remote version.
  void synced(CatalogPhoto photo);
  void remove(String source, String key);
  void close();
}
