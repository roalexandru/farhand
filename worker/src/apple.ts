// Sign in with Apple identity-token verification (RS256 JWT against Apple's JWKS).
import { HttpError } from "./http";
import { domainSeparated, hex, unb64url, utf8 } from "./crypto";

export interface AppleClaims {
  sub: string;
  aud: string;
  iss: string;
  exp: number;
  iat: number;
  nonce?: string;
}

/**
 * How old an identity token may be. Apple issues it at the moment the user signs in and
 * the app sends it straight on, so an older one is a replay of a token that leaked.
 * (No released app calls /auth/apple yet, so there is nothing in the field to break.)
 */
export const APPLE_TOKEN_MAX_AGE_MS = 10 * 60 * 1000;
/** Allowed clock difference with Apple for `iat`. */
export const APPLE_CLOCK_SKEW_MS = 60 * 1000;
export const APPLE_NONCE_DOMAIN = "farhand/v1/apple-nonce";

/**
 * The `nonce` an identity token must carry to be bound to one device and one server
 * challenge: lowercase hex of
 *   SHA-256("farhand/v1/apple-nonce" || 0x00 || challenge || "|" || device_id)
 * with `challenge` the exact string from POST /auth/challenge and `device_id` the
 * caller's 32-hex device id, both as UTF-8. The app sets this string as
 * ASAuthorizationAppleIDRequest.nonce; Apple copies it into the token unchanged.
 */
export async function appleNonce(challenge: string, deviceId: string): Promise<string> {
  return hex(await crypto.subtle.digest("SHA-256", domainSeparated(APPLE_NONCE_DOMAIN, utf8(`${challenge}|${deviceId}`))));
}

interface Jwk {
  kid: string;
  kty: string;
  alg?: string;
  n: string;
  e: string;
  use?: string;
}

let jwksCache: { at: number; url: string; keys: Jwk[] } | null = null;

export async function fetchAppleJwks(url: string, now = Date.now()): Promise<Jwk[]> {
  if (jwksCache && jwksCache.url === url && now - jwksCache.at < 60 * 60 * 1000) return jwksCache.keys;
  const res = await fetch(url);
  if (!res.ok) throw new HttpError(502, "apple_unavailable");
  const { keys } = (await res.json()) as { keys: Jwk[] };
  jwksCache = { at: now, url, keys };
  return keys;
}

export async function verifyAppleIdentityToken(
  token: string,
  opts: { keys: Jwk[]; audiences: string[]; now?: number; /** When set, the token's `nonce` must equal it. */ nonce?: string },
): Promise<AppleClaims> {
  const now = opts.now ?? Date.now();
  const parts = token.split(".");
  if (parts.length !== 3) throw new HttpError(401, "bad_identity_token");
  const [h, p, s] = parts as [string, string, string];
  let header: { kid?: string; alg?: string };
  let claims: AppleClaims;
  try {
    header = JSON.parse(new TextDecoder().decode(unb64url(h)));
    claims = JSON.parse(new TextDecoder().decode(unb64url(p)));
  } catch {
    throw new HttpError(401, "bad_identity_token");
  }
  if (header.alg !== "RS256") throw new HttpError(401, "bad_identity_token");
  const jwk = opts.keys.find((k) => k.kid === header.kid);
  if (!jwk) throw new HttpError(401, "bad_identity_token", "unknown key");
  const key = await crypto.subtle.importKey(
    "jwk",
    { kty: jwk.kty, n: jwk.n, e: jwk.e, alg: "RS256", ext: true },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const ok = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, unb64url(s), new TextEncoder().encode(`${h}.${p}`));
  if (!ok) throw new HttpError(401, "bad_identity_token");
  if (claims.iss !== "https://appleid.apple.com") throw new HttpError(401, "bad_identity_token", "issuer");
  if (!opts.audiences.includes(claims.aud)) throw new HttpError(401, "bad_identity_token", "audience");
  if (typeof claims.exp !== "number" || claims.exp * 1000 <= now) throw new HttpError(401, "bad_identity_token", "expired");
  if (typeof claims.iat !== "number" || claims.iat * 1000 > now + APPLE_CLOCK_SKEW_MS || claims.iat * 1000 < now - APPLE_TOKEN_MAX_AGE_MS) {
    throw new HttpError(401, "bad_identity_token", "stale");
  }
  if (typeof claims.sub !== "string" || !claims.sub) throw new HttpError(401, "bad_identity_token");
  if (opts.nonce !== undefined && claims.nonce !== opts.nonce) throw new HttpError(401, "bad_identity_token", "nonce");
  return claims;
}
