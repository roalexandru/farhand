// Farhand signaling + account Worker. See protocol/README.md §2 for the API.
import type { Env } from "./env";
import { HttpError, errorResponse, json, preflight, readJson, str } from "./http";
import { bearerFrom, issueChallenge, issueToken, verifyToken, type TokenRequest } from "./auth";
import { DEVICE_ID_RE, deviceIdFor, hex, randomBytes, unb64url } from "./crypto";
import {
  addPairing, clientsForHost, devicesForUser, getDevice, hostsForClient, isPaired, linkAppleUser, revokePairing,
} from "./db";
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
    try {
      return await route(req, env);
    } catch (e) {
      return errorResponse(e);
    }
  },
} satisfies ExportedHandler<Env>;

async function route(req: Request, env: Env): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname;
  if (req.method === "OPTIONS") return preflight();

  if (path === "/.well-known/apple-app-site-association") return aasa(env);
  if (path === "/pair" || path === "/pair/") return pairLandingPage();
  if (path === "/appcast.xml" || path.startsWith("/downloads/")) return updateFile(env, path.slice(1));
  if (!path.startsWith("/api/v1/")) throw new HttpError(404, "not_found");
  const p = path.slice("/api/v1".length);
  const m = req.method;

  if (m === "GET" && p === "/health") return json({ ok: true, time_ms: Date.now() });
  if (m === "POST" && p === "/auth/challenge") return json(await issueChallenge(env));
  if (m === "POST" && p === "/auth/token") return json(await issueToken(env, await readJson<TokenRequest>(req)));

  // Everything below requires a device token.
  const me = await verifyToken(env, bearerFrom(req));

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
    const body = await readJson<Record<string, unknown>>(req);
    const clientId = str(body.client_device_id, "client_device_id", 32);
    if (!DEVICE_ID_RE.test(clientId) || clientId === me) throw new HttpError(400, "bad_request", "client_device_id");
    const client = await getDevice(env.DB, clientId);
    if (!client) throw new HttpError(404, "unknown_client", "client has never authenticated");
    // The host vouches for the exact key it verified during pairing; it must match what the server has.
    if (body.client_ed25519_public !== undefined) {
      const claimed = str(body.client_ed25519_public, "client_ed25519_public", 64);
      let raw: Uint8Array;
      try { raw = unb64url(claimed); } catch { throw new HttpError(400, "bad_request", "client_ed25519_public"); }
      if ((await deviceIdFor(raw)) !== clientId || claimed !== client.ed25519_public) throw new HttpError(409, "key_mismatch");
    }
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
    const d = await getDevice(env.DB, me);
    const { servers, ttl } = await iceServers(env);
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

function aasa(env: Env): Response {
  const team = env.APPLE_TEAM_ID || "TEAMID";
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

function pairLandingPage(): Response {
  // The pairing secret lives in the URL fragment and never reaches this server.
  const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Pair with Farhand</title><style>
body{margin:0;min-height:100vh;display:grid;place-items:center;background:#0B0D10;color:#E6E8EB;font:16px -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif}
main{max-width:340px;padding:32px;background:#16191E;border-radius:20px;text-align:center}
h1{font-size:22px;margin:0 0 8px}p{color:#9AA1AB;line-height:1.45}a{display:inline-block;margin-top:12px;padding:12px 20px;border-radius:12px;background:#2DD4BF;color:#0B0D10;text-decoration:none;font-weight:600}
</style></head><body><main><h1>Pair with Farhand</h1><p>Open this link on an iPhone or Mac with Farhand installed, or scan the code from inside the Farhand app.</p>
<a id="open" href="#">Open in Farhand</a></main>
<script>document.getElementById("open").href="farhand://pair"+location.hash;</script></body></html>`;
  return new Response(html, { headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } });
}

/** Sparkle feed + release ZIPs from the optional UPDATES R2 bucket. */
async function updateFile(env: Env, key: string): Promise<Response> {
  if (!env.UPDATES || key.includes("..")) throw new HttpError(404, "not_found");
  const obj = await env.UPDATES.get(key);
  if (!obj) throw new HttpError(404, "not_found");
  const type = key.endsWith(".xml") ? "application/xml" : key.endsWith(".zip") ? "application/zip" : "application/octet-stream";
  return new Response(obj.body, {
    headers: { "content-type": type, "cache-control": key.endsWith(".xml") ? "max-age=300" : "max-age=86400", etag: obj.httpEtag },
  });
}
