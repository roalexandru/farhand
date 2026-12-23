# Farhand setup: deploy from scratch

This guide takes a clean checkout to a deployed Worker and a signed Mac app and iPhone app.
Steps marked **🔑 you** need your Cloudflare account, Apple ID or signing keys. Claude does not run those.
Everything else runs from the CLI.

## 0. Tools

```bash
brew install node xcodegen protobuf swift-protobuf gitleaks
```

- **Xcode:** 27.x, with the iOS platform installed.
- **Node:** 22 or later. Node 26 was used.
- **Check the checkout works:**

  ```bash
  ./scripts/test-all.sh
  ```

  It installs the Node dependencies with `npm ci` first, so `npx wrangler …` in this guide runs the locked version. On a checkout that has never run it, do `cd worker && npm ci` before any `npx` command: without `node_modules`, `npx` downloads and runs the newest release instead.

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
   - installs the locked dependencies (`npm ci`) and runs the tests before anything remote changes;
   - generates `TOKEN_SECRET` and `TELEMETRY_SALT` if they're missing. If it can't list the Worker's secrets it stops rather than generate new ones (a new `TOKEN_SECRET` signs every device out). The very first time, when there is no Worker to list, run it as `FIRST_DEPLOY=1 ./scripts/deploy-worker.sh`;
   - creates the `farhand` D1 database the first time, writes its id into `wrangler.jsonc`, and applies the migrations;
   - deploys `farhand.pmnotes.ai` as a Workers **custom domain**, so Cloudflare creates the DNS record and certificate itself;
   - smoke-tests `POST /api/v1/auth/challenge`.

   It is safe to re-run. Verified from scratch on 2026-11-27.
3. **🔑 you: add TURN** (needed for relay, check 4). In the dashboard, go to **Realtime → TURN Server**. The first time, Cloudflare asks you to activate Realtime: $0/month, 1,000 GB/month included, then usage-based, so you have to accept the terms and authorize the card on file. Then click **Create** and name the app `farhand`. Copy the **Turn Token ID** and the **API Token**; the token is shown only once. Then run:

   ```bash
   SET_TURN=1 ./scripts/deploy-worker.sh    # asks for the Turn Token ID and the API Token; nothing is echoed or kept in shell history
   ```

   Without TURN, `/ice` returns STUN only. LAN and most NATs still connect, but nothing can relay.

   TURN credentials go only to devices with at least one active pairing (as host or client); a freshly registered or fully revoked device gets STUN only. Credentials last 6 hours by default (clients fetch them once per session and never refresh them, so a shorter life drops long relayed sessions). To change that, set `"TURN_TTL_SECONDS"` under `vars` in `wrangler.jsonc` (clamped to 60–86400). Also set a billing alert on the Realtime product in the dashboard.

   To check relay end to end against the deployed Worker:

   ```bash
   cd apple/Packages/FarhandCore && FARHAND_WORKER_URL=https://farhand.pmnotes.ai/api/v1 FARHAND_FORCE_RELAY=1 swift test --filter LiveWorkerTests
   ```

   It prints `METRIC worker relay path=relayed local=relay remote=relay`. Done on 2026-11-27.
4. `APPLE_TEAM_ID` in `worker/wrangler.jsonc` under `vars` goes into the universal-link file (`/.well-known/apple-app-site-association`, covering `/pair*`). If it is empty, the Worker serves no association file at all (404) rather than one naming a placeholder team.
5. **🔑 you: the Sparkle update bucket.** `/appcast.xml` and `/downloads/*` are served from the R2 bucket `farhand-updates`, bound as `UPDATES` in `wrangler.jsonc`. No extra routes are needed; the custom domain already sends every path to the Worker. From scratch, create the bucket **before** the first deploy (deploy fails if the bound bucket doesn't exist). The location hint `eeur` (Eastern Europe) matches the live bucket:

   ```bash
   cd worker && npx wrangler r2 bucket create farhand-updates --location eeur
   ```

   Status (2026-11-27): created (location EEUR, Standard storage) and bound; Worker version 220910bc serves it.

**Abuse controls.** These need no setup; migration `0002_abuse_controls.sql` adds their tables.
- Rate limits are fixed windows counted in D1. Per client IP (IPv6 by /64): 30 auth calls a minute, 10 new device registrations an hour, and 600 authenticated calls a minute. Per device: 120 authenticated calls a minute and 10 `/ice` calls a minute. Over the limit, the Worker answers `429 rate_limited` with `Retry-After`. The limits are in `worker/src/ratelimit.ts`.
- Each auth challenge can be redeemed for a token once.
- Each host room accepts at most 4 pairing guests and 32 sockets in all; extra joins get `429 room_full`. Each socket may send bursts of 100 frames, refilled at 20 a second. A socket that keeps flooding, or a guest that sends more than 8 pairing frames, is closed with code 4008.
- An hourly cron trigger purges used challenge ids, old rate-limit rows, devices not seen for 400 days (30 days if they never paired, at most 25 a run) and pairings revoked more than 400 days ago.
- Public pages (`/pair`, the association file, `/appcast.xml`, `/downloads/*`) accept only GET and HEAD and send `Content-Security-Policy: default-src 'none'`, `nosniff`, `Referrer-Policy: no-referrer` and `frame-ancestors 'none'`. `/pair` runs no script, so nothing it serves can read the invite secret in the URL fragment. It also no longer hands off to `farhand://`.

**Forcing TURN relay (check 4):** set `"FORCE_RELAY": "true"` in `wrangler.jsonc` and deploy again. To force it for one device only, turn on **Settings → Always relay** in the Mac app or **⚙ → Always relay** on iPhone. Either way the client shows a **Relayed** badge when media goes through TURN.

### Rotating `TOKEN_SECRET`

**🔑 you.** Do this if the secret may have leaked (anyone holding it can mint a token for any device ID), or as routine hygiene. It needs `worker/node_modules` (`npm ci`) and a logged-in Wrangler:

```bash
cd worker && openssl rand -base64 48 | tr -d '\n' | npx --no-install wrangler secret put TOKEN_SECRET
```

The secret takes effect at once; no deploy is needed. What happens:

- `TOKEN_SECRET` is the HMAC key for the 1-hour device tokens and for the 2-minute auth challenges (`worker/src/auth.ts`), and nothing else. Every token issued before the rotation now fails with `401`, and so does a challenge that was fetched but not yet redeemed.
- The apps recover on their own: on a `401` they drop the token, fetch a new challenge, sign it with the device key and retry the request once (`APIClient.swift`). Nobody has to sign in or pair again.
- A WebSocket that is already connected stays connected (the token is checked only when the socket joins its room), so a session in progress isn't cut. The next reconnect gets a `401` and then a new token.
- Pairings, device keys, Apple links and everything else in D1 are unaffected.
- A sign-in or a Sign in with Apple link that was mid-flight at that moment fails once and works on the next try.

Do **not** rotate `TELEMETRY_SALT` along with it. The salt turns device IDs into the pseudonymous analytics IDs; a new one unlinks all past product data for good (`docs/telemetry.md`), and it isn't an access credential.

### Local development without Cloudflare credentials

```bash
cd worker && npm run db:migrate:local && npx wrangler dev        # http://localhost:8787
```

Point the apps at it:

- **Mac:** `FARHAND_API_BASE=http://localhost:8787/api/v1 open apple/.build/DerivedData/Build/Products/Debug/Farhand.app`. You can also run `defaults write ai.pmnotes.farhand.mac apiBase http://localhost:8787/api/v1`. Both overrides work **only in Debug builds**; Release builds always use `https://farhand.pmnotes.ai/api/v1` (security review F-01).
- **iPhone:** no change needed. Pairing invites carry the API base (the `u=` parameter), so a phone that scans a local Mac's QR uses the same server. On a real phone, use your Mac's LAN IP instead of `localhost`.

Without TURN secrets, `/ice` falls back to STUN (`stun.cloudflare.com`). LAN and most home networks still work.

### 1b. Product website (`site/`)

The landing page at `https://farhand.pmnotes.ai/` is plain static HTML/CSS/JS in `site/`, with no build step and no third-party requests. The Worker serves it as Workers static assets (`"assets"` in `worker/wrangler.jsonc`). `run_worker_first` keeps `/api/*`, `/pair`, `/.well-known/*`, `/appcast.xml` and `/downloads/*` on the Worker. Any other path is a site file or a 404. `site/_headers` sets the site's CSP (`'self'` only) and caching.

- **Preview:** `python3 -m http.server 8765 --directory site`, or `cd worker && npx wrangler dev`, which serves the site and the API together.
- **Deploy:** 🔑 you. It goes out with the Worker: `scripts/deploy-worker.sh`, or `cd worker && npx wrangler deploy`. There's no separate Pages project or DNS record.
- **Screenshots** (`site/assets/shot-*.png`) are real captures of the iOS app in the Simulator, driving a staged headless host. They never show this Mac's screen:
  1. `scripts/site/render-demo-desktop.sh` renders `scripts/site/demo-desktop.html` (a fictional desktop) to `demo-desktop.png`.
  2. Run the headless host with that image as its screen:
     `FARHAND_MANUAL_HOST=/tmp/fh FARHAND_WORKER_URL=https://farhand.pmnotes.ai/api/v1 FARHAND_DEMO_FRAME=$PWD/scripts/site/demo-desktop.png FARHAND_HOST_NAME="Studio Mac" swift test --package-path apple/Packages/FarhandHost --filter ManualHostTests`
  3. Use a fresh simulator with no pairings. Set a 9:41 status bar (`xcrun simctl status_bar <udid> override --time 9:41 --batteryState discharging --batteryLevel 100`). Launch the Debug app with the invite: `SIMCTL_CHILD_FARHAND_DEBUG_INVITE="$(cat /tmp/fh/invite.txt)" xcrun simctl launch <udid> ai.pmnotes.farhand.ios`. This hook exists only in Debug builds, which have no universal links.
  4. Tap **Pair**. Write the code the phone shows to `/tmp/fh/code.txt`, then confirm on the phone. Connect and capture with `xcrun simctl io <udid> screenshot`. `touch /tmp/fh/stop` ends the host.

### 1c. Telemetry, security log and admin dashboard

What's collected and why: `docs/telemetry.md` and the public page `https://farhand.pmnotes.ai/privacy/`. The event allowlist is `protocol/telemetry/events.json`.

Works with no extra setup (deploy as usual):
- `scripts/deploy-worker.sh` applies migration `0003_telemetry.sql`, generates the `TELEMETRY_SALT` secret if it's missing, and binds Analytics Engine dataset `farhand_events` (created on first write).
- The Worker records server-side events, client telemetry (`POST /api/v1/telemetry`), MetricKit diagnostics, the 30-day security log with IPs, and blocks abusive IPs/ranges/ASNs (manual or automatic). The hourly cron purges old rows and computes alerts.

🔑 you, in the Cloudflare dashboard (each is optional until you want that feature):
0. **Enable Analytics Engine** once for the account: Workers & Pages → Analytics Engine → Enable. Then uncomment `analytics_engine_datasets` in `worker/wrangler.jsonc` and deploy. Without it, deploy fails with code 10089 while the binding is present. (Done 2026-11-27; binding active.)
1. **Admin dashboard (`/admin`)**: Zero Trust → Access → Applications → Add → Self-hosted. Domain `farhand.pmnotes.ai`, path `admin` (it covers `/admin/*` too), policy "Allow" with your email. Copy the **team domain** (e.g. `yourteam.cloudflareaccess.com`) and the **Application Audience (AUD) tag** into `ACCESS_TEAM_DOMAIN` and `ACCESS_AUD` in `worker/wrangler.jsonc`, then deploy. Until both are set, every `/admin` path returns 404. (Done on 2026-11-27: Zero Trust Free plan, team `nameless-unit-a275`, application "Farhand admin" with policy "Farhand admin - owner" allowing the owner's email; sign-in is an emailed one-time code. Unauthenticated `/admin`, `/admin/` and `/admin/api/*` 302 to the Access login, and the Worker still rejects requests without a valid Access JWT.)
2. **Email alerts and daily summary**: Email → Email Routing → enable for the zone and verify your destination address. Uncomment the `send_email` binding `ALERT_EMAIL` in `wrangler.jsonc` with that address, set the vars `ALERT_FROM` (an address on the zone, e.g. `alerts@pmnotes.ai`) and `ALERT_TO`, then deploy. Without the binding, alerts are skipped.
3. **Exact percentiles from Analytics Engine (optional)**: create an API token with *Account Analytics: Read*, then `npx wrangler secret put CF_ACCOUNT_ID` and `npx wrangler secret put CF_ANALYTICS_TOKEN`. Without them the dashboard shows approximate percentiles from D1 histograms.
4. **Turn off Cloudflare Web Analytics** for the zone (Analytics & Logs → Web Analytics). It injects a beacon script that the site's CSP blocks anyway, and the privacy page says the site loads nothing from third parties.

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

- **🔑 you: Associated Domains (iOS).** The iOS target declares `com.apple.developer.associated-domains = [applinks:farhand.pmnotes.ai]` (in `project.yml`, which writes `Apps/iOS/Farhand.entitlements`). Pairing links open the app only through this universal link: release builds no longer register or accept the `farhand://` scheme (it is accepted only in Debug builds, and no longer registered in `Info.plist`). This is a step in your Apple account:
  1. Enable **Associated Domains** on the `ai.pmnotes.farhand.ios` App ID (Certificates, IDs & Profiles), or let Xcode's automatic signing do it.
  2. Regenerate or re-download the provisioning profile so it includes the capability. Until then a signed device build may fail to provision.
  3. Set `APPLE_TEAM_ID` in `worker/wrangler.jsonc` and deploy, so `/.well-known/apple-app-site-association` serves `<TEAMID>.ai.pmnotes.farhand.ios`. The Worker returns 404 for the AASA while the team ID is empty.
  4. Check the signed app: `codesign -d --entitlements - Farhand.app` must list `applinks:farhand.pmnotes.ai`.
  Status (2026-11-27): steps 1 and 3 are done. Associated Domains is enabled on the App ID. `APPLE_TEAM_ID=WM5L4JJN9A` is live, and Apple's CDN (`app-site-association.cdn-apple.com/a/v1/farhand.pmnotes.ai`) serves the AASA. Steps 2 and 4 happen at the next signed device build: Xcode automatic signing (`-allowProvisioningUpdates`) regenerates the profile.
- **Where keys live (Mac).** Release Mac builds store the device key and the state MAC key (`state-mac-v1`) in the **login keychain** with an app-restricted ACL, unless signed with a profile that grants `keychain-access-groups` (then the data-protection keychain). They never fall back to a file: if the keychain can't be used the app stops with an error, and a leftover `device-key-v1.bin` is deleted. Debug builds without keychain access use 0600 files `device-key-v1.bin` / `state-mac-v1.bin` in `~/Library/Application Support/Farhand-Debug/` (Debug Mac builds and `swift test` keep all their data there, never in the installed app's `Farhand/` folder). Set `FARHAND_KEYCHAIN_LEGACY=1` in a Debug build to exercise the Release login-keychain path. On that path every query and add is pinned to `~/Library/Keychains/login.keychain-db` (so `security list-keychains -s` / `security default-keychain -s` can't redirect it), and an item is only used if no ACL lets any app read it and, in a team-signed build, its partition list is exactly `teamid:<your team>`; otherwise the app refuses to start and tells the user to delete the `ai.pmnotes.farhand.*` items. The backend in use is logged at startup (`log stream --predicate 'subsystem == "ai.pmnotes.farhand" && category == "keystore"'`); check it once on a notarized build. Each state file also has a small keychain counter item (`ai.pmnotes.farhand.state` / `counter-<file>`) for rollback protection. Upgrading from a build that used the plaintext key file creates a new identity; the app says so in its menu and the user re-pairs. Residual until the data-protection keychain is used (needs a Developer ID provisioning profile with `keychain-access-groups`, a 🔑 step): same-user code can still delete Farhand's items (forcing a re-pair) or plant look-alike items (the app then refuses to start): denial of service, not key theft.
- **Trust lists.** `trusted-clients.json` (host) and `trusted-hosts.json` (client) are HMAC-authenticated with the state MAC key, and the host's Pause flags are stored inside them. A file that fails verification (edited, copied from the other role, old unauthenticated format) is moved aside to `*.rejected`, the store starts empty and the host starts paused, and the app shows a warning. **Release builds therefore require pairing again after upgrading** from a build without authenticated trust lists; Debug builds migrate the old format once.

### 2b. Mac release: Developer ID, notarization, Sparkle

1. **🔑 you: get a Developer ID certificate.** Create a **Developer ID Application** certificate in the Apple Developer portal or in Xcode → Settings → Apple Accounts → your team → Manage Certificates… → **+** → Developer ID Application. Install it in your login keychain. **Only the team's Account Holder can create it.** Signed in with an Admin role, Xcode says "This operation can only be performed by the Account Holder". The Account Holder has to create it, either in Xcode or at developer.apple.com → Certificates → **+** → Developer ID → Developer ID Application, using a CSR from Keychain Access → Certificate Assistant → Request a Certificate From a Certificate Authority, saved to disk. If someone else creates it, they export it as a `.p12` with its private key, and you import it into your login keychain. Check with `security find-identity -v -p codesigning | grep "Developer ID Application"`. (Done on 2026-11-27: certificate 6FB5D6Z54F, `Developer ID Application: Alexandru Roman (WM5L4JJN9A)`, expires 2027-12-27. It was created in the portal from an openssl CSR and imported as a .p12. On an Individual enrollment, Xcode may wrongly report "Account Holder" only; the portal works. Back up the identity via Keychain Access → My Certificates → Export.)
2. **🔑 you: store notarization credentials** once, as the keychain profile `farhand-notary`. Two options:
   - **App Store Connect API key (used here):** App Store Connect → Users and Access → Integrations → App Store Connect API → Team Keys → **+**, Access "Developer". Download the `.p8` (it can be downloaded only once) and note the Key ID and Issuer ID. Then:

     ```bash
     xcrun notarytool store-credentials farhand-notary --key ~/Downloads/AuthKey_<KEYID>.p8 --key-id <KEYID> --issuer <ISSUER-ID>
     ```
   - **App-specific password:** `xcrun notarytool store-credentials farhand-notary --apple-id you@example.com --team-id ABCDE12345` (it asks for the app-specific password; don't pass it with `--password`, which leaves it in shell history)

   Check with `xcrun notarytool history --keychain-profile farhand-notary`. (Done on 2026-11-27 with a Developer-role key. The profile holds the key, so keep the `.p8` offline, in a password manager, or delete it; never leave it in a folder on this Mac. Revoke the key in App Store Connect if it leaks.)

3. **🔑 you: create the Sparkle update key** once. The private key stays in your keychain.

   ```bash
   ./scripts/build-apps.sh   # fetches the pinned Sparkle
   apple/.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

   The command prints the public key. (Done on 2026-11-27: `AmoOsnm4SSn0jAvPLnAaVLliXQfZLSyeC/Qy7+YFEQ8=`. It is committed as `SPARKLE_PUBLIC_KEY` in `apple/project.yml` and as the default in `release-mac.sh`. If you ever rotate the key, change both. Hosts on the old key then need one manual update.) Back up the private key with `generate_keys -x sparkle-private-key.txt`, store the file offline, and delete the local copy. Without it you can't ship updates to installed hosts. An exported key file left on disk is readable by anything that runs as you, including the code of a pull request under test, and Time Machine or iCloud Documents copy it in plaintext: keep it only in a password manager or on offline storage. The app requires a signed feed (`SURequireSignedFeed`) and verifies archives before extracting them (`SUVerifyUpdateBeforeExtraction`).
4. **Release** from a clean checkout of `main`:

   ```bash
   VERSION=0.1.1 ./scripts/release-mac.sh --preflight    # optional: checks only, no signing
   DEVELOPMENT_TEAM=WM5L4JJN9A VERSION=0.1.1 PUBLISH=1 ./scripts/release-mac.sh
   ```

   `PUBLISH=1` uploads everything to the R2 bucket and checks the live URLs (step 5). Leave it out to build only; the script then prints the upload commands.

   The script stops at the first failed check (`set -euo pipefail`, no swallowed errors). It:
   - refuses a dirty working tree (XcodeGen globs source folders, so untracked files would ship); `ALLOW_DIRTY=1` overrides;
   - refuses anything but branch `main` with `HEAD` equal to `origin/main` after a fetch, so a checked-out pull request can't be signed and published (`ALLOW_NOT_MAIN=1` only for a rehearsal without `PUBLISH=1`);
   - refuses a published appcast with a `sparkle:version` that isn't a plain build number, and, before it carries the published items into the new feed, checks that feed still verifies against the Sparkle key: it never re-signs a feed someone else edited;
   - sets `CFBundleShortVersionString` from `VERSION` and `CFBundleVersion` from the git commit count of `HEAD` (override with `BUILD=`), and fails unless the build number is greater than every `sparkle:version` in the published appcast (`PREVIOUS_APPCAST=<path or URL>`, default the live feed; a 404 is an error unless you pass `FIRST_RELEASE=1` for the very first release, because after launch a 404 means the Worker lost its `UPDATES` bucket binding, and `scripts/deploy-worker.sh` refuses to deploy a config without `r2_buckets` while the live feed exists). Sparkle orders updates by `CFBundleVersion`, so a number that doesn't grow loops or allows rollback;
   - archives with `-onlyUsePackageVersionsFromResolvedFile` from the committed `apple/Package.resolved`, then checks every package is at its pinned revision and that the WebRTC and Sparkle xcframework checksums match the values recorded in the script;
   - exports with Developer ID and verifies the app: `codesign --verify --deep --strict`, Team ID, hardened runtime, Developer ID authority, no `get-task-allow`, and the bundle id, version, build, `SUPublicEDKey`, feed URL, `SURequireSignedFeed` and `SUVerifyUpdateBeforeExtraction` in `Info.plist`;
   - notarizes, staples, checks `stapler validate` and that `spctl` reports a notarized Developer ID app, then re-verifies the app unpacked from the final ZIP;
   - signs the ZIP with this build's own `sign_update` (from the checksum-verified Sparkle artifact), checks the keychain key matches `SPARKLE_PUBLIC_KEY`, and verifies the signature;
   - builds `appcast.xml`: the published feed's items plus this release first, with any duplicate build rejected. It embeds the feed's EdDSA signature with `sign_update`, then verifies the signature;
   - builds the website download `Farhand-<version>.dmg` (the stapled app plus an Applications shortcut), signs it with the same Developer ID, notarizes and staples it, checks `spctl --type open` reports "Notarized Developer ID", and re-verifies the app inside the mounted image;
   - writes `releases.json`, the version list the website shows: this release first, then the published list's entries, rejecting a duplicate version or build. A 404 for the published list is an error unless `NEW_RELEASES_LIST=1` (only for the first DMG release);
   - writes `release-manifest.txt` (commit, ZIP, DMG and appcast SHA-256, pins, entitlements).

   Output goes to `apple/.build/release/<version>-<build>/`. `./scripts/release-mac.sh --self-test` runs the unit tests for the checks (no network, no signing).
5. **🔑 you: publish** (or `PUBLISH=1` above, which does exactly this and then compares each live URL with the local file). Upload the files as-is. **Do not edit `appcast.xml` after signing.** Hosts reject a feed whose signature doesn't match. Order matters: archives, then the list, then the feed, so nothing points at a missing file. The Worker serves `/appcast.xml` and `/downloads/*` from the R2 bucket bound as `UPDATES`:

   ```bash
   cd worker
   R=../apple/.build/release/<version>-<build>
   npx wrangler r2 object put farhand-updates/downloads/Farhand-<version>.zip --file $R/Farhand-<version>.zip --content-type application/zip --remote
   npx wrangler r2 object put farhand-updates/downloads/Farhand-<version>.dmg --file $R/Farhand-<version>.dmg --content-type application/x-apple-diskimage --remote
   npx wrangler r2 object put farhand-updates/downloads/releases.json --file $R/releases.json --content-type application/json --remote
   npx wrangler r2 object put farhand-updates/appcast.xml --file $R/appcast.xml --content-type application/xml --remote
   ```

   **Website download.** The Get Farhand section of `https://farhand.pmnotes.ai/` reads `/downloads/releases.json` and shows the latest version on the button plus a table of every version with its DMG. Without JavaScript the button still works: `/downloads/latest.dmg` is a Worker redirect to the newest DMG in `releases.json`, so it is also the link to share.

   **Use a new `VERSION` for every release.** The ZIP and DMG are named by version, so a second build with the same version overwrites the file that the previous appcast entry (and its signature) points at, and clients cache ZIPs for a day.

   How hosts update: Sparkle checks the feed about once a day (and from **Check for Updates…** in the menu). It requires the feed's EdDSA signature, offers any item with a higher `CFBundleVersion`, downloads the ZIP, checks its EdDSA signature and Developer ID signature, and replaces the app. No GitHub release or CI pipeline is involved; releases are built on the Mac that holds the signing keys.

   Status (2026-11-27 21:45): **0.1.1 (build 48) published with `PUBLISH=1`**: ZIP, DMG, `releases.json`, appcast; the website lists it. Earlier (21:30): Published 0.1.0 build 37 (notarized, ZIP SHA-256 `8f0ad06e…71a3e`). End-to-end test: build 32 run from a scratch folder fetched the feed ("EdDSA signature is correct for appcast"), downloaded and verified the ZIP, and on quit was replaced by build 37, still "Notarized Developer ID".

### 2c. iPhone: TestFlight and the App Store

1. **🔑 you:** create the app record in App Store Connect with bundle ID `ai.pmnotes.farhand.ios`. (Done: "Farhand Remote". TestFlight group "Internal" has automatic distribution for Xcode builds.)
2. **🔑 you: archive and upload.**

   ```bash
   cd apple && xcodegen generate && mkdir -p Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm \
     && cp Package.resolved Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
   xcodebuild -project Farhand.xcodeproj -scheme FarhandiOS -configuration Release \
     -archivePath .build/Farhand-iOS.xcarchive -onlyUsePackageVersionsFromResolvedFile archive \
     DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM MARKETING_VERSION=<same version as the Mac release> CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD) \
     -destination 'generic/platform=iOS' -allowProvisioningUpdates
   xcodebuild -exportArchive -archivePath .build/Farhand-iOS.xcarchive -exportPath .build/ios-export \
     -exportOptionsPlist <(printf '<?xml version="1.0"?><plist version="1.0"><dict><key>method</key><string>app-store-connect</string><key>destination</key><string>upload</string><key>teamID</key><string>%s</string></dict></plist>' $DEVELOPMENT_TEAM)
   ```

   Use the same version and build number as the Mac release from the same commit. The upload goes through the Apple account signed in to Xcode (add `-allowProvisioningUpdates` to the export too). Builds reach the Internal TestFlight group automatically after Apple's processing (about 5–15 minutes). The "Upload Symbols Failed" warning for `WebRTC.framework` is expected: the prebuilt framework ships no dSYM. Status: 0.1.9 (79) uploaded 2026-11-29 with `release-ios.sh`; 0.1.8 (68) on 2026-11-28 (0.1.5, 0.1.4, 0.1.3 and 0.1.2 before it). Release from an unlocked, logged-in Mac: while the screen is locked, `notarytool` can't read the `farhand-notary` profile and the export fails with "Failed to Use Accounts". The export also needs an Apple account signed in to Xcode, whose App Store Connect session expires.

   **Instead, with an API key (used since 0.1.9):** `VERSION=<same as the Mac release> scripts/release-ios.sh` archives and uploads, signing in the cloud with an App Store Connect API key, so no Xcode sign-in is needed. `--no-archive` uploads the existing archive again.
   - **🔑 you: the key.** App Store Connect → Users and Access → Integrations → Team Keys → **+**, Access **Admin** (cloud signing with the team's distribution certificate needs Admin; a Developer key uploads but can't sign). Download the `.p8` (only once) to `~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8`, mode 0600, and write `ASC_KEY_ID` and `ASC_ISSUER_ID` to `~/.config/farhand/appstore-upload.env`, mode 0600. Neither ever goes in the repo. Back the `.p8` up offline (password manager); revoke it on that page if it leaks or is lost. An Admin key can do far more than upload: keep only the keys you use, and revoke the rest. (Done 2026-11-29.)

3. Answer the App Review questions:
   - Export compliance: `ITSAppUsesNonExemptEncryption` is false, because the app uses only standard TLS, DTLS-SRTP and CryptoKit.
   - Camera use: the app scans the pairing QR code.
   - Local network use: direct LAN connections.

#### iPad and iPhone Duo

The iOS target is universal (`TARGETED_DEVICE_FAMILY: "1,2"` in `project.yml`). The app resizes: it sets no `UIRequiresFullScreen`, so it gets Split View, Slide Over and Stage Manager windows on iPad and adapts as iPhone Duo folds and unfolds. iPad supports all four orientations; iPhone keeps portrait and both landscapes.

4. **🔑 you:** in App Store Connect, upload the screenshots for each required size (iPhone 6.3", iPhone 6.9", iPad 13"). `scripts/store-shots.sh` makes them and the App Review video; the review notes and URLs are in `docs/app-store.md`.
5. **🔑 you:** under **Pricing and Availability → iPhone and iPad Apps on Apple Silicon Macs**, turn availability **off**. The Mac has its own Farhand app, and an iPad app that remote-controls the Mac it runs on would only confuse people.
6. Not enabled yet, on purpose:
   - **Multiple windows** (`UIApplicationSupportsMultipleScenes`). Each window could open its own session to the same Mac, and the app currently assumes one session at a time (shared `Services`, the idle timer).
   - **Pointer lock** (relative mouse with the iPad pointer hidden). UIKit only asks the top presented view controller, and SwiftUI's `fullScreenCover` does not forward that, so it needs the session screen presented from UIKit. Until then, a trackpad or mouse works as an absolute pointer: hover moves the Mac's cursor, click and right-click (secondary click) go to the cursor, and two-finger scroll or the wheel scrolls with momentum.
   - **System shortcuts**: iPadOS keeps ⌘Tab, ⌘Space and the Globe key for itself, so a hardware keyboard cannot send those to the Mac. Every other key and shortcut goes through.

### 2d. Versions and dependency pins

- **Versions.** `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `apple/project.yml` feed both `Info.plist`s through `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)`. Local builds stay at build 1; release builds pass the git commit count. Keep the build number growing: release only from `main` and never rewrite its history.
- **Pins.** Every Swift dependency uses an exact version: swift-protobuf 1.41.0 and WebRTC 158.0.0 (`stasel/WebRTC`, a third-party prebuilt xcframework) in `apple/Packages/FarhandCore/Package.swift`, and Sparkle 2.10.1 in `apple/project.yml`. The resolved revisions are committed in `apple/Package.resolved` (app) and `apple/Packages/*/Package.resolved` (packages). The generated `Farhand.xcodeproj` is not committed, so the build scripts copy `apple/Package.resolved` into it and build with `-onlyUsePackageVersionsFromResolvedFile`.
- **Bumping a dependency** is a reviewed change: edit the exact version, run `swift package resolve` in each package and `xcodebuild -resolvePackageDependencies` for the app, copy the app's new `Package.resolved` to `apple/Package.resolved`, update the xcframework checksum in `scripts/release-mac.sh` from the new manifest, and commit all of it together.

## Version control

The repository is under git. Work on a branch and merge to `main` after review. Releases are built only from a clean, committed `main` (`release-mac.sh` refuses a dirty tree).

- **Never commit:** build outputs (`apple/.build/`, DerivedData, `.xcarchive`), the generated `apple/Farhand.xcodeproj/`, `node_modules/`, `.wrangler/`, `.dev.vars`, `.env*`, `xcuserdata/`, `Local.xcconfig`, or signing material (`*.p8`, `*.p12`, `*.pem`, profiles, `secrets/`). `.gitignore` covers these; check `git status` before committing anyway.
- **Do commit:** `apple/project.yml`, every `Package.resolved` listed above, `worker/package-lock.json`, and the generated protocol code from `./scripts/codegen.sh`.
- Run `./scripts/test-all.sh` before merging.

## 3. First run on a Mac (check 1)

1. Open Farhand. The onboarding checklist opens.
2. **Screen Recording → Allow…** shows the system prompt. Turn Farhand on in System Settings, then reopen Farhand if macOS asks you to.
3. **Accessibility → Allow…** opens System Settings. Turn Farhand on.
4. **Open at login → Turn on.**
5. **Show pairing code** displays the QR.
6. On iPhone, scan the code in Farhand, or with the Camera app through the universal link (a link opened from outside the app first asks **Pair with <name>?** and shows the Mac's key fingerprint). The iPhone shows a six-digit code; the Mac shows **no** code. Type the iPhone's code on the Mac and click **Pair** (Return does not approve). Then tap **I Entered It on My Mac** on the iPhone. Three wrong codes, or a second device trying to pair at the same time, cancel the attempt and destroy the invite: start again with a new code.

The hotkey **⌃⌥⌘.** ends a live session immediately (including one still connecting) **and pauses hosting**: no device can connect until you turn **Pause** off in the menu. If the shortcut couldn't be registered (another app owns it), the menu and Settings say so and the on-screen pill says to end from the menu bar. In the Mac client window, the same shortcut releases keyboard capture.

`ManualHostTests` (FarhandHost, environment-gated) now approves by reading the client's code from `<dir>/code.txt`: write the six digits the client shows into that file while the test waits.

### Optional: let sessions from other networks skip the relay

Turn on UPnP (or NAT-PMP/PCP) on the router the Mac is behind. Farhand then forwards a UDP port only for the length of each session, and a phone on 5G connects directly. Without it, those sessions still work through Cloudflare TURN. Mac Settings → General → **Use router port mapping** turns this off. Check it with the router probe in `docs/verification.md`.

## 4. Where the credentials live

| What | Where | Committed? |
|---|---|---|
| `TOKEN_SECRET`, `TURN_KEY_ID`, `TURN_KEY_API_TOKEN` | Wrangler secrets | No |
| D1 database id | `worker/wrangler.jsonc` (written by deploy script) | Yes (not secret) |
| `TOKEN_SECRET` | Generated by the deploy script straight into Wrangler secrets | No |
| Apple Team ID | `wrangler.jsonc` `APPLE_TEAM_ID`, `DEVELOPMENT_TEAM` env | Team ID only |
| Developer ID cert, notary profile, Sparkle private key | Your login keychain | No |
| Device keys (Ed25519/X25519), state MAC key | Each device's Keychain (Release Mac: login keychain, app-restricted ACL; Debug without keychain: 0600 app-support file) | No |


## Android (website) 🔑

Tooling is on BotDisk: `source /Volumes/BotDisk/Android/env.sh` (docs/android.md).

1. 🔑 Signing key, once (never in the repo; back up `release.jks` and the password off the machine: losing either
   means installed apps can never update):
   ```bash
   mkdir -p /Volumes/BotDisk/Android/keys && cd /Volumes/BotDisk/Android/keys
   PW=$(openssl rand -base64 24)
   security add-generic-password -a farhand -s farhand-android-signing -w "$PW"
   keytool -genkeypair -keystore release.jks -alias farhand -keyalg RSA -keysize 4096 -validity 36500 \
     -storepass "$PW" -keypass "$PW" -dname "CN=Farhand, O=pmnotes.ai"
   printf 'storeFile=%s\nkeyAlias=farhand\n' "$PWD/release.jks" > release.properties
   ```
2. `VERSION=<x.y.z> scripts/release-android.sh` builds and checks the APK. The first run writes the certificate to
   `android/signing-cert.sha256`; commit it, and put the same digest as `AA:BB:…` in `ANDROID_CERT_SHA256`
   (`worker/wrangler.jsonc` vars), then deploy the Worker.
3. 🔑 `PUBLISH=1` uploads the APK and `android.json` to the `farhand-updates` bucket (Cloudflare login).

## Android (Google Play, later) 🔑

Tooling is on BotDisk: `source /Volumes/BotDisk/Android/env.sh` (docs/android.md).

1. 🔑 Google Play Console: the owner's developer account; create the app "Farhand" with package `ai.pmnotes.farhand.android`, opt in to Play App Signing.
2. 🔑 Play App Signing: choose "use existing key" and upload the website's signing key, so both builds update each other.
3. `./gradlew :app:bundleRelease -Pfarhand.selfUpdate=false` with the website's signing properties; internal testing first.
4. 🔑 App Links: copy the app signing certificate's SHA-256 from Play Console (Setup › App signing) into the Worker's `/.well-known/assetlinks.json`, then deploy the Worker.
