"""Run Flutter's APK build with one delayed retry for Gradle repository outages."""

import os
from pathlib import Path
import re
import subprocess
import sys
import time


TRANSIENT_DOWNLOAD = re.compile(
    r"Could not (?:GET|HEAD) 'https?://[^']+'\. Received status code (?:429|500|502|503|504)\b"
)


def attempt(command):
    transient_sections = []
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, errors='replace') as process:
        for line in process.stdout:
            print(line, end='', flush=True)
            # A single Gradle attempt can report several independent failures.
            if 'Retrying Gradle Build:' in line:
                transient_sections.clear()
            elif '* What went wrong:' in line:
                transient_sections.append(False)
            elif transient_sections and TRANSIENT_DOWNLOAD.search(line):
                transient_sections[-1] = True
        return process.wait(), bool(transient_sections) and all(transient_sections)


def apk_version(ref):
    pubspec = Path('pubspec.yaml').read_text(encoding='utf-8')
    match = re.search(r'^version:[ \t]+(\d+\.\d+\.\d+)(?:\+\d+)?[ \t]*$', pubspec, re.M)
    if not match:
        raise ValueError('Expected version: X.Y.Z[+N] in pubspec.yaml')
    version = match[1]
    # Preserve the existing filename convention for manually dispatched non-v tags.
    if not ref.startswith('refs/tags/v'):
        count = subprocess.check_output(['git', 'rev-list', '--count', 'HEAD'], text=True)
        version += f'-dev-{int(count):04d}'
    return version


def build(args):
    command = ['flutter', 'build', 'apk', *args]
    if os.environ.get('GITHUB_REF') == 'refs/heads/master':
        command.append('--build-name=' + os.environ['APK_VERSION'])
    status, transient = attempt(command)
    if status == 1 and transient:
        print('Gradle download failed; retrying once in 60 seconds.', flush=True)
        time.sleep(60)
        status, _ = attempt(command)
    return status


if __name__ == '__main__':
    if sys.argv[1:] == ['--print-version']:
        print(apk_version(os.environ['GITHUB_REF']))
    else:
        sys.exit(build(sys.argv[1:]))
