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

## Google Play

- App ID `ai.pmnotes.farhand.android` (can't change once published), target API 36, App Bundle, 64-bit native
  libraries aligned for 16 KB pages.
- 🔑 Google Play developer account (the owner's). A personal account created after 2023-11-13 must run a closed
  test with at least 12 testers for 14 days before production.
- 🔑 Upload key: a keystore on BotDisk, outside the repo, with Play App Signing holding the app signing key.
- 🔑 App Links: once the Play app exists, the Worker serves `/.well-known/assetlinks.json` with the app signing
  certificate's SHA-256 so `https://farhand.pmnotes.ai/pair#…` opens the app.
- Release: `scripts/release-android.sh` builds the signed App Bundle (`app/build/outputs/bundle/release/`) with the
  upload key from `FARHAND_UPLOAD_PROPERTIES`; the user uploads it in Play Console (internal testing first).
- Store listing and Data safety form: drafted from the iOS listing (`docs/app-store.md`).
