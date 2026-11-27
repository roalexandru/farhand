// Farhand signaling + account Worker. See protocol/README.md §2 for the API.
import type { Env } from "./env";
import { HttpError, errorResponse, json, methodNotAllowed, preflight, readJson, str, withSecurityHeaders } from "./http";
import { bearerFrom, issueChallenge, issueToken, verifyToken, type TokenRequest } from "./auth";
import { DEVICE_ID_RE, deviceIdFor, hex, randomBytes, unb64url } from "./crypto";
import {
  addPairing, clientsForHost, devicesForUser, getDevice, hasActivePairing, hostsForClient, isPaired, linkAppleUser,
  purgeAbuseState, revokePairing,
} from "./db";
import { MAX_WINDOW_MS, RULES, clientIp, rateLimit, rateLimitAll, underLimit } from "./ratelimit";
import { iceServers } from "./turn";
import { fetchAppleJwks, verifyAppleIdentityToken } from "./apple";
import { KickReason } from "./gen/farhand/v1/signaling_pb";
import { Platform } from "./gen/farhand/v1/common_pb";

export { HostRoom } from "./room";

const PLATFORM_NUM: Record<string, Platform> = {
  PLATFORM_MACOS: Platform.MACOS,
  PLATFORM_IOS: Platform.IOS,
  PLATFORM_WINDOWS: Platform.WINDOWS,
  PLATFORM_WEB: Platform.WEB,
};

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    let res: Response;
    try {
      res = await route(req, env);
    } catch (e) {
      res = errorResponse(e);
    }
    return withSecurityHeaders(res);
  },
  /** Cron trigger: drop expired challenge ids and stale rate-limit windows. */
  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    const now = Date.now();
    await purgeAbuseState(env.DB, now, now - MAX_WINDOW_MS);
  },
} satisfies ExportedHandler<Env>;

/** API paths and the methods each accepts. Anything else under /api/v1 is a 404. */
const API_ROUTES: ReadonlyArray<readonly [RegExp, readonly string[]]> = [
  [/^\/health$/, ["GET"]],
  [/^\/auth\/(challenge|token|apple)$/, ["POST"]],
  [/^\/rooms\/[0-9a-f]{32}\/ws$/, ["GET"]],
  [/^\/(me|hosts|ice)$/, ["GET"]],
  [/^\/pairings$/, ["GET", "POST"]],
  [/^\/pairings\/[0-9a-f]{32}$/, ["DELETE"]],
];
const PAGE_METHODS = ["GET", "HEAD"] as const;

async function route(req: Request, env: Env): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname;
  const m = req.method;
  if (m === "OPTIONS") return preflight();

  // Public pages: GET/HEAD only (F-36).
  const page = publicPage(path);
  if (page) {
    if (m !== "GET" && m !== "HEAD") throw methodNotAllowed(PAGE_METHODS);
    const res = await page(env);
    return m === "HEAD" ? new Response(null, res) : res;
  }

  if (!path.startsWith("/api/v1/")) throw new HttpError(404, "not_found");
  const p = path.slice("/api/v1".length);
  const allowed = API_ROUTES.find(([re]) => re.test(p))?.[1];
  if (!allowed) throw new HttpError(404, "not_found");
  if (!allowed.includes(m)) throw methodNotAllowed(allowed);
  const ip = clientIp(req);

  if (p === "/health") return json({ ok: true, time_ms: Date.now() });
  if (p === "/auth/challenge") {
    await rateLimit(env, RULES.authPerIp, ip);
    return json(await issueChallenge(env));
  }
  if (p === "/auth/token") {
    await rateLimit(env, RULES.authPerIp, ip);
    return json(await issueToken(env, await readJson<TokenRequest>(req), Date.now(), ip));
  }

  // Everything below requires a device token. The token is checked first: it is an
  // HMAC, no I/O, so a flood of bad tokens costs no D1 writes. Valid callers are then
  // counted per IP and per device in a single D1 round trip.
  const me = await verifyToken(env, bearerFrom(req));
  await rateLimitAll(env, [[RULES.apiPerIp, ip], [RULES.apiPerDevice, me]]);

  const room = p.match(/^\/rooms\/([0-9a-f]{32})\/ws$/);
  if (m === "GET" && room) return joinRoom(req, env, me, room[1]!);

  if (m === "GET" && p === "/me") {
    const d = await getDevice(env.DB, me);
    if (!d) throw new HttpError(401, "unknown_device");
    const devices = d.user_id ? await devicesForUser(env.DB, d.user_id) : [];
    return json({
      device_id: d.id, name: d.name, platform: d.platform, user_id: d.user_id,
      account_devices: devices.map((x) => ({ device_id: x.id, name: x.name, platform: x.platform, online: !!x.online, last_seen_ms: x.last_seen_at })),
    });
  }

  if (m === "GET" && p === "/hosts") {
    const hosts = await hostsForClient(env.DB, me);
    return json({
      hosts: hosts.map((h) => ({
        device_id: h.id, name: h.name, platform: h.platform, online: !!h.online, last_seen_ms: h.last_seen_at,
        ed25519_public: h.ed25519_public, x25519_public: h.x25519_public,
      })),
    });
  }

  if (m === "GET" && p === "/pairings") {
    const clients = await clientsForHost(env.DB, me);
    return json({
      clients: clients.map((c) => ({ device_id: c.id, name: c.name, platform: c.platform, paired_at_ms: c.paired_at, last_seen_ms: c.last_seen_at })),
    });
  }

  if (m === "POST" && p === "/pairings") {
    await rateLimit(env, RULES.pairPerDevice, me);
    const body = await readJson<Record<string, unknown>>(req);
    const clientId = str(body.client_device_id, "client_device_id", 32);
    if (!DEVICE_ID_RE.test(clientId) || clientId === me) throw new HttpError(400, "bad_request", "client_device_id");
    // The host vouches for the exact key it verified during pairing; it must match what
    // the server has. Mandatory (F-23): a caller that never saw the client's key can't
    // create a pairing to it.
    const claimed = str(body.client_ed25519_public, "client_ed25519_public", 64);
    const client = await getDevice(env.DB, clientId);
    if (!client) throw new HttpError(404, "unknown_client", "client has never authenticated");
    let raw: Uint8Array;
    try { raw = unb64url(claimed); } catch { throw new HttpError(400, "bad_request", "client_ed25519_public"); }
    if ((await deviceIdFor(raw)) !== clientId || claimed !== client.ed25519_public) throw new HttpError(409, "key_mismatch");
    await addPairing(env.DB, me, clientId, Date.now());
    return json({ ok: true });
  }

  const del = p.match(/^\/pairings\/([0-9a-f]{32})$/);
  if (m === "DELETE" && del) {
    const clientId = del[1]!;
    const changed = await revokePairing(env.DB, me, clientId, Date.now());
    // Drop any live socket of the revoked client right away.
    const stub = env.ROOMS.get(env.ROOMS.idFromName(me));
    await stub.fetch("https://room/kick", { method: "POST", body: JSON.stringify({ deviceId: clientId, reason: KickReason.REVOKED }) });
    return json({ ok: true, revoked: changed });
  }

  if (m === "GET" && p === "/ice") {
    await rateLimit(env, RULES.icePerDevice, me);
    const d = await getDevice(env.DB, me);
    // TURN relay costs money: only devices with an active pairing (as host or client) get
    // credentials (F-07). Freshly registered or fully revoked devices get STUN only.
    // Pairings are self-service (anyone can register two devices and pair them), so
    // TURN is also capped per client IP; past the cap the answer is STUN-only.
    const paired = (await hasActivePairing(env.DB, me)) && (await underLimit(env, RULES.turnPerIp, ip));
    const { servers, ttl } = await iceServers(env, paired);
    const forceRelay = env.FORCE_RELAY === "true" || !!d?.force_relay || url.searchParams.get("force_relay") === "1";
    return json({ ice_servers: servers, force_relay: forceRelay, ttl_seconds: ttl });
  }

  if (m === "POST" && p === "/auth/apple") {
    const body = await readJson<Record<string, unknown>>(req, 8 * 1024);
    const token = str(body.identity_token, "identity_token", 4096);
    const audiences = (env.APPLE_AUDIENCES ?? "").split(",").map((s) => s.trim()).filter(Boolean);
    const keys = await fetchAppleJwks(env.APPLE_JWKS_URL ?? "https://appleid.apple.com/auth/keys");
    const claims = await verifyAppleIdentityToken(token, { keys, audiences });
    const userId = await linkAppleUser(env.DB, me, claims.sub, claims.email ?? null, hex(randomBytes(16)), Date.now());
    return json({ user_id: userId });
  }

  throw new HttpError(404, "not_found");
}

async function joinRoom(req: Request, env: Env, me: string, hostId: string): Promise<Response> {
  if (req.headers.get("Upgrade")?.toLowerCase() !== "websocket") throw new HttpError(426, "expected_websocket");
  const device = await getDevice(env.DB, me);
  if (!device) throw new HttpError(401, "unknown_device");
  let role: "host" | "client" | "guest";
  if (me === hostId) role = "host";
  else if (await isPaired(env.DB, hostId, me)) role = "client";
  else role = "guest"; // the room accepts guests only while the host has a pairing window open

  const headers = new Headers(req.headers);
  headers.set("X-Farhand-Device", me);
  headers.set("X-Farhand-Host", hostId);
  headers.set("X-Farhand-Role", role);
  headers.set("X-Farhand-Name", device.name);
  headers.set("X-Farhand-Platform", String(PLATFORM_NUM[device.platform] ?? Platform.UNSPECIFIED));
  const stub = env.ROOMS.get(env.ROOMS.idFromName(hostId));
  return stub.fetch(new Request("https://room/ws", { headers }));
}

/** The handler for a public (non-API) path, if `path` is one. */
function publicPage(path: string): ((env: Env) => Promise<Response> | Response) | null {
  if (path === "/.well-known/apple-app-site-association") return aasa;
  if (path === "/pair" || path === "/pair/") return pairLandingPage;
  if (path === "/appcast.xml" || path.startsWith("/downloads/")) return (env) => updateFile(env, path.slice(1));
  return null;
}

function aasa(env: Env): Response {
  // Without a real team id the file would name an app nobody owns; serve nothing instead.
  const team = env.APPLE_TEAM_ID;
  if (!team) throw new HttpError(404, "not_found");
  return json(
    {
      applinks: {
        details: [{ appIDs: [`${team}.ai.pmnotes.farhand.ios`, `${team}.ai.pmnotes.farhand.mac`], components: [{ "/": "/pair*" }] }],
      },
    },
    200,
    { "Cache-Control": "public, max-age=3600" },
  );
}

// Styles for /pair, allowed by hash so the page's CSP can stay at default-src 'none'.
const PAIR_STYLE = `body{margin:0;min-height:100vh;display:grid;place-items:center;background:#0B0D10;color:#E6E8EB;font:16px -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif}
main{max-width:340px;padding:32px;background:#16191E;border-radius:20px;text-align:center}
h1{font-size:22px;margin:0 0 8px}p{color:#9AA1AB;line-height:1.45}`;
let pairStyleHash: Promise<string> | undefined;

/**
 * QR landing page, shown only when the universal link did not open the app (F-04).
 * The invite secret is in the URL fragment. The page runs no script at all (CSP
 * default-src 'none', no script-src), so nothing served here can read the fragment,
 * and it does not hand off to the farhand:// scheme, which any app can register.
 */
async function pairLandingPage(): Promise<Response> {
  pairStyleHash ??= crypto.subtle
    .digest("SHA-256", new TextEncoder().encode(PAIR_STYLE))
    .then((d) => btoa(String.fromCharCode(...new Uint8Array(d))));
  const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer"><title>Pair with Farhand</title><style>${PAIR_STYLE}</style></head>
<body><main><h1>Pair with Farhand</h1><p>To pair, open the Farhand app on your iPhone and scan the code shown on your Mac. If Farhand is installed, opening this link on your iPhone also opens the app.</p></main></body></html>`;
  return new Response(html, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Content-Security-Policy": `default-src 'none'; style-src 'sha256-${await pairStyleHash}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    },
  });
}

/** Sparkle feed + release ZIPs from the optional UPDATES R2 bucket. */
async function updateFile(env: Env, key: string): Promise<Response> {
  if (!env.UPDATES || key.includes("..")) throw new HttpError(404, "not_found");
  if (key === "downloads/latest.dmg") return latestDmg(env.UPDATES);
  const obj = await env.UPDATES.get(key);
  if (!obj) throw new HttpError(404, "not_found");
  const type = UPDATE_TYPES[key.slice(key.lastIndexOf(".") + 1)] ?? "application/octet-stream";
  // Feeds and the release list change with every release; versioned archives never do.
  const listing = key.endsWith(".xml") || key.endsWith(".json");
  return new Response(obj.body, {
    headers: { "content-type": type, "x-content-type-options": "nosniff", "cache-control": listing ? "max-age=300" : "max-age=86400", etag: obj.httpEtag },
  });
}

const UPDATE_TYPES: Record<string, string> = {
  xml: "application/xml",
  json: "application/json",
  zip: "application/zip",
  dmg: "application/x-apple-diskimage",
};

/** Redirects to the newest DMG named in downloads/releases.json (written by release-mac.sh). */
async function latestDmg(bucket: R2Bucket): Promise<Response> {
  const list = await bucket.get("downloads/releases.json");
  if (!list) throw new HttpError(404, "not_found");
  let dmg: unknown;
  try {
    dmg = ((await list.json()) as { releases?: Array<{ dmg?: unknown }> }).releases?.[0]?.dmg;
  } catch {
    throw new HttpError(404, "not_found");
  }
  // Only a plain file name, so the redirect can never leave /downloads/.
  if (typeof dmg !== "string" || !/^[A-Za-z0-9._-]+\.dmg$/.test(dmg) || dmg === "latest.dmg") throw new HttpError(404, "not_found");
  return new Response(null, { status: 302, headers: { location: `/downloads/${dmg}`, "cache-control": "no-store" } });
}
