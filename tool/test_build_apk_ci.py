import io
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

import build_apk_ci


RATE_LIMIT = "* What went wrong:\n> Could not GET 'https://repo.maven.apache.org/maven2/example.pom'. Received status code 429 from server: Too Many Requests\n"


class VersionTest(unittest.TestCase):
    @patch('build_apk_ci.Path.read_text', return_value='version: 1.12.1+17\n')
    @patch('build_apk_ci.subprocess.check_output')
    def test_build_identity(self, git, _read):
        self.assertEqual(build_apk_ci.apk_version('refs/tags/v1.12.1'), '1.12.1')
        git.assert_not_called()
        git.return_value = '115\n'
        self.assertEqual(build_apk_ci.apk_version('refs/heads/master'), '1.12.1-dev-0115')
        git.assert_called_once_with(['git', 'rev-list', '--count', 'HEAD'], text=True)
        self.assertEqual(build_apk_ci.apk_version('refs/tags/manual'), '1.12.1-dev-0115')
        git.return_value = '10001\n'
        self.assertEqual(build_apk_ci.apk_version('refs/heads/master'), '1.12.1-dev-10001')

    @patch('build_apk_ci.attempt', return_value=(0, False))
    def test_only_master_overrides_flutter_build_name(self, attempt):
        for args in (['--release', '--split-per-abi'], ['--debug']):
            with patch.dict('os.environ', GITHUB_REF='refs/heads/master', APK_VERSION='1.12.1-dev-0115'):
                build_apk_ci.build(args)
                attempt.assert_called_with(['flutter', 'build', 'apk', *args, '--build-name=1.12.1-dev-0115'])
        for ref in ('refs/tags/v1.12.1', 'refs/tags/manual', 'refs/heads/topic'):
            with patch.dict('os.environ', GITHUB_REF=ref):
                build_apk_ci.build(['--release', '--split-per-abi'])
                attempt.assert_called_with(['flutter', 'build', 'apk', '--release', '--split-per-abi'])


@patch.dict('os.environ', GITHUB_REF='')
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
