import unittest
from unittest.mock import patch

import check


def user(uid):
    return {'databaseId': uid, 'login': f'user{uid}'}


def page(*items):
    return {'totalCount': len(items), 'nodes': list(items)}


def comment(uid, body=check.STATEMENT, location='pull/12', bot=False):
    return {'id': 42, 'user': {'id': uid, 'type': 'Bot' if bot else 'User',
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
        api.return_value = [[comment(1, '> ' + check.STATEMENT),
                            comment(2, check.STATEMENT.replace('v1.1', 'v1.0')),
                            comment(3, location='issues/9'), comment(4, bot=True)],
                           [comment(5), comment(6, check.MARKER),
                            comment(7, check.MARKER, bot=True)]]
        accepted, prompts = check.records()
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

    @patch('check.check')
    @patch('check.records', return_value=({}, {}))
    @patch('check.pages', return_value=[{'number': 11}, {'number': 12}])
    def test_deleted_or_edited_acceptance_rechecks_other_requests(self, pages, records, run):
        for event in ({'comment': comment(9), 'action': 'deleted'},
                      {'comment': comment(9, 'changed'),
                       'changes': {'body': {'from': check.STATEMENT}}}):
            run.reset_mock()
            check.on_comment(event, True)
            self.assertEqual([c.args for c in run.call_args_list],
                             [(11, True, ({}, {}), 9), (12, True, ({}, {}), 9)])

    @patch('check.records')
    def test_skip_discussion(self, records):
        check.on_comment({'comment': comment(9, 'Great work!')}, True)
        records.assert_not_called()

    @patch('check.update_prompt')
    @patch('check.publish')
    @patch('check.api')
    def test_reuse_across_requests_but_not_across_accounts(self, api, publish, prompt):
        api.return_value = {'data': {'repository': {'pullRequest': request(9, [user(9)])}}}
        with patch('check.pages', return_value=[comment(9, location='pull/12')]):
            evidence = check.records()
        with patch.object(check, 'ROOT') as root, patch('check.subprocess.check_output', return_value='abc'):
            root.__truediv__.return_value.read_bytes.return_value = b'approved'
            root.__truediv__.return_value.read_text.return_value = check.STATEMENT
            with patch.object(check, 'DIGEST', check.hashlib.sha256(b'approved').hexdigest()):
                check.check(25, True, evidence)
                self.assertEqual(publish.call_args.args[1], 'success')
                self.assertEqual(prompt.call_args.args[1], [])
                with self.assertRaises(ValueError):
                    check.check(25, True, ({8: ('url', 'time')}, {}))
                self.assertEqual(publish.call_args.args[1], 'failure')
                self.assertEqual(prompt.call_args.args[1], ['user9'])

    @patch('check.publish')
    @patch('check.api')
    def test_unreviewed_document_fails_closed(self, api, publish):
        api.return_value = {'data': {'repository': {'pullRequest': request(1, [user(1)])}}}
        with patch.object(check, 'DIGEST', 'outdated'), self.assertRaises(ValueError):
            check.check(1, True)
        self.assertEqual([c.args[:2] for c in publish.call_args_list],
                         [('abc', 'pending'), ('abc', 'failure')])


if __name__ == '__main__':
    unittest.main()
