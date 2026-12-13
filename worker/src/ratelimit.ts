// Fixed-window rate limits backed by D1 (security review F-08).
// Unauthenticated routes are limited per client IP; authenticated ones per device and per IP.
import type { Env } from "./env";
import { HttpError } from "./http";
import { bumpRateLimits } from "./db";

export interface RateRule {
  /** Bucket name; part of the D1 key. */
  name: string;
  limit: number;
  windowMs: number;
}

const MIN = 60_000;
export const RULES = {
  /** POST /auth/challenge + /auth/token. A real device authenticates about once an hour. */
  authPerIp: { name: "auth_ip", limit: 30, windowMs: MIN },
  /** POST /web/hit: one beacon per page view or click on the website. */
  webPerIp: { name: "web_ip", limit: 120, windowMs: MIN },
  /** New device registrations (first /auth/token for a key). */
  registerPerIp: { name: "reg_ip", limit: 10, windowMs: 60 * MIN },
  /** Any authenticated route. */
  apiPerDevice: { name: "api_dev", limit: 120, windowMs: MIN },
  apiPerIp: { name: "api_ip", limit: 600, windowMs: MIN },
  /** GET /ice; one call per session is normal. */
  icePerDevice: { name: "ice_dev", limit: 10, windowMs: MIN },
  /**
   * TURN credentials minted per client IP (F-07). Anyone can register two devices and
   * pair them, so a per-device check alone doesn't bound relay cost; past this, /ice
   * answers STUN-only (sessions still work on direct paths) instead of failing.
   */
  turnPerIp: { name: "turn_ip", limit: 60, windowMs: 60 * MIN },
  /**
   * TURN credentials minted per device per day (a fixed UTC day). A session takes one;
   * a reconnect or network change another. Past this, STUN-only like the per-IP cap.
   * These bound how many credentials exist, not the bytes relayed with them: the
   * backstop for relay cost is a billing alert on the Cloudflare account.
   */
  turnPerDevice: { name: "turn_dev", limit: 300, windowMs: 24 * 60 * MIN },
  /** POST /pairings per host device; a real Mac pairs a handful of devices, ever. */
  pairPerDevice: { name: "pair_dev", limit: 60, windowMs: 60 * MIN },
  /** POST /telemetry per device. Apps send at most once a minute plus on going to the background. */
  telemetryPerDevice: { name: "tel_dev", limit: 30, windowMs: 10 * MIN },
  /** POST /telemetry/diagnostics per device; MetricKit delivers a day's diagnostics at once. */
  diagnosticsPerDevice: { name: "diag_dev", limit: 20, windowMs: 60 * MIN },
} satisfies Record<string, RateRule>;

/** Longest window above, bar the day-long ones; rows older than this are garbage. */
export const MAX_WINDOW_MS = 60 * MIN;
/** Day-long buckets (key prefixes), purged after DAY_WINDOW_MS instead. */
export const DAY_WINDOW_MS = 24 * 60 * MIN;
export const DAY_BUCKETS: readonly string[] = [RULES.turnPerDevice.name];

/**
 * Keys this isolate has already seen over their limit, with the end of that window.
 * A key found here is refused without touching D1, so a flood that is already being
 * refused costs no further D1 writes in this isolate (review of F-08: every request
 * used to write, even the refused ones). Bounded; cleared wholesale when full.
 */
const blockedUntil = new Map<string, number>();
const MAX_BLOCKED_KEYS = 10_000;

function retryAfter(windowEnd: number, now: number): HttpError {
  const retry = Math.max(1, Math.ceil((windowEnd - now) / 1000));
  return new HttpError(429, "rate_limited", "Too many requests", { "Retry-After": String(retry) });
}

function remember(key: string, windowEnd: number) {
  if (blockedUntil.size >= MAX_BLOCKED_KEYS) blockedUntil.clear();
  blockedUntil.set(key, windowEnd);
}

/** Throws 429 (with Retry-After) once `id` has used up `rule` in the current window. */
export async function rateLimit(env: Env, rule: RateRule, id: string, now = Date.now()): Promise<void> {
  return rateLimitAll(env, [[rule, id]], now);
}

/**
 * Checks several (rule, id) pairs with at most one D1 round trip. Throws 429 if any of
 * them is over its limit. Fails open if D1 errors: a D1 hiccup must not lock every
 * device out (it is logged so it shows up).
 */
export async function rateLimitAll(env: Env, checks: ReadonlyArray<readonly [RateRule, string]>, now = Date.now()): Promise<void> {
  const items = checks.map(([rule, id]) => {
    const windowStart = now - (now % rule.windowMs);
    return { key: `${rule.name}:${id}`, rule, windowStart, windowEnd: windowStart + rule.windowMs };
  });
  for (const it of items) {
    const until = blockedUntil.get(it.key);
    if (until !== undefined) {
      if (until > now) throw retryAfter(until, now);
      blockedUntil.delete(it.key);
    }
  }
  let counts: number[];
  try {
    counts = await bumpRateLimits(env.DB, items.map((it) => ({ key: it.key, windowStart: it.windowStart })));
  } catch (e) {
    console.error("rate limit store failed", e);
    return;
  }
  let worst: number | undefined;
  items.forEach((it, i) => {
    if ((counts[i] ?? 0) > it.rule.limit) {
      remember(it.key, it.windowEnd);
      worst = Math.max(worst ?? 0, it.windowEnd);
    }
  });
  if (worst !== undefined) throw retryAfter(worst, now);
}

/** Whether `id` still has room under `rule` (counts this call). Never throws; fails open. */
export async function underLimit(env: Env, rule: RateRule, id: string, now = Date.now()): Promise<boolean> {
  try {
    await rateLimit(env, rule, id, now);
    return true;
  } catch (e) {
    if (e instanceof HttpError && e.status === 429) return false;
    throw e;
  }
}

/** Test hook: forget what this isolate learned. */
export function resetRateLimitCache() {
  blockedUntil.clear();
}

/**
 * Rate-limit identity for the caller's IP. IPv6 is keyed by its /64, since one host
 * usually owns a whole /64 and could otherwise rotate addresses for free.
 */
export function clientIp(req: Request): string {
  const ip = (req.headers.get("CF-Connecting-IP") ?? "").trim();
  if (!ip) return "unknown";
  if (!ip.includes(":")) return ip;
  if (ip.includes(".")) return ip.slice(ip.lastIndexOf(":") + 1); // IPv4-mapped (::ffff:a.b.c.d)
  return `${ipv6Groups(ip).slice(0, 4).join(":")}::/64`;
}

/** Expands an IPv6 address into its 8 hextets (lowercase, no leading zeros). */
function ipv6Groups(ip: string): string[] {
  const [head = "", tail] = ip.toLowerCase().split("::", 2) as [string, string | undefined];
  const h = head ? head.split(":") : [];
  const t = tail ? tail.split(":") : [];
  const fill = tail === undefined ? [] : Array<string>(Math.max(0, 8 - h.length - t.length)).fill("0");
  return [...h, ...fill, ...t].map((g) => (g.replace(/^0+(?=.)/, "") || "0"));
}
