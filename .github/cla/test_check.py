import unittest
from unittest.mock import patch

import check


def user(uid):
    return {'databaseId': uid, 'login': f'user{uid}'}


def page(*items):
    return {'totalCount': len(items), 'nodes': list(items)}


def comment(uid, body=check.STATEMENT):
    return {'author': user(uid), 'body': body, 'url': 'https://example.org/comment',
            'createdAt': '2026-01-01', 'lastEditedAt': None}


def request(submitter, authors, *comments):
    identities = page(*({'user': author} for author in authors))
    return {'author': user(submitter), 'comments': page(*comments),
            'commits': page({'commit': {'authors': identities}})}


class EvidenceTest(unittest.TestCase):
    def test_owner_only(self):
        check.evaluate(request(check.OWNER_ID, [user(check.OWNER_ID)]))

    def test_owner_import_requires_contributor(self):
        with self.assertRaises(ValueError):
            check.evaluate(request(check.OWNER_ID, [user(1)]))

    def test_submitter_and_coauthors_each_accept(self):
        pr = request(1, [user(2), user(3)], comment(1), comment(2))
        with self.assertRaises(ValueError):
            check.evaluate(pr)
        pr['comments'] = page(comment(1), comment(2), comment(3))
        check.evaluate(pr)

    def test_wrong_signer_or_text_does_not_count(self):
        for evidence in (comment(2), comment(1, '> ' + check.STATEMENT),
                         comment(1, check.STATEMENT.replace(check.DIGEST, 'old'))):
            with self.assertRaises(ValueError):
                check.evaluate(request(1, [user(1)], evidence))

    def test_unlinked_or_automated_author(self):
        for author in (None, {'login': 'test[bot]', 'databaseId': 2}):
            with self.assertRaises(ValueError):
                check.evaluate(request(1, [author], comment(1), comment(2)))

    def test_incomplete_response_never_passes(self):
        for field in ('comments', 'commits'):
            pr = request(1, [user(1)], comment(1))
            pr[field]['totalCount'] += 1
            with self.assertRaises(ValueError):
                check.evaluate(pr)

    @patch('check.publish')
    @patch('check.api', return_value={'state': 'open', 'base': {'ref': 'master'},
                                     'head': {'sha': 'abc'}})
    def test_unreviewed_document_fails_closed(self, api, publish):
        with patch.object(check, 'DIGEST', 'outdated'), self.assertRaises(ValueError):
            check.check(1, True)
        self.assertEqual([c.args[:2] for c in publish.call_args_list],
                         [('abc', 'pending'), ('abc', 'failure')])


if __name__ == '__main__':
    unittest.main()
