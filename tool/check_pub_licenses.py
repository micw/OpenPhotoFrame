"""Read-only inventory and license drift check. See docs/licenses/pub.md."""

import argparse
import hashlib
import os
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
EXTRAS = {
    'archive': ['LICENSE-other.md'],
    'image': ['LICENSE-other.md'],
    'characters': ['third_party/Unicode_Consortium/UNICODE_LICENSE.txt',
                   'third_party/Wikipedia/License CC BY-SA 3.0.txt'],
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('sdk', type=Path, help='initialized Flutter 3.47.7 directory')
    sdk = parser.parse_args().sdk
    cache = Path(os.environ.get('PUB_CACHE', Path.home() / '.pub-cache'))
    lock = (ROOT / 'pubspec.lock').read_bytes()
    packages = yaml.safe_load(lock)['packages']
    report = (ROOT / 'docs/licenses/pub.md').read_text(encoding='utf-8')
    rows = {}
    for line in report.splitlines():
        if line.startswith('| `'):
            name, version, kind, source, license_name = line.strip('|').split(' | ')
            name = name.strip(' `')
            if name in rows or not license_name.strip():
                raise SystemExit(f'Duplicate or incomplete row: {name}')
            rows[name] = version, kind, source
    if rows.keys() != packages.keys():
        raise SystemExit(f'Package mismatch: {rows.keys() ^ packages.keys()}')

    digest = hashlib.sha256()
    for name, pkg in sorted(packages.items()):
        version = pkg['version']
        if pkg['source'] == 'hosted':
            key = f'{name}-{version}'
            directory = cache / 'hosted/pub.dev' / key
            record = cache / 'hosted-hashes/pub.dev' / f'{key}.sha256'
            expected = dict(name=name, url='https://pub.dev', sha256=record.read_text().strip())
            if pkg['description'] != expected:
                raise SystemExit(f'Unexpected host, name or archive hash: {key}')
            source = f'[pub.dev](https://pub.dev/packages/{name}/versions/{version}/license)'
        elif pkg['source'] == 'sdk' and pkg['description'] == 'flutter':
            source = 'Flutter SDK'
            directory = sdk / 'packages' / name
            if name == 'sky_engine':
                directory = sdk / 'bin/cache/pkg/sky_engine'
            elif not (directory / 'LICENSE').exists():
                directory = sdk  # Framework packages inherit the repository license.
        else:
            raise SystemExit(f'Unreviewed source for {name}')
        if rows[name] != (version, pkg['dependency'], source):
            raise SystemExit(f'Version, role or source mismatch: {name}')
        for path in ['LICENSE', *EXTRAS.get(name, [])]:
            checksum = hashlib.sha256((directory / path).read_bytes()).hexdigest()
            digest.update(f'{name}/{path} {checksum}\n'.encode())

    for label, value in [('Lock', hashlib.sha256(lock).hexdigest()),
                         ('Licenses', digest.hexdigest())]:
        if f'{label} SHA-256: `{value}`' not in report:
            raise SystemExit(f'Review required. Current {label} SHA-256: {value}')
    print(f'{len(rows)} package rows and reviewed license file digests match.')


if __name__ == '__main__':
    main()
