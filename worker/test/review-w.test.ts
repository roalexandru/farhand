// Fixes from the second security review (W1–W13) that aren't covered next to the
// feature they touch: room caps and gone sockets, TURN caps, bounded bodies, Sign in
// with Apple freshness/nonce/unlink, HSTS, telemetry clamps, unknown hosts.
import { afterEach, describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { listDurableObjectIds, runInDurableObject } from "cloudflare:test";
import { create, toBinary } from "@bufbuild/protobuf";
import worker from "../src/index";
import type { Env } from "../src/env";
import { HttpError, readBounded } from "../src/http";
import { resetAnalyticsCaches, setEventTap, utcDay } from "../src/analytics";
import { MAX_FEATURE_COUNT, countersFor, type ValidEvent } from "../src/telemetry";
import { ALERT, checkAlerts } from "../src/alerts";
import { cost } from "../src/stats";
import { appleNonce } from "../src/apple";
import { DAY_WINDOW_MS, MAX_WINDOW_MS, RULES } from "../src/ratelimit";
import { MAX_SESSION_MARKS, MIN_WINDOW_TOKEN_BYTES, OFFER_COUNT_BURST, WINDOW_HEADER, type HostRoom } from "../src/room";
import { PeerMessageBodySchema, SignedPeerMessageSchema } from "../src/gen/farhand/v1/peer_pb";
import { KickReason, SignalingFrameSchema } from "../src/gen/farhand/v1/signaling_pb";
import { b64url } from "../src/crypto";
import { api, connect, loggedIn, mustConnect, pairDevices, randomIp, raw, type TestDevice } from "./helpers";

const E = env as unknown as Env;
const DB = E.DB;
const ROOMS = (env as unknown as { ROOMS: DurableObjectNamespace<HostRoom> }).ROOMS;
const DAY = 86_400_000;
const settle = (ms = 80) => new Promise((r) => setTimeout(r, ms));

afterEach(() => setEventTap(null));

function peer(from: TestDevice, to: TestDevice, sessionId: string, kind: Record<string, unknown>) {
  const body = toBinary(PeerMessageBodySchema, create(PeerMessageBodySchema, {
    fromDeviceId: from.id, toDeviceId: to.id, sessionId, timestampMs: BigInt(Date.now()), nonce: crypto.getRandomValues(new Uint8Array(16)), kind: kind as never,
  }));
  return toBinary(SignedPeerMessageSchema, create(SignedPeerMessageSchema, { body, signature: new Uint8Array(64) }));
}
const sid = () => crypto.randomUUID().replace(/-/g, "");
const offer = { case: "offer", value: { sdp: "v=0", iceRestart: false } };

describe("W2: session telemetry a paired client can't inflate", () => {
  it("counts a burst of offers per device, relays every frame, and caps the marks a room keeps", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phones: TestDevice[] = [];
    for (let i = 0; i < 4; i++) {
      const p = await loggedIn(`Phone ${i}`);
      expect((await pairDevices(host, p)).status).toBe(200);
      phones.push(p);
    }
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const starts: AnalyticsEngineDataPoint[] = [];
    setEventTap((p) => { if (p.blobs?.[0] === "session_start") starts.push(p); });
    const marks = () => runInDurableObject(ROOMS.get(ROOMS.idFromName(host.id)), async (_r, state) => (await state.storage.list({ prefix: "sess:" })).size);

    // One client sends 20 new session ids at once: all relayed, a burst counted.
    const first = await mustConnect(phones[0]!, host.id);
    await first.nextOf("welcome");
    for (let i = 0; i < 20; i++) first.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phones[0]!, host, sid(), offer) } });
    for (let i = 0; i < 20; i++) expect((await hostWs.nextOf("relay")).fromDeviceId).toBe(phones[0]!.id);
    await settle();
    expect(starts).toHaveLength(OFFER_COUNT_BURST);
    expect(await marks()).toBe(OFFER_COUNT_BURST);

    // Reconnecting doesn't hand out a new burst.
    first.close();
    await settle();
    const again = await mustConnect(phones[0]!, host.id);
    await again.nextOf("welcome");
    for (let i = 0; i < 5; i++) again.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phones[0]!, host, sid(), offer) } });
    for (let i = 0; i < 5; i++) await hostWs.nextOf("relay");
    await settle();
    expect(starts).toHaveLength(OFFER_COUNT_BURST);

    // More clients, each inside its own burst: the room stops at MAX_SESSION_MARKS.
    expect(phones.length * OFFER_COUNT_BURST).toBeGreaterThan(MAX_SESSION_MARKS);
    for (const p of phones.slice(1)) {
      const ws = await mustConnect(p, host.id);
      await ws.nextOf("welcome");
      for (let i = 0; i < OFFER_COUNT_BURST; i++) ws.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(p, host, sid(), offer) } });
      for (let i = 0; i < OFFER_COUNT_BURST; i++) await hostWs.nextOf("relay");
    }
    await settle();
    expect(await marks()).toBe(MAX_SESSION_MARKS);
    expect(starts).toHaveLength(MAX_SESSION_MARKS);
    hostWs.close();
  });
});

describe("W4: TURN credentials", () => {
  type IceBody = { ice_servers: Array<{ urls: string[]; username?: string }> };
  const hasTurn = (b: IceBody) => b.ice_servers.some((s) => !!s.username);

  it("caps TURN credentials per device and day, falling back to STUN-only", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    expect(hasTurn((await (await api("/ice", {}, phone.token)).json()) as IceBody)).toBe(true);
    const now = Date.now();
    const rule = RULES.turnPerDevice;
    expect(rule.windowMs).toBe(DAY);
    await DB.prepare("INSERT INTO rate_limits (key, window_start, count) VALUES (?1, ?2, ?3) ON CONFLICT(key) DO UPDATE SET count = ?3")
      .bind(`${rule.name}:${phone.id}`, now - (now % rule.windowMs), rule.limit).run();
    const capped = await api("/ice", {}, phone.token);
    expect(capped.status).toBe(200);
    expect(hasTurn((await capped.json()) as IceBody)).toBe(false);
    // The host has its own allowance.
    expect(hasTurn((await (await api("/ice", {}, host.token)).json()) as IceBody)).toBe(true);
  });

  it("the cron keeps the day-long TURN bucket for a day and other buckets for an hour", async () => {
    const now = Date.now();
    const tag = crypto.randomUUID().slice(0, 8);
    const row = (key: string, start: number) => DB.prepare("INSERT INTO rate_limits (key, window_start, count) VALUES (?1, ?2, 1)").bind(key, start).run();
    await row(`turn_dev:${tag}-recent`, now - MAX_WINDOW_MS - 60_000);
    await row(`turn_dev:${tag}-old`, now - DAY_WINDOW_MS - 60_000);
    await row(`api_dev:${tag}-old`, now - MAX_WINDOW_MS - 60_000);
    await worker.scheduled!({ scheduledTime: now, cron: "17 * * * *", noRetry() {} } as ScheduledController, E);
    const left = await DB.prepare("SELECT key FROM rate_limits WHERE key LIKE ?1").bind(`%${tag}%`).all<{ key: string }>();
    expect(left.results.map((r) => r.key)).toEqual([`turn_dev:${tag}-recent`]);
  });

  it("alerts from the server's own count of minted credentials, not only from bytes the apps report", async () => {
    const at = Date.UTC(2033, 4, 10, 12, 0);
    const day = utcDay(at);
    const set = (d: string, v: number) => DB.prepare(`INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, 'ice', 'turn', ?2) ON CONFLICT(day, metric, key) DO UPDATE SET value = ?2`).bind(d, v).run();
    for (let i = 1; i <= 7; i++) await set(utcDay(at - i * DAY), 100);
    await set(day, 250);
    const keys = async () => (await checkAlerts(DB, at, [])).map((a) => a.key);
    expect(await keys()).not.toContain("turn_minted"); // above the floor, but not 3x the busiest day
    await set(day, 100 * ALERT.turnMintedFactor + 1);
    const alerts = await checkAlerts(DB, at, []);
    expect(alerts.map((a) => a.key)).toContain("turn_minted");
    expect(alerts.map((a) => a.key)).not.toContain("turn_pace"); // no app reported a single relayed byte
    expect(alerts.find((a) => a.key === "turn_minted")!.body).toContain(`${100 * ALERT.turnMintedFactor + 1} TURN credentials today`);
    // A quiet service spiking from nothing stays under the floor; a huge day alerts whatever the history.
    const quiet = Date.UTC(2034, 4, 10, 12, 0);
    await set(utcDay(quiet), ALERT.turnMintedFloor);
    expect((await checkAlerts(DB, quiet, [])).map((a) => a.key)).not.toContain("turn_minted");
    await set(utcDay(quiet), ALERT.turnMintedCeiling + 1);
    expect((await checkAlerts(DB, quiet, [])).map((a) => a.key)).toContain("turn_minted");
    expect((await cost(DB, at)).turn_credentials_per_day.find((d) => d.day === day)?.n).toBe(301);
  });
});

describe("W5: sockets the room closed", () => {
  // A peer can keep sending after the room closed its socket, until its own side of the
  // close arrives. The local test sockets answer a close at once, so the late frames are
  // delivered to the room directly, the way the runtime would.
  const relayTo = (hostId: string, byte: number) => {
    const f = toBinary(SignalingFrameSchema, create(SignalingFrameSchema, { kind: { case: "relay", value: { toDeviceId: hostId, fromDeviceId: "", payload: new Uint8Array([byte]) } } }));
    return f.buffer.slice(f.byteOffset, f.byteOffset + f.byteLength) as ArrayBuffer;
  };
  async function hostAndPhone() {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const phoneWs = await mustConnect(phone, host.id);
    await phoneWs.nextOf("welcome");
    return { host, phone, hostWs, phoneWs, stub: ROOMS.get(ROOMS.idFromName(host.id)) };
  }
  const isGone = (ws: WebSocket) => (ws.deserializeAttachment() as { gone?: boolean }).gone === true;

  it("drops frames a kicked (revoked) client sends after its kick", async () => {
    const { host, phone, hostWs, phoneWs, stub } = await hostAndPhone();
    const gone = await runInDurableObject(stub, async (room, state) => {
      const ws = state.getWebSockets(phone.id)[0]!;
      await room.webSocketMessage(ws, relayTo(host.id, 1)); // live: relayed
      const before = isGone(ws);
      await room.fetch(new Request("https://room/kick", { method: "POST", body: JSON.stringify({ deviceId: phone.id, reason: KickReason.REVOKED }) }));
      const after = isGone(ws);
      for (let i = 0; i < 3; i++) await room.webSocketMessage(ws, relayTo(host.id, 2)); // kicked: dropped
      return [before, after];
    });
    expect(gone).toEqual([false, true]);
    expect((await phoneWs.nextOf("kick")).reason).toBe(KickReason.REVOKED);
    expect(Array.from((await hostWs.nextOf("relay")).payload)).toEqual([1]);
    // The host is told the phone left, once, and never sees the late frames.
    expect((await hostWs.nextOf("presence")).online).toBe(false);
    await expect(hostWs.nextOf("relay", 300)).rejects.toThrow("timeout");
    hostWs.close();
  });

  it("drops frames from a socket closed for flooding or text, and from one a reconnect replaced", async () => {
    const { host, phone, hostWs, stub } = await hostAndPhone();
    await runInDurableObject(stub, async (room, state) => {
      const old = state.getWebSockets(phone.id)[0]!;
      // The same device connects again: the old socket is replaced.
      const res = await room.fetch(new Request("https://room/ws", { headers: {
        Upgrade: "websocket", "X-Farhand-Device": phone.id, "X-Farhand-Host": host.id, "X-Farhand-Role": "client", "X-Farhand-Name": "Phone", "X-Farhand-Platform": "2",
      } }));
      expect(res.status).toBe(101);
      expect(isGone(old)).toBe(true);
      await room.webSocketMessage(old, relayTo(host.id, 9)); // replaced: dropped
      const current = state.getWebSockets(phone.id).find((ws) => !isGone(ws))!;
      await room.webSocketMessage(current, relayTo(host.id, 7)); // the new socket works
      await room.webSocketMessage(current, "not ping"); // closed as unsupported data
      expect(isGone(current)).toBe(true);
      await room.webSocketMessage(current, relayTo(host.id, 8)); // dropped
    });
    expect(Array.from((await hostWs.nextOf("relay")).payload)).toEqual([7]);
    await expect(hostWs.nextOf("relay", 300)).rejects.toThrow("timeout");
    hostWs.close();
  });
});

describe("F-43: a frame's target is a device ID, never a socket tag", () => {
  it("doesn't deliver a relay addressed to a role tag", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const phoneWs = await mustConnect(phone, host.id);
    await phoneWs.nextOf("welcome");
    // Sockets are tagged with their role as well as their device ID; "role:<host>" used to
    // select the host's socket.
    for (const role of [0, 1, 2, 3]) phoneWs.send({ case: "relay", value: { toDeviceId: `role:${role}`, fromDeviceId: "", payload: new Uint8Array([7]) } });
    phoneWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: new Uint8Array([8]) } });
    expect(Array.from((await hostWs.nextOf("relay")).payload)).toEqual([8]);
    await expect(hostWs.nextOf("relay", 300)).rejects.toThrow("timeout");
    hostWs.close(); phoneWs.close();
  });
});

describe("W6: bounded request bodies", () => {
  it("stops reading at the limit instead of buffering the whole body", async () => {
    let pulled = 0;
    const endless = new ReadableStream<Uint8Array>({ pull(c) { pulled++; c.enqueue(new Uint8Array(1024)); } });
    // @ts-expect-error: Workers' RequestInit needs duplex for a streamed body
    const req = new Request("https://farhand.test/x", { method: "POST", body: endless, duplex: "half" });
    const err = await readBounded(req, 8 * 1024).catch((e: unknown) => e);
    expect(err).toBeInstanceOf(HttpError);
    expect((err as HttpError).status).toBe(413);
    expect(pulled).toBeLessThan(32); // 8 KiB allowed, 1 KiB chunks: a handful, not forever
  });

  it("reads a body under the limit whole, chunked or not, and refuses a too-large Content-Length up front", async () => {
    const chunks = [new Uint8Array([1, 2]), new Uint8Array([3]), new Uint8Array([4, 5, 6])];
    const stream = new ReadableStream<Uint8Array>({ start(c) { for (const x of chunks) c.enqueue(x); c.close(); } });
    // @ts-expect-error: duplex
    expect(Array.from(await readBounded(new Request("https://farhand.test/x", { method: "POST", body: stream, duplex: "half" }), 6))).toEqual([1, 2, 3, 4, 5, 6]);
    expect((await readBounded(new Request("https://farhand.test/x", { method: "POST" }), 6)).byteLength).toBe(0);
    const declared = new Request("https://farhand.test/x", { method: "POST", body: "1234567" });
    await expect(readBounded(declared, 6)).rejects.toMatchObject({ status: 413 });
  });

  it("the telemetry endpoints answer 413 for an oversized chunked body", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    for (const [path, method] of [["/telemetry", "POST"], ["/telemetry/preference", "PUT"], ["/telemetry/diagnostics", "POST"]] as const) {
      const body = new ReadableStream<Uint8Array>({ start(c) { for (let i = 0; i < 12; i++) c.enqueue(new Uint8Array(64 * 1024).fill(0x20)); c.close(); } });
      const res = await raw(`https://farhand.test/api/v1${path}`, {
        method, body, headers: { Authorization: `Bearer ${d.token}`, "Content-Type": "application/json", "CF-Connecting-IP": randomIp() },
        // @ts-expect-error: duplex
        duplex: "half",
      });
      expect(res.status, path).toBe(413);
    }
  });
});

describe("W7: Sign in with Apple", () => {
  const name = `apple-${crypto.randomUUID()}`;
  const appleEnv = (extra: Partial<Env> = {}) => ({ ...E, APPLE_JWKS_URL: `https://access.mock/certs/${name}`, ...extra }) as Env;
  let keys: Promise<CryptoKeyPair> | undefined;
  async function key() {
    keys ??= (async () => {
      const kp = (await crypto.subtle.generateKey(
        { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"],
      )) as CryptoKeyPair;
      const jwk = (await crypto.subtle.exportKey("jwk", kp.publicKey)) as JsonWebKey;
      const r = await fetch(`https://access.mock/set/${name}`, { method: "POST", body: JSON.stringify({ keys: [{ kid: "k1", kty: "RSA", n: jwk.n, e: jwk.e, alg: "RS256" }] }) });
      expect(r.status).toBe(200);
      return kp;
    })();
    return keys;
  }
  async function identityToken(sub: string, claims: Record<string, unknown> = {}) {
    const enc = (o: unknown) => b64url(new TextEncoder().encode(JSON.stringify(o)));
    const sec = Math.floor(Date.now() / 1000);
    const head = enc({ alg: "RS256", kid: "k1" });
    const body = enc({ iss: "https://appleid.apple.com", aud: "ai.pmnotes.farhand.ios", sub, iat: sec - 2, exp: sec + 600, email: "person@example.com", ...claims });
    const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", (await key()).privateKey, new TextEncoder().encode(`${head}.${body}`));
    return `${head}.${body}.${b64url(sig)}`;
  }
  function call(d: TestDevice, method: string, path: string, body?: unknown, extra: Partial<Env> = {}) {
    return worker.fetch(new Request(`https://farhand.test/api/v1${path}`, {
      method, body: body === undefined ? undefined : JSON.stringify(body),
      headers: { Authorization: `Bearer ${d.token}`, "Content-Type": "application/json", "CF-Connecting-IP": randomIp() },
    }), appleEnv(extra));
  }
  const link = (d: TestDevice, body: unknown, extra: Partial<Env> = {}) => call(d, "POST", "/auth/apple", body, extra);
  const userOf = async (d: TestDevice) => (await DB.prepare(`SELECT user_id FROM devices WHERE id = ?1`).bind(d.id).first<{ user_id: string | null }>())!.user_id;
  const challengeFor = async () => ((await (await api("/auth/challenge", { method: "POST", body: "{}" })).json()) as { challenge: string }).challenge;
  const sub = () => `001.${crypto.randomUUID()}`;

  it("links without a nonce as released apps would, and stores no email", async () => {
    const d = await loggedIn("Phone");
    const s = sub();
    const res = await link(d, { identity_token: await identityToken(s) });
    expect(res.status).toBe(200);
    const { user_id } = (await res.json()) as { user_id: string };
    expect(await userOf(d)).toBe(user_id);
    expect(await DB.prepare(`SELECT email FROM users WHERE id = ?1`).bind(user_id).first()).toEqual({ email: null });
  });

  it("refuses a stale identity token at the route", async () => {
    const d = await loggedIn("Phone");
    const sec = Math.floor(Date.now() / 1000);
    const res = await link(d, { identity_token: await identityToken(sub(), { iat: sec - 3600, exp: sec + 3600 }) });
    expect(res.status).toBe(401);
    expect(await userOf(d)).toBeNull();
  });

  it("with a challenge, requires the token's nonce to bind that challenge and this device, once", async () => {
    const d = await loggedIn("Phone");
    const other = await loggedIn("Other phone");
    const s = sub();
    const challenge = await challengeFor();
    const token = await identityToken(s, { nonce: await appleNonce(challenge, d.id) });
    // The same token on another device, or without a nonce, or with a forged challenge: refused.
    expect((await link(other, { identity_token: token, challenge })).status).toBe(401);
    expect((await link(d, { identity_token: await identityToken(s), challenge })).status).toBe(401);
    expect((await link(d, { identity_token: token, challenge: challenge.replace(/.$/, (c) => (c === "A" ? "B" : "A")) })).status).toBe(401);
    expect(await userOf(d)).toBeNull();
    // None of those spent the challenge.
    const ok = await link(d, { identity_token: token, challenge });
    expect(ok.status).toBe(200);
    // Replaying the accepted request fails: the challenge is single use.
    const replay = await link(d, { identity_token: token, challenge });
    expect(replay.status).toBe(401);
    expect(((await replay.json()) as { error: string }).error).toBe("challenge_used");
  });

  it("APPLE_REQUIRE_NONCE makes the challenge mandatory", async () => {
    const d = await loggedIn("Phone");
    const s = sub();
    const bare = await link(d, { identity_token: await identityToken(s) }, { APPLE_REQUIRE_NONCE: "true" });
    expect(bare.status).toBe(400);
    expect(((await bare.json()) as { error: string }).error).toBe("nonce_required");
    const challenge = await challengeFor();
    const res = await link(d, { identity_token: await identityToken(s, { nonce: await appleNonce(challenge, d.id) }), challenge }, { APPLE_REQUIRE_NONCE: "true" });
    expect(res.status).toBe(200);
  });

  it("DELETE /auth/apple unlinks only the caller; the user goes with its last device", async () => {
    const [a, b, stranger] = [await loggedIn("A"), await loggedIn("B"), await loggedIn("Stranger")];
    const s = sub();
    const t = async () => ({ identity_token: await identityToken(s) });
    const { user_id } = (await (await link(a, await t())).json()) as { user_id: string };
    expect(((await (await link(b, await t())).json()) as { user_id: string }).user_id).toBe(user_id);
    const elsewhere = ((await (await link(stranger, { identity_token: await identityToken(sub()) })).json()) as { user_id: string }).user_id;

    const res = await call(a, "DELETE", "/auth/apple");
    expect(await res.json()).toEqual({ ok: true, unlinked: true });
    expect(await userOf(a)).toBeNull();
    expect(await userOf(b)).toBe(user_id);
    expect(await userOf(stranger)).toBe(elsewhere);
    expect(await DB.prepare(`SELECT id FROM users WHERE id = ?1`).bind(user_id).first()).toEqual({ id: user_id });
    expect(await (await call(a, "DELETE", "/auth/apple")).json()).toEqual({ ok: true, unlinked: false });
    await call(b, "DELETE", "/auth/apple");
    expect(await DB.prepare(`SELECT id FROM users WHERE id = ?1`).bind(user_id).first()).toBeNull();
    expect(await DB.prepare(`SELECT id FROM users WHERE id = ?1`).bind(elsewhere).first()).toEqual({ id: elsewhere });
    const log = await DB.prepare(`SELECT outcome FROM security_events WHERE event = 'apple_unlink' AND device_id = ?1 ORDER BY id`).bind(a.id).all<{ outcome: string }>();
    expect(log.results.map((r) => r.outcome)).toEqual(["unlinked", "noop"]);
  });

  it("DELETE /account deletes the caller's user and unlinks all its devices, nobody else's", async () => {
    const [a, b, stranger, unlinked] = [await loggedIn("A"), await loggedIn("B"), await loggedIn("Stranger"), await loggedIn("Never linked")];
    const s = sub();
    const { user_id } = (await (await link(a, { identity_token: await identityToken(s) })).json()) as { user_id: string };
    await link(b, { identity_token: await identityToken(s) });
    const elsewhere = ((await (await link(stranger, { identity_token: await identityToken(sub()) })).json()) as { user_id: string }).user_id;

    // A device with no user deletes nothing; ids in the path or body aren't a way in (there is no such parameter).
    expect(await (await call(unlinked, "DELETE", "/account")).json()).toEqual({ ok: true, deleted: false, devices_unlinked: 0 });
    expect((await call(unlinked, "DELETE", `/account/${user_id}`)).status).toBe(404);
    expect(await userOf(a)).toBe(user_id);

    expect(await (await call(b, "DELETE", "/account")).json()).toEqual({ ok: true, deleted: true, devices_unlinked: 2 });
    expect(await userOf(a)).toBeNull();
    expect(await userOf(b)).toBeNull();
    expect(await DB.prepare(`SELECT id FROM users WHERE id = ?1`).bind(user_id).first()).toBeNull();
    expect(await userOf(stranger)).toBe(elsewhere);
    expect(((await (await call(a, "GET", "/me")).json()) as { user_id: string | null; account_devices: unknown[] })).toMatchObject({ user_id: null, account_devices: [] });
    // Both need a device token.
    expect((await api("/account", { method: "DELETE" })).status).toBe(401);
    expect((await api("/auth/apple", { method: "DELETE" })).status).toBe(401);
  });
});

describe("W8: HSTS", () => {
  it("every Worker response carries Strict-Transport-Security", async () => {
    for (const res of [await api("/health"), await api("/nope"), await raw("https://farhand.test/pair"), await api("/hosts")]) {
      expect(res.headers.get("Strict-Transport-Security")).toBe("max-age=31536000; includeSubDomains");
    }
  });
});

describe("W9 and W3: telemetry a device can't backdate, inflate or use to mint rows", () => {
  const APP = { platform: "mac", version: "0.2.0", build: 61 };
  const value = async (metric: string, key: string, day: string) =>
    (await DB.prepare(`SELECT value FROM daily_counters WHERE day = ?1 AND metric = ?2 AND key = ?3`).bind(day, metric, key).first<{ value: number }>())?.value ?? 0;

  it("clamps the counter day to today or yesterday and the feature count per event", () => {
    const now = Date.UTC(2030, 5, 15, 12, 0);
    const e = (ts: number, count?: number): ValidEvent => ({ name: "feature", ts, s: { name: "zoom_used" }, n: count === undefined ? {} : { count } });
    expect(countersFor(e(now), APP, now)[0]!.day).toBe("2030-06-15");
    expect(countersFor(e(now - 20 * 3600_000), APP, now)[0]!.day).toBe("2030-06-14");
    expect(countersFor(e(now - 6 * DAY), APP, now)[0]!.day).toBe("2030-06-14");
    expect(countersFor(e(now + 23 * 3600_000), APP, now)[0]!.day).toBe("2030-06-15");
    expect(countersFor(e(now, 100_000), APP, now)[0]!.value).toBe(MAX_FEATURE_COUNT);
    expect(countersFor(e(now, 7), APP, now)[0]!.value).toBe(7);
    expect(countersFor(e(now), APP, now)[0]!.value).toBe(1);
  });

  it("still accepts week-old events (released apps queue offline) but books them on yesterday", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const now = Date.now();
    const old = utcDay(now - 5 * DAY);
    const yesterday = utcDay(now - DAY);
    const before = { old: await value("feature", "fullscreen|mac", old), y: await value("feature", "fullscreen|mac", yesterday) };
    const res = await api("/telemetry", { method: "POST", body: JSON.stringify({ app: APP, events: [
      { name: "feature", ts: now - 5 * DAY, s: { name: "fullscreen" }, n: { count: 100_000 } },
    ] }) }, d.token);
    expect(await res.json()).toEqual({ accepted: 1, rejected: 0 });
    expect(await value("feature", "fullscreen|mac", old)).toBe(before.old);
    expect((await value("feature", "fullscreen|mac", yesterday)) - before.y).toBe(MAX_FEATURE_COUNT);
  });

  it("keeps versions in error and diagnostic keys to released ones once a release list exists", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const day = utcDay(Date.now());
    const tag = Math.floor(Math.random() * 1000);
    const released = `6.${tag}.0`;
    await E.UPDATES!.put("downloads/releases.json", JSON.stringify({ releases: [{ version: released, dmg: "Farhand.dmg" }] }));
    resetAnalyticsCaches();
    const send = (version: string) => api("/telemetry", { method: "POST", body: JSON.stringify({ app: { ...APP, version }, events: [{ name: "error", ts: Date.now(), s: { code: "ice_failed" }, n: {} }] }) }, d.token);
    const other0 = await value("error", "ice_failed|mac|other", day);
    const rows = async () => (await DB.prepare(`SELECT COUNT(*) AS n FROM daily_counters WHERE metric IN ('error', 'diagnostic')`).first<{ n: number }>())!.n;
    expect((await send(released)).status).toBe(202);
    const rows0 = await rows();
    for (let i = 0; i < 12; i++) expect((await send(`5.${tag}.${i}`)).status).toBe(202); // still accepted, as before
    expect((await send(`${"9".repeat(40)}.0.0`)).status).toBe(202);
    expect(await value("error", `ice_failed|mac|${released}`, day)).toBe(1);
    expect((await value("error", "ice_failed|mac|other", day)) - other0).toBe(13);
    const diag = await api("/telemetry/diagnostics", { method: "POST", body: JSON.stringify({ app: { ...APP, version: `5.${tag}.77` }, kind: "crash" }) }, d.token);
    expect(diag.status).toBe(202);
    expect(await value("diagnostic", `crash|mac|5.${tag}.77`, day)).toBe(0);
    expect((await rows()) - rows0).toBeLessThanOrEqual(2); // error|other and diagnostic|other, at most
    await E.UPDATES!.delete("downloads/releases.json");
    resetAnalyticsCaches();
  });
});

describe("W10: pairing window", () => {
  it(`refuses a window token shorter than ${MIN_WINDOW_TOKEN_BYTES} bytes and accepts what released hosts send`, async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const guest = await loggedIn("Guest");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const short = new Uint8Array(MIN_WINDOW_TOKEN_BYTES - 1).fill(3);
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: short } });
    expect((await hostWs.nextOf("error")).code).toBe(400);
    expect((await connect(guest, host.id, { [WINDOW_HEADER]: "03".repeat(short.length) })).status).toBe(403);
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: new Uint8Array(MIN_WINDOW_TOKEN_BYTES).fill(3) } });
    await settle(50);
    const ok = await mustConnect(guest, host.id, { [WINDOW_HEADER]: "03".repeat(MIN_WINDOW_TOKEN_BYTES) });
    await ok.nextOf("welcome");
    ok.close();
    hostWs.close();
  });

  it("answers a wrong token exactly like a closed window, and logs it after answering", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const guest = await loggedIn("Guest");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const closedIp = randomIp();
    const closed = await connect(guest, host.id, { [WINDOW_HEADER]: "00".repeat(16), "CF-Connecting-IP": closedIp });
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: new Uint8Array(16).fill(5) } });
    await settle(50);
    const wrongIp = randomIp();
    const wrong = await connect(guest, host.id, { [WINDOW_HEADER]: "00".repeat(16), "CF-Connecting-IP": wrongIp });
    expect([wrong.status, wrong.body]).toEqual([closed.status, closed.body]);
    expect(wrong.status).toBe(403);
    await settle(50);
    const log = async (ip: string) => (await DB.prepare(`SELECT event, outcome FROM security_events WHERE ip = ?1`).bind(ip).all()).results;
    expect(await log(wrongIp)).toEqual([{ event: "pair_failed", outcome: "bad_window" }]);
    expect(await log(closedIp)).toEqual([]);
    hostWs.close();
  });
});

describe("W12: rooms for hosts that don't exist", () => {
  it("answers like a host with no open window, without creating a Durable Object", async () => {
    const d = await loggedIn("Phone");
    const realHost = await loggedIn("Mac", "PLATFORM_MACOS");
    const ghosts = Array.from({ length: 5 }, () => Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, "0")).join(""));
    const real = await connect(d, realHost.id);
    for (const ghost of ghosts) {
      const res = await connect(d, ghost, { [WINDOW_HEADER]: "00".repeat(16) });
      expect([res.status, res.body]).toEqual([real.status, real.body]);
    }
    expect(real.status).toBe(403);
    const ids = await listDurableObjectIds(ROOMS);
    for (const ghost of ghosts) expect(ids.some((id) => id.equals(ROOMS.idFromName(ghost)))).toBe(false);
    expect(ids.some((id) => id.equals(ROOMS.idFromName(realHost.id)))).toBe(true);
  });
});
