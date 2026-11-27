// Farhand protocol v1 — reference implementation of the crypto and encoding
// rules in plain Node.js (no Swift). Used to generate and verify the test
// vectors in ../test-vectors. Only depends on node:crypto and @bufbuild/protobuf.
import crypto from "node:crypto";
import { create, toBinary, fromBinary } from "@bufbuild/protobuf";
import { SignedPeerMessageSchema, PeerMessageBodySchema } from "./gen/farhand/v1/peer_pb.js";
import {
  PairRequestSchema, PairRequestBodySchema, PairChallengeSchema, PairChallengeBodySchema,
  PairResultSchema, PairResultBodySchema,
} from "./gen/farhand/v1/pairing_pb.js";

export const DOMAIN = Object.freeze({
  peer: "farhand/v1/peer",
  pairRequest: "farhand/v1/pair-request",
  pairChallenge: "farhand/v1/pair-challenge",
  pairResult: "farhand/v1/pair-result",
  pairingSas: "farhand/v1/pairing-sas",
  auth: "farhand/v1/auth",
});

export const MAX_CLOCK_SKEW_MS = 120_000;

// ---------- encoding helpers ----------
export const hex = (b) => Buffer.from(b).toString("hex");
export const unhex = (s) => new Uint8Array(Buffer.from(s, "hex"));
export const b64url = (b) => Buffer.from(b).toString("base64url");
export const unb64url = (s) => new Uint8Array(Buffer.from(s, "base64url"));
const utf8 = (s) => new TextEncoder().encode(s);
const concat = (...parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
};

/** domain || 0x00 || body — the exact bytes that get signed / MACed. */
export function domainSeparated(domain, body) {
  return concat(utf8(domain), new Uint8Array([0]), body);
}

// ---------- keys ----------
const ED_PKCS8_PREFIX = unhex("302e020100300506032b657004220420");
const X_PKCS8_PREFIX = unhex("302e020100300506032b656e04220420");

/** Builds a device key set from two 32-byte seeds (Ed25519 seed, X25519 private scalar). */
export function deviceKeysFromSeeds(edSeed, xPriv) {
  const edPrivate = crypto.createPrivateKey({ key: Buffer.from(concat(ED_PKCS8_PREFIX, edSeed)), format: "der", type: "pkcs8" });
  const xPrivate = crypto.createPrivateKey({ key: Buffer.from(concat(X_PKCS8_PREFIX, xPriv)), format: "der", type: "pkcs8" });
  const edPub = rawPublic(edPrivate);
  const xPub = rawPublic(xPrivate);
  return { edSeed, xPriv, edPrivate, xPrivate, edPub, xPub, deviceId: deviceIdFor(edPub) };
}

function rawPublic(privateKey) {
  const jwk = crypto.createPublicKey(privateKey).export({ format: "jwk" });
  return unb64url(jwk.x);
}

function edPublicKeyObject(raw) {
  return crypto.createPublicKey({ key: { kty: "OKP", crv: "Ed25519", x: b64url(raw) }, format: "jwk" });
}
function xPublicKeyObject(raw) {
  return crypto.createPublicKey({ key: { kty: "OKP", crv: "X25519", x: b64url(raw) }, format: "jwk" });
}

/** Device ID = lowercase hex of SHA-256(ed25519 public key)[0..16]. */
export function deviceIdFor(edPub) {
  return crypto.createHash("sha256").update(edPub).digest().subarray(0, 16).toString("hex");
}

export function ed25519Sign(edPrivate, message) {
  return new Uint8Array(crypto.sign(null, Buffer.from(message), edPrivate));
}
export function ed25519Verify(edPub, message, signature) {
  if (signature.length !== 64 || edPub.length !== 32) return false;
  try { return crypto.verify(null, Buffer.from(message), edPublicKeyObject(edPub), Buffer.from(signature)); }
  catch { return false; }
}

// ---------- signed peer messages ----------
/** Serializes `bodyInit` (PeerMessageBody fields) and signs it. Returns { body, signature, wire }. */
export function signPeerMessage(sender, bodyInit) {
  const body = toBinary(PeerMessageBodySchema, create(PeerMessageBodySchema, bodyInit));
  const signature = ed25519Sign(sender.edPrivate, domainSeparated(DOMAIN.peer, body));
  const wire = toBinary(SignedPeerMessageSchema, create(SignedPeerMessageSchema, { body, signature }));
  return { body, signature, wire };
}

/**
 * Verifies a SignedPeerMessage exactly as a receiver must.
 * @param wire       serialized SignedPeerMessage
 * @param receiverId this device's id
 * @param trusted    Map<deviceId, ed25519 public key> of paired peers
 * @param nowMs      current time
 * @param seenNonces Set<string> of `${from}:${hex(nonce)}` already accepted (mutated on success)
 * @returns {{ok:true, body}} | {{ok:false, error:string}}
 */
export function verifyPeerMessage(wire, { receiverId, trusted, nowMs, seenNonces = new Set() }) {
  let env;
  try { env = fromBinary(SignedPeerMessageSchema, wire); } catch { return { ok: false, error: "malformed" }; }
  let body;
  try { body = fromBinary(PeerMessageBodySchema, env.body); } catch { return { ok: false, error: "malformed" }; }
  const key = trusted.get(body.fromDeviceId);
  if (!key) return { ok: false, error: "unknown_sender" };
  if (!ed25519Verify(key, domainSeparated(DOMAIN.peer, env.body), env.signature)) return { ok: false, error: "bad_signature" };
  if (body.toDeviceId !== receiverId) return { ok: false, error: "wrong_recipient" };
  if (Math.abs(Number(body.timestampMs) - nowMs) > MAX_CLOCK_SKEW_MS) return { ok: false, error: "stale" };
  if (body.nonce.length !== 16) return { ok: false, error: "malformed" };
  const nonceKey = `${body.fromDeviceId}:${hex(body.nonce)}`;
  if (seenNonces.has(nonceKey)) return { ok: false, error: "replay" };
  seenNonces.add(nonceKey);
  return { ok: true, body };
}

// ---------- pairing ----------
export function hmacSha256(key, message) {
  return new Uint8Array(crypto.createHmac("sha256", Buffer.from(key)).update(Buffer.from(message)).digest());
}

export function makePairRequest(client, inviteSecret, bodyInit) {
  const body = toBinary(PairRequestBodySchema, create(PairRequestBodySchema, bodyInit));
  const msg = domainSeparated(DOMAIN.pairRequest, body);
  const mac = hmacSha256(inviteSecret, msg);
  const signature = ed25519Sign(client.edPrivate, msg);
  return { body, mac, signature, wire: toBinary(PairRequestSchema, create(PairRequestSchema, { body, mac, signature })) };
}

/** Host side: verifies MAC + signature + device id binding. Returns decoded body or throws. */
export function verifyPairRequest(wire, inviteSecret, hostDeviceId) {
  const req = fromBinary(PairRequestSchema, wire);
  const msg = domainSeparated(DOMAIN.pairRequest, req.body);
  const expectedMac = hmacSha256(inviteSecret, msg);
  if (req.mac.length !== 32 || !crypto.timingSafeEqual(Buffer.from(expectedMac), Buffer.from(req.mac))) throw new Error("bad_mac");
  const body = fromBinary(PairRequestBodySchema, req.body);
  const keys = body.client?.keys;
  if (!keys || keys.ed25519.length !== 32 || keys.x25519.length !== 32) throw new Error("malformed");
  if (deviceIdFor(keys.ed25519) !== body.client.deviceId) throw new Error("device_id_mismatch");
  if (!ed25519Verify(keys.ed25519, msg, req.signature)) throw new Error("bad_signature");
  if (body.hostDeviceId !== hostDeviceId) throw new Error("wrong_host");
  if (body.clientNonce.length !== 16) throw new Error("malformed");
  return body;
}

export function makeSignedHostMessage(host, domain, schemaBody, schemaEnv, bodyInit) {
  const body = toBinary(schemaBody, create(schemaBody, bodyInit));
  const signature = ed25519Sign(host.edPrivate, domainSeparated(domain, body));
  return { body, signature, wire: toBinary(schemaEnv, create(schemaEnv, { body, signature })) };
}
export const makePairChallenge = (host, init) =>
  makeSignedHostMessage(host, DOMAIN.pairChallenge, PairChallengeBodySchema, PairChallengeSchema, init);
export const makePairResult = (host, init) =>
  makeSignedHostMessage(host, DOMAIN.pairResult, PairResultBodySchema, PairResultSchema, init);

export function x25519Shared(xPrivate, peerXPub) {
  return new Uint8Array(crypto.diffieHellman({ privateKey: xPrivate, publicKey: xPublicKeyObject(peerXPub) }));
}

/**
 * 6-digit short authentication string shown on both screens.
 *   ikm  = X25519(own_private, peer_public)
 *   salt = SHA-256(invite_secret)
 *   info = "farhand/v1/pairing-sas" || 0x00 || host_ed25519 || client_ed25519 || host_nonce || client_nonce
 *   okm  = HKDF-SHA256(ikm, salt, info, 4 bytes)
 *   code = big-endian uint32(okm) mod 1_000_000, zero-padded to 6 digits
 */
export function pairingSas({ sharedSecret, inviteSecret, hostEdPub, clientEdPub, hostNonce, clientNonce }) {
  const salt = crypto.createHash("sha256").update(inviteSecret).digest();
  const info = concat(utf8(DOMAIN.pairingSas), new Uint8Array([0]), hostEdPub, clientEdPub, hostNonce, clientNonce);
  const okm = new Uint8Array(crypto.hkdfSync("sha256", sharedSecret, salt, info, 4));
  const n = new DataView(okm.buffer).getUint32(0, false) % 1_000_000;
  return String(n).padStart(6, "0");
}

// ---------- QR invite URL ----------
export function inviteToUrl({ hostDeviceId, hostEdPub, hostXPub, inviteSecret, hostName, apiBase = "" }) {
  const p = new URLSearchParams();
  p.set("v", "1");
  p.set("h", hostDeviceId);
  p.set("k", b64url(hostEdPub));
  p.set("x", b64url(hostXPub));
  p.set("s", b64url(inviteSecret));
  p.set("n", hostName);
  if (apiBase) p.set("u", apiBase);
  return `https://farhand.pmnotes.ai/pair#${p.toString()}`;
}

export function inviteFromUrl(url) {
  const u = new URL(url);
  const p = new URLSearchParams(u.hash.slice(1));
  if (p.get("v") !== "1") throw new Error("unsupported_version");
  const inv = {
    hostDeviceId: p.get("h"),
    hostEdPub: unb64url(p.get("k") ?? ""),
    hostXPub: unb64url(p.get("x") ?? ""),
    inviteSecret: unb64url(p.get("s") ?? ""),
    hostName: p.get("n") ?? "",
    apiBase: p.get("u") ?? "",
  };
  if (inv.hostEdPub.length !== 32 || inv.hostXPub.length !== 32 || inv.inviteSecret.length !== 16) throw new Error("malformed");
  if (deviceIdFor(inv.hostEdPub) !== inv.hostDeviceId) throw new Error("device_id_mismatch");
  return inv;
}

// ---------- worker auth ----------
/** Signature a device sends to POST /api/v1/auth/token: Ed25519 over "farhand/v1/auth" || 0x00 || utf8(challenge). */
export function signAuthChallenge(device, challenge) {
  return ed25519Sign(device.edPrivate, domainSeparated(DOMAIN.auth, utf8(challenge)));
}

// ---------- serial number compare for PointerMove.seq ----------
export function seqNewer(a, b) {
  const d = (a - b) >>> 0;
  return d !== 0 && d < 0x80000000;
}
