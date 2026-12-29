import unittest
from unittest.mock import patch

import check


def user(uid):
    return {'databaseId': uid, 'login': f'user{uid}'}


def page(*items):
    return {'totalCount': len(items), 'nodes': list(items)}


def comment(uid, body=check.STATEMENT, location='pull/12', bot=False):
    return {'id': 42, 'node_id': 'comment42', 'user': {'id': uid, 'type': 'Bot' if bot else 'User',
            'login': 'github-actions[bot]' if bot else f'user{uid}'},
            'body': body, 'updated_at': '2026-01-01',
            'html_url': f'https://github.com/{check.REPO}/{location}#issuecomment-42'}


def request(submitter, authors):
    identities = page(*({'user': author} for author in authors))
    return {'author': user(submitter), 'state': 'OPEN', 'headRefOid': 'abc',
            'baseRefName': 'master', 'commits': page({'commit': {'authors': identities}})}


class EvidenceTest(unittest.TestCase):
    def test_owner_only(self):
        self.assertEqual(check.contributors(request(check.OWNER_ID, [user(check.OWNER_ID)])),
                         ({}, False))

    def test_owner_import_requires_contributor(self):
        self.assertEqual(check.contributors(request(check.OWNER_ID, [user(1)])),
                         ({1: 'user1'}, False))

    def test_submitter_and_coauthors_each_accept(self):
        pr = request(1, [user(2), user(3), user(2)])
        self.assertEqual(set(check.contributors(pr)[0]), {1, 2, 3})

    def test_unlinked_or_automated_author(self):
        for author in (None, {'login': 'test[bot]', 'databaseId': 2}):
            required, unknown = check.contributors(request(1, [author]))
            self.assertTrue(unknown)
            self.assertEqual(required, {1: 'user1'})

    def test_incomplete_response_never_passes(self):
        pr = request(1, [user(1)])
        pr['commits']['totalCount'] += 1
        with self.assertRaises(ValueError):
            check.contributors(pr)

    @patch('check.api')
    def test_only_exact_user_statement_in_pr_counts_across_pages(self, api):
        api.side_effect = [[[comment(1, '> ' + check.STATEMENT),
                            comment(2, check.STATEMENT.replace('v1.1', 'v1.0')),
                            comment(3, location='issues/9'), comment(4, bot=True)],
                           [comment(5), comment(6, check.MARKER),
                            comment(7, check.MARKER, bot=True)]],
                           self.history(5)]
        accepted, prompts = check.records(set(range(1, 8)))
        self.assertEqual(set(accepted), {5})
        self.assertEqual(prompts, {12: (42, check.MARKER)})

    @patch('check.api')
    def test_prompt_once_then_edit_to_confirm(self, api):
        check.update_prompt(12, ['user1'], False, None, 'abc')
        body = api.call_args.args[-1].removeprefix('body=')
        self.assertIn(check.STATEMENT, body)
        self.assertIn('/blob/abc/CLA.md', body)
        self.assertIn('commercial', body)
        check.update_prompt(12, ['user1'], False, (42, body), 'abc')
        api.assert_called_once()
        check.update_prompt(12, [], False, (42, body), 'abc')
        self.assertIn('PATCH', api.call_args.args)
        self.assertIn('Thank you', api.call_args.args[-1])

    @patch('check.api')
    def test_no_prompt_if_already_accepted(self, api):
        check.update_prompt(14, [], False, None, 'abc')
        api.assert_not_called()

    @staticmethod
    def history(uid):
        return {'data': {'node': {'lastEditedAt': None, 'createdAt': '2026-01-01',
                                   'author': user(uid), 'body': check.STATEMENT,
                                   'url': comment(uid)['html_url']}}}

    @patch('check.pages', return_value=[comment(9)])
    @patch('check.api')
    def test_only_unchanged_original_comment_counts(self, api, pages):
        api.return_value = self.history(9)
        api.return_value['data']['node']['lastEditedAt'] = '2026-01-01'
        self.assertEqual(check.records({9})[0], {})
        api.return_value = {'data': {'node': None}}
        with self.assertRaises(ValueError):
            check.records({9})

    @patch('check.pull_request')
    @patch('check.open_heads', return_value={11: 'abc', 12: 'def', 13: 'xyz'})
    def test_acceptance_changes_queue_all_and_only_affected_heads(self, heads, read):
        read.side_effect = lambda n: request(n, [user(9 if n != 13 else 10)])
        for event in ({'comment': comment(9), 'action': 'created'},
                      {'comment': comment(9), 'action': 'deleted'},
                      {'comment': comment(9, 'changed'),
                       'changes': {'body': {'from': check.STATEMENT}}}):
            self.assertEqual(check.targets(event), ['abc', 'def'])
        self.assertEqual(check.targets({'comment': comment(9, 'Great work!')}), [])

    @patch('check.open_heads', return_value={11: 'abc', 12: 'def'})
    def test_other_events_target_the_same_status_and_recheck_split_heads(self, heads):
        event = {'pull_request': {'head': {'sha': 'abc'}}}
        self.assertEqual(check.targets(event), ['abc'])
        self.assertEqual(check.targets({'inputs': {'number': '11'}}), ['abc'])
        self.assertEqual(check.targets(dict(event, before='def')), ['abc', 'def'])


class StatusTest(unittest.TestCase):
    def setUp(self):
        def mock(name, **kwargs):
            return self.enterContext(patch.object(check, name, **kwargs))
        self.publish = mock('publish')
        self.prompt = mock('update_prompt')
        self.heads = mock('open_heads', return_value={25: 'abc'})
        mock('pull_request', return_value=request(9, [user(9)]))
        self.original_records = check.records
        self.records = mock('records', return_value=({9: (comment(9), 'time')}, {}))
        self.original_statement = check.original_statement
        self.verify = mock('original_statement', return_value='time')
        root = mock('ROOT')
        root.__truediv__.return_value.read_bytes.return_value = b'approved'
        root.__truediv__.return_value.read_text.return_value = check.STATEMENT
        self.enterContext(patch.object(check, 'DIGEST', check.hashlib.sha256(b'approved').hexdigest()))
        self.enterContext(patch('check.subprocess.check_output', return_value='abc'))

    def states(self):
        return [call.args[1] for call in self.publish.call_args_list]

    def test_queued_runs_always_use_fresh_evidence(self):
        check.check('abc', True)
        self.records.return_value = ({8: ('url', 'time')}, {})
        # Both the deletion event and a delayed earlier event must see it missing.
        for _ in range(2):
            check.check('abc', True)
        self.assertEqual(self.states(), ['pending', 'success', 'pending', 'failure',
                                         'pending', 'failure'])
        self.assertEqual(self.prompt.call_args.args[1], ['user9'])

    def test_missing_consent_still_fails_read_only_cli(self):
        self.records.return_value = ({}, {})
        with self.assertRaisesRegex(ValueError, 'missing acceptance'):
            check.check('abc', False)
        self.publish.assert_not_called()
        self.prompt.assert_not_called()

    def test_unknown_author_is_not_just_missing_consent(self):
        self.records.return_value = ({}, {})
        with patch('check.pull_request', return_value=request(9, [None])):
            with self.assertRaisesRegex(ValueError, 'unknown author'):
                check.check('abc', True)
        self.assertEqual(self.states(), ['pending', 'failure'])

    def test_missing_consent_does_not_hide_write_failures(self):
        self.records.return_value = ({}, {})
        self.prompt.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            check.check('abc', True)
        self.prompt.side_effect = None
        self.publish.side_effect = [None, TimeoutError(), None]
        with self.assertRaises(TimeoutError):
            check.check('abc', True)
        self.assertNotIn('success', self.states())

    @patch('check.api')
    @patch('check.pages', return_value=[comment(9)])
    def test_conflicting_comment_metadata_fails_job(self, pages, api):
        self.records.side_effect = self.original_records
        self.verify.side_effect = self.original_statement
        for change in ({'author': user(8)}, {'body': 'withdrawn'},
                       {'url': 'https://example.org/other'}):
            with self.subTest(change=change):
                self.publish.reset_mock()
                api.return_value = EvidenceTest.history(9)
                api.return_value['data']['node'].update(change)
                with self.assertRaisesRegex(ValueError, 'Inconsistent'):
                    check.check('abc', True)
                self.assertEqual(self.states(), ['pending', 'failure'])

    def test_partial_acceptance_changed_during_reminder_fails_job(self):
        self.verify.return_value = None
        with patch('check.pull_request', return_value=request(9, [user(8)])):
            with self.assertRaisesRegex(ValueError, 'Acceptance changed'):
                check.check('abc', True)
        self.assertEqual(self.states(), ['pending', 'failure'])

    def test_acceptance_removed_during_reminder_update(self):
        def delete_comment(*args):
            self.verify.return_value = None
        self.prompt.side_effect = delete_comment
        with self.assertRaisesRegex(ValueError, 'Acceptance changed'):
            check.check('abc', True)
        self.verify.assert_called_once_with(comment(9))
        self.assertEqual(self.states(), ['pending', 'failure'])

    def test_old_head_cannot_update_reminder_after_push(self):
        self.heads.side_effect = [{25: 'abc'}, {25: 'new'}]
        self.records.return_value = ({}, {})
        with self.assertRaises(ValueError):
            check.check('abc', True)
        self.prompt.assert_not_called()
        self.assertEqual(self.states(), ['pending', 'failure'])

    def test_evidence_api_failure_invalidates_first(self):
        def fail(required):
            self.assertEqual(self.states(), ['pending'])
            raise TimeoutError()
        self.records.side_effect = fail
        with self.assertRaises(TimeoutError):
            check.check('abc', True)
        self.assertEqual(self.states(), ['pending', 'failure'])

    def test_shared_head_or_changed_membership_blocks(self):
        for snapshots in ([{25: 'abc', 26: 'abc'}],
                          [{25: 'abc'}, {25: 'abc', 26: 'abc'}],
                          [{25: 'abc'}, {26: 'abc'}],
                          [{25: 'abc'}, {25: 'abc'}, {25: 'abc', 26: 'abc'}]):
            self.publish.reset_mock()
            self.heads.side_effect = snapshots
            with self.assertRaises(ValueError):
                check.check('abc', True)
            self.assertEqual(self.states(), ['pending', 'failure'])

    def test_unreviewed_document_fails_closed(self):
        with patch.object(check, 'DIGEST', 'outdated'), self.assertRaises(ValueError):
            check.check('abc', True)
        self.assertEqual(self.states(), ['pending', 'failure'])


if __name__ == '__main__':
    unittest.main()
