import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { api, connect as rawConnect, loggedIn, mustConnect as rawMustConnect, pairDevices, type TestDevice } from "./helpers";
import { KickReason, Role } from "../src/gen/farhand/v1/signaling_pb";
import { b64url } from "../src/crypto";
import {
  CLOSE_RATE_LIMITED, CLOSE_UNSUPPORTED_DATA, FRAME_BURST, MAX_GUEST_JOINS, MAX_GUEST_PAIRING_FRAMES, MAX_GUESTS, MAX_RATE_VIOLATIONS,
  MAX_SOCKETS, VIOLATION_DECAY_MS, WINDOW_HEADER, decayViolations, pickLiveSocket, type HostRoom,
} from "../src/room";

const ROOMS = (env as unknown as { ROOMS: DurableObjectNamespace<HostRoom> }).ROOMS;

/** Every window here has a token (the room refuses one without); guests present it by default. */
const T = new Uint8Array(16).fill(7);
const T_HEX = "07".repeat(16);
const connect = (d: TestDevice, hostId: string, headers: Record<string, string> = {}) => rawConnect(d, hostId, { [WINDOW_HEADER]: T_HEX, ...headers });
const mustConnect = (d: TestDevice, hostId: string, headers: Record<string, string> = {}) => rawMustConnect(d, hostId, { [WINDOW_HEADER]: T_HEX, ...headers });

async function pair(host: TestDevice, client: TestDevice) {
  expect((await pairDevices(host, client)).status).toBe(200);
}

/** POST /pairings after the test itself ran the window and the guest's pairing message. */
async function registerPairing(host: TestDevice, client: TestDevice) {
  const res = await api("/pairings", {
    method: "POST",
    body: JSON.stringify({ client_device_id: client.id, client_ed25519_public: b64url(client.pub), client_name: client.name, client_platform: client.platform }),
  }, host.token);
  expect(res.status).toBe(200);
}

describe("host room", () => {
  it("welcomes the host and marks it online", async () => {
    const host = await loggedIn("Studio Mac", "PLATFORM_MACOS");
    const ws = await mustConnect(host, host.id);
    const w = await ws.nextOf("welcome");
    expect(w.role).toBe(Role.HOST);
    expect(w.deviceId).toBe(host.id);
    expect(w.hostOnline).toBe(true);
    expect(Number(w.serverTimeMs)).toBeGreaterThan(0);
    ws.close();
  });

  it("rejects an unpaired device when no pairing window is open", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const stranger = await loggedIn("Stranger");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const r = await connect(stranger, host.id);
    expect(r.status).toBe(403);
    hostWs.close();
  });

  it("rejects room ids that are not device ids and unauthenticated upgrades", async () => {
    const d = await loggedIn();
    expect((await connect(d, "nothex")).status).toBe(404);
    const res = await api(`/rooms/${d.id}/ws`, { headers: { Upgrade: "websocket" } });
    expect(res.status).toBe(401);
  });

  it("full pairing flow: window -> guest -> relay -> approve -> client role", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone", "PLATFORM_IOS");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: T } });
    // Give the room a moment to store the window.
    await new Promise((r) => setTimeout(r, 50));

    const guestWs = await mustConnect(phone, host.id);
    const gw = await guestWs.nextOf("welcome");
    expect(gw.role).toBe(Role.PAIRING_GUEST);
    expect(gw.hostOnline).toBe(true);
    const presence = await hostWs.nextOf("presence");
    expect(presence.online).toBe(true);
    expect(presence.peer?.deviceId).toBe(phone.id);
    expect(presence.peer?.role).toBe(Role.PAIRING_GUEST);

    // Guest -> host pairing request is relayed with the server-stamped sender.
    const reqBytes = new Uint8Array([1, 2, 3]);
    guestWs.send({ case: "pairing", value: { toDeviceId: "", fromDeviceId: "spoofed", message: { kind: { case: "request", value: { body: reqBytes, mac: new Uint8Array(32), signature: new Uint8Array(64) } } } } });
    const atHost = await hostWs.nextOf("pairing");
    expect(atHost.fromDeviceId).toBe(phone.id);
    expect(atHost.message?.kind.case).toBe("request");

    // Guests may not use relay.
    guestWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: new Uint8Array([9]) } });
    expect((await guestWs.nextOf("error")).code).toBe(403);

    // Host -> guest challenge.
    hostWs.send({ case: "pairing", value: { toDeviceId: phone.id, fromDeviceId: "", message: { kind: { case: "challenge", value: { body: new Uint8Array([4]), signature: new Uint8Array(64) } } } } });
    const atGuest = await guestWs.nextOf("pairing");
    expect(atGuest.fromDeviceId).toBe(host.id);
    expect(atGuest.message?.kind.case).toBe("challenge");

    // Host approves: registers the pairing.
    await registerPairing(host, phone);
    const hosts = (await (await api("/hosts", {}, phone.token)).json()) as { hosts: Array<{ device_id: string; online: boolean }> };
    expect(hosts.hosts).toEqual([expect.objectContaining({ device_id: host.id, online: true })]);
    const clients = (await (await api("/pairings", {}, host.token)).json()) as { clients: Array<{ device_id: string }> };
    expect(clients.clients.map((c) => c.device_id)).toEqual([phone.id]);

    // Reconnect as a paired client.
    guestWs.close();
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 0 } });
    const clientWs = await mustConnect(phone, host.id);
    expect((await clientWs.nextOf("welcome")).role).toBe(Role.CLIENT);
    clientWs.close();
    hostWs.close();
  });

  it("relays signed payloads between client and host only, stamping the sender", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const a = await loggedIn("A");
    const b = await loggedIn("B");
    await pair(host, a);
    await pair(host, b);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const aWs = await mustConnect(a, host.id);
    const aWelcome = await aWs.nextOf("welcome");
    expect(aWelcome.peers.map((p) => p.deviceId)).toEqual([host.id]);
    const bWs = await mustConnect(b, host.id);
    await bWs.nextOf("welcome");

    const payload = new Uint8Array([0xde, 0xad, 0xbe, 0xef]);
    aWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: host.id /* spoof attempt */, payload } });
    const got = await hostWs.nextOf("relay");
    expect(got.fromDeviceId).toBe(a.id);
    expect(Array.from(got.payload)).toEqual(Array.from(payload));

    hostWs.send({ case: "relay", value: { toDeviceId: a.id, fromDeviceId: "", payload: new Uint8Array([1]) } });
    expect((await aWs.nextOf("relay")).fromDeviceId).toBe(host.id);

    // Client -> client is refused.
    aWs.send({ case: "relay", value: { toDeviceId: b.id, fromDeviceId: "", payload } });
    expect((await aWs.nextOf("error")).code).toBe(403);
    // Offline peer.
    hostWs.send({ case: "relay", value: { toDeviceId: "0".repeat(32), fromDeviceId: "", payload } });
    expect((await hostWs.nextOf("error")).code).toBe(404);
    // Clients can't open pairing windows.
    aWs.send({ case: "pairingWindow", value: { ttlSeconds: 300 } });
    expect((await aWs.nextOf("error")).code).toBe(403);
    // Garbage frame.
    aWs.ws.send(new Uint8Array([0xff, 0xff, 0xff]));
    expect((await aWs.nextOf("error")).code).toBe(400);
    for (const s of [aWs, bWs, hostWs]) s.close();
  });

  it("revoking a client kicks its live socket and blocks reconnects", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    await pair(host, phone);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const phoneWs = await mustConnect(phone, host.id);
    await phoneWs.nextOf("welcome");

    const t0 = Date.now();
    const res = await api(`/pairings/${phone.id}`, { method: "DELETE" }, host.token);
    expect(res.status).toBe(200);
    expect(((await res.json()) as { revoked: boolean }).revoked).toBe(true);
    const kick = await phoneWs.nextOf("kick");
    expect(kick.reason).toBe(KickReason.REVOKED);
    await phoneWs.waitClosed();
    expect(Date.now() - t0).toBeLessThan(1000);

    expect((await connect(phone, host.id)).status).toBe(403);
    const hosts = (await (await api("/hosts", {}, phone.token)).json()) as { hosts: unknown[] };
    expect(hosts.hosts).toEqual([]);
    hostWs.close();
  });

  it("a reconnecting device replaces its old socket", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const first = await mustConnect(host, host.id);
    await first.nextOf("welcome");
    const second = await mustConnect(host, host.id);
    await second.nextOf("welcome");
    expect((await first.nextOf("kick")).reason).toBe(KickReason.REPLACED);
    second.close();
  });

  // The bug: after a Wi-Fi -> 5G switch the phone's old socket never finished closing
  // (its network was gone), stayed first in getWebSockets(id), and relays to the phone
  // (the host's answer) went down the dead socket. Relays must reach the newest live one.
  it("relays to a reconnected device's new socket, not the replaced one", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    await pair(host, phone);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const oldPhone = await mustConnect(phone, host.id);
    await oldPhone.nextOf("welcome");
    const newPhone = await mustConnect(phone, host.id);
    await newPhone.nextOf("welcome");

    hostWs.send({ case: "relay", value: { toDeviceId: phone.id, fromDeviceId: "", payload: new Uint8Array([7]) } });
    const got = await newPhone.nextOf("relay");
    expect(Array.from(got.payload)).toEqual([7]);
    // And the phone can still reach the host from its new socket.
    newPhone.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: new Uint8Array([8]) } });
    expect(Array.from((await hostWs.nextOf("relay")).payload)).toEqual([8]);
    for (const s of [newPhone, hostWs]) s.close();
  });

  it("broadcasts host presence to clients and updates online state", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    await pair(host, phone);
    const phoneWs = await mustConnect(phone, host.id);
    expect((await phoneWs.nextOf("welcome")).hostOnline).toBe(false);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const p = await phoneWs.nextOf("presence");
    expect(p).toMatchObject({ online: true, peer: { deviceId: host.id, role: Role.HOST } });
    hostWs.close();
    const gone = await phoneWs.nextOf("presence");
    expect(gone.online).toBe(false);
    await new Promise((r) => setTimeout(r, 50));
    const hosts = (await (await api("/hosts", {}, phone.token)).json()) as { hosts: Array<{ online: boolean }> };
    expect(hosts.hosts[0]?.online).toBe(false);
    phoneWs.close();
  });

  it("heartbeat sweep closes silent sockets", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const ws = await mustConnect(host, host.id);
    await ws.nextOf("welcome");
    const stub = ROOMS.get(ROOMS.idFromName(host.id));
    // Age the socket's last activity past the timeout, then fire the alarm.
    await runInDurableObject(stub, async (_inst, state) => {
      for (const s of state.getWebSockets()) {
        const att = s.deserializeAttachment() as { lastActivity: number };
        att.lastActivity = Date.now() - 120_000;
        s.serializeAttachment(att);
      }
    });
    expect(await runDurableObjectAlarm(stub)).toBe(true);
    const closed = await ws.waitClosed();
    expect(closed.code).toBe(4000);
    // Offline, and last seen when it went silent, not when the sweep ran.
    const row = await (env as unknown as { DB: D1Database }).DB.prepare("SELECT online, last_seen_at FROM devices WHERE id = ?1").bind(host.id).first<{ online: number; last_seen_at: number }>();
    expect(row?.online).toBe(0);
    expect(Date.now() - (row?.last_seen_at ?? 0)).toBeGreaterThan(100_000);
  });

  it("text ping is auto-answered with pong", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const ws = await mustConnect(host, host.id);
    await ws.nextOf("welcome");
    const pong = new Promise<string>((resolve) => ws.ws.addEventListener("message", (e) => typeof e.data === "string" && resolve(e.data)));
    ws.ws.send("ping");
    expect(await pong).toBe("pong");
    ws.close();
  });

  it("pairing window closes on request and kicks guests", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const guest = await loggedIn("Guest");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 9999, windowToken: T } });
    await new Promise((r) => setTimeout(r, 50));
    const g = await mustConnect(guest, host.id);
    await g.nextOf("welcome");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 0 } });
    expect((await g.nextOf("kick")).reason).toBe(KickReason.PAIRING_CLOSED);
    expect((await connect(guest, host.id)).status).toBe(403);
    hostWs.close();
  });

  it("refuses to pair a client whose key doesn't match", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    const other = await loggedIn("Other");
    const res = await api("/pairings", {
      method: "POST",
      body: JSON.stringify({ client_device_id: phone.id, client_ed25519_public: b64url(other.pub) }),
    }, host.token);
    expect(res.status).toBe(409);
    // The key is mandatory (F-23): a caller that never saw the client's key can't pair it.
    const keyless = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: phone.id }) }, host.token);
    expect(keyless.status).toBe(400);
    const unknown = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: "a".repeat(32), client_ed25519_public: b64url(other.pub) }) }, host.token);
    expect(unknown.status).toBe(404);
  });
});

describe("room abuse limits (F-09)", () => {
  async function hostWithWindow() {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: T } });
    await new Promise((r) => setTimeout(r, 50));
    return { host, hostWs };
  }

  it("caps concurrent pairing guests; a guest reconnecting doesn't count against itself", async () => {
    const { host, hostWs } = await hostWithWindow();
    const guests = [];
    for (let i = 0; i < MAX_GUESTS; i++) {
      const g = await loggedIn(`Guest ${i}`);
      guests.push({ g, ws: await mustConnect(g, host.id) });
    }
    const extra = await connect(await loggedIn("One too many"), host.id);
    expect(extra.status).toBe(429);
    expect(extra.body).toContain("room_full");
    // Replacing an existing guest's socket is still allowed.
    const again = await mustConnect(guests[0]!.g, host.id);
    expect((await again.nextOf("welcome")).role).toBe(Role.PAIRING_GUEST);
    again.close();
    for (const { ws } of guests) ws.close();
    hostWs.close();
  });

  it("caps total sockets per room but never locks the host out", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const sockets = [];
    const hostWs = await mustConnect(host, host.id);
    const late = await loggedIn("Late");
    expect((await pairDevices(host, late, hostWs)).status).toBe(200);
    for (let i = 0; i < MAX_SOCKETS - 1; i++) {
      const c = await loggedIn(`Client ${i}`);
      expect((await pairDevices(host, c, hostWs)).status).toBe(200);
      sockets.push(await mustConnect(c, host.id));
    }
    expect((await connect(late, host.id)).status).toBe(429);
    // The host can still reconnect (replacing its own socket).
    const hostAgain = await mustConnect(host, host.id);
    expect((await hostAgain.nextOf("welcome")).role).toBe(Role.HOST);
    for (const s of [...sockets, hostWs, hostAgain]) s.close();
  });

  it("rate-limits frames per socket and closes a socket that keeps flooding", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const ws = await mustConnect(host, host.id);
    await ws.nextOf("welcome");
    const junk = new Uint8Array([0xff, 0xff, 0xff]); // malformed: answered with error 400 while under the limit
    for (let i = 0; i < FRAME_BURST + 10; i++) ws.ws.send(junk);
    const codes: number[] = [];
    for (let i = 0; i < FRAME_BURST + 10; i++) codes.push((await ws.nextOf("error")).code);
    expect(codes.slice(0, FRAME_BURST - 10).every((c) => c === 400)).toBe(true);
    expect(codes).toContain(429);
    for (let i = 0; i < MAX_RATE_VIOLATIONS + 20; i++) ws.ws.send(junk);
    expect((await ws.waitClosed()).code).toBe(CLOSE_RATE_LIMITED);
  });

  it("closes a guest that sends more pairing frames than a pairing needs", async () => {
    const { host, hostWs } = await hostWithWindow();
    const g = await loggedIn("Chatty guest");
    const gws = await mustConnect(g, host.id);
    await gws.nextOf("welcome");
    const msg = { kind: { case: "request" as const, value: { body: new Uint8Array([1]), mac: new Uint8Array(32), signature: new Uint8Array(64) } } };
    for (let i = 0; i < MAX_GUEST_PAIRING_FRAMES; i++) gws.send({ case: "pairing", value: { toDeviceId: "", fromDeviceId: "", message: msg } });
    for (let i = 0; i < MAX_GUEST_PAIRING_FRAMES; i++) expect((await hostWs.nextOf("pairing")).fromDeviceId).toBe(g.id);
    gws.send({ case: "pairing", value: { toDeviceId: "", fromDeviceId: "", message: msg } });
    expect((await gws.waitClosed()).code).toBe(CLOSE_RATE_LIMITED);
    hostWs.close();
  });

  it("closes a guest device that resumes the pairing-frame budget by reconnecting", async () => {
    const { host, hostWs } = await hostWithWindow();
    const g = await loggedIn("Reconnecting guest");
    const msg = { kind: { case: "request" as const, value: { body: new Uint8Array([1]), mac: new Uint8Array(32), signature: new Uint8Array(64) } } };
    const first = await mustConnect(g, host.id);
    await first.nextOf("welcome");
    for (let i = 0; i < MAX_GUEST_PAIRING_FRAMES; i++) first.send({ case: "pairing", value: { toDeviceId: "", fromDeviceId: "", message: msg } });
    for (let i = 0; i < MAX_GUEST_PAIRING_FRAMES; i++) await hostWs.nextOf("pairing");
    // A fresh socket for the same device doesn't get a fresh allowance (F-09).
    const second = await mustConnect(g, host.id);
    await second.nextOf("welcome");
    second.send({ case: "pairing", value: { toDeviceId: "", fromDeviceId: "", message: msg } });
    expect((await second.waitClosed()).code).toBe(CLOSE_RATE_LIMITED);
    hostWs.close();
  });

  it("limits guest joins per device and window, and a new window resets the allowance", async () => {
    const { host, hostWs } = await hostWithWindow();
    const g = await loggedIn("Rejoiner");
    for (let i = 0; i < MAX_GUEST_JOINS; i++) (await mustConnect(g, host.id)).close();
    const over = await connect(g, host.id);
    expect(over.status).toBe(429);
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 0 } });
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: T } });
    await new Promise((r) => setTimeout(r, 50));
    (await mustConnect(g, host.id)).close();
    hostWs.close();
  });

  it("closes a socket that sends text other than ping", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const ws = await mustConnect(host, host.id);
    await ws.nextOf("welcome");
    ws.ws.send("hello");
    expect((await ws.waitClosed()).code).toBe(CLOSE_UNSUPPORTED_DATA);
  });

  it("carries a flooding device's rate state over to its next socket", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const ws = await mustConnect(host, host.id);
    await ws.nextOf("welcome");
    const junk = new Uint8Array([0xff, 0xff, 0xff]);
    for (let i = 0; i < FRAME_BURST + 5; i++) ws.ws.send(junk);
    for (let i = 0; i < FRAME_BURST + 5; i++) await ws.nextOf("error");
    // Reconnecting replaces the socket but not the empty bucket: the first frame is still over the limit.
    const again = await mustConnect(host, host.id);
    await again.nextOf("welcome");
    again.ws.send(junk);
    expect((await again.nextOf("error")).code).toBe(429);
    again.close();
  });

  it("forgives rate violations over time", () => {
    const att = { violations: 10, violationsAt: 1_000 };
    decayViolations(att, 1_000 + VIOLATION_DECAY_MS * 3 + 1);
    expect(att.violations).toBe(7);
    decayViolations(att, 1_000 + VIOLATION_DECAY_MS * 100);
    expect(att.violations).toBe(0);
  });
});

describe("pairing window token (F-09/F-24)", () => {
  const token = new Uint8Array(16).map((_, i) => i + 1);
  const hex = Array.from(token, (b) => b.toString(16).padStart(2, "0")).join("");

  async function hostWithTokenWindow() {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: token } });
    await new Promise((r) => setTimeout(r, 50));
    return { host, hostWs };
  }

  it("admits only guests that present the window token, with the same 403 as a closed window", async () => {
    const { host, hostWs } = await hostWithTokenWindow();
    const stranger = await loggedIn("No invite");
    const missing = await connect(stranger, host.id);
    expect(missing.status).toBe(403);
    expect(missing.body).toContain("not_paired");
    expect((await connect(stranger, host.id, { [WINDOW_HEADER]: "00".repeat(16) })).status).toBe(403);
    const phone = await loggedIn("Phone");
    const ws = await mustConnect(phone, host.id, { [WINDOW_HEADER]: hex.toUpperCase() });
    expect((await ws.nextOf("welcome")).role).toBe(Role.PAIRING_GUEST);
    ws.close();
    hostWs.close();
  });

  it("devices without the invite can't take the guest slots", async () => {
    const { host, hostWs } = await hostWithTokenWindow();
    for (let i = 0; i < MAX_GUESTS + 2; i++) expect((await connect(await loggedIn(`Squatter ${i}`), host.id)).status).toBe(403);
    const phone = await loggedIn("Phone");
    const ws = await mustConnect(phone, host.id, { [WINDOW_HEADER]: hex });
    expect((await ws.nextOf("welcome")).role).toBe(Role.PAIRING_GUEST);
    ws.close();
    hostWs.close();
  });

  it("a new invite closes guests admitted under the old one", async () => {
    const { host, hostWs } = await hostWithTokenWindow();
    const phone = await loggedIn("Phone");
    const ws = await mustConnect(phone, host.id, { [WINDOW_HEADER]: hex });
    await ws.nextOf("welcome");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: new Uint8Array(16).fill(9) } });
    expect((await ws.nextOf("kick")).reason).toBe(KickReason.PAIRING_CLOSED);
    expect((await connect(phone, host.id, { [WINDOW_HEADER]: hex })).status).toBe(403);
    hostWs.close();
  });
});

describe("pickLiveSocket", () => {
  const OPEN = WebSocket.OPEN, CLOSING = WebSocket.CLOSING;
  const sock = (readyState: number, connectedAt: number, gone = false) => ({ readyState, a: { connectedAt, gone } });
  const pick = (ss: ReturnType<typeof sock>[]) => pickLiveSocket(ss, (s) => s.a);

  it("skips a replaced socket that never finished closing, even when it's listed first", () => {
    const dead = sock(CLOSING, 1), fresh = sock(OPEN, 2);
    expect(pick([dead, fresh])).toBe(fresh);
  });
  it("prefers the newest of two open sockets (old one not yet closed)", () => {
    const old = sock(OPEN, 1), fresh = sock(OPEN, 2);
    expect(pick([old, fresh])).toBe(fresh);
  });
  it("skips sockets already handled as gone", () => {
    const gone = sock(OPEN, 5, true), live = sock(OPEN, 2);
    expect(pick([gone, live])).toBe(live);
  });
  it("returns undefined when nothing is live", () => {
    expect(pick([sock(CLOSING, 1)])).toBeUndefined();
  });
});
