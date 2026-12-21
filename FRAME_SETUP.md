# Setting up a new photo frame

## 0. Enable ADB

### Frameo frames

Frameo hides Android's own Settings app, so tapping the build number does nothing.
Use Frameo's settings instead:

1. Tap the screen during the slideshow and open **Settings → About**.
2. Turn on **Beta program**. Frameo may update itself first; let it finish.
3. Turn on **ADB access**, which appears once the beta program is on.
4. Connect the frame to the computer with a USB data cable and accept the
   "Allow USB debugging?" prompt on the frame.

On the Pexar PX-110 (Frameo/Lexar variant), installs fail until the vendor install
lock is cleared. See
[FRAMEO.md](FRAMEO.md#vendor-install-lock-rovendorcustom_recover).

### Pexar-app PX-110 (`PF1106S` firmware)

This variant has no Frameo Beta program and no ADB toggle at all, so ADB can't be
turned on from the UI. It needs the MediaTek BootROM route — unlock the bootloader
and flash patched `super`/`vbmeta` with the `ferni7/mtkclient` fork. See
[FRAMEO.md](FRAMEO.md#enabling-adb-via-mediatek-bootrom).

### Other Android devices

Open **Settings → About**, tap **Build number** seven times, then turn on
**USB debugging** under **Developer options**.

## 1. Find the device

```bash
adb devices -l
```

Note the device serial reported by `adb devices`. Use `-s <serial>` in all commands below if multiple devices are connected.

## 2. Install the APK

```bash
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

## 3. Disable the stock frame app (if any)

```bash
adb shell pm list packages -s   # find the stock app package name
adb shell pm disable-user --user 0 net.frameo.frame   # replace with actual package
```

Disabling Frameo removes the Wi-Fi network it saved. Reconnect afterwards:

```bash
adb shell cmd wifi connect-network "YOUR_SSID" wpa2 "YOUR_PASSWORD"
```

## 4. Set Open Photo Frame as default home (auto-starts on boot)

```bash
adb shell cmd package set-home-activity io.github.micw.openphotoframe/.MainActivity
```

## 5. Launch now

```bash
adb shell am start -n io.github.micw.openphotoframe/.MainActivity
```

## Build the APK

```bash
cd android && ./gradlew assembleRelease
```

Output: `build/app/outputs/flutter-apk/app-release.apk`
