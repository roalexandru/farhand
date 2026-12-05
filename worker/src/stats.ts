// Read-side queries for the admin dashboard and the alert cron. Product numbers come from
// device_days, daily_counters and crash_reports; security numbers from security_events.
import { BUCKETS, histQuantile } from "./telemetry";
import { utcDay } from "./analytics";

const DAY_MS = 86_400_000;
/** Cloudflare Realtime TURN: 1 TB a month free (1 TB = 1000 GB). */
export const TURN_FREE_GB_PER_MONTH = 1000;

export function dayOffset(now: number, days: number): string {
  return utcDay(now - days * DAY_MS);
}

interface CounterRow { day: string; key: string; value: number }

export async function counters(db: D1Database, metric: string, from: string, to = "9999-12-31"): Promise<CounterRow[]> {
  const r = await db.prepare(`SELECT day, key, value FROM daily_counters WHERE metric = ?1 AND day >= ?2 AND day <= ?3 ORDER BY day`)
    .bind(metric, from, to).all<CounterRow>();
  return r.results;
}

const sum = (rows: ReadonlyArray<{ value: number }>) => rows.reduce((s, r) => s + r.value, 0);

/** Histogram rows ("<split>|<bucket>" keys) grouped by split value: {split: {bucket: count}}. */
export function splitHist(rows: ReadonlyArray<CounterRow>): Record<string, Record<string, number>> {
  const out: Record<string, Record<string, number>> = {};
  for (const r of rows) {
    const i = r.key.lastIndexOf("|");
    const split = i < 0 ? "" : r.key.slice(0, i);
    const bucket = i < 0 ? r.key : r.key.slice(i + 1);
    (out[split] ??= {})[bucket] = ((out[split] ?? {})[bucket] ?? 0) + r.value;
  }
  return out;
}

function mergeHists(h: Record<string, Record<string, number>>): Record<string, number> {
  const out: Record<string, number> = {};
  for (const b of Object.values(h)) for (const [k, v] of Object.entries(b)) out[k] = (out[k] ?? 0) + v;
  return out;
}

const pctl = (h: Record<string, number>) => ({ p50: histQuantile(h, 0.5), p95: histQuantile(h, 0.95), n: Object.values(h).reduce((a, b) => a + b, 0) });
/** JSON can't carry Infinity: the overflow bucket is reported as the string ">max". */
function jsonable(p: { p50: number | null; p95: number | null; n: number }, bounds: readonly number[]) {
  const f = (v: number | null) => (v === Infinity ? `>${bounds[bounds.length - 1]}` : v);
  return { p50: f(p.p50), p95: f(p.p95), n: p.n };
}

// ---------------------------------------------------------------------------
// Users
// ---------------------------------------------------------------------------

export async function users(db: D1Database, now: number) {
  const from30 = dayOffset(now, 29);
  const dau = await db.prepare(`SELECT day, platform, COUNT(*) AS n FROM device_days WHERE day >= ?1 GROUP BY day, platform ORDER BY day`)
    .bind(from30).all<{ day: string; platform: string; n: number }>();
  const active = async (days: number) => (await db.prepare(
    `SELECT platform, COUNT(DISTINCT aid) AS n FROM device_days WHERE day >= ?1 GROUP BY platform`,
  ).bind(dayOffset(now, days - 1)).all<{ platform: string; n: number }>()).results;
  const newDevices = await db.prepare(
    `SELECT d0 AS day, platform, COUNT(*) AS n FROM (SELECT aid, MIN(day) AS d0, platform FROM device_days GROUP BY aid)
     WHERE d0 >= ?1 GROUP BY d0, platform ORDER BY d0`,
  ).bind(from30).all<{ day: string; platform: string; n: number }>();
  // Weekly cohorts by first active day; DN = active exactly N days after the first day.
  // Rates are over members old enough to have reached day N.
  const cohorts = await db.prepare(
    `WITH f AS (SELECT aid, MIN(day) AS d0 FROM device_days GROUP BY aid)
     SELECT date(d0, '-6 days', 'weekday 1') AS week, COUNT(*) AS size,
       SUM(EXISTS(SELECT 1 FROM device_days x WHERE x.aid = f.aid AND x.day = date(f.d0, '+1 day'))) AS d1,
       SUM(EXISTS(SELECT 1 FROM device_days x WHERE x.aid = f.aid AND x.day = date(f.d0, '+7 days'))) AS d7,
       SUM(EXISTS(SELECT 1 FROM device_days x WHERE x.aid = f.aid AND x.day = date(f.d0, '+30 days'))) AS d30,
       SUM(date(d0, '+1 day') <= ?2) AS e1, SUM(date(d0, '+7 days') <= ?2) AS e7, SUM(date(d0, '+30 days') <= ?2) AS e30
     FROM f WHERE d0 >= ?1 GROUP BY week ORDER BY week`,
  ).bind(dayOffset(now, 7 * 12), utcDay(now)).all<{ week: string; size: number; d1: number; d7: number; d30: number; e1: number; e7: number; e30: number }>();
  return { dau: dau.results, wau: await active(7), mau: await active(30), new_devices: newDevices.results, cohorts: cohorts.results };
}

// ---------------------------------------------------------------------------
// Funnel
// ---------------------------------------------------------------------------

export async function funnel(db: D1Database, now: number, days = 30) {
  const from = dayOffset(now, days - 1);
  const downloads = (await counters(db, "download", from)).filter((r) => r.key.split("|")[0]!.endsWith(".dmg"));
  const onboarding: Record<string, number> = {};
  for (const r of await counters(db, "onboarding", from)) {
    const step = r.key.split("|")[0]!;
    onboarding[step] = (onboarding[step] ?? 0) + r.value;
  }
  const pair = await counters(db, "pair", from);
  return {
    days,
    steps: [
      { step: "download (dmg)", n: sum(downloads), site: sum(downloads.filter((r) => r.key.split("|")[1] === "site")) },
      { step: "first launch", n: sum(await counters(db, "first_launch", from)) },
      ...["permissions_shown", "screen_recording_granted", "accessibility_granted", "relaunch_done", "pairing_code_shown"]
        .map((s) => ({ step: s, n: onboarding[s] ?? 0 })),
      { step: "paired", n: sum(pair.filter((r) => r.key === "completed")) },
      { step: "first session", n: sum(await counters(db, "first_session", from)) },
    ],
    skipped: onboarding.skipped ?? 0,
  };
}

// ---------------------------------------------------------------------------
// Activity
// ---------------------------------------------------------------------------

export async function activity(db: D1Database, now: number) {
  const from = dayOffset(now, 29);
  const countries = await db.prepare(
    `SELECT country, COUNT(DISTINCT aid) AS n FROM device_days WHERE day >= ?1 GROUP BY country ORDER BY n DESC LIMIT 50`,
  ).bind(from).all<{ country: string; n: number }>();
  const hours = Array<number>(24).fill(0);
  for (const r of await counters(db, "sq_local_hour", from)) {
    const h = Number(r.key);
    if (h >= 0 && h < 24) hours[h]! += r.value;
  }
  const versionsActive = await db.prepare(
    `SELECT version, platform, COUNT(DISTINCT aid) AS n FROM device_days WHERE day >= ?1 GROUP BY version, platform ORDER BY n DESC`,
  ).bind(dayOffset(now, 6)).all<{ version: string; platform: string; n: number }>();
  const checks: Record<string, number> = {};
  for (const r of await counters(db, "update_check", dayOffset(now, 6))) {
    const v = r.key.split("|")[0]!;
    checks[v] = (checks[v] ?? 0) + r.value;
  }
  const downloadsByCountry: Record<string, number> = {};
  for (const r of await counters(db, "download", from)) {
    const c = r.key.split("|")[2] ?? "";
    downloadsByCountry[c] = (downloadsByCountry[c] ?? 0) + r.value;
  }
  const sessions = await counters(db, "srv_session", from);
  return {
    countries: countries.results, sessions_by_local_hour: hours,
    versions_active_7d: versionsActive.results,
    update_checks_7d: Object.entries(checks).map(([version, n]) => ({ version, n })).sort((a, b) => b.n - a.n),
    downloads_by_country_30d: Object.entries(downloadsByCountry).map(([country, n]) => ({ country, n })).sort((a, b) => b.n - a.n),
    server_sessions_per_day: perDay(sessions),
  };
}

function perDay(rows: ReadonlyArray<CounterRow>): Array<{ day: string; n: number }> {
  const m = new Map<string, number>();
  for (const r of rows) m.set(r.day, (m.get(r.day) ?? 0) + r.value);
  return [...m].map(([day, n]) => ({ day, n }));
}

// ---------------------------------------------------------------------------
// Quality
// ---------------------------------------------------------------------------

/** Client-reported sessions per day split direct / relayed (role != host). */
export async function relayedShare(db: D1Database, from: string, to = "9999-12-31") {
  const rows = await counters(db, "sq_sessions", from, to);
  const days = new Map<string, { direct: number; relayed: number; other: number }>();
  for (const r of rows) {
    const [, path, , role] = r.key.split("|");
    if (role === "host") continue;
    const d = days.get(r.day) ?? { direct: 0, relayed: 0, other: 0 };
    if (path === "direct") d.direct += r.value;
    else if (path === "relayed") d.relayed += r.value;
    else d.other += r.value;
    days.set(r.day, d);
  }
  const series = [...days].map(([day, v]) => ({ day, ...v }));
  const direct = series.reduce((s, d) => s + d.direct, 0);
  const relayed = series.reduce((s, d) => s + d.relayed, 0);
  return { series, direct, relayed, share: direct + relayed ? relayed / (direct + relayed) : null };
}

export async function firstFrameP95(db: D1Database, from: string, to = "9999-12-31"): Promise<{ p95: number | null; n: number }> {
  const h = mergeHists(splitHist(await counters(db, "h_first_frame_ms", from, to)));
  const p = pctl(h);
  return { p95: p.p95, n: p.n };
}

export async function quality(db: D1Database, now: number, days = 7) {
  const from = dayOffset(now, days - 1);
  const byPath = async (metric: string, bounds: readonly number[]) => {
    const split = splitHist(await counters(db, metric, from));
    const out: Record<string, ReturnType<typeof jsonable>> = {};
    for (const [path, h] of Object.entries(split)) out[path] = jsonable(pctl(h), bounds);
    out.all = jsonable(pctl(mergeHists(split)), bounds);
    return out;
  };
  const recovery = mergeHists(splitHist((await counters(db, "h_recovery_ms", from)).map((r) => ({ ...r, key: `|${r.key}` }))));
  const ice = await counters(db, "ice", from);
  return {
    days,
    sessions: await relayedShare(db, dayOffset(now, 29)),
    first_frame_ms: await byPath("h_first_frame_ms", BUCKETS.ms),
    rtt_p50_ms: await byPath("h_rtt_p50_ms", BUCKETS.rtt),
    fps_p50: await byPath("h_fps_p50", BUCKETS.fps),
    recovery_ms: { ...jsonable(pctl(recovery), BUCKETS.ms), buckets: recovery },
    black_frames: sum(await counters(db, "ns_black_frames", from)),
    ice: { turn: sum(ice.filter((r) => r.key === "turn")), stun: sum(ice.filter((r) => r.key === "stun")) },
  };
}

// ---------------------------------------------------------------------------
// Cost
// ---------------------------------------------------------------------------

export async function turnPace(db: D1Database, now: number) {
  const d = new Date(now);
  const monthStart = utcDay(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1));
  const daysInMonth = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 0)).getUTCDate();
  const elapsed = (now - Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1)) / DAY_MS;
  const mtdGb = sum(await counters(db, "sq_relayed_bytes", monthStart)) / 1e9;
  const projectedGb = elapsed > 0 ? (mtdGb / elapsed) * daysInMonth : 0;
  return { month_start: monthStart, mtd_gb: mtdGb, projected_gb: projectedGb, free_gb: TURN_FREE_GB_PER_MONTH, pace_share: projectedGb / TURN_FREE_GB_PER_MONTH };
}

/**
 * TURN credentials the Worker minted (the `ice turn` counter, bumped by GET /ice): today
 * and the busiest of the 7 days before. Counted by the server, unlike the relayed bytes,
 * which only the apps report and an abuser wouldn't.
 */
export async function turnMinted(db: D1Database, now: number) {
  const days = perDay((await counters(db, "ice", dayOffset(now, 7))).filter((r) => r.key === "turn"));
  const today = utcDay(now);
  return {
    today: days.find((d) => d.day === today)?.n ?? 0,
    previous_max: days.filter((d) => d.day !== today).reduce((m, d) => Math.max(m, d.n), 0),
  };
}

export async function cost(db: D1Database, now: number) {
  const perDayGb = perDay(await counters(db, "sq_relayed_bytes", dayOffset(now, 29))).map((d) => ({ day: d.day, gb: d.n / 1e9 }));
  const minted = perDay((await counters(db, "ice", dayOffset(now, 29))).filter((r) => r.key === "turn"));
  return { turn_gb_per_day: perDayGb, turn_credentials_per_day: minted, ...(await turnPace(db, now)) };
}

// ---------------------------------------------------------------------------
// Stability
// ---------------------------------------------------------------------------

/** Crashes and active devices per version over the last `days`, newest version first. */
export async function crashRates(db: D1Database, now: number, days = 7) {
  const since = now - days * DAY_MS;
  const crashes = await db.prepare(`SELECT version, COUNT(*) AS n FROM crash_reports WHERE ts >= ?1 AND kind = 'crash' GROUP BY version`)
    .bind(since).all<{ version: string; n: number }>();
  const active = await db.prepare(`SELECT version, COUNT(DISTINCT aid) AS n FROM device_days WHERE day >= ?1 AND version != '' GROUP BY version`)
    .bind(dayOffset(now, days - 1)).all<{ version: string; n: number }>();
  const m = new Map<string, { crashes: number; active: number }>();
  for (const r of active.results) m.set(r.version, { crashes: 0, active: r.n });
  for (const r of crashes.results) m.set(r.version, { crashes: r.n, active: m.get(r.version)?.active ?? 0 });
  return [...m].map(([version, v]) => ({ version, ...v, rate: v.active ? v.crashes / v.active : null }))
    .sort((a, b) => compareVersions(b.version, a.version));
}

export function compareVersions(a: string, b: string): number {
  const pa = a.split(".").map((x) => Number(x) || 0);
  const pb = b.split(".").map((x) => Number(x) || 0);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const d = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (d) return d;
  }
  return 0;
}

export async function stability(db: D1Database, now: number) {
  const recent = await db.prepare(
    `SELECT id, ts, platform, version, build, os, kind, exception_type, exception_code, signal, termination_reason, substr(frames, 1, 2000) AS frames
     FROM crash_reports ORDER BY ts DESC LIMIT 50`,
  ).all();
  return { recent: recent.results, per_version_7d: await crashRates(db, now) };
}

// ---------------------------------------------------------------------------
// Security
// ---------------------------------------------------------------------------

export interface SecurityFilter { ip?: string; asn?: string; device?: string; event?: string; limit?: number }

export async function securityEvents(db: D1Database, f: SecurityFilter) {
  const where: string[] = [];
  const args: unknown[] = [];
  if (f.ip) { args.push(f.ip); where.push(`ip = ?${args.length}`); }
  if (f.asn && /^\d+$/.test(f.asn)) { args.push(Number(f.asn)); where.push(`asn = ?${args.length}`); }
  if (f.device) { args.push(f.device); where.push(`device_id = ?${args.length}`); }
  if (f.event) { args.push(f.event); where.push(`event = ?${args.length}`); }
  args.push(Math.min(Math.max(f.limit ?? 200, 1), 1000));
  const r = await db.prepare(
    `SELECT id, ts, ip, asn, country, event, device_id, outcome, detail FROM security_events
     ${where.length ? `WHERE ${where.join(" AND ")}` : ""} ORDER BY ts DESC, id DESC LIMIT ?${args.length}`,
  ).bind(...args).all();
  const top = await db.prepare(
    `SELECT ip, MAX(asn) AS asn, MAX(country) AS country, COUNT(*) AS n FROM security_events
     WHERE ts > ?1 AND event IN ('auth_failed', 'pair_failed', 'rate_limited', 'blocked') GROUP BY ip ORDER BY n DESC LIMIT 20`,
  ).bind(Date.now() - DAY_MS).all();
  return { events: r.results, top_ips_24h: top.results };
}

export async function blocks(db: D1Database) {
  return (await db.prepare(`SELECT * FROM blocked_networks ORDER BY created_at DESC LIMIT 500`).all()).results;
}

/** Pairing failures per ASN in the last hour (alert input). */
export async function pairFailuresByAsn(db: D1Database, now: number) {
  return (await db.prepare(
    `SELECT asn, MAX(country) AS country, COUNT(*) AS n, COUNT(DISTINCT ip) AS ips FROM security_events
     WHERE event = 'pair_failed' AND ts > ?1 GROUP BY asn ORDER BY n DESC`,
  ).bind(now - 3600_000).all<{ asn: number | null; country: string; n: number; ips: number }>()).results;
}
