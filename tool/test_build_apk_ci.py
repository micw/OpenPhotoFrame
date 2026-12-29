import io
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

import build_apk_ci


RATE_LIMIT = "* What went wrong:\n> Could not GET 'https://repo.maven.apache.org/maven2/example.pom'. Received status code 429 from server: Too Many Requests\n"


class BuildTest(unittest.TestCase):
    def run_build(self, args, *responses):
        with patch('build_apk_ci.subprocess.Popen') as popen, patch('build_apk_ci.time.sleep') as sleep:
            process = popen.return_value.__enter__.return_value
            process.wait.side_effect = [status for status, _ in responses]
            output = io.StringIO()
            with redirect_stdout(output):
                def launch(*args, **kwargs):
                    process.stdout = io.StringIO(responses[popen.call_count - 1][1])
                    return popen.return_value
                popen.side_effect = launch
                result = build_apk_ci.build(args)
            self.assertEqual(popen.call_count, len(responses))
            for call in popen.call_args_list:
                self.assertEqual(call.args[0], ['flutter', 'build', 'apk', *args])
            if len(responses) == 1:
                sleep.assert_not_called()
            else:
                sleep.assert_called_once_with(60)
            for _, log in responses:
                self.assertIn(log, output.getvalue())
            return result

    def test_release_recovers_after_flutter_internal_retry(self):
        log = RATE_LIMIT + 'Retrying Gradle Build: #1, wait time: 100ms\n' + RATE_LIMIT
        self.assertEqual(self.run_build(['--release', '--split-per-abi'], (1, log), (0, 'OK')), 0)

    def test_debug_exhaustion_preserves_exit_code(self):
        unavailable = RATE_LIMIT.replace('GET', 'HEAD').replace('429', '503')
        self.assertEqual(self.run_build(['--debug'], (1, unavailable), (1, unavailable)), 1)

    def test_permanent_failure_in_any_gradle_section_prevents_retry(self):
        for error in ('Compilation failed', 'Signing failed'):
            permanent = f'* What went wrong:\n{error}\n'
            for log in (permanent + RATE_LIMIT, RATE_LIMIT + permanent):
                with self.subTest(log=log):
                    self.assertEqual(self.run_build(['--release'], (1, log)), 1)

    def test_no_retry_for_success_or_unrelated_failure(self):
        for status, log in [(0, RATE_LIMIT), (1, RATE_LIMIT.replace('429', '403')),
                            (1, 'Compilation failed'), (1, 'Signing failed'),
                            (1, RATE_LIMIT + 'Retrying Gradle Build: #1\nCompilation failed'),
                            (1, RATE_LIMIT + '* What went wrong:\nSigning failed')]:
            with self.subTest(log=log):
                self.assertEqual(self.run_build(['--debug'], (status, log)), status)


if __name__ == '__main__':
    unittest.main()
