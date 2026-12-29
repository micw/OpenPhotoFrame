"""Check GitHub metadata without executing PR code. Read-only unless --publish-head."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess

REPO = 'micw/OpenPhotoFrame'
OWNER_ID = 186753  # micw
VERSION = 'v1.1'
DIGEST = '26c0514cc0254ac5a9c57eb388bdb64892654b97a3ecd3123fd399c55732a23a'
STATEMENT = f'I have read and agree to the OpenPhotoFrame CLA {VERSION}.'
MARKER = '<!-- openphotoframe-cla -->'
ROOT = Path(__file__).resolve().parents[2]
QUERY = '''query($number: Int!) {
  repository(owner: "micw", name: "OpenPhotoFrame") {
    pullRequest(number: $number) {
      headRefOid baseRefName state
      author { ... on User { databaseId login } }
      commits(first: 100) {
        totalCount nodes { commit { authors(first: 20) {
          totalCount nodes { user { databaseId login } }
        } } }
      }
    }
  }
}'''


def api(*args):
    return json.loads(subprocess.check_output(['gh', 'api', *args], timeout=60))


def pages(endpoint):
    for page in api(endpoint, '--paginate', '--slurp'):
        yield from page


def complete(connection):
    if len(connection['nodes']) != connection['totalCount']:
        raise ValueError('Incomplete result; review manually or split this request')
    return connection['nodes']


def contributors(pr):
    people = [pr['author']]
    commits = complete(pr['commits'])
    if not commits:
        raise ValueError('No commits found')
    for node in commits:
        authors = complete(node['commit']['authors'])
        if not authors:
            raise ValueError('Missing commit author')
        people.extend(author['user'] for author in authors)
    required = {}
    unknown = False
    for person in people:
        if not person or not person.get('databaseId') or person['login'].endswith('[bot]'):
            unknown = True
        elif person['databaseId'] != OWNER_ID:
            required[person['databaseId']] = person['login']
    return required, unknown


COMMENT_QUERY = '''query($id: ID!) {
  node(id: $id) { ... on IssueComment {
    author { ... on User { databaseId } }
    url body createdAt lastEditedAt
  } }
}'''


def original_statement(comment):
    # The REST user remains the original author even after a moderator edit.
    result = api('graphql', '-f', f'query={COMMENT_QUERY}', '-f', f"id={comment['node_id']}")
    node = result['data']['node']
    if result.get('errors') or not node:
        raise ValueError('Unable to verify comment history')
    if (node['url'] != comment['html_url']
            or (node['author'] or {}).get('databaseId') != comment['user']['id']
            or node['body'].strip() != STATEMENT):
        raise ValueError('Inconsistent CLA comment metadata')
    return node['createdAt'] if node['lastEditedAt'] is None else None


def records(required):
    # Conversation comments on open and closed PRs are the public evidence.
    # Do not accept issue comments, quoted replies, reviews or bot messages.
    accepted, prompts = {}, {}
    prefix = f'https://github.com/{REPO}/pull/'
    for comment in pages(f'repos/{REPO}/issues/comments?per_page=100'):
        url = comment['html_url']
        user = comment['user']
        if not user or not url.startswith(prefix):
            continue
        body = (comment['body'] or '').strip()
        if user['type'] == 'User' and user['id'] in required and body == STATEMENT:
            created = original_statement(comment)
            if created:
                accepted[user['id']] = (comment, created)
        if (user['type'] == 'Bot' and user['login'] == 'github-actions[bot]'
                and body.startswith(MARKER)):
            number = int(url[len(prefix):].split('#')[0])
            prompts[number] = (comment['id'], body)
    return accepted, prompts


def update_prompt(number, missing, unknown, previous, revision):
    if not missing and not unknown and not previous:
        return
    lines = [MARKER, '### OpenPhotoFrame contributor agreement', '']
    if missing:
        names = ', '.join(f'`{login}`' for login in sorted(missing))
        lines.extend([
            f'Thanks for contributing! Awaiting acceptance from: {names}.', '',
            f'Please read the [CLA {VERSION}](https://github.com/{REPO}/blob/{revision}/CLA.md). '
            'You keep your copyright and allow the project owner to relicense your work, '
            'including under commercial and proprietary terms. The owner may adapt or use '
            'parts even if this PR is not merged.', '',
            '**Once per version** covers your contributions to all open and future PRs here. '
            'If you agree and have authority, post this line alone as a new, unedited PR comment:', '',
            f'```text\n{STATEMENT}\n```',
        ])
    if unknown:
        lines.extend(['', 'An author is unlinked or automated. Please review attribution '
                      'with the maintainer. Do not sign for anyone else.'])
    elif not missing:
        lines.append('All required comments found. Thank you!')
    body = '\n'.join(lines)
    if previous:
        if previous[1] != body:
            api(f'repos/{REPO}/issues/comments/{previous[0]}', '-X', 'PATCH', '-f', f'body={body}')
    else:
        api(f'repos/{REPO}/issues/{number}/comments', '-f', f'body={body}')


def publish(sha, state, description):
    api(f'repos/{REPO}/statuses/{sha}', '-f', 'context=cla/individual',
        '-f', f'state={state}', '-f', f'description={description}',
        '-f', f'target_url=https://github.com/{REPO}/blob/master/CONTRIBUTING.md')


def pull_request(number):
    result = api('graphql', '-f', f'query={QUERY}', '-F', f'number={number}')
    pr = result['data']['repository']['pullRequest']
    if result.get('errors') or not pr:
        raise ValueError('Incomplete PR lookup')
    return pr


def open_heads():
    return {pr['number']: pr['head']['sha'] for pr in
            pages(f'repos/{REPO}/pulls?state=open&base=master&per_page=100')}


def targets(event):
    # Queue identifiers only. Each writer reads current state inside the writer lock.
    if 'comment' in event:
        comment = event['comment']
        before = event.get('changes', {}).get('body', {}).get('from', '')
        if STATEMENT not in ((comment['body'] or '').strip(), before.strip()):
            return []
        heads = set()
        for number, sha in open_heads().items():
            try:
                required, _ = contributors(pull_request(number))
                if comment['user']['id'] not in required:
                    continue
            except (ValueError, KeyError, TypeError, subprocess.SubprocessError):
                pass  # If attribution is uncertain, queue a full check anyway.
            heads.add(sha)
        return sorted(heads)
    if 'pull_request' in event:
        # Also recheck any PR still using the old SHA after a push or closure.
        previous = event.get('before')
        current = event['pull_request']['head']['sha']
        return sorted({current, previous} & set(open_heads().values()))
    return [open_heads()[int(event['inputs']['number'])]]


def unique_request(sha):
    numbers = [n for n, head in open_heads().items() if head == sha]
    if len(numbers) != 1:
        raise ValueError(f'Expected exactly one open PR on {sha}, found {numbers}')
    return numbers[0]


def check(sha, write):
    if write:
        publish(sha, 'pending', 'Rechecking contributor agreement')
    try:
        number = unique_request(sha)
        pr = pull_request(number)
        if pr['state'] != 'OPEN' or pr['baseRefName'] != 'master' or pr['headRefOid'] != sha:
            raise ValueError('Pull request changed during lookup')
        required, unknown = contributors(pr)
        if hashlib.sha256((ROOT / 'CLA.md').read_bytes()).hexdigest() != DIGEST:
            raise ValueError('Unreviewed CLA version on master')
        if STATEMENT not in (ROOT / 'CONTRIBUTING.md').read_text(encoding='utf-8'):
            raise ValueError('Acceptance instructions do not match the check')
        accepted, prompts = records(required)
        missing = [login for uid, login in required.items() if uid not in accepted]
        if write:
            revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
            if unique_request(sha) != number:
                raise ValueError('Pull request changed before reminder')
            update_prompt(number, missing, unknown, prompts.get(number), revision)
        if unique_request(sha) != number:
            raise ValueError('Pull request changed before publication')
        if unknown or (missing and not write):
            raise ValueError(f'#{number}: missing acceptance: {missing}; unknown author: {unknown}')
        # Check even partial evidence again after the reminder update.
        for uid in required.keys() & accepted.keys():
            comment, created = accepted[uid]
            if original_statement(comment) != created:
                raise ValueError('Acceptance changed during check')
            print('CLA', VERSION, uid, comment['html_url'], created)
        if missing:
            # The check ran correctly; only the PR must remain blocked.
            publish(sha, 'failure', f'#{number}: waiting for CLA {VERSION} acceptance')
            print(f'#{number}: waiting for CLA acceptance from {missing}')
            return
    except Exception:
        if write:
            publish(sha, 'failure', 'Check CLA evidence, identities and shared heads in the log')
        raise
    if write:
        publish(sha, 'success', f'#{number}: CLA records checked; verify provenance manually')
    print(f'#{number} {sha}: CLA records checked')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('number', type=int, nargs='?')
    mode.add_argument('--targets', type=Path)
    mode.add_argument('--publish-head')
    args = parser.parse_args()
    if args.targets:
        print(json.dumps(targets(json.loads(args.targets.read_text()))))
    elif args.publish_head:
        check(args.publish_head, True)
    else:
        check(open_heads()[args.number], False)
