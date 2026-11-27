# Farhand setup: deploy from scratch

This guide takes a clean checkout to a deployed Worker and a signed Mac app and iPhone app.
Steps marked **🔑 you** need your Cloudflare account, Apple ID or signing keys. Claude does not run those.
Everything else runs from the CLI.

## 0. Tools

```bash
brew install node xcodegen protobuf swift-protobuf
```

- **Xcode:** 27.x, with the iOS platform installed.
- **Node:** 22 or later. Node 26 was used.
- **Check the checkout works:**

  ```bash
  ./scripts/test-all.sh
  ```

  It runs the protocol vectors, worker tests and typecheck, all Swift package tests, and unsigned zero-warning builds of both apps.

Regenerate code only after you edit `protocol/proto`:

```bash
./scripts/codegen.sh
```

## 1. Cloudflare (Worker, D1, Durable Objects, TURN)

The Worker serves `farhand.pmnotes.ai/api/*`, `/pair*` (the QR landing page) and `/.well-known/apple-app-site-association`.

1. **🔑 you: log in to Wrangler.** The `pmnotes.ai` zone must be in the same Cloudflare account.

   ```bash
   cd worker && npx wrangler login
   ```

2. **Deploy.**

   ```bash
   ./scripts/deploy-worker.sh
   ```

   The script:
   - creates the `farhand` D1 database the first time and writes its id into `wrangler.jsonc`;
   - applies the migrations and runs the tests;
   - deploys `farhand.pmnotes.ai` as a Workers **custom domain**, so Cloudflare creates the DNS record and certificate itself;
   - generates `TOKEN_SECRET` if it's missing;
   - smoke-tests `POST /api/v1/auth/challenge`.

   It is safe to re-run. Verified from scratch on 2026-11-27.
3. **🔑 you: add TURN** (needed for relay, check 4). In the dashboard, go to **Realtime → TURN Server**. The first time, Cloudflare asks you to activate Realtime: $0/month, 1,000 GB/month included, then usage-based, so you have to accept the terms and authorize the card on file. Then click **Create** and name the app `farhand`. Copy the **Turn Token ID** and the **API Token**; the token is shown only once. Then run:

   ```bash
   TURN_KEY_ID=<Turn Token ID> TURN_KEY_API_TOKEN=<API Token> ./scripts/deploy-worker.sh
   ```

   Without TURN, `/ice` returns STUN only. LAN and most NATs still connect, but nothing can relay.

   To check relay end to end against the deployed Worker:

   ```bash
   cd apple/Packages/FarhandCore && FARHAND_WORKER_URL=https://farhand.pmnotes.ai/api/v1 FARHAND_FORCE_RELAY=1 swift test --filter LiveWorkerTests
   ```

   It prints `METRIC worker relay path=relayed local=relay remote=relay`. Done on 2026-11-27.
4. Optional: set `APPLE_TEAM_ID` in `worker/wrangler.jsonc` under `vars`, then re-run the script. It goes into the universal-link file, which currently says `TEAMID`.

**Forcing TURN relay (check 4):** set `"FORCE_RELAY": "true"` in `wrangler.jsonc` and deploy again. To force it for one device only, turn on **Settings → Always relay** in the Mac app or **⚙ → Always relay** on iPhone. Either way the client shows a **Relayed** badge when media goes through TURN.

### Local development without Cloudflare credentials

```bash
cd worker && npm run db:migrate:local && npx wrangler dev        # http://localhost:8787
```

Point the apps at it:

- **Mac:** `FARHAND_API_BASE=http://localhost:8787/api/v1 open apple/.build/DerivedData/Build/Products/Debug/Farhand.app`. You can also run `defaults write ai.pmnotes.farhand.mac apiBase http://localhost:8787/api/v1`.
- **iPhone:** no change needed. Pairing invites carry the API base (the `u=` parameter), so a phone that scans a local Mac's QR uses the same server. On a real phone, use your Mac's LAN IP instead of `localhost`.

Without TURN secrets, `/ice` falls back to STUN (`stun.cloudflare.com`). LAN and most home networks still work.

## 2. Apple

The apps use bundle IDs `ai.pmnotes.farhand.mac` and `ai.pmnotes.farhand.ios`. The Mac app is Developer ID signed and notarized, and ships outside the Mac App Store. The iPhone app goes through the App Store.

### 2a. Signing for local runs

**🔑 you:** set your team, then build:

```bash
export DEVELOPMENT_TEAM=ABCDE12345
cd apple && xcodegen generate
xcodebuild -project Farhand.xcodeproj -scheme FarhandMac -configuration Debug DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM build
```

You can also open `apple/Farhand.xcodeproj`, choose your team under **Signing & Capabilities** for both targets, and let automatic signing register the bundle IDs.

- The iOS target asks for **Associated Domains** (`applinks:farhand.pmnotes.ai`). Automatic signing turns it on for the App ID.
- When the Mac app runs signed, it stores its device key in the data-protection Keychain. Unsigned and test builds fall back to `~/Library/Application Support/Farhand/device-key-v1.bin`.

### 2b. Mac release: Developer ID, notarization, Sparkle

1. **🔑 you: get a Developer ID certificate.** Create a **Developer ID Application** certificate in the Apple Developer portal or in Xcode → Settings → Accounts. Install it in your login keychain.
2. **🔑 you: store notarization credentials** once, using an app-specific password from appleid.apple.com:

   ```bash
   xcrun notarytool store-credentials farhand-notary --apple-id you@example.com --team-id ABCDE12345 --password <app-specific-password>
   ```

3. **🔑 you: create the Sparkle update key** once. The private key stays in your keychain.

   ```bash
   ./scripts/build-apps.sh   # fetches Sparkle
   find apple/.build/DerivedData -path '*Sparkle*/bin/generate_keys' -exec {} \;
   ```

   The command prints the public key. Use it as `SPARKLE_PUBLIC_KEY`. While that value is empty, the app turns off update checks instead of failing.
4. **Release:**

   ```bash
   DEVELOPMENT_TEAM=ABCDE12345 SPARKLE_PUBLIC_KEY=... VERSION=0.1.0 ./scripts/release-mac.sh
   ```

   The script archives, exports with Developer ID, notarizes, staples, verifies with `spctl`, and signs the ZIP for Sparkle.
5. **🔑 you: publish.** Upload `Farhand-<version>.zip` and an `appcast.xml` that contains the printed `sparkle:edSignature` to `https://farhand.pmnotes.ai/appcast.xml`. The Worker serves `/appcast.xml` and `/downloads/*` from the optional R2 bucket bound as `UPDATES`:

   ```bash
   npx wrangler r2 bucket create farhand-updates
   # Add to wrangler.jsonc: "r2_buckets": [{ "binding": "UPDATES", "bucket_name": "farhand-updates" }]
   # and the routes farhand.pmnotes.ai/appcast.xml and farhand.pmnotes.ai/downloads/*, then deploy again.
   npx wrangler r2 object put farhand-updates/appcast.xml --file appcast.xml --remote
   npx wrangler r2 object put farhand-updates/downloads/Farhand-0.1.0.zip --file apple/.build/release/0.1.0/Farhand-0.1.0.zip --remote
   ```

### 2c. iPhone: TestFlight and the App Store

1. **🔑 you:** create the app record in App Store Connect with bundle ID `ai.pmnotes.farhand.ios`.
2. **🔑 you: archive and upload.**

   ```bash
   cd apple && xcodebuild -project Farhand.xcodeproj -scheme FarhandiOS -configuration Release \
     -archivePath .build/Farhand-iOS.xcarchive archive DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM
   xcodebuild -exportArchive -archivePath .build/Farhand-iOS.xcarchive -exportPath .build/ios-export \
     -exportOptionsPlist <(printf '<?xml version="1.0"?><plist version="1.0"><dict><key>method</key><string>app-store-connect</string><key>destination</key><string>upload</string><key>teamID</key><string>%s</string></dict></plist>' $DEVELOPMENT_TEAM)
   ```

3. Answer the App Review questions:
   - Export compliance: `ITSAppUsesNonExemptEncryption` is false, because the app uses only standard TLS, DTLS-SRTP and CryptoKit.
   - Camera use: the app scans the pairing QR code.
   - Local network use: direct LAN connections.

## 3. First run on a Mac (check 1)

1. Open Farhand. The onboarding checklist opens.
2. **Screen Recording → Allow…** shows the system prompt. Turn Farhand on in System Settings, then reopen Farhand if macOS asks you to.
3. **Accessibility → Allow…** opens System Settings. Turn Farhand on.
4. **Open at login → Turn on.**
5. **Show pairing code** displays the QR.
6. On iPhone, scan the code in Farhand, or with the Camera app through the universal link. Check that both screens show the same six-digit code, then click **Approve** on the Mac.

The hotkey **⌃⌥⌘.** ends a live session immediately. In the Mac client window, the same shortcut releases keyboard capture.

## 4. Where the credentials live

| What | Where | Committed? |
|---|---|---|
| `TOKEN_SECRET`, `TURN_KEY_ID`, `TURN_KEY_API_TOKEN` | Wrangler secrets | No |
| D1 database id | `worker/wrangler.jsonc` (written by deploy script) | Yes (not secret) |
| `TOKEN_SECRET` | Generated by the deploy script straight into Wrangler secrets | No |
| Apple Team ID | `wrangler.jsonc` `APPLE_TEAM_ID`, `DEVELOPMENT_TEAM` env | Team ID only |
| Developer ID cert, notary profile, Sparkle private key | Your login keychain | No |
| Device keys (Ed25519/X25519) | Each device's Keychain (or app-support file when unsigned) | No |
