// /admin: the private telemetry dashboard (docs/telemetry.md "Dashboard and alerts").
// Protected by Cloudflare Access: every request must carry a valid Cf-Access-Jwt-Assertion
// (RS256, signed by the team's Access keys, aud = ACCESS_AUD). Without ACCESS_TEAM_DOMAIN
// and ACCESS_AUD every /admin path is a 404 (fail closed). Mutations also need a
// same-origin request. Responses never carry CORS headers.
import type { Env } from "./env";
import { HttpError } from "./http";
import { unb64url } from "./crypto";
import type { ReqMeta } from "./analytics";
import { normalizeBlockValue, resetBlockCache, securityLog, type SecurityEvent } from "./security";
import { activity, blocks, cost, funnel, quality, securityEvents, stability, users } from "./stats";
import { clientColumns } from "./telemetry";
import { ADMIN_CSS, ADMIN_HTML, ADMIN_JS } from "./admin-ui";
import { overview } from "./overview";

interface Jwk { kid: string; kty: string; n: string; e: string; alg?: string }
interface AccessClaims { aud?: string | string[]; exp?: number; nbf?: number; iss?: string; email?: string; sub?: string; type?: string }

const CERTS_TTL_MS = 60 * 60 * 1000;
const CERTS_REFRESH_MIN_MS = 60 * 1000;
const certCache = new Map<string, { at: number; keys: Jwk[] }>();

export function resetAccessCertCache() {
  certCache.clear();
}

async function accessKeys(url: string, now: number, force = false): Promise<Jwk[]> {
  const hit = certCache.get(url);
  if (hit && (now - hit.at < (force ? CERTS_REFRESH_MIN_MS : CERTS_TTL_MS))) return hit.keys;
  const res = await fetch(url);
  if (!res.ok) throw new HttpError(503, "access_unavailable");
  const body = (await res.json()) as { keys?: Jwk[] };
  const keys = Array.isArray(body.keys) ? body.keys : [];
  certCache.set(url, { at: now, keys });
  return keys;
}

/** Verifies a Cloudflare Access JWT. Throws 403 on any problem. */
export async function verifyAccessJwt(token: string, env: Env, now = Date.now()): Promise<AccessClaims> {
  const team = env.ACCESS_TEAM_DOMAIN!;
  const deny = (why: string) => new HttpError(403, "forbidden", why);
  const parts = token.split(".");
  if (parts.length !== 3) throw deny("malformed");
  const [h, p, s] = parts as [string, string, string];
  let header: { alg?: string; kid?: string };
  let claims: AccessClaims;
  let sig: Uint8Array;
  try {
    header = JSON.parse(new TextDecoder().decode(unb64url(h)));
    claims = JSON.parse(new TextDecoder().decode(unb64url(p)));
    sig = unb64url(s);
  } catch {
    throw deny("malformed");
  }
  if (header.alg !== "RS256" || typeof header.kid !== "string") throw deny("alg");
  const url = env.ACCESS_CERTS_URL || `https://${team}/cdn-cgi/access/certs`;
  let jwk = (await accessKeys(url, now)).find((k) => k.kid === header.kid);
  if (!jwk) jwk = (await accessKeys(url, now, true)).find((k) => k.kid === header.kid); // key rotation
  if (!jwk || jwk.kty !== "RSA") throw deny("unknown key");
  const key = await crypto.subtle.importKey(
    "jwk", { kty: "RSA", n: jwk.n, e: jwk.e, alg: "RS256", ext: true },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"],
  );
  if (!(await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, sig, new TextEncoder().encode(`${h}.${p}`)))) throw deny("signature");
  const aud = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
  if (!env.ACCESS_AUD || !aud.includes(env.ACCESS_AUD)) throw deny("audience");
  if (claims.iss !== `https://${team}`) throw deny("issuer");
  if (typeof claims.exp !== "number" || claims.exp * 1000 <= now) throw deny("expired");
  if (typeof claims.nbf === "number" && claims.nbf * 1000 > now + 60_000) throw deny("not yet valid");
  return claims;
}

function adminJson(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

function asset(body: string, type: string): Response {
  return new Response(body, { headers: { "Content-Type": type, "Cache-Control": "no-store" } });
}

function sameOrigin(req: Request): boolean {
  const origin = req.headers.get("Origin");
  const site = req.headers.get("Sec-Fetch-Site");
  if (site && site !== "same-origin") return false;
  return origin === new URL(req.url).origin;
}

export async function handleAdmin(req: Request, env: Env, meta: ReqMeta): Promise<Response> {
  // Fail closed: no Access configuration, no dashboard (indistinguishable from any unknown path).
  if (!env.ACCESS_TEAM_DOMAIN || !env.ACCESS_AUD) throw new HttpError(404, "not_found");
  const token = req.headers.get("Cf-Access-Jwt-Assertion");
  if (!token) throw new HttpError(403, "forbidden");
  const claims = await verifyAccessJwt(token, env);
  const who = (claims.email ?? claims.sub ?? "unknown").slice(0, 128);

  const url = new URL(req.url);
  const path = url.pathname;
  const m = req.method;
  const now = Date.now();

  if (m === "GET") {
    if (path === "/admin" || path === "/admin/") {
      const origin = url.origin;
      return new Response(ADMIN_HTML, {
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Cache-Control": "no-store",
          "Content-Security-Policy": `default-src 'none'; script-src ${origin}/admin/app.js; style-src ${origin}/admin/app.css; connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
        },
      });
    }
    if (path === "/admin/app.js") return asset(ADMIN_JS, "text/javascript; charset=utf-8");
    if (path === "/admin/app.css") return asset(ADMIN_CSS, "text/css; charset=utf-8");
    switch (path) {
      case "/admin/api/whoami": return adminJson({ email: who, ae_sql: !!(env.CF_ACCOUNT_ID && env.CF_ANALYTICS_TOKEN), analytics_engine: !!env.EVENTS, salt: !!env.TELEMETRY_SALT, alerts: !!(env.ALERT_EMAIL && env.ALERT_FROM && env.ALERT_TO) });
      case "/admin/api/overview": return adminJson(await overview(env, now));
      case "/admin/api/users": return adminJson(await users(env.DB, now));
      case "/admin/api/funnel": return adminJson(await funnel(env.DB, now, clampInt(url.searchParams.get("days"), 30, 1, 90)));
      case "/admin/api/activity": return adminJson(await activity(env.DB, now));
      case "/admin/api/quality": return adminJson(await quality(env.DB, now, clampInt(url.searchParams.get("days"), 7, 1, 30)));
      case "/admin/api/cost": return adminJson(await cost(env.DB, now));
      case "/admin/api/stability": return adminJson(await stability(env.DB, now));
      case "/admin/api/security": return adminJson(await securityEvents(env.DB, {
        ip: url.searchParams.get("ip")?.trim() || undefined,
        asn: url.searchParams.get("asn")?.trim().replace(/^AS/i, "") || undefined,
        device: url.searchParams.get("device")?.trim() || undefined,
        event: url.searchParams.get("event")?.trim() || undefined,
        limit: clampInt(url.searchParams.get("limit"), 200, 1, 1000),
      }));
      case "/admin/api/blocks": return adminJson(await blocks(env.DB));
      case "/admin/api/ae-quality": return adminJson(await aeQuality(env, clampInt(url.searchParams.get("days"), 7, 1, 30)));
    }
    throw new HttpError(404, "not_found");
  }

  if (path === "/admin/api/blocks" || /^\/admin\/api\/blocks\/\d+$/.test(path)) {
    if (!sameOrigin(req)) throw new HttpError(403, "cross_origin");
    const logAdmin = (event: SecurityEvent, outcome: string, detail: string) =>
      securityLog(env, meta, { event, outcome, detail: `${detail} by ${who}` }, now);
    if (m === "POST" && path === "/admin/api/blocks") {
      if (!(req.headers.get("Content-Type") ?? "").startsWith("application/json")) throw new HttpError(415, "unsupported_media_type");
      let body: Record<string, unknown>;
      try { body = (await req.json()) as Record<string, unknown>; } catch { throw new HttpError(400, "bad_json"); }
      const kind = typeof body.kind === "string" ? body.kind : "";
      const value = normalizeBlockValue(kind, typeof body.value === "string" ? body.value : "");
      if (!value) throw new HttpError(400, "bad_request", "kind/value");
      const reason = typeof body.reason === "string" ? body.reason.slice(0, 200) : "";
      const hours = typeof body.hours === "number" && Number.isFinite(body.hours) && body.hours > 0 ? Math.min(body.hours, 24 * 3650) : null;
      const until = hours === null ? null : now + Math.round(hours * 3600_000);
      const r = await env.DB.prepare(`INSERT INTO blocked_networks (kind, value, reason, created_at, until, auto) VALUES (?1, ?2, ?3, ?4, ?5, 0) RETURNING id`)
        .bind(kind, value, reason, now, until).first<{ id: number }>();
      resetBlockCache();
      await logAdmin("admin_block_add", kind, `${kind}:${value}${until ? ` until ${new Date(until).toISOString()}` : ""}`);
      return adminJson({ id: r?.id, kind, value, until }, 201);
    }
    const del = path.match(/^\/admin\/api\/blocks\/(\d+)$/);
    if (m === "DELETE" && del) {
      const row = await env.DB.prepare(`DELETE FROM blocked_networks WHERE id = ?1 RETURNING kind, value`).bind(Number(del[1])).first<{ kind: string; value: string }>();
      if (!row) throw new HttpError(404, "not_found");
      resetBlockCache();
      await logAdmin("admin_block_remove", row.kind, `${row.kind}:${row.value}`);
      return adminJson({ ok: true });
    }
  }
  throw new HttpError(404, "not_found");
}

function clampInt(v: string | null, dflt: number, min: number, max: number): number {
  const n = Number(v);
  if (!v || !Number.isFinite(n)) return dflt;
  return Math.min(max, Math.max(min, Math.floor(n)));
}

/** Exact (sample-weighted) percentiles from Analytics Engine SQL, when an API token is configured. */
async function aeQuality(env: Env, days: number) {
  if (!env.CF_ACCOUNT_ID || !env.CF_ANALYTICS_TOKEN) {
    return { available: false, reason: "Set CF_ACCOUNT_ID and CF_ANALYTICS_TOKEN (Account Analytics: Read) as Worker secrets to query Analytics Engine SQL." };
  }
  const c = clientColumns("session_quality");
  const base = env.CF_API_BASE ?? "https://api.cloudflare.com/client/v4";
  const metrics = { first_frame_ms: c.first_frame_ms!, rtt_p50_ms: c.rtt_p50_ms!, fps_p50: c.fps_p50! };
  const out: Record<string, unknown> = {};
  for (const [name, col] of Object.entries(metrics)) {
    const sql = `SELECT ${c.path} AS path, quantileWeighted(0.5, ${col}, _sample_interval) AS p50, quantileWeighted(0.95, ${col}, _sample_interval) AS p95, SUM(_sample_interval) AS n
      FROM farhand_events WHERE blob1 = 'session_quality' AND ${c.role} != 'host' AND ${col} >= 0 AND timestamp > NOW() - INTERVAL '${days}' DAY
      GROUP BY path ORDER BY path FORMAT JSON`;
    const res = await fetch(`${base}/accounts/${env.CF_ACCOUNT_ID}/analytics_engine/sql`, {
      method: "POST", headers: { Authorization: `Bearer ${env.CF_ANALYTICS_TOKEN}` }, body: sql,
    });
    if (!res.ok) return { available: true, error: `Analytics Engine SQL answered ${res.status}` };
    out[name] = ((await res.json()) as { data?: unknown[] }).data ?? [];
  }
  return { available: true, days, ...out };
}
