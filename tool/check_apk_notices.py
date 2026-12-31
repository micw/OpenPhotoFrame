"""Verify the offline license entries in every Android release split."""

import gzip
from pathlib import Path
import sys
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
SEPARATOR = b'\n' + b'-' * 80 + b'\n'  # Flutter LicenseCollector / ServicesBinding
NOTICES = {
    'RougeScript-OFL.txt': ('Rouge Script', 'Typesenses', 'SIL OPEN FONT LICENSE'),
    'Android-NOTICES.txt': ('Android libraries', 'Glide', 'Xcellent Creations',
                            'Protocol Buffers', 'Apache License'),
    'Source-Access.txt': ('MPL source access', 'pub.dev/api/archives/dbus-0.7.11.tar.gz',
                          'https://www.mozilla.org/MPL/2.0/'),
}


def verify(apk):
    with ZipFile(apk) as archive:
        data = gzip.decompress(archive.read('assets/flutter_assets/NOTICES.Z'))
    entries = data.split(SEPARATOR)
    for filename, (title, *markers) in NOTICES.items():
        expected = (ROOT / 'docs/licenses' / filename).read_bytes()
        if not expected.startswith((title + '\n\n').encode()) or any(
                marker.encode() not in expected for marker in markers):
            raise SystemExit(f'Invalid or incomplete source notice: {filename}')
        if expected not in entries:
            raise SystemExit(f'{apk}: missing or altered Flutter license entry: {title}')
    print(f'{apk.name}: all supplemental notices found')


if __name__ == '__main__':
    directory = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / 'build/app/outputs/flutter-apk'
    for abi in ('arm64-v8a', 'armeabi-v7a', 'x86_64'):
        verify(directory / f'app-{abi}-release.apk')
