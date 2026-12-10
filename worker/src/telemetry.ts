// Client telemetry endpoints (docs/telemetry.md, contract in protocol/telemetry/events.json,
// which is imported here as the single source of truth for the allowlist):
//   POST /api/v1/telemetry              batched events
//   PUT  /api/v1/telemetry/preference   per-device opt-out
//   POST /api/v1/telemetry/diagnostics  one MetricKit diagnostic
import spec from "../../protocol/telemetry/events.json";
import type { Env } from "./env";
import { HttpError, json, readJsonValue } from "./http";
import {
  BASE_BLOBS, aidFor, baseBlobs, bumpCounters, invalidateCtx, isUserBuild, productCtx, releasedVersion, utcDay, writePoint,
  type CounterInc, type GeoMeta, type ReqMeta,
} from "./analytics";

// ---------------------------------------------------------------------------
// Allowlist (typed view of events.json)
// ---------------------------------------------------------------------------

interface EventSpec { strings: Record<string, string[]>; numbers: Record<string, [number, number]> }
type AppFieldSpec = { enum: string[] } | { pattern: string } | { type: "integer"; min: number; max: number };

export const LIMITS = spec.limits as {
  max_events_per_batch: number; max_body_bytes: number; max_event_age_days: number; max_string_chars: number;
};
export const EVENTS = spec.events as unknown as Record<string, EventSpec>;
const APP_FIELDS = spec.app_fields as unknown as Record<string, AppFieldSpec>;
const DIAG = spec.diagnostics as unknown as { kind: string[]; max_frames_chars: number; fields: Record<string, string> };
const APP_PATTERNS = new Map(Object.entries(APP_FIELDS).flatMap(([k, f]) => ("pattern" in f ? [[k, new RegExp(f.pattern)] as const] : [])));
/** Required app fields; the rest are optional but validated when present. */
const REQUIRED_APP = ["platform", "version"] as const;
/** How far in the future an event timestamp may be (client clock skew). */
export const MAX_FUTURE_SKEW_MS = 24 * 3600 * 1000;
/** The most one `feature` event adds to its counter, whatever `count` it carries. */
export const MAX_FEATURE_COUNT = 100;

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

export interface AppInfo { platform: string; version: string; build?: number; os?: string; install_age_days?: number }

/** Validates the batch's `app` object; throws 400 when invalid. */
export function validateApp(v: unknown): AppInfo {
  if (!isObj(v)) throw new HttpError(400, "bad_request", "app");
  for (const [k, val] of Object.entries(v)) {
    const f = APP_FIELDS[k];
    if (!f) throw new HttpError(400, "bad_request", `app.${k} unknown`);
    let ok: boolean;
    if ("enum" in f) ok = typeof val === "string" && f.enum.includes(val);
    else if ("pattern" in f) ok = typeof val === "string" && val.length <= LIMITS.max_string_chars && APP_PATTERNS.get(k)!.test(val);
    else ok = typeof val === "number" && Number.isInteger(val) && val >= f.min && val <= f.max;
    if (!ok) throw new HttpError(400, "bad_request", `app.${k}`);
  }
  for (const k of REQUIRED_APP) if (!(k in v)) throw new HttpError(400, "bad_request", `app.${k} missing`);
  return v as unknown as AppInfo;
}

export interface ValidEvent { name: string; ts: number; s: Record<string, string>; n: Record<string, number> }

/** Validates one event against the allowlist. Returns null (rejected) on any problem. */
export function validateEvent(v: unknown, now: number): ValidEvent | null {
  if (!isObj(v)) return null;
  for (const k of Object.keys(v)) if (!["name", "ts", "s", "n"].includes(k)) return null;
  const { name, ts } = v;
  if (typeof name !== "string" || !Object.hasOwn(EVENTS, name)) return null;
  const es = EVENTS[name]!;
  if (typeof ts !== "number" || !Number.isInteger(ts)) return null;
  if (ts < now - LIMITS.max_event_age_days * 86_400_000 || ts > now + MAX_FUTURE_SKEW_MS) return null;
  const s: Record<string, string> = {};
  if (v.s !== undefined) {
    if (!isObj(v.s)) return null;
    for (const [k, val] of Object.entries(v.s)) {
      const allowed = Object.hasOwn(es.strings, k) ? es.strings[k]! : null;
      if (!allowed || typeof val !== "string" || val.length > LIMITS.max_string_chars || !allowed.includes(val)) return null;
      s[k] = val;
    }
  }
  const n: Record<string, number> = {};
  if (v.n !== undefined) {
    if (!isObj(v.n)) return null;
    for (const [k, val] of Object.entries(v.n)) {
      const range = Object.hasOwn(es.numbers, k) ? es.numbers[k]! : null;
      if (!range || typeof val !== "number" || !Number.isFinite(val) || val < range[0] || val > range[1]) return null;
      n[k] = val;
    }
  }
  return { name, ts, s, n };
}

/** AE SQL column names for a client event's props (see the layout in analytics.ts). */
export function clientColumns(event: string): Record<string, string> {
  const es = EVENTS[event];
  const out: Record<string, string> = { build: "double1", install_age_days: "double2" };
  if (!es) return out;
  Object.keys(es.strings).forEach((k, i) => { out[k] = `blob${BASE_BLOBS + 1 + i}`; });
  Object.keys(es.numbers).forEach((k, i) => { out[k] = `double${3 + i}`; });
  return out;
}

// ---------------------------------------------------------------------------
// Histograms (approximate percentiles without AE SQL)
// ---------------------------------------------------------------------------

/** Upper bucket bounds; a value v lands in the first bound >= v, else "inf". */
export const BUCKETS = {
  ms: [100, 250, 500, 1000, 2000, 3000, 5000, 10000],
  rtt: [10, 20, 40, 60, 80, 100, 150, 250, 500, 1000],
  fps: [5, 10, 15, 20, 30, 45, 60, 90, 120],
  /** session_video.unused_view_pct: share of the screen the picture leaves empty. */
  unused: [1, 3, 5, 10, 15, 20, 30, 45, 100],
  /** session_video.loss_pct */
  loss: [0.1, 0.5, 1, 2, 5, 10, 100],
} as const;

export function bucketOf(v: number, bounds: readonly number[]): string {
  for (const b of bounds) if (v <= b) return String(b);
  return "inf";
}

/**
 * Approximate quantile from bucket counts: the upper bound of the bucket where the
 * cumulative count reaches q. Returns null for no data, Infinity for the overflow bucket.
 */
export function histQuantile(counts: Record<string, number>, q: number): number | null {
  const entries = Object.entries(counts)
    .map(([k, c]) => [k === "inf" ? Infinity : Number(k), c] as const)
    .filter(([b, c]) => !Number.isNaN(b) && c > 0)
    .sort((a, b) => a[0] - b[0]);
  const total = entries.reduce((s, [, c]) => s + c, 0);
  if (total === 0) return null;
  let cum = 0;
  for (const [b, c] of entries) {
    cum += c;
    if (cum >= q * total) return b;
  }
  return entries[entries.length - 1]![0];
}

/**
 * daily_counters produced by one client event. Key layouts ('|'-joined):
 *   launch            platform                    app launches
 *   first_launch      platform                    first launches (funnel)
 *   onboarding        step|platform
 *   feature           name|platform               value += count
 *   error             code|platform|version
 *   sq_sessions       kind|path|network|role      session_quality reports
 *   sq_relayed_bytes  role                        sum of relayed bytes (TURN)
 *   sq_route          route|network|role          session_quality reports by route (lan, ipv6, router, internet, relay)
 *   sq_duration_s     kind                        sum of session seconds
 *   sq_local_hour     hour                        client-side sessions by local hour
 *   h_first_frame_ms  path|bucket                 client-side histograms (BUCKETS.ms)
 *   h_rtt_p50_ms      path|bucket                 (BUCKETS.rtt)
 *   h_fps_p50         path|bucket                 (BUCKETS.fps)
 *   sv_sessions       role|resolution|platform    session_video reports (screen sessions)
 *   h_unused_view_pct platform|bucket             viewer side: screen left empty (BUCKETS.unused)
 *   h_loss_pct        bucket                      viewer side (BUCKETS.loss)
 *   sv_freezes        platform                    viewer side: sum of freezes
 *   sv_freeze_s       platform                    viewer side: sum of frozen seconds
 *   sv_limited        limitation                  host side: what held the encoder back most
 *   ns_switches       from>to
 *   h_recovery_ms     bucket                      (BUCKETS.ms)
 *   ns_black_frames   ""                          sum
 *   opt_out           platform
 * An event's timestamp is the app's word, and events up to a week old are accepted (apps
 * queue offline), so the day is clamped to today or yesterday: a device can't rewrite
 * the totals of days already reported. `app.version` goes into keys, so callers pass a
 * bucketed one (releasedVersion).
 */
export function countersFor(e: ValidEvent, app: AppInfo, now = Date.now()): CounterInc[] {
  const day = utcDay(Math.min(now, Math.max(e.ts, now - 86_400_000)));
  const c = (metric: string, key: string, value = 1): CounterInc => ({ day, metric, key, value });
  const p = app.platform;
  switch (e.name) {
    case "app_launch":
      return [c("launch", p), ...(e.n.first_launch === 1 ? [c("first_launch", p)] : [])];
    case "onboarding":
      return e.s.step ? [c("onboarding", `${e.s.step}|${p}`)] : [];
    case "feature":
      return e.s.name ? [c("feature", `${e.s.name}|${p}`, Math.min(e.n.count ?? 1, MAX_FEATURE_COUNT))] : [];
    case "error":
      return e.s.code ? [c("error", `${e.s.code}|${p}|${app.version}`)] : [];
    case "session_quality": {
      const path = e.s.path ?? "unknown";
      const role = e.s.role ?? "unknown";
      const kind = e.s.kind ?? "screen";
      const out = [c("sq_sessions", `${kind}|${path}|${e.s.network ?? "unknown"}|${role}`)];
      if (e.n.relayed_bytes !== undefined) out.push(c("sq_relayed_bytes", role, e.n.relayed_bytes));
      if (e.s.route) out.push(c("sq_route", `${e.s.route}|${e.s.network ?? "unknown"}|${role}`));
      if (e.n.duration_s !== undefined) out.push(c("sq_duration_s", kind, e.n.duration_s));
      // The viewer's experience: histograms and the hour chart count the client side only,
      // so a session reported by both ends isn't counted twice.
      if (role !== "host") {
        if (e.n.local_hour !== undefined) out.push(c("sq_local_hour", String(Math.floor(e.n.local_hour))));
        if (e.n.first_frame_ms !== undefined) out.push(c("h_first_frame_ms", `${path}|${bucketOf(e.n.first_frame_ms, BUCKETS.ms)}`));
        if (e.n.rtt_p50_ms !== undefined) out.push(c("h_rtt_p50_ms", `${path}|${bucketOf(e.n.rtt_p50_ms, BUCKETS.rtt)}`));
        if (e.n.fps_p50 !== undefined) out.push(c("h_fps_p50", `${path}|${bucketOf(e.n.fps_p50, BUCKETS.fps)}`));
      }
      return out;
    }
    case "session_video": {
      const role = e.s.role ?? "unknown";
      const out = [c("sv_sessions", `${role}|${e.s.resolution ?? "unknown"}|${p}`)];
      if (role === "host") {
        if (e.s.limitation) out.push(c("sv_limited", e.s.limitation));
      } else {
        if (e.n.unused_view_pct !== undefined) out.push(c("h_unused_view_pct", `${p}|${bucketOf(e.n.unused_view_pct, BUCKETS.unused)}`));
        if (e.n.loss_pct !== undefined) out.push(c("h_loss_pct", bucketOf(e.n.loss_pct, BUCKETS.loss)));
        if (e.n.freezes !== undefined) out.push(c("sv_freezes", p, e.n.freezes));
        if (e.n.freeze_s !== undefined) out.push(c("sv_freeze_s", p, e.n.freeze_s));
      }
      return out;
    }
    case "network_switch": {
      const out = [c("ns_switches", `${e.s.from ?? "unknown"}>${e.s.to ?? "unknown"}`)];
      if (e.n.recovery_ms !== undefined) out.push(c("h_recovery_ms", bucketOf(e.n.recovery_ms, BUCKETS.ms)));
      if (e.n.black_frames !== undefined) out.push(c("ns_black_frames", "", e.n.black_frames));
      return out;
    }
    case "telemetry_opt_out":
      return [c("opt_out", p)];
    default:
      return [];
  }
}

function clientPoint(e: ValidEvent, app: AppInfo, aid: string, geo: GeoMeta): AnalyticsEngineDataPoint {
  const es = EVENTS[e.name]!;
  return {
    indexes: [aid],
    blobs: [e.name, ...baseBlobs({ platform: app.platform, version: app.version, os: app.os ?? "" }, geo), ...Object.keys(es.strings).map((k) => e.s[k] ?? "")],
    doubles: [app.build ?? -1, app.install_age_days ?? -1, ...Object.keys(es.numbers).map((k) => e.n[k] ?? -1)],
  };
}

// ---------------------------------------------------------------------------
// Endpoints
// ---------------------------------------------------------------------------

async function optedOut(db: D1Database, deviceId: string): Promise<boolean> {
  const row = await db.prepare(`SELECT telemetry_opt_out AS o FROM devices WHERE id = ?1`).bind(deviceId).first<{ o: number }>();
  return !!row?.o;
}

async function setOptOut(db: D1Database, deviceId: string, out: boolean) {
  await db.prepare(`UPDATE devices SET telemetry_opt_out = ?2 WHERE id = ?1`).bind(deviceId, out ? 1 : 0).run();
  invalidateCtx(deviceId);
}

/** Dev-channel daily counters: the same rows under "dev:<metric>", which no product
 * number reads. */
function devCounters(incs: CounterInc[]): CounterInc[] {
  return incs.map((i) => ({ ...i, metric: `dev:${i.metric}` }));
}

/** The batch says a user's build and the device registered as one (isUserBuild). */
async function fromUserBuild(env: Env, me: string, version: string, now: number): Promise<boolean> {
  if (!(await isUserBuild(env, version, now))) return false;
  const ctx = await productCtx(env, me, now);
  return !ctx?.test;
}

/** POST /api/v1/telemetry */
export async function handleBatch(env: Env, req: Request, me: string, meta: ReqMeta, now = Date.now()): Promise<Response> {
  const body = await readJsonValue(req, LIMITS.max_body_bytes);
  if (!isObj(body)) throw new HttpError(400, "bad_request");
  for (const k of Object.keys(body)) if (k !== "app" && k !== "events") throw new HttpError(400, "bad_request", `${k} unknown`);
  const app = validateApp(body.app);
  if (!Array.isArray(body.events)) throw new HttpError(400, "bad_request", "events");
  if (body.events.length > LIMITS.max_events_per_batch) throw new HttpError(400, "too_many_events");

  const valid: ValidEvent[] = [];
  let rejected = 0;
  for (const raw of body.events) {
    const e = validateEvent(raw, now);
    if (e) valid.push(e);
    else rejected++;
  }

  const optOutEvents = valid.filter((e) => e.name === "telemetry_opt_out");
  if (await optedOut(env.DB, me)) {
    // Only the opt-out itself is counted (anonymously); everything else is dropped.
    await bumpCounters(env.DB, optOutEvents.flatMap((e) => countersFor(e, app, now)));
    return json({ accepted: optOutEvents.length, rejected: 0 }, 202);
  }

  const aid = await aidFor(env, me);
  const geo: GeoMeta = { country: meta.country, region: meta.region, asn: meta.asn, asOrg: meta.asOrg, colo: meta.colo };

  // A test run, Debug build or never-published version: the dev channel, so telemetry can
  // be tried without development showing up as users.
  if (!(await fromUserBuild(env, me, app.version, now))) {
    if (aid) for (const e of valid) if (e.name !== "telemetry_opt_out") writePoint(env, clientPoint(e, app, aid, geo), "dev");
    await bumpCounters(env.DB, devCounters(valid.flatMap((e) => countersFor(e, { ...app, version: "dev" }, now))));
    return json({ accepted: valid.length, rejected }, 202);
  }

  const keyed = { ...app, version: await releasedVersion(env, app.version, now) };
  const counters = valid.flatMap((e) => countersFor(e, keyed, now));
  if (aid) for (const e of valid) if (e.name !== "telemetry_opt_out") writePoint(env, clientPoint(e, app, aid, geo));
  await bumpCounters(env.DB, counters);
  try {
    await env.DB.prepare(
      `UPDATE devices SET os = COALESCE(?2, os), country = ?3, app_version = ?4,
         first_version = CASE WHEN first_version = '' THEN ?4 ELSE first_version END
       WHERE id = ?1`,
    ).bind(me, app.os ?? null, meta.country, app.version).run();
  } catch (e) {
    console.error("device update failed", e);
  }
  // The app's last word before it stops sending: honour it server-side too.
  if (optOutEvents.length) await setOptOut(env.DB, me, true);
  return json({ accepted: valid.length, rejected }, 202);
}

/** PUT /api/v1/telemetry/preference */
export async function handlePreference(env: Env, req: Request, me: string, now = Date.now()): Promise<Response> {
  const body = await readJsonValue(req, 1024);
  if (!isObj(body) || typeof body.enabled !== "boolean" || Object.keys(body).length !== 1) throw new HttpError(400, "bad_request", "enabled");
  await setOptOut(env.DB, me, !body.enabled);
  await bumpCounters(env.DB, [{ day: utcDay(now), metric: "preference", key: body.enabled ? "on" : "off", value: 1 }]);
  return new Response(null, { status: 204 });
}

const USER_PATH_RE = /\/(Users|home)\/[^/\s]+/g;
/** Removes user names from file paths (/Users/<name>/… → /Users/_/…). */
export function stripUserPaths(s: string): string {
  return s.replace(USER_PATH_RE, "/$1/_");
}

const DIAG_MAX: Record<string, number> = Object.fromEntries(
  Object.entries(DIAG.fields).map(([k, v]) => [k, Number(/<=(\d+)/.exec(v)?.[1] ?? "64")]),
);

/** POST /api/v1/telemetry/diagnostics */
export async function handleDiagnostics(env: Env, req: Request, me: string, now = Date.now()): Promise<Response> {
  const body = await readJsonValue(req, DIAG.max_frames_chars * 4 + 4096);
  if (!isObj(body)) throw new HttpError(400, "bad_request");
  for (const k of Object.keys(body)) if (k !== "app" && k !== "kind" && !Object.hasOwn(DIAG_MAX, k)) throw new HttpError(400, "bad_request", `${k} unknown`);
  const app = validateApp(body.app);
  if (typeof body.kind !== "string" || !DIAG.kind.includes(body.kind)) throw new HttpError(400, "bad_request", "kind");
  const f: Record<string, string> = {};
  for (const [k, max] of Object.entries(DIAG_MAX)) {
    const v = body[k];
    if (v === undefined || v === null) { f[k] = ""; continue; }
    if (typeof v !== "string" || v.length > max) throw new HttpError(400, "bad_request", k);
    f[k] = stripUserPaths(v);
  }
  if (await optedOut(env.DB, me)) return new Response(null, { status: 202 });
  if (!(await fromUserBuild(env, me, app.version, now))) {
    // Dev channel: counted, not kept with users' crash reports.
    await bumpCounters(env.DB, devCounters([{ day: utcDay(now), metric: "diagnostic", key: `${body.kind}|${app.platform}|dev`, value: 1 }]));
    return new Response(null, { status: 202 });
  }
  const aid = (await aidFor(env, me)) ?? "";
  await env.DB.prepare(
    `INSERT INTO crash_reports (ts, aid, platform, version, build, os, kind, exception_type, exception_code, signal, termination_reason, frames)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)`,
  ).bind(now, aid, app.platform, app.version, app.build ?? null, app.os ?? "", body.kind,
    f.exception_type ?? "", f.exception_code ?? "", f.signal ?? "", f.termination_reason ?? "", f.frames ?? "").run();
  await bumpCounters(env.DB, [{ day: utcDay(now), metric: "diagnostic", key: `${body.kind}|${app.platform}|${await releasedVersion(env, app.version, now)}`, value: 1 }]);
  return new Response(null, { status: 202 });
}
