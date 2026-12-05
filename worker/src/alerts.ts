// Email alerts from the hourly cron (docs/telemetry.md "Dashboard and alerts").
// Sent through the optional ALERT_EMAIL send_email binding (Cloudflare Email Routing);
// a no-op without it. Immediate alerts are deduped per UTC day; the summary goes out
// once a day at 06 UTC. Messages are plain-text MIME built by hand (no dependency).
import { EmailMessage } from "cloudflare:email";
import type { Env } from "./env";
import { utcDay } from "./analytics";
import { counters, crashRates, dayOffset, firstFrameP95, pairFailuresByAsn, relayedShare, turnMinted, turnPace } from "./stats";

export const SUMMARY_HOUR_UTC = 6;
export const ALERT = {
  /** Newest version must have at least this many crashes (7 days) before its rate is compared. */
  minCrashes: 3,
  /** Relayed share today vs the previous 7 days: needs both +15 points and 1.5x. */
  relayedJumpPoints: 0.15,
  relayedJumpFactor: 1.5,
  /** First-frame p95 today at least 2x the previous 7 days. */
  firstFrameFactor: 2,
  /** Minimum client sessions today before quality jumps are judged. */
  minSessions: 10,
  /** Pairing failures from one ASN in the last hour. */
  pairFailuresPerAsn: 20,
  /** Projected TURN GB for the month above this share of the free allowance. */
  turnPaceShare: 0.8,
  /**
   * TURN credentials minted today (server-side count): above the floor and this many
   * times the busiest of the previous 7 days, or above the ceiling whatever the history.
   */
  turnMintedFloor: 200,
  turnMintedFactor: 3,
  turnMintedCeiling: 5000,
} as const;

export interface Alert { key: string; subject: string; body: string }

/** Evaluates every immediate-alert rule. Pure read; the caller dedupes and sends. */
export async function checkAlerts(db: D1Database, now: number, newBlocks: ReadonlyArray<{ ip: string; failures: number }>): Promise<Alert[]> {
  const out: Alert[] = [];
  const today = utcDay(now);
  const weekFrom = dayOffset(now, 7);
  const weekTo = dayOffset(now, 1);

  const rates = await crashRates(db, now);
  const [newest, prev] = rates;
  if (newest && prev && newest.crashes >= ALERT.minCrashes && (newest.rate ?? 0) > (prev.rate ?? 0)) {
    out.push({
      key: `crash_rate:${newest.version}`,
      subject: `Crash rate of ${newest.version} is above ${prev.version}`,
      body: `${newest.version}: ${newest.crashes} crashes / ${newest.active} active devices (7 days)\n${prev.version}: ${prev.crashes} crashes / ${prev.active} active devices`,
    });
  }

  const t = await relayedShare(db, today, today);
  const b = await relayedShare(db, weekFrom, weekTo);
  if (t.direct + t.relayed >= ALERT.minSessions && t.share !== null && b.share !== null
    && t.share > b.share + ALERT.relayedJumpPoints && t.share > b.share * ALERT.relayedJumpFactor) {
    out.push({
      key: "relayed_share",
      subject: `Relayed sessions jumped to ${pct(t.share)}`,
      body: `Today ${pct(t.share)} of ${t.direct + t.relayed} sessions were relayed, against ${pct(b.share)} over the previous 7 days.`,
    });
  }

  const ft = await firstFrameP95(db, today, today);
  const fb = await firstFrameP95(db, weekFrom, weekTo);
  if (ft.n >= ALERT.minSessions && ft.p95 !== null && fb.p95 !== null && ft.p95 >= fb.p95 * ALERT.firstFrameFactor) {
    out.push({
      key: "first_frame_p95",
      subject: `First-frame p95 jumped to ${ms(ft.p95)}`,
      body: `Today's approximate first-frame p95 is ${ms(ft.p95)} (${ft.n} sessions), against ${ms(fb.p95)} over the previous 7 days.`,
    });
  }

  for (const r of await pairFailuresByAsn(db, now)) {
    if (r.n <= ALERT.pairFailuresPerAsn) continue;
    out.push({
      key: `pair_fail_asn:${r.asn ?? "unknown"}`,
      subject: `Pairing failures spike from AS${r.asn ?? "?"}`,
      body: `${r.n} pairing failures in the last hour from AS${r.asn ?? "?"} (${r.country || "??"}), ${r.ips} IP address(es). See /admin → Security.`,
    });
  }

  const turn = await turnPace(db, now);
  if (now - Date.parse(`${turn.month_start}T00:00:00Z`) >= 86_400_000 && turn.pace_share > ALERT.turnPaceShare) {
    out.push({
      key: "turn_pace",
      subject: `TURN on pace for ${Math.round(turn.projected_gb)} GB this month`,
      body: `${turn.mtd_gb.toFixed(1)} GB relayed so far this month; projected ${turn.projected_gb.toFixed(0)} GB against ${turn.free_gb} GB free (${pct(turn.pace_share)}).`,
    });
  }

  // The pace above is built from bytes the apps report, which someone abusing the relay
  // wouldn't send. This one is the Worker's own count of credentials it handed out. It
  // still can't see bytes: a Cloudflare billing alert is the backstop for those.
  const minted = await turnMinted(db, now);
  if (minted.today > ALERT.turnMintedCeiling
    || (minted.today > ALERT.turnMintedFloor && minted.today > minted.previous_max * ALERT.turnMintedFactor)) {
    out.push({
      key: "turn_minted",
      subject: `${minted.today} TURN credentials issued today`,
      body: `The server issued ${minted.today} TURN credentials today; the busiest of the previous 7 days had ${minted.previous_max}. See /admin → Security for who is asking, and the Cloudflare dashboard for relayed traffic.`,
    });
  }

  for (const blk of newBlocks) {
    out.push({
      key: `auto_block:${blk.ip}`,
      subject: `Auto-blocked ${blk.ip} for 24 h`,
      body: `${blk.ip} had ${blk.failures} forged sign-ins or guessed pairing invites in the last hour and is blocked from /api/v1 for 24 hours. Remove it in /admin → Security if that's wrong.`,
    });
  }
  return out;
}

/** The daily summary (for the previous UTC day). */
export async function dailySummary(db: D1Database, now: number): Promise<{ subject: string; body: string }> {
  const day = dayOffset(now, 1);
  const q = <T>(sql: string, ...args: unknown[]) => db.prepare(sql).bind(...args).first<T>();
  const sumOf = async (metric: string, filter: (k: string) => boolean = () => true) =>
    (await counters(db, metric, day, day)).filter((r) => filter(r.key)).reduce((s, r) => s + r.value, 0);
  const dau = await db.prepare(`SELECT platform, COUNT(*) AS n FROM device_days WHERE day = ?1 GROUP BY platform`).bind(day).all<{ platform: string; n: number }>();
  const mau = await q<{ n: number }>(`SELECT COUNT(DISTINCT aid) AS n FROM device_days WHERE day >= ?1`, dayOffset(now, 30));
  const newDevices = await q<{ n: number }>(`SELECT COUNT(*) AS n FROM (SELECT aid, MIN(day) AS d0 FROM device_days GROUP BY aid) WHERE d0 = ?1`, day);
  const share = await relayedShare(db, day, day);
  const ff = await firstFrameP95(db, day, day);
  const turn = await turnPace(db, now);
  const crashes = await q<{ n: number }>(`SELECT COUNT(*) AS n FROM crash_reports WHERE ts >= ?1 AND ts < ?2`, Date.parse(`${day}T00:00:00Z`), Date.parse(`${day}T00:00:00Z`) + 86_400_000);
  const sec = await db.prepare(`SELECT event, COUNT(*) AS n FROM security_events WHERE ts > ?1 GROUP BY event ORDER BY n DESC`).bind(now - 86_400_000).all<{ event: string; n: number }>();
  const lines = [
    `Farhand, ${day} (UTC)`,
    "",
    `Active devices: ${dau.results.reduce((s, r) => s + r.n, 0)} (${dau.results.map((r) => `${r.platform} ${r.n}`).join(", ") || "none"}); 30-day active ${mau?.n ?? 0}`,
    `New devices: ${newDevices?.n ?? 0}`,
    `Sessions (server): ${await sumOf("srv_session")}; client reports: ${share.direct} direct, ${share.relayed} relayed${share.share === null ? "" : ` (${pct(share.share)} relayed)`}`,
    `First-frame p95 (approx.): ${ff.p95 === null ? "n/a" : ms(ff.p95)}`,
    `TURN: ${(await sumOf("sq_relayed_bytes") / 1e9).toFixed(2)} GB; month to date ${turn.mtd_gb.toFixed(1)} GB, projected ${turn.projected_gb.toFixed(0)} of ${turn.free_gb} GB free`,
    `Pairings: ${await sumOf("pair", (k) => k === "completed")} completed, ${await sumOf("pair", (k) => k.startsWith("failed"))} failed`,
    `Downloads (DMG): ${await sumOf("download", (k) => k.split("|")[0]!.endsWith(".dmg"))}; update checks ${await sumOf("update_check")}`,
    `Crash reports: ${crashes?.n ?? 0}`,
    `Security log, last 24 h: ${sec.results.map((r) => `${r.event} ${r.n}`).join(", ") || "nothing"}`,
  ];
  return { subject: `Farhand daily summary ${day}`, body: lines.join("\n") + "\n" };
}

/** Marks `key` as sent today; false if it already was. */
async function claim(db: D1Database, now: number, key: string): Promise<boolean> {
  const r = await db.prepare(`INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, 'alert_sent', ?2, 1) ON CONFLICT DO NOTHING`)
    .bind(utcDay(now), key.slice(0, 200)).run();
  return (r.meta.changes ?? 0) > 0;
}

async function unclaim(db: D1Database, now: number, key: string) {
  await db.prepare(`DELETE FROM daily_counters WHERE day = ?1 AND metric = 'alert_sent' AND key = ?2`).bind(utcDay(now), key.slice(0, 200)).run();
}

export type MessageFactory = (from: string, to: string, raw: string) => EmailMessage;
const defaultFactory: MessageFactory = (from, to, raw) => new EmailMessage(from, to, raw);

/**
 * Cron entry: sends new immediate alerts and, at SUMMARY_HOUR_UTC, the daily summary.
 * Returns the keys sent. No-op (nothing evaluated) without the binding and both addresses.
 */
export async function runAlerts(
  env: Env, now: number, newBlocks: ReadonlyArray<{ ip: string; failures: number }>, makeMessage: MessageFactory = defaultFactory,
): Promise<string[]> {
  const mail = env.ALERT_EMAIL;
  const from = env.ALERT_FROM;
  const to = env.ALERT_TO;
  if (!mail || !from || !to) return [];
  const queue: Alert[] = await checkAlerts(env.DB, now, newBlocks);
  if (new Date(now).getUTCHours() === SUMMARY_HOUR_UTC) queue.push({ key: "daily_summary", ...(await dailySummary(env.DB, now)) });
  const sent: string[] = [];
  for (const a of queue) {
    if (!(await claim(env.DB, now, a.key))) continue;
    try {
      const subject = a.key === "daily_summary" ? a.subject : `[Farhand alert] ${a.subject}`;
      await mail.send(makeMessage(from, to, composeMime({ from, to, subject, text: a.body, date: new Date(now) })));
      sent.push(a.key);
    } catch (e) {
      console.error("alert email failed", a.key, e);
      await unclaim(env.DB, now, a.key); // retry next hour
    }
  }
  return sent;
}

// ---------------------------------------------------------------------------
// MIME
// ---------------------------------------------------------------------------

function b64utf8(s: string): string {
  const bytes = new TextEncoder().encode(s);
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]!);
  return btoa(bin);
}

/** RFC 2047 encoded-word for non-ASCII headers. */
function encodeHeader(v: string): string {
  const clean = v.replace(/[\r\n]+/g, " ");
  return /^[\x20-\x7e]*$/.test(clean) ? clean : `=?UTF-8?B?${b64utf8(clean)}?=`;
}

/** A single-part text/plain message (UTF-8, base64 body, CRLF line endings). */
export function composeMime(m: { from: string; to: string; subject: string; text: string; date: Date; messageId?: string }): string {
  const domain = m.from.split("@")[1]?.replace(/[^A-Za-z0-9.-]/g, "") || "localhost";
  const id = m.messageId ?? `${m.date.getTime()}.${Array.from(crypto.getRandomValues(new Uint8Array(8)), (b) => b.toString(16).padStart(2, "0")).join("")}@${domain}`;
  const body = b64utf8(m.text).replace(/.{1,76}/g, "$&\r\n");
  return [
    `From: Farhand <${m.from.replace(/[\r\n<>]/g, "")}>`,
    `To: <${m.to.replace(/[\r\n<>]/g, "")}>`,
    `Subject: ${encodeHeader(m.subject)}`,
    `Date: ${m.date.toUTCString().replace("GMT", "+0000")}`,
    `Message-ID: <${id}>`,
    "MIME-Version: 1.0",
    "Content-Type: text/plain; charset=utf-8",
    "Content-Transfer-Encoding: base64",
    "Auto-Submitted: auto-generated",
    "",
    body,
  ].join("\r\n");
}

const pct = (x: number) => `${Math.round(x * 100)}%`;
const ms = (x: number) => (x === Infinity ? ">10 s" : `${x} ms`);
