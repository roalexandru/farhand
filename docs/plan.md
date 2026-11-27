# Farhand — plan and repo layout

Farhand lets you control a Mac from an iPhone or another Mac. Cloudflare handles
signaling and TURN. Video and input go peer to peer over WebRTC, with TURN as the
fallback. Every handshake message is signed with keys that were paired by QR.

## Decisions (and where they differ from the whiteboard)

| Topic | Decision | Why |
|---|---|---|
| Codec | **H.264** (WebRTC's VideoToolbox encoder: realtime, no B-frames, keyframe on PLI/FIR) | Spec says H.264, and future web/Windows clients decode it everywhere. The whiteboard said HEVC; the spec wins. |
| Pairing confirmation | 6-digit SAS on both screens, **approved on the host Mac** | Spec. The whiteboard said "confirm with Face ID". Face ID can later be added as an extra gate on the client. |
| Identity | Ed25519 signing key + X25519 agreement key per device (CryptoKit / WebCrypto / libsodium-compatible). Device ID = hex(SHA-256(ed25519_pub)[0..16]). | Standard primitives a Windows client can reproduce. |
| Worker auth | Challenge–response with the device's Ed25519 key → 1 h HMAC token. Sign in with Apple *links* devices to a user account (D1 `users`). It is not needed to pair or connect. | Keeps "fresh Mac → QR < 2 min" free of an account step. SIWA ties devices together for listing and recovery. |
| Signed handshake | Every peer message (offer, answer, ICE, end) is `SignedPeerMessage{body, signature}`. Ed25519 covers `"farhand/v1/peer\0" ‖ body`. The verifier checks the key against its paired list, `to == me`, a ±120 s clock window, and nonce replay. | The signature covers the *exact bytes* sent, so protobuf's non-canonical encoding doesn't matter. The server can't MITM, because the DTLS fingerprint sits inside the signed SDP. |
| Wire format | Protobuf (proto3) for WebSocket frames and data channels. JSON only for REST. | Spec. |
| Input | USB HID usage page 0x07 keys. Absolute pointer normalized to [0,1]. Soft-keyboard text is sent as `TextInput` (Unicode), so it doesn't depend on the host's keyboard layout. Optional Ctrl↔⌘ swap is a session option applied on the host. | Spec, and robust with non-US layouts. |
| Data channels | `fh-u` (unordered, maxRetransmits 0): pointer moves with seq. `fh-r` (reliable, ordered): buttons, scroll, keys, text, clipboard, control. | Spec. |
| Video render | Custom `RTCVideoRenderer` → CVPixelBuffer → Metal (NV12 shader) with our own zoom/pan transform. The last frame is retained, so the view is never black. | Pinch-zoom following the cursor, blur-to-sharp connect, and a frozen frame on network switches. |
| Global end hotkey | ⌃⌥⌘. (Carbon `RegisterEventHotKey`, no extra permission) | Works even when the menu isn't reachable. |
| Mac client ⌘Tab passthrough | CGEventTap while the window is focused. Escape: ⌃⌥⌘. releases capture. | One shortcut to remember on both sides. |

## Repo layout

```
Farhand/
├─ protocol/                 language-neutral contract
│  ├─ proto/farhand/v1/*.proto
│  ├─ test-vectors/*.json    keys, signed peer messages (valid + tampered), pairing SAS, input events, HID table
│  ├─ tools/                 Node reference generator + verifier (non-Swift implementation)
│  └─ README.md              everything a Windows/web client needs
├─ worker/                   Cloudflare Worker (TS)
│  ├─ src/                   router, auth, D1 repo, HostRoom Durable Object, TURN, Apple ID
│  ├─ src/gen/               protobuf-es generated code (committed)
│  ├─ migrations/            D1 schema
│  └─ test/                  vitest + @cloudflare/vitest-pool-workers (miniflare)
├─ apple/
│  ├─ project.yml            XcodeGen → Farhand.xcodeproj
│  ├─ Farhand.xcworkspace    the one workspace
│  ├─ Packages/FarhandCore   protocol (generated), crypto, pairing, signaling client, WebRTC session
│  ├─ Packages/FarhandClient Metal renderer, input mapping, gestures, design tokens
│  ├─ Mac/                   Farhand for Mac (host + client, menu bar, Sparkle)
│  └─ iOS/                   Farhand for iPhone (client)
├─ scripts/                  codegen, build-all, test-all, release (notarize + Sparkle appcast)
└─ docs/                     plan.md, progress.md, setup.md, verification.md
```

## Milestones

Each one ends with passing tests and an entry in `docs/progress.md`.

1. **Protocol + worker.** Proto schema, Node reference implementation, test vectors, README. Worker: device auth, D1, HostRoom DO (presence, heartbeat, relay, pairing window, revoke kick), TURN creds, FORCE_RELAY, Apple ID verification. Tests in vitest + miniflare.
2. **FarhandCore + Mac host.** Swift crypto/protocol that passes the shared test vectors (tampered SDP rejected). Signaling client, WebRTC session, ScreenCaptureKit → WebRTC screencast source, CGEvent injection, menu bar UI, permissions checklist, QR pairing, amber live state, hotkey.
3. **Mac client.** Metal renderer, absolute pointer, fit/1:1, fullscreen, ⌘Tab passthrough. Mac-to-Mac on LAN, plus an automated loopback test (first frame, latency, tamper, end < 1 s).
4. **iPhone client.** Trackpad and touch modes, gestures, pinch zoom, floating toolbar, QR scanner, haptics.
5. **TURN/remote.** Deployed worker, Cloudflare TURN, FORCE_RELAY + "Relayed" badge, ICE restart on network change with frozen frame.
6. **Polish + release.** Sparkle, notarization script, `setup.md` end to end, zero-warning builds, verification pass.

## Telemetry

Planned in `docs/telemetry.md`: server-side events first (Analytics Engine + D1 rollups), a 30-day IP security log kept apart from product analytics, client quality and funnel events, MetricKit on the Mac, and an `/admin` dashboard behind Cloudflare Access.

## What I can verify vs. what needs you

I can verify automatically: worker tests, protocol vectors in Node and Swift, the tamper test, zero-warning builds, and Mac-to-Mac loopback on this machine (first frame, latency, end < 1 s). I can also do simulator smoke tests of the iPhone UI.

These need your hardware, accounts or network: Cloudflare deploy (account + API token), TURN key, Apple signing/notarization, a real iPhone on 5G, a home-NAT host, and the Wi-Fi↔5G switch. For each one, `docs/verification.md` gives a short scripted checklist, and the in-app debug HUD shows the numbers to paste into `progress.md`.
