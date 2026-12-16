// Product analytics plumbing (docs/telemetry.md): the pseudonymous id, request metadata,
// Analytics Engine data points, daily counters and device_days. Everything here is
// best-effort: a failure is logged and never breaks the request that triggered it.
//
// Devices that opted out (devices.telemetry_opt_out = 1) get no Analytics Engine points and
// no device_days rows. Anonymous daily_counters (no ids) are still bumped for them.
// Devices that aren't users' builds get neither: test runs (app_version "test"), Debug
// builds ("dev") and any version that was never published (isUserBuild). Their telemetry
// goes to the dev channel instead: dataset farhand_events_dev and "dev:" counters.
import type { Env } from "./env";
import { hex, utf8 } from "./crypto";
import { Platform } from "./gen/farhand/v1/common_pb";

// ---------------------------------------------------------------------------
// Analytics Engine layout (dataset farhand_events). KEEP STABLE: dashboards and saved
// SQL depend on positions. Only append new event-specific fields at the end.
//
//   index1   = aid (hex, 32 chars), "" when the device is unknown (e.g. a failed auth)
//   blob1    = event name
//   blob2    = platform        (mac | ios | ipados | windows | web | unknown)
//   blob3    = app version
//   blob4    = OS version
//   blob5    = country         (request.cf.country)
//   blob6    = region          (request.cf.region)
//   blob7    = ASN             (decimal string)
//   blob8    = AS organization (truncated to 64 chars)
//   blob9    = colo
//   blob10.. = event-specific strings
//   doubles  = event-specific numbers
//
// Server-side events (blob10.. / double1..):
//   auth                 blob10 outcome ("ok" or the error code), blob11 kind ("token" | "bearer" | "apple")
//   device_registered    (none)
//   pair_window_opened   double1 ttl_s
//   pair_completed       double1 seconds since the window opened (-1 unknown)
//   pair_failed          blob10 reason (rejected | bad_window | rate_limited | expired), double1 seconds since window opened (-1 unknown)
//   session_start        blob10 role of the sender, blob11 peer platform, blob12 kind (screen | terminal), blob13 force_relay ("1" | "0")
//   session_end          blob10 reason (EndReason name, lowercase), blob11 sender role, double1 duration_s (-1 unknown)
//   ice_request          blob10 "turn" | "stun", blob11 force_relay ("1" | "0")
//   revoke               blob10 "revoked" (host revoked a client; index = client) | "retry" (revoked device tried to connect)
//
// Client events (POST /api/v1/telemetry), event name = blob1:
//   blob10.. = the event's string props in the order listed in protocol/telemetry/events.json ("" when absent)
//   double1  = app build, double2 = install_age_days (-1 when absent),
//   double3.. = the event's number props in events.json order (-1 when absent)
// In AE SQL, blobN / doubleN are 1-based as above. clientColumns() computes the names.
// ---------------------------------------------------------------------------

export const BASE_BLOBS = 9;

/** Request metadata from Cloudflare. City is deliberately not kept (docs/telemetry.md). */
export interface ReqMeta {
  /** Full client IP: only ever stored in the security log. */
  ip: string;
  country: string;
  region: string;
  asn: number | null;
  asOrg: string;
  colo: string;
  timezone: string;
}

export function requestMeta(req: Request): ReqMeta {
  const cf = (req as Request & { cf?: Partial<IncomingRequestCfProperties> }).cf ?? {};
  const s = (v: unknown, max = 64) => (typeof v === "string" ? v.slice(0, max) : "");
  return {
    ip: (req.headers.get("CF-Connecting-IP") ?? "").trim().slice(0, 64),
    country: s(cf.country, 8),
    region: s(cf.region),
    asn: typeof cf.asn === "number" ? cf.asn : null,
    asOrg: s(cf.asOrganization),
    colo: s(cf.colo, 8),
    timezone: s(cf.timezone),
  };
}

/** Request metadata without the IP, as handed to the room (product analytics only). */
export type GeoMeta = Omit<ReqMeta, "ip" | "timezone">;
export function geoOf(m: ReqMeta): GeoMeta {
  return { country: m.country, region: m.region, asn: m.asn, asOrg: m.asOrg, colo: m.colo };
}

/** Server-known per-device context for product events. */
export interface ProductCtx {
  aid: string;
  /** No identified product analytics: the device opted out, or it's a test run (see `test`). */
  optOut: boolean;
  /** Not a user's build (a test run, a Debug build, a version never published; see
   * isUserBuild): left out of every product number. */
  test?: boolean;
  platform: string;
  version: string;
  os: string;
}

export function platformName(p: string | Platform | number | undefined): string {
  switch (p) {
    case "PLATFORM_MACOS": case Platform.MACOS: return "mac";
    case "PLATFORM_IOS": case Platform.IOS: return "ios";
    case "PLATFORM_WINDOWS": case Platform.WINDOWS: return "windows";
    case "PLATFORM_WEB": case Platform.WEB: return "web";
    case "PLATFORM_ANDROID": case Platform.ANDROID: return "android";
    default: return "unknown";
  }
}

export function utcDay(ms: number): string {
  return new Date(ms).toISOString().slice(0, 10);
}

// ---- aid ----
const aidCache = new Map<string, string>();
let aidKey: { salt: string; key: Promise<CryptoKey> } | null = null;

/** hex(HMAC-SHA256(TELEMETRY_SALT, device_id)[0..16]), or null when no salt is configured. */
export async function aidFor(env: Env, deviceId: string): Promise<string | null> {
  const salt = env.TELEMETRY_SALT;
  if (!salt) return null;
  const cacheKey = `${salt.length}:${deviceId}`;
  const hit = aidCache.get(cacheKey);
  if (hit) return hit;
  if (!aidKey || aidKey.salt !== salt) {
    aidKey = { salt, key: crypto.subtle.importKey("raw", utf8(salt), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]) };
  }
  const mac = await crypto.subtle.sign("HMAC", await aidKey.key, utf8(deviceId));
  const aid = hex(new Uint8Array(mac).subarray(0, 16));
  if (aidCache.size > 20_000) aidCache.clear();
  aidCache.set(cacheKey, aid);
  return aid;
}

// ---- product context (cached per isolate) ----
const CTX_TTL_MS = 60_000;
const ctxCache = new Map<string, { at: number; ctx: ProductCtx | null }>();

interface CtxRow { platform: string; app_version: string; os: string; telemetry_opt_out: number; test_device: number }

/** The device's analytics context, or null if unknown device / no salt. Cached ~60 s per isolate. */
export async function productCtx(env: Env, deviceId: string, now = Date.now()): Promise<ProductCtx | null> {
  const hit = ctxCache.get(deviceId);
  if (hit && now - hit.at < CTX_TTL_MS) return hit.ctx;
  const aid = await aidFor(env, deviceId);
  let ctx: ProductCtx | null = null;
  if (aid) {
    const row = await env.DB.prepare(`SELECT platform, app_version, os, telemetry_opt_out, test_device FROM devices WHERE id = ?1`)
      .bind(deviceId).first<CtxRow>();
    if (row) {
      const test = !!row.test_device || !(await isUserBuild(env, row.app_version, now));
      ctx = { aid, optOut: !!row.telemetry_opt_out || test, test, platform: platformName(row.platform), version: row.app_version, os: row.os };
    }
  }
  if (ctxCache.size > 20_000) ctxCache.clear();
  ctxCache.set(deviceId, { at: now, ctx });
  return ctx;
}

/** Test runs (`swift test`, xctest) register with app_version "test", Debug builds with
 * "dev", and from 0.1.20 a release build on a simulator "sim", on an Android emulator "emu",
 * in a virtual Mac "vm" (AppVersion.swift, Android AppVersion.kt). */
export const TEST_VERSIONS: readonly string[] = ["test", "dev", "sim", "emu", "vm"];
export function isTestVersion(v: string): boolean {
  return TEST_VERSIONS.includes(v);
}

/** Device names that simulators and emulators report (older apps sent no "sim"/"emu"). */
const EMULATOR_NAME_RE = /^(sdk_g?phone|Android SDK built for|generic_)|\(emulator\)|Simulator/i;
/** Apple's own networks: a first registration from them is App Review, not a user. */
export const APPLE_ASNS: ReadonlySet<number> = new Set([714, 6185]);

/**
 * A device whose telemetry never counts as a user's (devices.test_device, sticky once set):
 * a test-run or Debug version, a simulator, emulator or VM, or a first registration from
 * Apple's network (App Review installs the published build, so its version passes isUserBuild).
 */
export function isTestDevice(d: { name: string; appVersion: string; isNew?: boolean; asn?: number | null }): boolean {
  if (isTestVersion(d.appVersion) || EMULATOR_NAME_RE.test(d.name)) return true;
  return !!d.isNew && d.asn != null && APPLE_ASNS.has(d.asn);
}

/**
 * Removes the activity rows (device_days) of devices marked as test devices, which keep their
 * rows from before the mark (migration 0006, or a device later seen as one). device_days is
 * keyed by the salted aid, so it's done here rather than in SQL. Hourly, from the cron.
 */
export async function purgeTestDeviceDays(env: Env, now = Date.now()): Promise<number> {
  const since = now - 40 * 24 * 3600 * 1000;
  const ids = (await env.DB.prepare(`SELECT id FROM devices WHERE test_device = 1 AND last_seen_at > ?1`)
    .bind(since).all<{ id: string }>()).results;
  const aids: string[] = [];
  for (const { id } of ids) {
    const aid = await aidFor(env, id);
    if (aid) aids.push(aid);
  }
  let removed = 0;
  for (let i = 0; i < aids.length; i += 50) {
    const chunk = aids.slice(i, i + 50);
    const r = await env.DB.prepare(`DELETE FROM device_days WHERE aid IN (${chunk.map((_, j) => `?${j + 1}`).join(",")})`)
      .bind(...chunk).run();
    removed += r.meta.changes ?? 0;
  }
  return removed;
}

/**
 * Whether `version` is a build people use: a plausible version that is in the published
 * release lists (downloads/releases.json, which iPhone releases share, and downloads/android.json).
 * Test runs, Debug builds, local builds of a version never published and anything
 * malformed are not. Without a readable list every plausible version counts.
 */
export async function isUserBuild(env: Env, version: string, now = Date.now()): Promise<boolean> {
  if (isTestVersion(version) || !APP_VERSION_RE.test(version)) return false;
  const set = await releasedSet(env, now);
  return !set || set.has(version);
}

/** Forget a device's cached context (after a preference change). */
export function invalidateCtx(deviceId: string) {
  ctxCache.delete(deviceId);
}

// ---- Analytics Engine ----
/** Which dataset a point goes to: users' builds, or the dev channel (isUserBuild). */
export type Channel = "user" | "dev";
type Tap = (p: AnalyticsEngineDataPoint, channel: Channel) => void;
let tap: Tap | null = null;
/** Test hook: observe every data point written in this isolate. */
export function setEventTap(t: Tap | null) {
  tap = t;
}

export function writePoint(env: Env, point: AnalyticsEngineDataPoint, channel: Channel = "user") {
  try {
    tap?.(point, channel);
    (channel === "dev" ? env.EVENTS_DEV : env.EVENTS)?.writeDataPoint(point);
  } catch (e) {
    console.error("analytics write failed", e);
  }
}

/**
 * Writes one server-side product event. No-op when the device opted out or has no
 * context. `ctx` null + `anonymous` writes with an empty index (e.g. failed auth).
 */
export function serverEvent(
  env: Env,
  event: string,
  ctx: Pick<ProductCtx, "aid" | "optOut" | "platform" | "version" | "os"> | null,
  geo: GeoMeta | null,
  strings: string[] = [],
  doubles: number[] = [],
  opts: { anonymous?: boolean } = {},
) {
  if (ctx?.optOut) return;
  if (!ctx && !opts.anonymous) return;
  writePoint(env, {
    indexes: [ctx?.aid ?? ""],
    blobs: [event, ...baseBlobs(ctx, geo), ...strings.map((x) => x.slice(0, 64))],
    doubles,
  });
}

export function baseBlobs(ctx: Pick<ProductCtx, "platform" | "version" | "os"> | null, geo: GeoMeta | null): string[] {
  return [
    ctx?.platform ?? "", ctx?.version ?? "", ctx?.os ?? "",
    geo?.country ?? "", geo?.region ?? "", geo?.asn == null ? "" : String(geo.asn), geo?.asOrg ?? "", geo?.colo ?? "",
  ];
}

// ---- daily counters ----
export interface CounterInc { day: string; metric: string; key: string; value: number }

/** Adds each increment (merged by day/metric/key) with one D1 batch. Never throws. */
export async function bumpCounters(db: D1Database, incs: ReadonlyArray<CounterInc>): Promise<void> {
  if (incs.length === 0) return;
  const merged = new Map<string, CounterInc>();
  for (const i of incs) {
    if (!Number.isFinite(i.value) || i.value === 0) continue;
    const k = `${i.day}\u0000${i.metric}\u0000${i.key}`;
    const m = merged.get(k);
    if (m) m.value += i.value;
    else merged.set(k, { ...i, key: i.key.slice(0, 200) });
  }
  if (merged.size === 0) return;
  const stmt = db.prepare(
    `INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, ?2, ?3, ?4)
     ON CONFLICT(day, metric, key) DO UPDATE SET value = value + ?4`,
  );
  try {
    await db.batch([...merged.values()].map((i) => stmt.bind(i.day, i.metric, i.key, i.value)));
  } catch (e) {
    console.error("counter write failed", e);
  }
}

export function counter(metric: string, key: string, value = 1, now = Date.now()): CounterInc {
  return { day: utcDay(now), metric, key, value };
}

// ---- versions in counter keys ----
/** A plausible app version: "0.1" or "0.1.10", at most three digits a part. */
export const APP_VERSION_RE = /^\d{1,3}\.\d{1,3}(\.\d{1,3})?$/;
const RELEASES_TTL_MS = 10 * 60_000;
let releases: { at: number; versions: Set<string> | null } | null = null;

/**
 * The version to put in a daily_counters key. Callers choose the version they report
 * (an app's telemetry, anyone's User-Agent on /appcast.xml), and every new value is a
 * new row, so only versions in the published release list (downloads/releases.json,
 * written by release-mac.sh) are kept; the rest count as "other". Without a readable
 * list (no bucket, nothing published yet) any plausible version is kept. A build that
 * was never published as a Mac release therefore shows as "other" in these totals.
 */
export async function releasedVersion(env: Env, version: string, now = Date.now()): Promise<string> {
  if (!APP_VERSION_RE.test(version)) return "other";
  const set = await releasedSet(env, now);
  return !set || set.has(version) ? version : "other";
}

type ReleaseList = { releases?: Array<{ version?: unknown }> } | undefined;

function publishedVersions(list: ReleaseList): string[] {
  return (list?.releases ?? []).map((r) => r.version).filter((v): v is string => typeof v === "string" && APP_VERSION_RE.test(v)).slice(0, 1000);
}

/** The published versions (cached 10 minutes), or null when the Mac's release list isn't readable. */
async function releasedSet(env: Env, now: number): Promise<Set<string> | null> {
  if (!releases || now - releases.at > RELEASES_TTL_MS) {
    let versions: Set<string> | null = null;
    try {
      const list = (await (await env.UPDATES?.get("downloads/releases.json"))?.json()) as ReleaseList;
      const found = publishedVersions(list);
      if (found.length) {
        // Android publishes its own list (release-android.sh), and its version can be ahead of the Mac's. It only
        // adds to the Mac's list: with that one unreadable, every plausible version still counts.
        const android = (await (await env.UPDATES?.get("downloads/android.json"))?.json().catch(() => undefined)) as ReleaseList;
        versions = new Set([...found, ...publishedVersions(android)]);
      }
    } catch (e) {
      console.error("release list unreadable", e);
    }
    releases = { at: now, versions };
  }
  return releases.versions;
}

// ---- device_days ----
const activeSeen = new Set<string>();

/**
 * Records that `deviceId` was active today: one device_days row per device per day,
 * written at most once per isolate per day. Also keeps devices.country current.
 * Skipped for devices that opted out.
 */
export async function noteActive(env: Env, deviceId: string, meta: ReqMeta, now = Date.now()): Promise<void> {
  const day = utcDay(now);
  const seenKey = `${deviceId}|${day}`;
  if (activeSeen.has(seenKey)) return;
  try {
    const ctx = await productCtx(env, deviceId, now);
    if (activeSeen.size > 50_000) activeSeen.clear();
    activeSeen.add(seenKey);
    if (!ctx || ctx.optOut) return;
    await env.DB.batch([
      env.DB.prepare(`INSERT INTO device_days (aid, day, platform, country, version) VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT(aid, day) DO NOTHING`)
        .bind(ctx.aid, day, ctx.platform, meta.country, ctx.version),
      env.DB.prepare(`UPDATE devices SET country = ?2 WHERE id = ?1 AND country != ?2`).bind(deviceId, meta.country),
    ]);
  } catch (e) {
    console.error("device_days write failed", e);
  }
}

/** The device was deleted: drop this isolate's cached context for it. */
export function forgetDevice(deviceId: string) {
  ctxCache.delete(deviceId);
}

/** Test hook: forget isolate caches. */
export function resetAnalyticsCaches() {
  activeSeen.clear();
  ctxCache.clear();
  aidCache.clear();
  releases = null;
}
