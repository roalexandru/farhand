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
3. Phone on 5G, start a session: the badge reads **Direct** instead of **Relayed**, and the dashboard counts it under "Through the router". Turning off **Settings → Allow direct connections through the router** on the Mac stops it (applies to the next ICE gathering).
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
   - ⌘ (sticky) followed by `a` selects all;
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
- **Revocation:** on the host, use the menu bar → Paired devices → **Revoke**. A live session must end at once, and later connects must fail with "This device was removed". The worker test "revoking a client kicks its live socket and blocks reconnects" and `LoopbackTests.testRevokeEndsLiveSession` cover it.
- **End and hotkey:** while a session is live, press **⌃⌥⌘.** on the host, or click **End Session**. The phone must show "Ended on the Mac" and the host's amber state must clear within **1 s**. Film it to measure. The automated tests assert that `endSessionNow` returns in under 1 s.

## Check 8: Mac to Mac

Repeat checks 2 to 7 with the second Mac as the client. Use **Connect to a Mac… → Pair with link**, with the link copied from the host's pairing window.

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

Open the link in the iOS Simulator with `xcrun simctl openurl booted "$(cat /tmp/fh/invite.txt)"` once Associated Domains is provisioned (setup.md §2a). In a Debug build you can also use the dev scheme: `xcrun simctl openurl booted "$(sed 's#^https://farhand.pmnotes.ai/pair#farhand://pair#' /tmp/fh/invite.txt)"`; `farhand://` is accepted only by Debug builds and is no longer registered in `Info.plist`, so this works only if you register it locally. On a second Mac, paste it into **Connect to a Mac… → Pair with link**. Then run `touch /tmp/fh/stop` to end the host. Input goes to a recording sink, so the host's mouse never moves.

## Reading results off a real iPhone

The iPhone app writes one JSON line per session event to `Library/Application Support/Farhand/metrics.jsonl` in its container: `connect`, `first_frame` (ms from connect to first drawn frame), `recovery` (ms after a network change), `stats` every 5 s (fps, size, rtt, path, candidate types, network type) and `end`. The file stays on the phone and is capped at 512 KB. To read it with the phone paired to this Mac:

```bash
./scripts/pull-iphone-metrics.sh
```

That is enough for checks 2, 3 and 6: connect a few times on Wi-Fi, then on 5G, then switch networks mid-session, and pull the file.
