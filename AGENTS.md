# Agent instructions

## Releasing

Merge to `master` first, then tag `master`. Releases go to the fork,
`ferni7/OpenPhotoFrame` (`origin`). Merge, tag, or push only when the user asks.

1. Create a branch from an up-to-date `master` and commit the changes.
2. Include the `pubspec.yaml` version bump in this branch **before building the dev APK for release testing**.
   Increase both parts, for example `1.12.8+24` to `1.12.9+25`. Use the matching release tag, for example `v1.12.9`.
3. Push the branch and open a pull request into `master`. Pass
   `--repo ferni7/OpenPhotoFrame` to `gh`.
4. Merge the pull request. Leave `[skip ci]` out of the merge commit message,
   because it can also stop the tag build.
5. Wait for the `master` build to finish. It updates the `dev-latest`
   pre-release, and the tag build deletes that pre-release. If the `master` build
   finishes last, it creates `dev-latest` again.
6. Record the commit SHA from the `dev-latest` release and test its APK on the device.
7. If the test passes, tag that exact SHA. No second version-bump PR is needed.
   Do not substitute a newer `master` commit. Test its APK first if you want to release it instead.

   ```sh
   # Set TESTED_SHA to the full commit SHA recorded in step 6.
   git tag -a v1.12.9 "${TESTED_SHA:?Set TESTED_SHA to the tested commit}" -m "OpenPhotoFrame 1.12.9"
   git push origin v1.12.9
   ```

The tag push runs `.github/workflows/build-apk.yml`, which builds the APKs and
publishes the release.

## Merging without a release

Every push to `master` starts a build of about 6 minutes. For a change that does
not affect the app, such as documentation, put `[skip ci]` in the merge commit
message to skip it.
