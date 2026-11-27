import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { api, connect, loggedIn, mustConnect, type TestDevice } from "./helpers";
import { KickReason, Role } from "../src/gen/farhand/v1/signaling_pb";
import { b64url } from "../src/crypto";
import type { HostRoom } from "../src/room";

const ROOMS = (env as unknown as { ROOMS: DurableObjectNamespace<HostRoom> }).ROOMS;

async function pair(host: TestDevice, client: TestDevice) {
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
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300 } });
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
    await pair(host, phone);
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
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 9999 } });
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
    const unknown = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: "a".repeat(32) }) }, host.token);
    expect(unknown.status).toBe(404);
  });
});
