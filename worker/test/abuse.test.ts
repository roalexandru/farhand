// Abuse controls from the security review: single-use challenges and D1 rate limits (F-08).
import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import worker from "../src/index";
import type { Env } from "../src/env";
import { b64url, domainSeparated, utf8 } from "../src/crypto";
import { clientIp, MAX_WINDOW_MS, rateLimit, RULES } from "../src/ratelimit";
import { api, loggedIn, newDevice, randomIp, sign, type TestDevice } from "./helpers";

const DB = (env as unknown as Env).DB;

async function challengeFrom(ip: string): Promise<Response> {
  return api("/auth/challenge", { method: "POST", body: "{}", headers: { "CF-Connecting-IP": ip } });
}

async function tokenRequest(d: TestDevice, challenge: string, ip = randomIp()): Promise<Response> {
  const signature = await sign(d, domainSeparated("farhand/v1/auth", utf8(challenge)));
  return api("/auth/token", {
    method: "POST",
    headers: { "CF-Connecting-IP": ip },
    body: JSON.stringify({
      challenge, ed25519_public: b64url(d.pub), x25519_public: b64url(d.x), signature: b64url(signature), name: d.name, platform: d.platform,
    }),
  });
}

describe("single-use auth challenges", () => {
  it("a challenge redeems once; replays and reuse with another key fail", async () => {
    const a = await newDevice("A");
    const b = await newDevice("B");
    const { challenge } = (await (await challengeFrom(randomIp())).json()) as { challenge: string };
    expect((await tokenRequest(a, challenge)).status).toBe(200);
    const replay = await tokenRequest(a, challenge);
    expect(replay.status).toBe(401);
    expect(((await replay.json()) as { error: string }).error).toBe("challenge_used");
    expect((await tokenRequest(b, challenge)).status).toBe(401);
  });

  it("a rejected request does not use up the challenge", async () => {
    const d = await newDevice();
    const { challenge } = (await (await challengeFrom(randomIp())).json()) as { challenge: string };
    const badSig = await sign(d, domainSeparated("farhand/v1/auth", utf8(challenge + "x")));
    const bad = await api("/auth/token", {
      method: "POST",
      body: JSON.stringify({ challenge, ed25519_public: b64url(d.pub), x25519_public: b64url(d.x), signature: b64url(badSig), name: "x", platform: "PLATFORM_IOS" }),
    });
    expect(bad.status).toBe(401);
    expect((await tokenRequest(d, challenge)).status).toBe(200);
  });
});

describe("rate limits", () => {
  it("limits unauthenticated auth calls per IP, with Retry-After", async () => {
    const ip = randomIp();
    for (let i = 0; i < RULES.authPerIp.limit; i++) expect((await challengeFrom(ip)).status).toBe(200);
    const res = await challengeFrom(ip);
    expect(res.status).toBe(429);
    expect(((await res.json()) as { error: string }).error).toBe("rate_limited");
    expect(Number(res.headers.get("Retry-After"))).toBeGreaterThan(0);
    // Another IP is unaffected.
    expect((await challengeFrom(randomIp())).status).toBe(200);
  });

  it("limits new registrations per IP but lets known devices re-authenticate", async () => {
    const ip = randomIp();
    const known = await newDevice("Known");
    let { challenge } = (await (await challengeFrom(randomIp())).json()) as { challenge: string };
    expect((await tokenRequest(known, challenge, ip)).status).toBe(200);
    for (let i = 1; i < RULES.registerPerIp.limit; i++) {
      ({ challenge } = (await (await challengeFrom(randomIp())).json()) as { challenge: string });
      expect((await tokenRequest(await newDevice(), challenge, ip)).status).toBe(200);
    }
    ({ challenge } = (await (await challengeFrom(randomIp())).json()) as { challenge: string });
    expect((await tokenRequest(await newDevice(), challenge, ip)).status).toBe(429);
    ({ challenge } = (await (await challengeFrom(randomIp())).json()) as { challenge: string });
    expect((await tokenRequest(known, challenge, ip)).status).toBe(200);
  });

  it("limits authenticated calls per device across IPs", async () => {
    const d = await loggedIn();
    for (let i = 0; i < RULES.apiPerDevice.limit; i++) expect((await api("/me", {}, d.token)).status).toBe(200);
    expect((await api("/me", {}, d.token)).status).toBe(429);
    // Someone else is unaffected.
    expect((await api("/me", {}, (await loggedIn()).token)).status).toBe(200);
  });

  it("limits authenticated calls per IP", async () => {
    const ip = randomIp();
    const now = Date.now();
    // Pre-fill the bucket instead of sending 600 requests.
    const windowStart = now - (now % RULES.apiPerIp.windowMs);
    await DB.prepare("INSERT INTO rate_limits (key, window_start, count) VALUES (?1, ?2, ?3)")
      .bind(`${RULES.apiPerIp.name}:${ip}`, windowStart, RULES.apiPerIp.limit).run();
    const d = await loggedIn();
    const res = await api("/me", { headers: { "CF-Connecting-IP": ip } }, d.token);
    expect(res.status).toBe(429);
  });

  it("refuses bad tokens without writing to D1", async () => {
    const ip = randomIp();
    for (let i = 0; i < 5; i++) expect((await api("/me", { headers: { "CF-Connecting-IP": ip } }, "garbage")).status).toBe(401);
    const row = await DB.prepare("SELECT count FROM rate_limits WHERE key = ?1").bind(`${RULES.apiPerIp.name}:${ip}`).first();
    expect(row).toBeNull();
  });

  it("stops writing to D1 for a key this isolate already saw over its limit", async () => {
    const e = env as unknown as Env;
    const rule = { name: "t_cache", limit: 1, windowMs: 60_000 };
    const t0 = 1_900_000_000_000;
    await rateLimit(e, rule, "y", t0);
    await expect(rateLimit(e, rule, "y", t0 + 1)).rejects.toMatchObject({ status: 429 });
    await expect(rateLimit(e, rule, "y", t0 + 2)).rejects.toMatchObject({ status: 429 });
    const row = await DB.prepare("SELECT count FROM rate_limits WHERE key = ?1").bind("t_cache:y").first<{ count: number }>();
    expect(row?.count).toBe(2); // the third call was refused from memory
  });

  it("starts a fresh window after the old one ends", async () => {
    const e = env as unknown as Env;
    const rule = { name: "t_window", limit: 2, windowMs: 60_000 };
    const t0 = 1_800_000_000_000;
    await rateLimit(e, rule, "x", t0);
    await rateLimit(e, rule, "x", t0 + 1);
    await expect(rateLimit(e, rule, "x", t0 + 2)).rejects.toMatchObject({ status: 429 });
    await expect(rateLimit(e, rule, "x", t0 + 60_000)).resolves.toBeUndefined();
  });

  it("keys IPv6 callers by /64 and unwraps IPv4-mapped addresses", () => {
    const req = (ip?: string) => new Request("https://x/", { headers: ip ? { "CF-Connecting-IP": ip } : {} });
    expect(clientIp(req("203.0.113.9"))).toBe("203.0.113.9");
    expect(clientIp(req())).toBe("unknown");
    expect(clientIp(req("2001:db8:1:2:aaaa::1"))).toBe("2001:db8:1:2::/64");
    expect(clientIp(req("2001:0db8:0001:0002:ffff:ffff:ffff:ffff"))).toBe("2001:db8:1:2::/64");
    expect(clientIp(req("2001:db8::5"))).toBe("2001:db8:0:0::/64");
    expect(clientIp(req("::ffff:198.51.100.7"))).toBe("198.51.100.7");
  });
});

describe("scheduled cleanup", () => {
  it("purges expired challenge ids and stale rate-limit rows, keeping live ones", async () => {
    const now = Date.now();
    await DB.batch([
      DB.prepare("INSERT INTO used_challenges (id, expires_at) VALUES ('old-ch', ?1), ('live-ch', ?2)").bind(now - 1, now + 60_000),
      DB.prepare("INSERT INTO rate_limits (key, window_start, count) VALUES ('t:old', ?1, 1), ('t:live', ?2, 1)").bind(now - MAX_WINDOW_MS - 1, now),
    ]);
    await worker.scheduled({ cron: "17 * * * *", scheduledTime: now, type: "scheduled", noRetry() {} } as ScheduledController, env as unknown as Env);
    const ch = await DB.prepare("SELECT id FROM used_challenges WHERE id IN ('old-ch','live-ch')").all<{ id: string }>();
    expect(ch.results.map((r) => r.id)).toEqual(["live-ch"]);
    const rl = await DB.prepare("SELECT key FROM rate_limits WHERE key IN ('t:old','t:live')").all<{ key: string }>();
    expect(rl.results.map((r) => r.key)).toEqual(["t:live"]);
  });
});

