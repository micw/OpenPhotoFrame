# Echo Show: album editor prototype

This is a feature-branch test, not a release candidate. It keeps the installed `1.12.10+26` version so the same signed stable APK can replace it. Use the same ABI and signing key. Do not uninstall the app.

1. Push `feature/shared-settings-prototype` to the fork. From the repo, run:

   ```sh
   git push -u origin feature/shared-settings-prototype
   git gh workflow run build-apk.yml --repo ferni7/OpenPhotoFrame --ref feature/shared-settings-prototype
   ```

2. Open the branch run in GitHub Actions. Download its `signed-apks-<commit SHA>` artifact and extract the APK for the frame's ABI.
3. Record the commit SHA, Echo Show model, Fire OS version, ABI and WebView provider/version. `adb shell dumpsys webviewupdate` identifies the current provider on supported devices.
4. Install over the existing app with `adb install -r path/to/matching.apk`. Do not use the debug APK.
5. Open normal settings. Under Android, below automatic updates, tap **Album editor preview**. Verify only two sample albums appear.
6. Paste a long URL, edit its description, toggle Enabled, remove an album and add several rows. Check scrolling and keyboard dismissal.
7. Tap **Test save**. Check the counts against rows with nonblank URLs. Rotate the device if supported; check that draft edits remain.
8. Tap **Back to settings**. Reopen the preview and verify both original samples return. Repeat with Android Back.
9. Turn Wi-Fi off and reopen the preview. Confirm the editor and Back still work. Restore Wi-Fi after testing.
10. Confirm real album settings remain unchanged. Record pass/fail for each step. Do not continue to real saves without device sign-off.

Startup failure: the preview should return to native settings if the provider is missing or its page fails to initialize within five seconds. Test provider/renderer failure on a disposable emulator; do not disable the WebView provider on the Echo Show.

Rollback: install the original signed v1.12.10 APK for the same ABI using `adb install -r`. No release tag or `dev-latest` update is needed.

## Results: 28 December 2026

| Item | Value |
|---|---|
| Commit | `0a0f953c40e0051842cafd9bb2e77c4363ab3fd9` |
| APK | `OpenPhotoFrame-1.12.10-dev-0108-armeabi-v7a.apk` (signed CI build) |
| Model | Echo Show 8 |
| OS | LineageOS (`lineage_crown`), Android 11 |
| ABI | `armeabi-v7a` |
| WebView | `com.android.webview` 146.0.7680.153 |

The user reported these checks as passed:

- The preview opens from the Android section of settings.
- Sample albums can be edited, added and removed, and **Test save** works.
- The original samples return after **Back to settings** and after Android Back.
- The preview opens with Wi-Fi off.

Not yet reported: long URL entry, scrolling and keyboard dismissal, rotation,
and whether real album settings stayed unchanged. Provider and renderer failure
have not been tested on an emulator.
