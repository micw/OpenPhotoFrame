import '../../domain/models/update_channel.dart';

class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.tag,
    required this.assetName,
    required this.downloadUrl,
    required this.channel,
    this.releaseNotes,
  });

  final String version;
  final String tag;
  final String assetName;
  final String downloadUrl;
  final UpdateChannel channel;
  final String? releaseNotes;
}

class NoCompatibleApk implements Exception {
  const NoCompatibleApk();
}

const _releaseAbis = {'arm64-v8a', 'armeabi-v7a', 'x86_64'};
final _version = RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:-dev-(\d{4,}))?$');

List<int> _versionParts(String value) {
  final match = _version.firstMatch(value);
  if (match == null) throw const FormatException('Invalid version');
  // Dev builds follow their stable base; returning to stable requires a
  // newer base. This deliberately differs from SemVer prerelease ordering.
  return [
    for (var i = 1; i <= 3; i++) int.parse(match[i]!),
    if (match[4] != null) int.parse(match[4]!) else -1,
  ];
}

bool _isNewer(String version, String installedVersion) {
  final candidate = _versionParts(version);
  final current = _versionParts(installedVersion);
  for (var i = 0; i < candidate.length; i++) {
    if (candidate[i] != current[i]) return candidate[i] > current[i];
  }
  return false;
}

String _developmentVersion(String? body) {
  // During publication both the previous and staged APKs can be present.
  // Only the publisher's Version line identifies the committed set.
  const prefix = 'Version: ';
  final lines = (body ?? '')
      .split(RegExp(r'\r?\n'))
      .where((line) => line.startsWith('Version:'));
  if (lines.length != 1 || !lines.single.startsWith(prefix)) {
    throw const FormatException('Missing or ambiguous development version');
  }
  return lines.single.substring(prefix.length);
}

/// Returns null only when the release is not newer. A missing device ABI
/// ([NoCompatibleApk]) is distinct from invalid metadata ([FormatException]).
UpdateInfo? selectUpdate({
  required Map<String, dynamic> release,
  required UpdateChannel channel,
  required String installedVersion,
  required List<String> abis,
}) {
  final dev = channel == UpdateChannel.development;
  final tag = release['tag_name'];
  final body = release['body'];
  final assets = release['assets'];
  if (release['draft'] != false ||
      release['prerelease'] != dev ||
      tag is! String ||
      (dev ? tag != 'dev-latest' : !tag.startsWith('v')) ||
      (body != null && body is! String) ||
      assets is! List) {
    throw const FormatException('Invalid release metadata');
  }
  final version = dev ? _developmentVersion(body as String?) : tag.substring(1);
  if (version.contains('-dev-') != dev) {
    throw const FormatException('Version does not match release type');
  }
  if (!_isNewer(version, installedVersion)) return null;

  final byName = <String, Map<String, dynamic>>{};
  for (final asset in assets) {
    if (asset is! Map<String, dynamic> || asset['name'] is! String) {
      throw const FormatException('Invalid release asset');
    }
    final name = asset['name'] as String;
    if (byName.containsKey(name)) {
      throw const FormatException('Duplicate asset');
    }
    byName[name] = asset;
  }
  for (final abi in abis.where(_releaseAbis.contains)) {
    final name = 'OpenPhotoFrame-$version-$abi.apk';
    final asset = byName[name];
    if (asset == null) continue;
    final url = asset['browser_download_url'];
    if (url is! String || url.isEmpty || asset['state'] != 'uploaded') {
      throw const FormatException('Missing APK download');
    }
    return UpdateInfo(
      version: version,
      tag: tag,
      assetName: name,
      downloadUrl: url,
      releaseNotes: body as String?,
      channel: channel,
    );
  }
  throw const NoCompatibleApk();
}
