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
  });

  final String source;
  final String key;
  final int sizeBytes;
  final DateTime modifiedAt;
  final DateTime? remoteModifiedAt;
  final int? remoteSize;
  final String? etag;
}

abstract interface class PhotoCatalog {
  CatalogPhoto? find(String source, String key);
  DateTime? firstSeenAt(String source, String key);

  /// Record a complete local observation without changing the remote version.
  void observe(Iterable<CatalogPhoto> photos);

  /// Record a successfully synchronized file, including its remote version.
  void synced(CatalogPhoto photo);
  void remove(String source, String key);
  void close();
}
