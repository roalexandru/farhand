// Security log and network blocks (docs/telemetry.md "Region and IP"). Always on,
// independent of the product-analytics opt-out. Rows keep the full client IP and are
// purged after 30 days by the cron. Never shown in product dashboards.
import type { Env } from "./env";
import type { ReqMeta } from "./analytics";

export const SECURITY_RETENTION_MS = 30 * 24 * 3600 * 1000;
export const CRASH_RETENTION_MS = 90 * 24 * 3600 * 1000;
export const COUNTER_RETENTION_MS = 400 * 24 * 3600 * 1000;
/** Auto-block: more than this many hostile failures from one network in the last hour. */
export const AUTO_BLOCK_THRESHOLD = 30;
export const AUTO_BLOCK_MS = 24 * 3600 * 1000;
/**
 * The only outcomes that count toward an auto-block: ones the caller alone produces and
 * that an honest app doesn't (a forged signature or challenge, a guessed invite).
 * Everything else is logged but never blocks: a missing or stale bearer is routine, and
 * `pair_failed rejected` is decided by the host, so counting it would let a host get
 * any guest's address blocked.
 */
export const HOSTILE_OUTCOMES: Readonly<Record<string, readonly string[]>> = {
  auth_failed: ["bad_signature", "bad_challenge"],
  pair_failed: ["bad_window"],
};
/** How long a successful device authentication shields its network from auto-blocks. */
export const AUTH_OK_MS = 2 * 3600 * 1000;
/** How many of the busiest addresses one auto-block run looks at. */
const AUTO_BLOCK_SCAN = 5000;

export type SecurityEvent =
  | "auth_failed" | "rate_limited" | "device_registered" | "pair_failed" | "pair_completed"
  | "revoke" | "kick" | "revoked_retry" | "apple_link" | "apple_unlink" | "device_deleted" | "blocked"
  | "auto_block" | "admin_block_add" | "admin_block_remove";

export interface SecurityEntry {
  event: SecurityEvent;
  deviceId?: string | null;
  outcome?: string;
  detail?: string;
}

type Who = Pick<ReqMeta, "ip" | "asn" | "country">;

// Per-isolate write throttle per (network, event): a flood that is already being refused
// must not turn into a D1 write per request. 40/min is above the auto-block threshold
// (30/hour), so a sustained attack is still recorded well enough to trigger it. Keyed
// by network (IPv6 /64), so rotating addresses inside one /64 doesn't multiply the rows.
const THROTTLE_PER_MIN = 40;
const throttle = new Map<string, { minute: number; n: number }>();

function allowed(key: string, now: number): boolean {
  const minute = Math.floor(now / 60_000);
  const t = throttle.get(key);
  if (!t || t.minute !== minute) {
    if (throttle.size > 20_000) throttle.clear();
    throttle.set(key, { minute, n: 1 });
    return true;
  }
  t.n++;
  return t.n <= THROTTLE_PER_MIN;
}

/** Appends to the security log. Never throws. False when the write was throttled away. */
export async function securityLog(env: Env, who: Who, e: SecurityEntry, now = Date.now()): Promise<boolean> {
  if (!allowed(`${networkKey(who.ip) ?? who.ip}|${e.event}`, now)) return false;
  try {
    await env.DB.prepare(
      `INSERT INTO security_events (ts, ip, asn, country, event, device_id, outcome, detail) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)`,
    )
      .bind(now, who.ip, who.asn, who.country, e.event, e.deviceId ?? null, (e.outcome ?? "").slice(0, 64), (e.detail ?? "").slice(0, 256))
      .run();
  } catch (err) {
    console.error("security log write failed", err);
  }
  return true;
}

// A network that authenticated a device recently: auto-block leaves it alone. One row
// per network, rewritten at most every 10 minutes per isolate, purged by the cron.
const AUTH_OK_REFRESH_MS = 10 * 60_000;
const authOkSeen = new Map<string, number>();

/** Remembers that a device just authenticated from this address. Never throws. */
export async function noteAuthOk(env: Env, ip: string, now = Date.now()): Promise<void> {
  const key = networkKey(ip);
  if (!key) return;
  const last = authOkSeen.get(key);
  if (last !== undefined && now - last < AUTH_OK_REFRESH_MS) return;
  if (authOkSeen.size > 20_000) authOkSeen.clear();
  authOkSeen.set(key, now);
  try {
    await env.DB.prepare(`INSERT INTO auth_ok_networks (network, at) VALUES (?1, ?2) ON CONFLICT(network) DO UPDATE SET at = ?2`).bind(key, now).run();
  } catch (err) {
    console.error("auth-ok write failed", err);
  }
}

/**
 * Purges security events older than 30 days, crash reports older than 90, daily totals
 * older than 400 days (they carry no ids, but nothing reads further back and the table
 * must not grow forever), stale auth-ok marks and long-expired auto blocks.
 */
export async function purgeTelemetry(db: D1Database, now: number) {
  await db.batch([
    db.prepare(`DELETE FROM daily_counters WHERE day < ?1`).bind(new Date(now - COUNTER_RETENTION_MS).toISOString().slice(0, 10)),
    db.prepare(`DELETE FROM auth_ok_networks WHERE at < ?1`).bind(now - AUTH_OK_MS),
    db.prepare(`DELETE FROM security_events WHERE ts < ?1`).bind(now - SECURITY_RETENTION_MS),
    db.prepare(`DELETE FROM crash_reports WHERE ts < ?1`).bind(now - CRASH_RETENTION_MS),
    db.prepare(`DELETE FROM blocked_networks WHERE auto = 1 AND until IS NOT NULL AND until < ?1`).bind(now - 7 * 24 * 3600 * 1000),
  ]);
}

// ---------------------------------------------------------------------------
// Blocks
// ---------------------------------------------------------------------------

export interface BlockRow {
  id: number;
  kind: "ip" | "cidr" | "asn";
  value: string;
  reason: string;
  created_at: number;
  until: number | null;
  auto: number;
}

const BLOCK_CACHE_MS = 60_000;
let blockCache: { at: number; rows: BlockRow[] } | null = null;

export function resetBlockCache() {
  blockCache = null;
}

async function activeBlocks(db: D1Database, now: number): Promise<BlockRow[]> {
  if (blockCache && now - blockCache.at < BLOCK_CACHE_MS) return blockCache.rows;
  const r = await db.prepare(`SELECT * FROM blocked_networks WHERE until IS NULL OR until > ?1`).bind(now).all<BlockRow>();
  blockCache = { at: now, rows: r.results };
  return r.results;
}

/** The block that applies to this caller, if any. Fails open if D1 errors. */
export async function findBlock(env: Env, who: Pick<ReqMeta, "ip" | "asn">, now = Date.now()): Promise<BlockRow | null> {
  let rows: BlockRow[];
  try {
    rows = await activeBlocks(env.DB, now);
  } catch (e) {
    console.error("block lookup failed", e);
    return null;
  }
  return matchBlock(rows, who.ip, who.asn, now);
}

export function matchBlock(rows: readonly BlockRow[], ip: string, asn: number | null, now: number): BlockRow | null {
  const addr = parseIp(ip);
  for (const r of rows) {
    if (r.until !== null && r.until <= now) continue;
    if (r.kind === "asn") {
      if (asn !== null && String(asn) === r.value.replace(/^AS/i, "")) return r;
    } else if (r.kind === "ip") {
      const b = parseIp(r.value);
      if (addr && b && addr.v6 === b.v6 && addr.n === b.n) return r;
    } else if (addr && cidrContains(r.value, addr)) {
      return r;
    }
  }
  return null;
}

interface Addr { v6: boolean; n: bigint }

/** Parses an IPv4 or IPv6 address (IPv4-mapped IPv6 becomes IPv4). */
export function parseIp(s: string): Addr | null {
  const ip = s.trim().toLowerCase();
  if (!ip) return null;
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(ip)) {
    const parts = ip.split(".").map(Number);
    if (parts.some((p) => p > 255)) return null;
    return { v6: false, n: parts.reduce((acc, p) => (acc << 8n) | BigInt(p), 0n) };
  }
  if (!ip.includes(":") || !/^[0-9a-f:.]+$/.test(ip)) return null;
  const mapped = ip.match(/^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/);
  if (mapped) return parseIp(mapped[1]!);
  const halves = ip.split("::");
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(":") : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  // An embedded IPv4 tail (e.g. 64:ff9b::1.2.3.4) is two hextets.
  const expand = (groups: string[]) => groups.flatMap((g) => {
    if (g.includes(".")) {
      const v4 = parseIp(g);
      if (!v4 || v4.v6) return ["x"];
      return [(v4.n >> 16n).toString(16), (v4.n & 0xffffn).toString(16)];
    }
    return [g];
  });
  const h = expand(head);
  const t = expand(tail);
  const missing = 8 - h.length - t.length;
  if (halves.length === 1 ? missing !== 0 : missing < 1) return null;
  const groups = [...h, ...Array<string>(halves.length === 2 ? missing : 0).fill("0"), ...t];
  let n = 0n;
  for (const g of groups) {
    if (!/^[0-9a-f]{1,4}$/.test(g)) return null;
    n = (n << 16n) | BigInt(parseInt(g, 16));
  }
  return { v6: true, n };
}

/** Validates "addr/prefix" and returns its parts, or null. */
export function parseCidr(cidr: string): { base: Addr; bits: number } | null {
  const [a, p, extra] = cidr.trim().split("/");
  if (!a || p === undefined || extra !== undefined || !/^\d{1,3}$/.test(p)) return null;
  const base = parseIp(a);
  const bits = Number(p);
  if (!base || bits > (base.v6 ? 128 : 32)) return null;
  return { base, bits };
}

export function cidrContains(cidr: string, addr: Addr): boolean {
  const c = parseCidr(cidr);
  if (!c || c.base.v6 !== addr.v6) return false;
  const width = BigInt(addr.v6 ? 128 : 32);
  const shift = width - BigInt(c.bits);
  return (addr.n >> shift) === (c.base.n >> shift);
}

/** Normalizes and validates a block value for its kind; null when invalid. */
export function normalizeBlockValue(kind: string, value: string): string | null {
  const v = value.trim();
  if (kind === "ip") return parseIp(v) ? v.toLowerCase() : null;
  if (kind === "cidr") return parseCidr(v) ? v.toLowerCase() : null;
  if (kind === "asn") {
    const n = v.replace(/^AS/i, "");
    return /^\d{1,10}$/.test(n) ? String(Number(n)) : null;
  }
  return null;
}

/**
 * The unit auto-blocks count and block by: the IPv4 address, or the IPv6 /64 (one
 * subscriber usually owns a whole /64 and could otherwise rotate addresses for free;
 * the rate limits key the same way). Null for something that isn't an address.
 */
export function networkKey(ip: string): string | null {
  const a = parseIp(ip);
  if (!a) return null;
  if (!a.v6) return [24n, 16n, 8n, 0n].map((s) => String((a.n >> s) & 0xffn)).join(".");
  return `${[112n, 96n, 80n, 64n].map((s) => ((a.n >> s) & 0xffffn).toString(16)).join(":")}::/64`;
}

/**
 * Cron: blocks for 24 h any network (networkKey) with more than AUTO_BLOCK_THRESHOLD
 * hostile failures (HOSTILE_OUTCOMES) in the last hour. A network that also authenticated
 * a device in that time is shared with real users (CGNAT, an office, a VPN exit) or is
 * one: it is logged as skipped and left to the rate limits. Returns the new blocks;
 * `ip` is the blocked value (an address or a /64).
 */
export async function autoBlock(env: Env, now: number): Promise<Array<{ ip: string; failures: number }>> {
  const hostile = Object.entries(HOSTILE_OUTCOMES)
    .map(([event, outcomes]) => `(event = '${event}' AND outcome IN (${outcomes.map((o) => `'${o}'`).join(",")}))`).join(" OR ");
  const r = await env.DB.prepare(
    `SELECT ip, COUNT(*) AS n, MAX(asn) AS asn, MAX(country) AS country FROM security_events
     WHERE ts > ?1 AND ip != '' AND (${hostile})
     GROUP BY ip ORDER BY n DESC LIMIT ?2`,
  ).bind(now - 3600_000, AUTO_BLOCK_SCAN).all<{ ip: string; n: number; asn: number | null; country: string | null }>();
  const nets = new Map<string, { n: number; asn: number | null; country: string }>();
  for (const row of r.results) {
    const key = networkKey(row.ip);
    if (!key) continue;
    const net = nets.get(key);
    if (net) net.n += row.n;
    else nets.set(key, { n: row.n, asn: row.asn, country: row.country ?? "" });
  }
  const created: Array<{ ip: string; failures: number }> = [];
  for (const [key, net] of nets) {
    if (net.n <= AUTO_BLOCK_THRESHOLD) continue;
    const kind = key.includes("/") ? "cidr" : "ip";
    const existing = await env.DB.prepare(
      `SELECT 1 AS ok FROM blocked_networks WHERE kind = ?1 AND value = ?2 AND (until IS NULL OR until > ?3)`,
    ).bind(kind, key, now).first();
    if (existing) continue;
    const who = { ip: key.replace(/\/64$/, ""), asn: net.asn, country: net.country };
    const authed = await env.DB.prepare(`SELECT 1 AS ok FROM auth_ok_networks WHERE network = ?1 AND at > ?2`).bind(key, now - AUTH_OK_MS).first();
    if (authed) {
      await securityLog(env, who, { event: "auto_block", outcome: "skipped_authenticated", detail: `${net.n} failures in 1 h` }, now);
      continue;
    }
    await env.DB.prepare(
      `INSERT INTO blocked_networks (kind, value, reason, created_at, until, auto) VALUES (?1, ?2, ?3, ?4, ?5, 1)`,
    ).bind(kind, key, `auto: ${net.n} failures in 1 h`, now, now + AUTO_BLOCK_MS).run();
    await securityLog(env, who, { event: "auto_block", outcome: "blocked_24h", detail: `${net.n} failures in 1 h` }, now);
    created.push({ ip: key, failures: net.n });
  }
  if (created.length) resetBlockCache();
  return created;
}

/** Test hook. */
export function resetSecurityThrottle() {
  throttle.clear();
  authOkSeen.clear();
}
