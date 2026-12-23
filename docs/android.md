# Android client

The Android app is a client only, like the iPhone app: it controls a Mac, it never hosts. It lives in `android/`
and speaks the same protocol (`protocol/README.md`), so the Mac and the Worker treat it like any other client.

## Layout

```
android/
  core/   plain Kotlin/JVM, no Android SDK needed: crypto and identity, invite links, pairing (SAS),
          signed peer messages and their verifier, REST + signaling clients, the client session state machine
          (offer/answer/ICE restart/busy retry/host restart), data-channel builders, HID table, touch interpreter,
          xterm-style terminal buffer. Tests run against protocol/test-vectors.
  app/    Jetpack Compose + Material 3 UI, libwebrtc (io.github.webrtc-sdk:android), Android Keystore storage.
          Included only when an Android SDK is present (settings.gradle.kts).
```

The protobuf code is generated at build time from `protocol/proto` (protobuf-javalite), so there is nothing to
regenerate by hand. Devices register as `PLATFORM_ANDROID` (common.proto 5): **the Worker must be deployed
with that value before an Android device can sign in.**

## Building

Everything Android lives on BotDisk on the Mac mini (the internal disk is nearly full):

```bash
source /Volumes/BotDisk/Android/env.sh     # JAVA_HOME, ANDROID_HOME, GRADLE_USER_HOME, AVD home
cd android
./gradlew :core:test                       # anywhere with a JDK, no SDK needed
./gradlew :app:assembleDebug               # needs local.properties with sdk.dir=$ANDROID_HOME
```

The emulator is `farhand-test` (Android 35, arm64). `adb install app/build/outputs/apk/debug/app-debug.apk`.

## Parity with the iPhone app

| Feature | Android |
|---|---|
| Pairing by QR (scanner) or pasted link, name + ID check, 6-digit code | ✅ written |
| Paired Macs list, online / last seen / no longer paired, rename, forget | ✅ written |
| Screen session: video, trackpad and direct touch, scroll, right click, drag, pinch zoom | ✅ written |
| Keyboard: soft keyboard (TextInput), hardware keyboard (HID), key strip with sticky modifiers, Ctrl as ⌘ | ✅ written |
| Quality, display switching, resolution, privacy screen, reconnect, ICE restart on network change | ✅ written |
| Shared clipboard (Mac → device), send clipboard, paste-as-typing | ✅ written |
| Unlock pill and password prompt | ✅ written (no saved password yet) |
| Terminal (own xterm-style buffer, key row, resize) | ✅ written |
| Require unlock to connect (BiometricPrompt) | ✅ written |
| File transfer both ways (`fh-f`, Downloads/Farhand), get what's copied on the Mac, image clipboard | ✅ written |
| Saved Mac passwords (Keystore key that needs fingerprint/face/screen lock), per-Mac Edit sheet, after-session choice | ✅ written |
| Zoom detail (`SetViewport`): marker read from each frame, area drawn over the last whole frame (TextureViews) | ✅ written, core tested; not yet run against a real Mac |
| Blurred Mac previews on the cards ("Mac Previews"), telemetry ("Share usage data", allowlist knows `android`), "Use HEVC video" (off by default, as on the iPhone) | ✅ emulator-tested (HEVC: colours look brighter against the stand-in host; check on a real Mac before turning it on by default) |

"Written" means it compiles; check the progress log for what has been run on a device.

### Testing on the emulator

Debug builds may use a dev server on `localhost` (cleartext allowed only there, `app/src/debug`). Run `wrangler dev`
on the Mac, `adb reverse tcp:8787 tcp:8787`, and pair with an invite whose server is `http://localhost:8787/api/v1`
(a Debug Mac build or the headless Swift host). Release builds only talk to the official server over HTTPS.

## Distribution: farhand.pmnotes.ai (decided 2026-12-13)

The app ships from the website, like the Mac DMG, not from Google Play (Play needs a new developer account and a
14-day, 12-tester closed test). Play stays possible later (below).

- 🔑 Signing key, made once and kept forever (every update must carry the same signature):
  `/Volumes/BotDisk/Android/keys/release.jks` (alias `farhand`), `release.properties` next to it (`storeFile`,
  `keyAlias`), the password in the login keychain (service `farhand-android-signing`). Back it up off the machine.
  The certificate's SHA-256 is pinned in `android/signing-cert.sha256`; the release script refuses any other.
- Release: `VERSION=<same as the Apple release> [PUBLISH=1] scripts/release-android.sh` from a clean, pushed `main`:
  core tests, `assembleRelease`, apksigner + pin + package/version checks, then uploads
  `downloads/Farhand-<version>-<build>.apk` and then `downloads/android.json` (`latest` + the last 20) to R2.
- The Worker redirects `/downloads/latest.apk` to the newest APK, counts APK downloads like DMGs, and serves
  `/.well-known/assetlinks.json` from `ANDROID_CERT_SHA256` (colon hex, `wrangler.jsonc` vars) so `/pair#…` opens the app.
- The website's Android card links to `/android/`, which has the download button and the install steps (including
  Samsung Auto Blocker).
- Self-update (`data/Updater.kt`, core `SelfUpdate.kt`): Release builds with `BuildConfig.SELF_UPDATE` (default true;
  a store build passes `-Pfarhand.selfUpdate=false` and should drop `REQUEST_INSTALL_PACKAGES`) check
  `android.json` at most every 20 h, show "Farhand x.y.z is available" on the home screen, download from the official
  server only, check size, SHA-256, package, versionCode and that the signing certificates equal the running app's,
  then hand the APK to `PackageInstaller` (one system confirmation; the first time Android asks to allow
  "Install unknown apps" for Farhand). Settings › Check for Updates forces a check.
- Automatic updates: once Farhand is its own installer of record (after its first in-app update) on Android 12+,
  it downloads and verifies an update in the background (`prefetch`, on the home screen) and installs it with no
  prompt (`USER_ACTION_NOT_REQUIRED`) when the app leaves the screen with no session or terminal open
  (`installWhenIdle`, `FarhandApp.openSessions`). Android 8–11, and the first update, ask once.
- Google's developer verification (sideloaded apps from registered developers only) reaches all countries in 2027:
  register the signing certificate with Google's Android developer console before then.

## Google Play

- App ID `ai.pmnotes.farhand.android` (can't change once published), target API 36, App Bundle, 64-bit native
  libraries aligned for 16 KB pages.
- 🔑 Google Play developer account (the owner's). A personal account created after 2023-11-13 must run a closed
  test with at least 12 testers for 14 days before production.
- 🔑 Key: Play App Signing can take the website's signing key ("use existing key"), so Play and website builds
  update each other.
- 🔑 App Links: once the Play app exists, the Worker serves `/.well-known/assetlinks.json` with the app signing
  certificate's SHA-256 so `https://farhand.pmnotes.ai/pair#…` opens the app.
- Release for Play: `scripts/release-android.sh` also builds `Farhand-<version>-<build>-play.aab` (build type `play`:
  `SELF_UPDATE=false`, and `src/play/AndroidManifest.xml` removes `REQUEST_INSTALL_PACKAGES`,
  `UPDATE_PACKAGES_WITHOUT_USER_ACTION` and the installer receiver, which Play's policy wouldn't accept), signed with the
  same key and checked for those. Upload it in Play Console.
- Account (2026-12-17): the restored 2021 account needs identity, phone and trader
  status verification before it can create apps. Created before 2023-11-13, so the 12-tester closed test shouldn't apply.
- Store listing and Data safety form: drafted from the iOS listing (`docs/app-store.md`).


## Play versionCode guard

`android/play-version-code` holds the highest versionCode ever uploaded to Google Play (132 at 0.1.21). `scripts/release-android.sh` refuses a build whose number (the commit count) is not greater. Raise it and commit after each Play upload.
