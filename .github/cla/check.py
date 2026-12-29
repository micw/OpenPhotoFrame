"""Check GitHub metadata without executing PR code. Read-only unless --publish."""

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


def records():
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
        if user['type'] == 'User' and body == STATEMENT:
            accepted[user['id']] = (url, comment['updated_at'])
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
            'If you agree and have authority, post this line alone as a new PR comment:', '',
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


def check(number, write, evidence=None, affected=None):
    result = api('graphql', '-f', f'query={QUERY}', '-F', f'number={number}')
    pr = result['data']['repository']['pullRequest']
    if result.get('errors') or not pr:
        raise ValueError('Incomplete PR lookup')
    if pr['state'] != 'OPEN' or pr['baseRefName'] != 'master':
        return
    sha = pr['headRefOid']
    if write and affected is None:
        publish(sha, 'pending', f'Checking agreement for #{number}')
    try:
        required, unknown = contributors(pr)
        if affected is not None and affected not in required:
            return
        if hashlib.sha256((ROOT / 'CLA.md').read_bytes()).hexdigest() != DIGEST:
            raise ValueError('Unreviewed CLA version on master')
        if STATEMENT not in (ROOT / 'CONTRIBUTING.md').read_text(encoding='utf-8'):
            raise ValueError('Acceptance instructions do not match the check')
        accepted, prompts = evidence if evidence is not None else records()
        for uid in required.keys() & accepted.keys():
            print('CLA', VERSION, uid, *accepted[uid])
        missing = [login for uid, login in required.items() if uid not in accepted]
        if write:
            revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
            update_prompt(number, missing, unknown, prompts.get(number), revision)
        if missing or unknown:
            raise ValueError(f'#{number}: missing acceptance: {missing}; unknown author: {unknown}')
    except Exception:
        if write:
            publish(sha, 'failure', f'#{number}: check signatures, identities and workflow log')
        raise
    if write:
        publish(sha, 'success', f'#{number}: CLA records checked; verify provenance manually')
    print(f'#{number} {sha}: CLA records checked')


def on_comment(event, write):
    current = event['comment']
    before = event.get('changes', {}).get('body', {}).get('from', '')
    if STATEMENT not in ((current['body'] or '').strip(), before.strip()):
        return
    # Edits and deletions can also affect unrelated branches by this author.
    evidence = records()
    failed = []
    for pr in pages(f'repos/{REPO}/pulls?state=open&base=master&per_page=100'):
        try:
            check(pr['number'], write, evidence, current['user']['id'])
        except (ValueError, subprocess.SubprocessError) as error:
            print(error)
            failed.append(pr['number'])
    if failed:
        raise ValueError(f'CLA checks need review: {failed}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('number', type=int)
    parser.add_argument('--publish', action='store_true')
    parser.add_argument('--comment-event', type=Path)
    args = parser.parse_args()
    if args.comment_event:
        on_comment(json.loads(args.comment_event.read_text()), args.publish)
    else:
        check(args.number, args.publish)
