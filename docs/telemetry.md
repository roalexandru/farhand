# Telemetry plan

Status: **built (2026-11-27)**: Worker endpoints, D1 tables, security log, blocking, `/admin` dashboard and alerts; both apps send events and MetricKit diagnostics (Mac and iOS). Dashboard and alerts need the 🔑 steps in `docs/setup.md` §1c. Defaults chosen by the user: usage data on, turning it off asks for confirmation; security log always on. It runs on what we already have: the Worker, D1, the hourly cron, Analytics Engine, Cloudflare Access and Apple MetricKit. No third-party analytics SDK. At the expected scale it should cost nothing (see Costs).

## What it should answer

| Area | Questions |
|---|---|
| Users | How many hosts (Macs) and clients (iPhones, Macs) are active each day, week and month? How many new ones? |
| Cohorts | Of the devices first seen in week W, how many are still active on day 1, 7 and 30? Split by platform, version, country and download source. |
| Funnel | Website DMG download → first launch → permissions granted → pairing window opened → paired → first session → session on a second day. Where do people drop out? |
| Patterns | Sessions per device per day, session length, local hour of day, screen vs terminal sessions, iPhone→Mac vs Mac→Mac, input mode, Macs per client. |
| Region | Country, region and network (ASN, e.g. carrier vs home ISP) of active devices and sessions. |
| Quality | First-frame time, direct vs relayed, round-trip time, fps, Wi-Fi↔cellular recovery time, ICE failures and their reasons. By version, country and network type. |
| Stability | Crashes and hangs (MetricKit) by version; update adoption per version. |
| Abuse | Brute-force pairing, token or auth failures, one IP or network registering many devices, revoked devices retrying, TURN bandwidth hogs. |
| Cost | TURN gigabytes per day and per device, Worker requests, R2 downloads, compared with the free allowances. |

## Principles

1. **Measure on the server first.** Every app already authenticates to the Worker and signals through it. That traffic alone gives active users, cohorts, region, pairing, session starts, relay use and abuse signals, with no app change, and an app can't fake it. The apps only send what the server can't see: quality numbers, the funnel steps before pairing, crashes.
2. **Two kinds of data, kept apart:**
   - **Product analytics:** pseudonymous, aggregated, and the user can switch it off.
   - **Security log:** IP addresses and auth events, used only for abuse and security, kept 30 days, always on, and never mixed into product dashboards.
   - **Anonymous totals** (`daily_counters`) are a third thing: no device ID, no IP, kept 400 days, and **not covered by the switch**. Turning usage data off stops everything per device (Analytics Engine points, `device_days`, the device's own client events and crash reports), but the server still counts, without any ID: downloads (file, `src`, country), update checks (version, country), sign-ins, registrations, pairing windows and results, session starts and ends (kind, platform), ICE requests, revokes, and the opt-out itself. The privacy page says so in its "Anonymous totals (always on)" section; keep the two in step.
3. **Never collect content:** no screen pixels, keystrokes, clipboard, terminal input or output, window titles or file names. Every event uses an allowlist schema, so a new field needs a code change and review.

## Identity

- **Device:** the existing device ID (hex of the hashed Ed25519 key). It's stable per install, which cohorts need. Product analytics use `aid = HMAC(TELEMETRY_SALT, device_id)` (first 16 bytes, hex), so dashboards never show the real ID. Rotating `TELEMETRY_SALT` breaks the link to past data if that's ever needed.
- **Person:** most people have one Mac and one iPhone. A *household* is the group of devices connected by pairings, computed in D1, so "active users" can count households, not just devices. When Sign in with Apple links devices, `user_id` gives the same thing more precisely.
- **Download source:** the website button links to `/downloads/latest.dmg?src=site`. The Worker counts DMG downloads by `src` and country. iPhone installs come from App Store Connect analytics, which Apple provides free.

## Region and IP

- **Region doesn't need the IP.** Cloudflare attaches `request.cf` to every request: `country`, `region`, `city`, `timezone`, `asn`, `asOrganization`, `colo`. Product analytics store country, region, ASN and AS organization. They don't store city: with small numbers, city plus timestamps can identify a person.
- **The full IP is stored only in the security log** (see Storage). That covers what you described for spotting malicious use:
  - many devices registered from one IP or network
  - many failed SAS (pairing code) attempts from one IP
  - auth failures and rate-limit hits
  - revoked devices retrying
  - ICE requests far beyond the number of sessions
  - Sign in with Apple link and unlink events

  It feeds automatic blocks (the existing `rate_limits`, plus a `blocked_networks` table for an IP range or ASN) and manual investigation.
- **Automatic blocks count only what the caller alone can cause and an honest app doesn't:** a forged signature or challenge at sign-in, a wrong pairing invite (`HOSTILE_OUTCOMES` in `worker/src/security.ts`). More than 30 of those in an hour block the network for 24 hours. A missing or expired token never counts, and neither does a pairing the *host* rejected, so nobody can get someone else's address blocked. IPv6 is counted and blocked by /64, like the rate limits. A network that also signed a device in during the last two hours (`auth_ok_networks`: the address or /64 and a timestamp, nothing else, purged hourly) is shared with real users, so it is logged as skipped instead of blocked.
- In product analytics the IP appears only truncated (IPv4 /24, IPv6 /48), and only if you want a "networks" view. By default it's left out.

## What gets collected

### Server-side (Worker, no app change)

| Event | Fields (besides `ts`, `aid`, platform, app version, OS, `cf` region) |
|---|---|
| `auth` | ok / failure reason |
| `device_registered` | new device first seen |
| `pair_window_opened` / `pair_completed` / `pair_failed` | failure reason (bad SAS, expired, rate-limited), time to pair |
| `session_signal` | the host room relayed an offer, which counts a session start. Role, peer platform |
| `session_end` | from the signed end message, if present: duration, reason |
| `ice_request` | whether TURN credentials were issued |
| `revoke` | revoked device kicked or retried |
| `download` | DMG or ZIP, version, `src`, country (from `/downloads/*`) |
| `update_check` | appcast fetched: current version, from the User-Agent Sparkle sends. Shows version adoption. Anyone can send this request, so only versions in the published `releases.json` are counted by name; the rest are `other` (`unknown` without a Farhand User-Agent) |

### Client-side (new batched endpoint)

| Event | Fields |
|---|---|
| `app_launch` | cold start, first launch (yes/no), install age in days |
| `onboarding` | step (permissions shown, Screen Recording granted, Accessibility granted, relaunch done, pairing code shown), seconds since first launch |
| `session_quality` | the same numbers as `metrics.jsonl` today: first frame ms, path (direct/relayed), local and remote candidate types, RTT p50/p95, fps p50, resolution, codec, decode ms, bytes in/out, relayed bytes, duration, end reason, network type (Wi-Fi / cellular / wired) |
| | `route` (appended): `lan`, `ipv6`, `router`, `internet`, `relay` or `unknown`. Clients classify the selected candidate pair; only the host knows a pair used its router mapping, so the dashboard takes `router` from host reports and the rest from clients (Worker counter `sq_route`, keyed route, network, role) |
| `session_video` | screen sessions, sent with `session_quality` by both ends (from 0.1.19; its own event because `session_quality` has used up Analytics Engine's 20 blobs). `role`; the viewer's `resolution` choice (`native`, `fit`, `mode`); host `limitation` (`none`, `cpu`, `bandwidth`, `other`: the most frequent reason the encoder held back) and `limited_pct`; the viewer's screen `view_w_pt`/`view_h_pt`/`view_scale` and the Mac display's `display_w`/`display_h` (last values); `unused_view_pct` (median share of the view the whole picture leaves empty: black bars, which is what went wrong on the open iPhone Duo); `fps_p5`, `loss_pct`, `freezes`, `freeze_s`, `pli` (keyframe requests), `jitter_ms_p50`, `encode_ms_p50`, `resolution_changes`, `view_changes` (rotations, folds, window resizes). Worker counters `sv_sessions`, `h_unused_view_pct`, `h_loss_pct`, `sv_freezes`, `sv_freeze_s`, `sv_limited`; the dashboard's "Picture" card |
| `network_switch` | from/to network type, recovery ms, black frames (should be 0) |
| `feature` | input mode changed, keyboard opened, zoom used, terminal opened, Always Relay on, Ctrl↔⌘ swap, display switched, files sent, files received. Counts only (never names or sizes) |
| `error` | a fixed error code enum, never free text |
| `metrickit` | crash, hang, CPU and disk-write diagnostics: exception type, signal, top frames. Both apps (iOS crashes also reach Xcode Organizer) |

The apps queue events on disk, send at most once a minute plus on going to the background, and drop them after 7 days offline. The server books an event's daily totals on today or yesterday whatever its timestamp says, adds at most 100 per `feature` event, and files batches from builds that aren't users' under a separate **dev channel**: Debug builds (`app_version` "dev", `AppVersion.isDebugBuild`), test runs ("test"), published builds on the iOS Simulator ("sim"), an Android emulator ("emu") or a virtual Mac such as the test VM ("vm"), any version that was never published in `releases.json` (iPhone releases share the Mac's version numbers), and test devices (`devices.test_device`, sticky once set: any of those versions ever, a simulator or emulator name from apps before 0.1.20, or a first registration from Apple's networks AS714/AS6185, which is App Review; `isTestDevice`). The hourly job deletes a test device's activity rows (`purgeTestDeviceDays`). Dev-channel events go to the Analytics Engine dataset `farhand_events_dev` (same layout) and to daily counters named `dev:<metric>` with the version shown as `dev`; crash reports from them are only counted (`dev:diagnostic`), not stored. No product number reads either, so telemetry can be tried from a Debug build. A device can't rewrite past days or grow the table. The endpoint is `POST /api/v1/telemetry` (JSON, signed in with the device token, at most 50 events per batch and 64 KB per request, rate-limited per device). Events with an unknown name or field are rejected.

## Website

`site/assets/app.js` sends one `POST /api/v1/web/hit` beacon per page view (`{p, r}`) and one per click on an element with `data-track` (`{p, e}`). `worker/src/webstats.ts` adds to `daily_counters`: `web_view` (`page|referrer group|device class|country`) and `web_click` (`event|page|country`). Every key part comes from a closed set (known pages, referrer groups, `phone|tablet|desktop`, allowlisted events), so a caller can't create unbounded rows. Bots are dropped by User-Agent. No cookie, no storage, no IP, no per-visitor data; the script skips Do Not Track and Global Privacy Control. Shown in /admin under Website. Limits: crawlers and visitors without JavaScript aren't counted, and unique visitors aren't available by design. Change the privacy page when this changes.

## Storage

| Store | Holds | Retention |
|---|---|---|
| **Analytics Engine** dataset `farhand_events` | every event above, as `blobs` (event, platform, version, OS, country, region, ASN, path, reason…), `doubles` (ms, bytes, counts) and an `index` (`aid`). Queried with SQL | about 3 months (the platform's limit) |
| **D1** `devices` (new columns) | `first_seen`, `last_seen`, `first_version`, `last_version`, `platform`, `os`, `country`, `src`. This keeps cohorts beyond 3 months | while the device exists; deleted when the device is deleted |
| **D1** `device_days` | one row per active device per day (pseudonymous aid, platform, country, version): DAU/WAU/MAU, new devices, cohort retention | until the device is deleted |
| **D1** `daily_counters` | anonymous daily totals: sessions by kind/path/network, onboarding steps, features, errors, downloads, update checks, and log-bucket histograms for first frame, RTT, fps and recovery (approximate p50/p95 without Analytics Engine queries) | **400 days**, deleted by the cron (no IDs; always on, see Principles) |
| **D1** `security_events` (new table) | `ts`, IP, `asn`, country, event, device ID (if known), outcome | **30 days**, deleted by the cron |
| **D1** `blocked_networks` (new table) | IP or range or ASN, reason, until | manual |
| **D1** `auth_ok_networks` | IPv4 address or IPv6 /64 that signed a device in, and when. Only shields that network from automatic blocks | 2 hours, deleted by the cron |
| **D1** `users` | Apple's subject identifier per Sign in with Apple user. The email in the token is not stored | until the last device is unlinked (`DELETE /api/v1/auth/apple`) or the user is deleted (`DELETE /api/v1/account`) |

## Dashboard and alerts

- **A private admin page** in the Worker at `/admin`, protected by **Cloudflare Access** (free for up to 50 users; you sign in with your email). 🔑 You set up the Access application once.
- The page reads top to bottom as a story (`/admin/api/overview`, `worker/src/overview.ts`): a one-sentence summary of the week, then a verdict per area (on track / watch / needs attention / no data yet) judged against the MVP targets, then one section per question: who uses it, where new users get stuck, how they use it, connection quality, releases and stability, security. Builds that aren't users' are left out of every product number (`isUserBuild` in `worker/src/analytics.ts`): test runs (`app_version` "test", sent by `AppVersion.current` outside a Farhand app bundle), Debug builds ("dev"), simulators, emulators and virtual Macs ("sim", "emu", "vm"), App Review and versions never published in `releases.json`. Version counts take each device once, at the newest version it ran that week; "new devices" counts only users' devices. Their devices still register and work, the security log still records them, and their telemetry goes to the dev channel (above). It covers:
  - **Users:** DAU/WAU/MAU, new devices, a cohort retention grid (D1, D7, D30), funnel bars.
  - **Activity:** country map and table, sessions by local hour, version adoption.
  - **Quality:** first-frame and RTT percentiles, relayed share.
  - **Stability and cost:** crash list, TURN GB against the free allowance.
  - **Security:** the security log with filters by IP, ASN and device.
- **Alerts from the cron**, sent by email through Cloudflare Email Routing to your verified address (🔑 one-time setup):
  - crash rate of a new version above its predecessor
  - relayed share or first-frame p95 jumping
  - a spike in pairing failures from one network
  - TURN usage above 80 % of the free allowance (from bytes the apps report)
  - TURN credentials issued today far above the previous week (the server's own count; neither sees real relayed bytes, so set a billing alert on the Cloudflare account as well)
  - 5xx errors above 1 %

## Privacy and legal

You and most early users are in the EU, so GDPR applies. IP addresses and pseudonymous device IDs are personal data.
- **Security log:** legal basis is legitimate interest (security and fraud prevention). 30-day retention, and no opt-out.
- **Product analytics:** legitimate interest, with a clear **"Share anonymous usage data"** switch in both apps (Settings) and on the Mac's onboarding screen.
  - Default on is defensible for pseudonymous data with an easy opt-out.
  - Default off is the safest choice.
  - Your call. The plan assumes on, with the switch visible during onboarding.
- **A privacy page** on the website lists every event and field above, the retention periods and the processor (Cloudflare). App Store Connect's privacy label must match it: "Identifiers" and "Usage Data" and "Diagnostics", linked to the device, not used for tracking. No App Tracking Transparency prompt is needed, because nothing is shared with other companies.
- **Privacy manifests:** `apple/Apps/iOS/Privacy/PrivacyInfo.xcprivacy` and `apple/Apps/Mac/Privacy/PrivacyInfo.xcprivacy` (identical) declare no tracking; collected Device ID (app functionality, analytics), Product Interaction, Performance Data, Crash Data, Other Diagnostic Data (analytics), Coarse Location (country and region from `request.cf`; app functionality for the security log, analytics) and Other User Content (the device name the owner sets, stored in `devices.name`; app functionality), all linked to the device; and the required-reason APIs: UserDefaults `CA92.1`, file timestamps `C617.1` (own files, plus SwiftTerm's `stat` on temporary files), disk space `E174.1` (free space before receiving a file), system boot time `35F9.1` (`CACurrentMediaTime`, event timestamps). WebRTC and swift-protobuf ship their own manifests; SwiftTerm and Sparkle don't. Update the manifests, this paragraph and the App Store label together when you add an event field, a new kind of data or one of those APIs.
- **Deletion:** `DELETE /api/v1/device` removes the device's `devices` row, pairings, Apple link, activity days and crash reports. Its security events stay for their 30 days with the device ID cleared (deleting them would let a device erase its own failed-pairing count by deleting and re-registering). The hourly cron also removes devices not seen for 400 days, or 30 days if they never paired. Analytics Engine rows age out within 3 months, and aggregates contain no IDs.
- **Logs:** Worker observability logs must not print IPs or tokens beyond what Cloudflare records by default.

## Costs (free tiers; check the current limits before launch)

| Item | Free allowance (Workers Free plan) | Expected use |
|---|---|---|
| Analytics Engine | about 100k events written and 10k queries a day | about 30 events per active device per day, so roughly 3,000 daily active devices before it matters |
| D1 | 5 GB storage; millions of row reads a day | rollups and a 30-day security log are small |
| Workers requests | 100k a day | telemetry batches add about 1 request per active device per hour |
| Cloudflare Access | 50 users | 1 |
| TURN (Cloudflare Realtime) | 1 TB a month free, then paid per GB | **the one real cost to watch**, which is why TURN GB is on the dashboard and has an alert |

The paid Workers plan ($5/month) raises every limit by about 100×, if usage outgrows the free tier.

## What else you need (beyond counts, cohorts, region and IP)

1. **The funnel**, especially the permissions step. It's the hardest part of setup (macOS 27 needs a password and a relaunch), so the steps where people give up are the most useful number for growth.
2. **Session quality by network type and country.** It tells you whether "works over 5G" holds outside Romania, and catches regressions per version.
3. **TURN cost per device**, so a heavy relayed user can't run up a bill unnoticed.
4. **Version adoption and update success:** did Sparkle actually move people to the new build?
5. **Crash-free sessions per version**, a release gate: hold back a rollout if it's worse than the previous version.
6. **Abuse signals with automatic action** (block a range or ASN), not just a log.
7. **A privacy page and an in-app switch** before any public launch. They're legally needed and fit the product's privacy positioning.

## Build order

1. Worker: server-side events into Analytics Engine; the new `devices` columns; `security_events` with 30-day purge; `daily_stats` rollup in the existing cron. Tests in vitest.
2. Apps: a shared `TelemetryClient` in FarhandCore (on-disk queue, batching, allowlisted events, the switch); send `session_quality` from the existing metrics log, plus the onboarding funnel steps.
3. Mac: MetricKit forwarding.
4. `/admin` dashboard behind Cloudflare Access; email alerts.
5. Privacy page on the site; App Store privacy label; turn off the Cloudflare Web Analytics beacon that the zone injects (the site's CSP already blocks it, so it collects nothing).
