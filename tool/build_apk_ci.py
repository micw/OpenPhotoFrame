"""Run Flutter's APK build with one delayed retry for Gradle repository outages."""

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
