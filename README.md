# Farhand

Control a Mac from an iPhone, an iPad or another Mac.

- **Peer to peer.** Video and input travel directly between your devices over WebRTC. When no direct path exists, they fall back to a TURN relay, still end-to-end encrypted by DTLS.
- **No accounts.** Devices pair by scanning a QR code and typing a 6-digit code on the Mac. Sign in with Apple is optional and only links your devices together.
- **The server can't get in the middle.** Every handshake message is signed with the device keys exchanged at pairing. The DTLS fingerprint sits inside the signed SDP, so the signaling server can relay messages but can't alter or impersonate them.
- **Native everywhere.** ScreenCaptureKit and VideoToolbox (HEVC or H.264) on the Mac, a Metal renderer on the client, a menu-bar host app, a terminal mode (SwiftTerm over a PTY), file transfer and a shared clipboard.

Website and downloads: <https://farhand.pmnotes.ai>

## How it fits together

```
                    ┌──────────────────────────┐
     signed offer,  │ Cloudflare Worker        │  signed offer,
     answer, ICE    │ (signaling room, TURN    │  answer, ICE
   ┌───────────────▶│  credentials, pairing)   │◀───────────────┐
   │   WebSocket    └──────────────────────────┘   WebSocket    │
┌──┴──────────────────┐                        ┌────────────────┴──┐
│ Client              │  WebRTC: video, input, │ Mac host          │
│ iPhone, iPad or Mac │◀══════════════════════▶│ (menu-bar app)    │
└─────────────────────┘  files, terminal       └───────────────────┘
                         (direct, or via TURN)
```

| Directory | What's in it |
|---|---|
| [`protocol/`](protocol/) | The language-neutral contract: protobuf schemas, test vectors and a Node reference. [`protocol/README.md`](protocol/README.md) is enough to write a new client (Windows, web). |
| [`worker/`](worker/) | Cloudflare Worker (TypeScript): REST API, signaling rooms (Durable Objects), D1 storage, TURN credentials, the pairing landing page, the update feed. |
| [`apple/`](apple/) | Swift packages (`FarhandCore`, `FarhandClient`, `FarhandHost`) and the Mac and iOS apps, generated with XcodeGen from `apple/project.yml`. |
| [`site/`](site/) | The static product website. |
| [`scripts/`](scripts/) | Tests, code generation, builds, deploy and release. |
| [`docs/`](docs/) | Design decisions, setup, verification steps, security review and the development log. |

## Building

Requirements: macOS with Xcode 27, Node 22+, and `brew install xcodegen protobuf swift-protobuf gitleaks`.

```bash
scripts/test-all.sh     # secret scan, protocol vectors, Worker typecheck + tests, Swift package tests, both apps with zero warnings
scripts/build-apps.sh   # unsigned Mac and iOS builds
```

To run your own instance (Cloudflare Worker, signed apps), follow [`docs/setup.md`](docs/setup.md). A fork needs its own values for the production domain (`farhand.pmnotes.ai`), the bundle IDs (`ai.pmnotes.farhand.*`), the Apple team ID, the Sparkle public key and the Cloudflare resource IDs in `worker/wrangler.jsonc`.

## Documentation

- [`docs/plan.md`](docs/plan.md): design decisions and why they were made
- [`docs/setup.md`](docs/setup.md): deploy the Worker and ship signed apps from scratch
- [`docs/verification.md`](docs/verification.md): manual and end-to-end test steps
- [`docs/security-review.md`](docs/security-review.md): threat model and review findings
- [`docs/telemetry.md`](docs/telemetry.md): what is collected and what never is
- [`docs/progress.md`](docs/progress.md): development log with measurements

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md). Please report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## License

[Apache License 2.0](LICENSE); see also [NOTICE](NOTICE). Third-party dependencies keep their own licenses: Sparkle (MIT), swift-protobuf (Apache-2.0), WebRTC (BSD-3-Clause), SwiftTerm (MIT) and protobuf-es (Apache-2.0).
