final _userInfo = RegExp(r'(\w+://)[^/\s@]+@');
final _shareToken = RegExp(
  r'(/s/|/sharedalbum/#|/shared/album/|icloud\.com/photos/#?)[A-Za-z0-9_-]+',
);

/// Removes URL credentials and private share links' tokens from log text.
String redactSecrets(String text) => text
    .replaceAllMapped(_userInfo, (match) => '${match[1]}***@')
    .replaceAllMapped(_shareToken, (match) => '${match[1]}***');
