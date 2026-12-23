import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { MAX_TURN_TTL_SECONDS, MIN_TURN_TTL_SECONDS, TURN_TTL_SECONDS, iceServers, turnTtl } from "../src/turn";
import { APPLE_TOKEN_MAX_AGE_MS, appleNonce, verifyAppleIdentityToken } from "../src/apple";
import type { Env } from "../src/env";
import worker from "../src/index";
import { api, pairDevices, loggedIn, randomIp, raw, type TestDevice } from "./helpers";
import { RULES } from "../src/ratelimit";
import { b64url } from "../src/crypto";

const baseEnv = env as unknown as Env;
const DB = baseEnv.DB;

type IceBody = { ice_servers: Array<{ urls: string[]; username?: string }>; force_relay: boolean; ttl_seconds: number };
const getIce = async (d: TestDevice) => (await (await api("/ice", {}, d.token)).json()) as IceBody;
const hasTurn = (b: IceBody) => b.ice_servers.some((s) => !!s.username);

async function pair(host: TestDevice, client: TestDevice) {
  expect((await pairDevices(host, client)).status).toBe(200);
}

describe("ICE servers", () => {
  it("caps TURN per client IP and falls back to STUN-only (F-07)", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    await pair(host, phone);
    const ip = randomIp();
    const now = Date.now();
    const windowStart = now - (now % RULES.turnPerIp.windowMs);
    await DB.prepare("INSERT INTO rate_limits (key, window_start, count) VALUES (?1, ?2, ?3)")
      .bind(`${RULES.turnPerIp.name}:${ip}`, windowStart, RULES.turnPerIp.limit).run();
    const res = (await (await api("/ice", { headers: { "CF-Connecting-IP": ip } }, phone.token)).json()) as IceBody;
    expect(hasTurn(res)).toBe(false);
    expect(res.ice_servers.length).toBeGreaterThan(0);
  });

  it("gives an unpaired device STUN only, even with TURN configured (F-07)", async () => {
    const d = await loggedIn();
    const res = await getIce(d);
    expect(res.ice_servers).toEqual([{ urls: ["stun:stun.cloudflare.com:3478"] }]);
    expect(res.force_relay).toBe(false);
  });

  it("mints short-lived TURN only for paired hosts and clients, and stops after revoke", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("Phone");
    await pair(host, phone);
    for (const d of [host, phone]) {
      const res = await getIce(d);
      expect(hasTurn(res)).toBe(true);
      expect(res.ttl_seconds).toBe(TURN_TTL_SECONDS);
      expect(res.ttl_seconds).toBeLessThanOrEqual(MAX_TURN_TTL_SECONDS);
    }
    expect((await api(`/pairings/${phone.id}`, { method: "DELETE" }, host.token)).status).toBe(200);
    expect(hasTurn(await getIce(phone))).toBe(false);
    expect(hasTurn(await getIce(host))).toBe(false);
  });

  it("rate-limits /ice per device", async () => {
    const d = await loggedIn();
    for (let i = 0; i < 10; i++) expect((await api("/ice", {}, d.token)).status).toBe(200);
    const res = await api("/ice", {}, d.token);
    expect(res.status).toBe(429);
    expect(Number(res.headers.get("Retry-After"))).toBeGreaterThan(0);
  });

  it("clamps the TURN TTL override", () => {
    expect(turnTtl({ ...baseEnv, TURN_TTL_SECONDS: undefined })).toBe(TURN_TTL_SECONDS);
    expect(turnTtl({ ...baseEnv, TURN_TTL_SECONDS: "garbage" })).toBe(TURN_TTL_SECONDS);
    expect(turnTtl({ ...baseEnv, TURN_TTL_SECONDS: "5" })).toBe(MIN_TURN_TTL_SECONDS);
    expect(turnTtl({ ...baseEnv, TURN_TTL_SECONDS: "999999" })).toBe(MAX_TURN_TTL_SECONDS);
    expect(turnTtl({ ...baseEnv, TURN_TTL_SECONDS: "300" })).toBe(300);
  });

  it("honors force_relay query flag", async () => {
    const d = await loggedIn();
    const res = (await (await api("/ice?force_relay=1", {}, d.token)).json()) as { force_relay: boolean };
    expect(res.force_relay).toBe(true);
  });

  it("mints TURN credentials and drops port 53", async () => {
    const { servers, ttl } = await iceServers({ ...baseEnv, TURN_KEY_ID: "kid", TURN_KEY_API_TOKEN: "turn-token", FORCE_RELAY: "true" }, true);
    expect(ttl).toBeGreaterThan(0);
    expect(servers).toEqual([
      { urls: ["stun:stun.cloudflare.com:3478"] },
      { urls: ["turn:turn.cloudflare.com:3478?transport=udp", "turns:turn.cloudflare.com:443?transport=tcp"], username: "u-test", credential: "c-test" },
    ]);
  });

  it("falls back to STUN if the TURN API refuses", async () => {
    const { servers } = await iceServers({ ...baseEnv, TURN_KEY_ID: "kid", TURN_KEY_API_TOKEN: "wrong" }, true);
    expect(servers).toEqual([{ urls: ["stun:stun.cloudflare.com:3478"] }]);
  });

  it("skips the TURN API entirely when TURN is not allowed", async () => {
    // "wrong" would make the mock refuse; with allowTurn=false no request is made at all.
    const { servers } = await iceServers({ ...baseEnv, TURN_KEY_ID: "kid", TURN_KEY_API_TOKEN: "turn-token" }, false);
    expect(servers).toEqual([{ urls: ["stun:stun.cloudflare.com:3478"] }]);
  });
});

describe("Sign in with Apple token verification", () => {
  async function makeKey() {
    const kp = (await crypto.subtle.generateKey(
      { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
      true,
      ["sign", "verify"],
    )) as CryptoKeyPair;
    const jwk = (await crypto.subtle.exportKey("jwk", kp.publicKey)) as JsonWebKey;
    return { kp, jwk: { kid: "k1", kty: "RSA", n: jwk.n!, e: jwk.e!, alg: "RS256" } };
  }
  async function makeToken(kp: CryptoKeyPair, claims: Record<string, unknown>, kid = "k1") {
    const enc = (o: unknown) => b64url(new TextEncoder().encode(JSON.stringify(o)));
    const head = enc({ alg: "RS256", kid });
    const body = enc(claims);
    const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", kp.privateKey, new TextEncoder().encode(`${head}.${body}`));
    return `${head}.${body}.${b64url(sig)}`;
  }
  const now = Date.now();
  const good = { iss: "https://appleid.apple.com", aud: "ai.pmnotes.farhand.ios", sub: "001234.abcd", iat: Math.floor(now / 1000) - 5, exp: Math.floor(now / 1000) + 600 };

  it("accepts a valid token", async () => {
    const { kp, jwk } = await makeKey();
    const claims = await verifyAppleIdentityToken(await makeToken(kp, good), { keys: [jwk], audiences: ["ai.pmnotes.farhand.ios"], now });
    expect(claims.sub).toBe("001234.abcd");
  });

  it("rejects wrong audience, expiry, issuer, key and signature", async () => {
    const { kp, jwk } = await makeKey();
    const opts = { keys: [jwk], audiences: ["ai.pmnotes.farhand.ios"], now };
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, aud: "com.evil" }), opts)).rejects.toThrow();
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, exp: Math.floor(now / 1000) - 1 }), opts)).rejects.toThrow();
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, iss: "https://evil" }), opts)).rejects.toThrow();
    await expect(verifyAppleIdentityToken(await makeToken(kp, good, "other"), opts)).rejects.toThrow();
    const other = await makeKey();
    await expect(verifyAppleIdentityToken(await makeToken(other.kp, good), opts)).rejects.toThrow();
  });

  it("rejects a token issued long ago, in the future or without iat (W7)", async () => {
    const { kp, jwk } = await makeKey();
    const opts = { keys: [jwk], audiences: ["ai.pmnotes.farhand.ios"], now };
    const sec = Math.floor(now / 1000);
    const { iat: _iat, ...noIat } = good;
    await expect(verifyAppleIdentityToken(await makeToken(kp, noIat), opts)).rejects.toThrow("stale");
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, iat: sec - APPLE_TOKEN_MAX_AGE_MS / 1000 - 5, exp: sec + 86_400 }), opts)).rejects.toThrow("stale");
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, iat: sec + 300 }), opts)).rejects.toThrow("stale");
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, iat: sec - APPLE_TOKEN_MAX_AGE_MS / 1000 + 30 }), opts)).resolves.toMatchObject({ sub: good.sub });
  });

  it("checks the nonce only when one is expected, and derives it from the challenge and the device (W7)", async () => {
    const { kp, jwk } = await makeKey();
    const opts = { keys: [jwk], audiences: ["ai.pmnotes.farhand.ios"], now };
    const nonce = await appleNonce("1.abc.def", "0123456789abcdef0123456789abcdef");
    // The documented encoding: hex(SHA-256("farhand/v1/apple-nonce" || 0x00 || challenge || "|" || device_id)).
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode("farhand/v1/apple-nonce\u00001.abc.def|0123456789abcdef0123456789abcdef"));
    expect(nonce).toBe(Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join(""));
    expect(nonce).not.toBe(await appleNonce("1.abc.def", "f".repeat(32)));
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, nonce }), { ...opts, nonce })).resolves.toMatchObject({ nonce });
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, nonce: "other" }), { ...opts, nonce })).rejects.toThrow("nonce");
    await expect(verifyAppleIdentityToken(await makeToken(kp, good), { ...opts, nonce })).rejects.toThrow("nonce");
    await expect(verifyAppleIdentityToken(await makeToken(kp, { ...good, nonce: "ignored" }), opts)).resolves.toBeTruthy();
  });
});

function expectBaselineHeaders(res: Response) {
  expect(res.headers.get("X-Content-Type-Options")).toBe("nosniff");
  expect(res.headers.get("Referrer-Policy")).toBe("no-referrer");
  expect(res.headers.get("Content-Security-Policy")).toContain("frame-ancestors 'none'");
}

describe("pages", () => {
  it("serves the pairing landing page without needing the fragment", async () => {
    const res = await raw("https://farhand.pmnotes.ai/pair");
    expect(res.status).toBe(200);
    expect(await res.text()).toContain("Pair with Farhand");
  });

  it("/pair runs no script, never hands off to farhand://, and locks down with CSP (F-04, F-36)", async () => {
    const res = await raw("https://farhand.pmnotes.ai/pair#v=1&h=00&s=secret");
    const html = await res.text();
    expect(html).not.toMatch(/<script/i);
    expect(html).not.toContain("farhand://");
    expect(html).not.toContain("location");
    expectBaselineHeaders(res);
    const csp = res.headers.get("Content-Security-Policy")!;
    expect(csp).toMatch(/^default-src 'none';/);
    expect(csp).not.toContain("script-src");
    expect(csp).not.toContain("unsafe-inline");
    // The style-src hash must match the inline <style>, or the page renders unstyled.
    const style = html.match(/<style>([\s\S]*?)<\/style>/)![1]!;
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(style)));
    expect(csp).toContain(`style-src 'sha256-${btoa(String.fromCharCode(...digest))}'`);
    expect(res.headers.get("Cache-Control")).toBe("no-store");
  });

  it("public pages accept only GET and HEAD", async () => {
    for (const path of ["/pair", "/.well-known/apple-app-site-association", "/appcast.xml"]) {
      const post = await raw(`https://farhand.pmnotes.ai${path}`, { method: "POST", body: "x" });
      expect(post.status).toBe(405);
      expect(post.headers.get("Allow")).toBe("GET, HEAD");
      expectBaselineHeaders(post);
    }
    const head = await raw("https://farhand.pmnotes.ai/pair", { method: "HEAD" });
    expect(head.status).toBe(200);
    expect(await head.text()).toBe("");
  });

  it("API routes answer 405 for a wrong method before checking auth", async () => {
    const res = await api("/me", { method: "DELETE" });
    expect(res.status).toBe(405);
    expect(res.headers.get("Allow")).toBe("GET");
    expect((await api("/auth/challenge")).status).toBe(405);
    expect((await api("/pairings", { method: "PUT", body: "{}" })).headers.get("Allow")).toBe("GET, POST");
  });

  it("API responses carry the baseline security headers", async () => {
    expectBaselineHeaders(await api("/health"));
    expectBaselineHeaders(await api("/nope"));
  });

  it("serves apple-app-site-association covering /pair*", async () => {
    const res = await raw("https://farhand.pmnotes.ai/.well-known/apple-app-site-association");
    const body = (await res.json()) as { applinks: { details: Array<{ appIDs: string[]; components: Array<Record<string, string>> }> } };
    expect(body.applinks.details[0]!.appIDs[0]).toMatch(/ai\.pmnotes\.farhand\.ios$/);
    expect(body.applinks.details[0]!.appIDs[0]).not.toMatch(/^TEAMID\./);
    expect(body.applinks.details[0]!.components).toContainEqual({ "/": "/pair*" });
    expectBaselineHeaders(res);
  });
  it("serves assetlinks.json only with a valid Android certificate", async () => {
    const url = "https://farhand.pmnotes.ai/.well-known/assetlinks.json";
    const cert = Array.from({ length: 32 }, (_, i) => (i * 7).toString(16).padStart(2, "0")).join(":");
    expect((await worker.fetch(new Request(url), { ...baseEnv, ANDROID_CERT_SHA256: undefined } as Env)).status).toBe(404);
    expect((await worker.fetch(new Request(url), { ...baseEnv, ANDROID_CERT_SHA256: "nope" } as Env)).status).toBe(404);
    const res = await worker.fetch(new Request(url), { ...baseEnv, ANDROID_CERT_SHA256: cert } as Env);
    expect(res.status).toBe(200);
    const body = (await res.json()) as Array<{ relation: string[]; target: { package_name: string; sha256_cert_fingerprints: string[] } }>;
    expect(body[0]!.relation).toEqual(["delegate_permission/common.handle_all_urls"]);
    expect(body[0]!.target.package_name).toBe("ai.pmnotes.farhand.android");
    expect(body[0]!.target.sha256_cert_fingerprints).toEqual([cert.toUpperCase()]);
    expectBaselineHeaders(res);
  });
  it("serves the Sparkle appcast and downloads from R2, nothing else", async () => {
    const bucket = (baseEnv as Env).UPDATES!;
    await bucket.put("appcast.xml", "<rss><channel><item>0.1.0</item></channel></rss>");
    await bucket.put("downloads/Farhand-0.1.0.zip", new Uint8Array([0x50, 0x4b, 3, 4]));
    const feed = await raw("https://farhand.pmnotes.ai/appcast.xml");
    expect(feed.status).toBe(200);
    expect(feed.headers.get("content-type")).toBe("application/xml");
    expect(await feed.text()).toContain("0.1.0");
    const zip = await raw("https://farhand.pmnotes.ai/downloads/Farhand-0.1.0.zip");
    expect(zip.headers.get("content-type")).toBe("application/zip");
    expect(zip.headers.get("x-content-type-options")).toBe("nosniff");
    expect(new Uint8Array(await zip.arrayBuffer())[0]).toBe(0x50);
    expect((await raw("https://farhand.pmnotes.ai/downloads/missing.zip")).status).toBe(404);
    expect((await raw("https://farhand.pmnotes.ai/downloads/../appcast.xml")).status).not.toBe(500);
  });
  it("serves the release list and redirects latest.dmg to the newest DMG", async () => {
    const bucket = (baseEnv as Env).UPDATES!;
    expect((await raw("https://farhand.pmnotes.ai/downloads/latest.dmg")).status).toBe(404);
    await bucket.put("downloads/releases.json", JSON.stringify({ releases: [{ version: "0.1.1", build: 60, dmg: "Farhand-0.1.1.dmg" }, { version: "0.1.0", dmg: "Farhand-0.1.0.dmg" }] }));
    await bucket.put("downloads/Farhand-0.1.1.dmg", new Uint8Array([0x78, 0x01]));
    const list = await raw("https://farhand.pmnotes.ai/downloads/releases.json");
    expect(list.headers.get("content-type")).toBe("application/json");
    expect(list.headers.get("cache-control")).toBe("max-age=300");
    const latest = await raw("https://farhand.pmnotes.ai/downloads/latest.dmg", { redirect: "manual" });
    expect(latest.status).toBe(302);
    expect(latest.headers.get("location")).toBe("/downloads/Farhand-0.1.1.dmg");
    expect(latest.headers.get("cache-control")).toBe("no-store");
    const dmg = await raw("https://farhand.pmnotes.ai/downloads/Farhand-0.1.1.dmg");
    expect(dmg.headers.get("content-type")).toBe("application/x-apple-diskimage");
    for (const bad of ["https://evil.example/x.dmg", "../appcast.xml", "latest.dmg", 42]) {
      await bucket.put("downloads/releases.json", JSON.stringify({ releases: [{ dmg: bad }] }));
      expect((await raw("https://farhand.pmnotes.ai/downloads/latest.dmg", { redirect: "manual" })).status).toBe(404);
    }
    await bucket.put("downloads/releases.json", "not json");
    expect((await raw("https://farhand.pmnotes.ai/downloads/latest.dmg", { redirect: "manual" })).status).toBe(404);
  });
  it("redirects latest.apk to the newest APK in android.json and serves it as an APK", async () => {
    const bucket = (baseEnv as Env).UPDATES!;
    await bucket.delete("downloads/android.json");
    expect((await raw("https://farhand.pmnotes.ai/downloads/latest.apk", { redirect: "manual" })).status).toBe(404);
    await bucket.put("downloads/android.json", JSON.stringify({ latest: { version: "0.1.20", build: 130, apk: "Farhand-0.1.20-130.apk" } }));
    await bucket.put("downloads/Farhand-0.1.20-130.apk", new Uint8Array([0x50, 0x4b]));
    const latest = await raw("https://farhand.pmnotes.ai/downloads/latest.apk?src=site", { redirect: "manual" });
    expect(latest.status).toBe(302);
    expect(latest.headers.get("location")).toBe("/downloads/Farhand-0.1.20-130.apk?src=site");
    const apk = await raw("https://farhand.pmnotes.ai/downloads/Farhand-0.1.20-130.apk");
    expect(apk.headers.get("content-type")).toBe("application/vnd.android.package-archive");
    expect((await raw("https://farhand.pmnotes.ai/downloads/android.json")).headers.get("cache-control")).toBe("max-age=300");
    for (const bad of ["https://evil.example/x.apk", "../appcast.xml", "latest.apk", "x.dmg", 42]) {
      await bucket.put("downloads/android.json", JSON.stringify({ latest: { apk: bad } }));
      expect((await raw("https://farhand.pmnotes.ai/downloads/latest.apk", { redirect: "manual" })).status).toBe(404);
    }
    await bucket.put("downloads/android.json", "not json");
    expect((await raw("https://farhand.pmnotes.ai/downloads/latest.apk", { redirect: "manual" })).status).toBe(404);
  });
  it("404s unknown API paths", async () => {
    const d = await loggedIn();
    expect((await api("/nope", {}, d.token)).status).toBe(404);
  });
});
