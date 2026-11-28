// Findings from the 2026-11-28 security pass against a local Worker (docs/progress.md).
import { describe, expect, it } from "vitest";
import { b64url } from "../src/crypto";
import { api, connect, loggedIn, mustConnect, pairDevices, raw } from "./helpers";
import { WINDOW_HEADER } from "../src/room";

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
