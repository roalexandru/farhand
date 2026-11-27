// Sign in with Apple identity-token verification (RS256 JWT against Apple's JWKS).
import { HttpError } from "./http";
import { unb64url } from "./crypto";

export interface AppleClaims {
  sub: string;
  email?: string;
  aud: string;
  iss: string;
  exp: number;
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
  opts: { keys: Jwk[]; audiences: string[]; now?: number },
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
  if (typeof claims.sub !== "string" || !claims.sub) throw new HttpError(401, "bad_identity_token");
  return claims;
}
