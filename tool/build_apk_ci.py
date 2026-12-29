"""Run Flutter's APK build with one delayed retry for Gradle repository outages."""

import re
import subprocess
import sys
import time


TRANSIENT_DOWNLOAD = re.compile(
    r"Could not (?:GET|HEAD) 'https?://[^']+'\. Received status code (?:429|500|502|503|504)\b"
)


def attempt(command):
    download_failure = False
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, errors='replace') as process:
        for line in process.stdout:
            print(line, end='', flush=True)
            # Flutter can retry internally. Only its final Gradle failure counts.
            if 'Retrying Gradle Build:' in line or '* What went wrong:' in line:
                download_failure = False
            elif TRANSIENT_DOWNLOAD.search(line):
                download_failure = True
        return process.wait(), download_failure


def build(args):
    command = ['flutter', 'build', 'apk', *args]
    status, transient = attempt(command)
    if status == 1 and transient:
        print('Gradle download failed; retrying once in 60 seconds.', flush=True)
        time.sleep(60)
        status, _ = attempt(command)
    return status


if __name__ == '__main__':
    sys.exit(build(sys.argv[1:]))
