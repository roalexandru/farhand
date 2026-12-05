# Farhand: Security Architecture Review

Review date: 2026-11-27. Scope: this repository (Worker, protocol, Swift packages, Mac and iOS apps, release scripts, docs).

Method: six read-only domain reviews, each independently verified, then consolidated here. Nothing was built, run, deployed or tested against production. I re-read the code behind the most consequential claims myself; that list is in section 7.

---

## 1. Executive summary

**Overall posture.** The cryptographic core is sound. No path was found by which a network attacker, or a malicious Worker acting alone, can forge signaling, swap DTLS fingerprints, or view or control a host. Session security rests on locally stored Ed25519 keys and signed SDP, not on the server.

The weaknesses sit around that core:
- the pairing ceremony depends on human diligence rather than enforcement;
- the host's trust state is ordinary user-writable files;
- the host cannot reliably stop a session that is still being set up;
- the Worker has no abuse or cost controls;
- the Mac release and update path has gaps that would undermine shipping fixes.

**Top 5 risks**

1. **Host trust state is unauthenticated local state (F-01, F-02).** `trusted-clients.json`, the `apiBase` default and, very likely, the host's private key file are writable or readable by any same-user process. Malware with no TCC grants can turn Farhand into its Screen Recording and Accessibility proxy and keep a remote backdoor.
2. **Pairing can be completed without a matching SAS (F-03, F-04).** The SAS is a passive "same code?" prompt with Approve bound to Return, and the first valid request owns the dialog. The invite secret leaks through several channels: Worker-served JavaScript on `/pair`, the hijackable `farhand://` scheme, the general pasteboard, and the on-screen QR. This is the main route from a compromised Worker or stolen QR to full control of a Mac.
3. **Stop controls do nothing while a session is connecting (F-05).** End, Pause, the panic hotkey and Revoke all return early when no `PeerSession` exists yet. The session then goes live anyway, including for a device just removed from the trust store.
4. **The Worker has no abuse controls (F-07, F-08, F-09).** Device registration is anonymous and unlimited, any registered device can mint 4-hour TURN credentials billed to the operator, and there is no rate limiting on HTTP routes, WebSocket frames or pairing guests.
5. **The update and release chain is fragile (F-13, F-14, F-38).** Every build ships `CFBundleVersion` 1, so Sparkle has no rollback protection. Swift dependency pins, including a third-party prebuilt WebRTC binary, are not enforced. The release script verifies nothing about what it ships.

**Ship view for a public MVP: no-ship as it stands; acceptable for a closed beta with trusted testers.**

None of the blockers needs a protocol redesign. The "before public beta" list in section 6 is mostly small and medium changes. A public release of an app that holds Accessibility and Screen Recording should not go out until three things hold:
- the SAS is enforcing;
- the host's key and trust list are integrity-protected;
- a stop control always stops.

---

## 2. Architecture and trust boundaries

| Component | Role | Trusted for | Not trusted for |
|---|---|---|---|
| Host Mac (menu-bar app, unsandboxed, hardened runtime) | Captures the screen, injects CGEvents | Final authority on who may control it, via the local `trusted-clients.json` | — |
| Client (iPhone or Mac) | Renders video, sends input | Its own `trusted-hosts.json`; host keys come only from the QR or link | — |
| Worker + D1 + Durable Object rooms | Device directory, signaling relay, pairing-window gate, TURN credential broker, `/pair` page, AASA, appcast | Availability, routing, server-side role gating (host / client / guest) | Session authenticity: peers verify against local keys |
| Cloudflare TURN | Media relay | Availability | Content, which is DTLS-SRTP with signed fingerprints |
| Apple | Code signing, notarization, Sign in with Apple, keychain, TCC | Platform integrity | — |
| Sparkle + R2 | Mac updates | EdDSA signature on the archive | Feed metadata, which is unsigned |

**How the trust model is meant to work.** Device identity is an Ed25519 + X25519 pair, and the device ID is SHA-256 of the Ed25519 key truncated to 128 bits. Pairing uses a QR invite carrying the host keys and a 16-byte secret in the URL fragment, a MAC'd and signed `PairRequest`, and a 6-digit SAS. After pairing, every offer, answer, ICE candidate and end message is signed, domain-separated, recipient-bound, timestamped (120 s window) and nonce-checked. That binds the DTLS fingerprint to the paired identity.

**Where trust actually sits today.**
- **The human at the Mac during pairing.** The SAS is advisory.
- **The local filesystem of the host user.** Trust list, API base, pause flag and probably the private key.
- **The Worker.** It controls availability and the ICE server list, sees SDP, IP addresses and presence metadata, and serves the JavaScript on `/pair` that can read the invite secret.
- **The developer's machine.** All signing roots live there, with no version control or CI.

---

## 3. What is done well

- **Signed, bound peer messages.** Signatures cover the exact serialized bytes with `domain || 0x00 || payload` separation. Messages bind sender, recipient, session, timestamp and a 16-byte nonce, with a replay cache (`ProtocolCrypto.swift:105-127`).
- **Local keys only.** Both sides verify against locally stored keys, never server-supplied ones. The host also cross-checks the signed sender against the server-stamped sender (`HostService.swift:325`).
- **Revocation is enforced locally** by the host's trust store, independent of the server. Server-side revoke also kicks the live socket.
- **Split trust stores.** Pairing to a Mac never lets that Mac control you.
- **SAS construction.** It mixes the X25519 secret, the invite secret, both identity keys and both nonces. A third party cannot predict or grind it, and an attacker cannot make the genuine phone display the attacker's code.
- **Primitive hygiene.** The pairing MAC uses a constant-time compare; randomness comes from `SecRandomCopyBytes` and `crypto.getRandomValues`.
- **Release clients pin the API host** (`ClientDirectory.swift:50-56`), so a QR cannot redirect them.
- **Worker hygiene.** All D1 access is parameterised. HMAC verification is constant-time with separate domains for challenges and tokens. Role headers are overwritten before reaching the Durable Object. Internal `/kick` and `/state` are unreachable from outside. Guests can only send pairing frames. Frames are capped at 64 KB. Errors are generic. The Apple JWT check pins RS256, issuer, audience and expiry. The Worker fails closed without `TOKEN_SECRET`.
- **Host surface.** Hardened runtime with no entitlement exceptions. The Mac target has no URL scheme, XPC or local IPC. Farhand's own windows are excluded from capture. Pointer coordinates and click counts are clamped. Held keys and buttons are released on teardown. Clipboard flows one way only, client to host. There is a 12 s heartbeat cut-off and a 30 s ICE-failure timer.
- **Force-relay can only be ratcheted on.** The client option is inside the signed offer and the server flag is OR-ed.
- **Supply chain.** No committed secrets. The Worker has one runtime dependency with an integrity-hashed lockfile. Sparkle stays off without an EdDSA key. The release script notarizes, staples and runs `spctl`.

---

## 4. Findings table

Severity is the verified severity. Where verifiers in different domains disagreed, the range is given in the detailed finding and the table shows my consolidated rating. Verdict "plausible" means the mechanism is in the code but the trigger was not demonstrated.

| ID | Sev | Title | Domain | Verdict | Primary location |
|---|---|---|---|---|---|
| F-01 | High | Host trust list, API base and pause flag are unauthenticated user-writable state | host / crypto / pairing | Confirmed | `TrustStore.swift:45-52,82-86`; `FarhandMacApp.swift:25-29` |
| F-02 | Medium | Release Mac build likely stores the long-term private key in a plaintext file | crypto / client / supply chain | Plausible | `KeyStore.swift:32-34,103-116`; `Farhand.entitlements`; `release-mac.sh:17-31` |
| F-03 | Medium | SAS not enforced; first valid request owns the dialog; Approve is the default button | pairing / crypto | Confirmed | `HostService.swift:222-244`; `PairingView.swift:64-78` |
| F-04 | Medium | Invite secret exposed: no Associated Domains, Worker-served JS, `farhand://` hijack, pasteboard | pairing / client / worker / supply chain | Confirmed | `apple/Apps/iOS/Farhand.entitlements`; `worker/src/index.ts:148-172`; `PairingView.swift:56-59` |
| F-05 | Medium | End, Pause, hotkey and Revoke are no-ops during connecting; revocation race | webrtc / pairing | Confirmed | `HostService.swift:249-255,274-275,366-398` |
| F-06 | Medium | iOS deep link starts pairing and auto-trusts a host with no client consent | client / crypto / pairing | Confirmed | `apple/Apps/iOS/Sources/FarhandApp.swift:30-33`; `ClientPairing.swift:118-128` |
| F-07 | Medium | Any self-registered device can mint 4-hour TURN credentials | worker / webrtc | Confirmed | `worker/src/index.ts:109-114`; `turn.ts:10-21` |
| F-08 | Medium | No rate limiting on registration, auth or API; challenges reusable | worker | Confirmed | `worker/src/index.ts:46-47`; `auth.ts:19-32,44-63` |
| F-09 | Medium | Rooms: no per-socket rate limit, unbounded guests | worker / pairing | Confirmed | `worker/src/room.ts:72-190` |
| F-10 | Medium | Standing unattended trust: no session history or notification; indicator lags capture | host | Confirmed | `HostService.swift:341-398`; `HostController.swift:111-123` |
| F-11 | Medium | Panic hotkey is not a lockout; registration result unchecked | host | Confirmed | `GlobalHotkey.swift:32-37`; `HostController.swift:75-78` |
| F-12 | Medium | Remote-screen snapshots stored sharp and unprotected, backed up, shown on home screen | client / host | Confirmed | `SnapshotStore.swift:10-21`; `HomeView.swift:102-103` |
| F-13 | Medium | Every build ships CFBundleVersion 1: no Sparkle ordering or rollback protection | supply chain | Confirmed | `apple/Apps/Mac/Info.plist:19-22`; `release-mac.sh:20` |
| F-14 | Medium | Swift dependency pins (prebuilt WebRTC, Sparkle) not enforced or committed | supply chain | Confirmed | `FarhandCore/Package.swift:11-12`; `project.yml:18-20` |
| F-15 | Low | Paired peer can crash host or client with unchecked numeric conversions | webrtc / host | Confirmed | `InputInjector.swift:99,115`; `PeerSession.swift:226` |
| F-16 | Low | Auth challenge not origin-bound; bearer tokens irrevocable for 1 h | crypto / worker / client | Confirmed | `APIClient.swift:101-120`; `auth.ts:10,64-86` |
| F-17 | Low | PairChallenge and PairResult not transcript-bound; request timestamp unchecked | crypto / pairing | Confirmed | `pairing.proto:47-64`; `ClientPairing.swift:105-131` |
| F-18 | Low | Host signs NOT_PAIRED for a relay-chosen recipient with a wildcard session ID | crypto | Confirmed | `HostService.swift:319`; `ClientSession.swift:292` |
| F-19 | Low | Session-binding gaps: `end` not peer-bound, in-memory replay cache, answer not bound to offer, pre-emption | crypto / webrtc / host | Confirmed | `HostService.swift:334-335,364`; `ProtocolCrypto.swift:95-127` |
| F-20 | Low | Signaling signed but not encrypted; ICE server list from Worker unauthenticated; no host relay-only | crypto / webrtc | Confirmed | `ProtocolCrypto.swift:71-77`; `room.ts:154`; `APIClient.swift:150-153` |
| F-21 | Low | Pairing state machine races: approval not cancellable, close reopens a window, server row not rolled back | pairing / host | Confirmed | `HostService.swift:176-220`; `PairingView.swift:40` |
| F-22 | Low | No reconciliation between host trust store and server pairings; failed revoke never retried | pairing | Confirmed | `HostService.swift:249-255`; `HostController.swift:101-107` |
| F-23 | Low | `POST /pairings` is one-sided: metadata tracking; client cannot unpair | worker / pairing | Confirmed | `worker/src/index.ts:75-97` |
| F-24 | Low | Kick, revocation and window closure not enforced at message time; pairing-window probe | worker | Plausible / Confirmed | `worker/src/room.ts:82-84,128-163,241-252` |
| F-25 | Low | Sign in with Apple linking has no nonce or freshness check | worker | Confirmed | `worker/src/apple.ts:33-66`; `index.ts:116-124` |
| F-26 | Low | Mac client pushes clipboard on every window focus; host overwrites unconditionally | webrtc / client | Confirmed | `RemoteInputView.swift:39-46,138-141`; `InputInjector.swift:195-200` |
| F-27 | Low | Controlling client can drive Farhand's own security UI; no local authentication on Approve | host / pairing | Confirmed | `InputInjector.swift:14`; `PairingView.swift:75-78`; `MenuContent.swift:25,34,43` |
| F-28 | Low | No timeout for the connecting phase; capture can run with no session | webrtc | Confirmed | `HostService.swift:366-398,487-506` |
| F-29 | Low | Data-channel and setup hardening: labels, text size, candidate queues, bitrate, stopVideo race | webrtc | Confirmed | `PeerSession.swift:223-233,360-367`; `InputInjector.swift:179-193` |
| F-30 | Low | Identity load treats keychain errors as "no key"; planted key file adopted | crypto / host | Plausible / Confirmed | `KeyStore.swift:49-56,103-116`; `DeviceIdentity.swift:44-53` |
| F-31 | Low | iOS: no local auth before control; no privacy cover on background | client | Confirmed | `KeyStore.swift:53`; `SessionView.swift:46-60` |
| F-32 | Low | iOS soft keyboard permits third-party keyboards | client | Confirmed | `TouchSurface.swift:70-80` |
| F-33 | Low | Client API-base allowlist checks only scheme and host; raw value persisted | client | Confirmed | `ClientDirectory.swift:50-57`; `ClientPairing.swift:124-126` |
| F-34 | Low | Client local hygiene: plain trust and metrics files, verbatim host error text, stale revoked hosts | client / pairing | Confirmed | `TrustStore.swift:45-52`; `SessionMetricsLog.swift:9-46`; `ClientSession.swift:330` |
| F-35 | Low | Request bodies fully buffered before the size check | worker | Confirmed | `worker/src/http.ts:35-45` |
| F-36 | Low | Public pages lack security headers and method checks; update bucket not bound in committed config | worker | Confirmed | `worker/src/index.ts:38-40,161-183`; `wrangler.jsonc:10-27` |
| F-37 | Low | No data deletion path for devices, pairings or Apple links | worker | Confirmed | `migrations/0001_init.sql:2-31`; `db.ts:61-67` |
| F-38 | Low | Release script: non-deterministic `sign_update`, swallowed failure, no post-export verification | supply chain | Confirmed | `scripts/release-mac.sh:32-45` |
| F-39 | Low | Appcast unsigned; Sparkle public key not committed | supply chain | Confirmed | `Updater.swift:10-20`; `project.yml:57-59,68` |
| F-40 | Low | `deploy-worker.sh` migrates before testing, deploys before secrets, no `npm ci` | supply chain | Confirmed | `scripts/deploy-worker.sh:10,26-46` |
| F-41 | Info | Crypto hardening notes: replay-cache pruning, key validation, 128-bit IDs, static-static agreement | crypto | Confirmed | `ProtocolCrypto.swift:23-39,117-125,206-219` |
| F-42 | Info | Token issuance does not compare presented key with stored key | worker | Confirmed | `auth.ts:57-67`; `db.ts:21-28` |
| F-43 | Info | Relay target lookup by tag matches role tags and stale sockets | worker | Confirmed | `room.ts:96,145-154,165-169` |
| F-44 | Info | Paired client can direct host ICE checks at arbitrary addresses | webrtc | Confirmed | `PeerSession.swift:223-233` |
| F-45 | Info | Input surface is unrestricted: no permission tiers | host | Confirmed | `HostService.swift:411-418` |
| F-46 | Info | Peer names from the server are attacker-chosen | worker | Confirmed | `auth.ts:58`; `room.ts:116,268-276` |
| F-47 | Info | No version control or CI; all signing roots on one dev machine | supply chain | Confirmed | repository root; `scripts/release-mac.sh` |

---

## 4a. Status of each finding (2026-12-05)

This review is a snapshot from 2026-11-27, kept for the record. The table below says where each finding stands in the code today. "Partly" names what is still open. Line numbers elsewhere in this document are from the reviewed commit and are stale.

| ID | Status | Today |
|---|---|---|
| F-01 | Fixed | Trust lists and pause flags are HMAC-authenticated and fail closed; no API-base override in release. |
| F-02 | Fixed | Release builds keep keys in the login keychain; the file store is Debug-only. |
| F-03 | Fixed | The host requires the typed code, a second request aborts the ceremony, Approve is not the default. |
| F-04 | Fixed | Universal link with Associated Domains, `/pair` runs no script, no `farhand://` in release, copied link is concealed and rotated. |
| F-05 | Fixed | End, Pause, the hotkey and Revoke stop a session that is still connecting. |
| F-06 | Fixed | A link only stages the invite; the user confirms and types the code before anything is trusted. |
| F-07 | Partly | Paired devices only, 10-minute credentials, per-IP and per-device daily caps, server-side alert. Open (not planned in code; use a Cloudflare billing alert): no per-device identifier on the credential; relayed bytes have no cap. |
| F-08 | Fixed | Rate limits and single-use challenges. The hourly cron deletes devices that never paired after 30 days unseen. |
| F-09 | Fixed | Per-socket token bucket, window token, guest and join caps. |
| F-10 | Fixed | The Mac keeps a local history of sessions (Settings ▸ Devices: last connected, Recent Sessions) and posts a notification when a device connects (setting, default on). The history is a plain file: anything running as the user can delete it. |
| F-11 | Fixed | The hotkey pauses sharing until resumed; a failed registration is shown. |
| F-12 | Fixed | Snapshots are small, blurred, in Caches, not backed up, pruned; "Show previews of your Macs" turns them off and deletes them. |
| F-13 | Fixed | Build numbers increase and are checked against the published feed. |
| F-14 | Fixed | Exact pins, committed `Package.resolved`, checksums verified at release. |
| F-15 | Fixed | Numeric conversions are range-checked. |
| F-16 | Partly | Challenges are single-use. Open: the signature is not origin-bound; tokens can't be revoked within their hour. |
| F-17 | Fixed | Challenge and result carry a hash of the client's request and the host nonce; clients require them for invites marked `b=1`. Pairing with a 0.1.10 host stays unbound. |
| F-18 | Fixed | The "not paired" reject echoes the offer's session ID and is rate-limited; clients take no empty-session wildcard; server-asserted states are worded as coming from the service. |
| F-19 | Partly | `end` is peer-bound, the replay cache is bounded, the host refuses messages older than its start, session IDs are checked. Open: the answer is not bound to the offer's nonce. |
| F-20 | Open | Signaling bodies are signed, not encrypted to the relay; ICE servers come from the Worker; no host-side relay-only setting. |
| F-21 | Fixed | Approval is guarded and rolled back on failure. |
| F-22 | Partly | A failed server-side revoke is remembered in the trust store and retried whenever signaling connects. Open: no reconciliation with the server's pairing list. |
| F-23 | Fixed | Pairing rows need proof the client took part; clients can unpair; last-seen is rounded down to the hour in every API answer. |
| F-24 | Fixed | Closed sockets are dropped at message time; the window is checked per frame; closed and wrong-token answers match. |
| F-25 | Partly | Token freshness is checked and a challenge-bound nonce is supported; FarhandCore computes and sends it. Open: neither app has a Sign in with Apple screen yet, so `APPLE_REQUIRE_NONCE` stays off until one ships. |
| F-26 | Fixed | Clipboard push follows the setting, the change count and the concealed filter. |
| F-27 | Partly | Injected events are marked and ignored by the pill, the pairing window and Settings ▸ Devices; no pairing can open during a session; Approve during a session needs the owner. Open: not yet confirmed end to end on a real session. |
| F-28 | Fixed | Connect and recovery deadlines. |
| F-29 | Fixed | Channel labels, text size, candidate and bitrate caps. |
| F-30 | Fixed | Keychain errors are not read as "no key"; no planted key file in release. |
| F-31 | Partly | Privacy cover in the app switcher; optional "Require Face ID to Connect" (default off). Open: a session keeps running in the background. |
| F-32 | Fixed | The iOS app refuses third-party keyboard extensions. |
| F-33 | Fixed | `APIBasePolicy`: only the official server (https, no port, user, query or fragment, path `/api/v1`); Debug builds also a server on this machine. The checked form is what gets stored. |
| F-34 | Fixed | The metrics log holds the host ID, not its name; a Mac that revoked this device shows "No longer paired" with Forget. |
| F-35 | Fixed | Bodies are read through a bounded reader. |
| F-36 | Fixed | Security headers on every response, method checks, the update bucket is in the committed config. |
| F-37 | Partly | Routes to unlink Apple sign-in, delete the account and delete the device (`DELETE /api/v1/device`); the cron purges devices unseen for 400 days and old revoked pairings. Open: the apps don't call the delete routes yet. |
| F-38 | Fixed | The release script fails hard and verifies after export. |
| F-39 | Fixed | Signed feed required; the public key is committed. |
| F-40 | Fixed | `npm ci`, then tests, secrets, migrations, deploy; secrets are never regenerated on a failed listing; `TOKEN_SECRET` rotation is in `docs/setup.md`. |
| F-41 | Partly | Replay cache is bounded; an all-zero key agreement is rejected (small-order keys). Open: 128-bit device IDs; static-static agreement. |
| F-42 | Accepted | The device ID is the hash of the signing key, so a different key is a different device; there is no stored key to disagree with. |
| F-43 | Fixed | Only a device ID can select a socket; role tags are refused as targets. |
| F-44 | Fixed | A peer's ICE candidates (trickled or inside the SDP) are dropped when they name loopback, unspecified, multicast, broadcast or reserved addresses, port 0, or a host name that isn't an mDNS `.local` name. |
| F-45 | Open | No per-device permission tiers; only host-wide switches. |
| F-46 | Partly | Apps show only locally stored, sanitized names. Open: the server still stores and relays the names devices give. |
| F-47 | Partly | The repo is on GitHub with review rules; releases are cut only from pushed `main`. Open: no CI; the signing keys are on one machine. |

**Added after the review: the privacy screen (branch `privacy-glass`, 2026-12-05).** A cover that hides the session from the person at the Mac is what remote-access scams rely on, so it is limited: the owner can turn it off ("Allow devices to hide this Mac's screen"; the switch is a trust-store flag, so `defaults write` can't turn it on); the cover always names the device in control and the emergency shortcut; it never shows when the shortcut is unavailable without leaving the menu bar (and its End Session) uncovered; the input lock is off by default, can't be turned on by an injected click, and needs a working shortcut; the session history marks every session that hid the screen; the connect notification still fires. The cover is left out of the stream by title and only reported to the client after the exclusion succeeded. Putting the Mac back after a session re-locks a Mac the session found locked (a session that unlocked it with the Unlock button no longer leaves it open), but never when someone used the Mac's own keyboard or mouse meanwhile. It calls the private `SACLockScreenImmediate`; if that symbol disappears it falls back to turning the display off, which locks only when the Mac asks for its password right after display sleep.

---

## 5. Detailed findings

### F-01 (High): Host trust list, API base and pause flag are unauthenticated user-writable state

**Description.** `trusted-clients.json` in `~/Library/Application Support/Farhand` is the sole authority for who may control the Mac. It is loaded with a bare `JSONDecoder`, with no MAC, no signature and no re-check that `deviceID == hash(ed25519)`; that binding is enforced only in `add()`. A duplicate ID traps at launch through `Dictionary(uniqueKeysWithValues:)`. A decode failure silently yields an empty store.

The Mac host reads `FARHAND_API_BASE` or the `apiBase` default in every build configuration and passes it to `APIClient.base(from:)` with no host or scheme check. The client path does have a release allowlist. The pause flag is the plain default `host.paused`. The app is unsandboxed.

**Attack scenario.** Malware running as the user, with no TCC grants of its own:
1. Appends its key to `trusted-clients.json`.
2. Runs `defaults write ai.pmnotes.farhand.mac apiBase https://evil.example/api/v1`.
3. Restarts Farhand.

The host joins the attacker's signaling server and the attacker's signed offer verifies against the planted key. The attacker gets screen video and CGEvent injection under Farhand's grants, and the access outlives removal of the malware.

Editing the JSON alone is not enough against the production Worker, because the Worker gates the client role on a D1 pairing. The attacker needs the API-base redirect or the host private key (see F-02).

**Evidence.** `TrustStore.swift:45-52,66-68,82-86`; `FarhandMacApp.swift:25-29` (re-read: no `#if DEBUG`); `APIClient.swift:96-99`; `ClientDirectory.swift:50-56`; `HostController.swift:20-22`; `apple/Apps/Mac/Farhand.entitlements` (empty dict); `worker/src/index.ts:134-136`; `room.ts:144`.

**Severity note.** Verifiers rated this high (host) and medium (crypto, pairing). I keep high. Local malware is in the stated threat model, and the result is a clean TCC bypass plus a durable remote backdoor. Medium is defensible if same-user code execution is weighted as already catastrophic.

**Recommendation.**
- Authenticate the trust store: keep it in the keychain, or HMAC or sign it with a keychain-held key and fail closed, visibly.
- Validate every entry on load (ID/key binding, lengths, duplicates).
- Compile the API-base override out of release builds, or apply `allowedAPIBase` to the host path.
- Keep the pause flag in the protected store.
- Notify the user when the trusted set changes outside a pairing ceremony.

**Effort.** M.

### F-02 (Medium, plausible): Release Mac build likely stores the long-term private key in a plaintext file

**Description.** `KeychainKeyStore` sets `kSecUseDataProtectionKeychain` on macOS. That keychain normally needs an `application-identifier` or `keychain-access-groups` entitlement, which a Developer ID build gets only from a provisioning profile. The Mac entitlements file is an empty dict and `release-mac.sh` signs manually with no profile.

`DefaultKeyStore.save` explicitly catches `errSecMissingEntitlement` / -34018 and silently writes the 64-byte Ed25519 + X25519 blob to `device-key-v1.bin` (mode 0600, readable by any same-user process). `docs/setup.md:102` claims signed builds use the keychain.

**What is and is not shown.** A development-signed build on this machine carries only `get-task-allow`, and a key file exists on disk. No notarized Developer ID build was available, so the release behaviour is inferred, not observed.

**Attack scenario.** Same-user malware reads one file. If the fallback is what ships, the attacker can then, with no API-base redirect:
- authenticate to the production Worker as the host and `POST /pairings` for its own device, then edit `trusted-clients.json` (completing F-01);
- impersonate this Mac to its paired clients;
- control every host this Mac is paired to as a client, because one identity serves both roles.

**Evidence.** `KeyStore.swift:32-34,79-83,103-116`; `apple/Apps/Mac/Farhand.entitlements`; `scripts/release-mac.sh:17-21,23-31`; `docs/setup.md:102`; `FarhandMacApp.swift:20-30`.

**Recommendation.**
- First, verify on a notarized build which store is used, and log it at startup.
- Add `keychain-access-groups` with a Developer ID provisioning profile, or use the login keychain with an ACL bound to the code signature.
- Make the file fallback DEBUG-only; fail loudly in release.
- Assert entitlements in the release script and correct `setup.md`.

**Effort.** M.

### F-03 (Medium): SAS is not enforced; first valid request owns the dialog; Approve is the default button

**Description.** Anyone holding the invite secret can produce a valid `PairRequest` with their own keys and gets a valid SAS for those keys. The host shows "Pair with <name>?" plus the code, with Approve bound to `.defaultAction` (Return). Nothing must be typed or matched, and the client never confirms.

`guard pendingClient == nil` silently drops later requests, so the first arrival owns the dialog. The displayed name is the attacker-chosen `client.name`, with no length or content check. The legitimate phone stays on "waiting".

**Attack scenario.** A malicious Worker (see F-04 for how it gets the secret) or a QR thief:
1. Submits a `PairRequest` from its own device, named like the user's phone, before or instead of the real one.
2. The Mac shows a confirmation at exactly the moment the user expects one.
3. The user presses Return.
4. The attacker's key is trusted locally and registered server-side.

The attacker cannot make the genuine phone show a matching code, so the attack depends on the user approving while the phone shows no code. A replayed old challenge (F-17) can make the phone show *a* code.

**Evidence.** `HostService.swift:176-188,222-244`; `PairingView.swift:64-78` (re-read); `ProtocolCrypto.swift:161-173,206-219`.

**Severity note.** One reviewer rated this high. Verifiers settled on medium because a user action is required. It is the single most important fix, because it is the bridge from "Worker compromised" to "Mac compromised".

**Recommendation.**
- Make the SAS enforcing: the user types on the Mac the 6 digits shown on the phone, or picks them from several choices.
- Remove `.defaultAction` from Approve.
- Abort and warn when a second valid request arrives.
- Length-limit and sanitize the client name; show platform and a key fingerprint.
- Shorten the invite TTL.

**Effort.** M.

### F-04 (Medium): Invite secret exposure paths

**Description.** There are four leak paths.
- **No universal links.** Both entitlements files are empty dicts (re-read), so `applinks:farhand.pmnotes.ai` is never claimed, although `docs/setup.md:101` says it is. The AASA also falls back to a literal `TEAMID`. A QR scanned with the Camera app therefore always opens Safari on `/pair`.
- **Worker-served JavaScript.** The `/pair` page is served with no CSP and its inline script reads `location.hash`, which holds the secret (`index.ts:170`, re-read). The code comment that the secret "never reaches this server" holds only while the Worker serves honest JavaScript.
- **Custom scheme.** The page forwards the fragment to `farhand://pair…`, which any installed iOS app can register.
- **Pasteboard.** "Copy link" writes the full invite to `NSPasteboard.general`. That is readable by any process, kept by clipboard managers and synced by Universal Clipboard for the 300 s window.

**Attack scenario.**
- A malicious Worker exfiltrates the fragment and races its own pairing (F-03).
- A malicious iOS app that registers `farhand` receives the invite and pairs itself. Because it *is* the pairing peer, it shows the matching SAS, so the SAS does not help. This is the one path where even an enforcing SAS does not save the user.

**Evidence.** `apple/Apps/iOS/Farhand.entitlements`; `apple/project.yml:88-91,100-101`; `worker/src/index.ts:148-172`; `PairingView.swift:56-59`; `HostService.swift:143`.

**Recommendation.**
- Add the associated-domains entitlement and the real team ID, and verify with `codesign -d --entitlements -`.
- Serve `/pair` with `default-src 'none'` and no script that touches the fragment.
- Remove the custom-scheme hand-off, or make it carry no secret.
- Mark the pasteboard item concealed and non-syncing, and rotate the secret on copy.

**Effort.** S to M.

### F-05 (Medium): End, Pause, hotkey and Revoke are no-ops during connecting; revocation race

**Description.** `handleOffer` sets `sessionID`, `sessionPeer` and `.connecting`. A Task then awaits `iceProvider()` (a Worker HTTP call with a 10 s timeout) and `media.startVideo()` before creating the `PeerSession`.

`endSessionLocked` begins with `guard let ps = peerSession else { return }` (re-read, `HostService.swift:275`), so in that window it clears nothing. Every stop path funnels through it: menu End, the panic hotkey, Pause, `stop()` and `revoke()`.

The Task re-checks only `self.sessionID == sid`. `paused`, the permission block and trust are checked only when the offer arrives. Data-channel input is not gated on trust.

**Attack scenario.**
- A paired device that expects revocation sends offers repeatedly. The owner clicks Remove; the trust entry goes, but the in-flight offer completes and the session goes live for an untrusted device. This happens if the answer beats the server kick or the server DELETE fails.
- The user hits the panic hotkey during "connecting" and believes the session stopped.
- A malicious Worker can widen the window by stalling `/ice`.

**Evidence.** `HostService.swift:249-255,260-275,362-398,411-436`; `HostController.swift:20-26,75-78`; `APIClient.swift:169,183`.

**Recommendation.**
- Make `endSessionLocked` always clear `sessionID`, `sessionPeer` and pending candidates and stop video, even when `peerSession` is nil.
- Inside the `queue.sync` block, re-check `paused`, `hostingBlockedReason()` and `trust.peer(...)` before creating the `PeerSession` and again before sending the answer.
- Observe trust changes and kill sessions whose peer is no longer trusted.
- Add tests for end, pause and revoke during connecting.

**Effort.** S.

### F-06 (Medium): iOS deep link starts pairing and auto-trusts a host with no client consent

**Description.** `.onOpenURL` passes any URL to `startPairing` (re-read). `PairingInvite(url:)` reads only the fragment and ignores scheme, host and path. The app cancels any pairing in progress, authenticates, and sends a signed `PairRequest` carrying device ID, both public keys, device name and app version. On a host-signed `approved` it calls `trust.add` with an attacker-chosen name. The client-side SAS is display only.

This is iOS only; the Mac target registers no scheme.

**Attack scenario.** The attacker runs a real Farhand host on the production Worker with auto-approve and gets the victim to follow `farhand://pair#…&n=<victim's Mac name>`.
- Immediate effects: a stable device identifier leaks, a look-alike host card appears, and a legitimate pairing in progress is cancelled.
- Later harm: the victim connects to the fake entry and types credentials into an attacker-rendered screen.

No control of the victim's devices is gained.

**Evidence.** `apple/Apps/iOS/Sources/FarhandApp.swift:30-33`; `PairingInvite.swift:39-53`; `ClientDirectory.swift:103-118`; `ClientPairing.swift:78-99,118-128`.

**Severity note.** Verifiers gave medium twice and low once.

**Recommendation.**
- Require explicit confirmation before any network activity for link-initiated pairing, and before `trust.add`.
- Validate scheme, host and path.
- Never cancel an active pairing from a URL open.
- Flag name collisions and show a fingerprint.

**Effort.** S.

### F-07 (Medium): Any self-registered device can mint 4-hour TURN credentials

**Description.** `GET /ice` requires only a device token (re-read, `index.ts:109-114`). Tokens are self-service for any fresh Ed25519 key. Each call makes an upstream Cloudflare request and returns credentials with a 4 h TTL. There is no pairing check, no caching, no per-device identifier and no rate limit. A revoked device can still mint credentials.

**Attack scenario.** A script loops key generation, token, and `/ice` to obtain free relay capacity billed to the operator. Alternatively it exhausts the upstream API so legitimate users silently fall back to STUN only (`turn.ts:34-38`).

**Evidence.** `worker/src/index.ts:109-114`; `turn.ts:10-21,34-38`; `auth.ts:44-68`.

**Recommendation.**
- Issue credentials only to devices with at least one active pairing.
- Cut the TTL to minutes.
- Add a per-device rate limit and a per-device custom identifier.
- Set a billing alert.

**Effort.** S.

### F-08 (Medium): No rate limiting on registration, auth or API; challenges reusable

**Description.** `/auth/challenge` and `/auth/token` are unauthenticated and unthrottled, and no rate-limit binding exists in `wrangler.jsonc`. Challenges are stateless HMACs over `exp.rand`, neither single-use nor key-bound, so one challenge registers unlimited keys for 2 minutes. Each registration writes a permanent `devices` row with no cleanup.

A zone-level WAF rule could exist outside the repo; nothing in the repo shows one.

**Attack scenario.** Sustained registration fills D1 and runs up Worker and D1 cost.

**Evidence.** `worker/src/index.ts:46-47`; `auth.ts:9,19-32,44-63`; `db.ts:17-29`; `wrangler.jsonc:1-29`.

**Recommendation.**
- Rate-limit per IP on unauthenticated routes and per device on authenticated ones.
- Bind the challenge to the public key.
- Add a scheduled job that purges never-paired devices.

**Effort.** S to M.

### F-09 (Medium): Rooms have no per-socket rate limit and unbounded guests

**Description.** There is only the 64 KB per-frame cap. Every frame wakes the Durable Object, and relay and pairing frames are forwarded to the host. While a pairing window is open (up to 600 s), any authenticated device that knows the host ID joins as a guest. Guests are uncapped; each join does a D1 write and a presence broadcast.

Any device can also join its *own* room as host and flood, so cost abuse needs no victim.

One reviewer claim is corrected: junk guest frames do **not** occupy the single pairing slot, because the host verifies the invite MAC first. The effect is CPU, log noise and cost, not a reliable denial of pairing.

**Evidence.** `worker/src/room.ts:17,72-125,128-190`; `HostService.swift:223-240`.

**Recommendation.**
- Add a token bucket per socket.
- Cap guests at a handful and limit pairing frames per guest.
- Require a window token (for example a hash of the invite secret) at guest join.

**Effort.** M.

### F-10 (Medium): Standing unattended trust with no session history or notification

**Description.** Once paired, a device can start a session at any time. The only gates are trust membership, the pause flag and TCC. There is no notification, no sound and no persistent log.

The amber pill appears only on `.live`, while capture starts in `.connecting`. The pill is placed on `NSScreen.main` while capture targets `CGMainDisplayID`, so on multi-display setups it may be on another screen. A live session holds a display-sleep assertion.

Unattended access is the product's purpose. The gap is the missing audit trail.

**Attack scenario.** A paired or planted device connects while the owner is away, reads and acts, then disconnects. Nothing records it.

**Evidence.** `HostService.swift:341-398,493`; `HostController.swift:111-123`; `ControlledOverlay.swift:20-28`; `SleepAssertion.swift:11-15`.

**Recommendation.**
- Add a session history (peer, start, end, reason) and a user notification on start and end.
- Show the indicator from `.connecting`, on the captured display.
- Offer an optional "ask before each connection" mode, re-approval after inactivity, and an idle timeout.

**Effort.** M.

### F-11 (Medium): Panic hotkey is not a lockout

**Description.** The hotkey calls `endSession(.hotkey)` only. It does not pause, cool down or block the peer, so the next signed offer is accepted about a second later. `RegisterEventHotKey`'s status is discarded and `isRegistered` is never read, yet the shortcut is advertised unconditionally. The other controls live in a menu the remote party can also operate, and injected input is not suspended on physical activity.

**Attack scenario.** The owner presses the hotkey; a hostile or auto-reconnecting client is live again at once and fights for the pointer. Combined with F-05, the hotkey may do nothing at all.

**Evidence.** `GlobalHotkey.swift:32-37`; `HostController.swift:75-78,91-94`; `ControlledOverlay.swift:41`; `HostService.swift:362-364`.

**Recommendation.**
- Make the hotkey set `paused` until the owner explicitly resumes.
- Check and surface the registration result.
- Consider suspending injection briefly after physical HID input.

**Effort.** S.

### F-12 (Medium): Remote-screen snapshots stored sharp and unprotected

**Description.** On end, failure and iOS backgrounding, the last frame is written as a JPEG up to 1280 px to `Application Support/Farhand/snapshots/<hostID>.jpg`. No file protection class or backup exclusion is set. Blur is applied only at display time in the connecting overlay; the host card renders the image sharp. The file is removed only on Forget, not on revocation, and there is no setting to disable it.

**Attack scenario.** A session ends with a password manager on screen. The image persists on the phone (and in iCloud or Finder backups) or on the client Mac, where any same-user process can read it.

**Evidence.** `SnapshotStore.swift:10-21`; `RemoteSessionModel.swift:76-79,217-241`; `SessionView.swift:57-58`; `HomeView.swift:102-103`; `VideoRenderer.swift:209-223`; `ClientDirectory.swift:96-99`.

**Recommendation.**
- Blur and downscale before writing, or keep the image in memory only.
- Store in Caches with complete file protection and backup exclusion.
- Delete on revoked or not-paired; add an off switch.

**Effort.** S.

### F-13 (Medium): Every build ships CFBundleVersion 1

**Description.** `Info.plist` hardcodes `CFBundleShortVersionString` 1.0 and `CFBundleVersion` 1 as literals (re-read). The `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` overrides from `release-mac.sh` never reach the bundle. Sparkle orders updates by `CFBundleVersion`, so with every release at 1 it cannot tell old from new. The update would also be re-offered in a loop.

No release exists yet, and `wrangler.jsonc` has no `UPDATES` bucket binding (confirmed), so the feed currently returns 404.

**Attack scenario.** Someone with write access to the feed or bucket, but without the Sparkle key, publishes an appcast item pointing at an old, validly signed, vulnerable ZIP. All hosts install it.

**Evidence.** `apple/Apps/Mac/Info.plist:19-22`; `apple/project.yml:25-26,47-59`; `scripts/release-mac.sh:10-11,20`.

**Recommendation.**
- Set both keys to `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` in `project.yml`.
- Read them back in the release script and fail on mismatch.
- Require a monotonic build number and use `generate_appcast`.

**Effort.** S.

### F-14 (Medium): Swift dependency pins not enforced or committed

**Description.** WebRTC (`stasel/WebRTC`, a personal repository shipping a prebuilt xcframework), Sparkle and swift-protobuf all use open `from:` ranges. The only `Package.resolved` that pins Sparkle lives inside the gitignored, regenerated `.xcodeproj`. The release script does not pass `-disableAutomaticPackageResolution`. Pins currently hold on this machine until the project directory is deleted or the tree is checked out fresh.

**Attack scenario.** An upstream account takeover publishes a new tag with a backdoored binary. A clean release build resolves it, signs it with Developer ID and notarizes it. The result is code execution in every host, with screen and input rights.

**Evidence.** `apple/Packages/FarhandCore/Package.swift:11-12`; `apple/project.yml:18-20`; `.gitignore:9`; `scripts/release-mac.sh:15-21`.

**Recommendation.**
- Pin exact versions or revisions.
- Commit a `Package.resolved` outside the ignored path and build with `-onlyUsePackageVersionsFromResolvedFile`.
- Record and check the xcframework SHA-256 in this repo.
- Longer term, mirror or self-build WebRTC.

**Effort.** S.

### F-15 (Low): Paired peer can crash host or client with unchecked numeric conversions

**Description.** There are three one-message traps:
- `Int32((-s.dy).rounded())` on a protobuf float traps on NaN, infinity or out-of-range values (`InputInjector.swift:115`, re-read).
- `UInt32(raw …)` traps on a negative `UNRECOGNIZED` button value (`InputInjector.swift:99`).
- `Int32(c.sdpMlineIndex)` on a `uint32` from the signed ICE message traps above `Int32.max` (`PeerSession.swift:226`, re-read). This one runs on both roles and before any WebRTC connection, so a paired host can also crash a client.

Nothing relaunches the host after a crash.

**Attack scenario.** One message takes the host offline for all paired devices until someone relaunches it locally. It needs a paired peer that already has control, so this is denial of service and robustness (an honest client bug has the same effect).

**Evidence.** As above; `HostService.swift:417-418`; `PeerSession.swift:398-401`.

**Recommendation.**
- Add one `validate(_:)` step at the `HostService` boundary.
- Use `Int32(exactly:)` / `UInt32(exactly:)` or clamping conversions.
- Add fuzz-style unit tests over every numeric and enum field.

**Effort.** S.

### F-16 (Low): Auth challenge not origin-bound; bearer tokens irrevocable for 1 h

**Description.** The client signs `"farhand/v1/auth" || 0x00 || challenge` for whatever its configured server returns. Nothing names the server, the X25519 key or the device metadata, and those unsigned fields are upserted into D1. Challenges are replayable for 2 minutes.

Tokens are HMAC blobs with device ID and expiry only. They are never checked against D1 and carry no key ID, so rotating `TOKEN_SECRET` logs everyone out at once. `bearerFrom` also accepts the token in `Sec-WebSocket-Protocol`; shipped clients appear not to use that form.

**Attack scenario.** A rogue server (a Debug client following `u=`, or a Mac host redirected through F-01) relays a production challenge and obtains a production token for the victim's device ID. With it the attacker can list hosts and pairings, occupy the room (which kicks the real socket; clients treat a kick as final), draw TURN credentials, link an Apple account and, for a host, add or revoke server pairings. End-to-end signatures still prevent control.

**Evidence.** `APIClient.swift:101-120`; `worker/src/auth.ts:10,19-32,44-97`; `db.ts:21-28`; `room.ts:88-91`.

**Recommendation.**
- Sign a structured message that includes the API origin, both keys and the name; verify the origin server-side.
- Make challenges single-use or key-bound.
- Add a key ID to tokens and consider a per-device token generation counter.

**Effort.** M (protocol version bump).

### F-17 (Low): Pairing messages lack transcript binding

**Description.** `PairChallengeBody` is {host ID, client ID, host nonce}. `PairResultBody` is {host ID, client ID, approved, host name}. Neither carries the client nonce, a request hash or a timestamp. The client accepts a result once any validly signed challenge has been seen. `PairRequestBody.timestamp_ms` is never checked.

**Attack scenario.** A malicious Worker replays a recorded challenge plus `approved` result from an earlier ceremony between the same devices. The client shows "Paired" and re-adds the genuine host although nobody approved. The host's trust is unchanged, so no control is gained, but the client's UI is forged. A replayed challenge also makes the phone show a code during an F-03 attack.

**Evidence.** `protocol/proto/farhand/v1/pairing.proto:47-64`; `ClientPairing.swift:105-131`; `HostService.swift:198-203,229-232`; `ProtocolCrypto.swift:161-173`.

**Recommendation.**
- Include both nonces and SHA-256 of the `PairRequest` body in both signed bodies, and check them.
- Add a key-confirmation MAC.
- Enforce timestamp freshness.

**Effort.** M.

### F-18 (Low): Host signs NOT_PAIRED for a relay-chosen recipient with a wildcard session ID

**Description.** On `unknownSender` the host signs `SessionReject{NOT_PAIRED}` addressed to the unauthenticated envelope `fromDeviceID`, with `session_id = ""` (re-read, `HostService.swift:319`). Clients accept an empty session ID as matching any session and show "no longer paired, pair again".

**Attack scenario.** A malicious Worker obtains a fresh host-authenticated message on demand and uses it to push a user into a new pairing ceremony, which is exactly the moment F-03 needs.

**Evidence.** `HostService.swift:299-303,312-320`; `ClientSession.swift:286-292,315-316,326`.

**Recommendation.**
- Do not sign replies to unauthenticated input.
- Remove the empty-session wildcard.
- Require 32-hex session IDs.

**Effort.** S.

### F-19 (Low): Session-binding gaps

**Description.**
- `end` checks only the session ID, not `sessionPeer` as the ICE branch does (re-read, `HostService.swift:331` and `:335`).
- The session ID is client-chosen and unvalidated.
- Answers carry no offer hash.
- The signed body carries no role or room, although one identity serves both roles on a Mac.
- The replay cache is in memory, so offers captured within 120 s are accepted again after a host restart.
- The client's verifier is per session.
- Any paired client's offer silently replaces another client's live session.

**Attack scenario.** A malicious Worker replays an offer after a host restart. Capture starts and the session slot is taken, but DTLS cannot complete, so nothing is disclosed. A paired client colluding with the relay ends another client's session.

**Evidence.** `HostService.swift:330-335,341-372`; `ProtocolCrypto.swift:95-127`; `ClientSession.swift:51,85`; `peer.proto:19-37`.

**Recommendation.**
- Add the peer check for `end` (one line).
- Validate session IDs.
- Add a boot-time timestamp floor.
- Put the offer nonce in the answer.
- Use per-direction signing domains.
- Decide a policy for cross-device pre-emption.

**Effort.** S for the first three, M for the rest.

### F-20 (Low): Signaling is signed but not encrypted; ICE configuration is Worker-controlled

**Description.** `SignedPeerMessage.body` is plaintext to the relay. The Worker sees SDP, every ICE candidate (LAN, VPN and public IPs of both sides), display name and size, and end reasons. The ICE server list and `force_relay` come from `/ice` unauthenticated, so a malicious Worker can substitute its own TURN server and sit on the media path. Content stays protected by DTLS-SRTP with signed fingerprints. The host has no relay-only preference of its own.

**Attack scenario.** A compromised Worker or Cloudflare account passively builds a log of who connects to which Mac, from where and when.

**Evidence.** `ProtocolCrypto.swift:71-77`; `worker/src/room.ts:143-155`; `DeviceIdentity.swift:39-41`; `APIClient.swift:150-153`; `PeerSession.swift:108-114`; `HostController.swift:54-56`.

**Recommendation.**
- Seal the body with an AEAD keyed from the paired X25519 secret, ideally with an ephemeral exchange.
- Pin allowed TURN and STUN hostnames in the apps.
- Add a host-side relay-only preference.

**Effort.** M.

### F-21 (Low): Pairing state machine races

**Description.**
- `approvePairing` awaits `POST /pairings` off-queue, then unconditionally trusts the captured client. Reject, close or expiry in between does not cancel it.
- Closing the window during confirmation enqueues reject then close, and reject's `openPairing()` runs after the close. The result is a fresh 300 s server window and new secret with no window visible. The new secret is never displayed.
- On `addPairing` failure, `pendingClient` and `inviteSecret` stay set.
- A server pairing row created before an abort is never rolled back.
- `ON CONFLICT` un-revokes, so a stale approve Task can undo a revoke.
- Pairing state is read off the host queue in `transport(_:didChange:)`.

**Evidence.** `HostService.swift:143-159,166-220,462-467`; `PairingView.swift:40`; `worker/src/db.ts:52-59`.

**Recommendation.**
- Make approval a single guarded transition with a generation counter.
- Split "reject and show new code" from "reject and close".
- Issue the DELETE on abort after a successful POST.

**Effort.** S to M.

### F-22 (Low): No reconciliation between host trust store and server pairings

**Description.** Revocation is correctly local-first, but the server DELETE is attempted once and failure shows only a transient error. `pairedClients()` has no caller. A locally revoked device keeps the server client role. It can see host presence and relay frames, and each frame triggers a signed reject (F-18) with no rate limit.

**Evidence.** `HostService.swift:249-255,316-320`; `HostController.swift:101-107`; `APIClient.swift:130-134`.

**Recommendation.**
- Persist pending revocations and retry.
- Reconcile `GET /pairings` against the trust store on every signaling connect.
- Drop or rate-limit replies to unknown senders.

**Effort.** S.

### F-23 (Low): `POST /pairings` is one-sided; clients cannot unpair

**Description.** A pairing row is created on the caller's word. The target only has to exist, and the key check is skipped when `client_ed25519_public` is omitted. The caller then reads the target's name, platform and last-seen through `GET /pairings`. A revoked client can do this to its former host. The 404 is an existence oracle. A client's Forget is local only.

No control is gained; clients ignore server-listed hosts for trust.

**Evidence.** `worker/src/index.ts:75-107`; `db.ts:51-59,81-91`; `ClientDirectory.swift:96-99`.

**Recommendation.**
- Require a client-signed pairing proof.
- Make the key mandatory.
- Add a client-authenticated unpair route.
- Coarsen last-seen.

**Effort.** M.

### F-24 (Low): Room authorization is decided at join only; pairing-window probe

**Description.** `closeWith` sends a kick and closes, but does not flag the attachment. `webSocketMessage` never re-checks `gone`, the pairing, or `pairingUntil`, and every message refreshes activity so the sweep will not reap a chatty socket. If the runtime keeps delivering inbound frames after a server-initiated close (believed but untested), a non-cooperating revoked client or expired guest can keep pushing frames. The host rejects them today, so this is defence in depth.

Separately, the 403-versus-101 difference at join reveals when a host opens pairing, and the welcome frame gives a guest the host's name and platform without the invite secret.

**Evidence.** `worker/src/room.ts:82-84,99-115,128-163,216-227,241-252`; `worker/test/room.test.ts:137-158`.

**Recommendation.**
- Set and check a `kicked` flag.
- Check `pairingUntil` per pairing frame.
- Require a window token for guests and withhold the host name from them.

**Effort.** S.

### F-25 (Low): Sign in with Apple linking has no nonce

**Description.** `/auth/apple` checks signature, issuer, audience and expiry, but no nonce and no `iat` bound. Linking silently overwrites `user_id`. `/me` then lists every device on the account. `email` is stored and unused. Account links carry no control authority.

**Attack scenario.** A captured, still-valid identity token links a throwaway device, which can watch the victim's device names and presence indefinitely.

**Evidence.** `worker/src/apple.ts:33-66`; `index.ts:55-63,116-124`; `db.ts:93-102`.

**Recommendation.**
- Set the nonce to a hash of a server challenge plus device ID and verify it.
- Bound `iat`.
- Drop `email`; add unlink.

**Effort.** S to M.

### F-26 (Low): Clipboard auto-push

**Description.** The Mac client sends its general pasteboard string (up to 256 KB) to the host every time the remote window becomes key. There is no setting, no change-count check and no concealed-type filter. The host overwrites its pasteboard with no cap and no indication.

**Attack scenario.** A password copied for a local app lands on a shared, compromised or look-alike (F-06) host.

**Evidence.** `RemoteInputView.swift:39-46,138-141`; `InputInjector.swift:54,195-200`.

**Recommendation.**
- Send on explicit paste, or make it a visible per-host setting.
- Skip `org.nspasteboard.ConcealedType` and transient items.
- Cap the size on the host.

**Effort.** S.

### F-27 (Low): Controlling client can drive Farhand's own security UI

**Description.** Injected events are posted at the HID tap, untagged, and reach Farhand's menu and pairing window. Pair New Device, Copy link, Approve, Revoke and Pause need no local authentication. A connected client can pair a second device that survives revocation of the first.

Verifiers lowered this from medium because a paired client already has full user-level control and could edit the trust file directly. It still matters because revocation should not be defeatable through the app's own UI.

**Evidence.** `InputInjector.swift:14,44-57`; `PairingView.swift:56-59,75-78`; `MenuContent.swift:25,34,43`.

**Recommendation.**
- Gate Approve and trust-list changes behind LocalAuthentication.
- Tag and drop synthetic events in Farhand's windows, or disable pairing during a live session.
- Post a persistent notification on every device add.

**Effort.** S to M.

### F-28 (Low): No timeout for the connecting phase

**Description.** After the answer is sent, nothing bounds the wait for ICE and DTLS. The 30 s fail timer arms only on failed or disconnected, and the liveness check needs a first heartbeat. Capture keeps running with no overlay. An ICE-restart offer cancels the fail timer with no guaranteed re-arm.

**Evidence.** `HostService.swift:344-346,366-398,449,487-506`.

**Recommendation.**
- Arm a 10–15 s connect deadline when the answer is sent.
- Re-arm the fail timer after ICE restart.

**Effort.** S.

### F-29 (Low): Data-channel and setup hardening

**Description.** All items need a paired client.
- The host sets itself as delegate for any data channel before checking the label, and a second `fh-r` channel replaces the sending reference.
- `TextInput` is unbounded: two CGEvents per 20 UTF-16 units, under the injector lock on the session queue.
- Pending candidate queues are unbounded.
- `max_bitrate_kbps` has no upper clamp.
- A superseded setup task calls `media.stopVideo()` and can stop the newer offer's stream.
- Offers are not rate-limited.

**Evidence.** `PeerSession.swift:223-233,360-367,398-401`; `InputInjector.swift:179-193`; `HostService.swift:331-333,364,390`; `Quality.swift:31-32`.

**Recommendation.**
- Accept only the two expected labels, first channel only.
- Cap text, clipboard and candidate counts.
- Clamp bitrate.
- Tie `stopVideo` to a generation token.
- Rate-limit offers per peer.

**Effort.** S to M.

### F-30 (Low): Identity load masks keychain errors; planted key file adopted

**Description.** `try? keychain.load()` turns any error into "absent" and falls through to the file (re-read). A 64-byte file planted while the keychain has no item is adopted as the device identity in every build. `save()` does `try? delete()` before `SecItemAdd`, and falls back to the file on `errSecInteractionNotAllowed`. `FileKeyStore` writes and then chmods, leaving a brief window.

The transient-failure trigger is speculative, hence plausible. The planted-file path is confirmed, but needs same-user malware before first launch.

**Evidence.** `KeyStore.swift:49-56,78-86,103-116`; `DeviceIdentity.swift:44-53`.

**Recommendation.**
- Distinguish `errSecItemNotFound` from other errors.
- Never generate or adopt an identity on an error.
- Do not delete before a successful add.
- Create the file with 0600 from the start, in DEBUG only.

**Effort.** S.

### F-31 (Low): iOS has no local auth before control and no privacy cover

**Description.** The key is `AfterFirstUnlockThisDeviceOnly` with no access control. Tapping a host card starts a session. On background only a snapshot is saved, so the app-switcher image shows the remote screen.

**Evidence.** `KeyStore.swift:53`; `HomeView.swift:19,59-61`; `SessionView.swift:46-60`.

**Recommendation.**
- Offer an optional Face ID or passcode gate (`SecAccessControl` user presence, or `LAContext`).
- Add a privacy cover on inactive.
- End the session after a short time in the background.

**Effort.** S.

### F-32 (Low): Third-party keyboards permitted

**Description.** The `UIKeyInput` surface sets no `isSecureTextEntry`, and the app has no `shouldAllowExtensionPointIdentifier` override. Passwords typed to the Mac pass through any installed full-access keyboard.

**Evidence.** `TouchSurface.swift:70-80`; `FarhandApp.swift:19-38`.

**Recommendation.** Disallow keyboard extensions; add a "secure typing" toggle.

**Effort.** S.

### F-33 (Low): Client API-base allowlist is loose

**Description.** The release check is scheme `https` and host `farhand.pmnotes.ai` only. Port and path pass, and URLs are built by string concatenation. The raw invite value is persisted and re-evaluated. Debug builds accept any server.

**Evidence.** `ClientDirectory.swift:50-57`; `ClientPairing.swift:124-126`; `APIClient.swift:180`.

**Recommendation.** In release, ignore `u=` entirely and store the default. In Debug, restrict to loopback and private addresses.

**Effort.** S.

### F-34 (Low): Client local hygiene and revocation UX

**Description.**
- `trusted-hosts.json` has no integrity protection and no ID/key check on load. On an unsandboxed Mac, malware can swap the key behind a host entry and capture session keystrokes with no TCC grant.
- `metrics.jsonl` keeps host names, times and network types indefinitely, up to 512 KB.
- A host's free-form reject text is shown verbatim.
- Revoked hosts stay listed with their snapshot. The code comment says "drop hosts that revoked us", but `merge()` only marks them offline.

**Evidence.** `TrustStore.swift:45-52,82-86`; `SessionMetricsLog.swift:9-14,31-46`; `ClientSession.swift:330,378-379`; `ClientDirectory.swift:66-94`.

**Recommendation.**
- Reuse the F-01 fix for the client store.
- Drop host names from metrics and make the log opt-in.
- Map reject reasons to fixed strings.
- On revoked, mark the entry and delete its snapshot.

**Effort.** S.

### F-35 (Low): Request bodies buffered before the size check

**Description.** `readJson` rejects early only when `Content-Length` is present. Otherwise it buffers the whole body, then compares UTF-16 length. This is reachable unauthenticated on `/auth/token`.

**Evidence.** `worker/src/http.ts:35-45`; `index.ts:47`.

**Recommendation.** Stream with a byte cap, or require `Content-Length`.

**Effort.** S.

**Status (2026-11-28).** Fixed. `readJson` reads bytes (`arrayBuffer`) and checks `byteLength`, and anything but a JSON object is a 400. Found again by the security pass in `docs/progress.md`; covered by `worker/test/hardening.test.ts`.

### F-36 (Low): Public pages lack security headers; update bucket not in committed config

**Description.** `/pair` has no CSP, `frame-ancestors`, nosniff or referrer policy. AASA, `/pair`, `/appcast.xml` and `/downloads` ignore the HTTP method. Downloads have no nosniff. `wrangler.jsonc` declares no `UPDATES` R2 binding while `SUFeedURL` points at this Worker. Either updates are not deliverable, or the config lives outside the repo.

**Evidence.** `worker/src/index.ts:38-40,161-183`; `wrangler.jsonc:10-27`; `apple/Apps/Mac/Info.plist:35-38`.

**Recommendation.** Add the headers, restrict methods to GET and HEAD, and declare the binding in the repo.

**Effort.** S.

### F-37 (Low): No data deletion path

**Description.** There are no routes to delete a device, unlink an Apple account or delete a user. Revoked pairings are soft-deleted forever. Names, last-seen, `apple_sub` and `email` are kept indefinitely. Apps offering Sign in with Apple are expected to offer account deletion.

**Evidence.** `worker/migrations/0001_init.sql:2-31`; `db.ts:17-29,61-67,93-102`.

**Recommendation.** Add `DELETE /me` and `DELETE /account`, a purge of revoked rows, and a scheduled expiry.

**Effort.** M.

### F-38 (Low): Release script verification gaps

**Description.**
- `sign_update` is the first match of a glob across all Xcode DerivedData on the machine.
- `[ -n … ] && sign || echo` swallows a signing failure, and the script still prints "Release ready" and exits 0 (re-read, `release-mac.sh:43-45`).
- After export, nothing reads back the version, `SUPublicEDKey` or entitlements, or records the resolved dependencies and ZIP hash.

This is the common reason F-02, F-04, F-13 and F-14 can ship unnoticed.

**Evidence.** `scripts/release-mac.sh:32-45`.

**Recommendation.**
- Use a deterministic `sign_update` path with a code-signature check.
- Use `if/else` with failure.
- Add a post-export verification block: PlistBuddy, `codesign -d --entitlements -`, `sign_update --verify`, and hashes.

**Effort.** S.

### F-39 (Low): Appcast unsigned; Sparkle public key not committed

**Description.** The feed's authenticity rests on HTTPS to the Worker. `SURequireSignedFeed` is not set, and `SPARKLE_PUBLIC_KEY` comes only from the release environment (default empty). Feed control gives withholding, metadata changes and, with F-13, rollback. It does not allow forged binaries.

**Evidence.** `Updater.swift:10-20`; `apple/project.yml:57-59,68`; `worker/src/index.ts:174-183`; `docs/setup.md:128-136`.

**Recommendation.** Commit the public key, enable signed feeds, use `generate_appcast`, and keep an offline key backup with a rotation plan.

**Effort.** S.

### F-40 (Low): Worker deploy ordering and hygiene

**Description.** Remote migrations run before tests. Deploy runs before secrets exist (this fails closed). There is no `npm ci`, so a clean tree fetches from the registry. `codegen.sh` uses `npm install`. Secrets appear in shell history, and the `notarytool --password` is in the argument list. There is no `TOKEN_SECRET` rotation procedure.

**Evidence.** `scripts/deploy-worker.sh:10,26-46`; `scripts/codegen.sh:9`; `docs/setup.md:56,110`.

**Recommendation.** Order as `npm ci`, tests, secrets, migrations, deploy. Prompt for secrets. Document rotation.

**Effort.** S.

### Info-level findings (F-41 to F-47)

- **F-41 Crypto hardening.** The replay cache is pruned only above 4096 entries, with an O(n) filter per insert. There is no explicit small-order or all-zero key validation. Device IDs are 128 bits. The X25519 agreement is static-static. (`ProtocolCrypto.swift:23-39,117-125,206-219`; `worker/src/crypto.ts:57-65`.)
- **F-42 Token issuance** does not compare the presented key with the stored key for the device ID. Exploiting it needs a 2^128 second preimage. (`auth.ts:57-67`; `db.ts:21-28`.)
- **F-43 Relay target lookup** uses an unvalidated tag string. `role:1` resolves to a host socket, and stale sockets can be picked. Role checks still hold, so this is a reliability bug. (`room.ts:96,145-169`.)
- **F-44 Signed ICE candidates** are not content-filtered, so a paired client can direct STUN and TCP checks at LAN addresses. (`PeerSession.swift:223-233`.)
- **F-45 No permission tiers.** Pairing equals full interactive user access. This is by design, but should be documented and ideally made tiered. (`HostService.swift:411-418`.)
- **F-46 Server-held peer names** are unauthenticated and attacker-chosen. The pairing dialog correctly uses the MAC-verified name instead. (`auth.ts:58`; `room.ts:116,268-276`.)
- **F-47 No version control or CI.** Releases are built from an unreviewed working tree, and all signing roots sit on one daily-driver machine. (Repository root has no `.git`.)

### Notable corrections and partial refutations

No finding was refuted outright. Verifiers corrected these claims:

- **"Guest flooding drowns the genuine pairing request."** Overstated. The host checks the invite MAC before taking the pairing slot (`HostService.swift:223-240`).
- **"Hosts cannot receive security fixes" (F-13).** Overstated. Updates install, but loop and lack rollback protection.
- **"Updater fails open."** Mostly fail-safe. The release script requires `SPARKLE_PUBLIC_KEY`, and an unsigned archive is rejected by Sparkle.
- **Planted `sign_update` (F-38).** A weak attack, because the project-local path is searched first. The real defect is the swallowed failure.
- **`InputInjector.swift:81`** is not reachable with a negative value; line 99 traps first.
- **"Silent identity regeneration on any keychain error" (F-30).** Narrower than claimed. Unlisted errors throw and hit `fatalError`.
- **"World-readable `trusted-clients.json`."** The mode is 0644, but `~/Library` is normally 0700. Exposure is to same-user processes.
- **Userinfo trick on the API-base allowlist (F-33)** does not work; `URL.host` resolves to the attacker host and fails the check.
- **x25519 overwrite at `/auth/token`** has no security effect today, because peers never take X25519 keys from the server.

---

## 6. Cross-cutting recommendations and roadmap

### Architectural themes

1. **Make the ceremony enforcing.** Type or pick the SAS, bind the full transcript into signed results (protocol v2), require client-side consent, and add LocalAuthentication on the host for trust changes. This cuts the path from Worker compromise to host compromise.
2. **Anchor host trust state in the keychain.** One protected store for the device key, trusted peers, pause flag and server origin. Fail closed and visibly. No file fallbacks and no environment or defaults overrides in release.
3. **Treat a session as a cancellable object from offer to teardown.** One generation token; every stop path clears pending state; trust and pause are re-checked at each async boundary; the hotkey is a lockout; a connect deadline applies.
4. **One validation layer for peer input.** Ranges, sizes, enums and labels are checked before anything reaches libwebrtc or CGEvent.
5. **Reduce what the Worker can learn or do.** Encrypt the signaling body, pin TURN hosts, take the invite secret out of any Worker-rendered page, and gate guests with a window token.
6. **Abuse and cost controls at the edge.** Rate limits, TURN gating, guest caps, cleanup jobs and billing alerts.
7. **A release pipeline that proves what it ships.** Version control, pinned dependencies, post-export assertions, signed feed and monotonic versions.
8. **User-visible accountability.** Session history, notifications on connect and on trust change, and correct indicator timing and placement.

### Prioritized roadmap

**Before public beta (blockers)**

| Item | Findings | Effort |
|---|---|---|
| Enforcing SAS, non-default Approve, abort on a second request, name sanitizing | F-03 | M |
| Associated Domains entitlement with real team ID; CSP and no script on `/pair`; drop or neuter the `farhand://` hand-off; concealed pasteboard | F-04 | S–M |
| Client-side consent for link-initiated pairing; URL validation | F-06 | S |
| Verify the keychain on a notarized build; add the entitlement and profile; remove the release file fallback | F-02, F-30 | M |
| Authenticate the trust store; remove the release API-base override; protect the pause flag | F-01 | M |
| Fix `endSessionLocked`; re-check trust and pause before answering; add a connect deadline | F-05, F-28 | S |
| Hotkey as lockout; check registration | F-11 | S |
| Input validation for scroll, button, m-line index, text size | F-15, F-29 (part) | S |
| Gate `/ice` on pairing, shorten the TTL; rate-limit auth, API and rooms; cap guests | F-07, F-08, F-09 | M |
| Fix bundle versions; pin dependencies; add release-script assertions; fail on signing error; bind R2 in config | F-13, F-14, F-38, F-36 | S |
| Blur or protect snapshots; delete on revoke | F-12 | S |
| Put the project under git | F-47 | S |

**Before 1.0**

- Session history and notifications; indicator from `.connecting` on the captured display; optional per-connection consent (F-10).
- Protocol v2: transcript-bound pairing, origin-bound auth, per-direction domains, offer-bound answers, no wildcard session, no signed replies to unknown senders, boot-time replay floor (F-16, F-17, F-18, F-19).
- Pairing state machine rework; server and local reconciliation; revoke retry (F-21, F-22).
- Client-signed pairing proof and a client unpair route (F-23); room message-time enforcement and window token (F-24).
- LocalAuthentication for trust changes; synthetic-input filtering on Farhand's own UI (F-27).
- Clipboard as an opt-in setting with concealed-type filtering (F-26).
- Account and device deletion; Apple nonce (F-25, F-37).
- Signed appcast, committed public key, deploy script ordering, CI running tests (F-39, F-40, F-47).
- iOS: optional biometric gate, privacy cover, keyboard-extension block (F-31, F-32).
- Client hygiene: API-base handling, metrics, reject strings (F-33, F-34); body streaming limit (F-35).

**Later**

- End-to-end encrypted signaling with ephemeral keys; TURN host pinning; host relay-only preference (F-20).
- Per-device permission tiers such as view-only (F-45).
- Self-built or mirrored WebRTC; a dedicated signing environment (F-14, F-47).
- 256-bit device IDs, explicit key validation, bounded replay cache (F-41, F-42).
- Candidate filtering in relay mode (F-44); tag lookup cleanup (F-43); name normalization (F-46).

---

## 7. Residual risks, assumptions and what was not reviewed

**Residual risks that remain after the roadmap**

- **A paired device is equivalent to sitting at the keyboard.** A stolen unlocked phone or a compromised paired Mac is full user-level compromise of the host until revoked. Tiers and local authentication reduce this but do not remove it.
- **The Worker and Cloudflare remain trusted for availability.** They also see presence and pairing-graph metadata, and, until signaling is encrypted, IP addresses and SDP.
- **Same-user malware on the host.** Even with a keychain-anchored trust store, an unsandboxed app's process and UI can be attacked in other ways. The goal is to stop Farhand being the easiest TCC bypass, not to defeat local malware.
- **libwebrtc parses hostile input inside a process holding Accessibility and Screen Recording.** Timely WebRTC updates depend on the update channel working.
- **The developer machine is a single point of compromise** for Developer ID, notarization, the Sparkle key and Cloudflare credentials.

**Assumptions**

- CryptoKit and WebCrypto behave correctly on edge-case keys (small-order points, non-canonical encodings). This was not tested.
- TLS to `farhand.pmnotes.ai` is intact; there is no certificate pinning beyond the system trust store.
- Cloudflare Durable Object behaviour after a server-initiated close (F-24) was reasoned about, not tested.
- No WAF or rate-limit rules, R2 bindings or secrets exist beyond what the repo shows. Dashboard configuration was not visible.

**Not reviewed or not verified**

- Nothing was executed: no builds, no test suites (`worker/test`, Swift tests), no dynamic testing, no fuzzing, no production endpoints.
- No notarized Developer ID build was available. F-02 (keychain fallback) and the absence of universal links in a *signed* build are inferred from checked-in entitlements, the release script and a development-signed build. Both should be confirmed on a release artifact first; this is the highest-value check.
- libwebrtc internals, Sparkle internals (beyond specific lines cited by verifiers), ScreenCaptureKit behaviour, and the generated protobuf code beyond the enum raw-value type.
- Whether Workers Logs captures `Sec-WebSocket-Protocol`; whether Sparkle's release-notes web view is exploitable.
- App Store and TestFlight distribution of the iOS app; privacy manifest and App Review compliance.
- UI flows were reviewed in source only; accessibility and localization paths were not examined.

**Points I re-read directly while consolidating** (all matched the verified reviews)

- Both entitlements files are empty dicts.
- `HostService.swift:275` early return; `:319` signed reject with empty session; `:331` versus `:335` peer check asymmetry; `:362-398` setup task re-checking only `sessionID`.
- `InputInjector.swift:99,115` unchecked conversions; `PeerSession.swift:226` `Int32(c.sdpMlineIndex)`.
- `FarhandMacApp.swift:25-29` unguarded API-base override.
- `KeyStore.swift:32-34,103-116` data-protection keychain flag, `try?` load and file fallback.
- `TrustStore.swift:45-52` unauthenticated load.
- `apple/Apps/Mac/Info.plist:19-22` literal versions.
- `scripts/release-mac.sh:43-45` glob and swallowed failure.
- `worker/src/index.ts:109-114` `/ice` gating and `:161-172` landing-page script and headers.
- `apple/Apps/iOS/Sources/FarhandApp.swift:30-33` `onOpenURL`.
- `PairingView.swift:56-59,64-78` pasteboard copy and default-action Approve.
- `wrangler.jsonc` has no R2 binding.
