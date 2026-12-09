# Verifying the MVP checks on real hardware

Automated tests cover everything that can run on one machine:

```bash
./scripts/test-all.sh
```

The checks below need real devices, networks or your accounts. Record each result in `docs/progress.md`.

**Turn on the numbers.**
- iPhone: open the session toolbar's **⋯** menu and turn on **Show stats**.
- Mac client: open the session options and turn on **Show stats**.

The stats show:
- **path:** direct or relayed, plus the candidate types;
- **video:** resolution, fps and codec;
- **rtt:** round-trip time and estimated one-way latency;
- **first:** time to first frame and time of the last recovery.

**Get debug logs.** Launch with `FARHAND_DEBUG=1`, or read them with Console.app filtered on `ai.pmnotes.farhand`.

## Check 1: fresh Mac to QR in under 2 min, pairing in under 30 s

1. Use a Mac user account that has never run Farhand. Reset with `tccutil reset ScreenCapture ai.pmnotes.farhand.mac; tccutil reset Accessibility ai.pmnotes.farhand.mac` and delete `~/Library/Application Support/Farhand`.
2. Start a stopwatch and open Farhand.app. Grant Screen Recording, grant Accessibility, turn on Open at login, then click **Show pairing code**. Stop the stopwatch when the QR shows. It must take **under 2 min**.
3. Start the stopwatch again. Scan with the iPhone, compare the codes and click **Approve**. Stop the stopwatch at "Paired with …" on the phone. It must take **under 30 s**.

## Check 2: first frame under 2 s on LAN and under 3 s on 5G

1. Put both devices on the same Wi-Fi. Tap the Mac card and read **first** in the stats. It must be **under 2000 ms**. Repeat 5 times and note the median.
2. Turn Wi-Fi off on the phone so it uses 5G. Connect again. It must be **under 3000 ms**.

## Check 3: 5G client, host behind NAT

Put the host on a home network behind NAT, with no port forwarding and no VPN. Put the phone on 5G. The session must connect. The stats path shows `direct` (srflx/prflx) or `relayed`. Both pass.

### Which path a session took

The badge on the session (and the Mac menu) names the path when it isn't the local network: **Direct · IPv6**, **Direct** (router mapping or plain NAT traversal) or **Relayed**. The stats HUD row `path` shows the raw value (`lan`, `ipv6`, `router`, `internet`, `relay`), and so does the `route` field in the phone's `metrics.jsonl` (`scripts/pull-iphone-metrics.sh <udid>`). The host logs `advertising router mapping (upnp|natpmp|pcp) for port N` when it offered a mapped candidate.

### Router port mapping

1. In the router's admin page, turn on **UPnP** (or NAT-PMP/PCP if offered). Many routers ship with it off.
2. Probe from this Mac: `FARHAND_MANUAL_ROUTER=1 swift test --package-path apple/Packages/FarhandHost --filter ManualRouterTests`. It prints the gateway and `mapping: upnp <public ip>:50999` (or `none` after about 5 s when the router answers nothing), then removes the mapping.
3. Phone on 5G, start a session: the badge reads **Direct** instead of **Relayed**, and the dashboard counts it under "Through the router". Turning off **Settings → Use router port mapping** on the Mac stops it (applies to the next ICE gathering).
4. After the session ends, the router's UPnP table no longer lists a "Farhand" entry.

Not covered: a router behind another NAT (the mapper refuses a private external address), IPv6 firewalls that drop unsolicited inbound UDP (then IPv6 direct fails and ICE moves on).

## Check 4: FORCE_RELAY works through TURN

1. Set `FORCE_RELAY` to `"true"` in `worker/wrangler.jsonc` and deploy. Alternatively, turn on **Always relay** in the client.
2. Connect. The **Relayed** badge must show, and the stats must show `relayed relay/…`.
3. Video and input must work.
4. Set `FORCE_RELAY` back to false and deploy again.

## Check 5: LAN latency under 100 ms, 1080p or more at 30–60 fps, correct input

1. **Glass to glass.** On the Mac, open a stopwatch page with millisecond resolution, for example `https://www.timeanddate.com/stopwatch/`. Film the Mac screen and the phone together with a 240 fps slow-motion video, then compare the two displayed times over 10 samples. The median must be **under 100 ms**. The stats' `est` figure is a lower-bound cross-check.
2. **Resolution and frame rate.** Choose **High** quality. The stats must show **1920×1080 or more** at **30–60 fps** while you drag a window around.
3. **iPhone input:**
   - one finger moves the pointer;
   - tap clicks; a double tap selects a word;
   - a two-finger tap opens the context menu;
   - two fingers scroll, with momentum;
   - double-tap and hold drags a window;
   - in touch mode, a long press right-clicks;
   - pinch zooms around the cursor.
4. **iPhone keyboard:**
   - type `héllo 👋` into TextEdit;
   - ⌘ in the key row above the keyboard (sticky) followed by `a` selects all;
   - with the keyboard hidden, the toolbar's ⌘ then a click on a second Finder file selects both (long-press it to pick ⇧, ⌥ or ⌃ instead);
   - backspace works;
   - arrows and esc in the key row work;
   - with a hardware keyboard attached, shortcuts work.
5. **Mac client:**
   - the pointer is absolute and lands exactly where the local cursor is;
   - right-click and scroll work;
   - ⌘C/⌘V go to the remote Mac;
   - turn on **Send ⌘Tab** and check that ⌘Tab switches apps on the remote Mac;
   - ⌃⌥⌘. releases the keyboard;
   - Fit/1:1 and full screen work.
6. **Swap Ctrl and ⌘:** turn on **Use Ctrl as ⌘**. Ctrl-C must copy on the host.

## Check 6: Wi-Fi to 5G switch recovers in under 5 s with a frozen frame

1. Start a session on Wi-Fi, with stats on.
2. Walk out of Wi-Fi range, or turn Wi-Fi off in Control Center.
3. The last frame must stay on screen. It must **never go black**, and the overlay shows "Reconnecting…".
4. Live video must return in **under 5 s**. **recover** in the stats shows the measured time.
5. Repeat for 5G to Wi-Fi.

## Check 7: tampered SDP, revocation, ending in under 1 s

- **Tampered SDP:** automated, see `LoopbackTests.testTamperedOfferIsRejectedEndToEnd` and protocol vectors `tampered-sdp`.
- **Revocation:** on the host, use the menu bar → **Paired Devices ▸ (device) ▸ Revoke…** and confirm. A live session must end at once, and later connects must fail with "This device was removed". The worker test "revoking a client kicks its live socket and blocks reconnects" and `LoopbackTests.testRevokeEndsLiveSession` cover it.
- **End and hotkey:** while a session is live, press **⌃⌥⌘.** on the host, or click **End Session**. The phone must show "Ended on the Mac" and the host's amber state must clear within **1 s**. Film it to measure. The automated tests assert that `endSessionNow` returns in under 1 s.

## Check 8: Mac to Mac

Repeat checks 2 to 7 with the second Mac as the client. Use the menu's **Add a Mac…** (or **Your Macs…**) and paste the link into the field at the bottom of the window, with the link copied from the host's pairing window.

## Files, displays and HEVC (after 0.1.9)

1. **Files phone → Mac:** in a session, ⋯ › Send Files, pick a large file (≥500 MB) and a photo. The pill shows progress; both appear in the Mac's ~/Downloads with matching size. Cancel one midway: no `.farhand-*.part` file is left behind.
2. **Files Mac → phone:** copy two files in Finder, then on the phone ⋯ › Get What's Copied on the Mac. They appear in Files › On My iPhone › Farhand. Copy a screenshot instead: it lands on the phone's clipboard.
3. **Clipboard image phone → Mac:** copy a photo, Send Clipboard, paste into Preview on the Mac.
3b. **Paste key:** copy two lines of shell commands on the phone, click into Terminal on the Mac, open the keyboard and tap the paste key at the left of the key strip (no "Allow Paste?" prompt): both lines are typed and run. It works with file transfer turned off.
3c. **Shared clipboard:** in a session, copy a line of text on the Mac: within a second the phone shows "Copied on the Mac: paste it here too", and it pastes in Notes. Copy a password from a password manager on the Mac: nothing arrives. Touch and hold the paste key › Copy to the Mac's Clipboard, then ⌘V on the Mac. Turn off Mac Settings › Share clipboard with devices: copies stop at once. Turn off Share Clipboard on the phone: from the next session nothing arrives.
4. **Turned off:** untick Mac Settings › Allow file transfer; the phone's file items disappear or report "turned off".
5. **Mac client:** drag a file onto the remote window; it lands in the host's Downloads.
6. **Two displays:** with a second display connected, the Display picker lists both (main first). Switching shows the other screen within about a second and clicks land on it. Unplug the selected one: the view falls back to the main display.
7. **HEVC:** the HUD shows codec H265 on a Mac client. On the iPhone it is off by default (it stayed black, 2026-11-29); to retry, turn on Use HEVC Video there: the picture must keep moving, not stop after the first frame. Scroll a page of small text, stop: within half a second the text sharpens. Turn off Use HEVC video: the next session shows H264.

## Privacy screen and putting the Mac back (branch privacy-glass)

1. **Frosted and opaque:** in a session from the iPhone, ⋯ › Hide Mac's Screen › Frosted Glass. At the Mac the screen is blurred and dark, says which iPhone is in control and "Press ⌃⌥⌘. to end the session", and covers the menu bar and Dock; the phone still shows the real screen and its clicks and typing work. Switch to Dark Curtain: nothing of the session shows at the Mac. Off: the Mac's screen is back at once.
2. **Every display:** with a second display, both are covered; plug or unplug one meanwhile and the cover follows.
3. **Ends with the session:** End on the phone, or ⌃⌥⌘. at the Mac: the cover is gone within a second. Settings › Devices lists the session with "Screen hidden".
4. **Owner settings:** untick Settings › Allow devices to hide this Mac's screen during a covered session: the cover goes at once and the phone's menu item disappears. Tick Block keyboard and mouse while hidden, cover again: the Mac's own mouse and keyboard do nothing, ⌃⌥⌘. still ends the session and gives them back.
5. **What it can't hide:** lock the Mac from the phone (Apple menu › Lock Screen): the lock screen shows above the cover; unlock with the Unlock button and the cover is back.
6. **Back as it was:** let the Mac's display sleep (or lock it), connect from the phone, unlock with the Unlock button, end. The Mac locks again at once and its display goes off about 5 s later. Repeat but move the Mac's own mouse during the session: after End the display stays on and nothing locks. On the phone, Edit… › When a Session Ends › The Mac: Lock the Mac (found unlocked, it locks at End), Lock and Turn Display Off (locks, display off about 5 s later), Leave It as It Is (nothing changes at End). Untick the Mac's Settings › Let devices leave this Mac unlocked after a session, connect again (the phone's Edit sheet then says the owner refuses Leave): Leave puts it back as it was.

## End-to-end tests against the real apps (automated, on demand)

`scripts/e2e-vm.sh` tests the real Farhand Mac app, as built from this tree. It runs in the test VM (`/Volumes/BotDisk/FarhandVM`), and two clients drive it: FarhandCore on this Mac, and the iOS app in the Simulator. Everything talks to a local `wrangler dev`, never production. It isn't part of `scripts/test-all.sh`: it needs the VM, takes about 8 minutes plus build time (the probes wait out the session limits), and moves the VM's mouse.

```bash
scripts/e2e-vm.sh run                 # build, VM up, install, all suites, tear down
scripts/e2e-vm.sh run --suite mac     # or probe, ios, sleep; --no-build reuses the last build; --keep-up leaves the VM running
scripts/e2e-vm.sh up                  # environment only (agent on 127.0.0.1:8790), Ctrl-C to tear down
```

What the script does, in order:

1. Builds the apps (`build-apps.sh`) and FarhandE2EAgent (`apple/E2E`). Both get ad-hoc signatures at every install, also with `--no-build`: the VM's permission grants match those signatures, and an unsigned rebuild (by test-all, say) would make Farhand ask for permissions again.
2. Starts the VM if it's stopped, and stops it again at the end.
3. Starts `wrangler dev` on 127.0.0.1:8787 with a fresh, temporary state, because every run registers new test devices and the Worker allows 10 new devices per IP per hour. Rerunning the probe suite inside one `up` hits that limit after about two runs. That's the limit working; restart `up`.
4. Installs the app and the agent in the VM.
5. Points the VM's Farhand at the local Worker through an SSH tunnel, which reconnects if it drops; the same tunnel forwards the agent's port back to this Mac.
6. Runs the suites.

The agent runs in the VM as a LaunchAgent of the test user. It has Accessibility, Post Event and Full Disk Access there (`FarhandVM/tcc/grant-e2e.sql`). It plays the person at the Mac:

- presses Copy link in Pair a Device, clicks into the code field and types the code;
- revokes devices and turns Pause off;
- shows a target window that records clicks, scrolls and typing;
- reads the clipboard and ~/Downloads, and detects the Force Quit window and the amber banner.

It types only after checking that the focused element is the pairing code field.

**Mac client** (`apple/E2E/Tests/FarhandVMTests`, 12 tests in order on one pairing):

| Test | What it checks |
| --- | --- |
| 01 pairing | QR pairing through the Pair a Device window: a wrong code is refused ("doesn't match"), the right one pairs |
| 02 video and displays | first frame, display list, host features, banner, route not relayed, new frames after the screen changes |
| 03 pointer | left, double and right click land within 3 pt; scrolling scrolls |
| 04 keyboard | HID keys (Shift, Return) and Unicode text input |
| 05 Force Quit | ⌘⌥Esc opens Force Quit Applications |
| 06 clipboard | text both ways |
| 06b paste into Terminal | two copied lines typed into Terminal (Return between) run in its shell |
| 06c shared clipboard | a copy on the Mac reaches the client unasked; the client's own text and a concealed item never come back |
| 07 files | 700 KB to ~/Downloads (SHA-256 and quarantine), a copied file back, a clipboard image |
| 08 file transfer off | the offer is refused and nothing is written |
| 09 terminal | terminal-only session runs a command; files are not offered |
| 10 resolution | the client switches the Mac to another listed resolution: the screen, video and clicks follow it; an unlisted one is ignored; End puts the Mac's own back |
| 11 End and ⌃⌥⌘. | End removes the banner; the hotkey ends the session and pauses the host; turning Pause off makes it Ready |
| 12 revoke | the live session ends and the client no longer sees the Mac |

**iOS client** (`apple/Apps/iOSUITests`, XCUITest in the Simulator) runs one test through the iOS app's real UI:

1. Pairs by opening the invite (`FARHAND_DEBUG_INVITE`), confirming, and having the agent type the code shown on the phone.
2. Opens a session and taps a target in touch mode, then checks where the click landed on the Mac.
3. Types with the software keyboard.
4. Ends the session.
5. Runs a terminal command, which the agent checks on the Mac, then checks that Select Text shows two printed lines and that Copy All works.
6. Revokes the phone.

**Security and exploratory probes** (`apple/E2E/Tests/FarhandVMTests/FarhandVMProbeTests.swift`, `--suite probe`, 11 tests on their own pairing):

| Test | What it checks |
| --- | --- |
| 01 pairing | pairs through the Mac UI |
| 02 invite not reusable | a second device using a completed invite gets "The pairing code expired" |
| 03 unpaired device | a device that never paired is refused ("isn't paired") |
| 04 Pause | Pause ends the live session; a new one is refused while paused |
| 05 terminal banner | the amber banner shows for a terminal-only session too |
| 06 hostile input | NaN and infinite scroll and pointer values, an unknown button, a huge click count, key 0xFFFFFFFF with every modifier, 200k characters of text (typing capped at 4096 on the host), terminal input with no terminal, an unknown display: the host doesn't crash and clicks still land |
| 07 hostile file names | hidden, right-to-left override, empty and emoji names arrive as safe, visible names |
| 08 large file | 32 MB arrives intact (SHA-256) |
| 09 second session | a second session from the same device replaces the first (`replaced`) |
| 10 host restart | Farhand quits mid-session: the client notices (reconnecting); after relaunch the session recovers by itself and controls the Mac |
| 11 revoked device | revoke mid-session ends it, and the same device is then refused |

**Display asleep and locked** (`apple/E2E/Tests/FarhandVMTests/FarhandVMDisplaySleepTests.swift`, `--suite sleep`, 3 tests on their own pairing; runs last because it locks the VM):

| Test | What it checks |
| --- | --- |
| 01 pairing | pairs through the Mac UI |
| 02 display asleep | `pmset displaysleepnow`, then a session with no input for 20 s: the newest frame isn't black, and the Mac's input idle time stays under 8 s (the host's pointer nudges) |
| 03 asleep and locked | the same after ⌃⌘Q (agent `/keys/lock`) |
| 04 locked display wakes, lock reported | still locked, display asleep again (VNC screenshot dark first): 5 s into a session with no input the VM's own screen (VNC) is lit, the client gets `HostStatus.screen_locked`, and the Unlock messages with a made-up wrong password leave it locked |

**Unlock button, on real devices** (the VM's real password is never typed by tests): lock the Mac, connect from the iPhone, tap "Mac is locked · Unlock", type the password with Save on: the Mac unlocks and the pill goes; lock again: the pill says "Unlock with Face ID", Face ID types it; type a wrong password: "Still locked…" asks again and nothing is saved; long-press ▸ Forget Saved Password; Forget the Mac on the iPhone removes the saved password too. The same from the Mac client's Unlock toolbar button (Touch ID or this Mac's password).

The VM's virtual display never powers off, so this can't show the black picture a real external display gave (that needs a real Mac: lock it, let the display sleep, connect from the phone without touching anything, and wait 30 s). The next `vm_up` sees the locked session, clears `autoLoginUserScreenLocked` and reboots once.

The host allows 6 new sessions per device per minute and none within 1 s of the last (F-29) and the Worker 10 `/ice` calls (F-08). The suites pace every session start to 4 a minute, 1.5 s apart, rather than loosening either, and tests 02–07 share one session.

Results, logs, the Worker log, the agent log and a final VM screenshot go to `docs/evidence/e2e/<timestamp>/`, which is gitignored. To run one test against an environment that's already up:

```bash
cd apple/E2E && FARHAND_E2E_AGENT=http://127.0.0.1:8790 FARHAND_WORKER_URL=http://127.0.0.1:8787/api/v1 swift test --filter 'FarhandVMTests/test0[17]'
```

Keep test01 in the filter, as above: every other test needs its pairing.

## Real screen capture on one Mac (automated, needs permission)

Grant **Screen Recording** to your terminal app, then run:

```bash
cd apple/Packages/FarhandHost && swift test --filter CaptureE2ETests
```

The test runs real ScreenCaptureKit → VideoToolbox → WebRTC → decode in one process. It prints `METRIC capture first_frame_ms=… fps=… size=…`.

## Headless host for driving a real client (Simulator or a second Mac)

This needs **Screen Recording** for the terminal. It starts a host with real capture against a Worker, writes the invite link to `<dir>/invite.txt`, and logs events. The host never shows its own code: to approve, write the six digits the client shows to `<dir>/code.txt` (for example `echo 123456 > /tmp/fh/code.txt`).

```bash
cd apple/Packages/FarhandHost && FARHAND_MANUAL_HOST=/tmp/fh FARHAND_WORKER_URL=https://farhand.pmnotes.ai/api/v1 swift test --filter ManualHostTests
```

Open the link in the iOS Simulator with `xcrun simctl openurl booted "$(cat /tmp/fh/invite.txt)"` once Associated Domains is provisioned (setup.md §2a). In a Debug build you can also use the dev scheme: `xcrun simctl openurl booted "$(sed 's#^https://farhand.pmnotes.ai/pair#farhand://pair#' /tmp/fh/invite.txt)"`; `farhand://` is accepted only by Debug builds and is no longer registered in `Info.plist`, so this works only if you register it locally. On a second Mac, paste it into **Your Macs → Add a Mac**. Then run `touch /tmp/fh/stop` to end the host. Input goes to a recording sink, so the host's mouse never moves.

## Reading results off a real iPhone

The iPhone app writes one JSON line per session event to `Library/Application Support/Farhand/metrics.jsonl` in its container: `connect`, `first_frame` (ms from connect to first drawn frame), `recovery` (ms after a network change), `stats` every 5 s (fps, size, rtt, path, candidate types, network type) and `end`. The file stays on the phone and is capped at 512 KB. To read it with the phone paired to this Mac:

```bash
./scripts/pull-iphone-metrics.sh
```

That is enough for checks 2, 3 and 6: connect a few times on Wi-Fi, then on 5G, then switch networks mid-session, and pull the file.
