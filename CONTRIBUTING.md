# Contributing to OpenPhotoFrame

Bug reports, feature requests and discussion do not require a contributor
agreement. Please avoid sharing photos, GPS data, credentials or public share
tokens when reporting a problem.

## Before submitting changes

1. Find or open a GitHub issue describing the problem and expected behavior.
2. Work on a separate branch and keep the change independently reviewable.
3. Add regression tests where applicable. Include the issue link, rationale,
   test results and any relevant device checks in the pull request.
4. Identify all contributors and disclose third-party sources, license terms
   and relevant tool-generated material. Wait for maintainer review before merge.

## Individual contributor agreement

The public project is [GPL-3.0-only](LICENSE). In addition, we ask each person
contributing material for inclusion to grant the project owner rights to offer
it under other terms, **including commercial and proprietary licenses**.
You keep your copyright. This is not a requirement for using or forking the app.

Read [the individual CLA v1.0](CLA.md) on the **target branch**, not a copy
modified by the proposed change. If you have authority to agree, post this
exact text as a separate public comment on **each** pull request containing
your work, using your own GitHub account:

```text
I agree to the OpenPhotoFrame Individual CLA v1.0 (SHA-256: fc73cad3e4f9d32e5bca9780cd4465ebb6e39347318f6a2b655901d0c6a4c6ca) for my contributions to this pull request.
```

The digest identifies the exact agreement. To verify it for a PR targeting
`master`, fetch the upstream branch and run `git show origin/master:CLA.md | sha256sum`
with `origin` pointing at this project. If the digest differs, stop and ask.
Your public GitHub identity, comment, timestamp and the request identify the
acceptance. Do not post private information. A maintainer can verify the
comment without a bot. Do not sign for anyone else, including automated tools.
If your employer owns your work, or rights are unclear, contact the maintainer
before submitting it. The project owner does not need to grant rights to himself.

Maintainers: verify the actual authors, any unlinked commits and third-party
terms, including for cherry-picks and manual imports. Do not infer consent
from authorship, a submitted patch or a green automated check. Record the
agreement version, commit range and comment permalinks before merging.
