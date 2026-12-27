# Settings parity audit — v1.12.10

Baseline: tag `v1.12.10`, commit `5022ae8`. Scope: the Flutter settings screen, the embedded browser page, and their read/save paths. No app changes.

## Fix first

1. **A browser save can switch the frame away from Device Photos.** The web form has no `device_photos` radio button. Saving with no selected radio sends `active_source: ''` (App Folder on Android). Confirmed in headless Chromium using the released page, a synthetic Device Photos configuration, and a captured save request after changing only Blur borders. Preserve unknown sources unless the user explicitly changes them. Show the current source even when only the frame can edit it.
2. **Auto-sync accepts incompatible values.** Web offers 0–180 minutes; Flutter offers 0–60. Both use five-minute steps. The config setter stores the value without clamping. Flutter passes it directly to a slider with `max: 60`. A saved value of 120 violates the slider constraint in debug builds. Agree on one range and handle existing values without silently shortening the interval.
3. **One editor can undo changes from the other.** Both load a snapshot and save many fields. Flutter saves on Back even if the user changed nothing. The browser also resubmits both remote source configurations, including hidden WebDAV options from its original snapshot. Save only edited fields. Detect conflicts when both editors change the same field.
4. **Sync Now has two meanings.** Flutter saves first. For a configured remote source, that save already requests a sync; the button then requests another. Browser Sync Now uses saved settings without saving edits. It reloads the form two seconds later and can discard an unsaved edit. Define one save-and-sync action that requests exactly one sync. Browser Save and Sync should also check the HTTP response before reporting success.

## Control inventory

| Area | Both screens | Differences / disposition |
|---|---|---|
| Slideshow | Slide duration (10–3600 s, step 10), transition duration (0.5–5 s), blur borders | Transition steps differ: browser 0.1 s; app 0.5 s. Use one definition. |
| Clock and photo info | Show/hide, sizes, four corner positions, script font, resolve location names | Same choices. Flutter localizes most labels; browser labels are fixed English. |
| Display | Orientation, day/night schedule, day and night times, Fri/Sat override, native screen off | Flutter checks Device Admin before allowing native screen off. Browser accepts the setting without checking. Show capability and direct users to the frame when permission is needed. |
| Local photo sources | Default photo folder | Android Device Photos and its album picker are app-only. Desktop custom folder picker is app-only. Browser calls the default option App Folder. Keep OS pickers local; preserve and identify their selections remotely. |
| iCloud | Same stored albums and sync engine | Browser has URL, description, Enabled, Add and Remove. Flutter uses multiline text, inline comments, and a disabled-line marker. Flutter lists invalid links; the browser save routine only filters empty URLs. Use row controls and the same validation in both. |
| Nextcloud / WebDAV | Server/share URL | Only Flutter exposes authentication mode, credentials, certificate override, connection test, folder selection and cached folder counts. Share editable options where appropriate. Do not send stored passwords to the browser just to preserve them. |
| Sync | Interval, timeout (15–120 s, step 15), orphan cleanup, Sync Now, last sync | Flutter limits controls to remote sources and shows detailed progress and per-folder status. Browser shows a photo count and sync status. Resolve the interval and action differences above. |
| Android runtime | Start on boot, keep running, web UI password | Flutter explains keep-alive and can request notification permission. Browser cannot grant it. Only the browser offers Wi-Fi ADB on boot; root is required. Keep forgotten-password recovery on the frame. |
| Updates | Automatic checks and Check for updates | Flutter exposes silent-install opt-in on capable devices. Browser requests an update check; confirmation stays on the frame. Keep that consent boundary. Neither screen offers dev channels. |
| Administration and diagnostics | Installed app version | App: Wi-Fi settings, Android settings, Developer Options, reboot confirmation, Device Admin management, web settings address and About. Browser: photo uploads and log viewing/filtering/copying. These need not be identical. |

## Recommendation

Keep native device actions. Share definitions for settings keys, types, choices, ranges, defaults, labels, visibility and capability requirements. Use a common save/validation service and dedicated editors for composite settings such as album lists. A WebView alone would not fix stale writes or permission handling.

Add parity tests for both directions: edit on the frame and reopen in the browser; edit in the browser and reopen on the frame. Cover Device Photos plus an unrelated save, a disabled album, a 120-minute interval, and credential preservation. Test one sync request per click, denied device permissions, failed saves, and two editors open at once. Maintain an explicit list of intentional app-only and browser-only controls.

## Evidence and limits

- `lib/ui/screens/settings_screen.dart`: `initState`, `_saveSettings`, `_buildSyncTypeSelector`, `_buildSyncIntervalSlider`, `_triggerSync`, and platform-specific controls.
- `lib/infrastructure/services/web_server_service.dart`: settings API read/write handlers and embedded `applyConfig`, `saveSettings`, `syncNow`.
- `lib/infrastructure/services/icloud_album_source_config.dart`, `json_config_service.dart`, and `photo_service.dart`: album representation, stored ranges, and sync execution.
- The Device Photos check exercised browser code with a mocked API, not a live frame. Other findings are from source inspection. No device permissions, credentials or live settings were changed.
