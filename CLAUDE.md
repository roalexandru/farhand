# Farhand

Farhand lets you control a Mac from an iPhone, an iPad or another Mac. Cloudflare handles signaling and TURN. Video and input travel peer to peer over WebRTC, falling back to a TURN relay. Every handshake message is signed with device keys that were paired by QR code plus a 6-digit code. There are no accounts: Sign in with Apple is optional and only links devices together.

- Production: `https://farhand.pmnotes.ai`. One Cloudflare Worker serves the API (`/api/v1`), the signaling WebSockets, the QR landing page (`/pair`), the Apple app-site association, the Sparkle feed, the DMG downloads and the product website.
- Repo: `github.com/roalexandru/farhand`. Public since 2026-12-03 (Apache-2.0): everything committed is read by strangers. Fix security problems privately and release before pushing the fix.
- Bundle IDs: `ai.pmnotes.farhand.mac` and `ai.pmnotes.farhand.ios`. Apple team `WM5L4JJN9A`.

## Project rules

- Never copy code from AGPL/GPL projects (RustDesk, Sunshine, …). Dependencies must be permissively licensed and pinned to exact versions: swift-protobuf, `stasel/WebRTC`, Sparkle, SwiftTerm.
- Ask the user before any step that needs their Apple ID, signing identities or Cloudflare credentials, and document every such step in `docs/setup.md`, marked 🔑.
- Nothing secret goes in the repo. Signing certificates, the notary profile and the Sparkle private key live in the login keychain. Worker secrets live in Cloudflare.
- Never commit `docs/evidence/` (screenshots of the dev machine, device logs). It's gitignored.
- Builds must have zero warnings, and `scripts/test-all.sh` must pass before you push.
- Record each milestone in `docs/progress.md`, newest first, with the evidence. The MVP acceptance table is at the bottom of that file. Never mark a check ✅ without a measurement, and say "user-accepted" when the user accepted something that missed the limit.

## Layout

```
protocol/   language-neutral contract: proto/farhand/v1/*.proto, test-vectors/*.json,
            tools/ (Node reference generator + verifier), README.md (enough for a Windows/web client)
worker/     Cloudflare Worker (TypeScript): src/index.ts router, auth.ts, room.ts (HostRoom
            Durable Object), db.ts (D1), turn.ts, apple.ts; src/gen/ = generated protobuf-es (committed);
            migrations/ (D1 schema); test/ (vitest + miniflare)
site/       static product website (no build step), served by the Worker as static assets
apple/      project.yml (XcodeGen; Farhand.xcodeproj is generated, never committed),
            Package.resolved (app-level pins, committed)
  Packages/FarhandCore    protocol (generated), crypto/identity, pairing, signaling client,
                          WebRTC PeerSession, HostService/ClientSession, stats
  Packages/FarhandClient  Metal video renderer, viewport, input mapping, session models
                          (remote + terminal), design tokens, snapshot store
  Packages/FarhandHost    ScreenCaptureKit capture, CGEvent input injection, permissions,
                          global hotkey, PTY terminal host, sleep assertion
  Apps/Mac                menu-bar app: host + client, onboarding, permission guide, pairing,
                          Your Macs window (client), remote window, Sparkle updater
  Apps/iOS                client: home (paired Macs), pair sheet, session view, touch surface, terminal
  Apps/iOSUITests         on-demand XCUITest end to end against the VM host (scripts/e2e-vm.sh)
  E2E                     on-demand end-to-end package: FarhandE2EAgent (runs in the test VM, drives
                          the Mac side) + FarhandVMTests (FarhandCore client against the real Mac app)
scripts/    test-all.sh, e2e-vm.sh, build-apps.sh, deploy-worker.sh, release-mac.sh, release-ios.sh, codegen.sh,
            pull-iphone-metrics.sh, make-icons.swift, site/ (screenshot staging)
docs/       plan.md (decisions), progress.md (log + MVP table), setup.md (deploy from scratch),
            verification.md (manual test steps), security-review.md,
            telemetry.md (planned analytics, security log, privacy)
```

## Architecture

**Identity and auth.** Each device has an Ed25519 signing key and an X25519 key, both in the Keychain. Device ID = hex(SHA-256(ed25519_pub)[0..16]). The device signs a challenge from the Worker and gets back a 1-hour HMAC token (`TOKEN_SECRET`).

**Pairing.** The Mac opens a short-lived pairing window and shows a QR code (`https://farhand.pmnotes.ai/pair#…`, a universal link; the secret is in the URL fragment, so it never reaches a server). The client joins and both sides derive a 6-digit SAS. The user types the code on the Mac to approve. Both sides then store each other's public key in their `TrustStore`. The host can revoke a device, and the room server kicks it. New invites carry `b=1` (in the fragment, so the server can't strip it): the host's signed challenge and result then include a hash of the client's request and the host nonce, and the client requires them, so an old ceremony can't be replayed. While a device is connecting or in control, the host refuses to open a pairing or rotate an invite, and a pairing already open needs the owner (Touch ID or the account password, Release builds only) before Approve commits.

**Signaling.** A WebSocket goes to the `HostRoom` Durable Object, one room per host. Frames are protobuf. The room tracks presence and heartbeats, relays peer messages to the device's newest live socket, runs the pairing window and enforces revoke. The Worker uses WebSocket hibernation.

**Sessions.** Every peer message (offer, answer, ICE, end) is a `SignedPeerMessage{body, signature}`. The Ed25519 signature covers `"farhand/v1/peer\0" ‖ body`. The verifier checks the key against the paired list, that `to == me`, a ±120 s clock window, nonce replay (bounded per sender), a 32-hex session ID and, on the host, that the message isn't older than the app's start (the replay cache is in memory). `end` is taken only from the session's own peer. A "not paired" reject echoes the offer's session ID; there is no empty-session wildcard. Because the DTLS fingerprint sits inside the signed SDP, the server can't sit in the middle. Tampered SDP is rejected, and a test vector covers it.

**Media.** ScreenCaptureKit feeds a WebRTC screencast source, encoded by VideoToolbox (realtime, no B-frames, keyframe on PLI): HEVC when both ends have it (`HEVC.swift`: our own `RTCVideoEncoder`/`RTCVideoDecoder`, since the pinned WebRTC has none for H.265; RTX/RED/FEC are left out with HEVC because RTX padding stalls libwebrtc's H.265 receiver), otherwise H.264. Setting "Use HEVC video" (`video.hevc`, `HEVCSupport.defaultEnabled`: on for the Mac, off on iOS, where a real iPhone decoded 1–2 frames and then stayed black, 2026-11-29). The decoder turns asynchronous VideoToolbox failures into errors until the next keyframe, so WebRTC asks for one. When the screen goes still, the encoder caps the QP for a couple of repeated frames (`StillRefinePolicy`) so text sharpens. The host captures one display at a time; the client picks it from `DisplayList` with `SelectDisplay`. By default the display keeps the Mac's own resolution; a client may ask for one of `DisplayList.modes` with `SetResolution` ("Fit" picks by the client's shape and size, chosen per host). The host switches with `.forAppOnly` (`DisplayModes.swift`, so macOS undoes it if Farhand quits) and puts it back when the session ends. Mac setting "Allow devices to change the resolution" (default on). `ResolutionKeeper` (DisplayModes.swift) notes the owner's mode per display (by UUID, since a monitor can come back under a new ID), checks after `CGRestorePermanentDisplayConfiguration` that it really came back (else sets it explicitly), keeps the note while a display is offline, and after the session retries every 3 s for 2 minutes. Auto and High quality send native pixels up to 4096 wide and 4096×2176 in total (the codecs' level limits). The client renders through a custom `RTCVideoRenderer` → CVPixelBuffer → Metal (NV12) path with its own zoom and pan, and keeps the last frame, so the view never goes black. On a network change, the client reconnects signaling and does an ICE restart. Outgoing signaling frames are buffered while the socket is down. ICE servers come from `/api/v1/ice`: Cloudflare TURN credentials, or STUN only if TURN isn't configured. `FORCE_RELAY` (Worker var) and the client's "Always relay" setting force TURN, and the badge shows "Relayed".

**Connection path (fallback order).** ICE candidate priorities give the order: same LAN (host) → IPv6 direct (host, v6) → router-mapped IPv4 → STUN srflx → Cloudflare TURN relay. During a session the Mac asks its router to forward the session's UDP port (`RouterPortMapper` in FarhandHost: PCP → NAT-PMP → UPnP IGD, 1-hour lease refreshed at half-life, deleted when the session ends, refused under double NAT) and sends the router's public `ip:port` as an extra signed srflx candidate (`ICECandidateLine.mapped`, priority type-pref 100 / local-pref 65000). Mac setting "Use router port mapping" (default on). `SessionStats.route` labels the selected pair `lan`/`ipv6`/`router`/`internet`/`relay`; the badge shows it (hidden on LAN), and it goes to `metrics.jsonl`, `session_quality.route` and the dashboard ("How sessions connected").

**Data channels.**
- `fh-u` (unordered, no retransmits) carries pointer moves.
- `fh-r` (reliable, ordered) carries buttons, scroll, HID keys (usage page 0x07), Unicode `TextInput`, clipboard, control messages and the terminal (`TerminalOpen/Input/Resize/Output/Exit`, ChannelMessage 40–44).
- `fh-f` (reliable, ordered) carries file transfer both ways (`FileTransfer.swift`: offer → 64 KiB chunks → SHA-256 end, echoed back as the confirmation; clients odd ids, hosts even). Received files go to ~/Downloads on the Mac and Documents on iOS; `CLIPBOARD`-purpose images go on the clipboard; `FileRequest` fetches what is copied on the Mac (at most one a second; copied text and images only with "Share clipboard with devices" on, and never concealed or transient items). A client accepts files from the host only as the answer to its own `FileRequest` (`HostFileGate`). Incoming free space is budgeted across concurrent files. Mac setting "Allow file transfer" (default on); `HostFeatures` tells clients what the host accepts. The host's switches for file transfer, clipboard, resolution change and router mapping are HMAC-protected trust-store flags (`HostSetting` in FarhandHost), not UserDefaults: a `defaults write` can't open them (Debug builds still honour the old default as an off-only restriction, which the E2E suite uses).
- **Clipboard.** Shared clipboard, Mac → client: with `SessionOptions.clipboard_sync` (client setting "Share Clipboard", `client.shareClipboard`, default on) and the Mac's "Share clipboard with devices" (default on; `HostFeatures.clipboard_sync`; off also drops a client's `Clipboard` and clipboard images), `HostClipboard` (FarhandHost) checks the pasteboard's change count every 0.5 s during a screen session and sends new text as `Clipboard`. Never: what was copied before the session, the host's own writes (`HostClipboard.noteOwnWrite`), file copies, or nspasteboard.org concealed/transient/auto-generated items. iOS writes it local only (no Universal Clipboard). Client → Mac: the Mac client sends its clipboard when the remote window becomes key (same filters, never the host's own text back); the iPhone's Paste key (system `PasteButton`, key strip) types the copied text (`Channel.paste`: TextInput per line, Return between), and touch-and-hold puts it on the Mac's clipboard instead.
- Terminal-only sessions (`SessionOptions.terminal_only`) work without Screen Recording permission. The host runs the user's login shell in a PTY (`PTYProcess`) with backpressure. The Mac has an "Allow terminal access" setting. Clients: the iPhone `TerminalScreen` and the Mac `TerminalWindow` (Your Macs window, the menu, or the remote window's toolbar), both SwiftTerm over the shared `TerminalSessionModel`. Debug Mac builds open a demo terminal on a pretend local shell with `-FarhandTerminalDemo`.

**Mac app layout.** The menu bar menu is a native macOS menu (`MenuBarExtra` with `.menu` style; no custom drawing). Section "This Mac": status line, End Session, Pause/Resume Sharing, Pair New Device…, Paired Devices ▸ name ▸ Revoke… (asks first). Section "Connect To": the 3 most recently used Macs (offline ones disabled with an "Offline" second line; hold ⌥ for "Terminal on …"), then Your Macs… ⌘0. Then About, Check for Updates…, Settings… ⌘, and Quit. The menu bar icon says the state at a glance (`MenuBarState`): the hand when reachable, dimmed while connecting, a warning triangle when it needs attention (setup, can't connect, offline), a slashed hand when paused, amber while controlled (no name). After the emergency shortcut the status reads "Sharing Stopped". The Your Macs window (`MacsWindow.swift`, scene id `macs`) is the client, in plain system styling: one card per paired Mac (snapshot, or a symbol for the kind of Mac guessed from its name (`MacKind`); online / last seen / checking), like Screen Sharing: double-click or Return connects, ⌥Return opens a terminal, the toolbar has Open Terminal and Connect for the selected Mac plus Add Mac (+), a search field appears past 6 Macs, and the context menu has Forget…. With no Macs the window shows a centered dashed (+) Add Mac tile. Adding a Mac (+, the tile, or File ▸ Add Mac… ⌘N) takes over the window (`AddMacPane`): paste the link, check the Mac's name and ID, then type the code shown on that Mac. The window shows pairing codes, so it's in `ScreenCaptureMedia.privateWindowTitles`. The host's pairing window has Copy Link and AirDrop… (AirDrop only, not the share menu, so the link never sits on a server; both rotate the secret first). Settings ▸ Devices lists the devices that control this Mac with + (pair) and − (revoke); the Macs this one controls live in Your Macs. The main menu (`FarhandCommands.swift`) lists every window's actions and shortcuts (View, Connection, Find ⌘F, Reconnect ⌘R). Recency is `client.lastUsed.<hostID>` (`RecentMacs`); the Macs' online state refreshes when a menu opens. Device IDs are shown one way everywhere: `PendingPairing.fingerprint(deviceID:)`, 16 uppercase hex digits in groups of four; the pairing window shows the host's own ID so the client can match it. Windows follow the system's light or dark mode; terminals and the iOS session screen stay dark (`Theme.ink`/`Theme.stage`).

**Screenshots of every state.** `scripts/ux-tour.sh` (with `scripts/e2e-vm.sh up --no-build` running) shoots every Mac state in light and dark into `docs/evidence/ux/tour/mac/`, switching the VM's system appearance through System Settings. Debug-only launch arguments it uses: `-FarhandAppearance dark|light`, `-FarhandDemoMacs YES|many` (made-up Macs and paired devices; `many` shows the search field), `-FarhandDemoAddMac entry|confirm|code|connecting`, `-FarhandDemoPairing confirming|wrong|finished`, `-FarhandDemoSession live`, `-FarhandDemoStatus setup|connecting|reconnecting|rejected|offline|emergency|hotkey|incoming|live|relay|terminal` (a frozen host state; the tour checks each menu's texts through the agent and fails on a mismatch), `-FarhandDemoWindows <ids>` (windows without starting the host), `-FarhandShowWindows <ids>` (after the host starts; `settings` works too), `-FarhandMacsDemo`, `-FarhandTerminalDemo`, `-FarhandOverlayDemo`, `-FarhandDemoPrivacy frosted|opaque`. The test agent's `/keys/option` holds ⌥ (VNC modifiers don't reach menus). iOS Debug builds take `-FarhandOpenSettings`, `-FarhandDemoMacs` (made-up Macs on the home screen) and `-FarhandDemoSession` (a session screen on a made-up stream, to try the toolbar).

**Asleep or locked Mac.** A session wakes the display (`DisplayPower.wake`) and keeps it on: declared user activity every 4 s plus, at wake and after 3 s with no input, a one-point pointer move, alternately left and right (`nudgePointer`, never while a button is down, posted like `InputInjector`: one lasting `.hidSystemState` source with no local-event suppression; a fresh default source often didn't wake the display). Only during a live session: otherwise the Mac's display sleep and screen lock work as the owner set them. Declared activity alone left a locked Mac mini's external display black until the remote mouse moved (2026-11-29). `scripts/e2e-vm.sh run --suite sleep` checks the picture, the input idle time and, from VNC screenshots (the VM's VNC screen goes dark with its display, though its capture keeps running), that a locked, sleeping display lights up within 5 s; it locks the VM, and `vm_up` clears `autoLoginUserScreenLocked` and reboots when the VM comes up locked.

**Unlock button.** While the host shows its lock screen (`ScreenCaptureMedia.screenLocked`, CGSSessionScreenIsLocked), `HostStatus.screen_locked` is set (sent when the channels open, then on change, polled each second; screen sessions only). The iPhone shows a "Mac is locked · Unlock" pill and the Mac client an Unlock toolbar button; the flow is `UnlockController` (FarhandClient, `model.unlocker`) with `UnlockPrompt`. The prompt has a secure field and "Save on This iPhone/Mac"; `RemoteSessionModel.unlock(password:)` sends the `Unlock` message (ChannelMessage 7) when the host advertises `HostFeatures.unlock`: the host types it only while its screen is locked, checked before the first character and again before Return. Against a 0.1.10 host it falls back to one `TextInput` per character, then Return. The client sends either only while `hostStatus.screenLocked`, re-checked after Face ID. A ticked password is saved only after the Mac reports it unlocked (a typo is never kept), in `SavedMacPasswords` (FarhandCore): device-only Keychain item per host ID, never synced, deleted on Forget; on iOS the Keychain demands Face ID/Touch ID (`.biometryCurrentSet`, so a newly enrolled face can't use it) or, without biometrics, the passcode; a Developer ID Mac build (no data-protection keychain) uses the login keychain with an app-only ACL plus a LocalAuthentication check. With one saved, the button types it after Face ID/Touch ID; long-press (iOS) or the button's menu (Mac) types by hand or forgets it; still locked after 6 s → asks again. Never logged, never bypasses the lock. Like Screens 5's "Type Mac Password". Debug iOS: `-FarhandDemoUnlock` shows the pill and prompt.

**Privacy screen.** The device in control may cover the Mac's own displays so people nearby can't watch: `SetPrivacyScreen{mode}` (ChannelMessage 24; `FROSTED` blur and tint, `OPAQUE` solid, `OFF`), answered with `HostStatus.privacy_screen`, offered when `HostFeatures.privacy_screen`. `PrivacyCover` (FarhandHost) puts one non-activating panel per display, titled "Farhand privacy screen", at `CGShieldingWindowLevel` (under the menu bar when the emergency shortcut is unavailable), `ignoresMouseEvents` so injected clicks reach the apps; the title is in `privateWindowTitles`, and HostController reports the cover only after `excludePrivateWindows(expecting:)` succeeded (else it's removed and reported OFF). The cover names the device and ⌃⌥⌘.; the lock screen, password prompts and some system alerts show above it. Mac settings (trust-store `HostSetting`): "Allow devices to hide this Mac's screen" (`privacyScreen`, default on) and "Block keyboard and mouse while hidden" (`privacyInputLock`, default off, the only switch whose flag means on; needs a working hotkey): `LocalInputMonitor`, one session-level event tap on its own thread, drops unmarked (`InjectedInput`) events except ⌃⌥⌘ chords, modifier changes and key/button releases; it fails open. Session history marks sessions that hid the screen ("Screen hidden"). Clients: iPhone session menu "Hide Mac's Screen", Mac remote-window toolbar Privacy; the choice is kept per host (`PrivacyChoice`, `client.privacyScreen.<hostID>`) and sent again each session. Debug: `-FarhandDemoPrivacy frosted|opaque`.

**Back as it was after a session.** `DisplayStateRestorer` (FarhandHost, inside `ScreenCaptureMedia`): before a screen session wakes the display it notes whether the display was asleep and the Mac locked; when the session ends it locks again at once if it was locked and is now unlocked (`SACLockScreenImmediate`, private login framework, else display off), and turns the display off again after 5 s if it was off (`pmset displaysleepnow`, no admin needed; checked as a standard user in the VM, 2026-12-05; IOKit `IORequestIdle` did nothing). Not when the Mac's own keyboard or mouse was used meanwhile (`LocalInputMonitor`); a reconnect within the 5 s keeps the first session's "before". Setting "Put this Mac back as it was after a session" (`HostSetting.restoreOnEnd`, default on). Off unless the app turns it on, so `swift test` never locks or blanks this Mac.

**Zoom detail.** Zoomed in on a display with more pixels than the stream carries there, a client asks the host to stream just the area around the view (`SetViewport`/`ViewportApplied`, ChannelMessage 25/35, `HostFeatures.viewport`; README §6). Client: `ZoomDetail` (pure planner: gain ≥ 1.25 to start, < 1.1 to stop, area 1.5× the view, pans keep the size so the encoder doesn't reset), `ZoomDetailController` (asks, registers areas with the renderer, gives up for the session after 2 s without a frame), `FarhandVideoView` draws area frames over the last whole frame. Host: `ViewportGate` (FarhandHost) sends an area frame only when ScreenCaptureKit's `screenRect` says it shows exactly that area, writes the generation marker into the frame's extra 16 rows (`ViewportMarker`, FarhandCore), switches the WebRTC source's format on the first frame of a new size, and turns zoom detail off for the session if frames don't say what they show or none comes in 1.5 s. Input is untouched (always normalized to the whole display). Telemetry features `zoom_detail`, `zoom_detail_fallback`.

**Moving the iPhone toolbar.** The session toolbar (expanded or collapsed) drags anywhere (`FloatingBar` in SessionView.swift, `FloatingPlacement` in FarhandClient: a fraction of the free room, so it survives rotation; snaps to the centre line and the bottom; collapsing keeps the chevron in place; `session.toolbarPlacement`). A drag starting on a button never presses it (`highPriorityGesture`, 8 pt). The keys strip stays above the keyboard.

**Host safety.** The Mac shows an amber overlay while it's being controlled. Every event `InputInjector` posts is marked (`InjectedInput.tag` in `eventSourceUserData`), and Farhand's own security UI ignores marked events (`InjectedInputGuard`: the pill, the pairing window, Settings ▸ Devices, the Revoke alert), so a controlling device can't hide the pill or approve a pairing. The pairing window is also `sharingType = .none`. ⌃⌥⌘. ends a session from anywhere (Carbon hotkey). End stops the stream in under 1 s, and that's asserted in a test.

**Session history.** The Mac records each session when it goes live (`HostSessionHistory` in FarhandHost: `session-history.jsonl` in the support folder, newest 200; device, kind, times, route, nothing typed) and shows it in Settings ▸ Devices ("Last connected", Recent Sessions). `SessionNotifier` posts "<device> is controlling this Mac"; Mac setting "Notify when a device connects" (default on, `HostSetting.sessionNotifications`, never read from UserDefaults). A revoke the Worker didn't get is a trust-store flag `revoke.pending.<deviceID>`, retried whenever signaling connects.

**Peer-chosen addresses.** A peer's ICE candidates pass `ICECandidateLine.isAcceptableRemote` (trickled and inside the SDP): no loopback, unspecified, multicast, broadcast, reserved, port 0 or non-mDNS host names. An invite's server goes through `APIBasePolicy` (FarhandCore): only the official server, and in Debug builds this machine (`localhost`, `127.0.0.1`, `[::1]`); a Debug iPhone can no longer use a dev server on a LAN address.

**Per-Mac client settings (iPhone).** Each card's ⋯ menu (also long-press): Connect, Open Terminal, Edit…, Forget… (asks). Edit… (`MacSettingsSheet`) keeps, on this device only (`MacPreferences`, `client.<key>.<hostID>`, cleared by Forget): a name, what tapping the card does, what an unexpected disconnect does (`DisconnectBehavior`, `ReconnectPolicy`: errors and failures only), per-Mac overrides of Share Clipboard, Use Ctrl as ⌘, Always Use Relay and Require Face ID (changing it asks first), and the quality, resolution and privacy screen sessions start with. The iPhone's Settings no longer lists Macs.

**Client privacy settings.** "Show previews of your Macs" (`client.showPreviews`, default on; off deletes the snapshots). iOS: "Require Face ID to Connect" (`requireAuthToConnect`, default off, `ConnectGate`; skipped under the Debug demo arguments and `FARHAND_DEBUG_INVITE`), and third-party keyboards are refused app-wide. A Mac that removed this device shows "No longer paired" (`HostRow.unpaired`).

**Mac permissions** (macOS 27). Screen Recording and Accessibility (now labelled "System & App Protection Override") can only be granted by a person in System Settings. `tccutil` can only reset them. `PermissionGuide.swift` shows a floating panel next to System Settings that detects grants live; adding an app to the list with + needs the admin password. Screen Recording needs "Quit & Reopen". You can't type the user's password or approve the consent sheet for them.

## Commands

```bash
scripts/test-all.sh            # everything: gitleaks secret scan, npm ci, protocol vectors (300), Worker typecheck + vitest, Swift packages,
                               # Swift↔Worker end to end (wrangler dev), release self-test, both apps 0 warnings
cd worker && npx vitest run    # Worker only
swift test --package-path apple/Packages/FarhandCore   # likewise FarhandClient / FarhandHost
cd protocol/tools && npm run verify                    # protocol vectors
scripts/e2e-vm.sh run          # on demand, not in test-all: real Mac app in the test VM + FarhandCore
                               # and iOS Simulator clients (docs/verification.md); --suite mac|probe|ios|sleep
scripts/codegen.sh             # after editing protocol/proto: regenerates JS, Worker TS and Swift code
scripts/build-apps.sh          # unsigned app builds (xcodegen + pinned Package.resolved)
scripts/deploy-worker.sh       # Worker + site to production: npm ci, tests, secrets, D1 migrations, deploy, smoke test
```

Signed device build and install on the iPhone:

```bash
cd apple && xcodegen generate
xcodebuild -project Farhand.xcodeproj -scheme FarhandiOS -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath .build/SignedDD DEVELOPMENT_TEAM=WM5L4JJN9A -allowProvisioningUpdates build
xcrun devicectl device install app --device <udid> .build/SignedDD/Build/Products/Debug-iphoneos/Farhand.app
```

Phone session metrics (first frame, RTT, path, recovery times): `scripts/pull-iphone-metrics.sh <udid>`. They're logged on the device to `Library/Application Support/Farhand/metrics.jsonl`.

## Releasing the Mac app

Run this from a clean, pushed `main`, with a new version every time. Files are named by version, and the build number is the commit count.

```bash
DEVELOPMENT_TEAM=WM5L4JJN9A VERSION=0.1.2 PUBLISH=1 scripts/release-mac.sh
```

`release-mac.sh` does the following and stops at the first failure:
1. Preflight: clean tree, on `main` with `HEAD` equal to `origin/main`; the build number must be greater than every build in the live appcast; reads the live `releases.json`.
2. Archive with pinned packages; check the pins and xcframework checksums.
3. Export with Developer ID; verify the signature, hardened runtime and the Sparkle keys in Info.plist.
4. Notarize and staple the app, and build the ZIP (used by Sparkle).
5. Build the DMG (app plus an Applications shortcut), sign it, notarize and staple it, check it with `spctl`, and re-verify the app inside the mounted image.
6. Sign the ZIP with Sparkle EdDSA, check the published `appcast.xml` still verifies against the Sparkle key (never re-sign a feed someone edited), write a signed `appcast.xml` (published items plus the new one), and write `releases.json` (the website's version list).
7. With `PUBLISH=1`, upload to R2 bucket `farhand-updates` in this order: ZIP, DMG, `releases.json`, then `appcast.xml`. Then check that every live URL matches the local file and that `/downloads/latest.dmg` redirects to the new DMG.

The output goes to `apple/.build/release/<version>-<build>/`. `--preflight` runs only the checks; `--self-test` runs the helper unit tests.

How the release reaches people:
- **Installed Macs:** Sparkle (`Updater.swift`) checks `https://farhand.pmnotes.ai/appcast.xml` about once a day, or via "Check for Updates…" in the menu. It requires the EdDSA-signed feed (`SURequireSignedFeed`), verifies the ZIP's EdDSA and Developer ID signatures, and replaces the app. Downloaded updates install once the app has been idle for 2 minutes (no hosted session, terminal, pairing, open window or setup guide: `IdleInstallGate`), then it relaunches; quitting also installs.
- **New users:** the website's Get Farhand section reads `/downloads/releases.json`. Its button points to the latest DMG and a table lists every version. `/downloads/latest.dmg` is a Worker redirect that works without JavaScript, so it's the link to share.
- Never edit `appcast.xml` after it's signed. Never reuse a version. Don't release from a branch.
- Never run a pull request's code (`test-all.sh`, builds, npm scripts) under the account that holds the signing keys and the Cloudflare login: read the diff first and use the test VM or another macOS user (CONTRIBUTING.md).
- There's no CI and no GitHub releases: the signing keys are only in this Mac's keychain, and updates are served from the R2 bucket.

**iPhone release:** `VERSION=<same as the Mac release> scripts/release-ios.sh` from the same clean commit (archive + upload with the App Store Connect API key in `~/.config/farhand/appstore-upload.env` and `~/.appstoreconnect/private_keys/`; TestFlight Internal gets it automatically). Run both releases while this Mac is unlocked: when locked, `notarytool` can't read the `farhand-notary` profile.

To install the official build on this Mac, mount the published DMG and copy the app over `/Applications/Farhand.app`. Don't run the local Debug build as the daily host.

## Gotchas

- Debug Mac builds and `swift test` use `~/Library/Application Support/Farhand-Debug`, never the installed app's `Farhand/` folder. Running a Debug build against the real folder once cost this Mac its pairings (it couldn't verify the keychain-sealed lists, so it set them aside and wrote its own).
- In zsh, `log` is a builtin. Use `/usr/bin/log show …`.
- XcodeGen globs the source folders, so untracked files get built. Keep the tree clean, which `release-mac.sh` also enforces.
- The Mac app's accessibility tree has a cycle, so limit depth in any AX tooling and target the bundle ID, not the app name (the iOS Simulator app is also called Farhand).
- The Worker's entry module (`worker/src/index.ts`) may export only handlers and Durable Object classes: workerd refuses any other export at startup, and vitest doesn't notice (the live test in `test-all.sh` does). Shared constants go in `src/limits.ts`.
- Workers static assets: `run_worker_first` in `worker/wrangler.jsonc` keeps `/api/*`, `/pair*`, `/.well-known/*`, `/appcast.xml`, `/downloads/*` and `/admin*` on the Worker code. The site CSP lives in `site/_headers`.
- `scripts/deploy-worker.sh` refuses to deploy a config without the `r2_buckets` binding once the feed is live, because that would break updates.
- ScreenCaptureKit only sends changed frames, so an idle screen shows a low fps. That's expected, not a regression.
- The iOS Simulator can't open universal links. Debug builds accept the env var `FARHAND_DEBUG_INVITE` instead (`SIMCTL_CHILD_FARHAND_DEBUG_INVITE=… xcrun simctl launch`).
- Worktrees for parallel agents live in `.claude/worktrees/`, which is gitignored.
- macOS ignores a synthesized ⌘⌥Esc (other system shortcuts work), so `InputInjector` opens Force Quit through Finder's Apple menu instead (`ForceQuitPanel`).
- Test VM: `/Volumes/BotDisk/FarhandVM` (outside the repo; `README.md` there). macOS 27.2.1 guest with root SSH by key, a standard auto-login user, Farhand permissions pre-granted, and screenshots and input over VNC (`vm.sh`). Its Farhand points at a local `wrangler dev`, never production. Stop it when idle: it takes 6 GB. Never delete its `keys/`.

## Status

The MVP acceptance checks and their evidence are in the table at the bottom of `docs/progress.md`. The Terminal feature (iPhone → Mac shell) has shipped; the Mac client has a terminal window too (SwiftTerm, not released yet). Telemetry is built (`docs/telemetry.md`, allowlist `protocol/telemetry/events.json`; `/admin` dashboard behind Cloudflare Access). Add telemetry fields only by appending to events.json — the Analytics Engine columns are positional. File transfer (both ways, plus image clipboard), display switching, HEVC and client-chosen resolution have shipped. The privacy screen and putting the Mac back as it was after a session shipped in 0.1.13. 4:4:4 chroma is not done: the pipeline is NV12 4:2:0 end to end. Out of scope for the MVP: Windows, audio, the login screen, a virtual display, single-app mode.
