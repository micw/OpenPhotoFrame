import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/update_channel.dart';
import 'package:open_photo_frame/infrastructure/services/update_release.dart';

const _stable = '1.10.0';
const _dev = '1.10.0-dev-10000';
const _arm = 'arm64-v8a';
Map<String, dynamic> _apk(String version, [String abi = _arm]) {
  final name = 'OpenPhotoFrame-$version-$abi.apk';
  final tag = version.contains('-dev-') ? 'dev-latest' : 'v$version';
  return {
    'name': name,
    'browser_download_url':
        'https://github.com/micw/OpenPhotoFrame/releases/download/$tag/$name',
    'state': 'uploaded',
  };
}

UpdateInfo? _select({
  bool dev = false,
  String installed = '1.9.9',
  List<String> abis = const [_arm],
  Map<String, dynamic> overrides = const {},
}) => selectUpdate(
  release: {
    'tag_name': dev ? 'dev-latest' : 'v$_stable',
    'prerelease': dev,
    'draft': false,
    'body': dev ? 'Development\r\nVersion: $_dev\r\nCommit: abc' : null,
    'assets': [_apk(dev ? _dev : _stable)],
    ...overrides,
  },
  channel: dev ? UpdateChannel.development : UpdateChannel.stable,
  installedVersion: installed,
  abis: abis,
);

void main() {
  test('stable selects by device order, not file order', () {
    final preferred = _apk(_stable, 'armeabi-v7a');
    final result = _select(
      abis: ['x86', 'armeabi-v7a', _arm],
      overrides: {
        'assets': [_apk(_stable), _apk(_stable, 'x86'), preferred],
      },
    )!;
    expect(result.version, _stable);
    expect(result.channel, UpdateChannel.stable);
    expect(result.tag, 'v$_stable');
    expect(result.assetName, preferred['name']);
    expect(result.downloadUrl, preferred['browser_download_url']);
    expect(result.releaseNotes, isNull);
  });

  test(
    'compares numeric base then dev count, never reverting to same-base stable',
    () {
      expect(_select(installed: _stable), isNull);
      expect(_select(installed: _dev), isNull);
      expect(_select(installed: '1.9.9-dev-99999'), isNotNull);
      expect(_select(dev: true, installed: _stable), isNotNull);
      expect(_select(dev: true, installed: '$_stable-dev-9999'), isNotNull);
      expect(_select(dev: true, installed: _dev), isNull);
      expect(_select(dev: true, installed: '$_stable-dev-10001'), isNull);
      expect(_select(dev: true, installed: '1.10.1'), isNull);
      expect(() => _select(installed: '1.9.9-beta'), throwsFormatException);
    },
  );

  test(
    'dev uses only published version amid stale and partially staged sets',
    () {
      final result = _select(
        dev: true,
        abis: [_arm, 'x86_64'],
        overrides: {
          'assets': [
            _apk('$_stable-dev-9999'),
            _apk('$_stable-dev-10001'),
            _apk(_dev, 'debug'),
            _apk(_dev, 'x86_64'),
          ],
        },
      )!;
      expect(result.version, _dev);
      expect(result.channel, UpdateChannel.development);
      expect(result.tag, 'dev-latest');
      expect(result.releaseNotes, contains('Version: $_dev'));
      expect(result.assetName, 'OpenPhotoFrame-$_dev-x86_64.apk');
    },
  );

  test(
    'no arbitrary APK fallback when no supported current release ABI exists',
    () {
      final assets = [
        _apk('$_stable-dev-9999'),
        _apk(_dev, 'x86_64'),
        _apk(_dev, 'debug'),
        _apk(_dev, 'universal'),
        _apk(_dev, '$_arm-debug'),
      ];
      expect(
        () => _select(dev: true, overrides: {'assets': assets}),
        throwsA(isA<NoCompatibleApk>()),
      );
      expect(() => _select(abis: []), throwsA(isA<NoCompatibleApk>()));
      expect(_select(abis: [], installed: _stable), isNull);
    },
  );

  test('rejects unmarked, embedded, ambiguous and malformed dev versions', () {
    for (final body in [
      null,
      'Commit: abc',
      'Example Version: $_dev',
      'Version: $_dev\nVersion: $_dev',
      'Version: $_stable',
      'Version: $_stable-dev-123',
      'Version: $_dev extra',
    ]) {
      expect(
        () => _select(dev: true, overrides: {'body': body}),
        throwsFormatException,
        reason: '$body',
      );
    }
  });

  test('rejects invalid release shape, tags and publication flags', () {
    for (final overrides in <Map<String, dynamic>>[
      {'tag_name': _stable},
      {'tag_name': 'v$_dev'},
      {'tag_name': 'v1.10'},
      {'prerelease': true},
      {'draft': true},
      {'body': 42},
      {'assets': null},
      {
        'assets': [null],
      },
      {
        'assets': [_apk(_stable), _apk(_stable)],
      },
    ]) {
      expect(() => _select(overrides: overrides), throwsFormatException);
    }
    expect(
      () => _select(dev: true, overrides: {'prerelease': false}),
      throwsFormatException,
    );
    expect(
      () => _select(dev: true, overrides: {'tag_name': 'v$_stable'}),
      throwsFormatException,
    );
  });

  test('an incomplete listing is not a usable release download', () {
    for (final invalid in [
      {'browser_download_url': ''},
      {'state': 'starter'},
    ]) {
      expect(
        () => _select(
          overrides: {
            'assets': [_apk(_stable)..addAll(invalid)],
          },
        ),
        throwsFormatException,
      );
    }
  });
}
