"""Check only public GitHub metadata. No PR checkout. Read-only unless --publish."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess

REPO = 'micw/OpenPhotoFrame'
OWNER_ID = 186753  # micw; not an organization membership or author name
DIGEST = 'fc73cad3e4f9d32e5bca9780cd4465ebb6e39347318f6a2b655901d0c6a4c6ca'
STATEMENT = (f'I agree to the OpenPhotoFrame Individual CLA v1.0 (SHA-256: {DIGEST}) '
             'for my contributions to this pull request.')
QUERY = '''query($number: Int!) {
  repository(owner: "micw", name: "OpenPhotoFrame") {
    pullRequest(number: $number) {
      headRefOid baseRefName state
      author { ... on User { databaseId } }
      commits(first: 100) {
        totalCount nodes { commit { authors(first: 20) {
          totalCount nodes { user { databaseId login } }
        } } }
      }
      comments(first: 100) {
        totalCount nodes {
          author { ... on User { databaseId } }
          body url createdAt lastEditedAt
        }
      }
    }
  }
}'''


def api(*args):
    return json.loads(subprocess.check_output(['gh', 'api', *args], timeout=60))


def complete(connection):
    if len(connection['nodes']) != connection['totalCount']:
        raise ValueError('Incomplete result; review manually or split this request')
    return connection['nodes']


def account(actor):
    return (actor or {}).get('databaseId')


def evaluate(pr):
    required = {account(pr['author'])}
    commits = complete(pr['commits'])
    if not commits:
        raise ValueError('No commits found')
    for node in commits:
        authors = complete(node['commit']['authors'])
        if not authors:
            raise ValueError('Missing commit author')
        for author in authors:
            user = author['user']
            if user and user['login'].endswith('[bot]'):
                raise ValueError('Automated author: review provenance and authorship')
            required.add(account(user))
    if None in required:
        raise ValueError('Identity not linked to an individual GitHub account')
    required.discard(OWNER_ID)
    for comment in complete(pr['comments']):
        signer = account(comment['author'])
        if signer in required and comment['body'].strip() == STATEMENT:
            print('CLA v1.0:', signer, comment['url'],
                  comment['lastEditedAt'] or comment['createdAt'])
            required.remove(signer)
    if required:
        raise ValueError(f'Missing CLA acceptance for GitHub IDs {sorted(required)}')


def publish(sha, state, description):
    api(f'repos/{REPO}/statuses/{sha}', '-f', 'context=cla/individual',
        '-f', f'state={state}', '-f', f'description={description}',
        '-f', f'target_url=https://github.com/{REPO}/blob/master/CONTRIBUTING.md')


def check(number, write):
    request = api(f'repos/{REPO}/pulls/{number}')
    if request['state'] != 'open' or request['base']['ref'] != 'master':
        print('Not an open PR targeting master; skipped')
        return
    sha = request['head']['sha']
    if write:
        publish(sha, 'pending', f'Checking agreement for #{number}')
    try:
        root = Path(__file__).resolve().parents[2]
        if hashlib.sha256((root / 'CLA.md').read_bytes()).hexdigest() != DIGEST:
            raise ValueError('Unreviewed CLA version on master')
        if STATEMENT not in (root / 'CONTRIBUTING.md').read_text(encoding='utf-8'):
            raise ValueError('Acceptance instructions do not match the check')
        result = api('graphql', '-f', f'query={QUERY}', '-F', f'number={number}')
        pr = result['data']['repository']['pullRequest']
        if (result.get('errors') or pr['headRefOid'] != sha or
                pr['baseRefName'] != 'master' or pr['state'] != 'OPEN'):
            raise ValueError('Request changed or incomplete; recheck')
        evaluate(pr)
    except Exception:
        if write:
            publish(sha, 'failure', f'#{number}: check signatures, identities and workflow log')
        raise
    if write:
        publish(sha, 'success', f'#{number}: CLA records checked; verify provenance manually')
    print(f'#{number} {sha}: CLA records checked')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('number', type=int)
    parser.add_argument('--publish', action='store_true')
    args = parser.parse_args()
    check(args.number, args.publish)
