// Security log (always on, 30 days), purge, network blocks and auto-blocks.
import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import worker from "../src/index";
import type { Env } from "../src/env";
import {
  AUTH_OK_MS, AUTO_BLOCK_THRESHOLD, COUNTER_RETENTION_MS, CRASH_RETENTION_MS, SECURITY_RETENTION_MS, matchBlock, networkKey,
  normalizeBlockValue, parseCidr, parseIp, resetBlockCache, resetSecurityThrottle, type BlockRow,
} from "../src/security";
import { RULES } from "../src/ratelimit";
import { b64url, domainSeparated, utf8 } from "../src/crypto";
import { api, pairDevices, connect, loggedIn, mustConnect, newDevice, randomIp, sign, type TestDevice } from "./helpers";

const E = env as unknown as Env;
const DB = E.DB;
const DAY = 86_400_000;

type SecRow = { ts: number; ip: string; asn: number | null; country: string; event: string; device_id: string | null; outcome: string; detail: string };
const eventsFor = async (ip: string) =>
  (await DB.prepare(`SELECT * FROM security_events WHERE ip = ?1 ORDER BY id`).bind(ip).all<SecRow>()).results;

function fromIp(ip: string, path: string, init: RequestInit = {}, token?: string, cf?: Record<string, unknown>) {
  const headers = new Headers(init.headers);
  headers.set("CF-Connecting-IP", ip);
  if (token) headers.set("Authorization", `Bearer ${token}`);
  if (init.body) headers.set("Content-Type", "application/json");
  return worker.fetch(new Request(`https://farhand.test/api/v1${path}`, { ...init, headers, ...(cf ? { cf } : {}) } as RequestInit), E);
}

async function pair(host: TestDevice, client: TestDevice) {
  expect((await pairDevices(host, client)).status).toBe(200);
}

async function cron(at = Date.now()) {
  await worker.scheduled!({ scheduledTime: at, cron: "17 * * * *", noRetry() {} } as ScheduledController, E);
}

async function block(kind: string, value: string, until: number | null = null) {
  await DB.prepare(`INSERT INTO blocked_networks (kind, value, reason, created_at, until, auto) VALUES (?1, ?2, 'test', ?3, ?4, 0)`).bind(kind, value, Date.now(), until).run();
  resetBlockCache();
}

describe("security log", () => {
  it("records bad bearer tokens with the full IP, ASN and country", async () => {
    const ip = "2001:db8:1234:5678:9abc:def0:1234:5678";
    const res = await fromIp(ip, "/hosts", {}, "v1.bogus.token", { country: "NL", asn: 64512 });
    expect(res.status).toBe(401);
    const [row] = await eventsFor(ip);
    expect(row).toMatchObject({ ip, asn: 64512, country: "NL", event: "auth_failed", outcome: "unauthorized", detail: "bearer" });
  });

  it("records failed token requests, registrations and rate-limit hits", async () => {
    const ip = randomIp();
    const res = await fromIp(ip, "/auth/token", { method: "POST", body: JSON.stringify({ challenge: "1.2.3" }) });
    expect(res.status).toBe(401);
    expect((await eventsFor(ip)).map((r) => [r.event, r.outcome])).toEqual([["auth_failed", "bad_challenge"]]);

    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const reg = await DB.prepare(`SELECT event, outcome FROM security_events WHERE event = 'device_registered' AND device_id = ?1`).bind(d.id).first();
    expect(reg).toEqual({ event: "device_registered", outcome: "mac" });

    const rlIp = randomIp();
    for (let i = 0; i < RULES.authPerIp.limit; i++) await fromIp(rlIp, "/auth/challenge", { method: "POST", body: "{}" });
    expect((await fromIp(rlIp, "/auth/challenge", { method: "POST", body: "{}" })).status).toBe(429);
    expect((await eventsFor(rlIp)).map((r) => [r.event, r.detail])).toEqual([["rate_limited", "/api/v1/auth/challenge"]]);
  });

  it("records revokes and a revoked device trying to reconnect", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone");
    await pair(host, phone);
    const hostIp = randomIp();
    expect((await fromIp(hostIp, `/pairings/${phone.id}`, { method: "DELETE" }, host.token)).status).toBe(200);
    expect((await eventsFor(hostIp)).map((r) => [r.event, r.device_id, r.outcome])).toEqual([["revoke", phone.id, "revoked"]]);
    const phoneIp = randomIp();
    const res = await fromIp(phoneIp, `/rooms/${host.id}/ws`, { headers: { Upgrade: "websocket" } }, phone.token);
    expect(res.status).toBe(403);
    expect((await eventsFor(phoneIp)).map((r) => [r.event, r.device_id])).toEqual([["revoked_retry", phone.id]]);
  });

  it("records pairing failures from the room: wrong invite and rejected code", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const guest = await loggedIn("iPhone");
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const token = crypto.getRandomValues(new Uint8Array(16));
    const hexToken = Array.from(token, (b) => b.toString(16).padStart(2, "0")).join("");
    hostWs.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: token } });
    await new Promise((r) => setTimeout(r, 50));

    const badIp = randomIp();
    const bad = await fromIp(badIp, `/rooms/${host.id}/ws`, { headers: { Upgrade: "websocket", "X-Farhand-Window": "00".repeat(16) } }, guest.token, { asn: 64999, country: "FR" });
    expect(bad.status).toBe(403);
    await new Promise((r) => setTimeout(r, 50)); // logged after the answer (W10)
    expect((await eventsFor(badIp)).map((r) => [r.event, r.outcome, r.asn, r.country])).toEqual([["pair_failed", "bad_window", 64999, "FR"]]);

    const goodIp = randomIp();
    const res = await fromIp(goodIp, `/rooms/${host.id}/ws`, { headers: { Upgrade: "websocket", "X-Farhand-Window": hexToken } }, guest.token);
    expect(res.status).toBe(101);
    const { Socket } = await import("./helpers");
    const guestWs = new Socket(res.webSocket!);
    await guestWs.nextOf("welcome");
    const { create, toBinary } = await import("@bufbuild/protobuf");
    const { PairResultBodySchema } = await import("../src/gen/farhand/v1/pairing_pb");
    const body = toBinary(PairResultBodySchema, create(PairResultBodySchema, { hostDeviceId: host.id, clientDeviceId: guest.id, approved: false }));
    hostWs.send({ case: "pairing", value: { toDeviceId: guest.id, fromDeviceId: "", message: { kind: { case: "result", value: { body, signature: new Uint8Array(64) } } } } });
    await guestWs.nextOf("pairing");
    await new Promise((r) => setTimeout(r, 50));
    expect((await eventsFor(goodIp)).map((r) => [r.event, r.outcome, r.device_id])).toEqual([["pair_failed", "rejected", guest.id]]);
    hostWs.close();
    guestWs.close();
  });

  it("purges security events after 30 days and crash reports after 90", async () => {
    const now = Date.now();
    const ip = randomIp();
    const ins = (ts: number, ev: string) => DB.prepare(`INSERT INTO security_events (ts, ip, event) VALUES (?1, ?2, ?3)`).bind(ts, ip, ev).run();
    await ins(now - SECURITY_RETENTION_MS - 60_000, "old");
    await ins(now - SECURITY_RETENTION_MS + 3600_000, "recent");
    const tag = crypto.randomUUID().slice(0, 12);
    const crash = (ts: number, t: string) => DB.prepare(`INSERT INTO crash_reports (ts, kind, exception_type) VALUES (?1, 'crash', ?2)`).bind(ts, t).run();
    await crash(now - CRASH_RETENTION_MS - 60_000, `old-${tag}`);
    await crash(now - CRASH_RETENTION_MS + 3600_000, `new-${tag}`);
    await cron(now);
    expect((await eventsFor(ip)).map((r) => r.event)).toEqual(["recent"]);
    const crashes = await DB.prepare(`SELECT exception_type AS t FROM crash_reports WHERE exception_type LIKE ?1`).bind(`%-${tag}`).all<{ t: string }>();
    expect(crashes.results.map((r) => r.t)).toEqual([`new-${tag}`]);
  });
});

describe("network blocks", () => {
  it("parses IPv4, IPv6 (compressed, mapped, embedded v4) and CIDRs", () => {
    expect(parseIp("10.0.0.1")).toEqual({ v6: false, n: 0x0a000001n });
    expect(parseIp("::ffff:10.0.0.1")).toEqual({ v6: false, n: 0x0a000001n });
    expect(parseIp("2001:db8::1")).toEqual({ v6: true, n: (0x20010db8n << 96n) | 1n });
    expect(parseIp("::")).toEqual({ v6: true, n: 0n });
    expect(parseIp("64:ff9b::1.2.3.4")?.n).toBe((0x64n << 112n) | (0xff9bn << 96n) | 0x01020304n);
    for (const bad of ["", "1.2.3", "256.1.1.1", "1:2:3:4:5:6:7:8:9", "2001:db8::1::2", "gggg::1", "1.2.3.4/24"]) expect(parseIp(bad), bad).toBeNull();
    expect(parseCidr("10.0.0.0/8")).toBeTruthy();
    expect(parseCidr("2001:db8::/129")).toBeNull();
    expect(parseCidr("10.0.0.0/33")).toBeNull();
    expect(normalizeBlockValue("asn", "AS64500")).toBe("64500");
    expect(normalizeBlockValue("asn", "x")).toBeNull();
    expect(normalizeBlockValue("cidr", "2001:DB8::/32")).toBe("2001:db8::/32");
    expect(normalizeBlockValue("ip", "nope")).toBeNull();
    expect(normalizeBlockValue("range", "1.2.3.4")).toBeNull();
  });

  it("matches ip, cidr (v4 and v6) and asn rules, honouring until", () => {
    const now = Date.now();
    const row = (kind: BlockRow["kind"], value: string, until: number | null = null): BlockRow => ({ id: 1, kind, value, reason: "", created_at: 0, until, auto: 0 });
    expect(matchBlock([row("ip", "10.1.2.3")], "10.1.2.3", null, now)).toBeTruthy();
    expect(matchBlock([row("ip", "10.1.2.3")], "10.1.2.4", null, now)).toBeNull();
    expect(matchBlock([row("ip", "2001:db8::1")], "2001:0db8:0:0:0:0:0:1", null, now)).toBeTruthy();
    expect(matchBlock([row("cidr", "10.1.0.0/16")], "10.1.200.3", null, now)).toBeTruthy();
    expect(matchBlock([row("cidr", "10.1.0.0/16")], "10.2.0.1", null, now)).toBeNull();
    expect(matchBlock([row("cidr", "10.1.0.0/16")], "::ffff:10.1.0.9", null, now)).toBeTruthy();
    expect(matchBlock([row("cidr", "2001:db8:abcd::/48")], "2001:db8:abcd:12::7", null, now)).toBeTruthy();
    expect(matchBlock([row("cidr", "2001:db8:abcd::/48")], "2001:db8:abce::7", null, now)).toBeNull();
    expect(matchBlock([row("cidr", "0.0.0.0/0")], "2001:db8::1", null, now)).toBeNull(); // families never cross
    expect(matchBlock([row("asn", "64500")], "1.1.1.1", 64500, now)).toBeTruthy();
    expect(matchBlock([row("asn", "64500")], "1.1.1.1", 64501, now)).toBeNull();
    expect(matchBlock([row("ip", "10.1.2.3", now - 1)], "10.1.2.3", null, now)).toBeNull();
    expect(matchBlock([row("ip", "10.1.2.3", now + 60_000)], "10.1.2.3", null, now)).toBeTruthy();
  });

  it("refuses /api/v1 requests from a blocked IP, range or ASN with 403 and logs them", async () => {
    const ip = randomIp();
    await block("ip", ip);
    const res = await fromIp(ip, "/health");
    expect(res.status).toBe(403);
    expect(await res.json()).toMatchObject({ error: "blocked" });
    expect((await eventsFor(ip)).map((r) => [r.event, r.outcome])).toEqual([["blocked", "ip"]]);
    expect((await fromIp(randomIp(), "/health")).status).toBe(200);

    await block("cidr", "2001:db8:dead::/48");
    expect((await fromIp("2001:db8:dead:1::5", "/health")).status).toBe(403);
    expect((await fromIp("2001:db8:beef::5", "/health")).status).toBe(200);

    await block("asn", "64666");
    expect((await fromIp(randomIp(), "/health", {}, undefined, { asn: 64666 })).status).toBe(403);
    expect((await fromIp(randomIp(), "/health", {}, undefined, { asn: 64667 })).status).toBe(200);
    // Public pages are not affected.
    const page = await worker.fetch(new Request("https://farhand.test/pair", { headers: { "CF-Connecting-IP": ip } }), E);
    expect(page.status).toBe(200);
  });

  it("ignores expired blocks", async () => {
    const ip = randomIp();
    await block("ip", ip, Date.now() - 1000);
    expect((await fromIp(ip, "/health")).status).toBe(200);
  });

  const insEvents = (now: number, ip: string, event: string, outcome: string, n: number) => DB.batch(Array.from({ length: n }, (_, i) =>
    DB.prepare(`INSERT INTO security_events (ts, ip, asn, event, outcome) VALUES (?1, ?2, 64500, ?3, ?4)`).bind(now - 60_000 - i * 1000, ip, event, outcome)));
  const blocksFor = async (...values: string[]) =>
    (await DB.prepare(`SELECT kind, value, until, auto FROM blocked_networks WHERE value IN (${values.map((_, i) => `?${i + 1}`).join(",")})`).bind(...values)
      .all<{ kind: string; value: string; until: number; auto: number }>()).results;

  it("the cron auto-blocks an IP with too many hostile failures in an hour, for 24 h, once", async () => {
    const now = Date.now();
    const noisy = randomIp();
    const borderline = randomIp();
    const expiredOnly = randomIp();
    await insEvents(now, noisy, "pair_failed", "bad_window", 20);
    await insEvents(now, noisy, "auth_failed", "bad_signature", AUTO_BLOCK_THRESHOLD - 19);
    await insEvents(now, borderline, "pair_failed", "bad_window", AUTO_BLOCK_THRESHOLD);
    await insEvents(now, expiredOnly, "auth_failed", "token_expired", AUTO_BLOCK_THRESHOLD + 10);
    // Old failures don't count.
    await DB.prepare(`INSERT INTO security_events (ts, ip, event, outcome) VALUES (?1, ?2, 'pair_failed', 'bad_window')`).bind(now - 2 * 3600_000, borderline).run();
    await cron(now);
    const blocks = await blocksFor(noisy, borderline, expiredOnly);
    expect(blocks).toHaveLength(1);
    expect(blocks[0]).toMatchObject({ kind: "ip", value: noisy, auto: 1 });
    expect(blocks[0]!.until).toBe(now + DAY);
    expect((await eventsFor(noisy)).some((r) => r.event === "auto_block")).toBe(true);
    resetBlockCache();
    expect((await fromIp(noisy, "/health")).status).toBe(403);
    expect((await fromIp(borderline, "/health")).status).toBe(200);
    await cron(now + 60_000);
    expect((await DB.prepare(`SELECT COUNT(*) AS n FROM blocked_networks WHERE value = ?1`).bind(noisy).first<{ n: number }>())?.n).toBe(1);
  });

  it("never auto-blocks for what others decide or what honest apps do: rejected pairings, missing or stale bearers (W1)", async () => {
    const now = Date.now();
    const rejected = randomIp();
    const bearers = randomIp();
    await insEvents(now, rejected, "pair_failed", "rejected", AUTO_BLOCK_THRESHOLD + 20);
    await insEvents(now, rejected, "pair_failed", "expired", AUTO_BLOCK_THRESHOLD + 20);
    await insEvents(now, bearers, "auth_failed", "no_token", AUTO_BLOCK_THRESHOLD + 20);
    await insEvents(now, bearers, "auth_failed", "unauthorized", AUTO_BLOCK_THRESHOLD + 20);
    // End to end: requests without a bearer are logged as no_token, forged ones as unauthorized.
    const live = randomIp();
    for (let i = 0; i < AUTO_BLOCK_THRESHOLD + 5; i++) expect((await fromIp(live, "/hosts")).status).toBe(401);
    expect((await fromIp(live, "/hosts", {}, "v1.bogus.token")).status).toBe(401);
    expect([...new Set((await eventsFor(live)).map((r) => `${r.event}:${r.outcome}`))].sort()).toEqual(["auth_failed:no_token", "auth_failed:unauthorized"]);
    await cron(now + 1000);
    expect(await blocksFor(rejected, bearers, live)).toEqual([]);
    resetBlockCache();
    for (const ip of [rejected, bearers, live]) expect((await fromIp(ip, "/health")).status).toBe(200);
  });

  it("counts and blocks IPv6 by /64, so rotating addresses inside one doesn't evade it (W1)", async () => {
    const now = Date.now();
    const g = () => Math.floor(Math.random() * 0xffff).toString(16);
    const prefix = `2001:db8:${g()}:${g()}`;
    // Fewer than the threshold per address, more in total.
    for (let i = 0; i < 4; i++) await insEvents(now, `${prefix}:0:0:0:${i + 1}`, "auth_failed", "bad_signature", 10);
    await cron(now);
    const blocks = await blocksFor(`${prefix}::/64`);
    expect(blocks).toHaveLength(1);
    expect(blocks[0]).toMatchObject({ kind: "cidr", auto: 1, until: now + DAY });
    resetBlockCache();
    expect((await fromIp(`${prefix}:aaaa:bbbb:cccc:dddd`, "/health")).status).toBe(403);
    expect((await fromIp(`${prefix}::1`, "/health")).status).toBe(403);
    expect((await fromIp(`2001:db8:${g()}:1::1`, "/health")).status).toBe(200);
    expect(networkKey("2001:DB8:1:2:3:4:5:6")).toBe("2001:db8:1:2::/64");
    expect(networkKey("::ffff:10.1.2.3")).toBe("10.1.2.3");
    expect(networkKey("nonsense")).toBeNull();
  });

  it("doesn't auto-block a network that also authenticated a device: it is logged as skipped (W1)", async () => {
    const now = Date.now();
    const shared = randomIp();
    // A real device signs in from the address (a shared NAT), and someone else misbehaves behind it.
    const d = await newDevice("Phone behind NAT");
    const { challenge } = (await (await fromIp(shared, "/auth/challenge", { method: "POST", body: "{}" })).json()) as { challenge: string };
    const signature = await sign(d, domainSeparated("farhand/v1/auth", utf8(challenge)));
    const tok = await fromIp(shared, "/auth/token", { method: "POST", body: JSON.stringify({
      challenge, ed25519_public: b64url(d.pub), x25519_public: b64url(d.x), signature: b64url(signature), name: d.name, platform: d.platform, app_version: "0.9.0",
    }) });
    expect(tok.status).toBe(200);
    expect(await DB.prepare(`SELECT network FROM auth_ok_networks WHERE network = ?1`).bind(shared).first()).toEqual({ network: shared });
    await insEvents(now, shared, "pair_failed", "bad_window", AUTO_BLOCK_THRESHOLD + 10);
    await cron(now);
    expect(await blocksFor(shared)).toEqual([]);
    expect((await eventsFor(shared)).filter((r) => r.event === "auto_block").map((r) => r.outcome)).toEqual(["skipped_authenticated"]);
    // Once the sign-in is older than the shield (and purged), the same failures do block.
    await DB.prepare(`UPDATE auth_ok_networks SET at = ?2 WHERE network = ?1`).bind(shared, now - AUTH_OK_MS - 1).run();
    await cron(now + 1000);
    expect(await DB.prepare(`SELECT network FROM auth_ok_networks WHERE network = ?1`).bind(shared).first()).toBeNull();
    expect(await blocksFor(shared)).toHaveLength(1);
  });

  it("a flood of missing or forged bearers is capped in D1: log rows and the failure counter (W3)", async () => {
    resetSecurityThrottle();
    const ip = randomIp();
    const fails = async () => (await DB.prepare(`SELECT COALESCE(SUM(value), 0) AS n FROM daily_counters WHERE metric = 'auth' AND key = 'fail:unauthorized'`).first<{ n: number }>())!.n;
    const before = await fails();
    for (let i = 0; i < 150; i++) expect((await fromIp(ip, "/hosts", {}, i % 2 ? "v1.bogus.token" : undefined)).status).toBe(401);
    // 40 a minute per network and isolate (twice that if the minute turned over mid-test).
    expect((await eventsFor(ip)).length).toBeLessThanOrEqual(80);
    expect((await fails()) - before).toBeLessThanOrEqual(80);
    expect((await fails()) - before).toBeGreaterThan(0);
    // Rotating addresses inside one IPv6 /64 shares the same allowance.
    resetSecurityThrottle();
    const prefix = `2001:db8:${Math.floor(Math.random() * 0xffff).toString(16)}:77`;
    for (let i = 0; i < 150; i++) await fromIp(`${prefix}::${(i + 1).toString(16)}`, "/hosts");
    const rows = await DB.prepare(`SELECT COUNT(*) AS n FROM security_events WHERE ip LIKE ?1`).bind(`${prefix}::%`).first<{ n: number }>();
    expect(rows!.n).toBeLessThanOrEqual(80);
  });

  it("the cron purges daily totals older than 400 days (W3)", async () => {
    const now = Date.now();
    const tag = `purge-${crypto.randomUUID().slice(0, 8)}`;
    const day = (ago: number) => new Date(now - ago * DAY).toISOString().slice(0, 10);
    for (const ago of [500, 401, 399, 0]) await DB.prepare(`INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, 'test', ?2, 1)`).bind(day(ago), tag).run();
    expect(COUNTER_RETENTION_MS).toBe(400 * DAY);
    await cron(now);
    const left = await DB.prepare(`SELECT day FROM daily_counters WHERE metric = 'test' AND key = ?1 ORDER BY day`).bind(tag).all<{ day: string }>();
    expect(left.results.map((r) => r.day)).toEqual([day(399), day(0)]);
  });

  it("security log keeps working for devices that opted out of analytics", async () => {
    const d = await loggedIn();
    await api("/telemetry/preference", { method: "PUT", body: JSON.stringify({ enabled: false }) }, d.token);
    const ip = randomIp();
    const res = await connect(d, "0".repeat(32), { "CF-Connecting-IP": ip });
    expect(res.status).toBe(403); // not paired, no window
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    await pair(host, d);
    await api(`/pairings/${d.id}`, { method: "DELETE" }, host.token);
    expect((await connect(d, host.id, { "CF-Connecting-IP": ip })).status).toBe(403);
    expect((await eventsFor(ip)).map((r) => r.event)).toEqual(["revoked_retry"]);
  });
});
