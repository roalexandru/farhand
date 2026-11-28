// Generates ../test-vectors/*.json deterministically (Ed25519 per RFC 8032 is
// deterministic; seeds and nonces below are fixed). Run: npm run gen-vectors
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { create, toBinary, fromBinary, toJson } from "@bufbuild/protobuf";
import * as fh from "./farhand.mjs";
import { HID_KEYS, swapCtrlCmd, swapCtrlCmdModifiers } from "./hid.mjs";
import { PeerMessageBodySchema, SignedPeerMessageSchema, EndReason } from "./gen/farhand/v1/peer_pb.js";
import { ChannelMessageSchema, MouseButton, ScrollPhase } from "./gen/farhand/v1/datachannel_pb.js";
import { Platform } from "./gen/farhand/v1/common_pb.js";
import { PairRequestBodySchema } from "./gen/farhand/v1/pairing_pb.js";
import { SignalingFrameSchema, Role } from "./gen/farhand/v1/signaling_pb.js";

const OUT = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../test-vectors");
fs.mkdirSync(OUT, { recursive: true });
const write = (name, obj) => fs.writeFileSync(path.join(OUT, name), JSON.stringify(obj, null, 2) + "\n");
const seed = (label) => new Uint8Array(crypto.createHash("sha256").update(`farhand test vector: ${label}`).digest());
const nonce16 = (label) => seed(label).subarray(0, 16);

const host = fh.deviceKeysFromSeeds(seed("host ed25519"), seed("host x25519"));
const client = fh.deviceKeysFromSeeds(seed("client ed25519"), seed("client x25519"));
const mallory = fh.deviceKeysFromSeeds(seed("mallory ed25519"), seed("mallory x25519"));
const keyJson = (k, name) => ({
  name,
  ed25519_seed_hex: fh.hex(k.edSeed),
  ed25519_public_hex: fh.hex(k.edPub),
  x25519_private_hex: fh.hex(k.xPriv),
  x25519_public_hex: fh.hex(k.xPub),
  device_id: k.deviceId,
});

// ---------- keys.json ----------
write("keys.json", {
  description: "Fixed device keys used by every other vector. device_id = hex(SHA-256(ed25519_public)[0..16]).",
  devices: [keyJson(host, "host"), keyJson(client, "client"), keyJson(mallory, "mallory (never paired)")],
});

// ---------- peer-messages.json ----------
const NOW = 1798761600000; // 2027-01-01T00:00:00Z
const SESSION = "6a1f0c2e9b7d4e58a3c1f2e4d6b8a0c2";
const SDP_OFFER = [
  "v=0", "o=- 4611731400430051336 2 IN IP4 127.0.0.1", "s=-", "t=0 0",
  "a=group:BUNDLE 0 1", "a=extmap-allow-mixed", "a=msid-semantic: WMS",
  "m=video 9 UDP/TLS/RTP/SAVPF 102", "c=IN IP4 0.0.0.0", "a=rtcp:9 IN IP4 0.0.0.0",
  "a=ice-ufrag:8hhY", "a=ice-pwd:asd88fgpdd777uzjYhagZg", "a=ice-options:trickle",
  "a=fingerprint:sha-256 D1:2C:BE:AD:C4:F6:64:5C:25:16:11:9C:AF:E7:0F:73:79:36:4E:9C:1E:15:54:39:0C:06:8B:56:96:97:2F:47",
  "a=setup:actpass", "a=mid:0", "a=recvonly", "a=rtcp-mux", "a=rtpmap:102 H264/90000",
  "a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f",
  "m=application 9 UDP/DTLS/SCTP webrtc-datachannel", "c=IN IP4 0.0.0.0", "a=ice-ufrag:8hhY",
  "a=ice-pwd:asd88fgpdd777uzjYhagZg",
  "a=fingerprint:sha-256 D1:2C:BE:AD:C4:F6:64:5C:25:16:11:9C:AF:E7:0F:73:79:36:4E:9C:1E:15:54:39:0C:06:8B:56:96:97:2F:47",
  "a=setup:actpass", "a=mid:1", "a=sctp-port:5000", "a=max-message-size:262144", "",
].join("\r\n");
const SDP_ANSWER = SDP_OFFER.replace("a=setup:actpass", "a=setup:active").replace("a=recvonly", "a=sendonly")
  .replaceAll("D1:2C:BE:AD", "7A:44:01:9E");

const peerCase = (sender, bodyInit) => fh.signPeerMessage(sender, bodyInit);
const caseJson = (name, description, receiver, signed, expected, extra = {}) => ({
  name, description,
  receiver_device_id: receiver.deviceId,
  verify_at_ms: NOW,
  signed_peer_message_hex: fh.hex(signed.wire),
  body_hex: fh.hex(signed.body ?? fromBinary(SignedPeerMessageSchema, signed.wire).body),
  signature_hex: fh.hex(signed.signature ?? fromBinary(SignedPeerMessageSchema, signed.wire).signature),
  expected,
  ...extra,
});
const decodedJson = (bodyBytes) => toJson(PeerMessageBodySchema, fromBinary(PeerMessageBodySchema, bodyBytes));

const offer = peerCase(client, {
  fromDeviceId: client.deviceId, toDeviceId: host.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 1500), nonce: nonce16("offer"),
  kind: { case: "offer", value: { sdp: SDP_OFFER, iceRestart: false, options: { swapCtrlCmd: false, forceRelay: false, quality: { preset: 0 } } } },
});
// Terminal-only session (Terminal screen): no capture, no video, no screen input.
const offerTerminal = peerCase(client, {
  fromDeviceId: client.deviceId, toDeviceId: host.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 1400), nonce: nonce16("offer-terminal"),
  kind: { case: "offer", value: { sdp: SDP_OFFER, iceRestart: false, options: { terminalOnly: true } } },
});
const answer = peerCase(host, {
  fromDeviceId: host.deviceId, toDeviceId: client.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 1200), nonce: nonce16("answer"),
  kind: { case: "answer", value: { sdp: SDP_ANSWER, display: { displayId: 1, widthPx: 3024, heightPx: 1964, widthPt: 1512, heightPt: 982, name: "Built-in Retina Display" } } },
});
const ice = peerCase(client, {
  fromDeviceId: client.deviceId, toDeviceId: host.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 1000), nonce: nonce16("ice"),
  kind: { case: "ice", value: { candidate: "candidate:842163049 1 udp 1677729535 203.0.113.7 54321 typ srflx raddr 192.168.1.20 rport 54321 generation 0", sdpMid: "0", sdpMlineIndex: 0 } },
});
const end = peerCase(host, {
  fromDeviceId: host.deviceId, toDeviceId: client.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 100), nonce: nonce16("end"),
  kind: { case: "end", value: { reason: EndReason.HOTKEY, message: "" } },
});

// Tampered: a signaling-server MITM swaps the DTLS fingerprint inside the offer but keeps the signature.
const tamperedBodyMsg = fromBinary(PeerMessageBodySchema, offer.body);
tamperedBodyMsg.kind.value.sdp = SDP_OFFER.replaceAll("D1:2C:BE:AD", "EE:EE:EE:EE");
const tamperedBody = toBinary(PeerMessageBodySchema, tamperedBodyMsg);
const tamperedSdp = { body: tamperedBody, signature: offer.signature,
  wire: toBinary(SignedPeerMessageSchema, create(SignedPeerMessageSchema, { body: tamperedBody, signature: offer.signature })) };
// Flipped bit in the signature.
const badSig = Uint8Array.from(offer.signature); badSig[10] ^= 0x01;
const flippedSig = { body: offer.body, signature: badSig,
  wire: toBinary(SignedPeerMessageSchema, create(SignedPeerMessageSchema, { body: offer.body, signature: badSig })) };
// Mallory claims to be the client (from = client id) but signs with her own key.
const impostor = peerCase(mallory, {
  fromDeviceId: client.deviceId, toDeviceId: host.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 1500), nonce: nonce16("impostor"),
  kind: { case: "offer", value: { sdp: SDP_OFFER } },
});
// Mallory signs correctly as herself, but she is not paired.
const unpaired = peerCase(mallory, {
  fromDeviceId: mallory.deviceId, toDeviceId: host.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 1500), nonce: nonce16("unpaired"),
  kind: { case: "offer", value: { sdp: SDP_OFFER } },
});
const wrongRecipient = peerCase(client, {
  fromDeviceId: client.deviceId, toDeviceId: mallory.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 1500), nonce: nonce16("wrong-recipient"),
  kind: { case: "offer", value: { sdp: SDP_OFFER } },
});
const stale = peerCase(client, {
  fromDeviceId: client.deviceId, toDeviceId: host.deviceId, sessionId: SESSION,
  timestampMs: BigInt(NOW - 10 * 60 * 1000), nonce: nonce16("stale"),
  kind: { case: "offer", value: { sdp: SDP_OFFER } },
});

const pairedAtHost = { [client.deviceId]: fh.hex(client.edPub) };
const pairedAtClient = { [host.deviceId]: fh.hex(host.edPub) };
write("peer-messages.json", {
  description: "SignedPeerMessage vectors. Verify with: trusted keys = `trusted_keys` (device_id -> ed25519 public hex), now = verify_at_ms, receiver = receiver_device_id, max clock skew 120000 ms, nonce replay rejected. Signature input = utf8('farhand/v1/peer') || 0x00 || body.",
  signature_domain: fh.DOMAIN.peer,
  max_clock_skew_ms: fh.MAX_CLOCK_SKEW_MS,
  cases: [
    caseJson("offer_valid", "Client offer, correctly signed.", host, offer, { valid: true, decoded_body: decodedJson(offer.body) }, { trusted_keys: pairedAtHost }),
    caseJson("offer_terminal_only", "Client offer for a terminal-only session (SessionOptions.terminal_only).", host, offerTerminal, { valid: true, decoded_body: decodedJson(offerTerminal.body) }, { trusted_keys: pairedAtHost }),
    caseJson("answer_valid", "Host answer, correctly signed.", client, answer, { valid: true, decoded_body: decodedJson(answer.body) }, { trusted_keys: pairedAtClient }),
    caseJson("ice_valid", "Client ICE candidate.", host, ice, { valid: true, decoded_body: decodedJson(ice.body) }, { trusted_keys: pairedAtHost }),
    caseJson("end_valid", "Host ends the session (hotkey).", client, end, { valid: true, decoded_body: decodedJson(end.body) }, { trusted_keys: pairedAtClient }),
    caseJson("offer_tampered_sdp", "MITM replaced the DTLS fingerprint in the SDP; signature kept. MUST be rejected.", host, tamperedSdp, { valid: false, error: "bad_signature" }, { trusted_keys: pairedAtHost }),
    caseJson("offer_flipped_signature_bit", "One bit of the signature flipped. MUST be rejected.", host, flippedSig, { valid: false, error: "bad_signature" }, { trusted_keys: pairedAtHost }),
    caseJson("offer_impostor_key", "Claims from=client but signed with another key. MUST be rejected.", host, impostor, { valid: false, error: "bad_signature" }, { trusted_keys: pairedAtHost }),
    caseJson("offer_unpaired_sender", "Validly signed by a device that is not paired (or was revoked). MUST be rejected.", host, unpaired, { valid: false, error: "unknown_sender" }, { trusted_keys: pairedAtHost }),
    caseJson("offer_revoked_sender", "The client's own valid offer after the host revoked it (empty trust list). MUST be rejected.", host, offer, { valid: false, error: "unknown_sender" }, { trusted_keys: {} }),
    caseJson("offer_wrong_recipient", "Valid signature but addressed to another device. MUST be rejected.", host, wrongRecipient, { valid: false, error: "wrong_recipient" }, { trusted_keys: pairedAtHost }),
    caseJson("offer_stale", "Timestamp 10 minutes old. MUST be rejected.", host, stale, { valid: false, error: "stale" }, { trusted_keys: pairedAtHost }),
  ],
  replay_case: {
    description: "Verifying offer_valid twice with the same nonce cache: first accepted, second rejected with error 'replay'.",
    case: "offer_valid",
  },
});

// ---------- pairing.json ----------
const inviteSecret = seed("invite secret").subarray(0, 16);
const clientNonce = nonce16("client nonce");
const hostNonce = nonce16("host nonce");
const inviteUrl = fh.inviteToUrl({ hostDeviceId: host.deviceId, hostEdPub: host.edPub, hostXPub: host.xPub, inviteSecret, hostName: "Studio Mac" });
const req = fh.makePairRequest(client, inviteSecret, {
  client: { deviceId: client.deviceId, keys: { ed25519: client.edPub, x25519: client.xPub }, name: "Test iPhone", platform: Platform.IOS, appVersion: "1.0.0" },
  hostDeviceId: host.deviceId, clientNonce, timestampMs: BigInt(NOW),
});
const challenge = fh.makePairChallenge(host, { hostDeviceId: host.deviceId, clientDeviceId: client.deviceId, hostNonce });
const result = fh.makePairResult(host, { hostDeviceId: host.deviceId, clientDeviceId: client.deviceId, approved: true, hostName: "Studio Mac" });
const sharedHost = fh.x25519Shared(host.xPrivate, client.xPub);
const sharedClient = fh.x25519Shared(client.xPrivate, host.xPub);
if (fh.hex(sharedHost) !== fh.hex(sharedClient)) throw new Error("x25519 mismatch");
const sas = fh.pairingSas({ sharedSecret: sharedHost, inviteSecret, hostEdPub: host.edPub, clientEdPub: client.edPub, hostNonce, clientNonce });
const wrongSecretMac = fh.hmacSha256(seed("other secret").subarray(0, 16), fh.domainSeparated(fh.DOMAIN.pairRequest, req.body));

write("pairing.json", {
  description: "QR pairing vectors. Host = keys.json 'host', client = keys.json 'client'.",
  invite: {
    url: inviteUrl,
    invite_secret_hex: fh.hex(inviteSecret),
    host_device_id: host.deviceId,
    host_name: "Studio Mac",
  },
  pair_request: {
    domain: fh.DOMAIN.pairRequest,
    body_hex: fh.hex(req.body),
    decoded_body: toJson(PairRequestBodySchema, fromBinary(PairRequestBodySchema, req.body)),
    mac_hex: fh.hex(req.mac),
    signature_hex: fh.hex(req.signature),
    wire_hex: fh.hex(req.wire),
    note: "mac = HMAC-SHA256(invite_secret, domain||0x00||body); signature = Ed25519(client, domain||0x00||body)",
    tampered_mac_hex: fh.hex(wrongSecretMac),
    tampered_mac_expected: "bad_mac (MAC computed with a different invite secret)",
  },
  pair_challenge: {
    domain: fh.DOMAIN.pairChallenge, body_hex: fh.hex(challenge.body), signature_hex: fh.hex(challenge.signature), wire_hex: fh.hex(challenge.wire),
  },
  pair_result: {
    domain: fh.DOMAIN.pairResult, body_hex: fh.hex(result.body), signature_hex: fh.hex(result.signature), wire_hex: fh.hex(result.wire),
  },
  sas: {
    domain: fh.DOMAIN.pairingSas,
    x25519_shared_hex: fh.hex(sharedHost),
    host_nonce_hex: fh.hex(hostNonce),
    client_nonce_hex: fh.hex(clientNonce),
    code: sas,
    rule: "HKDF-SHA256(ikm=x25519_shared, salt=SHA-256(invite_secret), info=domain||0x00||host_ed25519||client_ed25519||host_nonce||client_nonce, L=4) -> uint32 BE mod 1e6 -> 6 digits",
  },
});

// ---------- auth.json ----------
const challengeStr = "1798761600000.Zm9vYmFyYmF6cXV4.ab12";
write("auth.json", {
  description: "Device auth to the worker. signature = Ed25519(device, utf8('farhand/v1/auth') || 0x00 || utf8(challenge)). The challenge string is opaque to clients.",
  device: "client",
  challenge: challengeStr,
  signature_hex: fh.hex(fh.signAuthChallenge(client, challengeStr)),
});

// ---------- channel-messages.json ----------
const ch = (name, kind, note) => {
  const msg = create(ChannelMessageSchema, { kind });
  return { name, note, hex: fh.hex(toBinary(ChannelMessageSchema, msg)), json: toJson(ChannelMessageSchema, msg) };
};
write("channel-messages.json", {
  description: "ChannelMessage encodings (proto3 binary as hex + canonical proto3 JSON). Floats chosen to be exact in float32.",
  cases: [
    ch("pointer_move_center", { case: "pointerMove", value: { seq: 1, x: 0.5, y: 0.5 } }, "fh-u channel"),
    ch("pointer_move_wrapped_seq", { case: "pointerMove", value: { seq: 0xffffffff, x: 0.25, y: 0.75 } }, "seq wraps: 0 is newer than 0xffffffff"),
    ch("left_down", { case: "pointerButton", value: { button: MouseButton.LEFT, down: true, x: 0.5, y: 0.5, clickCount: 1 } }, ""),
    ch("left_up", { case: "pointerButton", value: { button: MouseButton.LEFT, down: false, x: 0.5, y: 0.5, clickCount: 1 } }, ""),
    ch("right_click_down", { case: "pointerButton", value: { button: MouseButton.RIGHT, down: true, x: 0.125, y: 0.875, clickCount: 1 } }, "two-finger tap on iPhone"),
    ch("double_click_second_down", { case: "pointerButton", value: { button: MouseButton.LEFT, down: true, x: 0.5, y: 0.5, clickCount: 2 } }, ""),
    ch("scroll_trackpad", { case: "scroll", value: { dx: 0, dy: 12.5, phase: ScrollPhase.CHANGED } }, "positive dy scrolls content down"),
    ch("scroll_wheel_tick", { case: "scroll", value: { dx: 0, dy: -40, phase: ScrollPhase.NONE } }, ""),
    ch("key_cmd_down", { case: "key", value: { usage: 0xe3, down: true, modifiers: 0x08 } }, "Left GUI (Command) down"),
    ch("key_c_down_with_cmd", { case: "key", value: { usage: 0x06, down: true, modifiers: 0x08 } }, "⌘C"),
    ch("key_c_up", { case: "key", value: { usage: 0x06, down: false, modifiers: 0x08 } }, ""),
    ch("key_cmd_up", { case: "key", value: { usage: 0xe3, down: false, modifiers: 0x00 } }, ""),
    ch("key_return_repeat", { case: "key", value: { usage: 0x28, down: true, modifiers: 0, repeat: true } }, ""),
    ch("text_unicode", { case: "text", value: { text: "héllo 👋" } }, "soft keyboard text, typed as Unicode on the host"),
    ch("release_all", { case: "releaseAll", value: {} }, ""),
    ch("clipboard", { case: "clipboard", value: { text: "copied text" } }, ""),
    ch("keyframe_request", { case: "keyframeRequest", value: {} }, ""),
    ch("end_user", { case: "end", value: { reason: EndReason.USER } }, ""),
    ch("ping", { case: "ping", value: { id: 7n, sentUs: 1234567890n } }, ""),
    ch("terminal_open", { case: "terminalOpen", value: { cols: 80, rows: 24, term: "xterm-256color" } }, "client asks for a login shell on an 80x24 PTY"),
    ch("terminal_input_ls", { case: "terminalInput", value: { data: new TextEncoder().encode("ls -la\r") } }, "typed bytes; Return is CR"),
    ch("terminal_input_ctrl_c", { case: "terminalInput", value: { data: Uint8Array.of(0x03) } }, "Ctrl-C"),
    ch("terminal_resize", { case: "terminalResize", value: { cols: 120, rows: 40 } }, ""),
    ch("terminal_output", { case: "terminalOutput", value: { data: new TextEncoder().encode("\u001b[1;36mhi\u001b[0m\r\n") } }, "raw PTY bytes incl. escape sequences"),
    ch("terminal_exit_status", { case: "terminalExit", value: { status: 3, reason: "" } }, "shell exited with status 3"),
    ch("set_resolution", { case: "setResolution", value: { mode: { widthPt: 1280, heightPt: 800, hidpi: true } } }, "client asks the host to run the captured display at 1280x800 points, HiDPI"),
    ch("set_resolution_restore", { case: "setResolution", value: { mode: {} } }, "zero-size mode: back to the owner's own resolution"),
    ch("terminal_exit_refused", { case: "terminalExit", value: { status: -1, reason: "Terminal access is turned off on this Mac." } }, "host refused TerminalOpen; negative int32 is a 10-byte varint"),
  ],
  seq_newer: {
    rule: "a is newer than b iff ((a - b) mod 2^32) is in [1, 2^31)",
    cases: [[1, 0, true], [0, 0xffffffff, true], [0xffffffff, 0, false], [5, 5, false], [0x80000000, 0, false], [0x7fffffff, 0, true]]
      .map(([a, b, newer]) => { if (fh.seqNewer(a, b) !== newer) throw new Error("seq"); return { a, b, newer }; }),
  },
});

// ---------- hid-usages.json ----------
write("hid-usages.json", {
  description: "USB HID page 0x07 usages Farhand uses. mac_vk = Carbon kVK_* code the macOS host injects; win_scan = PC set-1 scan code for a Windows client (0xE0xx = E0-prefixed). null = none.",
  keys: HID_KEYS.map(([usage, name, macVK, winScan]) => ({ usage, name, mac_vk: macVK, win_scan: winScan })),
  modifier_bits: { LeftControl: 1, LeftShift: 2, LeftAlt: 4, LeftGUI: 8, RightControl: 16, RightShift: 32, RightAlt: 64, RightGUI: 128 },
  swap_ctrl_cmd: {
    usages: [0xe0, 0xe3, 0xe4, 0xe7, 0x04].map((u) => ({ in: u, out: swapCtrlCmd(u) })),
    modifiers: [0x01, 0x08, 0x09, 0x10, 0x80, 0x22, 0xff].map((m) => ({ in: m, out: swapCtrlCmdModifiers(m) })),
  },
});

// ---------- signaling.json ----------
const sf = (name, kind) => {
  const msg = create(SignalingFrameSchema, { kind });
  return { name, hex: fh.hex(toBinary(SignalingFrameSchema, msg)), json: toJson(SignalingFrameSchema, msg) };
};
write("signaling.json", {
  description: "SignalingFrame encodings (WebSocket binary messages).",
  cases: [
    sf("relay_offer", { case: "relay", value: { toDeviceId: host.deviceId, fromDeviceId: "", payload: offer.wire } }),
    sf("pairing_window_open", { case: "pairingWindow", value: { ttlSeconds: 300 } }),
    sf("welcome_client", { case: "welcome", value: { role: Role.CLIENT, deviceId: client.deviceId, hostDeviceId: host.deviceId, hostOnline: true, peers: [], serverTimeMs: BigInt(NOW) } }),
  ],
});

console.log(`vectors written to ${OUT}; SAS=${sas}`);
