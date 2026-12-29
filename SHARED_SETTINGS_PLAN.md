# Implementation plan: one settings page for Android and the browser

**Decision, 29 December 2026:** the frame keeps its native settings screen, and the browser keeps the web page. Milestones 1 to 3 already keep them in sync: both save through `SettingsService` and use the same setting definitions. Showing the page on the frame would mean rebuilding device photos, passwords and permissions, and a native screen would still be needed as a fallback. Milestone 4 is cancelled. The parts of the target and of milestones 1 and 5 that cover the page on the frame no longer apply.

Each new setting needs a control on both screens. Tests fail if a setting in `SettingsService` is missing from the native screen, or from the browser page when browsers may see it.

Baseline: `v1.12.10`. See `SETTINGS_AUDIT.md` for the control inventory and existing behavior differences. Start implementation on a fresh branch from current `origin/master`.

## Target

Maintain one HTML/CSS/JavaScript form in `assets/settings/`. The remote browser loads it from `WebServerService`. Android loads the same assets from the APK. Neither internet access, a working LAN server, nor a web UI password is required for local settings. Keep Flutter for native actions, recovery and unsupported desktop platforms. Desktop UI replacement is outside this migration; desktop should use the same Dart settings rules.

The form uses a small adapter for reading settings, saving changes, reading status and requesting actions. The browser adapter uses the LAN HTTP API. The baseline uses Basic authentication only when a password is set; it does not encrypt transport. The Android adapter sends typed messages to Flutter. Both call one Dart settings service backed by the existing config provider. Return capabilities separately from values: an uneditable value must remain visible and survive unrelated saves.

## Milestones and acceptance gates

### 1. Prove the WebView on the Echo Show

- Add an opt-in Android prototype route. Keep the current Flutter settings route available.
- Bundle an album row editor. Use fixture data and a mock save; do not write frame settings yet.
- Select a WebView implementation compatible with the project's Flutter version, Android minimum SDK 24 and the Show's installed WebView provider.
- Test cold start offline, a long iCloud URL, keyboard open/close, row toggles, scrolling, rotation and Android Back.
- Record the Show model, Fire OS version, WebView provider/version, ABI and APK commit. Test the signed APK, not just debug.
- Add a native settings entry from the slideshow, independent of WebView and LAN. It must disable the shared page and allow local password reset.
- Fall back to native settings on missing provider, renderer failure or a startup handshake exceeding five seconds. Test each case offline.
- Gate: proceed only after the user confirms the prototype works on their Show. Do not make WebView a launch requirement for the slideshow.

### 2. Define the settings contract and fix save semantics

- Extract the settings read/write logic from `lib/infrastructure/services/web_server_service.dart` into a Dart settings service. Keep existing storage keys and album migration behavior.
- Define editable fields, options, units, ranges and capability rules once. Include localization keys for existing English and German labels.
- Return values and a revision on read. Apply only explicitly edited fields; validate all changes before persisting any.
- Serialize all config writers, including sync and update checks. Check revision, validate a candidate snapshot and atomically commit the primary file under the same lock.
- Publish new in-memory values only after primary persistence succeeds. On failure, keep the previous revision, notify the editor and do not sync.
- Track backup and Android SharedPreferences failures separately from primary failure. Report partial success and reconcile from the committed primary on retry or restart.
- Preserve drafts on conflicts. Compare the original and latest values, including groups: ordered albums, active source and its selection, and each schedule override with its time.
- Do not treat routine sync timestamps as edits to user settings. Test overlapping settings, sync and update writes for lost changes.
- Omit stored passwords from the read model. Distinguish unchanged, replace and clear operations for WebDAV credentials and the web UI password.
- Preserve unknown source types, hidden source options and disabled albums. Saving an unrelated setting must not select App Folder.
- Standardize sync interval at 0–180 minutes in five-minute steps to preserve existing web values. Use 100 ms transition steps to preserve existing browser choices.
- Define Save as persist only. Define Sync Now with edits as save successfully, then request one sync. A failed save must not initiate sync.
- Make saves and sync requests one coordinated service operation when requested together. Authorize before committing a web password change; require new credentials on subsequent requests.
- For an active sync using the same configuration, join it. If settings changed, queue one follow-up using the latest committed configuration.
- Distinguish accepted, completed, skipped and failed. Test simultaneous requests from both clients, including a password-changing save and a failed save.
- Migrate the desktop editor, Android fallback and Device Photos picker to revisioned patches before browser cutover. Back without edits must not write.
- Display existing out-of-range values without rounding. Require a supported value only when the user edits that field.
- Reject obsolete full-form writes that lack revisions; tell stale browser tabs to reload. Do not leave a legacy path around conflict checks.
- Gate: run failure-injection, concurrency and cross-editor tests before enabling real saves. Include primary, backup and SharedPreferences failures.

Status, 28 December 2026: `SettingsService` holds the contract, and the native screen and the browser both save edited fields through it. Differences from this plan and open items:

- Leaving the native screen still requests a sync if the photo source changed. Otherwise a new album would wait for the next scheduled sync.
- The browser can no longer change the URL of a WebDAV server that has a stored password. Milestone 3 planned this, but redacting the password has no effect without it.
- `SettingField` in `settings_service.dart` defines each setting's label, hint, options and range, and both editors use it. The browser page is still English only. The album list, Nextcloud URL and section headings still have separate text in each editor, because their controls differ.
- Tested on the Echo Show 8 on 28 December 2026 with the signed build of `2d2021d`. The user reported passes for a browser change appearing on the frame, the conflict prompt, and **Sync Now** in the browser. Settings and albums were unchanged after the upgrade from `0a0f953`.
- Tested on the Echo Show 8 on 28 December 2026 with the signed build of `bddb224`. The user reported passes for both **Save** buttons on the settings screen and for the saved changes appearing in the browser. Settings and albums were unchanged after the upgrade from `2d2021d`.
- Tested on the Echo Show 8 on 28 December 2026 with the signed build of `8ee56c1`. The user changed all four sliders, the clock size and the screen orientation on the frame, and reported that the browser showed the same values. Settings and albums were unchanged after the upgrade from `bddb224`.
- The user reported that the **Save** button at the top of the browser page works with the signed build of `ac906fa`.
- A save now flushes the config directory. Without this, a Pexar PX-110 with a 200-second f2fs checkpoint interval can return to the old settings after a power cut. This is the likely cause of a night time that reverted on 28 December 2026. It has not been reproduced or tested with a power cut.

### 3. Extract the shared page and migrate the remote browser

- Move the embedded page into packaged HTML, CSS and JavaScript assets. Serve only known assets with the correct content types.
- Use the shared contract for ranges, choices and visibility. Render unavailable settings with their current state and a reason where useful.
- For WebDAV, initially allow remote selection only from cached folders. Keep credential edits, credentialed endpoint changes, certificate overrides and live discovery local.
- Do not reuse saved credentials across origins or forward them across redirects. Redact secrets from all read responses, including legacy responses, and logs.
- Defer broader remote WebDAV controls until encrypted transport and destination validation are specified. Test that rejected operations make no outbound request.
- Enforce adapter-specific policy in Dart for every field and action. Reject remote writes to Wi-Fi ADB and silent-install consent, even in direct API requests.
- Check Device Admin and notification permissions before accepting writes that require them. Report unmet prerequisites rather than saving an ineffective setting.
- Keep browser uploads and log tools remote-specific. Preserve authentication and the existing metrics behavior.
- Report failed HTTP operations as failures. Status refresh must not replace unsaved edits.
- Gate: browser tests cover source preservation, album migration, validation, failed saves, concurrent edits and exactly one sync request.

Status, 28 December 2026: implemented. Tested on the Echo Show 8 with the signed build of `ce81dab`. The user reported passes for typed seconds saved from the browser and from the frame, and for Wi-Fi ADB being read-only in the browser with a switch on the frame. Settings and albums were unchanged after the upgrade from `ac906fa`. WebDAV folder choice and missing-permission reasons have not been tested on a frame. `test/browser/settings_page_test.dart` runs the page in Chrome against the real server and covers the gate. It is skipped if Chrome is missing. Differences and open items:

- The page is in `assets/settings/`. `settings.js` is the shared form. `browser.js` holds the HTTP adapter, uploads and the log.
- `BrowserAccess` and `SettingPermission` in `settings_service.dart` hold the policy for each setting. The browser shows settings that it cannot change, with the reason.
- Wi-Fi ADB could only be changed in the browser. It is now a switch on the frame, and the browser shows it read-only.
- A setting that lacks its Android permission can still be turned off.
- Changing the server URL in the browser resets the folder choice to all folders, because the old folders belong to the old server.
- The WebDAV library sent the saved password to redirect targets on other servers. The app now removes it.
- On the frame, changing a server URL keeps the password that is in the password field.
- The settings server refuses requests from other websites. Without a web UI password, it also refuses public domain names in the address, because a website can point its own domain at the frame. IP addresses, single-word names and local names such as `.local` and `.lan` work. `/metrics` is exempt.
- Slide and transition durations can be typed in seconds in both editors.
- Saving a changed photo source in the browser requests a sync, as on the frame.
- The frame edits iCloud albums in rows, as the browser does. Both screens show settings in the order of `SettingsService`, with Photo Source first.
- Tested on the Echo Show 8 on 29 December 2026 with the signed build of `3091c00`. The user reported that both screens show Photo Source first and that the frame shows albums in rows. Settings were unchanged after the upgrade from `7183bc4`, and the startup sync succeeded. Adding, editing and deleting album rows on the frame has no reported result.

### 4. Wire the on-frame page to native capabilities

- Load only bundled, trusted content into the privileged WebView. Do not load the settings server URL into that WebView.
- Require bridge support for verified bundled origin and top-level sender. If the provider cannot enforce both, retain native settings; do not expose the bridge.
- Allowlist typed actions and validate inputs in Dart. Block network loads, subframes and external navigation. Render user-supplied values as text, not markup.
- Open allowed external links outside the privileged view. Test adapter authorization directly, not just button visibility.
- Reuse native services behind `settings_screen.dart`. Extract dialog/picker logic from the widget where necessary.
- Provide device album selection, settings intents, notification permission and Device Admin consent through narrow operations. Recheck actual permissions after returning from Android.
- Return explicit success, cancelled, denied, unavailable and error results. Cancellation must preserve prior selections.
- Keep permission prompts, reboot confirmation, silent-install consent and local password recovery under native control. The browser must not gain these privileges through HTTP.
- Refresh capabilities on resume without resetting the form. For unsaved changes, Back offers Save, Discard or Cancel.
- Gate: verify every control in the audit is shared, intentionally local, intentionally remote or explicitly deferred.

Status, 29 December 2026: cancelled. The first part worked on the Echo Show 8 with the signed build of `06e7c7c`: the user reported passes for opening the page, typing and saving, the orientation list, and discarding edits with Back. It was then removed, together with the sample album preview from milestone 1 and the `androidx.webkit` library. Commit `06e7c7c` has the code.

### 5. Test, release and retire the duplicate form

- Run service and adapter parity tests: edit in one client, reopen in the other. Include 120-minute sync, disabled albums, unknown sources and credential preservation.
- Verify bridge restrictions, stale revisions, denied permissions, WebView failure, offline recovery and unsaved Back behavior.
- Test upgrade from `v1.12.10` with representative saved settings. Do not use real credentials in fixtures or screenshots.
- Once ready for release testing, bump both version fields before building the dev APK. Verify the exact dev commit on the Echo Show and in a remote browser.
- Add service and browser parity tests to pull-request CI. Require a passing run before merging a settings migration.
- Rehearse recovery after a signed in-place upgrade: disable LAN access, simulate WebView failure, open native settings and restore access without an APK downgrade.
- Make the shared page the Android default only after device sign-off. Keep the full native form through the first default-on release.
- Retire duplicate Android controls in a later release only after the smaller native recovery route passes the same rehearsal. Retain desktop controls.

## First deliverable

One prototype PR: bundled album editor, opt-in Android route, fixture-only saves, native fallback, and an Echo Show test checklist. No source migration, release tag, or change to the default settings page.
