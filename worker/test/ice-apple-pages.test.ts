import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { iceServers } from "../src/turn";
import { verifyAppleIdentityToken } from "../src/apple";
import type { Env } from "../src/env";
import { api, loggedIn, raw } from "./helpers";
import { b64url } from "../src/crypto";

const baseEnv = env as unknown as Env;

describe("ICE servers", () => {
  it("returns Cloudflare STUN only when TURN is not configured", async () => {
    const d = await loggedIn();
    const res = (await (await api("/ice", {}, d.token)).json()) as { ice_servers: Array<{ urls: string[] }>; force_relay: boolean };
    expect(res.ice_servers).toEqual([{ urls: ["stun:stun.cloudflare.com:3478"] }]);
    expect(res.force_relay).toBe(false);
  });

  it("honors force_relay query flag", async () => {
    const d = await loggedIn();
    const res = (await (await api("/ice?force_relay=1", {}, d.token)).json()) as { force_relay: boolean };
    expect(res.force_relay).toBe(true);
  });

  it("mints TURN credentials and drops port 53", async () => {
    const { servers, ttl } = await iceServers({ ...baseEnv, TURN_KEY_ID: "kid", TURN_KEY_API_TOKEN: "turn-token", FORCE_RELAY: "true" });
    expect(ttl).toBeGreaterThan(0);
    expect(servers).toEqual([
      { urls: ["stun:stun.cloudflare.com:3478"] },
      { urls: ["turn:turn.cloudflare.com:3478?transport=udp", "turns:turn.cloudflare.com:443?transport=tcp"], username: "u-test", credential: "c-test" },
    ]);
  });

  it("falls back to STUN if the TURN API refuses", async () => {
    const { servers } = await iceServers({ ...baseEnv, TURN_KEY_ID: "kid", TURN_KEY_API_TOKEN: "wrong" });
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
  const good = { iss: "https://appleid.apple.com", aud: "ai.pmnotes.farhand.ios", sub: "001234.abcd", exp: Math.floor(now / 1000) + 600 };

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
});

describe("pages", () => {
  it("serves the pairing landing page without needing the fragment", async () => {
    const res = await raw("https://farhand.pmnotes.ai/pair");
    expect(res.status).toBe(200);
    expect(await res.text()).toContain("Pair with Farhand");
  });
  it("serves apple-app-site-association", async () => {
    const res = await raw("https://farhand.pmnotes.ai/.well-known/apple-app-site-association");
    const body = (await res.json()) as { applinks: { details: Array<{ appIDs: string[] }> } };
    expect(body.applinks.details[0]!.appIDs[0]).toMatch(/ai\.pmnotes\.farhand\.ios$/);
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
    expect(new Uint8Array(await zip.arrayBuffer())[0]).toBe(0x50);
    expect((await raw("https://farhand.pmnotes.ai/downloads/missing.zip")).status).toBe(404);
    expect((await raw("https://farhand.pmnotes.ai/downloads/../appcast.xml")).status).not.toBe(500);
  });
  it("404s unknown API paths", async () => {
    const d = await loggedIn();
    expect((await api("/nope", {}, d.token)).status).toBe(404);
  });
});
