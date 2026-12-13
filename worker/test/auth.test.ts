import { describe, expect, it } from "vitest";
import { api, login, newDevice, sign } from "./helpers";
import { b64url, domainSeparated, utf8, deviceIdFor, ed25519Verify, unb64url } from "../src/crypto";
import keysVectors from "../../protocol/test-vectors/keys.json";
import authVector from "../../protocol/test-vectors/auth.json";

describe("device auth", () => {
  it("issues a token for a valid signature and registers the device", async () => {
    const d = await login(await newDevice("Alex's iPhone"));
    expect(d.token).toMatch(/^v1\./);
    const me = (await (await api("/me", {}, d.token)).json()) as { device_id: string; name: string; platform: string };
    expect(me).toMatchObject({ device_id: d.id, name: "Alex's iPhone", platform: "PLATFORM_IOS" });
  });

  it("registers an Android device", async () => {
    const d = await login(await newDevice("Pixel 9", "PLATFORM_ANDROID"));
    const me = (await (await api("/me", {}, d.token)).json()) as { platform: string };
    expect(me.platform).toBe("PLATFORM_ANDROID");
  });

  it("rejects a signature over a different challenge", async () => {
    const d = await newDevice();
    const { challenge } = (await (await api("/auth/challenge", { method: "POST", body: "{}" })).json()) as { challenge: string };
    const sig = await sign(d, domainSeparated("farhand/v1/auth", utf8(challenge + "x")));
    const res = await api("/auth/token", {
      method: "POST",
      body: JSON.stringify({ challenge, ed25519_public: b64url(d.pub), x25519_public: b64url(d.x), signature: b64url(sig), name: "x", platform: "PLATFORM_IOS" }),
    });
    expect(res.status).toBe(401);
    expect(((await res.json()) as { error: string }).error).toBe("bad_signature");
  });

  it("rejects a forged challenge", async () => {
    const d = await newDevice();
    const challenge = `${Date.now() + 60000}.AAAAAAAAAAAAAAAAAAAAAA.forged`;
    const sig = await sign(d, domainSeparated("farhand/v1/auth", utf8(challenge)));
    const res = await api("/auth/token", {
      method: "POST",
      body: JSON.stringify({ challenge, ed25519_public: b64url(d.pub), x25519_public: b64url(d.x), signature: b64url(sig), name: "x", platform: "PLATFORM_IOS" }),
    });
    expect(res.status).toBe(401);
  });

  it("rejects unknown platforms and bad key lengths", async () => {
    const d = await newDevice();
    const { challenge } = (await (await api("/auth/challenge", { method: "POST", body: "{}" })).json()) as { challenge: string };
    const sig = await sign(d, domainSeparated("farhand/v1/auth", utf8(challenge)));
    const base = { challenge, ed25519_public: b64url(d.pub), x25519_public: b64url(d.x), signature: b64url(sig), name: "x" };
    expect((await api("/auth/token", { method: "POST", body: JSON.stringify({ ...base, platform: "PLATFORM_AMIGA" }) })).status).toBe(400);
    expect((await api("/auth/token", { method: "POST", body: JSON.stringify({ ...base, platform: "PLATFORM_IOS", x25519_public: "AAAA" }) })).status).toBe(400);
  });

  it("rejects missing, tampered and malformed tokens", async () => {
    const d = await login(await newDevice());
    expect((await api("/me")).status).toBe(401);
    const [v, payload, mac] = d.token.split(".");
    const tampered = `${v}.${payload}x.${mac}`;
    expect((await api("/me", {}, tampered)).status).toBe(401);
    expect((await api("/me", {}, "garbage")).status).toBe(401);
  });

  it("health endpoint is public", async () => {
    const res = await api("/health");
    expect(res.status).toBe(200);
  });
});

describe("cross-implementation vectors (WebCrypto vs Node reference)", () => {
  it("derives device ids and verifies the auth vector signature", async () => {
    for (const k of keysVectors.devices) {
      const pub = Uint8Array.from(k.ed25519_public_hex.match(/../g)!.map((h) => parseInt(h, 16)));
      expect(await deviceIdFor(pub)).toBe(k.device_id);
    }
    const client = keysVectors.devices.find((k) => k.name === "client")!;
    const pub = Uint8Array.from(client.ed25519_public_hex.match(/../g)!.map((h) => parseInt(h, 16)));
    const sig = Uint8Array.from(authVector.signature_hex.match(/../g)!.map((h) => parseInt(h, 16)));
    expect(await ed25519Verify(pub, domainSeparated("farhand/v1/auth", utf8(authVector.challenge)), sig)).toBe(true);
    sig[0]! ^= 1;
    expect(await ed25519Verify(pub, domainSeparated("farhand/v1/auth", utf8(authVector.challenge)), sig)).toBe(false);
    expect(unb64url(b64url(pub))).toEqual(pub);
  });
});
