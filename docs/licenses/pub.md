# Pub and Flutter SDK license review

[pubspec.lock](../../pubspec.lock) contains **108 packages**: 23 direct main, 3 direct dev and 82 transitive. All 103 hosted packages had a readable `LICENSE` in the exact version's pub.dev cache directory; each cached archive hash record matched the lock. The table links to the versioned license pages. These are package-level findings, not a list of files proven to ship in an APK or a replacement for the licenses themselves.

## Release checks

- **MPL-2.0:** `wakelock_plus` imports `dbus` in `lib/src/wakelock_plus_linux_plugin.dart`. Check the actual target before assuming inclusion or exclusion. If distributing covered code in executable form, retain notices, make the corresponding covered source (including changes) available under MPL-2.0 and tell recipients how to obtain it. Archive the matching source for each release. This is file-level copyleft, not a requirement to relicense unrelated files. See [MPL §§3.1–3.4](https://www.mozilla.org/MPL/2.0/).
- **Notices:** retain copyright, conditions and disclaimers for BSD code, including in binary distribution materials; do not imply endorsement under BSD-3-Clause. Keep MIT copyright and permission text with copies or substantial portions, including `cupertino_icons` (Vladimir Kharlampidi). For Apache-2.0 include the license, preserve applicable notices and attribution, carry forward relevant `NOTICE` content if present and mark changed files.
- **Additional terms:** The generated `characters` grapheme table references `third_party/Unicode_Consortium/UNICODE_LICENSE.txt` (Unicode-3.0); include its copyright and permission notice with the data/software or associated documentation. Wikipedia test samples have separate CC BY-SA 3.0 attribution and share-alike terms if redistributed; see `third_party/Wikipedia/License CC BY-SA 3.0.txt`.
- **Build tools:** `flutter_launcher_icons` → `image` → `archive` is a development path. Both transitive packages have `LICENSE-other.md` in addition to MIT: `image` includes Apache-2.0 and BSD-style notices for codecs; `archive` includes MIT, JZlib BSD-style and bzip2 terms. Preserve these when redistributing that code, including bzip2's origin and alteration requirements. Using a tool does not itself imply shipping the tool.
- **Verify the final distribution:** check the generated Flutter notices and how recipients can access them. Supplement missing texts, attribution or source instructions; do not assume nested notices are auto-collected. Native dependencies, application assets, generated outputs and individual source headers need separate review.

## SDK evidence

The five `0.0.0` versions are lockfile placeholders. The lock only constrains Flutter to `>=3.41.2` and Dart to `>=3.11.0-0 <4.0.0`. This review uses Flutter **3.47.7** from the [APK workflow](../../.github/workflows/build-apk.yml), not an inferred SDK version.

- [`packages/flutter/LICENSE`](https://github.com/flutter/flutter/blob/3.47.7/packages/flutter/LICENSE) matches the [Flutter root LICENSE](https://github.com/flutter/flutter/blob/3.47.7/LICENSE). The latter covers `flutter_localizations`, `flutter_test` and `flutter_web_plugins`, which have no separate package-root license in this SDK.
- `sky_engine` has a **multi-license bundle**, not just Flutter's BSD license. Preserve and review `bin/cache/pkg/sky_engine/LICENSE` from the [engine archive](https://storage.googleapis.com/flutter_infra_release/flutter/deb287481e3ce9468f3434937ced4240a70539ca/sky_engine.zip) identified by [engine.version](https://github.com/flutter/flutter/blob/3.47.7/bin/internal/engine.version). It includes BSD, MIT and Apache-2.0 texts among others. Recheck on SDK changes even if the package versions stay `0.0.0`.
- Flutter’s [DEPS](https://github.com/flutter/flutter/blob/3.47.7/DEPS) pins [Dart 3.13.5](https://github.com/dart-lang/sdk/tree/04bcd1036cdc799ac6564988f159ee454d42c822). Dart [removed the fallback root certificates](https://github.com/dart-lang/sdk/commit/7e5b075680ad484178f094d359897f681c632084), and this engine bundle no longer lists them. The [MPL source instructions](Source-Access.txt) cover `dbus`.

## Recheck without resolving dependencies

With Python 3, PyYAML, an initialized Flutter 3.47.7 SDK and the exact packages already cached in `PUB_CACHE` (default `~/.pub-cache`), run from the project root:

```sh
python3 tool/check_pub_licenses.py /path/to/flutter
```

The [checker](../../tool/check_pub_licenses.py) compares names, versions, roles, sources, cached archive hash records and a combined digest of the reviewed license files, including the four supplementary files above. It does not rehash entire archives, infer legal terms or verify packaging. On drift, review the changed texts, update the rows and notes, then refresh the digests. No Flutter invocation or lockfile rewrite is needed.

- Lock SHA-256: `78c2af00bdff4a985774b3f1f86c20906b359a084f1e7145bd060ac1a0f83f15`
- Licenses SHA-256: `1c4a042d00b7bc22490250568d460afdfcc5cff5994b19f8d01c0f4d9438f9c0`

## Development-only dependencies

With Flutter 3.47.7, **20 packages** (3 direct dev and 17 transitive, listed below) appear only in the full Pub graph. The other **88** are reachable without dev dependencies, including packages shared with tools or tests. Neither set determines APK contents.

Separately from the read-only check above, run from the project root with Flutter 3.47.7 on `PATH`. Compare the package rows of both compact graphs (excluding the project itself) against the reviewed sets:

```sh
flutter pub get --enforce-lockfile && python3 - <<'PY'
import subprocess

direct = {'flutter_launcher_icons', 'flutter_lints', 'flutter_test'}
transitive = {
    'archive', 'boolean_selector', 'checked_yaml', 'cli_util',
    'fake_async', 'image', 'json_annotation', 'leak_tracker',
    'leak_tracker_flutter_testing', 'leak_tracker_testing', 'lints', 'matcher',
    'posix', 'stack_trace', 'stream_channel', 'test_api', 'vm_service',
}

def graph(*options):
    output = subprocess.check_output(
        ['flutter', 'pub', 'deps', '--style=compact', *options], text=True)
    return {line.split()[1] for line in output.splitlines() if line.startswith('- ')}

full, main = graph(), graph('--no-dev')
if len(full) != 108 or len(main) != 88 or not main <= full:
    raise SystemExit(f'Review Pub graphs: {len(full)} full, {len(main)} without dev')
if full - main != direct | transitive:
    raise SystemExit(f'Review dev-only packages: {sorted(full - main)}')
print('20 dev-only packages match.')
PY
```

## Inventory

Roles are literal lockfile labels. In particular, `transitive` can include dev-only tools, tests and other platforms. The last column describes the root license file or SDK fallback; see above for supplementary terms.

| Package | Version | Role | Source | License |
| --- | --- | --- | --- | --- |
| `collection` | 1.19.1 | direct main | [pub.dev](https://pub.dev/packages/collection/versions/1.19.1/license) | BSD-3-Clause |
| `crypto` | 3.0.7 | direct main | [pub.dev](https://pub.dev/packages/crypto/versions/3.0.7/license) | BSD-3-Clause |
| `cupertino_icons` | 1.0.8 | direct main | [pub.dev](https://pub.dev/packages/cupertino_icons/versions/1.0.8/license) | MIT |
| `dio` | 5.12.0 | direct main | [pub.dev](https://pub.dev/packages/dio/versions/5.12.0/license) | MIT |
| `exif_reader` | 4.1.0 | direct main | [pub.dev](https://pub.dev/packages/exif_reader/versions/4.1.0/license) | MIT |
| `file_picker` | 8.3.7 | direct main | [pub.dev](https://pub.dev/packages/file_picker/versions/8.3.7/license) | MIT |
| `flutter` | 0.0.0 | direct main | Flutter SDK | BSD-3-Clause |
| `flutter_localizations` | 0.0.0 | direct main | Flutter SDK | BSD-3-Clause |
| `http` | 1.7.0 | direct main | [pub.dev](https://pub.dev/packages/http/versions/1.7.0/license) | BSD-3-Clause |
| `intl` | 0.20.3 | direct main | [pub.dev](https://pub.dev/packages/intl/versions/0.20.3/license) | BSD-3-Clause |
| `logging` | 1.3.0 | direct main | [pub.dev](https://pub.dev/packages/logging/versions/1.3.0/license) | BSD-3-Clause |
| `package_info_plus` | 9.0.0 | direct main | [pub.dev](https://pub.dev/packages/package_info_plus/versions/9.0.0/license) | BSD-3-Clause |
| `path` | 1.9.1 | direct main | [pub.dev](https://pub.dev/packages/path/versions/1.9.1/license) | BSD-3-Clause |
| `path_provider` | 2.1.5 | direct main | [pub.dev](https://pub.dev/packages/path_provider/versions/2.1.5/license) | BSD-3-Clause |
| `permission_handler` | 12.0.1 | direct main | [pub.dev](https://pub.dev/packages/permission_handler/versions/12.0.1/license) | MIT |
| `photo_manager` | 3.8.3 | direct main | [pub.dev](https://pub.dev/packages/photo_manager/versions/3.8.3/license) | Apache-2.0 |
| `provider` | 6.1.5+1 | direct main | [pub.dev](https://pub.dev/packages/provider/versions/6.1.5+1/license) | MIT |
| `screen_brightness` | 2.1.7 | direct main | [pub.dev](https://pub.dev/packages/screen_brightness/versions/2.1.7/license) | MIT |
| `shared_preferences` | 2.5.4 | direct main | [pub.dev](https://pub.dev/packages/shared_preferences/versions/2.5.4/license) | BSD-3-Clause |
| `sqlite3` | 3.5.2 | direct main | [pub.dev](https://pub.dev/packages/sqlite3/versions/3.5.2/license) | MIT |
| `wakelock_plus` | 1.4.0 | direct main | [pub.dev](https://pub.dev/packages/wakelock_plus/versions/1.4.0/license) | BSD-3-Clause |
| `webdav_client` | 1.2.2 | direct main | [pub.dev](https://pub.dev/packages/webdav_client/versions/1.2.2/license) | BSD-3-Clause |
| `xml` | 6.6.1 | direct main | [pub.dev](https://pub.dev/packages/xml/versions/6.6.1/license) | MIT |
| `flutter_launcher_icons` | 0.14.4 | direct dev | [pub.dev](https://pub.dev/packages/flutter_launcher_icons/versions/0.14.4/license) | MIT |
| `flutter_lints` | 6.0.0 | direct dev | [pub.dev](https://pub.dev/packages/flutter_lints/versions/6.0.0/license) | BSD-3-Clause |
| `flutter_test` | 0.0.0 | direct dev | Flutter SDK | BSD-3-Clause |
| `archive` | 4.0.7 | transitive | [pub.dev](https://pub.dev/packages/archive/versions/4.0.7/license) | MIT |
| `args` | 2.7.0 | transitive | [pub.dev](https://pub.dev/packages/args/versions/2.7.0/license) | BSD-3-Clause |
| `async` | 2.13.0 | transitive | [pub.dev](https://pub.dev/packages/async/versions/2.13.0/license) | BSD-3-Clause |
| `boolean_selector` | 2.1.2 | transitive | [pub.dev](https://pub.dev/packages/boolean_selector/versions/2.1.2/license) | BSD-3-Clause |
| `brotli` | 0.6.0 | transitive | [pub.dev](https://pub.dev/packages/brotli/versions/0.6.0/license) | MIT |
| `characters` | 1.4.1 | transitive | [pub.dev](https://pub.dev/packages/characters/versions/1.4.1/license) | BSD-3-Clause |
| `checked_yaml` | 2.0.4 | transitive | [pub.dev](https://pub.dev/packages/checked_yaml/versions/2.0.4/license) | BSD-3-Clause |
| `cli_util` | 0.4.2 | transitive | [pub.dev](https://pub.dev/packages/cli_util/versions/0.4.2/license) | BSD-3-Clause |
| `clock` | 1.1.2 | transitive | [pub.dev](https://pub.dev/packages/clock/versions/1.1.2/license) | Apache-2.0 |
| `code_assets` | 1.2.1 | transitive | [pub.dev](https://pub.dev/packages/code_assets/versions/1.2.1/license) | BSD-3-Clause |
| `convert` | 3.1.2 | transitive | [pub.dev](https://pub.dev/packages/convert/versions/3.1.2/license) | BSD-3-Clause |
| `cross_file` | 0.3.5+1 | transitive | [pub.dev](https://pub.dev/packages/cross_file/versions/0.3.5+1/license) | BSD-3-Clause |
| `dbus` | 0.7.11 | transitive | [pub.dev](https://pub.dev/packages/dbus/versions/0.7.11/license) | MPL-2.0 |
| `dio_web_adapter` | 2.1.1 | transitive | [pub.dev](https://pub.dev/packages/dio_web_adapter/versions/2.1.1/license) | MIT |
| `fake_async` | 1.3.3 | transitive | [pub.dev](https://pub.dev/packages/fake_async/versions/1.3.3/license) | Apache-2.0 |
| `ffi` | 2.1.4 | transitive | [pub.dev](https://pub.dev/packages/ffi/versions/2.1.4/license) | BSD-3-Clause |
| `file` | 7.0.1 | transitive | [pub.dev](https://pub.dev/packages/file/versions/7.0.1/license) | BSD-3-Clause |
| `flutter_plugin_android_lifecycle` | 2.0.33 | transitive | [pub.dev](https://pub.dev/packages/flutter_plugin_android_lifecycle/versions/2.0.33/license) | BSD-3-Clause |
| `flutter_web_plugins` | 0.0.0 | transitive | Flutter SDK | BSD-3-Clause |
| `glob` | 2.2.0 | transitive | [pub.dev](https://pub.dev/packages/glob/versions/2.2.0/license) | BSD-3-Clause |
| `hooks` | 2.0.2 | transitive | [pub.dev](https://pub.dev/packages/hooks/versions/2.0.2/license) | BSD-3-Clause |
| `http_parser` | 4.1.2 | transitive | [pub.dev](https://pub.dev/packages/http_parser/versions/4.1.2/license) | BSD-3-Clause |
| `image` | 4.6.0 | transitive | [pub.dev](https://pub.dev/packages/image/versions/4.6.0/license) | MIT |
| `iso_base_media` | 6.3.0 | transitive | [pub.dev](https://pub.dev/packages/iso_base_media/versions/6.3.0/license) | BSD-3-Clause |
| `jpeg_markers` | 2.7.0 | transitive | [pub.dev](https://pub.dev/packages/jpeg_markers/versions/2.7.0/license) | BSD-3-Clause |
| `json_annotation` | 4.9.0 | transitive | [pub.dev](https://pub.dev/packages/json_annotation/versions/4.9.0/license) | BSD-3-Clause |
| `leak_tracker` | 11.0.2 | transitive | [pub.dev](https://pub.dev/packages/leak_tracker/versions/11.0.2/license) | BSD-3-Clause |
| `leak_tracker_flutter_testing` | 3.0.10 | transitive | [pub.dev](https://pub.dev/packages/leak_tracker_flutter_testing/versions/3.0.10/license) | BSD-3-Clause |
| `leak_tracker_testing` | 3.0.2 | transitive | [pub.dev](https://pub.dev/packages/leak_tracker_testing/versions/3.0.2/license) | BSD-3-Clause |
| `lints` | 6.0.0 | transitive | [pub.dev](https://pub.dev/packages/lints/versions/6.0.0/license) | BSD-3-Clause |
| `matcher` | 0.12.20 | transitive | [pub.dev](https://pub.dev/packages/matcher/versions/0.12.20/license) | BSD-3-Clause |
| `material_color_utilities` | 0.13.0 | transitive | [pub.dev](https://pub.dev/packages/material_color_utilities/versions/0.13.0/license) | Apache-2.0 |
| `meta` | 1.19.0 | transitive | [pub.dev](https://pub.dev/packages/meta/versions/1.19.0/license) | BSD-3-Clause |
| `mime` | 2.0.0 | transitive | [pub.dev](https://pub.dev/packages/mime/versions/2.0.0/license) | BSD-3-Clause |
| `native_toolchain_c` | 0.19.2 | transitive | [pub.dev](https://pub.dev/packages/native_toolchain_c/versions/0.19.2/license) | BSD-3-Clause |
| `nested` | 1.0.0 | transitive | [pub.dev](https://pub.dev/packages/nested/versions/1.0.0/license) | MIT |
| `package_info_plus_platform_interface` | 3.2.1 | transitive | [pub.dev](https://pub.dev/packages/package_info_plus_platform_interface/versions/3.2.1/license) | BSD-3-Clause |
| `path_provider_android` | 2.2.22 | transitive | [pub.dev](https://pub.dev/packages/path_provider_android/versions/2.2.22/license) | BSD-3-Clause |
| `path_provider_foundation` | 2.5.1 | transitive | [pub.dev](https://pub.dev/packages/path_provider_foundation/versions/2.5.1/license) | BSD-3-Clause |
| `path_provider_linux` | 2.2.1 | transitive | [pub.dev](https://pub.dev/packages/path_provider_linux/versions/2.2.1/license) | BSD-3-Clause |
| `path_provider_platform_interface` | 2.1.2 | transitive | [pub.dev](https://pub.dev/packages/path_provider_platform_interface/versions/2.1.2/license) | BSD-3-Clause |
| `path_provider_windows` | 2.3.0 | transitive | [pub.dev](https://pub.dev/packages/path_provider_windows/versions/2.3.0/license) | BSD-3-Clause |
| `permission_handler_android` | 13.0.1 | transitive | [pub.dev](https://pub.dev/packages/permission_handler_android/versions/13.0.1/license) | MIT |
| `permission_handler_apple` | 9.4.7 | transitive | [pub.dev](https://pub.dev/packages/permission_handler_apple/versions/9.4.7/license) | MIT |
| `permission_handler_html` | 0.1.3+5 | transitive | [pub.dev](https://pub.dev/packages/permission_handler_html/versions/0.1.3+5/license) | MIT |
| `permission_handler_platform_interface` | 4.3.0 | transitive | [pub.dev](https://pub.dev/packages/permission_handler_platform_interface/versions/4.3.0/license) | MIT |
| `permission_handler_windows` | 0.2.1 | transitive | [pub.dev](https://pub.dev/packages/permission_handler_windows/versions/0.2.1/license) | MIT |
| `petitparser` | 7.0.1 | transitive | [pub.dev](https://pub.dev/packages/petitparser/versions/7.0.1/license) | MIT |
| `platform` | 3.1.6 | transitive | [pub.dev](https://pub.dev/packages/platform/versions/3.1.6/license) | BSD-3-Clause |
| `plugin_platform_interface` | 2.1.8 | transitive | [pub.dev](https://pub.dev/packages/plugin_platform_interface/versions/2.1.8/license) | BSD-3-Clause |
| `posix` | 6.0.3 | transitive | [pub.dev](https://pub.dev/packages/posix/versions/6.0.3/license) | MIT |
| `pub_semver` | 2.2.1 | transitive | [pub.dev](https://pub.dev/packages/pub_semver/versions/2.2.1/license) | BSD-3-Clause |
| `random_access_source` | 4.2.1 | transitive | [pub.dev](https://pub.dev/packages/random_access_source/versions/4.2.1/license) | BSD-3-Clause |
| `record_use` | 0.6.0 | transitive | [pub.dev](https://pub.dev/packages/record_use/versions/0.6.0/license) | BSD-3-Clause |
| `screen_brightness_android` | 2.1.3 | transitive | [pub.dev](https://pub.dev/packages/screen_brightness_android/versions/2.1.3/license) | MIT |
| `screen_brightness_ios` | 2.1.2 | transitive | [pub.dev](https://pub.dev/packages/screen_brightness_ios/versions/2.1.2/license) | MIT |
| `screen_brightness_macos` | 2.1.1 | transitive | [pub.dev](https://pub.dev/packages/screen_brightness_macos/versions/2.1.1/license) | MIT |
| `screen_brightness_ohos` | 2.1.2 | transitive | [pub.dev](https://pub.dev/packages/screen_brightness_ohos/versions/2.1.2/license) | MIT |
| `screen_brightness_platform_interface` | 2.1.0 | transitive | [pub.dev](https://pub.dev/packages/screen_brightness_platform_interface/versions/2.1.0/license) | MIT |
| `screen_brightness_windows` | 2.1.0 | transitive | [pub.dev](https://pub.dev/packages/screen_brightness_windows/versions/2.1.0/license) | MIT |
| `shared_preferences_android` | 2.4.18 | transitive | [pub.dev](https://pub.dev/packages/shared_preferences_android/versions/2.4.18/license) | BSD-3-Clause |
| `shared_preferences_foundation` | 2.5.6 | transitive | [pub.dev](https://pub.dev/packages/shared_preferences_foundation/versions/2.5.6/license) | BSD-3-Clause |
| `shared_preferences_linux` | 2.4.1 | transitive | [pub.dev](https://pub.dev/packages/shared_preferences_linux/versions/2.4.1/license) | BSD-3-Clause |
| `shared_preferences_platform_interface` | 2.4.1 | transitive | [pub.dev](https://pub.dev/packages/shared_preferences_platform_interface/versions/2.4.1/license) | BSD-3-Clause |
| `shared_preferences_web` | 2.4.3 | transitive | [pub.dev](https://pub.dev/packages/shared_preferences_web/versions/2.4.3/license) | BSD-3-Clause |
| `shared_preferences_windows` | 2.4.1 | transitive | [pub.dev](https://pub.dev/packages/shared_preferences_windows/versions/2.4.1/license) | BSD-3-Clause |
| `sky_engine` | 0.0.0 | transitive | Flutter SDK | Multiple (see SDK evidence) |
| `source_span` | 1.10.1 | transitive | [pub.dev](https://pub.dev/packages/source_span/versions/1.10.1/license) | BSD-3-Clause |
| `sprintf` | 7.0.0 | transitive | [pub.dev](https://pub.dev/packages/sprintf/versions/7.0.0/license) | BSD-2-Clause |
| `stack_trace` | 1.12.1 | transitive | [pub.dev](https://pub.dev/packages/stack_trace/versions/1.12.1/license) | BSD-3-Clause |
| `stream_channel` | 2.1.4 | transitive | [pub.dev](https://pub.dev/packages/stream_channel/versions/2.1.4/license) | BSD-3-Clause |
| `string_scanner` | 1.4.1 | transitive | [pub.dev](https://pub.dev/packages/string_scanner/versions/1.4.1/license) | BSD-3-Clause |
| `term_glyph` | 1.2.2 | transitive | [pub.dev](https://pub.dev/packages/term_glyph/versions/1.2.2/license) | BSD-3-Clause |
| `test_api` | 0.7.12 | transitive | [pub.dev](https://pub.dev/packages/test_api/versions/0.7.12/license) | BSD-3-Clause |
| `typed_data` | 1.4.0 | transitive | [pub.dev](https://pub.dev/packages/typed_data/versions/1.4.0/license) | BSD-3-Clause |
| `vector_math` | 2.4.4 | transitive | [pub.dev](https://pub.dev/packages/vector_math/versions/2.4.4/license) | BSD-3-Clause |
| `vm_service` | 15.0.2 | transitive | [pub.dev](https://pub.dev/packages/vm_service/versions/15.0.2/license) | BSD-3-Clause |
| `wakelock_plus_platform_interface` | 1.3.0 | transitive | [pub.dev](https://pub.dev/packages/wakelock_plus_platform_interface/versions/1.3.0/license) | BSD-3-Clause |
| `web` | 1.1.1 | transitive | [pub.dev](https://pub.dev/packages/web/versions/1.1.1/license) | BSD-3-Clause |
| `win32` | 5.15.0 | transitive | [pub.dev](https://pub.dev/packages/win32/versions/5.15.0/license) | BSD-3-Clause |
| `xdg_directories` | 1.1.0 | transitive | [pub.dev](https://pub.dev/packages/xdg_directories/versions/1.1.0/license) | BSD-3-Clause |
| `yaml` | 3.1.3 | transitive | [pub.dev](https://pub.dev/packages/yaml/versions/3.1.3/license) | MIT |
