// The /admin overview: the raw counters turned into answers. One call returns everything the
// dashboard's story needs: a headline, a verdict per area (good / watch / bad / none = not
// enough data yet) against the MVP targets, and the few series worth drawing.
// Product numbers exclude test runs and devices that opted out (see analytics.ts).
import type { Env } from "./env";
import { BUCKETS, histQuantile } from "./telemetry";
import { isUserBuild, utcDay } from "./analytics";
import { compareVersions, counters, dayOffset, splitHist, turnPace } from "./stats";

const DAY_MS = 86_400_000;

/** Targets from the MVP acceptance table (docs/progress.md). */
export const TARGETS = {
  firstFrameP95Ms: 2000, // LAN; 3 s on 5G
  firstFrameBadMs: 3000,
  rttP50Ms: 100,
  fpsP50: 30,
  recoveryP95Ms: 5000,
  turnPaceWatch: 0.5,
  turnPaceBad: 0.8,
  crashesPerDeviceBad: 0.05,
  authFailures24hWatch: 10,
} as const;

export type Status = "good" | "watch" | "bad" | "none";
export interface Verdict { key: string; title: string; status: Status; value: string; detail: string }

interface Row { day: string; key: string; value: number }
const total = (rows: ReadonlyArray<{ value: number }>) => rows.reduce((s, r) => s + r.value, 0);
const inRange = (rows: ReadonlyArray<Row>, from: string, to: string) => rows.filter((r) => r.day >= from && r.day <= to);
const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

function merge(h: Record<string, Record<string, number>>): Record<string, number> {
  const out: Record<string, number> = {};
  for (const b of Object.values(h)) for (const [k, v] of Object.entries(b)) out[k] = (out[k] ?? 0) + v;
  return out;
}
function quant(h: Record<string, number>) {
  const n = Object.values(h).reduce((a, b) => a + b, 0);
  const f = (q: number) => { const v = histQuantile(h, q); return v === Infinity ? null : v; };
  const over = (q: number) => histQuantile(h, q) === Infinity;
  return { n, p50: f(0.5), p95: f(0.95), p95Over: over(0.95), p50Over: over(0.5) };
}
function ms(v: number | null, over = false, last: number = BUCKETS.ms[BUCKETS.ms.length - 1]!): string {
  if (over) return `> ${(last / 1000).toFixed(0)} s`;
  if (v == null) return "n/a";
  return v >= 1000 ? `≤ ${(v / 1000).toFixed(v % 1000 ? 1 : 0)} s` : `≤ ${v} ms`;
}

/** session_video (screen sessions, from 0.1.19): how the picture fitted and how smooth it was. */
async function picture(db: D1Database, from: string) {
  const sv = await counters(db, "sv_sessions", from);
  const viewer = sv.filter((r) => r.key.split("|")[0] !== "host");
  const sum = (rows: ReadonlyArray<Row>, by: (k: string) => string) => {
    const out: Record<string, number> = {};
    for (const r of rows) { const k = by(r.key); out[k] = (out[k] ?? 0) + r.value; }
    return out;
  };
  const unusedRows = await counters(db, "h_unused_view_pct", from);
  const viewers = total(viewer);
  return {
    reports: viewers,
    resolution: sum(viewer, (k) => k.split("|")[1] ?? "unknown"),
    unused: quant(merge(splitHist(unusedRows))),
    unused_by_platform: Object.fromEntries(Object.entries(splitHist(unusedRows)).map(([p, h]) => [p, quant(h)])),
    loss: quant(sum(await counters(db, "h_loss_pct", from), (k) => k)),
    freezes: total(await counters(db, "sv_freezes", from)),
    freeze_s: total(await counters(db, "sv_freeze_s", from)),
    limited: sum(await counters(db, "sv_limited", from), (k) => k),
  };
}

async function latestMacVersion(env: Env): Promise<string | null> {
  try {
    const obj = await env.UPDATES?.get("downloads/releases.json");
    if (!obj) return null;
    const list = ((await obj.json()) as { releases?: Array<{ version?: string }> }).releases ?? [];
    const vs = list.map((r) => r.version).filter((v): v is string => typeof v === "string");
    return vs.sort(compareVersions).pop() ?? null;
  } catch {
    return null;
  }
}

export async function overview(env: Env, now = Date.now(), days = 7) {
  const db = env.DB;
  const today = utcDay(now);
  const from = dayOffset(now, days - 1);
  const prevFrom = dayOffset(now, 2 * days - 1);
  const prevTo = dayOffset(now, days);
  const from30 = dayOffset(now, 29);

  // ---- people (device_days already excludes test runs and opted-out devices) ----
  const activeBy = async (a: string, b: string) => (await db.prepare(
    `SELECT platform, COUNT(DISTINCT aid) AS n FROM device_days WHERE day >= ?1 AND day <= ?2 GROUP BY platform`,
  ).bind(a, b).all<{ platform: string; n: number }>()).results;
  const cur = await activeBy(from, today);
  const prev = await activeBy(prevFrom, prevTo);
  const sumN = (r: Array<{ n: number }>) => r.reduce((s, x) => s + x.n, 0);
  const firstDays = await db.prepare(
    `SELECT f.d0 AS d0, COUNT(*) AS n FROM (SELECT aid, MIN(day) AS d0 FROM device_days GROUP BY aid) f WHERE f.d0 >= ?1 GROUP BY f.d0`,
  ).bind(from30).all<{ d0: string; n: number }>();
  const newInPeriod = firstDays.results.filter((r) => r.d0 >= from).reduce((s, r) => s + r.n, 0);
  const daily = await db.prepare(
    `SELECT day, platform, COUNT(*) AS n FROM device_days WHERE day >= ?1 GROUP BY day, platform ORDER BY day`,
  ).bind(from30).all<{ day: string; platform: string; n: number }>();
  // Came back: devices first seen 30-8 days ago that were active again in the last 7 days.
  const back = await db.prepare(
    `WITH f AS (SELECT aid, MIN(day) AS d0 FROM device_days GROUP BY aid)
     SELECT COUNT(*) AS cohort, SUM(EXISTS(SELECT 1 FROM device_days x WHERE x.aid = f.aid AND x.day >= ?3)) AS back
     FROM f WHERE f.d0 >= ?1 AND f.d0 <= ?2`,
  ).bind(from30, dayOffset(now, 7), from).first<{ cohort: number; back: number | null }>();

  const people = {
    active: sumN(cur), prev: sumN(prev),
    mac: cur.find((r) => r.platform === "mac")?.n ?? 0,
    ios: cur.filter((r) => r.platform === "ios" || r.platform === "ipados").reduce((s, r) => s + r.n, 0),
    new: newInPeriod, returning: Math.max(0, sumN(cur) - newInPeriod),
    retention: { cohort: back?.cohort ?? 0, back: back?.back ?? 0 },
    daily: daily.results,
  };

  // ---- sessions (server-side: counted when the room relays an offer; test runs excluded) ----
  const srv = await counters(db, "srv_session", from30);
  const kindOf = (r: Row) => r.key.split("|")[0] ?? "screen";
  const sessionsDaily = new Map<string, { screen: number; terminal: number }>();
  for (const r of srv) {
    const d = sessionsDaily.get(r.day) ?? { screen: 0, terminal: 0 };
    if (kindOf(r) === "terminal") d.terminal += r.value; else d.screen += r.value;
    sessionsDaily.set(r.day, d);
  }
  const curS = inRange(srv, from, today);
  const ends = total(inRange(await counters(db, "srv_session_end", from30), from, today));
  const secs = total(inRange(await counters(db, "srv_session_s", from30), from, today));
  const hours = Array<number>(24).fill(0);
  for (const r of await counters(db, "sq_local_hour", from30)) {
    const h = Number(r.key);
    if (h >= 0 && h < 24) hours[h]! += r.value;
  }
  const sessions = {
    count: total(curS), prev: total(inRange(srv, prevFrom, prevTo)),
    screen: total(curS.filter((r) => kindOf(r) !== "terminal")),
    terminal: total(curS.filter((r) => kindOf(r) === "terminal")),
    avg_minutes: ends ? secs / ends / 60 : null,
    daily: [...sessionsDaily].map(([day, v]) => ({ day, ...v })),
    by_local_hour: hours,
  };

  // ---- funnel (30 days). Sources differ, so a step can exceed the one before it. ----
  const onboarding: Record<string, number> = {};
  for (const r of await counters(db, "onboarding", from30)) {
    const [step, platform] = r.key.split("|");
    if (platform && platform !== "mac") continue;
    onboarding[step!] = (onboarding[step!] ?? 0) + r.value;
  }
  const pair = await counters(db, "pair", from30);
  const downloads = (await counters(db, "download", from30)).filter((r) => r.key.split("|")[0]!.endsWith(".dmg"));
  const rawSteps = [
    { key: "download", label: "Downloaded the Mac app", n: total(downloads), source: "website" },
    { key: "first_launch", label: "Opened it the first time", n: total((await counters(db, "first_launch", from30)).filter((r) => r.key === "mac")), source: "app" },
    { key: "screen_recording", label: "Allowed Screen Recording", n: onboarding.screen_recording_granted ?? 0, source: "app" },
    { key: "accessibility", label: "Allowed Accessibility", n: onboarding.accessibility_granted ?? 0, source: "app" },
    { key: "window", label: "Showed a pairing code", n: total(pair.filter((r) => r.key === "window_opened")), source: "server" },
    { key: "paired", label: "Paired a phone or Mac", n: total(pair.filter((r) => r.key === "completed")), source: "server" },
    { key: "first_session", label: "Had a first session", n: total(await counters(db, "first_session", from30)), source: "server" },
  ];
  // A step at 0 while a later step has people isn't a drop: it isn't measured yet (app-reported
  // steps exist only from 0.1.2 on). Such steps get no rate and never count as the worst drop.
  const steps = rawSteps.map((s, i) => {
    const before = i > 0 ? rawSteps[i - 1]!.n : null;
    const unmeasured = s.n === 0 && rawSteps.slice(i + 1).some((x) => x.n > 0);
    return {
      ...s, unmeasured,
      rate: !unmeasured && before && s.n <= before ? s.n / before : null,
      exceeds: before != null && s.n > before,
    };
  });
  const drops = steps.filter((s) => s.rate != null && s.rate < 1);
  const worst = drops.length ? drops.reduce((a, b) => (a.rate! <= b.rate! ? a : b)) : null;
  const funnel = {
    steps, worst: worst ? { label: worst.label, rate: worst.rate } : null,
    inconsistent: steps.some((s) => s.exceeds || s.unmeasured),
    pair_failed: total(pair.filter((r) => r.key.startsWith("failed:"))),
  };

  // ---- connection quality (client reports, viewer side, 30 days: sessions are rare early on) ----
  const sq = (await counters(db, "sq_sessions", from30)).filter((r) => r.key.split("|")[3] !== "host");
  const direct = total(sq.filter((r) => r.key.split("|")[1] === "direct"));
  const relayed = total(sq.filter((r) => r.key.split("|")[1] === "relayed"));
  const ff = quant(merge(splitHist(await counters(db, "h_first_frame_ms", from30))));
  const rtt = quant(merge(splitHist(await counters(db, "h_rtt_p50_ms", from30))));
  const fps = quant(merge(splitHist(await counters(db, "h_fps_p50", from30))));
  const rec = quant(Object.fromEntries((await counters(db, "h_recovery_ms", from30)).reduce((m, r) => m.set(r.key, (m.get(r.key) ?? 0) + r.value), new Map<string, number>())));
  // Routes: the viewer's report, except "router", which only the host can tell apart
  // from "internet" (it knows its mapped port). Host reports of "router" are counted as
  // such and the matching client "internet" reports are moved over.
  const routeRows = await counters(db, "sq_route", from30);
  const routes: Record<string, number> = {};
  for (const r of routeRows) {
    const [route = "unknown", , role] = r.key.split("|");
    if (role === "host" ? route === "router" : route !== "unknown") routes[route] = (routes[route] ?? 0) + r.value;
  }
  if (routes.router) routes.internet = Math.max(0, (routes.internet ?? 0) - routes.router);
  const network: Record<string, number> = {};
  for (const r of sq) { const n = r.key.split("|")[2] ?? "unknown"; network[n] = (network[n] ?? 0) + r.value; }
  const quality = {
    reports: total(sq), direct, relayed, relayed_share: direct + relayed ? relayed / (direct + relayed) : null,
    first_frame: ff, rtt, fps, recovery: rec,
    black_frames: total(await counters(db, "ns_black_frames", from30)),
    network,
    routes,
    ice: { turn: total((await counters(db, "ice", from30)).filter((r) => r.key === "turn")) },
    picture: await picture(db, from30),
  };

  // ---- stability (7 days) ----
  const crashRows = (await db.prepare(
    `SELECT kind, version, platform, COUNT(*) AS n FROM crash_reports WHERE ts >= ?1 GROUP BY kind, version, platform`,
  ).bind(now - days * DAY_MS).all<{ kind: string; version: string; platform: string; n: number }>()).results;
  const errors = new Map<string, number>();
  for (const r of inRange(await counters(db, "error", from30), from, today)) {
    const code = r.key.split("|")[0]!;
    errors.set(code, (errors.get(code) ?? 0) + r.value);
  }
  const stability = {
    crashes: crashRows.filter((r) => r.kind === "crash").reduce((s, r) => s + r.n, 0),
    hangs: crashRows.filter((r) => r.kind === "hang").reduce((s, r) => s + r.n, 0),
    by_version: crashRows,
    errors: [...errors].map(([code, n]) => ({ code, n })).sort((a, b) => b.n - a.n),
  };

  // ---- versions ----
  const vrows = (await db.prepare(
    // Each device once, at the version it ran last: a Mac that updated during the week
    // isn't counted under both versions.
    `SELECT platform, version, COUNT(*) AS n FROM
       (SELECT aid, platform, version, MAX(day) FROM device_days WHERE day >= ?1 GROUP BY aid)
     GROUP BY platform, version`,
  ).bind(from).all<{ platform: string; version: string; n: number }>()).results;
  const latestMac = await latestMacVersion(env);
  const macDevices = vrows.filter((r) => r.platform === "mac").reduce((s, r) => s + r.n, 0);
  const macOnLatest = latestMac ? vrows.filter((r) => r.platform === "mac" && r.version === latestMac).reduce((s, r) => s + r.n, 0) : 0;
  const versions = {
    latest_mac: latestMac, mac_devices: macDevices, mac_on_latest: macOnLatest,
    rows: vrows.sort((a, b) => a.platform.localeCompare(b.platform) || compareVersions(b.version, a.version)),
  };

  // ---- usage details ----
  const features = new Map<string, number>();
  for (const r of await counters(db, "feature", from30)) {
    const name = r.key.split("|")[0]!;
    features.set(name, (features.get(name) ?? 0) + r.value);
  }
  const countries = (await db.prepare(
    `SELECT country, COUNT(DISTINCT aid) AS n FROM device_days WHERE day >= ?1 GROUP BY country ORDER BY n DESC LIMIT 12`,
  ).bind(from30).all<{ country: string; n: number }>()).results;

  // ---- cost ----
  const cost = await turnPace(db, now);

  // ---- security (24 h and 7 days) ----
  const sec = (await db.prepare(
    `SELECT event, SUM(ts > ?2) AS day, COUNT(*) AS week FROM security_events WHERE ts > ?1 GROUP BY event`,
  ).bind(now - 7 * DAY_MS, now - DAY_MS).all<{ event: string; day: number; week: number }>()).results;
  const ev = (name: string, k: "day" | "week") => sec.find((r) => r.event === name)?.[k] ?? 0;
  const top = await db.prepare(
    `SELECT ip, MAX(asn) AS asn, MAX(country) AS country, COUNT(*) AS n FROM security_events
     WHERE ts > ?1 AND event IN ('auth_failed', 'pair_failed', 'rate_limited', 'blocked') GROUP BY ip ORDER BY n DESC LIMIT 1`,
  ).bind(now - DAY_MS).first<{ ip: string; asn: number | null; country: string; n: number }>();
  const activeBlocks = await db.prepare(
    `SELECT COUNT(*) AS n, SUM(auto) AS auto FROM blocked_networks WHERE until IS NULL OR until > ?1`,
  ).bind(now).first<{ n: number; auto: number | null }>();
  const security = {
    auth_failed_24h: ev("auth_failed", "day"), pair_failed_24h: ev("pair_failed", "day"),
    rate_limited_24h: ev("rate_limited", "day"), blocked_24h: ev("blocked", "day"),
    auto_blocks_24h: ev("auto_block", "day"), revoked_retry_7d: ev("revoked_retry", "week"),
    registrations_7d: await userRegistrations(env, now - 7 * DAY_MS, now), pairings_7d: ev("pair_completed", "week"),
    active_blocks: activeBlocks?.n ?? 0, auto_blocks: activeBlocks?.auto ?? 0,
    top_ip_24h: top && top.n > 0 ? top : null,
  };

  // ---- website (30 days; anonymous counters from POST /web/hit) ----
  const webRows = await counters(db, "web_view", from30);
  const sumBy = (rows: { key: string; value: number }[], i: number) => {
    const m = new Map<string, number>();
    for (const r of rows) { const k = r.key.split("|")[i] ?? "?"; m.set(k, (m.get(k) ?? 0) + r.value); }
    return [...m].map(([key, n]) => ({ key, n })).sort((a, b) => b.n - a.n);
  };
  const clicks = await counters(db, "web_click", from30);
  const web = {
    views: total(webRows),
    pages: sumBy(webRows, 0),
    sources: sumBy(webRows, 1),
    devices: sumBy(webRows, 2),
    countries: sumBy(webRows, 3).slice(0, 10),
    clicks: sumBy(clicks, 0),
  };

  const verdicts = judge({ people, sessions, funnel, quality, stability, versions, cost, security });
  return {
    generated_at: now, days, from, to: today,
    headline: headline({ people, sessions, quality, stability, security, verdicts }),
    verdicts, people, sessions, funnel, web, quality, stability, versions,
    features: [...features].map(([name, n]) => ({ name, n })).sort((a, b) => b.n - a.n),
    countries, cost, security, targets: TARGETS,
  };
}

type Parts = {
  people: { active: number; prev: number; new: number };
  sessions: { count: number; prev: number };
  funnel: { worst: { label: string; rate: number | null } | null };
  quality: { reports: number; first_frame: ReturnType<typeof quant>; rtt: ReturnType<typeof quant>; fps: ReturnType<typeof quant>; relayed_share: number | null; black_frames: number };
  stability: { crashes: number; hangs: number; errors: Array<{ code: string; n: number }> };
  versions: { latest_mac: string | null; mac_devices: number; mac_on_latest: number };
  cost: { projected_gb: number; pace_share: number; free_gb: number };
  security: { auth_failed_24h: number; pair_failed_24h: number; auto_blocks_24h: number; active_blocks: number; top_ip_24h: { n: number } | null };
};

function delta(cur: number, prev: number): string {
  if (prev === 0) return cur ? "new this week" : "";
  const d = Math.round(((cur - prev) / prev) * 100);
  return d === 0 ? "same as last week" : `${d > 0 ? "+" : ""}${d}% vs last week`;
}

export function judge(p: Parts): Verdict[] {
  const out: Verdict[] = [];
  // Growth
  out.push(p.people.active === 0
    ? { key: "growth", title: "Growth", status: "none", value: "0", detail: "No active devices in the last 7 days." }
    : {
      key: "growth", title: "Growth",
      status: p.people.prev > 0 && p.people.active < p.people.prev * 0.7 ? "watch" : "good",
      value: plural(p.people.active, "active device"),
      detail: p.people.prev === 0
        ? (p.people.new === p.people.active ? "all new: the first week with data" : `${p.people.new} new; none active the week before`)
        : [delta(p.people.active, p.people.prev), p.people.new ? `${p.people.new} new` : "no new devices"].join(" · "),
    });
  // Connections
  const q = p.quality;
  if (q.reports === 0) {
    out.push({ key: "quality", title: "Connections", status: "none", value: "No reports yet", detail: "Apps on 0.1.2+ report each session's first frame, latency and frame rate." });
  } else if (q.first_frame.n === 0 && q.rtt.n === 0) {
    out.push({
      key: "quality", title: "Connections", status: "none", value: plural(q.reports, "session report"),
      detail: `no timings in them yet${q.relayed_share != null ? ` · ${Math.round((1 - q.relayed_share) * 100)}% connected directly` : ""}`,
    });
  } else {
    const ffP95 = q.first_frame.p95Over ? Infinity : q.first_frame.p95 ?? 0;
    const problems: string[] = [];
    if (ffP95 > TARGETS.firstFrameP95Ms) problems.push(`slow first frame (p95 ${ms(q.first_frame.p95, q.first_frame.p95Over)})`);
    if ((q.rtt.p50 ?? 0) > TARGETS.rttP50Ms || q.rtt.p50Over) problems.push(`high latency (${ms(q.rtt.p50, q.rtt.p50Over, BUCKETS.rtt[BUCKETS.rtt.length - 1]!)})`);
    if (q.fps.p50 != null && q.fps.p50 < TARGETS.fpsP50) problems.push(`low frame rate (${q.fps.p50} fps)`);
    if (q.black_frames > 0) problems.push(`${q.black_frames} black frames on network switches`);
    out.push({
      key: "quality", title: "Connections",
      status: ffP95 > TARGETS.firstFrameBadMs || q.black_frames > 0 ? "bad" : problems.length ? "watch" : "good",
      value: q.first_frame.n ? `First frame ${ms(q.first_frame.p95, q.first_frame.p95Over)}` : `Latency ${ms(q.rtt.p50, q.rtt.p50Over, BUCKETS.rtt[BUCKETS.rtt.length - 1]!)}`,
      detail: problems.length ? problems.join(", ") : [
        q.first_frame.n ? `p95 of ${plural(q.first_frame.n, "session")}, target 2 s` : "median latency, target 100 ms; no first-frame timings yet",
        q.relayed_share != null ? `${Math.round(q.relayed_share * 100)}% relayed` : "",
      ].filter(Boolean).join(" · "),
    });
  }
  // Stability
  const s = p.stability;
  const perDevice = p.people.active ? s.crashes / p.people.active : 0;
  out.push(p.people.active === 0
    ? { key: "stability", title: "Stability", status: "none", value: "n/a", detail: "No active devices." }
    : {
      key: "stability", title: "Stability",
      status: perDevice > TARGETS.crashesPerDeviceBad ? "bad" : s.crashes || s.hangs ? "watch" : "good",
      value: s.crashes ? plural(s.crashes, "crash", "crashes") : "No crashes",
      detail: [s.hangs ? plural(s.hangs, "hang") : "", s.errors[0] ? `top error: ${s.errors[0].code.replace(/_/g, " ")} ×${s.errors[0].n}` : "no app errors reported"].filter(Boolean).join(" · "),
    });
  // Updates
  const v = p.versions;
  out.push(!v.latest_mac || v.mac_devices === 0
    ? { key: "updates", title: "Updates", status: "none", value: v.latest_mac ? `Latest ${v.latest_mac}` : "n/a", detail: "No active Macs to measure adoption." }
    : {
      key: "updates", title: "Updates",
      status: v.mac_on_latest / v.mac_devices >= 0.5 ? "good" : "watch",
      value: `${Math.round((v.mac_on_latest / v.mac_devices) * 100)}% on ${v.latest_mac}`,
      detail: `${v.mac_on_latest} of ${plural(v.mac_devices, "active Mac")} run the latest release`,
    });
  // Cost
  const c = p.cost;
  out.push({
    key: "cost", title: "TURN cost",
    status: c.pace_share >= TARGETS.turnPaceBad ? "bad" : c.pace_share >= TARGETS.turnPaceWatch ? "watch" : "good",
    value: `${c.projected_gb < 10 ? c.projected_gb.toFixed(1) : Math.round(c.projected_gb)} GB / month`,
    detail: `${Math.round(c.pace_share * 100)}% of the ${c.free_gb.toLocaleString("en")} GB free allowance (projected)`,
  });
  // Security
  const sec = p.security;
  const fails = sec.auth_failed_24h + sec.pair_failed_24h;
  out.push({
    key: "security", title: "Security",
    status: sec.auto_blocks_24h > 0 ? "bad" : fails > TARGETS.authFailures24hWatch || (sec.top_ip_24h?.n ?? 0) >= 10 ? "watch" : "good",
    value: sec.auto_blocks_24h ? plural(sec.auto_blocks_24h, "auto-block") : fails ? plural(fails, "failure") + " (24 h)" : "Quiet",
    detail: [
      sec.auth_failed_24h ? `${sec.auth_failed_24h} sign-in` : "", sec.pair_failed_24h ? `${sec.pair_failed_24h} pairing failures` : "",
      sec.active_blocks ? `${plural(sec.active_blocks, "active block")}` : "no blocks",
    ].filter(Boolean).join(" · "),
  });
  return out;
}

function headline(p: { people: Parts["people"] & { mac: number; ios: number }; sessions: Parts["sessions"] & { avg_minutes: number | null; terminal: number }; quality: Parts["quality"]; stability: Parts["stability"]; security: Parts["security"]; verdicts: Verdict[] }): string {
  if (p.people.active === 0) return "No one has used Farhand in the last 7 days.";
  const who = `${plural(p.people.active, "device")} used Farhand in the last 7 days (${p.people.mac} Mac${p.people.mac === 1 ? "" : "s"}, ${p.people.ios} iPhone${p.people.ios === 1 ? "" : "s"}/iPad${p.people.ios === 1 ? "" : "s"})`;
  const what = p.sessions.count
    ? `and started ${plural(p.sessions.count, "session")}${p.sessions.terminal ? `, ${p.sessions.terminal} of them terminal` : ""}${p.sessions.avg_minutes != null ? `, ${p.sessions.avg_minutes < 1 ? "under a minute" : `${Math.round(p.sessions.avg_minutes)} min`} on average` : ""}.`
    : "but nobody started a session.";
  const bad = p.verdicts.filter((v) => v.status === "bad").map((v) => v.title.toLowerCase());
  const watch = p.verdicts.filter((v) => v.status === "watch").map((v) => v.title.toLowerCase());
  const state = bad.length ? `Needs attention: ${bad.join(", ")}.` : watch.length ? `Keep an eye on ${watch.join(", ")}.` : "Everything measured is within target.";
  return `${who} ${what} ${state}`;
}

/** Devices first registered since `since` that are users' (not test devices, first version
 * published: isUserBuild), the same rule every other product number follows. */
async function userRegistrations(env: Env, since: number, now: number): Promise<number> {
  const rows = (await env.DB.prepare(`SELECT first_version AS v FROM devices WHERE created_at > ?1 AND test_device = 0`)
    .bind(since).all<{ v: string }>()).results;
  let n = 0;
  for (const r of rows) if (await isUserBuild(env, r.v, now)) n++;
  return n;
}
