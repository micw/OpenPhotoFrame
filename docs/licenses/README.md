# Third-party inventory for Android releases

Review baseline: `9af2875` and its committed lock. [Pub, tool and SDK licenses](pub.md) and [resolved Android runtime](android.md) describe **inputs**. The checks below also sampled the published artifacts of [v1.12.1](https://github.com/micw/OpenPhotoFrame/releases/tag/v1.12.1) (`d645b71`), not a newly signed build. Do not equate lockfile presence with inclusion, or an inventory with compliance.

## Assets and evidence

| Item | Evidence and action |
| --- | --- |
| [Rouge Script Regular](../../assets/fonts/RougeScript-Regular.ttf) | Version 1.003, Typesenses, Reserved Font Name “Rouge Script”. The Git blob `7bac604289bff42fcc20a2336c431925042d8702` matches [Google Fonts](https://github.com/google/fonts/tree/main/ofl/rougescript). Preserve the copyright and [SIL OFL 1.1](RougeScript-OFL.txt) with the font. Respect the reserved name when modifying; do not sell the font by itself. Text from [upstream](https://github.com/google/fonts/blob/90abd17b4f97671435798b6147b698aa9087612f/ofl/rougescript/OFL.txt), whitespace normalized. |
| Material Icons | Flutter's bundled `MaterialIcons-Regular.otf`, Google LLC, subset in APK. Preserve [Apache-2.0 terms and notices](https://github.com/google/material-design-icons/blob/master/LICENSE) and identify modifications. |
| [Native notification icon](../../android/app/src/main/res/drawable/ic_notification.xml) | Added in `51ec616` for [the KeepAliveService notification](../../android/app/src/main/kotlin/io/github/micw/openphotoframe/KeepAliveService.kt#L145), separate from the Flutter font. The 24×24 path commands and coordinates match the visible path of Google's [Material `image` icon](https://github.com/google/material-design-icons/blob/4.0.0/src/image/image/materialicons/24px.svg) after normalizing separators and numbers. The commit does not document the source; confirm provenance. Treat as [Apache-2.0](https://github.com/google/material-design-icons/tree/4.0.0#license) pending confirmation: include the license, retain applicable notices and mark changes (Android vector, white fill). |
| Cupertino Icons | `CupertinoIcons.ttf` from `cupertino_icons` 1.0.8 is present. Retain the package's [MIT attribution](https://pub.dev/packages/cupertino_icons/versions/1.0.8/license). |
| [Icon](../../assets/icon.png) | Added in `ef824c6`. Identical SHA-256 to [store icon](../../fastlane/metadata/android/en-US/images/icon.png). The [generator configuration](../../pubspec.yaml) refers to this source for launcher variants across platforms. Git authorship alone does not establish artwork rights. Confirm the original design, any source artwork and permission for icons and derivative versions. |
| [Store screenshots](../../fastlane/metadata/android/en-US/images/phoneScreenshots) | Distribution material, not Flutter assets. Verify rights to depicted photographs and any necessary permissions separately. Do not treat repository history as proof of consent. |
| [Settings preview](../../assets/preview/bergsee.jpg) | Original landscape illustration generated for the settings prototype from gradients, polygons and seeded noise. No input photographs or third-party artwork. The preview uses a sample date and place, not user metadata. |
| [Default settings](../../assets/config.json) | Application configuration, no separate media source identified. Review changes for newly embedded data. User-supplied photographs are not part of this inventory. |

## Released APK observations

All three `OpenPhotoFrame-1.12.1-*.apk` downloads (arm64-v8a, armeabi-v7a and x86_64) matched the SHA-256 digests in GitHub release metadata. Their decompressed `assets/flutter_assets/NOTICES.Z` files were identical (SHA-256 `dea9f0c0267b510544fffe462ad76ccd304e39df6429c8607c6754c27c13ffe6`). These checks establish file correspondence, not publisher identity or reproducible builds.

- The notice bundle contains the project's GPL text, Cupertino attribution, `dbus` and `fallback_root_certificates` markers and MPL terms. Check the actual covered files and provide corresponding source access as applicable. A notice entry does not prove executable inclusion.
- All three fonts above are present. The packaged Rouge Script file matches the repository exactly. Its font metadata identifies the OFL and links to it. The Flutter notice bundle contained neither `Typesenses` nor `SIL Open Font License`. This repository copy of the OFL does not by itself add a notice to the app.
- The arm64 DEX references `com/bumptech/glide` but the Flutter notice bundle contains neither `Glide` nor `Sam Judd`. Check attribution across all distribution channels, including native components detailed in the [Android inventory](android.md). Absence of a search term does not establish a license violation. Track distribution work in [#39](https://github.com/micw/OpenPhotoFrame/issues/39).

## Offline notices in new builds

Open **Settings → About → View licenses** without a network connection. Flutter's `licenses` entries in [pubspec.yaml](../../pubspec.yaml) add [Rouge Script](RougeScript-OFL.txt), [Android libraries](Android-NOTICES.txt) and [MPL source access](Source-Access.txt) to the existing license viewer. Each file starts with the display name and a blank line. The source addresses are readable offline; downloading code requires a connection.

After `flutter build apk --release --split-per-abi`, run `python3 tool/check_apk_notices.py` before renaming the APKs. CI checks the complete supplemental entries in each split, not merely the presence of the archive. Recheck the license texts, component versions, corresponding source availability and any local modifications when upgrading dependencies or Flutter. Archive the matching sources before distribution. The check cannot establish artwork rights or legal completeness.

## Repeat before release

1. Recheck the [locked package digests](pub.md#recheck-without-resolving-dependencies) and [Android graph](android.md#reproduce-the-inventory) on the candidate commit, updating the example revision. Review package, platform and asset changes, not just version numbers.
2. Compare the source asset hashes below and review every new asset or screenshot. Preserve upstream licenses, source references and permission records. Keep private evidence outside this public repository.
3. Inspect each ABI and accompanying materials for required notices, accessibility offline and source availability. Compare output to the actual shipped components. Repeat for other platforms separately if distributed.

```sh
sha256sum assets/fonts/RougeScript-Regular.ttf assets/icon.png fastlane/metadata/android/en-US/images/icon.png
# 99de0ca969d9898687305a36f7e6dde6d30806ab7a463ebb4068dd9dd2a54fd6  font
# 0646d794d90489a58070eee46a856474686534126fe1e0c487655ad2d8cddf86  both icons
tag=v1.12.1
work=$(mktemp -d)
gh release download "$tag" --pattern '*.apk' --dir "$work"
gh api "repos/micw/OpenPhotoFrame/releases/tags/$tag" --jq '.assets[] | [.name,.digest] | @tsv'
for apk in "$work"/*.apk; do
  sha256sum "$apk"
  unzip -Z1 "$apk" 'assets/flutter_assets/*'
  unzip -p "$apk" assets/flutter_assets/assets/fonts/RougeScript-Regular.ttf | sha256sum
  unzip -p "$apk" assets/flutter_assets/NOTICES.Z | gzip -dc > "$apk.notices"
  sha256sum "$apk.notices"
done
```
