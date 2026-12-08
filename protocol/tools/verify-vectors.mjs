// Verifies every vector in ../test-vectors from the JSON alone, the way a
// third-party (non-Swift) client would. Exit code 0 = all pass.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { fromBinary, toJson, toBinary, create } from "@bufbuild/protobuf";
import * as fh from "./farhand.mjs";
import { ChannelMessageSchema } from "./gen/farhand/v1/datachannel_pb.js";
import { SignalingFrameSchema } from "./gen/farhand/v1/signaling_pb.js";
import { PeerMessageBodySchema } from "./gen/farhand/v1/peer_pb.js";
import { PairRequestBodySchema, PairChallengeSchema, PairResultSchema, PairResultBodySchema } from "./gen/farhand/v1/pairing_pb.js";
import { swapCtrlCmd, swapCtrlCmdModifiers } from "./hid.mjs";

const DIR = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../test-vectors");
const load = (n) => JSON.parse(fs.readFileSync(path.join(DIR, n), "utf8"));
let failures = 0, passes = 0;
const check = (name, cond, detail = "") => {
  if (cond) { passes++; } else { failures++; console.error(`FAIL ${name} ${detail}`); }
};

// keys
const keys = load("keys.json").devices;
const byName = Object.fromEntries(keys.map((k) => [k.name.split(" ")[0], k]));
for (const k of keys) {
  const d = fh.deviceKeysFromSeeds(fh.unhex(k.ed25519_seed_hex), fh.unhex(k.x25519_private_hex));
  check(`keys/${k.name}/ed25519`, fh.hex(d.edPub) === k.ed25519_public_hex);
  check(`keys/${k.name}/x25519`, fh.hex(d.xPub) === k.x25519_public_hex);
  check(`keys/${k.name}/device_id`, fh.deviceIdFor(fh.unhex(k.ed25519_public_hex)) === k.device_id);
}

// peer messages
const pm = load("peer-messages.json");
for (const c of pm.cases) {
  const trusted = new Map(Object.entries(c.trusted_keys).map(([id, h]) => [id, fh.unhex(h)]));
  const r = fh.verifyPeerMessage(fh.unhex(c.signed_peer_message_hex), { receiverId: c.receiver_device_id, trusted, nowMs: c.verify_at_ms });
  check(`peer/${c.name}/valid`, r.ok === c.expected.valid, JSON.stringify(r.error ?? ""));
  if (!c.expected.valid) check(`peer/${c.name}/error`, r.error === c.expected.error, `${r.error} != ${c.expected.error}`);
  if (c.expected.valid) {
    check(`peer/${c.name}/decoded`, JSON.stringify(toJson(PeerMessageBodySchema, r.body)) === JSON.stringify(c.expected.decoded_body));
  }
}
{
  const valid = (s) => /^[0-9a-f]{32}$/.test(s);
  for (const s of pm.session_ids.valid) check(`peer/session_id/valid/${s}`, valid(s));
  for (const s of pm.session_ids.invalid) check(`peer/session_id/invalid/${s || "empty"}`, !valid(s));
  // A host's replay cache starts when the host does: nothing signed before that is accepted.
  const c = pm.cases.find((x) => x.name === pm.restart_case.case);
  const trusted = new Map(Object.entries(c.trusted_keys).map(([id, h]) => [id, fh.unhex(h)]));
  for (const r of pm.restart_case.cases) {
    const v = fh.verifyPeerMessage(fh.unhex(c.signed_peer_message_hex), { receiverId: c.receiver_device_id, trusted, nowMs: c.verify_at_ms, notBeforeMs: r.host_started_ms });
    check(`peer/restart/${r.host_started_ms}`, (v.ok ? "valid" : v.error) === r.expected, JSON.stringify(v.error ?? ""));
  }
}
{
  const c = pm.cases.find((x) => x.name === pm.replay_case.case);
  const trusted = new Map(Object.entries(c.trusted_keys).map(([id, h]) => [id, fh.unhex(h)]));
  const seen = new Set();
  const opts = { receiverId: c.receiver_device_id, trusted, nowMs: c.verify_at_ms, seenNonces: seen };
  check("peer/replay/first", fh.verifyPeerMessage(fh.unhex(c.signed_peer_message_hex), opts).ok === true);
  check("peer/replay/second", fh.verifyPeerMessage(fh.unhex(c.signed_peer_message_hex), opts).error === "replay");
}

// pairing
const pr = load("pairing.json");
{
  const inv = fh.inviteFromUrl(pr.invite.url);
  check("pairing/invite/host_id", inv.hostDeviceId === byName.host.device_id);
  check("pairing/invite/secret", fh.hex(inv.inviteSecret) === pr.invite.invite_secret_hex);
  check("pairing/invite/keys", fh.hex(inv.hostEdPub) === byName.host.ed25519_public_hex && fh.hex(inv.hostXPub) === byName.host.x25519_public_hex);
  check("pairing/invite/binds", inv.bindsCeremony === pr.invite.binds_ceremony);
  const legacy = fh.inviteFromUrl(pr.invite.legacy_url);
  check("pairing/invite/legacy", legacy.bindsCeremony === false && legacy.hostDeviceId === inv.hostDeviceId && fh.hex(legacy.inviteSecret) === pr.invite.invite_secret_hex);
  check("pairing/invite/case_insensitive", fh.inviteFromUrl(pr.invite.case_insensitive_url).hostDeviceId === inv.hostDeviceId);
  for (const bad of pr.invite.invalid) {
    let error = "accepted";
    try { fh.inviteFromUrl(bad.url); } catch (e) { error = e.message; }
    check(`pairing/invite/invalid/${bad.name}`, error === bad.error, `${error} != ${bad.error}`);
  }
  const body = fh.verifyPairRequest(fh.unhex(pr.pair_request.wire_hex), inv.inviteSecret, inv.hostDeviceId);
  check("pairing/request/decoded", JSON.stringify(toJson(PairRequestBodySchema, body)) === JSON.stringify(pr.pair_request.decoded_body));
  let threw = "";
  const tampered = fh.unhex(pr.pair_request.wire_hex);
  try {
    // Re-encode with the tampered MAC.
    const { PairRequestSchema } = await import("./gen/farhand/v1/pairing_pb.js");
    const m = fromBinary(PairRequestSchema, tampered);
    m.mac = fh.unhex(pr.pair_request.tampered_mac_hex);
    fh.verifyPairRequest(toBinary(PairRequestSchema, m), inv.inviteSecret, inv.hostDeviceId);
  } catch (e) { threw = e.message; }
  check("pairing/request/tampered_mac", threw === "bad_mac", threw);

  const chal = fromBinary(PairChallengeSchema, fh.unhex(pr.pair_challenge.wire_hex));
  check("pairing/challenge/sig", fh.ed25519Verify(inv.hostEdPub, fh.domainSeparated(fh.DOMAIN.pairChallenge, chal.body), chal.signature));
  const res = fromBinary(PairResultSchema, fh.unhex(pr.pair_result.wire_hex));
  check("pairing/result/sig", fh.ed25519Verify(inv.hostEdPub, fh.domainSeparated(fh.DOMAIN.pairResult, res.body), res.signature));
  check("pairing/result/approved", fromBinary(PairResultBodySchema, res.body).approved === true);

  // Challenge and result must belong to the ceremony the client started.
  const requestBody = fh.unhex(pr.pair_request.body_hex);
  check("pairing/ceremony/request_hash", fh.hex(fh.pairRequestHash(requestBody)) === pr.ceremony.request_hash_hex);
  for (const c of pr.ceremony.cases) {
    const opts = { hostEdPub: inv.hostEdPub, hostDeviceId: inv.hostDeviceId, clientDeviceId: byName.client.device_id, requestBody,
      hostNonce: fh.unhex(pr.ceremony.host_nonce_hex), hostBinds: c.host_binds };
    const r = c.kind === "challenge" ? fh.verifyPairChallenge(fh.unhex(c.wire_hex), opts) : fh.verifyPairResult(fh.unhex(c.wire_hex), opts);
    check(`pairing/ceremony/${c.name}`, r.ok === c.expected.valid && (r.ok || r.error === c.expected.error), JSON.stringify(r.error ?? ""));
  }

  const client = fh.deviceKeysFromSeeds(fh.unhex(byName.client.ed25519_seed_hex), fh.unhex(byName.client.x25519_private_hex));
  const shared = fh.x25519Shared(client.xPrivate, inv.hostXPub);
  check("pairing/sas/shared", fh.hex(shared) === pr.sas.x25519_shared_hex);
  const code = fh.pairingSas({ sharedSecret: shared, inviteSecret: inv.inviteSecret, hostEdPub: inv.hostEdPub, clientEdPub: client.edPub,
    hostNonce: fh.unhex(pr.sas.host_nonce_hex), clientNonce: fh.unhex(pr.sas.client_nonce_hex) });
  check("pairing/sas/code", code === pr.sas.code, `${code} != ${pr.sas.code}`);
}

// auth
{
  const a = load("auth.json");
  const pub = fh.unhex(byName.client.ed25519_public_hex);
  check("auth/signature", fh.ed25519Verify(pub, fh.domainSeparated(fh.DOMAIN.auth, new TextEncoder().encode(a.challenge)), fh.unhex(a.signature_hex)));
}

// channel messages: decode hex -> JSON matches, and JSON -> encode -> hex matches
{
  const cm = load("channel-messages.json");
  const { fromJson } = await import("@bufbuild/protobuf");
  for (const c of cm.cases) {
    const msg = fromBinary(ChannelMessageSchema, fh.unhex(c.hex));
    check(`channel/${c.name}/decode`, JSON.stringify(toJson(ChannelMessageSchema, msg)) === JSON.stringify(c.json));
    check(`channel/${c.name}/encode`, fh.hex(toBinary(ChannelMessageSchema, fromJson(ChannelMessageSchema, c.json))) === c.hex);
  }
  for (const c of cm.viewport_marker.cases) {
    check(`channel/viewport_marker/${c.generation}`, JSON.stringify(fh.viewportMarkerBits(c.generation)) === JSON.stringify(c.cells) && fh.viewportMarkerRead(c.cells) === c.generation);
  }
  for (const [i, c] of cm.viewport_marker.invalid.entries()) check(`channel/viewport_marker/invalid-${i}`, fh.viewportMarkerRead(c.cells) === null);
  for (const s of cm.seq_newer.cases) check(`channel/seq/${s.a}-${s.b}`, fh.seqNewer(s.a, s.b) === s.newer);
}

// signaling frames
{
  const sg = load("signaling.json");
  for (const c of sg.cases) {
    const msg = fromBinary(SignalingFrameSchema, fh.unhex(c.hex));
    check(`signaling/${c.name}`, JSON.stringify(toJson(SignalingFrameSchema, msg)) === JSON.stringify(c.json));
  }
}

// HID swap
{
  const h = load("hid-usages.json");
  for (const s of h.swap_ctrl_cmd.usages) check(`hid/swap/${s.in}`, swapCtrlCmd(s.in) === s.out);
  for (const s of h.swap_ctrl_cmd.modifiers) check(`hid/swapmods/${s.in}`, swapCtrlCmdModifiers(s.in) === s.out);
  const usages = new Set();
  for (const k of h.keys) { check(`hid/unique/${k.usage}`, !usages.has(k.usage)); usages.add(k.usage); }
}

void crypto; void create;
console.log(`${passes} passed, ${failures} failed`);
process.exit(failures ? 1 : 0);
