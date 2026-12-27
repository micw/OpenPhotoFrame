enum ICloudAlbumBackend { sharedStreams, cloudKit }

/// A single public iCloud album link.
///
/// Accepts legacy `/sharedalbum/#TOKEN` and `/photos/TOKEN` links on
/// `www.icloud.com`, and `/shared/album/TOKEN` on `photos.icloud.com`.
///
/// [url] may include an inline comment separated by whitespace + `#`, e.g.:
///   https://www.icloud.com/photos/TOKEN  # Family holiday
/// The comment is stripped before URL parsing but preserved in storage and UI.
class IcloudAlbumLink {
  final String url;

  final bool enabled;

  const IcloudAlbumLink(this.url, {this.enabled = true});

  // Preserve the switch state in the on-device multi-line settings editor.
  factory IcloudAlbumLink.fromLine(String line) => line.startsWith('! ')
      ? IcloudAlbumLink(line.substring(2).trim(), enabled: false)
      : IcloudAlbumLink(line);

  String get line => '${enabled ? '' : '! '}${url.trim()}';

  Map<String, dynamic> toRow() => {
    'url': _cleanUrl,
    'description': _comment.firstMatch(url)?.group(1)?.trim() ?? '',
    'enabled': enabled,
  };

  // Strips trailing " # comment" while preserving "#TOKEN" fragments.
  // A comment `#` is always preceded by whitespace; a URL fragment `#` is not.
  static final _comment = RegExp(r'\s+#(.*)$');
  String get _cleanUrl => url.replaceFirst(_comment, '').trim();

  static final _tokenPattern = RegExp(r'^[A-Za-z0-9_-]+$');

  ({ICloudAlbumBackend backend, String token})? get target {
    final uri = Uri.tryParse(_cleanUrl);
    if (uri == null || uri.userInfo.isNotEmpty) return null;
    final segments = uri.pathSegments.toList();
    if (segments.isNotEmpty && segments.last.isEmpty) segments.removeLast();

    final (backend, token) = switch ((uri.host, segments)) {
      ('photos.icloud.com', ['shared', 'album', final token])
          when uri.scheme == 'https' && uri.port == 443 =>
        (ICloudAlbumBackend.cloudKit, token),
      ('www.icloud.com' || 'icloud.com', ['sharedalbum' || 'photos'])
          when _isWebUrl(uri) =>
        (ICloudAlbumBackend.sharedStreams, uri.fragment),
      ('www.icloud.com' || 'icloud.com', ['photos', final token])
          when _isWebUrl(uri) =>
        (
          ICloudAlbumBackend.sharedStreams,
          uri.fragment.isNotEmpty ? uri.fragment : token,
        ),
      _ => (null, ''),
    };
    if (backend == null || !_tokenPattern.hasMatch(token)) return null;
    return (backend: backend, token: token);
  }

  static bool _isWebUrl(Uri uri) =>
      (uri.scheme == 'https' && uri.port == 443) ||
      (uri.scheme == 'http' && uri.port == 80);

  String get token => target?.token ?? '';
  bool get isValid => target != null;
}

/// Configuration for the iCloud shared-album source.
///
/// Supports multiple shared albums: users enter one link per line.
/// Stored on disk either as the legacy single-`album_url` map (which is still
/// read and written for a single album, for backward compatibility) or as a
/// `album_urls` list. Configurations with disabled albums use `albums` rows.
class ICloudAlbumSourceConfig {
  /// All configured album links (empty entries already filtered out).
  final List<IcloudAlbumLink> albums;

  const ICloudAlbumSourceConfig({List<IcloudAlbumLink>? albums})
    : albums = albums ?? const <IcloudAlbumLink>[];

  /// Parses multi-line text (one album link per line) into links.
  /// Lines starting with `#` are treated as full-line comments and skipped.
  /// Inline comments (` # note`) are preserved in the stored URL and stripped
  /// only when the URL is actually parsed.
  static List<IcloudAlbumLink> parseLinks(String text) {
    return text
        .split(RegExp(r'\r?\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && !s.startsWith('#'))
        .map(IcloudAlbumLink.fromLine)
        .toList();
  }

  /// Convenience constructor from raw multi-line link text.
  factory ICloudAlbumSourceConfig.fromLinkText(String text) {
    return ICloudAlbumSourceConfig(albums: parseLinks(text));
  }

  /// The primary album URL (first entry, or empty). Only used to keep the
  /// legacy single-URL on-disk format stable; new code should use [albums].
  String get albumUrl => albums.isEmpty ? '' : albums.first.url.trim();

  /// All album links, one per line (for UI text fields).
  String get linksText => albums.map((a) => a.line).join('\n');

  String get token {
    final first = albums.where((a) => a.token.isNotEmpty).toList();
    return first.isEmpty ? '' : first.first.token;
  }

  /// True if [albums] is non-empty and every link is a valid icloud.com
  /// shared-album URL. This is the same strict check the config had before
  /// multi-album support; it must be true before the source is activated
  /// (e.g. by [ICloudAlbumSyncService]) — a non-empty list of garbage
  /// links is NOT valid.
  bool get isValid =>
      enabledAlbums.isNotEmpty && enabledAlbums.every((a) => a.isValid);

  Iterable<IcloudAlbumLink> get enabledAlbums => albums.where((a) => a.enabled);

  /// Non-empty links that are not valid icloud.com shared-album URLs.
  List<String> get invalidLinks =>
      enabledAlbums.where((a) => !a.isValid).map((a) => a.url.trim()).toList();

  factory ICloudAlbumSourceConfig.fromMap(Map<String, dynamic> config) {
    final rows = config['albums'];
    if (rows is List) {
      final albums = <IcloudAlbumLink>[];
      for (final row in rows.whereType<Map>()) {
        final url = row['url'];
        if (url is! String || url.trim().isEmpty) continue;
        final description = (row['description'] as String? ?? '').trim();
        albums.add(
          IcloudAlbumLink(
            description.isEmpty ? url.trim() : '${url.trim()} # $description',
            enabled: row['enabled'] != false,
          ),
        );
      }
      return ICloudAlbumSourceConfig(albums: albums);
    }
    final links = <String>[];

    // New format: list of URLs.
    final urls = config['album_urls'];
    if (urls is List) {
      for (final u in urls) {
        links.add(u.toString().trim());
      }
    }

    // Legacy (and current single-album) format: single URL string.
    final single = config['album_url'];
    if (single is String) {
      final trimmed = single.trim();
      if (trimmed.isNotEmpty) links.add(trimmed);
    } else if (single is List) {
      // Be defensive about a list stored under the old key.
      for (final u in single) {
        links.add(u.toString().trim());
      }
    }

    // Deduplicate, preserving order.
    final seen = <String>{};
    final cleaned = <String>[];
    for (final link in links) {
      if (link.isNotEmpty && !link.startsWith('#') && seen.add(link)) {
        cleaned.add(link);
      }
    }

    return ICloudAlbumSourceConfig(
      albums: cleaned.map(IcloudAlbumLink.new).toList(),
    );
  }

  Map<String, dynamic> toMap() {
    if (albums.any((a) => !a.enabled)) {
      return {'albums': albums.map((a) => a.toRow()).toList()};
    }
    final urls = albums.map((a) => a.url.trim()).toList();
    if (urls.length <= 1) {
      // Keep the legacy format on disk for a single album so existing
      // consumers and older code keep working.
      return {'album_url': urls.isEmpty ? '' : urls.first};
    }
    return {'album_urls': urls};
  }
}
