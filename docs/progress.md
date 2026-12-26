# Progress

Newest first. Each milestone ends with passing tests. The MVP goal table at the
bottom tracks each acceptance check and the evidence for it.

## Android 0.1.22 sent to Google Play review (2026-12-26) ⏳ in review

- **Sent to Google:** Farhand 0.1.22, build 133, production, full rollout. Release notes: "Fixes terminal crashes and tightens the security of Unlock on Android 9 and 10."
- **Bundle:** `Farhand-0.1.22-133-play.aab`, SHA-256 `3db233d67458632e9db0975182524d11dfe5c8a6d43e56066a0da1cd27c37c73`, built from main `3b37be8` (includes PR 13 and PR 14). Signature, certificate (`android/signing-cert.sha256`) and manifest (no `REQUEST_INSTALL_PACKAGES`, no updater receiver) checked before upload.
- **Play versionCode:** `android/play-version-code` is now 133, the highest uploaded, so the release script refuses any build at or below it.
- **Mac:** not part of this release; it follows separately.
- **Open:** Google's review result.

## Android 0.1.22 release planned (2026-12-26)

- **In it:** the PR 13 and PR 14 fixes (unlock gate, keystore data loss, signaling close/pong, session teardown, recents screenshot, TURN credentials). Android only; the Mac release follows separately.
- **Build number:** this note is the commit that takes `main` past versionCode 132 (0.1.21 on Play), so the `android/play-version-code` guard lets the build through.

## Android submitted to Google Play (2026-12-22) ⏳ in review

- **Sent to Google for review:** app "Farhand: Remote for Mac" (`ai.pmnotes.farhand.android`), production track, 178 countries, **0.1.21 build 132**. Managed publishing is off, so it goes live when Google approves it.
- **Bundle:** the `play` build type (no self-updater, no install permission; `scripts/release-android.sh` builds it), `Farhand-0.1.21-132-play.aab`, SHA-256 `6204753e6125d3c6019c7927126eb2d71e67c0bfd1c79be97417aa4fa8cd02d1`.
- **Signing:** Play App Signing with the same key as the website APK, exported with Google's PEPK tool. Play shows the certificate `32:85:3F:…:3F:47`, which is `android/signing-cert.sha256`, so website and Play installs update each other.
- **Launcher icon:** the real Farhand mark (the teal hand in a ring) as an adaptive icon with a monochrome layer, replacing the placeholder (`scripts/make-android-icons.swift`).
- **Listing:** content rating Everyone / PEGI 3, target audience 18+, icon, feature graphic and phone, 7-inch and 10-inch tablet screenshots (made-up data).
- **Evidence:** `scripts/test-all.sh` passed with zero warnings on bab46a4 (189 Worker tests, all Swift suites, both Apple apps, the Android build); the bundle's signature and certificate were checked and its manifest has neither `REQUEST_INSTALL_PACKAGES` nor the updater's receiver; the launcher icon was looked at on the emulator.
- **Open:** Google's review result.

## Release 0.1.21: Mac, iPhone, Android (2026-12-16) ✅ published

- **From c0bbab8**, build 128, the same version on every platform (Android was at 0.1.20, the Apple apps at 0.1.19).
- **Mac:** `release-mac.sh` published ZIP, DMG, `releases.json` and the signed appcast; `/downloads/latest.dmg` redirects to `Farhand-0.1.21.dmg`, the appcast lists 0.1.21.
- **iPhone:** `release-ios.sh` uploaded 0.1.21 (128) to TestFlight (Internal). Not submitted for review: the build already in App Review stays as it is. The usual WebRTC dSYM warning.
- **Android:** `release-android.sh` published `Farhand-0.1.21-128.apk` and `android.json` (latest 0.1.21); installed copies update themselves.
- **In it:** the apps report "sim", "emu" and "vm" on simulators, emulators and virtual Macs, so test runs stay out of the numbers. The Worker (deployed earlier today, 5cc451c9) needed no new deploy.
- **Before it:** `scripts/test-all.sh` passed on c0bbab8. No VM suite or UX tour this time.

## Telemetry: simulators, emulators, VMs and App Review no longer count as users (2026-12-16)

- **Found on the dashboard:** "Android 0.1.20: 5 devices" were all the Android emulator (`sdk_gphone64_arm64`) running the published APK; two "iPhone 0.1.19" devices registered from AS714 (Apple: App Review); "6 active Macs" was 3 Macs counted under both 0.1.18 and 0.1.19 after updating; "29 new devices" counted Debug, Simulator and store-screenshot runs. Only the version was checked (`isUserBuild`), and a published build on a test device passes that.
- **Worker:** `devices.test_device` (migration 0006, sticky): a test or Debug version, the new "sim"/"emu"/"vm" versions, a simulator or emulator name, or a first registration from Apple's networks. `productCtx` treats it like a test build (dev channel, no device_days, no counters); the hourly job deletes its existing activity rows (`purgeTestDeviceDays`). Version counts take each device once at its newest version; "new devices" counts users' devices only.
- **Apps:** a Release build reports "sim" on the iOS Simulator and "vm" in a virtual Mac (`AppVersion.environment`), Android "emu" on the emulator (`ReportedVersion`). They take effect from the next release; the Worker already catches the old builds by name and network.
- **Not fixable after the fact:** Analytics Engine points already written and anonymous daily counters (quality histograms, the 2 iPhone hangs) can't be attributed to a device; the emulators had no sessions, so session numbers weren't touched.
- **Tests:** Worker 189 (new: each kind of test device stays out for good, an existing user on Apple's network stays in, the purge, the version double count), FarhandCore `AppVersionTests`, Android `ReportedVersionTest`; `scripts/test-all.sh` passed.

## Website: screenshots reshot, iPhone fixes (2026-12-14) ⏳ not deployed

- **Reshot with plain Mac names:** the Your Macs window with screen previews, a Mac controlling another Mac (test VM against a headless demo host), the iPhone home, pairing and terminal, and the Android home, Mac settings and terminal.
- **Fixed:** the "you're on a phone" note on `/mac/` is gone; screenshots stack on phones again.
- **For screenshots (Debug builds):** `-FarhandDemoPreviews <folder>` (Mac) and `FARHAND_DEMO_PREVIEWS` (iOS) give the demo Macs previews.

## Website: a clean home page and a page per platform (2026-12-14) ✅ deployed (b65c070, live pages checked)

- **Home:** centred hero with a looping HTML/CSS demo (a tap on the phone ticks a box on the Mac), six small animated scenes, a card per platform, the connection diagram and the FAQ. The long feature lists and gesture tables moved off it.
- **Review (Opus, 2026-12-14):** app mockups redrawn from the real screens, no DMG links for phones, install help beside the Android button, Android tablets detected (emulated only), and smaller fixes to contrast, motion, the diagram and structured data.
- **Downloads by device:** the home page offers the Mac, Android or iPhone choice from the browser's user agent (Mac without script); checked as Mac, iPhone, iPad, Android and Windows.
- **New:** `/mac/` and `/ios/`, and a full gallery on `/android/`, each with screenshots (made-up data), setup steps, downloads and links. Sitemap, `llms.txt` and the page-view counter know the new pages.
- **Evidence:** every page at 390 px and 1280 px against a local server: no broken images, no sideways scrolling, no unlabeled buttons.

## Website: app screenshots on the site (2026-12-14) ✅ deployed (b65c070, live pages checked)

- **Added:** a "Farhand on Mac, iPhone and Android" section: captures of the apps with made-up Macs and files (`site/assets/shots/`, WebP), and the Mac menu drawn in HTML. The Android page shows the app beside the download button. Screenshot URLs are in the structured data and the sitemap.
- **Drawn in code:** the hero (Mac desktop and iPhone session) and the Android page's session are vector copies (`scripts/site/ui-replicas.py` → `site/assets/ui/`), compared by eye with the captures.
- **Sources:** Mac from `scripts/ux-tour.sh`, Android from the emulator store shots, iPhone home from a Simulator with `-FarhandDemoMacs` (names changed for the capture only).

## Website: UX and marketing pass (2026-12-14) ✅ deployed (b65c070, live pages checked)

- **Changed:** hero leads with Mac and Android downloads (iPhone marked as coming), new "Your Mac, wherever you are" section, features in three groups, closing call to action, a footer on every page, a phone menu, the GitHub link, three more FAQ entries (also in the FAQ structured data), search titles and descriptions, a new social preview image (`scripts/site/render-og.sh`), and less empty space on the inner pages.
- **Evidence:** checked in the browser pane at 1280×900 and 375×812 against a local server with the live release lists.

## Android ships from the website, signed and self-updating (2026-12-13) ⏳ not published yet

- **Decided:** Android is distributed as a signed APK from farhand.pmnotes.ai (`/android/`, `/downloads/latest.apk`), not Google Play (a new Play account needs a 14-day, 12-tester closed test). Release signing key created on BotDisk with the user's OK; certificate `32:85:3F:…:3F:47` pinned in `android/signing-cert.sha256` and in the Worker's `ANDROID_CERT_SHA256` (assetlinks.json).
- **Added:** `scripts/release-android.sh` (core tests, `assembleRelease`, apksigner + pin + package/version checks, `PUBLISH=1` uploads APK then `android.json`); self-update (`Updater`: daily check, size + SHA-256 + package + version + certificate checks, PackageInstaller; silent on Android 12+ once Farhand is its own installer, never during a session); Worker `latest.apk`, APK counting, assetlinks; site Android card and install guide (Samsung Auto Blocker).
- **Fixed in the release build:** R8 removed `org.jni_zero` (crash on every connect); `UPDATE_PACKAGES_WITHOUT_USER_ACTION` was missing (silent updates asked).
- **Evidence (emulator, release build 0.1.20-153):** pairing, session, terminal, QR scanner; update banner, first update asks once, later updates install silently and never while a session is open (against a local server, test-only build). Phone, Pixel Tablet and Pixel Fold retests of the movable toolbar, tablet-width Settings/Add a Mac and the After-session list pass. Worker vitest 178 passed; `:core:test` passed.
- **Known:** HEVC on Android washes out light greys (setting experimental, off). Not tried on a real Android device.

## Android client: every iPhone feature, emulator end to end (2026-12-13) ⏳ not yet against the real Mac app

- **Added:** zoom detail (core `ZoomDetail`/`ZoomDetailController`/`ViewportMarker`, checked against `viewport_marker` vectors; app `VideoRouter` + TextureViews), blurred Mac previews on the cards, telemetry (`TelemetryClient`, `session_quality`/`session_video`, "Share usage data"; `events.json` and the Swift telemetry enums now list `android`), "Use HEVC video" (off by default). Debug builds may use a dev server on localhost.
- **Fixed after the first emulator run:** crashes on Scan Code and Send Files (fragment 1.2.5 from biometric), doubled letters on fast typing (now a direct IME connection), Ctrl+C left C held, key-strip modifiers ignored by typed letters and hardware keys, cropped picture, dark status bar icons in sessions, cards stuck on "Checking…", terminal rotation crash, diagonal two-finger drags read as pinches, preview shown only after restart, sideways scanner.
- **Evidence (emulator, Pixel 7 / Android 35, against `wrangler dev` and the headless Swift host):** pairing with the 6-digit code, video fitted in portrait and landscape, pinch zoom, tap/move/right click/scroll, fast typing once in session and terminal, Ctrl+C and ⌘C, clipboard Mac → phone, Get What's Copied, Send Files (content matches), terminal, lock pill and unlock, saved Mac password with a fingerprint, "Require unlock to connect", Edit sheet, card preview, telemetry batch 202 and preference 204. `:core:test` 25 passed; `:app:assembleDebug` with no `e:` lines.
- **Not yet run:** the real Mac app (the test VM didn't fit in memory), so zoom detail, the privacy screen and the after-session choice are untested; HEVC colours looked brighter against the stand-in host (off by default).
- **Google Play:** the old developer account was closed for inactivity in 2021; a support request to reopen it was sent 2026-12-13.

## Android client started (2026-12-13) ⏳ not tested against a real Mac yet

- **What exists** (`android/`, `docs/android.md`): `core` (plain Kotlin: identity, pairing with the bound ceremony and SAS, signed peer messages and their verifier, REST and signaling clients, trust store, session state machine, touch interpreter, terminal emulator, file transfer with `HostFileGate`) and `app` (Compose + Material 3: home with per-Mac menu and Edit sheet, QR/link pairing, session screen with zoom/pan, key strip, unlock with saved passwords behind biometrics, privacy screen, display/quality/resolution, clipboard and files, terminal, settings). Protocol gains `PLATFORM_ANDROID = 5` (Worker, Swift enum, Worker test).
- **Evidence:** `:core:test` 20 passed (protocol test vectors incl. pairing SAS "475344"). `:app:assembleDebug` on the Mac mini (tooling on BotDisk) with no `e:`/`w:` lines at 0d0b835 (before the release signing config); APK targets API 36 and passes the 16 KB page-size check. Emulator (Pixel 7, Android 35): installs, launches, empty home in light and dark, Settings, Add a Mac rejects a bad link.
- **Not yet:** pairing and sessions need the Worker deployed with `PLATFORM_ANDROID`; zoom detail, card snapshots, telemetry and HEVC are still to do. Google Play: release script and upload-key setup written (`scripts/release-android.sh`, docs/setup.md 🔑), no Play account or key yet.

## App Store preparation for the iPhone app (2026-12-11) ⏳ not run on a Mac yet

- **Support page** `site/support/` (contact through GitHub issues and private vulnerability reports, setup steps, common problems), linked from the site's and the privacy page's footers. Checked in Chromium at 1280 px and 375 px. Goes live with the next `scripts/deploy-worker.sh`.
- **Privacy policy:** "Your rights" said removing or deleting the app deletes a device's record and security events. Neither is true: no app calls `DELETE /api/v1/device`, a revoke only ends the pairing, and security events keep their 30 days with the device ID cleared. It now says what happens (automatic deletion after 400 days unseen, 30 if never paired) and how to ask for sooner deletion.
- **Screenshots and review video:** `scripts/store-shots.sh` + UI test `FarhandStoreShots` (see `docs/app-store.md`). Not run yet: this was written in a Linux container without Xcode, so the Simulator device type names and the UI test still need a first run on the Mac.
- **Review notes** in `docs/app-store.md`. The Mac app stays on Developer ID (decided 2026-12-11).

## After 0.1.18 (not released yet)

- **About window (user feedback: "ugly"):** the standard panel showed the whole license file as scrolling credits. Now it's icon, name, "Version 0.1.18" (no build number), copyright, and one centered line: Website · Acknowledgements (opens ThirdPartyNotices.txt). `scripts/ux-tour.sh` shoots it (`-FarhandDemoWindows about`). Built with 0 warnings; not yet seen on screen.

- **Open iPhone Duo (user photo, 2026-12-10: "not working well"):** the picture had black bars on both sides and the "↔ Direct" badge sat in the screen's rounded corner, over the Mac's clock. Cause of the bars: Fit chose by shape first, and the Duo (about 1.42:1) is closest to 4:3, so on a Mac that also lists 1024×768 at 1x it got that mode (1024 px across a 2853 px screen, soft). Fit now considers only modes with at least 70% of the pixels it wants (or of the display's widest mode, if that has fewer), falling back to all (`ResolutionChoice.minFitSharpness`; `testFitSkipsLowResolutionModesOfAnotherShape`: a MacBook-style list gives 1470×956 HiDPI instead of 1024×768 at 1x). The iPhone's route badge is now inset from the corners and fades 4 s after the route appears or changes. The host Mac wasn't this one, so its mode list is inferred from the photo; not yet seen on the Duo (the Simulator panel wasn't approved).

- **Richer session telemetry (2026-12-10):** new event `session_video`, sent by both ends after a screen session, next to `session_quality` (which has no Analytics Engine columns left). It says how the picture fitted the viewer's screen: view size, shape and scale, the Mac display's size, the resolution choice, and the median share of the screen left empty (the open Duo's black bars would read about 6 %). It also says how smooth the picture was: freezes and frozen seconds, packet loss, keyframe requests, the 5th-percentile frame rate, jitter buffer and encode time, size changes, rotations and folds. Plus what held the host's encoder back (bandwidth or CPU, and for what share of the session). Worker: allowlist, daily counters, a "Picture" card on `/admin`, and a test that every event fits in 20 blobs and 20 doubles. Privacy page and `docs/telemetry.md` list the fields. Tests: FarhandCore `testSessionVideoForTheDuo`, `testSessionVideoOnTheHost`; Worker 175 passed. A Worker that doesn't know the event yet drops it on its own and keeps the rest of the batch, so deploy the Worker with or before the apps.

- **Tried on the iPhone Duo simulator against the VM host (2026-12-10):** paired, Fit Screen, real session. Open (951×669 pt): the VM lists only 1x modes, so Fit took 1344×1008 (4:3) with thin side bars, like the user's photo; picture and bar centred. Closed mid-session, held upright: the outer screen reports an 84 pt column down the right (the camera), which the session kept clear of, so the picture and bar sat off centre with a fifth of the width unused. In portrait the session now ignores side insets (the picture sits mid-screen, away from the camera; `SessionView.portrait`), also for the connecting and ended cards; landscape keeps clear of them. Checked after the change: closed upright uses the full width, centred; open unchanged. Sheets survive unfolding (Settings stayed open). The route badge wasn't seen (the VM is on the same network, where it hides).

## Release 0.1.19 (2026-12-10)

- **Mac 0.1.19 (build 118)** published with `release-mac.sh` (notarized, stapled, Sparkle-signed); `/downloads/latest.dmg` redirects to Farhand-0.1.19.dmg.
- **iOS 0.1.19** uploaded with `release-ios.sh` (TestFlight Internal after processing; the usual WebRTC dSYM warning).
- **Worker + site** deployed first (version 15f7b671, 175 tests): `session_video` allowlist and counters, the `/admin` Picture card, privacy page fields.
- **In it:** Fit skips low-resolution modes of another shape (the open iPhone Duo's black bars and soft picture); the iPhone route badge clears the corners and fades after 4 s; the session uses the full width in portrait (closed Duo); About with icon, copyright and links; `session_video` telemetry.
- **Before release:** test-all passed (both apps 0 warnings). The Duo layout was checked on the iPhone Duo simulator against the VM host; no full VM suite or UX tour this time. Still to check on a real Duo: the sharp Fit mode and the badge.

## Release 0.1.18 (2026-12-09)

- **Mac 0.1.18 (build 113)** published with `release-mac.sh` (notarized, stapled, Sparkle-signed); `/downloads/latest.dmg` redirects to Farhand-0.1.18.dmg.
- **iOS 0.1.18** uploaded with `release-ios.sh` (TestFlight Internal after processing).
- **Worker + site** deployed (version 591ff18f, 173 tests): the site names Sharing › "Open a terminal".
- **In it:** "That Mac is busy" retried instead of failing; Debug builds report on the dev channel; short labels and no explanations on the iPhone (Edit sheet, Settings) and the Mac (Settings: one fixed size, new Sharing tab); the iPhone's own name (Settings › Name, sent to Macs in each session); About shows only the version.
- **Before release:** test-all passed; VM end to end all suites passed; UX tour reviewed (see the entries below).

## Telemetry: published builds only, a dev channel, and "That Mac is busy" (2026-12-09)

User request after the telemetry review (28 install IDs but 2–3 people: 22 iPhone IDs were Debug or simulator builds reporting 0.1.0, 26 Macs were "test" runs from 27 Nov): builds that weren't published or sent to TestFlight shouldn't pollute the numbers, but dev builds may report on a separate channel to test telemetry. Then: find bugs that are still active.

- **Apps:** Debug builds report `app_version` "dev" (`AppVersion.isDebugBuild`). Published builds (Developer ID, TestFlight) are Release and unchanged.
- **Worker:** `isUserBuild` (analytics.ts): "test", "dev", malformed versions and versions not in the published `releases.json` aren't users. Their devices get no device_days, no product Analytics Engine points and no product counters (device_registered, pair, sessions). Their telemetry goes to the **dev channel**: dataset `farhand_events_dev` (binding `EVENTS_DEV`, same layout) and `dev:<metric>` daily counters with the version as `dev`; their crash reports are counted (`dev:diagnostic`), not stored. Before, unpublished versions were counted under `other`. Devices still register, pair and connect; the security log still records them. Without a readable release list every plausible version counts, as before. Rows already stored are unchanged.
- **Bug: "That Mac is busy."** The iPhone's metrics showed 9 failures with that text since 27 Nov, the last at 18:54 today, each right after the app came back from the background, followed by a successful automatic retry 2 s later. The only "busy" a host sends is its offer throttle (at least 1 s apart, 6 a minute): the restart and the new connection landed too close together. The client now waits 1.5 s and tries again (twice at most) before failing, shows the host's reason if it still fails ("Too many connection attempts…"), and reports it as `host_busy` (new error code, appended to events.json) instead of `other`, which is where the unexplained iOS `other` errors came from.
- **Checked, not a bug:** capture stopping on every lock, unlock and display wake (`-3815`, 5 times today on this Mac) restarts in 0.3–0.6 s and keeps zoom detail (the client asks for its area again). Still counted as `capture_restarted`.
- **Shorter explanations (user feedback, "reduce the mansplanations"):** the iPhone's Edit… sheet keeps one short footer under Name ("Only on this iPhone."), one under Unlock, and under When a Session Ends only a line when that Mac won't do what's picked (older Farhand, or Leave refused). The This Mac Only and Sessions footers are gone, and so is the long note under the Mac client's After a Session. Labels and choices got shorter too ("act like a human"): Tap Opens Screen/Terminal; After a Session › Mac: As It Was, Lock, Lock, Screen Off, Leave As Is; If Disconnected: Ask, Reconnect, Close; For This Mac: Clipboard, Ctrl as ⌘, Relay Only, Face ID, each Default (On/Off), On or Off; Start With: Quality, Resolution (Native, Fit Screen), Hide Screen (Off, Frosted, Dark); Password Saved/None. The iPhone Settings got the same: Require Face ID, Mac Previews, Relay Only, HEVC Video, Device ID; the Clipboard and Advanced footers are gone, Security says something only without a passcode, and Privacy says "Anonymous. Never your screen or what you type." About is just Version (no build number) and Third-Party Notices; the device ID still shows where it matters, when pairing.
- **The iPhone's name:** iOS gives apps only "iPhone", so that is what every Mac showed. Settings ▸ Name now sets it (blank = the system's), and each new session's signed offer carries it (`SessionOptions.client_name`, field 7), so a Mac with this build renames the device in its list (`testHostTakesTheClientsNewName`: sanitized, saved in the trust store). Older Macs keep the old name until updated.
- **Website:** six new feature cards for what shipped since the site was written (files and clipboard, hiding the Mac's screen, Unlock, waking the Mac and locking it again, every display and resolution, sharp zoom). Get Farhand shows only the latest Mac version, with "Older versions" linking to a new /releases/ page that lists them all (checked in a local preview against the live releases.json: 1 row + link; archive 16 rows).
- **Mac Settings, cleaner (user feedback: "a lot of stupid explanations", "the window resizes with every tab"):** one fixed window size (540×500, a longer tab scrolls) instead of sizing to each tab. A new Sharing tab holds what devices may do, as short switches under "Devices can" (Open a terminal, Send and receive files, Use the clipboard, Change the resolution, Hide the screen, Leave it unlocked after a session), then Block keyboard and mouse while hidden and Notify when a device connects. General keeps Open at login, Keep awake while sharing, Router port mapping, Emergency stop (its explanation is a tooltip) and Updates (version without build number). Controlling: Share clipboard, After a session, Mac previews; Advanced: Relay only, HEVC video. Every explanatory line is gone except one short privacy footer. Built with 0 warnings. `scripts/ux-tour.sh` shot all five tabs in light and dark (the tour now includes Sharing): one window size throughout, Devices scrolls; menu text checks 11 states × 2 appearances passed.
- **VM end to end before 0.1.18 (`scripts/e2e-vm.sh run --suite all`, logs in docs/evidence/e2e/20261209-222055):** Mac client 16/16, probes 11/11, iOS Simulator pair/control/terminal/revoke passed, packet loss 2/2 (H265 kept decoding at 2 % loss, 0 dropped), display asleep and locked 7/7 (display off again 5.6 s after the end; Leave keeps it on). pairing_ms=1746.
- **Tests:** Worker 173/173 (dev and test devices left out; a never-published build's telemetry lands on the dev channel and its crash report isn't stored; the version-key test expects unpublished versions off the user rows). `AppVersionTests.testDebugBuildsReportDev`, `LoopbackTests.testBusyHostIsRetried` (a second connection inside the host's 1 s goes live after one retry), `testBusyRejectSaysWhy`.

## Release 0.1.17 (2026-12-09)

- **Released:** Mac 0.1.17 (104) from cf64836: notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to `Farhand-0.1.17.dmg`. iOS 0.1.17 uploaded with `scripts/release-ios.sh` (TestFlight Internal after processing). Worker deployed earlier the same day from c93d9f4 (version 72cf545a, 171/171 tests, smoke test passed; only regenerated protobuf code changed).
- **0.1.16:** the iOS build (from c93d9f4) reached App Store Connect; the Mac release stopped at notarization because a Farhand session had relocked this Mac (the default after-session choice puts a locked Mac back locked), so `notarytool` couldn't read `farhand-notary`. Nothing was published for the Mac; 0.1.17 supersedes it.
- **This Mac's host:** updated by Sparkle from 0.1.13 to 0.1.17 (overdue check, staged, installed on quit; Developer ID team WM5L4JJN9A). 0.1.13's 1920 px phone cap was the main cause of the Duo blur.
- **In it:** the iPhone chooses what the Mac does after a session, and Fit This Screen for the iPhone Duo (below).

## Fit This Screen on an iPhone Duo (2026-12-09)

User feedback from an open iPhone Duo controlling this Mac mini (5K Studio Display): still blurry, and "Fit This Screen" should do the math for the Duo.

- **Why it was blurry:** this Mac's host was still 0.1.13 (Sparkle's daily check hadn't come round since 0.1.14 shipped that morning). Its log shows `capture started 1920x1080`: 0.1.13 capped Auto at 1920 px wide for phones, so the 5K screen reached the Duo at 37.5%. 0.1.14 removed the cap and added zoom detail.
- **Fit on a large 3x screen:** Fit aimed for a Mac desktop as wide as the device in points, which a HiDPI mode draws with 2 pixels per point; a 3x screen then enlarged it 1.5 times. On a screen at least 520 pt on its short side with more than 2 pixels per point (an open Duo), Fit now aims for 1.5 times the width, so the Mac's HiDPI pixels match the screen's (`ResolutionChoice.fitTargetWidth`). Phones (including the closed Duo) and iPads (2x) pick as before.
- **Fit follows the screen:** opening or closing the Duo, rotating, or resizing an iPad window mid-session asks for the new fit 1 s after the size settles (it only fitted when the display list arrived).
- **Tests:** `ResolutionChoiceTests.testFitOnALargeThreeTimesScreenMatchesItsPixels` (Duo open 951×669 pt @3x → 1280×720 on a Studio Display list instead of 1024×576; same size @2x, phones and the closed Duo 678×466 unchanged), `ClientToHostInputTests.testFitFollowsTheScreenWhenItChangesSize` (a 4:3 window → an open Duo: waits, then asks for the new fit). Duo screen sizes measured on the iOS 27.3 simulator runtime (installed for this; 27.2 refuses the device type): inner 2007×2853 px, outer 1398×2034 px, both exactly 3x. Not yet checked in a live session on the device.

## The iPhone chooses what the Mac does after a session (2026-12-09)

User feedback on 0.1.15: what happens when a session ends should be set on the iPhone, not the Mac. The user chose to keep the Mac owner's veto on leaving it unlocked.

- **Protocol:** `SessionOptions.after_session` (`RESTORE` default, `LOCK`, `LOCK_DISPLAY_OFF`, `LEAVE`); `HostFeatures.after_session` and `after_session_leave` (README §6, After a session). An unknown value restores. Hosts up to 0.1.15 ignore it and follow their own switch.
- **Host:** `DisplayStateRestorer.plan` follows the device's choice; `LEAVE` only when the owner allows it, else restore. Someone using the Mac's own keyboard or mouse still wins over every choice. The Mac's "Put this Mac back as it was after a session" is replaced by "Let devices leave this Mac unlocked after a session" (General, default on, `HostSetting.leaveAfterSession`, ignores injected clicks; changing it re-sends HostFeatures).
- **iPhone:** Edit… › When a Session Ends: The Mac (Put It Back as It Was / Lock the Mac / Lock and Turn Display Off / Leave It as It Is) above If the Connection Drops; the explanation-only After a Session section is gone. The footer says when the Mac's Farhand is older or its owner refuses Leave (from the last session's HostFeatures). **Mac client:** Settings › Controlling › After a Session, one choice for every Mac.
- **Evidence:** FarhandHost 149 tests (6 new: Lock, Lock and display off, Leave allowed, owner veto turns Leave into restore, local use wins over Lock, the plan table incl. an unknown value); FarhandClient 134 (2 new: per-Mac/general fallback and Forget, host support from features); protocol vectors 318/318; both apps 0 warnings. Simulator: the new section and its four choices; picking Lock stores `client.afterSession.<id>` = 1.
- **VM (real Mac app):** sleep suite 7/7 (run 20261209-162218), new test07: the device chose Leave, HostFeatures said `after_session` and `after_session_leave`, and the display found asleep stayed on after End (VNC brightness 106; test05's default turns it off). Same code, `--suite all` (20261209-161028): Mac client 16/16, probes 11/11, iOS XCUITest passed, loss 2/2; its sleep suite stopped at pairing on the local Worker's token rate limit (HTTP 429 after the long run), then passed alone. `scripts/test-all.sh` green.
- **Not exercised:** on a real iPhone and Mac; the veto end to end (unit-tested; the switch can't be flipped from the test agent by design).

## Release 0.1.15 (2026-12-09)

- **Released:** Mac 0.1.15 (100) from 84ffe30: notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to `Farhand-0.1.15.dmg`. Installed Macs get it through Sparkle once idle. iOS 0.1.15 (100) uploaded to App Store Connect with `scripts/release-ios.sh` (TestFlight Internal after processing; the usual missing WebRTC dSYM warning). No Worker change.
- **First attempt:** the Mac locked itself during the build, so notarization couldn't read `farhand-notary`; nothing was published. The second run kept the display awake with `caffeinate -d -i -u` for the duration.
- **In it:** the iPhone's ⋯ menu with Edit… and per-Mac client behaviour, Reconnect on the ended card, and Paired Macs gone from Settings (below).

## iPhone home: a ⋯ menu with Edit… per Mac (2026-12-09)

User feedback: the chevron on each Mac's card was confusing; they expected a "more" button with the Mac's options.

- **Card:** the chevron is now a ⋯ menu: Connect, Open Terminal, Edit…, Forget… (asks first; it used to forget at once from the long-press menu, which now shows the same items). Tapping the card still connects; the terminal button stays.
- **Edit… (sheet, titled with the Mac's name):** a name for the Mac on this iPhone only (`MacPreferences`, `client.name.<hostID>`, trimmed, 60 characters; empty goes back to the Mac's own, which the footer shows); the quality, resolution and privacy screen each session starts with (quality is now remembered per Mac, also when changed in a session, `client.quality.<hostID>`); the saved unlock password with Forget; the Mac's device ID and pairing date; Forget This Mac. What the Mac does after a session (lock again, display off, notifications) stays the Mac owner's setting and is only explained here. Forget now also clears the name, quality and resolution kept for that Mac.
- **Per-Mac client behaviour (Edit…):** Connecting: what tapping the card does (screen or Terminal; the card says which) and what an unexpected disconnect does (Show Reconnect, the default; Reconnect Automatically, 3 tries after 1, 3 and 8 s; Go Back to Your Macs). Only errors and failures count: a session ended on purpose (either side, the Mac's hotkey, revoke, pause, another session) never reconnects by itself. The ended card now always has Reconnect next to Close (`RemoteSessionModel.restart()`). This Mac Only: Share Clipboard, Use Ctrl as ⌘, Always Use Relay and Require Face ID to Connect can each be Same as Settings, On or Off for one Mac (`MacPreferences.Option`); changing Face ID either way asks for Face ID first, like the global switch.
- **Settings:** the Paired Macs section is gone from the iPhone's Settings (user feedback: it doesn't belong there); each Mac's card and its ⋯ menu are where Macs are managed.
- **Evidence:** Simulator (iPhone 18 Pro, Debug `-FarhandDemoMacs`): the ⋯ menu, the sheet, Settings without Paired Macs, renaming a card ("Work MacBook" shown right away), Forget's confirmation. FarhandClient 132 tests (9 new: names, quality and Forget; per-Mac options; only unexpected ends reconnect and attempts stop; a reconnect builds a fresh session; Go Back asks the screen to close; restart only from an ended session); the card switching to "Tap to open Terminal". Mac and iOS apps build with 0 warnings.
- **Regression (VM, run 20261209-111040, all suites on fc68776):** Mac client 16/16, probes 11/11, iOS Simulator client XCUITest passed (`testPairControlTerminalRevoke`: pair, control, clipboard, terminal from the card button, revoke), packet loss 2/2, display asleep and locked 6/6.
- **Not exercised:** on an iPhone; a real dropped connection (reconnect behaviour is unit-tested); names are per device, and the Mac client's Your Macs window has no way to set one yet.

## Release 0.1.14 (2026-12-09)

- **Released:** Mac 0.1.14 (97) from 86424da: notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to `Farhand-0.1.14.dmg`. Installed Macs get it through Sparkle once idle. iOS 0.1.14 (97) uploaded to App Store Connect with `scripts/release-ios.sh` (TestFlight Internal after processing; the usual missing WebRTC dSYM warning). Worker and site deployed the same day (version 3276404f; no migration; smoke test passed).
- **First attempt:** both releases failed while this Mac was locked (`notarytool` couldn't read `farhand-notary`; the iOS upload reported expired account credentials). Nothing was published; both went through unchanged once it was unlocked.
- **In it:** zoom detail, native-pixel streams up to 4096 wide, the resolution-restore fixes, error-end reasons and the movable iPhone toolbar (below).

## Zoom detail: the zoomed-in area at the display's own pixels (2026-12-09)

Follow-up to the ultrawide feedback: even at 4096 px wide, a 5120×1440 or 6K display is streamed below its own pixels, so zooming far in still blurred text.

- **What:** zoomed in on a display with more pixels than the stream carries there, the client asks the host to stream just the area around the view (`SetViewport`/`ViewportApplied`, ChannelMessage 25/35, `HostFeatures.viewport = 7`; 5 new vectors plus a `viewport_marker` section, 318 checks). The host crops with ScreenCaptureKit `sourceRect` and writes the area's generation into 16 extra rows at the bottom of each frame; the client reads that marker and draws the area over the last whole frame. Input is unchanged (always the whole display).
- **A secondary path, off unless it helps:** it starts only when the zoom gains ≥ 1.25× real detail (stops below 1.1×), so a display already streamed at its own pixels never uses it. Any doubt goes back to the whole display for the rest of the session: no `screenRect` on frames, no area frame within 1.5 s (host) or 2 s after the answer / 5 s without one (client), a capture restart, a quality or resolution change. Frames are only drawn as an area when the marker and size both match; an unmarked frame of another shape is skipped while an area is asked for. Telemetry `zoom_detail`, `zoom_detail_fallback`.
- **Review:** a second independent review of the feature found 13 issues (3 high), all fixed with tests: an area frame could be drawn as the whole display if its marker was unknown; a reused generation (after 255) could place a frame at an old area; the host reset its gate off the capture queue; pans changed the frame size by a point (encoder resets) and the area match tolerated one point; narrow areas could be refused for rounding; mid-restart requests went unanswered; the strip wasn't counted in the pixel limit; a resolution change kept an area measured in the old mode's points; a fast pan dropped frames of the area just left.
- **Evidence:** VM end to end (`scripts/e2e-vm.sh run --suite mac`, run 20261209-010444, 16/16): Low quality whole frame 1280×720; area 0.5×0.4 of the display at its own 960×432 (+16 marker rows); first area frame 115 ms after the request; a text edge lands on row 216 in the area (expected 216.0) and 324 after a pan (expected 324.0), whole frame row 359 (expected 358.7); every area frame marked; the whole display back on zoom-out. ScreenCaptureKit's `screenRect` matched `sourceRect` exactly. Unit tests: marker round trip through a real H.264 encode/decode (loopback), marker read under noise, planner (stable size over 40 pans, pixel limit with the strip, narrow areas), gate (8+), renderer placement on Metal offscreen and classification, controller timing. `scripts/test-all.sh` green (318 vectors, Worker 171, Core 260 / Client 123 / Host 143, live Swift↔Worker test, both apps 0 warnings).
- **Not exercised:** a real 32:9 or 6K monitor, Retina/scaled modes (VM is 1:1), a second display with a non-zero origin (unit-tested only), an iPhone decoding area frames (Simulator can't reach a host; the Mac client path is the VM test's FarhandCore client plus the shared renderer).

## Big-monitor feedback, telemetry fixes and a movable iPhone toolbar (2026-12-09)

User feedback: on a 32:9 ultrawide, zoomed text was pixelated; "The Mac's Own" left the monitor at the "Fit This Screen" 1024×768 mode; one session ended with "Session ended by an error".

- **Telemetry (30 days, read 2026-12-08):** 1–3 daily iPhones and Macs (peaks 8–9); 128 sessions (101 screen and 25 terminal from iOS, 2 from a Mac client), about 41 h; ends: 69 user, 11 replaced, 4 error, 2 revoked; features: zoom 49, keyboard 48, terminal 32, resolution change 17; 27% relayed. Errors: `capture_restarted` across 0.1.8–0.1.13 and, on Dec 8, 8 resolution switches, 5 restarts, 1 `capture_failed`, 1 error end (the reported one). `auth_failed` ×74 all from iOS 0.1.3 (old); 2 old crashes (0.1.3, 0.1.4).
- **Sharpness:** Auto and High no longer cap the stream at 1920/2560 px: they send native pixels up to 4096 wide and 4096×2176 in total (H.264 5.2 / HEVC 5.1), shape kept; the bitrate scales with pixels (Auto 4 Mbit/s per megapixel, 8–24 Mbit/s; High 6, 20–40). A 5120×1440 monitor streams at 4096×1152 instead of 1920×540. Behaviour change: an iPhone on Auto now gets up to 24 Mbit/s and 8.9 MP. At exactly 4096×2176 60 fps H.264 is 0.7% over the level's macroblock rate (HEVC fits).
- **"The Mac's Own":** clients always send the restore (zero-size mode) when it's picked, even if the host didn't report a change. The host's `ResolutionKeeper` notes the owner's mode per display by UUID, checks the restore really took and otherwise sets the mode explicitly, keeps reporting `resolution_changed` until it has, keeps the note while a display is offline mid-switch, and retries after the session (every 3 s, 2 min). The grace for the host's own switch went from 6 s to 20 s, so a slow monitor no longer uses up the restart budget and ends the session.
- **Error ends say why:** `SessionEnd.message` (already in the proto) now carries the reason for error ends (capture failure text, setup timeout, link lost, client silent), sanitized and capped at 240 characters; clients show "Session ended: …".
- **Movable toolbar (iPhone):** the whole bar, expanded or collapsed, drags anywhere; snaps to the centre line and bottom; collapse/expand keeps the chevron put; position kept across launches and rotation; a drag never presses the button it starts on; VoiceOver actions move it to the top or bottom; on a window narrower than the bar it shrinks to fit.
- **Review:** an independent review of the diff found 4 real issues, all fixed with tests: an offline display counted as restored; a failed restore at session end was never retried; a second display's switch overwrote the first's note; the bar overflowed narrow windows.
- **Evidence:** `scripts/test-all.sh` green (300 vectors, Worker 171, Core 254 / Client 106 / Host 134, live Swift↔Worker test, both apps 0 warnings). Simulator (iPhone 18 Pro, Debug `-FarhandDemoSession`): default bottom centre; a drag starting on ⌘ or the options menu moves the bar without pressing it, a tap still works; collapse/expand keep the chevron in place; dragging past a corner clamps on screen; landscape; position kept across relaunch. New tests: quality sizes (5), error-end message (2), `ResolutionKeeper` (9, with a real UUID round trip on this Mac), client restore request (1), `FloatingPlacement` (10).
- **Not exercised:** a real 32:9 monitor; a mode switch and restore on real hardware (from the agent's shell this Mac refused every mode change, error 1014); an iPhone decoding a 4096-wide stream; the VM end-to-end suite; the narrow-window shrink on an iPad.

## Release 0.1.13 (2026-12-05)

- **Released:** Mac 0.1.13 (95) from b942338 (PR #3 merged): notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to `Farhand-0.1.13.dmg`. Installed Macs get it through Sparkle once idle. iOS 0.1.13 (95) uploaded to App Store Connect with `scripts/release-ios.sh` (TestFlight Internal after processing; the usual missing WebRTC dSYM warning). Worker and site deployed the same day (version 22613b10; no migration; smoke test passed).
- **In it:** the privacy screen and putting the Mac back after a session (below).

## Privacy screen and putting the Mac back after a session (2026-12-05)

- **Privacy screen:** the device in control can cover the Mac's own displays with frosted glass or a dark curtain, so people nearby can't watch; the stream still shows the real screen. Protocol: `SetPrivacyScreen{mode}` (ChannelMessage 24), `PrivacyScreen` enum, `HostStatus.privacy_screen = 4`, `HostFeatures.privacy_screen = 6`; 5 new vectors (300). Mac host: `PrivacyCover` (one panel per display at shielding level, never takes clicks, left out of the stream by title, reported only after the exclusion took), the device name and ⌃⌥⌘. on the cover, menu bar left uncovered when the shortcut is unavailable. Settings: "Allow devices to hide this Mac's screen" (on) and "Block keyboard and mouse while hidden" (off; `LocalInputMonitor` event tap, ⌃⌥⌘ always passes). Session history marks "Screen hidden". Clients: iPhone ⋯ › Hide Mac's Screen, Mac toolbar Privacy, kept per Mac. Telemetry feature `privacy_screen` (host).
- **Back as it was:** `DisplayStateRestorer` notes before a session wakes the display whether it was asleep and the Mac locked; at the end it locks again at once (if the session left it unlocked) and turns the display off after 5 s, unless the Mac's own keyboard or mouse was used meanwhile; a reconnect within 5 s keeps the first "before". Setting "Put this Mac back as it was after a session" (on).
- **Spike (VM, standard user, macOS 27.2.1):** `pmset displaysleepnow` turns the display off without admin rights; `SACLockScreenImmediate` (private login framework) locks; IOKit `IORequestIdle` returned success and did nothing.
- **Evidence:** `scripts/test-all.sh` green (300 vectors, Worker 171, Core 249 / Client 96 / Host 124, both apps 0 warnings). `scripts/e2e-vm.sh` mac 15/15 (run 20261205-202624): cover reported in 172 ms; opaque: VM screen brightness 166 → 15 while the stream stayed 158 → 158; frosted: screen 119, stream 158; a client click landed through the cover; the cover went with Off and with End. sleep 6/6 (run 20261205-202814): display asleep → session → End: still on during the grace period, off again 5.5 s after End; with VNC input (the VM's own keyboard) during the session it stayed on (brightness 106). Covers looked at in both styles (`docs/evidence/privacy/`). The first mac run failed in the new test only: it measured the VM's screen before the display had woken; the test now waits for a lit display.
- **Not exercised:** re-locking after the Unlock button (the VM test would need the VM's real password; unit tests cover it), the input lock on real hardware, two displays, a real Mac's lock-screen behaviour after `SACLockScreenImmediate`, the iPhone and Mac client menus on devices (built, unit-tested model).

## Release 0.1.12 (2026-12-05)

- **Released:** Mac 0.1.12 (92) from 68a2158: notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to `Farhand-0.1.12.dmg`. Installed Macs get it through Sparkle once idle. iOS 0.1.12 (92) uploaded to App Store Connect with `scripts/release-ios.sh` (TestFlight Internal after processing). Worker and site deployed the same day (version bd9e74d7; no migration; smoke test passed; `DELETE /api/v1/device` answers 401 without a token).

## Older review findings closed (2026-12-05)

Shipped in 0.1.12 (below). `docs/security-review.md` §4a: 33 fixed, 11 partly, 2 open (per-device permissions F-45 and signaling encryption F-20, both left as larger features), 1 accepted.

- **Mac host:** local session history (`session-history.jsonl`, newest 200; Settings ▸ Devices shows last connected and Recent Sessions) and a notification when a device connects ("Notify when a device connects", default on, a trust-store flag). A failed server-side revoke is remembered and retried when signaling connects.
- **Both ends:** a peer's ICE candidates are filtered by address (no loopback, unspecified, multicast, broadcast, reserved, port 0 or non-mDNS host names), trickled and inside the SDP. An all-zero key agreement is rejected.
- **Clients:** `APIBasePolicy` (only the official server; Debug builds also this machine); "Show previews of your Macs" (off deletes them); the metrics log holds host IDs, not names; a Mac that removed this device shows "No longer paired" with Forget. iOS: third-party keyboards refused; optional "Require Face ID to Connect" (default off).
- **Worker:** the cron deletes devices unseen for 400 days (30 if never paired, 25 a run) and old revoked pairings; `DELETE /api/v1/device`; last-seen rounded to the hour; `TOKEN_SECRET` rotation documented. No migration.
- **Apple sign-in nonce:** FarhandCore computes and sends it, but neither app has a Sign in with Apple screen, so nothing uses it yet.
- **Caught by `test-all`:** the Worker change exported a constant from the entry module, which workerd refuses at startup (unit tests passed; the live Swift ↔ Worker test failed). Moved to `src/limits.ts`.
- **iOS E2E clipboard step:** it failed when iOS's "Allow Paste" prompt stayed up unseen by the test (screen recording; the prompt wasn't in the home-screen process's tree). The step now sends back text Farhand itself put on the phone's clipboard, which iOS doesn't ask about.
- **Evidence:** `scripts/test-all.sh` green (290 vectors, Worker 171, Core 244 / Client 94 / Host 107, both apps 0 warnings). `scripts/e2e-vm.sh`: mac and probe 11/11 pass, loss 2/2, sleep 4/4, ios twice in a row with the new clipboard step (`docs/evidence/e2e/20261205-19*`). `scripts/ux-tour.sh`: menu texts pass in 11 states × 2 appearances; the new Mac settings rows and Recent Sessions, and the iPhone's Security section (Simulator), were looked at.
- **Not exercised:** the notification banner and its permission prompt, the Face ID prompt, the keyboard refusal on a real iPhone, "No longer paired".

## Release 0.1.11 (2026-12-05)

- **Released:** Mac 0.1.11 (90) from 62c9c07: notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to `Farhand-0.1.11.dmg`. Installed Macs get it through Sparkle once idle. iOS 0.1.11 (90) uploaded to App Store Connect with `scripts/release-ios.sh` (TestFlight Internal after processing). Worker and site deployed the same day (version 76923289; migration `0005_security_fixes.sql` applied; smoke test passed; HSTS header live).
- **Not proven by tests, to check by hand on a real Mac:** a controlling device's click leaves the amber pill up; the pairing window stays out of the stream.

## Second security review and fixes (2026-12-03 to 2026-12-05)

Shipped in 0.1.11 (below), pushed and released in one sitting because the repo is public and the diff shows how to attack 0.1.10.

- **Review:** four read-only reviews of the whole repo (Worker, protocol and core, host and apps, release and supply chain), the serious findings re-read in the code. No critical finding; one high (a pull request's code runs next to the signing keys), nine medium, the rest low.
- **Host and apps:**
  - "Share clipboard with devices" now gates every clipboard path, both ways; `FileRequest` no longer returns copied text or images with it off, never concealed items, and at most once a second.
  - The four host switches (file transfer, clipboard, resolution, router mapping) moved from UserDefaults to the HMAC-protected trust store.
  - Every injected event is marked and Farhand's own security UI ignores marked events; no pairing can open while a device is connecting or in control; Approve during a session needs the owner (Release builds).
  - New `Unlock` message: the host types the password only while its screen is locked.
  - Clients accept files from the host only as the answer to their own request; incoming space is budgeted across files; one clipboard transfer at a time.
  - Hostile router replies can't crash the port mapper; NAT-PMP/PCP answers are checked against the request.
  - Terminal OSC 52 copies follow Share Clipboard. `ThirdPartyNotices.txt` ships in both apps.
- **Protocol (additive, 0.1.10 keeps working both ways):** pairing challenge and result are bound to the request (`b=1` invites); the "not paired" reject echoes the session ID and the empty-session wildcard is gone; `end` only from the session's peer; bounded replay cache; the host refuses messages older than its start; strict invite parsing in the Node reference. Vectors: 244 → 290.
- **Trust store:** a signed list whose rollback counter is missing is rejected (fail closed, the file is kept aside), and a new counter starts at the current time. No format change. This Mac's installed 0.1.10 has both counter items in the keychain (checked by attributes only).
- **Worker:** auto-block counts only forged signatures, forged challenges and guessed invites, per IPv4 or IPv6 /64, and skips networks that signed a device in; caps on session marks, counted offers and TURN credentials per device per day (300); failed-auth counter throttled; update-check versions bucketed to released ones; daily totals purged after 400 days; closed sockets dropped; bounded body reader; Apple sign-in freshness, optional challenge-bound nonce, unlink and account-deletion routes, email no longer stored; HSTS; role tags refused as relay targets (F-43). Migration `0005_security_fixes.sql`.
- **Release and repo:** `release-mac.sh` and `release-ios.sh` only from `main` at `origin/main`; the published feed is verified before its items are re-signed; `npm ci` and `npx --no-install` everywhere; exact npm versions; `deploy-worker.sh` tests first and never regenerates secrets after a failed listing; the E2E agent refuses browser requests; CODEOWNERS, Dependabot config, PR template; key paths and key IDs removed from the docs.
- **Old review:** `docs/security-review.md` §4a says where each of the 47 findings stands today (25 fixed or accepted, 22 open or partly open).
- **Evidence:**
  - `scripts/test-all.sh`: secret scan, 290 vectors, Worker typecheck and 161 tests, FarhandCore 229 / FarhandClient 90 / FarhandHost 100 tests, Swift ↔ Worker end to end, release self-test, both apps 0 warnings.
  - `scripts/e2e-vm.sh` (logs under `docs/evidence/e2e/20261205-*`): mac 14/14, probe 11/11, ios passed, loss 2/2 (H.265, 2% loss, 0 dropped), sleep 4/4.
  - The iOS E2E test had three timing weaknesses, fixed in the test: it looked for the shared-clipboard message before it could be up, gave the Simulator's "Allow Paste" prompt 2 s, and didn't retry a menu tap that landed while the menu was opening. Unchanged `main` passed the same suite once, at 5.01 s of a 5 s limit.
- **Not proven:**
  - That a controlling device's click on the amber pill is ignored on a real session. The unit tests show every injected event is marked and that `NSEvent` keeps the mark, but an end-to-end test in the VM could not tell: there the pill's window stayed listed whether the fix was on or off, and after a click made at the VM itself. Check by hand on a real Mac.
  - `sharingType = .none` on the pairing window under macOS 27 (second layer only; no pairing can open during a session).
- **Still open (owner):** move the exported Sparkle key and the `.p8` files out of `~/Documents/Farhand Keys/`; a Cloudflare billing alert for TURN; check Worker logs don't keep bearer tokens; branch protection on `main`; a provisioning profile so the Mac's saved-password check is keychain-enforced; the notices of the libraries inside the WebRTC binary.

## Open-source preparation (2026-12-03)

- **License:** Apache-2.0 (`LICENSE`, `NOTICE`, `license` in both `package.json`). New `README.md`, `CONTRIBUTING.md`, `SECURITY.md` (private reporting through GitHub).
- **Secrets audit:** gitleaks over every commit on every branch, plus a pattern search (private keys, cloud/GitHub/Slack tokens, JWTs, password/secret/token assignments, long random strings) across all commits. No secrets: the hits were type names, published test vectors, test-only values in `worker/vitest.config.ts`, and public identifiers (Access audience tag, D1 id, Sparkle public key, team ID). Two never-pushed local commits hold `docs/evidence/`; GitHub has neither.
- **Guard:** `scripts/test-all.sh` now starts with a gitleaks scan of all history and uncommitted files (`.gitleaks.toml` allowlists the known false positives). Checked both ways: clean tree passes; a planted AWS key and GitHub token fail it.
- **Scrubbed:** a local path in `docs/security-review.md`, a user name in the telemetry tests.
- **Public (2026-12-03):** repo made public. Turned on private vulnerability reporting, secret scanning (0 alerts), push protection, Dependabot alerts and security updates. Dependabot's one alert (`ws` < 8.23.0, high, memory DoS; dev-only via `miniflare`, never in the deployed Worker) fixed by an exact `overrides` pin to 8.23.1; `npm audit` 0 in `worker/` and `protocol/tools/`.

## Release 0.1.10 (2026-11-30)

- **Released:** Mac 0.1.10 (86) from 0a1dc9f: notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to `Farhand-0.1.10.dmg`. Installed Macs get it through Sparkle once idle. iOS 0.1.10 (86) uploaded to App Store Connect with `scripts/release-ios.sh` (TestFlight Internal after processing). Worker and site deployed the same day (version dfd9841a; smoke test passed; site files unchanged).
- **In it:** iPhone HEVC off by default (black screen), the decoder asking for a keyframe after a failure, the iPhone Paste key, and the shared clipboard (below).
- **Note:** the Mac release waited until this Mac was unlocked (signing and notarization need the login keychain). The iOS export warns that the prebuilt WebRTC.framework has no dSYM; it doesn't affect the app.

## Shared clipboard: copy on the Mac, paste on the iPhone (2026-11-30)

- **Asked:** copy text on the controlled Mac and have it on the iPhone's clipboard, ideally a shared clipboard. Before, Mac → iPhone was a manual menu item (Get What's Copied on the Mac), shown only with file transfer on. Not released yet.
- **Now:** in a screen session, text copied on the Mac is on the phone's clipboard within about a second, with a pill "Copied on the Mac: paste it here too". The Mac checks its pasteboard's change count twice a second (which reads nothing) and reads the text only after a change (`HostClipboard`). Never sent: what was copied before the session, text the host put there itself (no ping-pong), file copies, and items password managers mark concealed, transient or auto-generated (nspasteboard.org). On the phone it's written local only (no Universal Clipboard). iPhone → Mac stays a tap, because iOS asks before an app reads the clipboard: the Paste key types the text; touch and hold › Copy to the Mac's Clipboard puts it there instead. The Mac client shares both ways: its clipboard goes over when the remote window becomes key (same filters, never the host's own text back).
- **Settings:** Mac › Safety › "Share clipboard with devices" (`host.shareClipboard`, default on; turning it off stops at once and tells the client). Client "Share Clipboard" on iPhone and in the Mac's Remote Control settings (`client.shareClipboard`, default on; from the next connection).
- **Protocol:** `SessionOptions.clipboard_sync = 5` (client asks) and `HostFeatures.clipboard_sync = 4` (host shares). An older Mac ignores the request; an older client never asks, so nothing changes for them. Never in terminal-only or paused sessions.
- **Checked:** `HostClipboardTests` (5: only new copies, once each; concealed/transient/auto-generated never; file copies not as text; the host's own write not sent back; nothing after stop). `SharedClipboardTests` (4, loopback session: reaches the client that asked until the end; nothing unasked; the owner's setting stops and restarts it; never terminal-only). VM `test06c_sharedClipboard` against the real Mac app: a copy reached the client unasked, the client's text wasn't echoed, a concealed item wasn't sent (Mac suite 14/14). iOS UI test in the Simulator against the VM: touch-and-hold put the text on the Mac's clipboard, and a copy on the Mac showed the pill on the phone.
- **Not checked:** whether a future macOS asks the person at the host before Farhand reads its pasteboard on its own; the VM (macOS 27.2.1) didn't.

## iPhone Paste key: type what's copied into the Mac (2026-11-30)

- **Reported:** pasting from the iPhone didn't work with focus in Terminal on the Mac: the copied text was never typed. Not released yet.
- **Cause:** the session had no way to type the phone's clipboard. The session surface ignored Paste, and Send Clipboard only puts the text on the Mac's clipboard (⌘V still needed), from a menu shown only when file transfer is allowed.
- **Now:** a Paste key on the key strip above the keyboard, after ⌘⌥⌃⇧. It types the copied text into the Mac's focused app (`Channel.paste`): each line as TextInput chunks under the 4096-unit limit, never split inside a character, with a Return press between lines (CRLF and CR count). It's the system `PasteButton`, so iOS doesn't ask "Allow Paste?", and it's dimmed when nothing is copied. It works without file transfer. Over 64 KB is refused with a message. The Mac client is unchanged (its clipboard already goes to the host when the remote window becomes key, so ⌘V works).
- **Checked:** `PasteTests` (6). VM `test06b_pasteIntoTerminal`: two copied lines (CRLF, umlauts, ✓) typed into Terminal ran in its shell; the Mac suite passed 13/13. The iOS UI test taps the key in the Simulator against the VM host and finds the text on the Mac; screenshot of the key strip in the evidence folder.
- **Also:** the iOS E2E sat 10 hours in `xcodebuild`: SwiftPM looked up github.com credentials in the login keychain before fetching the WebRTC binary, with this Mac locked, and waited for a prompt nobody could see. `e2e-vm.sh` (iOS suite) and `build-apps.sh` now pass `-packageAuthorizationProvider netrc` (the packages are public). The rerun passed in about 3 minutes with the Mac still locked.

## Fix: black screen on the iPhone with HEVC (2026-11-29)

- **Seen:** the iPhone (0.1.9) showed black over the relay: 1–2 frames decoded in a whole session, 0–1 fps, while the Mac's log showed its HEVC encoder sending 13–56 fps of real 1920×1080 video and answering the phone's keyframe requests. **With Use HEVC Video turned off on the phone, the same phone and Mac showed the screen after 1–2 s** (user-tested). HEVC on a real iPhone had never been checked (it was still to do in the 2026-11-28 entry). Not released yet.
- **Now:** HEVC defaults to off on iPhone and iPad (`HEVCSupport.defaultEnabled`), so their sessions use H.264; the Mac keeps it on. A phone whose owner turns it on still offers it. The HEVC decoder no longer drops asynchronous VideoToolbox failures: until the next keyframe it returns an error for every frame, which makes WebRTC ask the Mac for a keyframe (before, the phone could sit on a failed decoder without asking).
- **Ruled out:** the network. New VM test `FarhandVMLossTests` (`scripts/e2e-vm.sh run --suite loss`) sends the VM's UDP through a pf dummynet pipe of 1.5 Mbit/s, 40 ms extra delay and 2% loss while the screen saver runs: a Mac client on HEVC got **603 frames in 20 s** of loss and 305 in the 10 s after, without the decoder change; with 5% loss alone, no decode failure was logged. So the Mac's encoder and lossy paths are fine and the fault is in the iPhone's HEVC decoding, not yet explained.

## iPhone session toolbar in one row (2026-11-29)

- **Asked:** the session toolbar wrapped into two rows on the iPhone (⌘⌥⌃⇧ above the controls). Not released yet.
- **Now:** one row: Keyboard, a click modifier, Mode, Files, Options, End, Hide. The four sticky modifiers sit pinned at the left of the key strip above the keyboard (esc, tab, arrows and F-keys scroll beside them), where shortcuts are typed. The bar keeps one modifier for clicks (⌘-click, ⇧-click): ⌘ by default, long-press to pick ⇧, ⌥ or ⌃ (kept in `session.clickModifier`). Both places share the same sticky state.
- **Checked** in the iOS Simulator (iPhone 18 Pro) against the VM host: one row with the keyboard up and down; ⌘ lit in the strip and the bar together; the long-press picker switched the bar's button to ⇧.

## Fix: iPhone session menus flickered and jumped while open (2026-11-29)

- **Reported:** on the iPhone, the options menu and its Resolution list scrolled oddly, text overlapped and pulsed, worst over the video. Not released yet.
- **Cause:** the menus were built inside `SessionView`, which observes `RemoteSessionModel`. The model publishes stats about once a second (and the viewport on every pan), so SwiftUI rebuilt the open menu each time: it redrew, jumped its scroll position and cross-faded its rows.
- **Fix:** the options menu (`SessionOptionsMenu`), the files menu (`FilesMenu`) and `ResolutionPicker` are now `Equatable` views built from a snapshot of the values they show, with `.equatable()`. They update only when one of those values changes, never for stats or the viewport. The Mac remote window's Resolution menu uses the same picker.
- **Also:** the iPhone hides low-resolution modes when the Mac has HiDPI ones (a 5K display listed dozens), and keeps them when they're all the Mac has (a VM, a non-Retina display). On the iPhone, rows put "Low resolution" and the Fit size on the menu's small subtitle line; "1280 × 720 (low resolution)" used to wrap onto two big lines. The Mac's menus are unchanged.
- **Checked** in the iOS Simulator against the VM host during a live session: the options menu stayed the same over about 70 s of video and stats; the Resolution list scrolled smoothly with no overlap; picking 1280 × 720 switched the VM's display, and the checkmark followed.

## Unlock button, with an optional saved password behind Face ID / Touch ID (2026-11-29)

- **Released:** Mac 0.1.9 (79), published 2026-11-29: notarized, stapled, appcast signed; every live URL matched the local file and `/downloads/latest.dmg` redirects to it. The first attempt stopped at notarization because this Mac's screen was locked (the `farhand-notary` profile and Xcode's account are unreadable while locked); nothing was published then. iOS 0.1.9 (79) uploaded to App Store Connect the same day with the new `scripts/release-ios.sh` and an Admin API key ("Farhand release"), because Xcode's App Store Connect session had expired; TestFlight Internal gets it after processing.
- **Asked:** a way to unlock a locked Mac from the phone without typing into the remote screen, with an option to save the password behind Face ID, "like RDP". RDP is different underneath (Windows takes the credentials at connect, CredSSP); the closest Mac pattern is Screens 5's "Type Mac Password": saved password, Face ID / Touch ID / passcode each time, typed into the lock screen plus Return. Jump Desktop also saves passwords (admins can turn that off by MDM).
- **Host:** `HostStatus.screen_locked` (already in the protocol, never sent before) now follows the lock screen (`CGSSessionScreenIsLocked`), sent when the channels open and on change, screen sessions only. No protocol change.
- **Clients:** iPhone pill "Mac is locked · Unlock" and a Mac toolbar Unlock button. Prompt with a secure field and "Save on This iPhone/Mac"; one `TextInput` per character, then Return. A password is saved only after the Mac reports it unlocked. Saved: device-only Keychain item (never synced or backed up), Face ID / Touch ID enforced by the Keychain on iOS (`.biometryCurrentSet`), passcode without biometrics, not offered without a passcode; deleted when the Mac is forgotten. Still locked 6 s after typing → asks again.
- **Display wake, finished:** the pointer nudge is now posted like `InputInjector` (one lasting source, no local-event suppression). The earlier fresh-source nudge woke the VM's locked display only after ~20 s; a 1-px move from the client's injector woke it at once (VNC screenshots 0 → 106).
- **Tests:** loopback test (lock status on change, unlock messages arrive in order, one status per change); FarhandCore/Client/Host unit tests. VM `--suite sleep` 4 of 4 (run 20261129-155601): luma 115 / 104 at 20 s, input idle 4.7 s / 4.4 s, and test 04: VM screen dark before connecting, VNC brightness 107 five seconds into a session with no input, lock status received, wrong made-up password left it locked. iOS prompt checked in the Simulator (`-FarhandDemoUnlock`). Not yet tried on the real iPhone and Mac mini (the real password can't be typed by tests): steps in verification.md.

## Fix: black screen when connecting to a locked, sleeping Mac (2026-11-29)

- **Reported:** connecting from the iPhone to this Mac (Mac mini, external 5K display, locked, display asleep) showed black until the mouse moved; already in 0.1.8, not the Worker. The Mac's log: capture started 14:35:32, the display went off 10 s later ("Failed to find any displays", -3815), capture restarted onto the dark display, and nothing changed until the remote mouse moved.
- **Cause:** the host woke the display and re-declared user activity every 4 s, but on macOS 27 the lock screen doesn't count declared activity: it turns a woken display off after ~10 s. Input events do count (the remote mouse move fixed it).
- **Fix** (`DisplayPower.nudgePointer`): at wake, on capture restarts, and every 4 s once nobody has touched the Mac for 3 s, the host moves the pointer one point (alternately left and right; see the Unlock entry above for how it is posted). Never while a mouse button is down; a person at the Mac (input within 3 s) is left alone.
- **Tests:** unit tests for the idle rule. New VM suite `--suite sleep` (`FarhandVMDisplaySleepTests`): display asleep, then asleep and locked, session with no input for 20 s: picture brightness 115 and 105 (not black), Mac input idle time 4.6 s and 4.4 s, so the nudges register as input. The VM's virtual display never powers off, so it can't reproduce the black screen itself; the real check is the next connect to this Mac after a release. The runner now recovers a VM that boots locked. Mac suite 12 of 12 (run 20261129-150051) with the nudge in place.

## Worker deployed: pairing hardening and the security fixes (2026-11-29)

- **Before deploying:** the 0.1.8 FarhandCore (the code in the installed Mac app and the iPhone TestFlight build) ran its live test against the new Worker on `wrangler dev`: pair, code, signed session, video and revoke passed (pairing 133 ms, first frame 277 ms). So today's apps still pair after the stricter checks (a window needs a token; `POST /pairings` needs the client to have taken part in the window).
- **Deployed** with `scripts/deploy-worker.sh`: version `7460e950-6a13-444b-bbd6-1300a7b164c8` (previous `33439b6a-88c3-41c4-bfe6-7ba4e1244b7f`, for a rollback). No migrations, all four secrets already set (none regenerated), vitest passed, smoke test OK.
- **After:** `/`, `/appcast.xml`, `/downloads/releases.json`, the AASA and `/pair` (with the new Mac line) return 200; `/downloads/latest.dmg` redirects to 0.1.8; `Permissions-Policy` is served. A 75 s `wrangler tail`: 46 requests, no errors, the installed Mac's signaling socket survived the deploy and kept sending heartbeats.
- Order kept: Worker first, Mac release later (the new app's "forget a Mac" call and new telemetry values need this Worker).

## The rest of the UX review: Your Macs toolbar, AirDrop, native onboarding and Devices (2026-11-29)

- **Your Macs** works like Screen Sharing: a toolbar with Open Terminal and Connect (for the selected Mac) and Add Mac (+), a search field past 6 Macs (`-FarhandDemoMacs many`), no more hover-only buttons on the cards (double-click, Return, ⌥Return and the context menu stay). The (+) tile is now only the empty state. Cards without a snapshot show the kind of Mac (MacBook, mini, Studio, iMac, Mac Pro) guessed from its name (`MacKind`), since pairing carries no model.
- **Pairing window:** an AirDrop… button next to Copy Link (AirDrop only, not the share menu, so the link never sits on a server; it rotates the secret first like Copy Link). New Code is an icon button. The `/pair` page (Worker source, not deployed) adds a line for a Mac: copy the address into Your Macs ▸ Add Mac.
- **Onboarding** is a grouped `Form` (the two permissions, then "Open Farhand at login"), and release builds turn "Open at login" on once at first setup.
- **Settings ▸ Devices:** the devices that control this Mac are a selectable list with + (Pair New Device…) and − (Revoke…, also ⌫ and the context menu). The Macs this one controls are a count plus Your Macs…, no duplicate list.
- **Mac terminal:** the exit card uses standard buttons.
- `test-all`: all checks passed, both apps 0 warnings. **VM** (`scripts/e2e-vm.sh run --suite mac`, run 20261129-140220): 12 of 12 passed (pairing 2620 ms, first frame 1298 ms, end to banner gone 80 ms). `scripts/ux-tour.sh`: every state shot in light and dark, menu text checks 11 states × 2 appearances passed.

## Menu bar item and its menu, checked in every state (2026-11-29)

- `-FarhandDemoStatus` (Debug) freezes the host in each state the menu bar can show: setup required, connecting, reconnecting, can't connect, offline, emergency stop, shortcut unavailable, incoming, controlled (LAN and relayed, with stats), terminal. `scripts/ux-tour.sh` shoots the icon and the open menu for each, in light and dark, and first checks the menu's texts through the E2E agent: 11 states × 2 appearances passed.
- Found and fixed: the icon was the same hand for "Sharing On" and for every state where the Mac can't be reached. Now (`MenuBarState`): hand when reachable, dimmed while connecting, a warning triangle for setup / can't connect / offline, slashed hand when paused, amber while controlled. "Stopped by emergency shortcut" became "Sharing Stopped" with "With the emergency shortcut ⌃⌥⌘." under it.
- `test-all`: all checks passed, both apps 0 warnings. **VM** (`scripts/e2e-vm.sh run --suite mac`, run 20261129-101632): 12 of 12 passed.

## Light and dark, native commands, and fixes from a UX director review (2026-11-29)

- **Themes:** every Mac window follows the system appearance with system colours (`.secondary`, `.quinary`, `.bar`, materials, the AccentColor asset). The iOS app follows the OS too: `Theme` resolves to system grouped backgrounds on iOS, scales its fonts with Dynamic Type (iOS 26+), and uses `.borderedProminent` buttons. Terminals and the iOS session screen stay dark on purpose (`Theme.ink`, `Theme.stage`).
- **Main menu** (`FarhandCommands.swift`): File ▸ Add Mac… ⌘N and Pair New Device… ⇧⌘N, Edit ▸ Find ⌘F / ⌘G / ⇧⌘G and Clear to Start ⌘K, View ▸ Fit ⌘1 / Actual Size ⌘2 / Show Stats and the terminal text size, Connection ▸ Reconnect ⌘R / Open Terminal ⌥⌘T, Window ▸ Your Macs ⌘0. They drive the focused window through focused values; the terminal's own key monitor is gone.
- **Screenshot tour:** `scripts/ux-tour.sh` shoots 38 Mac states (menu, ⌥ alternates, Paired Devices submenu, paused, controlled, Your Macs empty / grid / adding, onboarding, pairing, the four Settings tabs, terminal) in the VM's real light and dark appearance. The iOS states were shot in the Simulator. An independent reviewer critiqued the whole set (20 findings); fixed:
  - Your Macs: the empty state is the (+) tile, centered, with one line on where the link comes from. Adding a Mac takes over the window (`AddMacPane`) instead of a grid tile; Esc cancels. A spinner replaces the dot while a Mac is checked; a lighter selection ring.
  - One device ID format everywhere (`PendingPairing.fingerprint`: 16 uppercase hex digits). The client's "Key" was the same digits in another case; it now reads "ID", and the pairing window shows the host's own ID so the two can be compared.
  - Menu: Pause Sharing / Resume Sharing as an action (no checkmark repeating the status), offline Macs as a disabled item with an "Offline" second line, a separator before Your Macs…, and the menu bar item is an amber glyph only while controlled.
  - Pairing window: no repeated title, system-font timer, normal buttons, a "Code" placeholder that no longer looks filled in, and no height jump when a wrong code is reported. Return still never approves (F-03).
  - Settings: each tab sizes to its content (no scrolling, no empty space), one line per setting except terminal access and the emergency stop, "Use router port mapping", "Controlling" tab. Turning off usage data no longer asks to confirm, and the usage-data line in onboarding (Mac) and on the home screen (iOS) shows only while it's on.
  - iOS: no duplicate Not Now in the pair sheet (medium detent), one-line settings rows, title-case buttons, terminal header in the system font, "Exited" plus a single Reconnect with the keyboard dismissed.
  - Done in the next entry: a toolbar + search in Your Macs, Settings ▸ Devices as a list with +/−, an AirDrop button for the pairing link.
- Debug launch arguments for screenshots (see CLAUDE.md) and an E2E agent `/keys/option` endpoint (VNC modifiers don't reach menus). The amber pill doesn't appear in VNC screenshots; `-FarhandOverlayDemo` still exercises it.
- `test-all`: all checks passed, both apps 0 warnings. **VM** (`scripts/e2e-vm.sh run --suite mac`, run 20261129-095018): 12 of 12 passed (pairing 2419 ms, first frame 1590 ms, end to banner gone 81 ms).

## Mac app: native menu, and a Your Macs window for controlling other Macs (2026-11-29)

The old menu mixed the two roles ("Paired devices" meant devices controlling this Mac; controlling another Mac was one line opening a small fixed window). A first redesign (2026-11-28) kept the custom-drawn popup with section headers, a switch and explanatory lines; it forced dark text onto the system's light glass and read as un-Mac-like, so it was replaced the next day:
- **Menu:** a native macOS menu (`MenuBarExtra` `.menu` style), so it gets the system glass, highlight, checkmarks and light/dark mode. Status line, End Session (⌃⌥⌘.), Pause Sharing, Pair New Device…, Paired Devices ▸ name ▸ Revoke; then Connect To with the 3 most recently used Macs (choose to connect, ⌥ for a terminal; offline ones disabled) and Your Macs… ⌘O, or Add a Mac… when none. The Macs' online state refreshes when a menu opens (at most every 15 s), not on a timer.
- **Your Macs window** (replaces Connect; resizable; system colours and controls, no forced dark theme): a grid of Macs, each the blurred last frame, name, Online / Last seen / Checking, Connect, Terminal and ⋯ (Forget, confirmed); double-click connects. A pairing-link field sits at the bottom (paste → check name and key → code). It shows pairing codes, so it's kept out of the stream like Pair a Device. `-FarhandMacsDemo` (Debug) shows the grid with made-up Macs.
- E2E agent drives the native menu (AXMenuItems, submenus by hover). **VM** (`scripts/e2e-vm.sh run --suite mac`, run 20261129-083309): 12 of 12 passed. Screenshots in the VM: the menu, the window's empty state and the demo grid in light mode. Dark mode wasn't captured; everything uses system semantic colours.
- `test-all`: all checks passed, both apps 0 warnings.

## Terminal on the Mac client; clients can choose the Mac's resolution (2026-11-28)

**Terminal window on the Mac client.** Open it from the Your Macs window or the menu (terminal button next to Connect) or from a remote window's toolbar.
- Built on SwiftTerm, the same pinned MIT package as the iPhone terminal, over the shared `TerminalSessionModel`. Ghostty was considered: its stable library (libghostty-vt 1.0) only parses terminal output, and the part that draws and handles input isn't a stable API yet, needs the Zig toolchain or a third-party prebuilt binary.
- Native mouse selection across lines, ⌘C/⌘V/⌘A, ⌘F find, ⌘G/⇧⌘G, ⌘K clear, ⌘+/⌘−/⌘0 text size (kept), OSC 52 copy, web links, reconnect after sleep. The shell's title names the window.
- Checked in the test VM on the Debug demo shell (`-FarhandTerminalDemo`): colours and prompt render; typing works; real ⌘= key events enlarge the text and type nothing (a first build typed "=": SwiftTerm's `keyDown` sends ⌘ chords to the shell, so the shortcuts now come from a local key monitor); a mouse drag across four lines plus ⌘C put all four lines on the clipboard.

**Resolution chosen by the client.** By default the Mac keeps its own resolution. In the session menu (iPhone/iPad) or the options menu (Mac), Resolution offers "The Mac's Own", "Fit This Screen/Window" or any listed mode; the choice is kept per Mac and re-applied on the next session.
- Protocol: `DisplayList.modes` / `resolution_changed`, `SetResolution{DisplayMode}` (ChannelMessage 23), `HostFeatures.resolution`; 4 new vectors (244).
- Host (`DisplayModes.swift`): one mode per point size, HiDPI preferred, nothing under 800 pt wide; only listed modes are accepted; switched with `.forAppOnly`, so macOS undoes it if Farhand quits or crashes. Farhand restores it when the session ends, on a display switch, and when the new Mac setting "Allow devices to change the resolution" (default on) is turned off. Its own capture restart isn't counted as a capture fault.
- "Fit": the mode closest to the client's shape (a portrait phone is matched as if sideways), then the width closest to the client's but at least 1024 pt.
- Tests: `DisplayModesTests` (4), `ResolutionChoiceTests` (5), loopback `testResolutionRequestsReachTheHostOnlyWhenAllowed`.
- **VM end to end** (`scripts/e2e-vm.sh run --suite mac`, run 20261128-230727): 12 of 12 passed. New test10 switched the VM's display to another listed mode: the Mac changed in **118 ms**, capture followed at the new size in **1153 ms**, a click landed within 3 pt, an unlisted mode was ignored, and End restored the Mac's own resolution. The first run found a bug: a click right after the switch landed at 960 instead of 800, because input mapping waited for the capture restart. Fixed by updating it at the moment of the switch.

## Security and exploratory testing, and fixes for what it found (2026-11-28)

Everything ran against the test VM and a local `wrangler dev`, never production. Every finding below is fixed and has a test. The Worker changes go live with the next `scripts/deploy-worker.sh`, and the app changes with the next release.

**Bugs found and fixed**
1. **A large clipboard broke the session's input.**
   - Repro: on the Mac, copy 100k non-ASCII characters (300 KB of UTF-8, within the old `maxClipboardUTF16`), then press Get Mac clipboard on the client. The text never arrived, and from then on every click and key from the client was lost while the session still showed live. The same happened client → Mac. The host was unaffected.
   - Found with a one-session bisect that sent each message, then a click. A 200 KB ASCII clipboard was fine.
   - Cause: libwebrtc's data channel takes messages up to 256 KiB and closes the channel on a bigger one, but the clipboard limit counted UTF-16 units (up to 768 KiB of UTF-8) and `maxMessageBytes` was 1 MiB.
   - Fix:
     - `ChannelLimits.maxMessageBytes` is now 256 KiB, and `PeerSession` refuses to send anything bigger (`wireBytes`).
     - Clipboard text is capped at 240 KiB of UTF-8 (`clipboardFits`) on both sides, with "too long to send" shown to the user.
     - If `fh-r` closes while the connection is up, the client starts a fresh connection (`peerReliableChannelDidClose`).
   - Tests: `ChannelRobustnessTests.testOversizedMessageLeavesInputWorking`, `InputValidationTests`.
2. **After the Mac app restarted mid-session, the recovered session couldn't control the Mac.**
   - The client recovered in about 4.5 s. Video and the banner came back, but clicks never landed, even 15 s later.
   - Cause: the relaunched host took the client's ICE-restart offer as a new session and answered from a new DTLS certificate. Media came back on the old connection, but its data channels belonged to the old process.
   - Fix:
     - When a restart answer's `a=fingerprint` differs (`ClientSession.hostRestarted`), the client closes the connection and offers again on a fresh one with a new session id (`reconnectFresh`), keeping the frozen frame.
     - The new offer waits until 1.2 s after the restart offer, because the host refuses offers closer than 1 s apart.
     - The fix is client-side only, so it also works against hosts already released.
   - Test: `ChannelRobustnessTests.testHostRestartRecoversWithInput` (a second HostService with the same identity). It fails with the detection disabled and passes with it.
3. **Terminal on iPhone: only one line of output could be copied** (reported by the user).
   - Cause: SwiftTerm's iOS selection reaches a word (long press) or a line (triple tap). Extending it needs a drag that starts on an invisible selection end, and the terminal's scroll view takes the drag first.
   - Fix: a Select Text button in the terminal's top bar opens the output, scrollback included (`getBufferAsData`), in a native text view with selection handles, Select All and Copy, plus Copy All.
   - Test: the iOS E2E test prints two lines and checks both are in the sheet, then presses Copy All. Debug builds take `-steadyCaret` so XCUITest isn't held up by the blinking caret: its idle waits had added 60 s per step.
4. **Worker** (found by a separate agent's local checks, each re-run once; covered by `worker/test/hardening.test.ts`):
   - A JSON `null` (or array, number) body gave 500 instead of 400 on `/auth/token`, `/pairings` and `/auth/apple`. `readJson` now requires an object.
   - The 16 KiB `readJson` limit counted UTF-16 units, so a 48 KB chunked multibyte body was parsed. It now counts bytes (this was F-35 in `docs/security-review.md`).
   - `/pair` had no Permissions-Policy. It's now in `SECURITY_HEADERS`.
   - `/admin` error responses carried CORS headers. They no longer do.
   - A host could recreate a pairing it had revoked, or pair any device whose key it knew, without the device taking part. Fix:
     - `POST /pairings` now requires that the client sent a pairing message in this host's open window (the room records it, and it's cleared with the window): 409 `not_pairing`.
     - Clients can remove a host on their side (`DELETE /pairings/{host}?as=client`), and Forget on iPhone and Mac now calls it (`APIClient.removeHost`).
   - A window opened with an empty token admitted any guest (the app never does this). The room now refuses such a window, and an empty stored token admits nobody.

**Verified in the real apps** (`scripts/e2e-vm.sh run`, run 20261128-221940; the VM's Farhand built from this tree):
- Mac suite: 11 of 11 passed (pairing 2.6 s, first frame 1.3 s, LAN direct).
- Probe suite: 11 of 11 passed. That includes test10: after Farhand quits and relaunches mid-session, the session recovers by itself and a click lands.
- iOS suite: passed, including Select Text. The script flagged it failed only because its "skipped" check matched a build-tool line; that check now matches test results only.
- `scripts/test-all.sh`: all passed (240 vectors, Worker 130 tests, FarhandCore 176, FarhandClient 81, FarhandHost 71, Swift ↔ Worker pairing and session, both apps 0 warnings).

**Controls that held**
- **Worker:** 66 bad-token requests all got 401. A device sees only its own data. `/ice` gave STUN only when unpaired and 429 on the 11th call. `/admin` gives 403 with Access configured and 404 without. `/downloads` can't leave its prefix through `..` or `%2e%2e`. The room gives 403 to unpaired devices and 429 on the 7th guest join.
- **Host (`FarhandVMProbeTests`, new, `--suite probe`):**
  - A completed invite can't be reused ("The pairing code expired").
  - Unpaired and revoked devices are refused.
  - Pause ends the session and refuses new ones.
  - The banner shows for terminal sessions.
  - Hostile input doesn't crash the host or break input, and typing is capped at 4096.
  - Hidden, right-to-left-override, empty and emoji file names arrive safe.
  - A 32 MB file arrives intact.
  - A second session replaces the first.

**Test harness fixes:**
- **Signing:** `e2e-vm.sh` re-signs the app and agent at every install. An unsigned rebuild had made the VM's Farhand lose its permission grants.
- **Worker state:** each run gets a fresh temporary Worker state, because the 10 registrations an hour per IP carried over between runs.
- **Tunnel:** the SSH tunnel reconnects.
- **Pacing:** every session start is paced, 1.5 s apart, to respect the host's 1 s minimum.
- **Suites:** each suite filters its own class.

## On-demand end-to-end tests: VM host, Mac and iOS Simulator clients (2026-11-28)

`scripts/e2e-vm.sh run` runs the checks from the regression run below automatically, against the real apps built from this tree. It isn't in `test-all.sh`: it needs the test VM, and it drives the VM's mouse and keyboard. `docs/verification.md` has the details.

- **`apple/E2E`** (new SwiftPM package; pins match FarhandCore):
  - **FarhandE2EAgent** runs in the VM as a LaunchAgent and answers HTTP on the guest's loopback only. Through Accessibility it does what a person at the Mac would:
    - presses Copy link and types the code, revokes devices, turns Pause off;
    - records clicks, scrolls and typing in a target window;
    - reads the clipboard and ~/Downloads, and spots the Force Quit window and the amber banner.
  - It types only after checking that the focused element is the pairing code field.
  - **FarhandVMTests:** 11 tests with FarhandCore as the client.
- **`apple/Apps/iOSUITests`:** one XCUITest through the iOS app's UI. It pairs, taps, types, ends the session, runs a terminal command and revokes.
- **Rate limits:** the suite respects the host's 6-sessions-a-minute limit (F-29) and the Worker's `/ice` limit (F-08). It paces itself instead of loosening them.

Full run from a stopped VM, including the build: **all passed, 6 min 46 s**. Logs are in `docs/evidence/e2e/20261128-210921/`.

| Suite | Result |
|---|---|
| Mac client, 11 tests | ✅ 70.5 s (about 55 s of it is pacing). Pairing 2.5 s (a wrong code refused first), first frame 1225 ms, route `lan`/direct, 700 KB upload in 84 ms, End to banner gone 81 ms. Also: clicks within 3 pt, HID and Unicode typing, ⌘⌥Esc → Force Quit, clipboard both ways, files both ways (SHA-256 checked; quarantine on the Mac), clipboard image, "Allow file transfer" off refused, terminal-only session, ⌃⌥⌘. pauses the host, revoke |
| iOS client (Simulator), 1 test | ✅ 210 s, of which about 180 s is XCUITest waiting for the app to go idle during live video. The tap aimed at (960, 298) landed at (960, 298) |

Problems found while building the suite (all in the test setup; no app changes needed):
- **The menu bar popup:** SwiftUI's MenuBarExtra ignores AXPress on its status item, so the agent clicks it instead.
- **Activation:** a LaunchAgent can't bring its own windows to the front, so the agent's target window floats above other windows.
- **Stray keystrokes:** before the focus check existed, the code once went into a Finder rename. That opened an admin prompt, which was cancelled; kb.txt was unchanged.
- **Leftover modifiers:** after the ⌃⌥⌘. shortcut, modifier flags carried over into the next synthesized click (a ⌘-click drags a menu bar item). Clicks now set empty flags.
- **The Simulator on BotDisk:** a test run loads the app's frameworks from DerivedData, and on the external volume the app hung in dyld at launch. DerivedData for these runs now lives on the home volume. With the result bundle and diagnostics on BotDisk, xcodebuild also sat about 9 minutes after the test finished.

## Regression run: VM host + iOS Simulator client (2026-11-28)

Current tree (unreleased: files, displays, HEVC, ⌘⌥Esc fix). Host: Debug build in the test VM (macOS 27.2.1, `/Volumes/BotDisk/FarhandVM`). Client: Debug iOS app in the iPhone 18 Pro Simulator. Signaling: local `wrangler dev`, never production.

| Check | Result |
|---|---|
| Pairing (invite link, SAS typed on the Mac) | ✅ SAS matched, both sides list each other |
| Session start, video | ✅ route `lan`, est. latency 38–39 ms, 1920x1080; H.264 (HEVC needs hardware VT on both ends, which the VM/Simulator lack, so this run exercised the fallback) |
| Tap → click (touch mode) | ✅ clicked Allow on two macOS dialogs |
| Keyboard text | ✅ "Farhand regression 123!" exact in TextEdit |
| ⌘⌥Esc from the extra-keys row | ✅ Force Quit Applications opened |
| Clipboard Mac → phone / phone → Mac | ✅ both strings arrived exactly |
| File phone → Mac (Send Photos) | ✅ ~/Downloads, `com.apple.quarantine` = `0081;…;Farhand;…`, 3000x2002 like the original |
| File Mac → phone (Get What's Copied) | ✅ Documents, SHA-256 matches |
| "Nothing is copied" notice | ✅ shown when the Mac clipboard is empty |
| Display picker | ✅ hidden with one display (by design, `displays.count > 1`) |
| End | ✅ overlay and capture indicators gone on the Mac |
| Terminal-only session | ✅ login shell, commands run |
| Revoke on the Mac | ✅ phone gets "This device isn't paired with …" |

Found (none are regressions from this change):
- iOS home keeps showing the trust-store warning ("…was changed outside Farhand… until you pair again") after a successful re-pair: `TrustStore.currentProblem` only clears on `reload()`.
- Send Photos sends the picker's re-encoded copy (1.48 MB vs 1.85 MB original, same pixels): `photosPicker` uses the default `.automatic` encoding.
- A terminal command touching ~/Downloads blocks on the Mac's "Farhand would like to access Downloads" prompt, which a remote user can't answer.
- Not Farhand: the Simulator typing tool once repeated "-" until ctrl-C; a retype was clean.

## Fix: ⌘⌥Esc from a client now opens Force Quit; test VM (2026-11-28)

Not released yet.

- **Symptom (user, from the iPhone):** ⌘ + ⌥ + esc in a session did nothing on the Mac.
- **Measured in a macOS 27.2.1 VM** (Virtualization framework, on BotDisk; see `/Volumes/BotDisk/FarhandVM/README.md`):
  - ⌘⌥Esc from the VM's hardware keyboard opens Force Quit.
  - The same keys through FarhandHost's `InputInjector` (Post Event granted, `CGPreflightPostEventAccess() == true`) do nothing.
  - Variants tried, all ignored: session tap, a private event source, a single flagged Esc.
  - Control: ⌘Space through the same path opens Spotlight, so injection works and only Force Quit refuses synthetic keys.
- **Fix (`ForceQuitPanel`, FarhandHost):** when Esc arrives with exactly ⌘ and ⌥ held, the host doesn't post it.
  - It activates Finder and presses the Apple menu's Force Quit… item through Accessibility. The item is matched by its ⌘⌥Esc shortcut, so it works in every language.
  - Finder rather than the front app, because a hung app's menus don't answer.
  - The modifiers still go through and are released. ⌘⌥⇧Esc, ⌘Esc and plain Esc are unchanged.
- **Evidence:**
  - `InputInjectorTests.testCommandOptionEscapeOpensForceQuit` and `testForceQuitMenuItemMatchesOnShortcut`.
  - In the VM with the real `InputInjector`: Force Quit Applications opens (39 ms in the prototype), also with TextEdit frozen in front (SIGSTOP), where it lists TextEdit.
  - Host-only; no iPhone update needed. Needs a Mac release to reach the installed host.

## Files both ways, display switching, HEVC and sharper still text (2026-11-28)

Not released yet. The user asked for items 6 (several monitors), 7 (sharper text) and 1 (file transfer, both ways) from the competitive review.

- **File transfer (README §6 Files):** new `fh-f` channel (reliable, ordered), `FileOffer → FileChunk (≤64 KiB) → FileEnd{sha256}`, receiver echoes `FileEnd` as the confirmation, `FileCancel` either way, odd/even ids per side. Partial `.part` files are renamed only after size and hash match and are deleted when a transfer fails or the session ends. Sender paces on `bufferedAmount` (1 MiB / 256 KiB). Limits: 16 GiB per file, 64 MiB for clipboard images, 8 incoming at once.
  - **Mac host:** received files go to ~/Downloads (the Dock stack bounces); a client's image lands on the clipboard; `FileRequest` sends what is copied (files › image › text). Setting **Allow file transfer** (default on); off → `HostFeatures.files = false` and offers are refused.
  - **iPhone/iPad:** Send Files (Files picker), Send Photos, Send Clipboard, Get What's Copied on the Mac, drag and drop onto the session; received files land in Documents (visible in Files › On My iPhone › Farhand) and can be shared from the menu. Progress pill with cancel.
  - **Mac client:** drop files onto the remote window, Send Files…, Send Clipboard, Get What's Copied There, Show Received in Finder.
- **Security:** received files are quarantined (`com.apple.quarantine`, agent "Farhand") before they get their name, so Gatekeeper checks them on first open, as with a browser download. No file transfer or `FileRequest` in terminal-only or paused sessions (they never get the clipboard either). Names are reduced to their last path component; nothing is written outside the incoming folder. Only an already paired, signed peer can open `fh-f`, and it can already drive the Mac.
- **Displays (README §6 Displays):** the host sends `DisplayList` (main display first, then left to right, mirrors left out) when channels open and on plug/unplug; `SelectDisplay` moves capture without using up the restart budget. Display picker on iPhone (options menu) and Mac (toolbar menu). A missing preferred display falls back to the main one.
- **HEVC:** the pinned WebRTC (stasel 158.0.0) packetizes H.265 but has no Apple encoder/decoder for it, so `HEVC.swift` adds VideoToolbox ones (realtime, Main, no reordering, parameter sets on keyframes, NV12 full range out). Offered first when both ends have hardware HEVC; setting **Use HEVC video** on Mac and iOS. RTX, RED and FEC are left out with HEVC: a 12 s probe showed **3 s freezes** (gaps 243, 3018, 3017 ms, 251 frames) with RTX, **none** without (≈700 frames, only a ≈200 ms warm-up gap); H.264 alone: 724 frames, no gaps.
- **Still-screen refinement (`StillRefinePolicy`):** when the capture repeats the same buffer, the encoder caps the max QP (30, then 24; 32/28 under 2 Mbps), then restores on motion.
  - Measured after scrolling dense text then holding still (`HEVCCodecTests.scrollThenStill`, real-time paced): **8 Mbps 22.4 → 39.5 dB PSNR, 3 Mbps 19.9 → 41.0 dB**; worst refined frame 361–395 KB.
- **Mixed versions (no change for existing setups):** the client still offers RTX/RED/ULPFEC; only a host answering an offer with H.265 leaves them out, so a new app with a 0.1.8 peer, or HEVC turned off, negotiates H.264 exactly as before (`CodecNegotiationTests`: answer SDP has rtx for H.264, no rtx/red/ulpfec for H.265). A 0.1.8 host closes the unknown `fh-f` channel without affecting the session, and sends no `HostFeatures`, so file and display items stay hidden.
- **4:4:4 chroma: not done.** Capture, WebRTC buffers and the Metal renderer are NV12 4:2:0 end to end; it would need a different pixel path and a profile libwebrtc doesn't negotiate.
- **Evidence:** loopback HEVC session: first frame 81–378 ms, 55–58 fps, codec `video/H265`. File upload over loopback **358 Mbit/s** on an idle machine (36 Mbit/s while the rest of the suite was building in parallel). New tests: `HEVCCodecTests`, `FileNameTests`, `FileTransferLoopbackTests` (both ways + clipboard, refused when off, partial dropped at session end), `DisplayTargetTests`, `HostFilesTests`. Real-device checks (phone ↔ Mac files, two monitors, HEVC on the iPhone) are still to do: steps in docs/verification.md.

## Direct paths before the relay: IPv6, router port mapping, path label (2026-11-28)

- **Released:** Worker deployed first (version 33439b6a, smoke test OK) so `session_quality.route` is accepted; Mac **0.1.8 (68)** published with `PUBLISH=1` (all live URLs verified); iPhone **0.1.8 (68)** uploaded to TestFlight ("Upload succeeded").

- **Why:** a phone on 5G reached the Mac only through the TURN relay (the user's sessions this morning, badge "Relayed"). Relay traffic is cheap (Cloudflare bills $0.05/GB after 1,000 GB a month) but adds latency.
- **Fallback order** (ICE priorities): same LAN → IPv6 direct → router-mapped IPv4 → STUN srflx → TURN relay.
- **IPv6:** no code change needed. A gathering probe showed the Mac already offers a global IPv6 host candidate ranked above IPv4. Why 5G sessions didn't use it is still unknown (carrier or router firewall); the new `route` field will say on the next 5G session.
- **Router mapping (`RouterPortMapper`, FarhandHost, written from the RFCs):** PCP (RFC 6887) → NAT-PMP (RFC 6886) → UPnP IGD (SSDP, only the default gateway's own answer is trusted; SOAP AddPortMapping with 718-conflict retry and 725 permanent-lease fallback). Session-only: 1-hour lease, refreshed at half-life, deleted on session end; refused when the router's external address is private (double NAT); a router that answers nothing isn't asked again for 10 minutes. `HostService` maps each local IPv4 UDP host candidate's port and sends the router's public address as an extra signed srflx candidate, again after ICE restarts; never with Always Relay. Mac setting **Allow direct connections through the router** (default on). The Mac Info.plist now has a Local Network usage string.
- **Path label:** `SessionStats.route` (`lan`, `ipv6`, `router`, `internet`, `relay`). The badge shows "Direct · IPv6", "Direct" or "Relayed" (hidden on LAN) on the phone, Mac client window, terminal and Mac menu; the HUD path row and `metrics.jsonl` carry it. Telemetry: `session_quality.route` appended to events.json; Worker counter `sq_route`; dashboard metric "How sessions connected".
- **Evidence:** `PortMappingWireTests` (7: PCP/NAT-PMP byte layouts, SSDP, description XML, SOAP faults, chunked HTTP); `RouterPortMapperTests` (6, fake routers on localhost: PCP map + release, NAT-PMP after PCP "unsupported version", UPnP with a 718 conflict + delete, double NAT rejected and deleted, silent router gives up in ~1 s and is cached, address off the router's network refused); `ConnectionRouteTests` (3); `PathBadgeTests`; Worker test for the route counts (123 pass). Live probe on this Mac: gateway 192.168.50.1 found, router answers none of PCP/NAT-PMP/UPnP (`mapping: none after 5.0 s`): UPnP must be turned on in the router before a 5G session can go direct this way.

## Fix: Wi-Fi → 5G recovery waited seconds for a keyframe (2026-11-28)

- **Measured on the iPhone (user's test sessions, 05:55–05:58 UTC):** Wi-Fi → 5G recovered in **6.9 s** (restart answered at 0.94 s) and **9.0 s** at 4K (answered at 0.77 s); 5G → Wi-Fi in 57–195 ms. At 05:57:08 the phone was already on the relay path with 0 fps: the link was up, but no decodable video arrived.
- **Cause:** the client sends a `KeyframeRequest` when it recovers, and the host ignored it (no case in `HostService`). The first picture on the new path waited for libwebrtc's own RTCP loss detection. The client's request also travels on the data channel, which may still be in SCTP retransmission backoff from the dead path.
- **Fix:** every encoder is wrapped (`KeyframeOnRequestEncoder`), and `KeyframeRequests.request()` makes the next frame a keyframe. The host calls it on the client's `KeyframeRequest` and by itself 0.3, 1, 2 and 3.5 s after answering an ICE restart. Host-only; no iPhone update needed.
- **Evidence:** `KeyframeOnRequestTests` (5), including the real VideoToolbox H.264 encoder emitting a keyframe for the frame after a request. Recovery time on a real failover still to be measured after the update.
- **Also in those sessions:** two ended with `error` 11 s after starting (05:45:09, 05:55:14): the display-sleep problem fixed in 0.1.6 below.

## Hotfix 0.1.6: sessions survive the display sleeping, the screen locking and display changes (2026-11-28)

- **Symptom:** a phone session ended "by an error" about 11 s after it started (07:45:09 → 07:45:20).
- **Cause (from the Mac's logs):** the session woke the sleeping display, as designed, and held `PreventUserIdleDisplaySleep`. Ten seconds later the lock screen turned the display off anyway: `pmset -g log` shows "Display is turned off" while Farhand's assertion was still active, and loginwindow logged `kLWLockFromDisplayDim`. ScreenCaptureKit stopped the stream (`didStopWithError`), and the host treated any stop as fatal and ended the session with `error`. The wake fix (80d5046) was only checked for the session starting, never for a session running past the first seconds after a wake.
- **Fixes (`ScreenCaptureMedia.swift`):**
  - While a session is live, the host re-declares local user activity every 4 s (`DisplayPower.declareActivity`, one reused assertion, released at the end). User activity is the signal that keeps a woken display on; the screen stays locked.
  - A stream that stops mid-session is restarted instead of ending the session: wake the display, wait up to ~10 s for it to be listed, start a new `SCStream` into the same WebRTC source and track. The client keeps the last frame meanwhile and gets the display info again. At most 3 restarts a minute (`CaptureRestartBudget`); after that, or if the restart fails, the session ends with a readable message (`CaptureError.stopped`).
  - Display changes (resolution, a display plugged in or out, a new main display) restart capture on the current main display, so the picture size and input mapping follow. Debounced 1 s; ignored when nothing changed (`DisplayGeometry`).
  - Errors from a stream that was already replaced are ignored. The stop reason's error code is now logged in public.
  - New telemetry error code `capture_restarted` (appended to events.json).
- **Evidence:** `CaptureRestartTests` (8, real ScreenCaptureKit): a stopped stream is replaced and frames flow again without ending the session; a stale stream's error is ignored; four stops in a row end the session with `CaptureError.stopped`; stopping releases the activity assertion; the restart budget and the display-change check. Not yet seen on a real lock-screen session; to confirm on the next phone session after a long idle.

## Hotfix 0.1.5: pill crash fix; Debug builds kept out of real data; idle install seen live (2026-11-28) ✅

- **Contents:** the session-pill crash fix (below); Debug Mac builds and `swift test` use `Application Support/Farhand-Debug`; a rejected trust list never overwrites an earlier `.rejected` file (test added). `scripts/test-all.sh` passed.
- **Incident:** running the Debug build to reproduce the crash shared the installed app's `Application Support/Farhand`. It couldn't verify the keychain-sealed `trusted-clients.json`, set it aside and wrote its own; later Debug runs overwrote the set-aside copy, and the installed app then rejected the Debug list (`badMAC`). This Mac lost its paired devices, so the iPhone's offers were refused as `unknown_sender` and the phone showed the Mac offline. The phone must be paired again; the server's pairing records are deliberately not trusted to rebuild the list.
- **Mac 0.1.5 (64):** published with `PUBLISH=1`.
- **Idle install verified live:** the installed 0.1.4 downloaded 0.1.5 at about 00:09, installed it at 00:11:05 after the 2-minute quiet period and relaunched itself, with no quit. Running 0.1.5 (64).
- **iPhone 0.1.5 (64):** uploaded ("Upload succeeded").

## Fix: Mac crashed when the session pill was hidden or updated (2026-11-28) ✅ released in 0.1.5

- **Symptom:** the installed 0.1.4 (and 0.1.3 before it) quit about a minute after launch, as a session began. Crash reports: `EXC_BREAKPOINT` from `+[NSApplication _crashOnException:]` in `_NSViewUpdateConstraints`. The log names the session pill's `NSPanel`: "marked as needing another Update Constraints in Window pass, but it has already had more Update Constraints in Window passes than there are views in the window".
- **Cause:** since 0.1.3 the pill's hide-on-click animation shrank the borderless panel to 24×12 pt while its `NSHostingView` (which sizes the window by default) wanted the pill's full size, and every `show()` swapped in a new hosting view. AppKit looped on constraint passes and threw.
- **Fix (`ControlledOverlay.swift`):** one reused hosting view with `sizingOptions = []` at a fixed frame inside a plain container; the panel is only ever the pill's size, and collapse/expand slide and fade it into the menu bar item instead of resizing it.
- **Evidence:** a debug launch flag `-FarhandOverlayDemo` cycles show / collapse / update / show. Before the fix it crashed within seconds (exit 133, same message, same `NSPanel`); after, 3/3 runs completed ("OVERLAY DEMO OK", exit 0) with no constraint warnings. `scripts/test-all.sh` passed, both apps 0 warnings.

## Released 0.1.4: idle install for Mac updates; Mac (Sparkle + DMG) and iPhone (TestFlight) (2026-11-27) ✅

- **Contents:** the Mac installs a downloaded update once it has been idle for 2 minutes (no hosted or terminal session, pairing, Farhand window or setup guide) and relaunches, instead of waiting for a quit (`IdleInstallGate`, unit-tested). `scripts/test-all.sh` passed before release (FarhandCore 149, both apps 0 warnings).
- **Mac 0.1.4 (61):** published with `PUBLISH=1`; the appcast lists 0.1.4, 0.1.3, 0.1.2, 0.1.1 and `latest.dmg` → `Farhand-0.1.4.dmg`.
- **This Mac updated by Sparkle:** the installed 0.1.3 checked the feed, downloaded and staged 0.1.4 within 5 s, and installed it on quit in 2 s; relaunched and running 0.1.4 (61), notarized. 0.1.3 predates idle install, so this update still went through a quit. The idle install-and-relaunch path is first exercised by the next release (0.1.4 → 0.1.5); not yet seen on a real update.
- **iPhone 0.1.4 (61):** archived and uploaded ("Upload succeeded"). TestFlight processing status not checked (App Store Connect session had expired).

## Released 0.1.3: Mac (Sparkle + DMG) and iPhone (TestFlight) (2026-11-27) ✅

- **Contents since 0.1.2:** real Settings screens on iPhone and Mac; Mac session pill hides on click and updates install automatically; iPhone card buttons (terminal); apps report `app_version` "test" outside a Farhand bundle so test runs stay out of analytics. Worker (deployed separately): `/admin` behind Cloudflare Access and rebuilt as a story (`/admin/api/overview`).
- **Before release:** `scripts/test-all.sh` passed (240 vectors, Worker 122, FarhandCore 146, FarhandClient 80, FarhandHost 42, Swift↔Worker e2e first frame 236 ms, both apps 0 warnings).
- **Mac 0.1.3 (58):** `release-mac.sh` with `PUBLISH=1` notarized and stapled the app and DMG, uploaded ZIP, DMG, `releases.json` and the appcast, and checked every live URL. The appcast lists builds 58, 53, 48; `latest.dmg` → `Farhand-0.1.3.dmg`. Installed Macs get it from Sparkle.
- **Sparkle verified end to end on this Mac:** the official 0.1.2 DMG was reinstalled to `/Applications` and its scheduled check made due; on launch Sparkle fetched the signed appcast, downloaded and verified the 0.1.3 ZIP and staged it; on quit it installed 0.1.3 (58) in about 2 s (still notarized, Gatekeeper accepted). The app does not relaunch after an install-on-quit, so a menu-bar host that never quits only updates at its next quit or restart.
- **iPhone 0.1.3 (58):** archived and uploaded ("Upload succeeded"; the WebRTC dSYM warning is expected). App Store Connect shows 0.1.3 (58) Processing; the Internal group gets it automatically once processing finishes.

## Released 0.1.2: Mac (Sparkle + DMG) and iPhone (TestFlight) (2026-11-27) ✅

- **Mac 0.1.2 (53)** with telemetry: both notarizations Accepted; `PUBLISH=1` uploaded ZIP, DMG, `releases.json` and the appcast, and checked every live URL. `latest.dmg` → `Farhand-0.1.2.dmg`; the appcast lists builds 53, 48, 37. Installed Macs get it from Sparkle.
- **iPhone 0.1.2 (53)** archived (Release, automatic signing) and uploaded to App Store Connect ("Upload succeeded"). The TestFlight group "Internal" (2 testers) has automatic distribution for Xcode builds, so it reaches them after processing. Export compliance comes from `ITSAppUsesNonExemptEncryption = false`.
- **Analytics Engine** enabled on the Cloudflare account; `farhand_events` receives events (5 from the production test sessions).

## Telemetry, security log, admin dashboard, privacy page (2026-11-27) ✅ automated, ⏳ live use

- **Contract:** `protocol/telemetry/events.json` is the single allowlist; the Worker imports it and a Swift test checks the app enums match it in both directions.
- **Worker:** `POST /api/v1/telemetry`, `PUT /api/v1/telemetry/preference`, `POST /api/v1/telemetry/diagnostics`; server-side events (auth, registration, pairing, session start/end, ICE, revoke) into Analytics Engine `farhand_events`; D1 `device_days` (DAU/WAU/MAU, cohorts), `daily_counters` (funnel, features, errors, downloads, update checks, quality histograms), `crash_reports` (90 days), `security_events` with IPs (30 days, always on), `blocked_networks` (IP/CIDR/ASN, manual + automatic after >30 failures/hour). `/admin` dashboard behind Cloudflare Access (404 until configured); email alerts and daily summary via Email Routing (skipped until bound). Opt-out per device stops product analytics on the server too.
- **Apps:** `TelemetryClient` (disk queue, 50-event batches, 60 s flush, backoff, 7-day drop), session quality on both sides, network switch recovery, Mac onboarding funnel, feature and error events, MetricKit diagnostics on Mac and iOS. "Share usage data" is on by default; turning it off asks for confirmation (Mac Settings, iOS gear menu); a one-line notice with the privacy link on Mac onboarding and the iOS first-run screen.
- **Site:** `/privacy/` page; download links tagged `?src=site` so DMG downloads from the website are counted.
- **Tests:** Worker 117 (50 new), FarhandCore 145 (19 new), FarhandClient 80, FarhandHost 42, protocol 240; both apps 0 warnings (`test-all.sh` "All checks passed").
- **Still to do:** the 🔑 Cloudflare steps in setup.md §1c (Access, Email Routing, optional AE token, Web Analytics off); confirm events arrive from real devices after 0.1.2.

## Mac downloads and auto-update live (2026-11-27) ✅

- **Sparkle feed live.** R2 bucket `farhand-updates` (location EEUR) bound as `UPDATES`. Update tested end to end: build 32 run from a scratch folder fetched the feed (signature OK), downloaded and verified the ZIP, and was replaced by build 37 on quit, still "Notarized Developer ID".
- **DMG + website downloads.** `release-mac.sh` now also builds a signed, notarized, stapled DMG and `releases.json`. `PUBLISH=1` uploads ZIP → DMG → list → appcast and compares every live URL with the local file. The Worker redirects `/downloads/latest.dmg` to the newest DMG (tests: 67 pass). The website's Get Farhand section shows the latest version on the button and a table of all versions, and the button works without JavaScript.
- **Released 0.1.1 (build 48)** from `main`, which now includes the Terminal feature and the website. Both notarizations were Accepted. Live: `/appcast.xml`, `/downloads/Farhand-0.1.1.{zip,dmg}`, `/downloads/releases.json`. Verified in the browser: "Download for Mac · 0.1.1" and the version table.
- **This Mac runs the official build.** `/Applications/Farhand.app` was replaced with the app from the DMG downloaded from `https://farhand.pmnotes.ai/downloads/latest.dmg` (SHA-256 matches `releases.json`; `spctl`: Notarized Developer ID). The first launch waits for macOS's "downloaded from the internet" confirmation.
- Fix found by the first run: `hdiutil attach -mountpoint` inside the build folder was refused, so the script now mounts under `/Volumes`.
- `CLAUDE.md` added: architecture, commands, release flow, gotchas.

## Product website and home-screen polish (2026-11-27) ✅ local, ⏳ deploy

- **Website** in `site/`, served by the Worker at `https://farhand.pmnotes.ai/` as static assets: hero, measured numbers, how pairing works, input modes, features, security model, download (marked "coming soon") and FAQ. Dark theme with the app's tokens. No third-party requests; CSP `'self'`. Checked at 1280 px and 375 px. `wrangler dev` routing: `/` → site, `/pair`, `/api/v1/*` and AASA → Worker, unknown paths → 404. Worker tests: 66 pass. Not yet deployed.
- **Screenshots** are real Simulator captures against the production Worker, with a staged headless host (`FARHAND_DEMO_FRAME`, see setup.md §1b), so no real screen content appears.
- **iPhone home: duplicate Macs hidden.** Re-pairing a Mac (new identity) left the old entry as an offline duplicate. The list now shows one card per name and platform: the online one, else the most recently seen, else the newest pairing (`ClientDirectory.dedupedByName`, `HostDedupeTests`). Hidden entries stay trusted.
- **iPhone home: last screen on the card.** A snapshot saved at the end of a session didn't appear until relaunch, because the row compared equal and SwiftUI skipped the redraw. `HostRow.snapshotDate` fixes that, and the home screen reloads it when a session closes. The card was redesigned: the snapshot fills the card (still downscaled and blurred, F-12), with a status pill, the name over a gradient, and "Last seen …" when offline.
- DEBUG-only `FARHAND_DEBUG_INVITE` launch variable on iOS, because Simulator builds can't open universal links.
- FarhandClient: 71 tests pass. `build-apps.sh`: both apps build with 0 warnings.

## Terminal: a shell on the Mac from the iPhone (2026-11-27) ✅ automated, ⏳ hardware

- **What:** a full-screen terminal into the paired Mac, over the same signed, DTLS-protected WebRTC session (no SSH, no open ports). Open it with the terminal button on a host card (or the card's context menu → Open Terminal).
- **Protocol:** `TerminalOpen/Input/Resize/Output/Exit` (ChannelMessage 40–44, reliable `fh-r`) and `SessionOptions.terminal_only`. A terminal-only session starts no capture and sends no video, so it works without Screen Recording permission and ignores pointer/keyboard/clipboard input. Documented in protocol/README.md §6 (Terminal); 7 new channel vectors plus `offer_terminal_only`; `protocol/tools` verifies 240/240.
- **Mac host:** the user's login shell (`getpwuid` → `pw_shell`, fallback `/bin/zsh`, argv0 `-zsh`) in their home folder on a forkpty PTY, with a clean environment (`TERM` from the client, `COLORTERM=truecolor`, UTF-8 `LANG`/`LC_CTYPE`, `IUTF8`). Output is coalesced (≤16 KiB / ~8 ms); PTY reads pause while the data channel has >1 MiB queued. Every stop path (End on either side, the emergency hotkey, Pause, Revoke, a replacing session, timeouts) hangs up the shell: SIGHUP to every process in its session, SIGKILL after 1 s. New setting **Allow terminal access** (Settings → This Mac, on by default; stored in the authenticated trust store like Pause); turning it off hangs up a running terminal. The amber indicator reads "Terminal open from …".
- **iPhone:** SwiftTerm 1.11.2 (MIT, exact pin) themed with Farhand's tokens (16-colour palette from teal/amber/danger on 0x0B0D10, teal caret, SF Mono 13 pt, pinch to resize), a slim top bar (host, status dot, Relayed badge, Done), a key row above the keyboard (esc, sticky ctrl, tab, repeating arrows, | ~ / -, paste, hide keyboard) and a calm exit card with Reconnect. Debug builds: launch with `-FarhandTerminalDemo` for a local pretend shell.
- **Tests:** FarhandCore 126 (7 new: loopback terminal-only session piping bytes with screen permissions missing, refusal when turned off, replace, hotkey/pause/revoke/client-end hang-up, validation), FarhandHost 42 (10 new against a real PTY: output + exit status 3, cwd/env/tty, resize via SIGWINCH, input, 128+signal, chunking, hang-up kills a job-control background job, login shell), FarhandClient 76 (9 new: open with view size, piping both ways, chunked paste, exit/reconnect, timeouts). Zero-warning Release Mac and Debug iOS-simulator builds.
- **Not done:** end-to-end against a real paired iPhone and Mac; the Mac client has no Terminal screen yet (iOS first). iOS suspends a backgrounded app, so the host's liveness check ends a terminal session about 12 s after you leave the app.

## Worker deployed to production (2026-11-27) ✅

- **Deploy from scratch:** `scripts/deploy-worker.sh`, run after `wrangler login`. No other manual steps.
  - It created D1 `farhand` (`96ea992a-…`) and applied the schema.
  - All 29 tests passed, then it deployed.
  - It registered `farhand.pmnotes.ai` as a Workers custom domain, which created the DNS record and certificate automatically.
  - It generated `TOKEN_SECRET`, and the smoke test passed.
- **Live checks:** `/pair` returns 200, the AASA file is served, and `/api/v1/ice` without a token returns 401.
- **Swift ↔ production Worker** (`LiveWorkerTests` with `FARHAND_WORKER_URL=https://farhand.pmnotes.ai/api/v1`), **3 of 3 runs pass**. Each run covers: auth, the host room (Durable Object), QR invite, SAS matching on both sides, approve, D1 pairing, the host listed online, a signed offer and answer through the room, video, key input reaching the host, and revoke ending the session and removing access.
  - Pairing protocol: **341–424 ms**.
  - First frame: **329–354 ms**. Signaling crosses the internet to Cloudflare; the media path is local loopback.
- **Not done:** TURN secrets aren't set yet, so `/ice` is STUN-only until you create the Realtime TURN key (setup.md §1 step 3). `APPLE_TEAM_ID` is still empty, so the AASA file shows `TEAMID`. The test runs left six test devices (named "Test Mac" and "Test iPhone") in D1; they're harmless.

## M2–M4: Apple packages, Mac host and client, iPhone app (2026-11-27) ✅ automated, ⏳ hardware

**FarhandCore** (shared Swift)
- Device identity (Keychain, or a file fallback for unsigned builds).
- Signed peer messages, with checks for key, signature, recipient, ±120 s skew and replay.
- QR pairing (MAC, signatures, 6-digit SAS).
- Worker API client and room WebSocket client with heartbeat and backoff.
- WebRTC wrapper: H.264 forced first with the level raised to 5.2, VideoToolbox encode and decode, and data channels `fh-u` (unreliable) and `fh-r` (reliable).
- HostService and ClientSession, with ICE restart on network change.
- Trust is split into `trusted-clients.json` and `trusted-hosts.json`. Without the split, a Mac you paired *to* could have controlled *you*. A test covers this.
- **20 tests** (one skips unless a Worker URL is set):
  - vectors cross-checked with Node;
  - pairing flow;
  - loopback sessions: tampered offer rejected end to end, revoked device refused, server refuses unpaired device, revoke ends a live session, ICE restart recovers, paused host rejects;
  - the live Worker test.

**FarhandClient** (shared by the iPhone app and the Mac client)
- Metal NV12/I420 renderer (BT.709). It keeps the last frame, so a stall freezes the picture instead of going black.
- Viewport math: fit/1:1, zoom around an anchor, pan clamping, follow-cursor.
- Gesture interpreter for trackpad and touch modes:
  - tap, double-tap (clickCount 2), two-finger tap for right-click, two-finger natural scroll with momentum;
  - double-tap-and-hold drag, long-press right-click;
  - pinch zoom around the cursor.
- Key mapping: macOS kVK→HID, generated from the protocol table; iOS UIKey HID; left/right modifiers; sticky ⌘⌥⌃⇧.
- Session model, client directory (pairing, online status), snapshot store (blurred last frame while connecting), theme tokens, Relayed badge, stats HUD.
- In release builds, a pairing QR can't redirect the app to another server.
- **29 tests**, including a real offscreen Metal render that checks colour conversion within ±3 and that the letterbox stays dark.

**FarhandHost** (macOS)
- ScreenCaptureKit capture:
  - NV12 output, scaled on the GPU to the quality profile, into a WebRTC screencast source;
  - on a static screen, the last frame is re-sent at 5 fps, so keyframe requests and new viewers always get a picture;
  - the cursor is drawn into the video only for phone clients (a Mac client uses its own zero-latency cursor);
  - Farhand's own windows are left out of the capture.
- CGEvent injector:
  - absolute moves and drags, clicks with clickCount, pixel scroll with phase and momentum;
  - HID→kVK keys with the Fn and numpad flags real keyboards set;
  - Ctrl↔⌘ swap, Unicode text, clipboard;
  - `releaseAll` lifts held keys and buttons, so nothing stays stuck.
- Permissions (Screen Recording, Accessibility, login item) with deep links. Carbon global hotkey ⌃⌥⌘. Display-sleep assertion.
- **13 tests**. `CaptureE2ETests` runs real ScreenCaptureKit → H.264 → decode and skips unless the test runner has Screen Recording.

**Mac app** (`apple/Apps/Mac`, XcodeGen target `FarhandMac`)
- Menu bar app with launch at login.
- Onboarding checklist, pairing window (QR, copy link, countdown, SAS approve or reject).
- Menu: status line, amber "Controlled from <device>" state, End Session, Pause, Paired devices with Revoke.
- While a session is live: an amber pill at the top of the screen that ignores the mouse, the global hotkey, and a display-sleep assertion.
- Client window:
  - absolute pointer, fit/1:1, full screen, quality menu;
  - optional ⌘Tab and system-shortcut passthrough through a CGEventTap;
  - ⌃⌥⌘. releases the keyboard;
  - clipboard is pushed when the window gains focus.
- Settings: swap Ctrl/⌘, force relay. Sparkle starts only once a public key is set.

**iPhone app** (`apple/Apps/iOS`, target `FarhandiOS`)
- Home: host cards with the last screenshot and online state.
- QR scanner (AVFoundation) and universal link or `farhand://` pairing, with an SAS screen.
- Full-screen session:
  - raw multi-touch fed to the interpreter;
  - soft keyboard through UIKeyInput, and a hardware keyboard through UIPress HID codes;
  - floating toolbar: keyboard, sticky ⌘⌥⌃⇧, special keys row, trackpad/touch toggle, quality, End;
  - a light haptic on the first frame; the idle timer is off during a session.

**Worker**
- Added `/appcast.xml` and `/downloads/*`, served from an optional R2 bucket for Sparkle. **29 tests.**

**Measured** (this Mac, Apple silicon, in-process with the WebRTC loopback adapter):

| What | Result |
|---|---|
| Live Worker (`wrangler dev`: real WebSocket, D1, Durable Object), QR → SAS on both sides → approve → paired | **74 ms** |
| First decoded frame after connect | **217–358 ms** |
| Synthetic loopback, 1920×1080 at 60 fps, H.264 (VideoToolbox) | first frame 229–244 ms |
| Synthetic loopback, data-channel round trip | median 0.2 ms |
| Synthetic loopback, estimated video latency | ~29 ms |

**Builds:** `scripts/build-apps.sh` builds FarhandMac and FarhandiOS (simulator) unsigned, with **0 warnings**. One line from Apple's AppIntents metadata tool is filtered, because it is a tool log message and not a diagnostic. The iPhone app was launched in the iOS 27.2 simulator, and the home screen renders as designed.

**One command:** `scripts/test-all.sh` runs the protocol vectors, worker typecheck and tests, all Swift tests with a zero-warning gate, the live Swift↔Worker test against `wrangler dev`, and both app builds. Everything passes.

**Client → host input, end to end** (`FarhandHost/ClientToHostInputTests`, 5 tests). Input goes from the client UI layer through a signed WebRTC session into the real `InputInjector`, which posts to a recording sink.
- **Mac client:**
  - the absolute pointer lands at exact display coordinates through the letterbox;
  - double-click carries clickCount 2;
  - ⌘C keeps the correct flags, and ⌘ is released afterwards;
  - scroll direction is correct;
  - **every mapped macOS key** round-trips kVK→HID→kVK to the same key, in order.
- **iPhone client:**
  - tap → click, two-finger tap → right-click;
  - two-finger swipe → scroll in the natural direction;
  - one-finger move → pointer move;
  - sticky ⌘ + "a" → ⌘A, then ⌘ is released;
  - Unicode text and backspace arrive correctly.
- **Swap Ctrl/⌘:** Ctrl-C arrives as ⌘C.
- **Hotkey end:** returns in under 1 s and releases a held Shift and mouse button on the host.

**Waiting on you** (see `docs/setup.md`, `docs/verification.md`):
- Cloudflare login, TURN key and deploy.
- ~~Apple Team ID and signing, Developer ID, notarization profile, Sparkle key.~~ Done on 2026-11-27. Team WM5L4JJN9A. A Developer ID Application certificate is in the login keychain. The `farhand-notary` profile uses an App Store Connect API key; a test submission was accepted. The Sparkle key is in the keychain, and its public key is committed. F-39 is fixed: the app requires a signed feed, and `release-mac.sh` builds `appcast.xml`, signs it with `sign_update` and verifies it.
- Screen Recording for the real-capture test.
- Measurements on real devices over Wi-Fi, 5G and NAT.

## M1 — Protocol + Worker (2026-11-27) ✅

**Protocol** (`/protocol`)
- Five proto files cover the whole contract: common, signaling, peer (signed), pairing, data channel.
- `scripts/codegen.sh` generates JS (reference tools), TS (Worker) and Swift (FarhandCore) from them.
- The Node reference implementation (`protocol/tools/farhand.mjs`) covers Ed25519/X25519, signed peer messages, pairing MAC/signatures/SAS, invite URL, auth signature, and seq compare.
- Test vectors are generated deterministically: keys, 11 peer-message cases (4 valid; 7 that must be rejected: tampered SDP, flipped signature bit, impostor key, unpaired sender, revoked sender, wrong recipient, stale), replay, pairing (SAS `475344`), auth, 19 channel messages, 6 seq cases, 3 signaling frames, and the HID table (126 keys, with macOS kVK and Windows scan codes).
- `npm run verify` checks the vectors from the JSON alone: **224 passed, 0 failed**.
- README: primitives, REST API, room rules, pairing, signed SDP rules, data channels, video, versioning.

**Worker** (`/worker`)
- Routes: `/auth/challenge`, `/auth/token` (Ed25519 challenge–response → 1 h HMAC token), `/auth/apple` (RS256 JWKS verification, links to D1 `users`), `/me`, `/hosts`, `/pairings` GET/POST/DELETE, `/ice` (Cloudflare TURN `generate-ice-servers`, port 53 filtered, STUN fallback, `FORCE_RELAY` env / per-device / query), `/rooms/{host}/ws`, `/pair` landing page, AASA.
- `HostRoom` Durable Object, using the hibernation API:
  - Roles are host, client and pairing guest. Guests are allowed only while a pairing window is open, and the window caps at 600 s.
  - Relay goes only client→host or host→client, and the server stamps the sender.
  - Presence is broadcast, and the host's online state is written to D1.
  - `ping`/`pong` auto-response. The alarm sweep drops sockets after 60 s of silence.
  - A device that reconnects replaces its old socket. A revoked device is kicked at once.
- D1 schema: `users`, `devices`, `pairings` (`migrations/0001_init.sql`).
- **`npm test`: 28 passed**. Tests cover auth, room roles, the full pairing flow, relay rules, revoke-kick in < 1 s with reconnect refused, presence, heartbeat, the pairing window, TURN minting and fallback, Apple token checks, pages, and cross-implementation vectors (WebCrypto verifies Node signatures). `tsc --noEmit` is clean, and the `wrangler deploy --dry-run` bundle is 175 KiB.

## Host wake behaviour (2026-11-27)
- **Sleeping display:** a session started while the Mac's display slept failed with "CaptureError error 0", because ScreenCaptureKit lists no displays then. The host now declares user activity to wake the display, waits up to about 4 s for it to be listed, and keeps it awake while streaming (`DisplayPowerTests`, 80d5046).
- **System sleep:** while hosting isn't paused, the host now holds `PreventUserIdleSystemSleep`. The display may sleep, but the Mac stays reachable through the relay. Settings → "Keep this Mac awake for remote control", on by default. After a wake, signaling reconnects immediately.

## Session fixes and retests (2026-11-27, 16:00–16:40)
- **"Didn't answer" on Wi-Fi and 5G.** The Release build keeps its device key in the keychain, so it came up as a new identity. The phone kept calling the old host ID, which nobody was listening on. After re-pairing, the host traced the full setup: offer → ICE 0.15 s → capture 0.43 s → answer sent 0.48 s → connected at +0.51 s. First frame on the phone: 1004 ms on Wi-Fi (check 2).
- **Capture timer crash** when a stop raced a capture start (a suspended DispatchSource was released, which traps): fixed, and `CaptureE2ETests` passes with real capture (862c3dc).
- **Host tracing:** `FARHAND_DEBUG=1` now writes timestamped lines to stderr unbuffered. Before, stdout was block-buffered and never reached the log file.
- **iPhone pinch-out to zoom out** failed in trackpad and touch modes: a wide pinch moved the centroid past the scroll threshold first, so it became a scroll. Pinch vs scroll is now decided by which dominates, spacing change or joint travel (`testWidePinchCloseZoomsOutNotScrolls`, abd9d38).
- **Check 6 re-run on the physical iPhone (14:21):** Wi-Fi turned off at about 14:21:11, and video was flowing again over the 5G TURN relay by **14:21:16** (`net=cellular`, `prflx/relay`, 19–23 fps). Never black (screenshot from the user). Bug: the "Reconnecting…" overlay stayed although video and typing worked, because WebRTC moved paths without leaving "connected", so no recovery event fired. The fix ends the reconnect once frames decode on a connected link (`MediaRecoveryRuleTests`, bae2310). Installed on the phone; an on-device confirmation of the overlay clearing and the measured `recover` ms is still to do.
- **Latency watch:** the phone showed jitter-buffer 91–93 ms (estimate 120 ms on Wi-Fi), above the 100 ms target in check 5. To investigate.
- **macOS VM for checks 1 and 8:** `farhand-vm` (macOS 27.2.1, lume, on BotDisk). Farhand's onboarding appears at launch, and Screen Recording opens in Settings with Farhand listed within about 40 s. Granting it needs the VM user's password, which the user types. Also found: a dev-signed build copied in is rejected by Gatekeeper (`spctl`) if quarantined. The fresh-Mac run must use the notarized Developer ID build.
- **Check 1 on the fresh VM (16:33–16:44):** launch → onboarding shown at once; Screen Recording opened in Settings with Farhand listed and the password prompt reached about 45 s after launch (the user typed the VM password; Accessibility likewise). After the macOS relaunch, the menu showed Ready with no setup left, and the QR appeared about 20 s later. Robot-driven clicking time, excluding waiting on the password, is about 65 s plus typing the password: under 2 min, but no single uninterrupted stopwatch run yet. **Pairing (this Mac as client, typed-code flow): 29.8 s** from QR shown to the code approved, driven by screenshots and synthetic clicks (a person is faster). Gap: after granting Screen Recording, macOS quits the app and onboarding doesn't come back on relaunch.
- **Check 8, direction 1 (this Mac controls the VM), 16:44–16:49:** paired, connected on a direct path, 1920×1080 H.264. First frames: 5936 and 3655 ms on the first runs (VM just set up), then **1052 ms** once tracing was on. VM host trace: offer → answer sent 0.36 s, first captured frame 98 ms after capture start. Bug found and fixed: the host left **all** of Farhand's windows out of the stream, so the controller couldn't see Farhand's own menu bar menu. Now only the windows that show codes (Pair a Device, Connect) and the "controlled" pill are excluded, refreshed every second. Verified: the VM's Farhand menu appears in the stream.
- **Check 8, direction 2 (the VM controls this Mac), 17:00–17:03:** fixed the stale pairing screen first (Pair New Device now always starts a new invite unless a code is already showing). Then: paired, connected on a direct path, 2560×1440 H.264, 57 fps, ~30 ms estimated latency, RTT ≤1 ms. **First frame 1353 ms** on the VM client. Host trace: offer → answer sent 60 ms, first captured frame 181 ms after capture start. Input verified: a click in the VM's stream moved this Mac's cursor to the matching point on its main display. **Check 8 passes in both directions.**
- **Check 8 extras, VM → this Mac (17:09):** with **Always relay** on, the VM client connected through Cloudflare TURN (`path=relayed local=relay remote=relay`), 2560×1440 H.264 at 53–63 fps, RTT 11–81 ms, estimated latency 66–94 ms, **first frame 2776 ms** (the relay limit isn't a spec item; the LAN limit of 2 s applies to direct paths). Ending the session from the VM: the host on this Mac closed the peer connection at 196.874 s and the VM logged "end" at 197.134 s, so **End stops the stream in well under 1 s**.
- **Check 1 gap fixed (17:05):** onboarding didn't come back after macOS relaunched the app post-permission. Cause: a race at launch. The window opener was set in the menu bar label's onAppear, which can run after applicationDidFinishLaunching asks for the onboarding window, so the request went nowhere. Requests are now queued until the opener exists. Verified on the VM: relaunched with onboarding unfinished, and the "Set up Farhand" window appeared (behind the frontmost app when launched over SSH, because macOS declined the activation).
- **Deployed and re-verified (17:13–17:20):** `scripts/test-all.sh` → "All checks passed": protocol vectors 224/224, Worker 66/66, FarhandCore 117, FarhandClient 67, FarhandHost 32, both apps built with 0 warnings (check 10). `node protocol/tools/verify-vectors.mjs` re-run on its own: 224 passed, including the signed-SDP vectors (`offer_valid`, `offer_tampered_sdp`, `offer_flipped_signature_bit`, `offer_impostor_key`, `offer_unpaired_sender`, `offer_revoked_sender`) and the input-event vectors (pointer, scroll, key chords), with the README sections 1–8 (check 9). **Worker deployed to production** with `scripts/deploy-worker.sh`: version 5897dcc6, smoke test OK. This puts the dead-socket routing fix (38a71ec, the 5G "Starting secure session" hang) live. The latest iPhone build is installed on the phone and the latest Mac build in /Applications. The test VM and the lume tool were removed afterwards (VM disk, installer image, shared folder, config).
- **Phone session after the deploy (17:26–17:29, read from the phone's metrics log):** connect on Wi-Fi, **first frame 1423 ms** (limit 2 s), direct path, 1920×1080, RTT 6–13 ms, estimated latency 31–53 ms, up to 80 fps while the screen changed. Wi-Fi turned off at about 17:27:18: video came back over cellular through TURN (`net=cellular`, `prflx/relay`) with **recovery 5781 ms**, still over the 5 s limit. The session then ran about 85 s on cellular (RTT 56–90 ms, estimated latency 64–81 ms), so the deployed Worker fix works for a cellular client with the host behind home NAT. Cellular → Wi-Fi: **38 ms and 177 ms**. No 5G connect from scratch in this run, and gestures leave no trace in the metrics log.
- **Wi-Fi → cellular fix (17:31):** the client retried the ICE restart every 4 s while reconnecting, even after the host had answered and ICE was still checking the new path. The 4 s retry threw that away and started over, which fits both 5781 ms today and 5893 ms this morning (4 s plus a second restart). Now a retry only goes out when the restart is unanswered, ICE failed, or it was answered 8 s ago without connecting (`MediaRecoveryRuleTests`, 2 new tests; FarhandCore 119 pass). Installed on the phone and this Mac; needs one more Wi-Fi-off run on the phone.
- **Phone re-run after that fix (17:34):** Wi-Fi first frame **980 ms**; Wi-Fi → cellular **6143 ms** (still over 5 s, so the retry theory wasn't the main cause); cellular → Wi-Fi 100 ms and 5 ms. No 5G connect from scratch in this run.
- **Next attempt (17:40):** (1) `shouldPruneTurnPorts` is now off, so WebRTC keeps a relay allocation on each network instead of pruning to the best one; a cellular relay pair can be ready before Wi-Fi drops (carrier NAT to home NAT needs a relay). (2) The `recovery` metric now records when each step happened (`at_answer`, `at_connected`, `at_media`, `at_frame`, `at_retry`, in ms from the start), so the next run shows where the time goes. Installed on the phone and this Mac; FarhandCore 119 and FarhandClient 67 tests pass.
- **Phone run on that build (17:40–17:46), and sign-off:** Wi-Fi blip recovered in 502 ms; cellular → Wi-Fi 151 and 78 ms. Wi-Fi → cellular: the first new frame was drawn **9109 ms** after the path change, on a TURN relay over cellular. The step timings exposed a false "recovered" signal: frames decoded just before Wi-Fi dropped counted as recovery (`at_media` 451 ms), which ended the reconnect early and stopped the restart retries. Fixed: the frame baseline resets when a restart starts (installed on the phone, FarhandCore 119 pass, not re-measured). **The user tested gestures, keyboard and the network switch on the phone and reported them fine, accepted a switch time of about 5 s as good enough, and asked to stop work on this (17:50).** So check 6 is accepted by the user, not measured under 5 s.
- **Distribution build 0.1.0 (22), 17:51:** `VERSION=0.1.0 FIRST_RELEASE=1 DEVELOPMENT_TEAM=WM5L4JJN9A scripts/release-mac.sh` from the pushed main (9676a47), exit 0. Developer ID signed, notarized (status Accepted), stapled; the copy unpacked from the ZIP passes `spctl` ("Notarized Developer ID", Alexandru Roman (WM5L4JJN9A)) and `stapler validate`. Output: `apple/.build/release/0.1.0-22/Farhand-0.1.0.zip` (16 MB) and a signed `appcast.xml`. Not uploaded to farhand.pmnotes.ai yet (setup.md §2b).
- **5G "Starting secure session…" from scratch:** the host answered in 0.36 s but the phone never got it. Worker bug: relays went to `getWebSockets(id)[0]`, which can be a replaced socket that never finished closing after its network vanished. Fixed: relays go to the newest open socket (`pickLiveSocket` tests, 66/66 Worker tests). **Not deployed yet.**

## MVP acceptance checks

| # | Check | Status | Evidence |
|---|---|---|---|
| 1 | Fresh Mac → permissions → QR < 2 min; pairing < 30 s | 🟡 | Onboarding checklist and deep links built. Pairing protocol over the real Worker takes 74 ms. **App-level pairing timed (2026-11-27):** the iPhone app (Simulator) opened a real invite link against the production Worker and a headless host, and pairing finished **0.52 s** later, with the SAS approved automatically. A person reading and comparing the six digits adds a few seconds, still far under 30 s. Still needed: a timed run on a fresh Mac, from permissions to QR (verification.md §1). **Mac client pairing with the typed-code flow (2026-11-27 14:46):** the signed Mac app paired with a separate host identity (headless host with real capture, through the production Worker) in **1.56 s**, measured from pressing Pair to "Paired", including the host typing the 6-digit code. A user typing the code takes a few seconds. Still needed: the fresh-Mac permissions → QR timing. |
| 2 | First frame < 2 s LAN, < 3 s 5G | ✅ | **Physical iPhone, read from the on-device metrics log (`docs/evidence/iphone-metrics-1048.jsonl`).** Wi-Fi/LAN: **617, 398, 419, 438, 495 and 816 ms** (limit 2 s), direct host-to-host path, 1920×1080 H.264, RTT 6 ms. Cellular, with Wi-Fi off in Settings: **2235 and 1945 ms** (limit 3 s), TURN-relayed. 329–354 ms with signaling through the **production** Worker (media in-process); 606 ms even when forced through TURN. **Real ScreenCaptureKit capture** (CaptureE2ETests, Screen Recording granted): first frame 730 ms at 2560×1440. **iPhone app (Simulator) → production Worker → real-capture host, direct path** (`prflx/host`): first frame 890 ms, 1920×1080 H.264 (`docs/evidence/check2-direct-stats-ios-sim.png`). (The physical-iPhone Wi-Fi and cellular runs at the start of this row supersede the old "still to do".) **Regression and fix:** in the afternoon, 5G sessions hung on "Starting secure session" because the Worker's Durable Object routed to a dead socket after hibernation (fix 38a71ec, deployed as version 5897dcc6 at 17:15). A 5G retest on the phone after the deploy is still to do. |
| 3 | Client on 5G, host behind NAT, no VPN | ✅ | **Verified 2026-11-27, 12:35–12:37:** the physical iPhone on cellular (`net=cellular`, Wi-Fi off) controlled this Mac behind the home router's NAT, with no VPN. ICE chose a TURN relay: local `prflx` (carrier NAT), remote `relay`, which is expected for carrier NAT to home NAT. RTT 57–99 ms, rising to about 270 ms late in one session as cellular conditions changed. Sessions ran 24 s and 50 s and ended by the user. Evidence: `docs/evidence/iphone-metrics-1048.jsonl`. The same Worker regression as in check 2 broke 5G sessions later in the day; the fix is deployed (5897dcc6), and a retest on the phone is still to do. |
| 4 | FORCE_RELAY works via TURN, "Relayed" badge | ✅ | **Verified on screen against production (2026-11-27).** Cloudflare Realtime TURN key `farhand` is stored as Worker secrets. The iPhone app (Simulator) paired through the production Worker with a headless host running real ScreenCaptureKit (`ManualHostTests`), with **Always relay** on. The session showed the **Relayed** badge with stats `relayed relay/relay`, 1920×1080 at 56 fps H.264, rtt 11 ms, first frame 907 ms, 1406 frames, 0 dropped. Screenshots: `docs/evidence/check4-relayed-badge-ios.png`, `check4-relayed-stats-ios.png`. Automated: `FARHAND_FORCE_RELAY=1 … LiveWorkerTests` gives `path=relayed local=relay remote=relay`. |
| 5 | LAN latency < 100 ms; 1080p+ 30–60 fps; input correct on iPhone + Mac | 🟢 | **Physical iPhone on Wi-Fi (12:32–12:34):** 1920×1080 H.264, direct LAN path, RTT 6–9 ms, decode 2–3 ms. It ran at **56–58 fps while the screen was changing** and dropped to about 5 fps when idle, because ScreenCaptureKit only sends changed frames. The latency estimate was 52–65 ms while active. It read about 237 ms when idle because the frame term used the idle fps; that's now floored at 30 fps (`SessionStatsTests`). Glass-to-glass and input on the device are still to do. Loopback 1080p60 H.264, ~29 ms estimated. Real SCK capture on this Mac: 2560×1440 at 23.8 fps on a mostly idle screen (SCK only delivers changed frames, so this is a floor, not a cap). Input is verified end to end, from both clients' UI layers to host CGEvents (`ClientToHostInputTests`, every key round-trips). Needs glass-to-glass measurement and fps while dragging, on devices. **Glass-to-glass measured (2026-11-27 14:49):** a 240 Hz millisecond clock on screen, streamed to the Mac client. Each screenshot shows the real clock and its streamed copy, read by OCR. Results: **66, 66, 67, 83, 83, 66 ms** (limit 100 ms), 2560×1440 at about 56 fps, H.264, direct path. Evidence: `docs/evidence/check5-glass-to-glass-mac-client.png` (68615 vs 68532). Caveat: client and host ran on the same Mac, so there was no Wi-Fi hop; the iPhone over Wi-Fi had RTT 6–9 ms, which adds about 3–5 ms one way. **Mac client input verified in a live session:** a click mapped to the right host point, typing, Shift (flags 0x20002), Ctrl+C (0x40001), ⌘A (0x100008) and scrolling all arrived (`docs/evidence/check5-8-mac-client-host.log`). This found and fixed a bug: AppKit swallowed the key-up of ⌘ chords, so the remote "A" in ⌘A stayed down (f952b50). Still needed: iPhone gestures on the device. **iPhone gestures, keyboard and scrolling: user-tested on the device and reported fine (17:50).** On-device glass-to-glass was not measured; the estimate on Wi-Fi was 31–60 ms. |
| 6 | Wi-Fi ↔ 5G recovers < 5 s, frozen frame, never black | 🟢 | **Real switch on the physical iPhone (2026-11-27, 13:01):** Wi-Fi was turned off mid-session. The frame froze, never went black, and the session continued over cellular through TURN (`docs/evidence/check6-switch-relayed.png`). Wi-Fi → cellular recovery took **5893 ms, just over the 5 s limit**; cellular → Wi-Fi took **922 ms** at 13:05:41. Cause: on a path change the client reconnects the signaling socket and sends the ICE-restart offer at once, but `SignalingClient.send` dropped frames while the socket was down, so recovery waited for the 4 s retry. Fixed: frames are buffered (at most 64, 10 s maximum age) and flushed on the next welcome (`OutboundBufferTests`). This needs a re-run on the device. The post-switch jitter (638 ms) is a session-cumulative average and still to be made per-interval. `testIceRestartRecovers` passes. The renderer keeps the last frame and a test checks it. The recovery time is shown in the HUD. Needs a real network switch. **Accepted by the user (17:50)** after phone runs of 5.8–9.1 s Wi-Fi → cellular (cellular → Wi-Fi well under 1 s, never black). Not measured under 5 s; see the 17:40–17:46 entry. |
| 7 | Tampered SDP rejected (automated); revoked can't connect; End/hotkey < 1 s | ✅ | Tampered SDP rejected end to end (loopback). Revoke tested against the live Worker and loopback. `endSessionNow` < 1 s is asserted. Hotkey wired through Carbon. |
| 8 | Mac-to-Mac passes 2–7 | 🟢 (user-accepted) | **Accepted by the user on 2026-11-27 on the strength of the VM runs below ("You tested in VM. Is enough"); a second physical Mac on cellular was not tested.** **Two Macs (this Mac and a fresh macOS VM on a separate network stack), both directions, 2026-11-27 16:44–17:10:** check 2 first frame 1052 ms (Mac → VM) and 1353 ms (VM → Mac), direct path; check 4 forced relay works, path `relayed`; check 5 input from the VM client moved this Mac's cursor to the right point, 57 fps, ~30 ms estimated latency on the direct path; check 7 End stops the stream < 1 s. Earlier: glass-to-glass 66–83 ms and ⌘/Shift/Ctrl chords and scrolling verified with the Mac client. Not done Mac-to-Mac: check 3 (client on cellular) and check 6 (network switch); the VM shares this Mac's network, so neither can be simulated here. Revoke was verified with the shared session stack (check 7). |
| 9 | Protocol README + vectors usable by a non-Swift client | ✅ | `protocol/tools` verifies all vectors from JSON (224 checks). |
| 10 | Worker tests pass, zero-warning Swift builds, setup.md | ✅ | **Current (2026-11-27 15:50):** Worker 61/61 (vitest, also run by deploy-worker.sh before deploying version 12e2b162); FarhandCore 113, FarhandClient 55, FarhandHost 32 tests; both apps build with 0 warnings (`test-all.sh` "All checks passed"). setup.md covers the Worker from scratch (done earlier with the script), the iOS signed build, and the Mac Developer ID release (certificate, notary profile, Sparkle key, `release-mac.sh` end to end, notarized and accepted). History: Worker 29/29. Swift 69 tests (re-run 2026-11-27 after the liveness fix, `test-all.sh` green). The last-seen sweep fix is deployed (version 9c4c6586). Both apps build with 0 warnings. **The Worker deployed from scratch with setup.md and the script**, and the Swift end-to-end test passes against production. Team ID WM5L4JJN9A (found in the local Apple Development cert) is now set in `APPLE_TEAM_ID` and deployed; the AASA file lists both app IDs (2026-11-27). **Signed Debug builds succeed for both apps** with `DEVELOPMENT_TEAM=WM5L4JJN9A -allowProvisioningUpdates` (Mac: `TeamIdentifier=WM5L4JJN9A`; iOS: generic device build). Still to do: the Developer ID + notarization release (needs a Developer ID Application cert and a notary profile, setup.md §2b). **Developer ID release done (2026-11-27 15:4x):** `VERSION=0.1.0 FIRST_RELEASE=1 DEVELOPMENT_TEAM=WM5L4JJN9A scripts/release-mac.sh` finished with exit 0. It archived with pinned packages, exported and signed with Developer ID, then checked the team, hardened runtime and Info.plist (including SURequireSignedFeed). Apple notarized the build (status Accepted), and it was stapled. `spctl` reports "Notarized Developer ID", and the copy unpacked from the ZIP was re-checked. It produced a Sparkle EdDSA signature and a signed, verified `appcast.xml` (`apple/.build/release/0.1.0-5/`). Not published to R2 yet (needs the R2 binding and your go-ahead). Worker tests: 61/61. Swift: 113 + 55 + 32 tests, zero warnings. |

**Bug fixed during the Simulator run (2026-11-27):** the iPhone home screen left a newly paired host on "Checking…" indefinitely. Its poll loop captured the launch-time `scenePhase` (`.inactive`) and never refreshed. Now it is keyed on `scenePhase` with `.task(id:)`, and both clients refresh as soon as the host list changes. Verified: the card shows **Online** with a snapshot. Also confirmed on the physical iPhone at 12:15 (`docs/evidence/iphone-home-online.png`). At 12:20 the physical iPhone on Wi-Fi ran a live session against the signed Mac app on the latest build, and the Mac showed "Controlled from iPhone" (`docs/evidence/iphone-live-wifi-1220.png`). The iPhone app now writes per-session metrics on the device, read with `scripts/pull-iphone-metrics.sh` (verification.md), so the check 2, 3 and 6 numbers come from the phone itself.

**New: pan mode on iPhone (2026-11-27).** The toolbar's input button now cycles **Trackpad → Touch → Pan**. Pan works like a canvas or PDF viewer's hand tool: one- or two-finger drag pans, pinch zooms around the fingers, and double-tap zooms 2.5× at that spot (double-tap again to fit). Nothing is sent to the Mac: no pointer movement, clicks, scrolling or long-press right-click. A "Pan only · tap to control" pill stays on screen in pan mode and returns to the previous mode, and a short toast names the mode on each change. Tests: `PanModeTests` (5), and the existing `TrackpadTests` (11) still pass.

**Bugs fixed after the real-device run (2026-11-27):**
- **Host stayed "Controlled" after the client vanished.** Killing the iPhone app (no End, no DTLS close) left the Mac controlled for more than 45 s. ICE needs about 30 s to go from `disconnected` to `failed`, and each state change restarted the 30 s grace timer. The fix: clients now send a 1 Hz heartbeat ping on the data channel. The host ends the session after 12 s with no inbound message (`HostService.livenessTimeout`), and `disconnected → failed` no longer restarts the grace timer. An ICE-restart offer resets the liveness window, so a network switch still recovers. Tested by `LoopbackTests.testSilentClientReleasesHost`, which releases in 2.3 s with a 2 s timeout. Verified on the real signed Farhand.app: the Simulator client was killed with `simctl terminate` and the Mac released after **10.2 s**, where before it was still controlled at 45 s.
- **fps stat above 60** (75–83 on a 60 fps stream). libwebrtc's `framesPerSecond` is a short-window estimate that overshoots after bursts. `PeerSession.stats()` now counts frames decoded (client) or encoded (host) between samples.
- **"Offline · seen 7 seconds ago" for a host stopped long ago.** In the Worker, a socket whose peer vanished stays half-closed in `getWebSockets()`. Every heartbeat sweep re-ran `onGone` on it and stamped `last_seen_at = now`. Sockets are now marked `gone` and handled once, a heartbeat timeout records the last sign of life rather than the sweep time, and the alarm stops once only gone sockets remain. The `room.test.ts` sweep test asserts both. Worker tests pass (29/29). Deployed 2026-11-27 (version 9c4c6586).
- **A paired host the server didn't list stayed on "Checking…" forever** (for example after a revoke). `ClientDirectory.merge` now marks it Offline and keeps its last-seen time, tested by `HostStatusTests` (3 tests). The new iPhone build is installed on the device. Full suite green: FarhandClient now has 32 tests.

### 2026-11-27 — Guided permission flow (release 25)
- Onboarding is now one "Allow access" button. It opens each System Settings pane in turn and docks a floating Farhand card beside the Settings window. The card says what to switch on, has a draggable Farhand icon for when the app isn't listed, and detects the grant live (Screen Recording via readable window titles, since the preflight API only updates after a relaunch).
- It moves to the next permission by itself and offers "Reopen Farhand" for Screen Recording. After the relaunch the guide resumes at Accessibility.
- A hint about stale entries ("remove with −, drag back") appears after 12 s.
- Notarized release 0.1.0-25 is installed in /Applications. The card was seen docked correctly. The user still has to grant the permissions.
- Re-ran check 10 after the permission work: a clean Mac build showed 2 new Swift warnings (Combine wasn't imported for the onboarding timer). Fixed; the clean build now has zero Swift warnings. The only remaining line is the appintentsmetadataprocessor "Metadata extraction skipped" tool log. Worker tests: 66/66.
- 2026-11-27 19:50: Permissions granted on this Mac with release 32. Screen Recording: + → password → picker → Quit & Reopen. Accessibility is called "System & App Protection Override" on macOS 27, and granting it shows a broad consent sheet that the user approved. Drag-to-add from the guide card did not take in Settings on macOS 27 (the drop target only accepts the + picker), so the card should point to + instead. Check 1 timing still not measured on a fresh Mac.
- 2026-11-27: The Terminal feature was verified by the user on the real paired iPhone against this Mac (Mac release 0.1.0-37, iPhone debug build from branch `terminal`): "Terminal works well and nice".
- 2026-11-27: Check 8 marked user-accepted on the basis of the two-Mac VM runs (both directions, relay, End). The cellular run with a physical second Mac was not done, at the user's decision.
- 2026-11-27 21:04–21:05 (simulator measurements, at the user's request instead of more manual device testing): iOS Simulator (iPhone 18 Pro, iOS 27.2, latest `terminal` build) re-paired with this Mac via the pairing link + SAS code, then 3 connects from the home screen to Mac release 0.1.0-37 on the same machine/LAN. From the client's metrics.jsonl:
  - Check 2 (LAN): first frame 1106 / 1004 / 793 ms, all under 2 s. 5G was not measured (the simulator uses this Mac's network).
  - Check 5: 1920x1080 H.264, 54.9–56 fps steady (one 5 s sample read 89 fps), 0 dropped frames, direct path, estimated latency 22–58 ms. This is the app's own estimate (RTT + decode + pipeline), not glass-to-glass. The client and host share one machine, so network latency is close to zero.
  - Found in passing: after a successful re-pair, the red "list of paired devices was changed outside Farhand and was discarded" warning stays on the iOS home screen.
- 2026-11-27 21:07 (check 6 re-test by the user on the physical iPhone; Mac release 0.1.0-37, iPhone build from `terminal`), read from the phone's metrics.jsonl:
  - Cellular → Wi-Fi: recovered in **1305 ms** (ICE answer 1129 ms, connected 1174 ms, first frame 1305 ms). Pass.
  - Wi-Fi → cellular (path change): recovered in **7015 ms**. The restart answer arrived at 1257 ms, but the first frame only came at 7015 ms over a TURN relay (cellular, `relayed`, RTT 88 ms). Over the 5 s limit, and slower than the earlier 5.9 s. Most of the time is spent after the answer, waiting for ICE to connect through the relay, which points at relay candidate gathering/checks on the new cellular path, not at signaling.
  - A third "recovery" of 7 ms at 19:07:38 is a spurious path-change event right after.
