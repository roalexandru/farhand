// Farhand signaling + account Worker. See protocol/README.md §2 for the API.
import type { Env } from "./env";
import { HttpError, errorResponse, json, methodNotAllowed, preflight, readJson, str, withSecurityHeaders, withoutCors } from "./http";
import { bearerFrom, checkChallenge, issueChallenge, issueToken, verifyToken, type TokenInfo, type TokenRequest } from "./auth";
import { DEVICE_ID_RE, deviceIdFor, hex, randomBytes, unb64url } from "./crypto";
import {
  activeHostIdsOf, addPairing, clientsForHost, consumeChallenge, deleteDevices, deleteUserOf, devicesForUser, getDevice,
  hasActivePairing, hostsForClient, linkAppleUser, pairingState, purgeAbuseState, purgeRevokedPairings, revokePairing,
  staleDeviceIds, unlinkAppleUser,
} from "./db";
import { DAY_BUCKETS, DAY_WINDOW_MS, MAX_WINDOW_MS, RULES, clientIp, rateLimit, rateLimitAll, underLimit } from "./ratelimit";
import { iceServers } from "./turn";
import { appleNonce, fetchAppleJwks, verifyAppleIdentityToken } from "./apple";
import { KickReason } from "./gen/farhand/v1/signaling_pb";
import { Platform } from "./gen/farhand/v1/common_pb";
import {
  APP_VERSION_RE, aidFor, bumpCounters, purgeTestDeviceDays, counter, forgetDevice, geoOf, noteActive, platformName, productCtx, releasedVersion, requestMeta, serverEvent, type ReqMeta,
} from "./analytics";
import { autoBlock, findBlock, noteAuthOk, purgeTelemetry, securityLog } from "./security";
import { handleBatch, handleDiagnostics, handlePreference } from "./telemetry";
import { handleAdmin } from "./admin";
import { handleWebHit } from "./webstats";
import { runAlerts } from "./alerts";

import { notPaired } from "./room";

export { HostRoom } from "./room";
import { DEVICE_PURGE_BATCH, coarseLastSeen } from "./limits";
// Nothing else is exported here: workerd treats every export of the entry module as a handler.

/** Rooms of other hosts that DELETE /device tells to drop the device's sockets. */
const MAX_ROOMS_ON_DELETE = 40;

const PLATFORM_NUM: Record<string, Platform> = {
  PLATFORM_MACOS: Platform.MACOS,
  PLATFORM_IOS: Platform.IOS,
  PLATFORM_WINDOWS: Platform.WINDOWS,
  PLATFORM_WEB: Platform.WEB,
  PLATFORM_ANDROID: Platform.ANDROID,
};

export default {
  async fetch(req: Request, env: Env, ctx?: ExecutionContext): Promise<Response> {
    const meta = requestMeta(req);
    let res: Response;
    try {
      res = await route(req, env, meta, ctx);
    } catch (e) {
      const path = new URL(req.url).pathname;
      if (e instanceof HttpError && e.status === 429 && path.startsWith("/api/v1/")) {
        await securityLog(env, meta, { event: "rate_limited", detail: path.replace(/[0-9a-f]{32}/g, ":id").slice(0, 128) });
      }
      res = errorResponse(e);
      if (path === "/admin" || path.startsWith("/admin/")) res = withoutCors(res);
    }
    return withSecurityHeaders(res);
  },
  /**
   * Hourly cron: drop expired challenge ids and stale rate-limit windows, purge the
   * security log (30 days), crash reports (90 days) and daily totals (400 days),
   * delete devices nobody has seen for 400 days (30 days if they never paired) and
   * pairings revoked 400 days ago, auto-block abusive networks, alerts.
   * Each step is independent, so one failing doesn't skip the others.
   */
  async scheduled(controller: ScheduledController, env: Env): Promise<void> {
    const now = controller.scheduledTime || Date.now();
    await purgeAbuseState(env.DB, now, now - MAX_WINDOW_MS, DAY_BUCKETS, now - DAY_WINDOW_MS);
    try { await purgeTelemetry(env.DB, now); } catch (e) { console.error("telemetry purge failed", e); }
    try { await purgeDevices(env, now); } catch (e) { console.error("device purge failed", e); }
    try { await purgeTestDeviceDays(env, now); } catch (e) { console.error("test device purge failed", e); }
    let blocks: Array<{ ip: string; failures: number }> = [];
    try { blocks = await autoBlock(env, now); } catch (e) { console.error("auto-block failed", e); }
    try { await runAlerts(env, now, blocks); } catch (e) { console.error("alerts failed", e); }
  },
} satisfies ExportedHandler<Env>;

/** API paths and the methods each accepts. Anything else under /api/v1 is a 404. */
const API_ROUTES: ReadonlyArray<readonly [RegExp, readonly string[]]> = [
  [/^\/health$/, ["GET"]],
  [/^\/web\/hit$/, ["POST"]],
  [/^\/auth\/(challenge|token)$/, ["POST"]],
  [/^\/auth\/apple$/, ["POST", "DELETE"]],
  [/^\/account$/, ["DELETE"]],
  [/^\/device$/, ["DELETE"]],
  [/^\/rooms\/[0-9a-f]{32}\/ws$/, ["GET"]],
  [/^\/(me|hosts|ice)$/, ["GET"]],
  [/^\/pairings$/, ["GET", "POST"]],
  [/^\/pairings\/[0-9a-f]{32}$/, ["DELETE"]],
  [/^\/telemetry$/, ["POST"]],
  [/^\/telemetry\/preference$/, ["PUT"]],
  [/^\/telemetry\/diagnostics$/, ["POST"]],
];
const PAGE_METHODS = ["GET", "HEAD"] as const;

async function route(req: Request, env: Env, meta: ReqMeta, ctx?: ExecutionContext): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname;
  const m = req.method;
  // The dashboard, behind Cloudflare Access (404 unless configured). No CORS preflight.
  if (path === "/admin" || path.startsWith("/admin/")) return handleAdmin(req, env, meta);
  if (m === "OPTIONS") return preflight();

  // Public pages: GET/HEAD only (F-36).
  const page = publicPage(path);
  if (page) {
    if (m !== "GET" && m !== "HEAD") throw methodNotAllowed(PAGE_METHODS);
    const res = await page(env, req, meta, ctx);
    return m === "HEAD" ? new Response(null, res) : res;
  }

  if (!path.startsWith("/api/v1/")) throw new HttpError(404, "not_found");
  const block = await findBlock(env, meta);
  if (block) {
    await securityLog(env, meta, { event: "blocked", outcome: block.kind, detail: `${block.kind}:${block.value} ${path.replace(/[0-9a-f]{32}/g, ":id")}` });
    throw new HttpError(403, "blocked");
  }
  const p = path.slice("/api/v1".length);
  const allowed = API_ROUTES.find(([re]) => re.test(p))?.[1];
  if (!allowed) throw new HttpError(404, "not_found");
  if (!allowed.includes(m)) throw methodNotAllowed(allowed);
  const ip = clientIp(req);

  if (p === "/health") return json({ ok: true, time_ms: Date.now() });
  if (p === "/web/hit") {
    await rateLimit(env, RULES.webPerIp, ip);
    return handleWebHit(env, req, meta);
  }
  if (p === "/auth/challenge") {
    await rateLimit(env, RULES.authPerIp, ip);
    return json(await issueChallenge(env));
  }
  if (p === "/auth/token") {
    await rateLimit(env, RULES.authPerIp, ip);
    return json(await tokenWithTelemetry(env, req, meta, ip));
  }

  // Everything below requires a device token. The token is checked first: it is an
  // HMAC, no I/O, so a flood of bad tokens costs no rate-limit writes. Failures go to
  // the security log, which throttles itself per network and isolate, and the failure
  // counter is bumped only for a logged failure, so the flood's D1 writes are capped
  // too. Valid callers are then counted per IP and per device in a single D1 round trip.
  let me: string;
  const bearer = bearerFrom(req);
  try {
    me = await verifyToken(env, bearer);
  } catch (e) {
    if (e instanceof HttpError) {
      // "no_token" (nothing sent) is told apart from a token that failed verification.
      const logged = await securityLog(env, meta, { event: "auth_failed", outcome: bearer ? e.code : "no_token", detail: "bearer" });
      if (logged) await bumpCounters(env.DB, [counter("auth", `fail:${e.code}`)]);
    }
    throw e;
  }
  await rateLimitAll(env, [[RULES.apiPerIp, ip], [RULES.apiPerDevice, me]]);
  await noteActive(env, me, meta);

  if (m === "POST" && p === "/telemetry") {
    await rateLimit(env, RULES.telemetryPerDevice, me);
    return handleBatch(env, req, me, meta);
  }
  if (m === "PUT" && p === "/telemetry/preference") return handlePreference(env, req, me);
  if (m === "POST" && p === "/telemetry/diagnostics") {
    await rateLimit(env, RULES.diagnosticsPerDevice, me);
    return handleDiagnostics(env, req, me);
  }

  const room = p.match(/^\/rooms\/([0-9a-f]{32})\/ws$/);
  if (m === "GET" && room) return joinRoom(req, env, me, room[1]!, meta);

  if (m === "GET" && p === "/me") {
    const d = await getDevice(env.DB, me);
    if (!d) throw new HttpError(401, "unknown_device");
    const devices = d.user_id ? await devicesForUser(env.DB, d.user_id) : [];
    return json({
      device_id: d.id, name: d.name, platform: d.platform, user_id: d.user_id,
      account_devices: devices.map((x) => ({ device_id: x.id, name: x.name, platform: x.platform, online: !!x.online, last_seen_ms: coarseLastSeen(x.last_seen_at) })),
    });
  }

  if (m === "GET" && p === "/hosts") {
    const hosts = await hostsForClient(env.DB, me);
    return json({
      hosts: hosts.map((h) => ({
        device_id: h.id, name: h.name, platform: h.platform, online: !!h.online, last_seen_ms: coarseLastSeen(h.last_seen_at),
        ed25519_public: h.ed25519_public, x25519_public: h.x25519_public,
      })),
    });
  }

  if (m === "GET" && p === "/pairings") {
    const clients = await clientsForHost(env.DB, me);
    return json({
      clients: clients.map((c) => ({ device_id: c.id, name: c.name, platform: c.platform, paired_at_ms: c.paired_at, last_seen_ms: coarseLastSeen(c.last_seen_at) })),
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
    // A token outlives a deleted device row (DELETE /device, the cron) by up to an hour.
    if (!(await getDevice(env.DB, me))) throw new HttpError(401, "unknown_device");
    let raw: Uint8Array;
    try { raw = unb64url(claimed); } catch { throw new HttpError(400, "bad_request", "client_ed25519_public"); }
    if ((await deviceIdFor(raw)) !== clientId || claimed !== client.ed25519_public) throw new HttpError(409, "key_mismatch");
    // The client must have taken part in this host's open pairing window: knowing a
    // device's key isn't enough to pair with it, or to undo its revoke.
    const room = env.ROOMS.get(env.ROOMS.idFromName(me));
    const check = await room.fetch("https://room/took-part", { method: "POST", body: JSON.stringify({ deviceId: clientId }) });
    if (!((await check.json().catch(() => ({}))) as { tookPart?: boolean }).tookPart) throw new HttpError(409, "not_pairing", "the client isn't pairing with this host");
    await addPairing(env.DB, me, clientId, Date.now());
    await pairingCompleted(env, meta, me, clientId);
    return json({ ok: true });
  }

  const del = p.match(/^\/pairings\/([0-9a-f]{32})$/);
  if (m === "DELETE" && del && url.searchParams.get("as") === "client") {
    // A client forgets a host: its side of the pairing goes, and the host can't bring it
    // back without a new pairing the client takes part in.
    const hostId = del[1]!;
    const changed = await revokePairing(env.DB, hostId, me, Date.now());
    await securityLog(env, meta, { event: "revoke", deviceId: me, outcome: changed ? "revoked" : "noop", detail: `host=${hostId} by=client` });
    return json({ ok: true, revoked: changed });
  }
  if (m === "DELETE" && del) {
    const clientId = del[1]!;
    const changed = await revokePairing(env.DB, me, clientId, Date.now());
    // Drop any live socket of the revoked client right away.
    const stub = env.ROOMS.get(env.ROOMS.idFromName(me));
    const kick = await stub.fetch("https://room/kick", { method: "POST", body: JSON.stringify({ deviceId: clientId, reason: KickReason.REVOKED }) });
    const kicked = ((await kick.json().catch(() => ({}))) as { kicked?: number }).kicked ?? 0;
    await securityLog(env, meta, { event: "revoke", deviceId: clientId, outcome: changed ? "revoked" : "noop", detail: `host=${me} kicked=${kicked}` });
    if (changed) {
      await bumpCounters(env.DB, [counter("revoke", "revoked")]);
      serverEvent(env, "revoke", await productCtx(env, clientId), geoOf(meta), ["revoked"]);
    }
    return json({ ok: true, revoked: changed });
  }

  if (m === "GET" && p === "/ice") {
    await rateLimit(env, RULES.icePerDevice, me);
    const d = await getDevice(env.DB, me);
    // TURN relay costs money: only devices with an active pairing (as host or client) get
    // credentials (F-07). Freshly registered or fully revoked devices get STUN only.
    // Pairings are self-service (anyone can register two devices and pair them), so
    // TURN is also capped per client IP and per device and day; past a cap the answer
    // is STUN-only. The `ice turn` counter below is the server's own count of minted
    // credentials: the turn_minted alert reads it, since relayed bytes are only ever
    // reported by the apps (W4). Neither bounds the bytes relayed: that needs a billing
    // alert on the Cloudflare account.
    const paired = (await hasActivePairing(env.DB, me))
      && (await underLimit(env, RULES.turnPerIp, ip)) && (await underLimit(env, RULES.turnPerDevice, me));
    const { servers, ttl } = await iceServers(env, paired);
    const forceRelay = env.FORCE_RELAY === "true" || !!d?.force_relay || url.searchParams.get("force_relay") === "1";
    const turn = servers.some((s) => !!s.username);
    await bumpCounters(env.DB, [counter("ice", turn ? "turn" : "stun")]);
    serverEvent(env, "ice_request", await productCtx(env, me), geoOf(meta), [turn ? "turn" : "stun", forceRelay ? "1" : "0"]);
    return json({ ice_servers: servers, force_relay: forceRelay, ttl_seconds: ttl });
  }

  if (m === "POST" && p === "/auth/apple") {
    let userId: string;
    try {
      const body = await readJson<Record<string, unknown>>(req, 8 * 1024);
      const token = str(body.identity_token, "identity_token", 4096);
      // As for POST /pairings: a deleted device must sign in again before it links a user.
      if (!(await getDevice(env.DB, me))) throw new HttpError(401, "unknown_device");
      // Optional until APPLE_REQUIRE_NONCE: a challenge from POST /auth/challenge binds the
      // identity token to this device and this moment through its nonce (apple.ts
      // appleNonce), so a token captured elsewhere can't be replayed to link another device.
      const challenge = body.challenge === undefined ? null : str(body.challenge, "challenge", 200);
      if (!challenge && env.APPLE_REQUIRE_NONCE === "true") throw new HttpError(400, "nonce_required", "challenge");
      const ch = challenge ? await checkChallenge(env, challenge, Date.now()) : null;
      const audiences = (env.APPLE_AUDIENCES ?? "").split(",").map((s) => s.trim()).filter(Boolean);
      const keys = await fetchAppleJwks(env.APPLE_JWKS_URL ?? "https://appleid.apple.com/auth/keys");
      const claims = await verifyAppleIdentityToken(token, { keys, audiences, ...(challenge ? { nonce: await appleNonce(challenge, me) } : {}) });
      // Single use, like an auth challenge, and only spent by a token that verified.
      if (ch && !(await consumeChallenge(env.DB, ch.id, ch.exp))) throw new HttpError(401, "challenge_used");
      userId = await linkAppleUser(env.DB, me, claims.sub, hex(randomBytes(16)), Date.now());
    } catch (e) {
      await securityLog(env, meta, { event: "apple_link", deviceId: me, outcome: e instanceof HttpError ? e.code : "error" });
      throw e;
    }
    await securityLog(env, meta, { event: "apple_link", deviceId: me, outcome: "ok" });
    serverEvent(env, "auth", await productCtx(env, me), geoOf(meta), ["ok", "apple"]);
    return json({ user_id: userId });
  }

  // Both act on the caller's own device and the user it is linked to; there is no id
  // in the request to point at anyone else's.
  if (m === "DELETE" && p === "/auth/apple") {
    const unlinked = await unlinkAppleUser(env.DB, me);
    await securityLog(env, meta, { event: "apple_unlink", deviceId: me, outcome: unlinked ? "unlinked" : "noop" });
    return json({ ok: true, unlinked });
  }
  if (m === "DELETE" && p === "/account") {
    const devices = await deleteUserOf(env.DB, me);
    await securityLog(env, meta, { event: "apple_unlink", deviceId: me, outcome: devices ? "account_deleted" : "noop", detail: `devices=${devices}` });
    return json({ ok: true, deleted: devices > 0, devices_unlinked: devices });
  }

  // DELETE /account vs DELETE /device:
  //   /account removes the Sign in with Apple user and unlinks every device of that user.
  //            The devices themselves stay registered and keep their pairings.
  //   /device  removes this one device from the server: its row (name, keys, last seen),
  //            every pairing it is part of as host or client, its link to an Apple user
  //            (the user goes only when no other device is left on it, as with
  //            DELETE /auth/apple), its activity and crash rows, and its room. Other
  //            devices of the same user are untouched.
  // The device's key and trust store live on the device; the server can't delete those.
  // Signing in again (POST /auth/token) registers the same device id afresh, unpaired,
  // so an app that means it must stop using the API after this call. The bearer token
  // can't be withdrawn and stays valid until it expires (at most an hour), but without a
  // device row it can't join a room, pair, link an Apple user or read /me.
  if (m === "DELETE" && p === "/device") {
    const existed = !!(await getDevice(env.DB, me));
    // Read before the rows go: the rooms this device can hold a socket in.
    const hostIds = existed ? await activeHostIdsOf(env.DB, me, MAX_ROOMS_ON_DELETE) : [];
    const aid = await aidFor(env, me);
    const gone = await deleteDevices(env.DB, [me], aid ? [aid] : []);
    forgetDevice(me);
    // D1 first, then the sockets, as revoke does: a socket that reconnects finds no row.
    let kicked = 0;
    for (const hostId of hostIds) {
      kicked += await roomCall(env, hostId, "/kick", { deviceId: me, reason: KickReason.REVOKED, forget: true });
    }
    kicked += await roomCall(env, me, "/purge", {});
    // Logged without the device id, so the log doesn't keep the row we just removed.
    await securityLog(env, meta, { event: "device_deleted", outcome: existed ? "deleted" : "noop", detail: `pairings=${gone.pairings} users=${gone.users} kicked=${kicked}` });
    return json({ ok: true, deleted: gone.devices > 0, pairings_removed: gone.pairings, account_deleted: gone.users > 0 });
  }

  throw new HttpError(404, "not_found");
}

/** Calls a HostRoom's internal route; returns how many sockets it closed. Never throws: the D1 rows are already gone. */
async function roomCall(env: Env, hostId: string, path: "/kick" | "/purge", body: unknown): Promise<number> {
  try {
    const res = await env.ROOMS.get(env.ROOMS.idFromName(hostId)).fetch(`https://room${path}`, { method: "POST", body: JSON.stringify(body) });
    return ((await res.json().catch(() => ({}))) as { kicked?: number }).kicked ?? 0;
  } catch (e) {
    console.error("room call failed", path, e);
    return 0;
  }
}

/**
 * Cron retention for devices (F-08, F-37): see `staleDeviceIds` for who goes. A batch
 * per run, oldest first; a backlog drains over the following hours. Their pseudonymous
 * activity rows (`device_days`) stay: with the device row gone nothing stored links
 * them to a device, and removing them would rewrite the cohort history. An explicit
 * DELETE /device does remove them.
 */
async function purgeDevices(env: Env, now: number) {
  await purgeRevokedPairings(env.DB, now);
  const ids = await staleDeviceIds(env.DB, now, DEVICE_PURGE_BATCH);
  if (ids.length === 0) return;
  await deleteDevices(env.DB, ids);
  for (const id of ids) {
    forgetDevice(id);
    await roomCall(env, id, "/purge", {});
  }
}

/** /auth/token plus its telemetry: auth outcome, first registration, security log. */
async function tokenWithTelemetry(env: Env, req: Request, meta: ReqMeta, ip: string) {
  const info: TokenInfo = {};
  let out: Awaited<ReturnType<typeof issueToken>>;
  try {
    out = await issueToken(env, await readJson<TokenRequest>(req), Date.now(), ip, info, meta.asn);
  } catch (e) {
    // 429s are logged as rate_limited by the fetch wrapper.
    if (e instanceof HttpError && e.status !== 429) {
      await securityLog(env, meta, { event: "auth_failed", deviceId: info.deviceId, outcome: e.code, detail: "token" });
      await bumpCounters(env.DB, [counter("auth", `fail:${e.code}`)]);
      serverEvent(env, "auth", null, geoOf(meta), [e.code, "token"], [], { anonymous: true });
    }
    throw e;
  }
  const incs = [counter("auth", "ok")];
  const tele = await productCtx(env, out.device_id);
  if (info.isNew) {
    if (!tele?.test) incs.push(counter("device_registered", platformName(info.platform)));
    await securityLog(env, meta, { event: "device_registered", deviceId: out.device_id, outcome: platformName(info.platform), detail: (info.appVersion ?? "").slice(0, 32) });
    serverEvent(env, "device_registered", tele, geoOf(meta));
  }
  await bumpCounters(env.DB, incs);
  await noteAuthOk(env, meta.ip);
  serverEvent(env, "auth", tele, geoOf(meta), ["ok", "token"]);
  return out;
}

/** POST /pairings succeeded: the host vouched for the client's key. */
async function pairingCompleted(env: Env, meta: ReqMeta, hostId: string, clientId: string) {
  let since = -1;
  try {
    const r = await env.ROOMS.get(env.ROOMS.idFromName(hostId)).fetch("https://room/window");
    const { openedAt } = (await r.json()) as { openedAt?: number };
    if (openedAt) since = Math.max(0, Math.round((Date.now() - openedAt) / 1000));
  } catch { /* the room is optional here */ }
  await securityLog(env, meta, { event: "pair_completed", deviceId: clientId, outcome: "ok", detail: `host=${hostId}` });
  const hostCtx = await productCtx(env, hostId);
  if (!hostCtx?.test) await bumpCounters(env.DB, [counter("pair", "completed")]);
  serverEvent(env, "pair_completed", hostCtx, geoOf(meta), ["host"], [since]);
}

async function joinRoom(req: Request, env: Env, me: string, hostId: string, meta: ReqMeta): Promise<Response> {
  if (req.headers.get("Upgrade")?.toLowerCase() !== "websocket") throw new HttpError(426, "expected_websocket");
  const device = await getDevice(env.DB, me);
  if (!device) throw new HttpError(401, "unknown_device");
  let role: "host" | "client" | "guest";
  if (me === hostId) role = "host";
  else {
    const state = await pairingState(env.DB, hostId, me);
    role = state === "active" ? "client" : "guest"; // the room accepts guests only while the host has a pairing window open
    // A host id nobody registered has no room to join: answer what a real host without
    // an open pairing window answers, without creating a Durable Object for it.
    if (state === null && !(await getDevice(env.DB, hostId))) return notPaired();
    if (state === "revoked") {
      await securityLog(env, meta, { event: "revoked_retry", deviceId: me, outcome: "connect", detail: `host=${hostId}` });
      await bumpCounters(env.DB, [counter("revoke", "retry")]);
      serverEvent(env, "revoke", await productCtx(env, me), geoOf(meta), ["retry"]);
    }
  }
  const tele = await productCtx(env, me);

  const headers = new Headers(req.headers);
  headers.set("X-Farhand-Device", me);
  headers.set("X-Farhand-Host", hostId);
  headers.set("X-Farhand-Role", role);
  headers.set("X-Farhand-Name", device.name);
  headers.set("X-Farhand-Platform", String(PLATFORM_NUM[device.platform] ?? Platform.UNSPECIFIED));
  // Telemetry context for the room (always overwritten, so a client can't supply its own).
  headers.set("X-Farhand-Ip", meta.ip);
  headers.set("X-Farhand-Geo", encodeURIComponent(JSON.stringify(geoOf(meta))));
  headers.set("X-Farhand-Tele", tele ? encodeURIComponent(JSON.stringify(tele)) : "");
  const stub = env.ROOMS.get(env.ROOMS.idFromName(hostId));
  return stub.fetch(new Request("https://room/ws", { headers }));
}

type PageHandler = (env: Env, req: Request, meta: ReqMeta, ctx?: ExecutionContext) => Promise<Response> | Response;

/** The handler for a public (non-API) path, if `path` is one. */
function publicPage(path: string): PageHandler | null {
  if (path === "/.well-known/apple-app-site-association") return aasa;
  if (path === "/.well-known/assetlinks.json") return assetLinks;
  if (path === "/pair" || path === "/pair/") return pairLandingPage;
  if (path === "/appcast.xml" || path.startsWith("/downloads/")) return (env, req, meta, ctx) => updateFile(env, path.slice(1), req, meta, ctx);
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

/**
 * Android App Links for /pair: names the Android app and its signing certificate (ANDROID_CERT_SHA256, the
 * colon-separated SHA-256 that `apksigner verify --print-certs` shows). Without it, nothing is served.
 */
function assetLinks(env: Env): Response {
  const certs = (env.ANDROID_CERT_SHA256 ?? "").split(",").map((c) => c.trim().toUpperCase()).filter((c) => /^([0-9A-F]{2}:){31}[0-9A-F]{2}$/.test(c));
  if (!certs.length) throw new HttpError(404, "not_found");
  return json(
    [{ relation: ["delegate_permission/common.handle_all_urls"], target: { namespace: "android_app", package_name: "ai.pmnotes.farhand.android", sha256_cert_fingerprints: certs } }],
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
<body><main><h1>Pair with Farhand</h1><p>To pair, open the Farhand app on your iPhone and scan the code shown on your Mac. If Farhand is installed, opening this link on your iPhone also opens the app.</p><p>On a Mac, copy this page&rsquo;s address, then in Farhand choose Your Macs, Add Mac, and paste it.</p></main></body></html>`;
  return new Response(html, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Content-Security-Policy": `default-src 'none'; style-src 'sha256-${await pairStyleHash}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    },
  });
}

/** Sparkle feed + release ZIPs from the optional UPDATES R2 bucket. */
async function updateFile(env: Env, key: string, req: Request, meta: ReqMeta, ctx?: ExecutionContext): Promise<Response> {
  if (!env.UPDATES || key.includes("..")) throw new HttpError(404, "not_found");
  const src = new URL(req.url).searchParams.get("src");
  if (key === "downloads/latest.dmg") return latestDmg(env.UPDATES, src);
  if (key === "downloads/latest.apk") return latestApk(env.UPDATES, src);
  const obj = await env.UPDATES.get(key);
  if (!obj) throw new HttpError(404, "not_found");
  if (req.method === "GET") {
    // Counted after the response is on its way: a slow D1 never delays an update check.
    const counted = countUpdateFetch(env, key, src, req, meta);
    if (ctx) ctx.waitUntil(counted);
    else await counted;
  }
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
  apk: "application/vnd.android.package-archive",
};

/**
 * Anonymous counters for the funnel and version adoption (daily_counters):
 *   download      file|src|country   GET of a DMG, ZIP or APK (src = "site" from the website button, else "other")
 *   update_check  version|country    GET of appcast.xml; version from Sparkle's User-Agent ("Farhand/0.1.1 Sparkle/2.10.1")
 * HEAD requests and the release list are not counted. Anyone can send these requests,
 * so every part of a key comes from a closed set: a file that exists in the bucket, a
 * released version (else "other"; "unknown" without a Farhand User-Agent), Cloudflare's
 * country code.
 */
async function countUpdateFetch(env: Env, key: string, src: string | null, req: Request, meta: ReqMeta) {
  const country = /^[A-Z0-9]{2}$/.test(meta.country) ? meta.country : "XX";
  if (key === "appcast.xml") {
    const ua = /(?:^|\s)Farhand\/(\S+)/.exec(req.headers.get("User-Agent") ?? "")?.[1];
    const version = ua === undefined || !APP_VERSION_RE.test(ua) ? "unknown" : await releasedVersion(env, ua);
    await bumpCounters(env.DB, [counter("update_check", `${version}|${country}`)]);
  } else if (/^downloads\/[A-Za-z0-9._-]+\.(dmg|zip|apk)$/.test(key)) {
    const file = key.slice("downloads/".length);
    await bumpCounters(env.DB, [counter("download", `${file}|${src === "site" ? "site" : "other"}|${country}`)]);
  }
}

/** Redirects to the newest DMG named in downloads/releases.json (written by release-mac.sh). Keeps ?src= for counting. */
async function latestDmg(bucket: R2Bucket, src: string | null = null): Promise<Response> {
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
  const query = src && /^[A-Za-z0-9_-]{1,32}$/.test(src) ? `?src=${src}` : "";
  return new Response(null, { status: 302, headers: { location: `/downloads/${dmg}${query}`, "cache-control": "no-store" } });
}

/**
 * Redirects to the newest Android APK named in downloads/android.json (written by release-android.sh, which the app
 * also reads to update itself). Keeps ?src= for counting.
 */
async function latestApk(bucket: R2Bucket, src: string | null = null): Promise<Response> {
  const list = await bucket.get("downloads/android.json");
  if (!list) throw new HttpError(404, "not_found");
  let apk: unknown;
  try {
    apk = ((await list.json()) as { latest?: { apk?: unknown } }).latest?.apk;
  } catch {
    throw new HttpError(404, "not_found");
  }
  if (typeof apk !== "string" || !/^[A-Za-z0-9._-]+\.apk$/.test(apk) || apk === "latest.apk") throw new HttpError(404, "not_found");
  const query = src && /^[A-Za-z0-9_-]{1,32}$/.test(src) ? `?src=${src}` : "";
  return new Response(null, { status: 302, headers: { location: `/downloads/${apk}${query}`, "cache-control": "no-store" } });
}
