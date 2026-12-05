// Findings from the 2026-11-28 security pass against a local Worker (docs/progress.md).
// Further down: the open parts of F-08, F-23 and F-37 from docs/security-review.md
// (device retention, DELETE /device, coarse last-seen).
import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import worker from "../src/index";
import { DEVICE_PURGE_BATCH, coarseLastSeen } from "../src/limits";
import type { Env } from "../src/env";
import { aidFor } from "../src/analytics";
import { REVOKED_PAIRING_MS, STALE_DEVICE_MS, UNPAIRED_DEVICE_MS } from "../src/db";
import { KickReason } from "../src/gen/farhand/v1/signaling_pb";
import { b64url } from "../src/crypto";
import { api, connect, loggedIn, login, mustConnect, pairDevices, raw, type TestDevice } from "./helpers";
import { WINDOW_HEADER, type HostRoom } from "../src/room";

const E = env as unknown as Env;
const DB = E.DB;
const ROOMS = (env as unknown as { ROOMS: DurableObjectNamespace<HostRoom> }).ROOMS;
const DAY = 86_400_000;
const HOUR = 3_600_000;
const settle = (ms = 80) => new Promise((r) => setTimeout(r, ms));

const json = (body: string, token?: string, path = "/auth/token") =>
  api(path, { method: "POST", body, headers: { "Content-Type": "application/json" } }, token);

describe("request bodies", () => {
  it("answers 400, not 500, for JSON that isn't an object", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    for (const body of ["null", "[]", "42", '"s"', "true"]) {
      expect((await json(body)).status, `/auth/token ${body}`).toBe(400);
      expect((await json(body, host.token, "/pairings")).status, `/pairings ${body}`).toBe(400);
      expect((await json(body, host.token, "/auth/apple")).status, `/auth/apple ${body}`).toBe(400);
    }
  });

  it("measures the 16 KiB limit in bytes, also for a chunked body", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    // 16,000 "€" is 48,000 bytes but only 16,000 UTF-16 units.
    const bytes = new TextEncoder().encode(JSON.stringify({ client_device_id: "€".repeat(16_000) }));
    const stream = new ReadableStream<Uint8Array>({ start(c) { c.enqueue(bytes); c.close(); } });
    const res = await raw("https://farhand.test/api/v1/pairings", {
      method: "POST",
      body: stream,
      headers: { Authorization: `Bearer ${host.token}`, "Content-Type": "application/json", "CF-Connecting-IP": "10.9.9.9" },
      // @ts-expect-error: Workers' RequestInit needs duplex for a streamed body
      duplex: "half",
    });
    expect(res.status).toBe(413);
  });
});

describe("headers", () => {
  it("serves /pair with a Permissions-Policy", async () => {
    const res = await raw("https://farhand.test/pair");
    expect(res.headers.get("Permissions-Policy")).toBe("camera=(), microphone=(), geolocation=()");
  });
});

describe("pairing consent", () => {
  it("a host can't pair a device that isn't taking part in its pairing window", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone");
    const res = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: phone.id, client_ed25519_public: b64url(phone.pub) }) }, host.token);
    expect(res.status).toBe(409);
    expect(((await res.json()) as { error: string }).error).toBe("not_pairing");
  });

  it("a host can't undo its own revoke without the device pairing again", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    expect((await api(`/pairings/${phone.id}`, { method: "DELETE" }, host.token)).status).toBe(200);
    const again = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: phone.id, client_ed25519_public: b64url(phone.pub) }) }, host.token);
    expect(again.status).toBe(409);
    const hosts = (await (await api("/hosts", {}, phone.token)).json()) as { hosts: unknown[] };
    expect(hosts.hosts).toEqual([]);
  });

  it("a client can remove a host, which then can't bring the pairing back on its own", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    const del = await api(`/pairings/${host.id}?as=client`, { method: "DELETE" }, phone.token);
    expect(((await del.json()) as { revoked: boolean }).revoked).toBe(true);
    expect(((await (await api("/hosts", {}, phone.token)).json()) as { hosts: unknown[] }).hosts).toEqual([]);
    expect((await connect(phone, host.id)).status).toBe(403);
    const readd = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: phone.id, client_ed25519_public: b64url(phone.pub) }) }, host.token);
    expect(readd.status).toBe(409);
    // A stranger "removing" a host it isn't paired with changes nothing.
    const stranger = await loggedIn("Stranger");
    const other = await loggedIn("Other phone");
    expect((await pairDevices(host, other)).status).toBe(200);
    const noop = await api(`/pairings/${host.id}?as=client`, { method: "DELETE" }, stranger.token);
    expect(((await noop.json()) as { revoked: boolean }).revoked).toBe(false);
    expect(((await (await api("/pairings", {}, host.token)).json()) as { clients: Array<{ device_id: string }> }).clients.map((c) => c.device_id)).toEqual([other.id]);
  });

  it("refuses a pairing window without a token, and admits nobody to it", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const guest = await loggedIn("Guest");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300 } });
    expect((await hostWs.nextOf("error")).code).toBe(400);
    expect((await connect(guest, host.id)).status).toBe(403);
    expect((await connect(guest, host.id, { [WINDOW_HEADER]: "" })).status).toBe(403);
    hostWs.close();
  });
});

// ---------------------------------------------------------------------------
// F-08 / F-37 / F-23: retention, device deletion, coarse last-seen
// ---------------------------------------------------------------------------

const cron = (at = Date.now()) => worker.scheduled!({ scheduledTime: at, cron: "17 * * * *", noRetry() {} } as ScheduledController, E);
/** Backdates a device: registered and last seen `ms` ago. */
const aged = (d: TestDevice, ms: number, now = Date.now()) =>
  DB.prepare("UPDATE devices SET created_at = ?2, last_seen_at = ?2 WHERE id = ?1").bind(d.id, now - ms).run();
const exists = async (d: TestDevice | string) =>
  !!(await DB.prepare("SELECT 1 AS ok FROM devices WHERE id = ?1").bind(typeof d === "string" ? d : d.id).first());
const pairingRows = async (d: TestDevice) =>
  (await DB.prepare("SELECT host_id, client_id FROM pairings WHERE host_id = ?1 OR client_id = ?1").bind(d.id).all()).results.length;
/** Links devices to one made-up Apple user, as POST /auth/apple would. */
async function linkUser(...devices: TestDevice[]): Promise<string> {
  const userId = crypto.randomUUID().replace(/-/g, "");
  await DB.prepare("INSERT INTO users (id, apple_sub, created_at) VALUES (?1, ?2, ?3)").bind(userId, `sub-${userId}`, Date.now()).run();
  for (const d of devices) await DB.prepare("UPDATE devices SET user_id = ?2 WHERE id = ?1").bind(d.id, userId).run();
  return userId;
}
const userExists = async (id: string) => !!(await DB.prepare("SELECT 1 AS ok FROM users WHERE id = ?1").bind(id).first());
const roomKeys = (hostId: string) =>
  runInDurableObject(ROOMS.get(ROOMS.idFromName(hostId)), async (_r, state) => [...(await state.storage.list()).keys()]);

describe("F-08: devices that registered and never paired", () => {
  it("the cron deletes them 30 days after they were last seen, and nothing that is in use", async () => {
    const now = Date.now();
    const old = UNPAIRED_DEVICE_MS + HOUR;
    const idle = await loggedIn("Never paired");
    const recent = await loggedIn("Registered last week");
    const host = await loggedIn("Paired Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Paired phone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    const exHost = await loggedIn("Mac with a revoked pairing", "PLATFORM_MACOS");
    const exPhone = await loggedIn("Revoked phone");
    expect((await pairDevices(exHost, exPhone)).status).toBe(200);
    expect((await api(`/pairings/${exPhone.id}`, { method: "DELETE" }, exHost.token)).status).toBe(200);
    const linked = await loggedIn("Signed in with Apple");
    const userId = await linkUser(linked);
    const online = await loggedIn("Connected Mac", "PLATFORM_MACOS");
    await settle();
    for (const d of [idle, host, phone, exHost, exPhone, linked, online]) await aged(d, old, now);
    await aged(recent, UNPAIRED_DEVICE_MS - HOUR, now);
    await DB.prepare("UPDATE devices SET online = 1 WHERE id = ?1").bind(online.id).run();

    await cron(now);
    expect(await exists(idle)).toBe(false);
    for (const d of [recent, host, phone, exHost, exPhone, linked, online]) expect(await exists(d), d.name).toBe(true);
    expect(await userExists(userId)).toBe(true);
    expect(await pairingRows(host)).toBe(1);

    // Its token is still valid for an hour but names no device; signing in again registers it afresh.
    const me = await api("/me", {}, idle.token);
    expect(me.status).toBe(401);
    expect(((await me.json()) as { error: string }).error).toBe("unknown_device");
    await login(idle);
    expect((await api("/me", {}, idle.token)).status).toBe(200);
    await DB.prepare("UPDATE devices SET online = 0 WHERE id = ?1").bind(online.id).run();
  });
});

describe("F-37: stale rows", () => {
  it("the cron deletes a device unseen for 400 days with its pairings and its Apple link", async () => {
    const now = Date.now();
    const host = await loggedIn("Old Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone still in use");
    const other = await loggedIn("Other phone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    expect((await pairDevices(host, other)).status).toBe(200);
    const almost = await loggedIn("Mac seen 399 days ago", "PLATFORM_MACOS");
    expect((await pairDevices(almost, phone)).status).toBe(200);
    const userId = await linkUser(host);
    const shared = await linkUser(other, phone);
    await settle();
    await DB.prepare("INSERT INTO security_events (ts, ip, event, device_id, outcome) VALUES (?1, '10.0.0.1', 'pair_failed', ?2, 'bad_window')").bind(now, host.id).run();
    await aged(host, STALE_DEVICE_MS + HOUR, now);
    await aged(other, STALE_DEVICE_MS + HOUR, now);
    await aged(almost, STALE_DEVICE_MS - HOUR, now);

    await cron(now);
    expect(await exists(host)).toBe(false);
    expect(await exists(other)).toBe(false);
    expect(await exists(phone)).toBe(true);
    expect(await exists(almost)).toBe(true);
    expect(await pairingRows(host)).toBe(0);
    expect(await pairingRows(phone)).toBe(1); // the one with the Mac seen 399 days ago
    expect(await userExists(userId)).toBe(false);   // its last device went
    expect(await userExists(shared)).toBe(true);    // the phone is still linked
    // The security log keeps the event for its 30 days, without the device id.
    const ev = await DB.prepare("SELECT COUNT(*) AS n FROM security_events WHERE device_id = ?1").bind(host.id).first<{ n: number }>();
    expect(ev!.n).toBe(0);
    const hosts = (await (await api("/hosts", {}, phone.token)).json()) as { hosts: Array<{ device_id: string }> };
    expect(hosts.hosts.map((h) => h.device_id)).toEqual([almost.id]);
    expect((await connect(phone, host.id)).status).toBe(403);
  });

  it("the cron drops pairings revoked 400 days ago and keeps newer ones", async () => {
    const now = Date.now();
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const a = await loggedIn("Revoked long ago");
    const b = await loggedIn("Revoked yesterday");
    for (const d of [a, b]) {
      expect((await pairDevices(host, d)).status).toBe(200);
      expect((await api(`/pairings/${d.id}`, { method: "DELETE" }, host.token)).status).toBe(200);
    }
    const set = (d: TestDevice, at: number) => DB.prepare("UPDATE pairings SET revoked_at = ?2 WHERE client_id = ?1").bind(d.id, at).run();
    await set(a, now - REVOKED_PAIRING_MS - HOUR);
    await set(b, now - DAY);
    await cron(now);
    expect(await pairingRows(a)).toBe(0);
    expect(await pairingRows(b)).toBe(1);
    expect(await exists(a)).toBe(true);
  });

  it("deletes a bounded batch per run, longest unseen first", async () => {
    const now = Date.now();
    const n = DEVICE_PURGE_BATCH + 5;
    const tag = crypto.randomUUID().replace(/-/g, "").slice(0, 12);
    const id = (i: number) => `${tag}${String(i).padStart(20, "0")}`;
    await DB.batch(Array.from({ length: n }, (_, i) =>
      DB.prepare("INSERT INTO devices (id, ed25519_public, x25519_public, name, platform, created_at, last_seen_at) VALUES (?1, '', '', 'Stale', 'PLATFORM_IOS', ?2, ?2)")
        .bind(id(i), now - STALE_DEVICE_MS - DAY - i * 1000)));
    const left = async () => (await DB.prepare("SELECT id FROM devices WHERE id LIKE ?1 ORDER BY id").bind(`${tag}%`).all<{ id: string }>()).results.map((r) => r.id);
    await cron(now);
    expect(await left()).toEqual([0, 1, 2, 3, 4].map(id)); // the newest five wait for the next run
    await cron(now);
    expect(await left()).toEqual([]);
  });
});

describe("F-37: DELETE /device", () => {
  type Deleted = { ok: boolean; deleted: boolean; pairings_removed: number; account_deleted: boolean };
  const del = (d: TestDevice) => api("/device", { method: "DELETE" }, d.token);

  it("removes a client's row, pairings, Apple link and activity, and drops its live socket", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const other = await loggedIn("Second Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Leaving phone");
    const stays = await loggedIn("Staying phone");
    const tablet = await loggedIn("Same user's iPad");
    for (const h of [host, other]) expect((await pairDevices(h, phone)).status).toBe(200);
    expect((await pairDevices(host, stays)).status).toBe(200);
    const userId = await linkUser(phone, tablet);
    const aid = (await aidFor(E, phone.id))!;
    const days = async () => (await DB.prepare("SELECT COUNT(*) AS n FROM device_days WHERE aid = ?1").bind(aid).first<{ n: number }>())!.n;
    expect(await days()).toBe(1);
    await DB.prepare("INSERT INTO crash_reports (ts, aid, kind) VALUES (?1, ?2, 'crash')").bind(Date.now(), aid).run();

    const ws = await mustConnect(phone, host.id);
    await ws.nextOf("welcome");
    const staysWs = await mustConnect(stays, host.id);
    await staysWs.nextOf("welcome");

    const res = await del(phone);
    expect(res.status).toBe(200);
    expect((await res.json()) as Deleted).toEqual({ ok: true, deleted: true, pairings_removed: 2, account_deleted: false });
    expect((await ws.nextOf("kick")).reason).toBe(KickReason.REVOKED);
    await ws.waitClosed();

    expect(await exists(phone)).toBe(false);
    expect(await pairingRows(phone)).toBe(0);
    expect(await days()).toBe(0);
    expect((await DB.prepare("SELECT COUNT(*) AS n FROM crash_reports WHERE aid = ?1").bind(aid).first<{ n: number }>())!.n).toBe(0);
    expect((await DB.prepare("SELECT COUNT(*) AS n FROM security_events WHERE device_id = ?1").bind(phone.id).first<{ n: number }>())!.n).toBe(0);
    expect((await roomKeys(host.id)).filter((k) => k.includes(phone.id))).toEqual([]);

    // Everyone else is as before: the other client's pairing and socket, the user and its other device.
    const clients = (await (await api("/pairings", {}, host.token)).json()) as { clients: Array<{ device_id: string }> };
    expect(clients.clients.map((c) => c.device_id)).toEqual([stays.id]);
    expect(((await (await api("/pairings", {}, other.token)).json()) as { clients: unknown[] }).clients).toEqual([]);
    expect(staysWs.closed).toBeNull();
    expect(await userExists(userId)).toBe(true);
    const me = (await (await api("/me", {}, tablet.token)).json()) as { user_id: string; account_devices: Array<{ device_id: string }> };
    expect(me.user_id).toBe(userId);
    expect(me.account_devices.map((d) => d.device_id)).toEqual([tablet.id]);
    staysWs.close();

    // The old token names no device any more.
    expect((await api("/me", {}, phone.token)).status).toBe(401);
    expect((await connect(phone, host.id)).status).toBe(401);
    expect((await api("/auth/apple", { method: "POST", body: JSON.stringify({ identity_token: "x" }) }, phone.token)).status).toBe(401);
    expect(((await (await api("/hosts", {}, phone.token)).json()) as { hosts: unknown[] }).hosts).toEqual([]);
    // A second call finds nothing to delete.
    expect((await (await del(phone)).json()) as Deleted).toEqual({ ok: true, deleted: false, pairings_removed: 0, account_deleted: false });
    // Signing in again is a fresh, unpaired device with the same id.
    await login(phone);
    expect(((await (await api("/hosts", {}, phone.token)).json()) as { hosts: unknown[] }).hosts).toEqual([]);
    expect((await connect(phone, host.id)).status).toBe(403);
  });

  it("removes a host: its clients are dropped, its room is emptied, the user goes with its last device", async () => {
    const host = await loggedIn("Leaving Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone");
    expect((await pairDevices(host, phone)).status).toBe(200);
    const userId = await linkUser(host);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const ws = await mustConnect(phone, host.id);
    await ws.nextOf("welcome");
    expect((await roomKeys(host.id)).length).toBeGreaterThan(0);

    const res = await del(host);
    expect((await res.json()) as Deleted).toEqual({ ok: true, deleted: true, pairings_removed: 1, account_deleted: true });
    expect((await ws.nextOf("kick")).reason).toBe(KickReason.REVOKED);
    expect((await hostWs.nextOf("kick")).reason).toBe(KickReason.REVOKED);
    await ws.waitClosed();
    await hostWs.waitClosed();
    await settle();

    expect(await exists(host)).toBe(false);
    expect(await userExists(userId)).toBe(false);
    expect(await roomKeys(host.id)).toEqual([]);
    expect(await exists(phone)).toBe(true);
    expect(((await (await api("/hosts", {}, phone.token)).json()) as { hosts: unknown[] }).hosts).toEqual([]);
    expect((await connect(phone, host.id)).status).toBe(403);
    // The deleted host's token can't reopen its room or register a pairing.
    expect((await connect(host, host.id)).status).toBe(401);
    const pair = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: phone.id, client_ed25519_public: b64url(phone.pub) }) }, host.token);
    expect(pair.status).toBe(401);
  });

  it("acts only on the caller: needs a token, takes no id, leaves DELETE /account's devices registered", async () => {
    const a = await loggedIn("A");
    const b = await loggedIn("B");
    expect((await api("/device", { method: "DELETE" })).status).toBe(401);
    expect((await api(`/device/${b.id}`, { method: "DELETE" }, a.token)).status).toBe(404);
    expect((await api("/device", { method: "POST", body: "{}" }, a.token)).status).toBe(405);
    expect(await exists(b)).toBe(true);
    // DELETE /account, by contrast, removes the user and keeps both devices and their pairings.
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    expect((await pairDevices(host, a)).status).toBe(200);
    const userId = await linkUser(a, b);
    expect((await api("/account", { method: "DELETE" }, a.token)).status).toBe(200);
    expect(await userExists(userId)).toBe(false);
    expect(await exists(a)).toBe(true);
    expect(await exists(b)).toBe(true);
    expect(await pairingRows(a)).toBe(1);
  });

  it("keeps the caller's rate-limit rows, so deleting and signing in again doesn't reset an allowance", async () => {
    const d = await loggedIn("Phone");
    await api("/me", {}, d.token);
    const rows = async () => (await DB.prepare("SELECT COUNT(*) AS n FROM rate_limits WHERE key LIKE ?1").bind(`%:${d.id}`).first<{ n: number }>())!.n;
    expect(await rows()).toBeGreaterThan(0);
    const before = await rows();
    expect((await del(d)).status).toBe(200);
    expect(await rows()).toBe(before);
  });
});

describe("F-23: last-seen is rounded down to the hour for other devices", () => {
  it("in /hosts, /pairings and /me, while storage keeps the exact time", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone");
    const tablet = await loggedIn("iPad");
    expect((await pairDevices(host, phone)).status).toBe(200);
    await linkUser(phone, tablet);
    await settle();
    const exact = Date.UTC(2026, 10, 30, 14, 37, 21, 456);
    const hour = Date.UTC(2026, 10, 30, 14);
    for (const d of [host, phone, tablet]) await DB.prepare("UPDATE devices SET last_seen_at = ?2 WHERE id = ?1").bind(d.id, exact).run();

    const hosts = (await (await api("/hosts", {}, phone.token)).json()) as { hosts: Array<{ device_id: string; last_seen_ms: number }> };
    expect(hosts.hosts).toMatchObject([{ device_id: host.id, last_seen_ms: hour }]);
    const clients = (await (await api("/pairings", {}, host.token)).json()) as { clients: Array<{ device_id: string; last_seen_ms: number; paired_at_ms: number }> };
    expect(clients.clients).toMatchObject([{ device_id: phone.id, last_seen_ms: hour }]);
    expect(clients.clients[0]!.paired_at_ms % HOUR).not.toBe(0); // the host's own record of when it paired stays exact
    const me = (await (await api("/me", {}, phone.token)).json()) as { account_devices: Array<{ device_id: string; last_seen_ms: number }> };
    expect(me.account_devices.map((d) => d.last_seen_ms)).toEqual([hour, hour]);
    const stored = await DB.prepare("SELECT last_seen_at FROM devices WHERE id = ?1").bind(host.id).first<{ last_seen_at: number }>();
    expect(stored!.last_seen_at).toBe(exact);
  });

  it("rounds down, never up, and keeps 0 as never", () => {
    expect(coarseLastSeen(0)).toBe(0);
    expect(coarseLastSeen(HOUR - 1)).toBe(0);
    expect(coarseLastSeen(5 * HOUR)).toBe(5 * HOUR);
    expect(coarseLastSeen(5 * HOUR + 3_599_999)).toBe(5 * HOUR);
  });
});
