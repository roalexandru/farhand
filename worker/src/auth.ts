// Device authentication: HMAC challenge -> Ed25519 signature -> HMAC bearer token.
// Challenges are stateless until redeemed; each one can be redeemed once (F-08).
import type { Env } from "./env";
import { HttpError, str } from "./http";
import {
  DEVICE_ID_RE, b64url, deviceIdFor, domainSeparated, ed25519Verify, hmacSign, hmacVerify, randomBytes, unb64url, utf8,
} from "./crypto";
import { consumeChallenge, getDevice, upsertDevice } from "./db";
import { isTestDevice } from "./analytics";
import { RULES, rateLimit } from "./ratelimit";

export const CHALLENGE_TTL_MS = 2 * 60 * 1000;
export const TOKEN_TTL_MS = 60 * 60 * 1000;
export const AUTH_DOMAIN = "farhand/v1/auth";
export const PLATFORMS = ["PLATFORM_MACOS", "PLATFORM_IOS", "PLATFORM_WINDOWS", "PLATFORM_WEB", "PLATFORM_ANDROID"] as const;

function secret(env: Env): string {
  if (!env.TOKEN_SECRET || env.TOKEN_SECRET.length < 32) throw new HttpError(500, "misconfigured", "TOKEN_SECRET missing");
  return env.TOKEN_SECRET;
}

export async function issueChallenge(env: Env, now = Date.now()) {
  const exp = now + CHALLENGE_TTL_MS;
  const body = `${exp}.${b64url(randomBytes(16))}`;
  const mac = await hmacSign(secret(env), `challenge|${body}`);
  return { challenge: `${body}.${mac}`, expires_at_ms: exp };
}

/** Verifies MAC and expiry; returns the challenge's random id and expiry for single-use tracking. */
export async function checkChallenge(env: Env, challenge: string, now: number): Promise<{ id: string; exp: number }> {
  const parts = challenge.split(".");
  if (parts.length !== 3) throw new HttpError(400, "bad_challenge");
  const [expStr, rand, mac] = parts as [string, string, string];
  if (!(await hmacVerify(secret(env), `challenge|${expStr}.${rand}`, mac))) throw new HttpError(401, "bad_challenge");
  const exp = Number(expStr);
  if (!(exp > now)) throw new HttpError(401, "challenge_expired");
  return { id: rand, exp };
}

export interface TokenRequest {
  challenge: unknown;
  ed25519_public: unknown;
  x25519_public: unknown;
  signature: unknown;
  name: unknown;
  platform: unknown;
  app_version?: unknown;
}

/** `ip` is the caller's rate-limit identity (see clientIp); new registrations are limited per IP. */
/** Filled by issueToken for telemetry: whether this was a first registration. */
export interface TokenInfo { deviceId?: string; isNew?: boolean; platform?: string; appVersion?: string }

/** `asn` is the caller's network (request.cf.asn), for isTestDevice. */
export async function issueToken(env: Env, req: TokenRequest, now = Date.now(), ip = "unknown", info: TokenInfo = {}, asn: number | null = null) {
  const challenge = str(req.challenge, "challenge", 200);
  const ch = await checkChallenge(env, challenge, now);
  let ed: Uint8Array, x: Uint8Array, sig: Uint8Array;
  try {
    ed = unb64url(str(req.ed25519_public, "ed25519_public"));
    x = unb64url(str(req.x25519_public, "x25519_public"));
    sig = unb64url(str(req.signature, "signature"));
  } catch (e) {
    if (e instanceof HttpError) throw e;
    throw new HttpError(400, "bad_request", "keys must be base64url");
  }
  if (ed.length !== 32 || x.length !== 32 || sig.length !== 64) throw new HttpError(400, "bad_request", "bad key length");
  if (!(await ed25519Verify(ed, domainSeparated(AUTH_DOMAIN, utf8(challenge)), sig))) throw new HttpError(401, "bad_signature");
  const name = str(req.name, "name", 100).trim() || "Unnamed device";
  const platform = str(req.platform, "platform", 32);
  if (!(PLATFORMS as readonly string[]).includes(platform)) throw new HttpError(400, "bad_request", "unknown platform");
  const appVersion = req.app_version === undefined ? "" : str(req.app_version, "app_version", 32);
  const deviceId = await deviceIdFor(ed);
  // Redeem only after every check passed, so a malformed request doesn't use the challenge
  // up; replaying an accepted request (or reusing its challenge for another key) fails here.
  if (!(await consumeChallenge(env.DB, ch.id, ch.exp))) throw new HttpError(401, "challenge_used");
  info.deviceId = deviceId;
  info.platform = platform;
  info.appVersion = appVersion;
  info.isNew = !(await getDevice(env.DB, deviceId));
  if (info.isNew) await rateLimit(env, RULES.registerPerIp, ip, now);
  const testDevice = isTestDevice({ name, appVersion, isNew: info.isNew, asn });
  await upsertDevice(env.DB, { id: deviceId, ed25519: b64url(ed), x25519: b64url(x), name, platform, appVersion, now, testDevice });
  const exp = now + TOKEN_TTL_MS;
  const payload = b64url(utf8(JSON.stringify({ d: deviceId, e: exp })));
  const mac = await hmacSign(secret(env), `token|${payload}`);
  return { token: `v1.${payload}.${mac}`, device_id: deviceId, expires_at_ms: exp };
}

/** Returns the authenticated device id or throws 401. */
export async function verifyToken(env: Env, token: string | null | undefined, now = Date.now()): Promise<string> {
  if (!token) throw new HttpError(401, "unauthorized");
  const parts = token.split(".");
  if (parts.length !== 3 || parts[0] !== "v1") throw new HttpError(401, "unauthorized");
  const [, payload, mac] = parts as [string, string, string];
  if (!(await hmacVerify(secret(env), `token|${payload}`, mac))) throw new HttpError(401, "unauthorized");
  let claims: { d?: unknown; e?: unknown };
  try {
    claims = JSON.parse(new TextDecoder().decode(unb64url(payload)));
  } catch {
    throw new HttpError(401, "unauthorized");
  }
  if (typeof claims.d !== "string" || !DEVICE_ID_RE.test(claims.d) || typeof claims.e !== "number") throw new HttpError(401, "unauthorized");
  if (claims.e <= now) throw new HttpError(401, "token_expired");
  return claims.d;
}

/**
 * Bearer token from the Authorization header, or the "bearer.<token>" WebSocket subprotocol.
 * Residual risk (security review W11, not fixed): Sec-WebSocket-Protocol is an ordinary
 * request header, so with Workers observability on, the token may sit in request logs
 * for its one-hour life. Released apps send Authorization; the subprotocol form stays
 * for clients that can't set headers on a WebSocket (browsers).
 */
export function bearerFrom(req: Request): string | null {
  const h = req.headers.get("Authorization");
  if (h?.startsWith("Bearer ")) return h.slice(7).trim();
  const proto = req.headers.get("Sec-WebSocket-Protocol");
  if (proto) {
    for (const p of proto.split(",").map((s) => s.trim())) if (p.startsWith("bearer.")) return p.slice(7);
  }
  return null;
}
