# App Store submission (iPhone and iPad)

What goes into App Store Connect for "Farhand Remote" (`ai.pmnotes.farhand.ios`) beyond TestFlight. The Mac app stays on Developer ID and Sparkle (decided 2026-12-11): its host needs Accessibility input injection, a real shell and private lock APIs, none of which pass the Mac App Store sandbox.

## URLs

- Support: https://farhand.pmnotes.ai/support/ (`site/support/`)
- Privacy policy: https://farhand.pmnotes.ai/privacy/
- Marketing: https://farhand.pmnotes.ai/

## Screenshots and the review video

`scripts/store-shots.sh` makes both on a Mac with Xcode, no test VM needed. It runs the Debug iOS app in fresh Simulators (6.9" and 6.3" iPhone, 13" iPad), driven by the UI test `FarhandStoreShots` against a staged headless host that streams the fictional desktop `scripts/site/demo-desktop.png`, on a local `wrangler dev`. It checks every image against Apple's accepted pixel sizes and writes JPEGs (no alpha channel) plus `review-video.mov` to `docs/evidence/app-store/<timestamp>/`, which is never committed.

| # | Screen | Source |
| --- | --- | --- |
| 01 | Session, landscape | live session with the staged host |
| 02 | Six-digit pairing code | live pairing |
| 03 | Home with the Mac's card and preview | after the session |
| 04 | Session with the keyboard | live session |
| 05 | Session, portrait | live session |
| 06 | Terminal | `-FarhandTerminalDemo` (real Terminal screen, scripted shell) |
| 07 | Unlock prompt | `-FarhandDemoUnlock` |

Look at every image before uploading: Debug launch arguments must not show anything a Release build wouldn't (Guideline 2.3.3). The video shows the iPhone side; the Mac side of pairing (typing the code) happens in the headless host.

🔑 you: upload the screenshots per device size in App Store Connect, and upload `review-video.mov` somewhere the reviewer can open (an unlisted video link) for the notes below.

## App Review notes

Paste into App Review Information › Notes, with the video link filled in. Leave "Sign-in required" unticked; there is no account.

```
Farhand Remote controls the user's own Mac from iPhone or iPad. It needs the free Farhand app on the Mac, downloaded from https://farhand.pmnotes.ai/downloads/latest.dmg (Developer ID signed and notarized; macOS 14 or later). This is the same model as other remote desktop viewers on the App Store: the host is a separate Mac app.

There is no login and no demo account: devices pair with a QR code plus a six-digit code typed on the Mac.

Video of the full flow: <VIDEO LINK>

To try it yourself:
1. On a Mac, open the DMG, drag Farhand to Applications and open it. It runs in the menu bar.
2. Follow the setup checklist to allow Screen Recording and Accessibility in System Settings (macOS asks to quit and reopen once).
3. In the menu bar menu choose Pair New Device…. A QR code appears.
4. On the iPhone, open Farhand Remote, tap + (Pair a Mac), then Scan Pairing Code, and scan the QR code. Allow camera access.
5. The iPhone shows a six-digit code. Type it on the Mac and click Pair. Then tap "I Entered It on My Mac" on the iPhone.
6. Tap the Mac's card. Its screen appears. Drag to move the pointer, tap to click, use the toolbar for the keyboard and modes.
7. Optional: on the Mac's card, choose ⋯ › Open Terminal for a shell on the Mac.
8. End the session with End in the toolbar, or with Control-Option-Command-Period on the Mac.

If you can't use a Mac, reach us through the App Review contact details and we will run a Mac for you to pair with. Help: https://farhand.pmnotes.ai/support/

Permissions: Camera scans the pairing QR code. Local Network connects directly to the Mac on the same Wi-Fi. Face ID is used only if the user saves a Mac password or turns on "Require Face ID".

Terminal (Guideline 2.5.2): the terminal shows a shell running on the user's own paired Mac. The iOS app downloads and executes no code; it only displays text the Mac sends over the encrypted session.

Unlock: if the Mac is locked, the user can type their Mac password; it can be saved in this device's Keychain behind Face ID and is sent only to the paired Mac, only while its lock screen is showing.

Data: screen, input, files and clipboard go peer to peer, end-to-end encrypted (WebRTC DTLS-SRTP); a Cloudflare TURN relay is used only when no direct path exists and can't decrypt them. Usage data can be turned off in Settings. Privacy policy: https://farhand.pmnotes.ai/privacy/
```

The full listing draft (name, subtitle, description, keywords, privacy label, age rating) is kept outside the repo, in the project's listing document.
