# SQLite 3.55.0

`sqlite3.c` is the unmodified [SQLite amalgamation](https://sqlite.org/2026/sqlite-amalgamation-3550000.zip), released into the [public domain](https://sqlite.org/copyright.html). The source is intentionally checked in separately from the Dart bindings (MIT). To review or update it, compare the archive SHA3-256 with [SQLite's download page](https://sqlite.org/download.html), extract only `sqlite-amalgamation-3550000/sqlite3.c` and compare the file SHA-256. Git suppresses the 276k-line generated diff; the source itself is plain C.

- Archive SHA3-256: `d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214`
- `sqlite3.c` SHA-256: `d16663a4682aed21b2e595c68d94758b94c1efba655636093cf18f12b4c1df5a`

## Build and F-Droid checks

The [build hook](../../pubspec.yaml) selects `source: source` instead of downloading precompiled libraries or using a private Android platform library. Native development needs a C compiler and Android builds need the NDK. Keep this directory in the F-Droid source tree. No additional SQLite downloads are needed once the packages and toolchain are cached.

With Flutter 3.41.6 and the locked dependencies, run `flutter pub get --offline --enforce-lockfile`, `flutter test --no-pub` and `flutter build apk --no-pub --release --split-per-abi`. On each ABI, verify one `lib/<abi>/libsqlite3.so`, inspect `readelf -lW` for 16 KiB LOAD alignment and compare the extracted library hashes from two fresh build paths. Repeat the checks with the release toolchain when updating SQLite, the SDK or NDK. Building locally is not a substitute for F-Droid's signed APK reproducibility verification.
