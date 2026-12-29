# Maintainer checklist: individual CLA

## Rollout

1. Merge the reviewed [agreement](../../CLA.md) and [instructions](../../CONTRIBUTING.md) first. Check that the digest in `check.py` matches `git show origin/master:CLA.md | sha256sum`. The digest is internal; contributors only copy the versioned statement. Never reuse a published version for changed terms. Bump the version in the statement, update both documents, the digest and tests together, and recheck all open requests. An updated digest alone cannot distinguish prior signatures.
2. Merge the [workflow](../workflows/cla.yml). From Actions → Contributor agreement → Run workflow, choose `master` and an open PR number. Verify the **commit status** `cla/individual` on its current head, including a fork PR. Test both a missing statement and acceptance by the actual contributor. **A published run can post a public request for acceptance.** It edits the bot's existing reminder when evidence changes. A new request with no outstanding signers and no identity issues gets no message. The status details link to the signing instructions.
3. After the status has been published, require `cla/individual` from GitHub Actions in the ruleset for `master`, require a pull request, and restrict bypass. Do **not** substitute the workflow job on the base commit. Adding the workflow alone does not configure branch protection. Never require a nonexistent status.
4. Check existing open requests after initial rollout and every policy change. From the repository with authenticated `gh`:

   ```sh
   gh pr list --base master --state open --limit 1000 --json number --jq '.[].number' |
     while read -r n; do gh workflow run cla.yml --ref master -f number="$n"; done
   ```

## What the status means

The check reads the current head of an open PR to `master`, the submitter, GitHub-linked commit authors and coauthors, and standalone conversation comments. Each identified individual except the project owner accepts once per version for all open and future PRs. The checker reads paginated public conversation comments on this repository's PRs, including closed ones, and matches the exact statement and numeric GitHub account ID. It verifies the original author and text against GitHub GraphQL and rejects edited comments, even edits by the author. Post a new standalone comment instead. It does not use a separate signatures branch. An acceptance, edit or deletion triggers rechecks for open PRs involving that account. Pushes recheck the current PR. Anonymous, unlinked or automated authors, incomplete results (over 100 commits or 20 authors per commit), and API failures cannot produce a new green result. Check the log; resolve identities and rights, or split oversized changes. Do not remove attribution to pass. If a valid case cannot be represented, leave it blocked pending a separately reviewed process.

This is evidence of a comment from an account, **not** proof of authorship, identity, employment rights or permission to contribute. Git metadata may omit authors. Review the diff, imported patches, dependencies and tool disclosures. Record the comment URLs, account IDs, dates, terms and reviewed range before merge, outside expiring CI logs. A missing or deleted comment requires review, not a conclusion about the legal effect of an earlier agreement.

All event types queue only commit IDs. GitHub serializes writers by SHA. A replacement for a queued job recomputes from current evidence, not the original event. The writer marks the status pending before reading evidence. If multiple open PRs to `master` share a head, none can pass: close the duplicate or push a distinct commit, then recheck. A run that cannot discover targets, start a runner or write statuses cannot invalidate a prior result. After infrastructure failures rerun the check and verify the current evidence before merging. GitHub limits a matrix to 256 jobs; use individual dispatches if more heads are affected.

Verify that the latest run succeeded for the current PR number, head and policy, especially after failures or skipped events. Never treat a previous green status as clearance for a different request. For partial imports, first verify each relevant author's acceptance while the source PR is open and record the source PR, exact revision, selected files or hunks, agreement revision and acceptance permalinks in the new PR. Keep attribution and notices. A maintainer-only commit does not prove that imported code is covered. Do not rely on later acceptance to cover a previously closed request.

The privileged workflow checks out only the trusted `master` branch. Never add a checkout of the submitted head, PR scripts, dependency installation or artifact processing. The workflow uses `issues: write` for PR conversation reminders and `statuses: write` for commit statuses. No signing or release secrets are needed.

## Local verification

Run `python3 -B .github/cla/test_check.py` offline and `actionlint .github/workflows/cla.yml`. With `gh` authenticated, `python3 -I .github/cla/check.py NUMBER` checks live public metadata **without publishing** using the terms in the current checkout. Run locally in a checkout containing both the agreed terms and the checker. Production uses `--publish-head` only from the trusted branch.
