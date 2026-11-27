# Farhand protocol v1

This directory is the complete contract between Farhand devices and the
signaling service. A new client (Windows, web) can be built from this folder
alone. Check your implementation against `test-vectors/`. The Node reference
in `tools/` shows one way to do each step:

```bash
cd protocol/tools && npm install && npm run verify   # 224 checks, exit 0
```

| File | Contents |
|---|---|
| `proto/farhand/v1/common.proto` | Device keys, device info, platform |
| `proto/farhand/v1/signaling.proto` | WebSocket frames to and from the room server |
| `proto/farhand/v1/peer.proto` | End-to-end signed messages: offer, answer, ICE, end |
| `proto/farhand/v1/pairing.proto` | QR invite, pair request, challenge, result |
| `proto/farhand/v1/datachannel.proto` | Input, clipboard, control over WebRTC data channels |
| `test-vectors/*.json` | Fixed keys, valid and tampered signatures, SAS, encodings, HID table |

## 1. Primitives

| Purpose | Algorithm |
|---|---|
| Device signing key | Ed25519 (RFC 8032), 32-byte raw public key, 64-byte signature |
| Pairing key agreement | X25519 (RFC 7748), 32-byte raw keys |
| MAC | HMAC-SHA256 |
| KDF | HKDF-SHA256 (RFC 5869) |
| Encoding | Protocol Buffers proto3. REST uses JSON. Bytes in URLs use base64url without padding. |

- **Device ID** is the lowercase hex of the first 16 bytes of `SHA-256(ed25519_public)`. It is always 32 characters. Anyone can recompute it from the key, so a device can't claim a different ID.
- **Domain separation.** Every signature and MAC covers `utf8(domain) || 0x00 || payload`. The domains are:

  | Domain | Signed by | Payload |
  |---|---|---|
  | `farhand/v1/peer` | sender | `SignedPeerMessage.body` |
  | `farhand/v1/pair-request` | client (sig) + invite secret (MAC) | `PairRequest.body` |
  | `farhand/v1/pair-challenge` | host | `PairChallenge.body` |
  | `farhand/v1/pair-result` | host | `PairResult.body` |
  | `farhand/v1/auth` | device | UTF-8 challenge string from the server |
  | `farhand/v1/pairing-sas` | (HKDF info prefix) | see §4 |

- **Sign bytes, not objects.** Protobuf encoding is not canonical. Signed messages therefore carry the serialized body as `bytes`. Verify the signature over the exact bytes you received, and only then decode them. Never re-serialize before verifying.

Ed25519 signatures from some libraries (Apple CryptoKit) are randomized, and that is still valid. The vectors were made with deterministic RFC 8032 signing, so a deterministic signer reproduces them byte for byte. Any correct verifier accepts them either way.

## 2. Service API (`https://farhand.pmnotes.ai/api/v1`)

JSON over HTTPS. Errors are `{ "error": "<code>", "message": "..." }` with an HTTP status.

| Method + path | Auth | Body → Response |
|---|---|---|
| `POST /auth/challenge` | none | `{}` → `{ challenge, expires_at_ms }` |
| `POST /auth/token` | none | `{ challenge, ed25519_public, x25519_public, signature, name, platform, app_version }` (keys and signature as base64url; `platform` uses the enum names from `Platform`, e.g. `"PLATFORM_MACOS"`) → `{ token, device_id, expires_at_ms }` |
| `POST /auth/apple` | Bearer | `{ identity_token }` → `{ user_id }`. Links this device to the Apple account. Optional. |
| `GET /hosts` | Bearer (client) | → `{ hosts: [{ device_id, name, platform, online, last_seen_ms, ed25519_public }] }` for hosts paired with this device |
| `GET /pairings` | Bearer (host) | → `{ clients: [{ device_id, name, platform, paired_at_ms, last_seen_ms }] }` |
| `POST /pairings` | Bearer (host) | `{ client_device_id, client_ed25519_public, client_name, client_platform }` → `{ ok }`. Call this after the user approves a pairing. |
| `DELETE /pairings/{client_device_id}` | Bearer (host) | → `{ ok }`. Revokes the pairing and drops the client's live socket immediately. |
| `GET /ice` | Bearer | → `{ ice_servers: [{ urls, username?, credential? }], force_relay, ttl_seconds }` |
| `GET /rooms/{host_device_id}/ws` | Bearer | WebSocket upgrade (§3) |

`signature` in `/auth/token` is `Ed25519(device, "farhand/v1/auth" || 0x00 || utf8(challenge))` (vector: `auth.json`). Tokens last 1 hour. Re-authenticate when you get a 401. Browsers can't set headers on WebSockets, so for `/ws` they send the subprotocols `["farhand.v1", "bearer.<token>"]`.

`GET /ice` returns short-lived Cloudflare TURN credentials plus `stun:stun.cloudflare.com:3478`. When `force_relay` is true, both peers must set `iceTransportPolicy = "relay"`.

## 3. Signaling room

Each host Mac has one room, keyed by its device ID. Every binary WebSocket message carries exactly one `SignalingFrame`. Clients send the text message `ping` every 20 s, and the server answers `pong` without processing anything. The server drops sockets that stay silent for more than 60 s.

When you connect, the server sends `Welcome` with your role:

- `ROLE_HOST`: your device ID equals the room ID.
- `ROLE_CLIENT`: you hold an active pairing with the host.
- `ROLE_PAIRING_GUEST`: you are unpaired, and the host currently has a pairing window open. Guests may only send `PairingRelay`.
- Anyone else is rejected with HTTP 403.

`Presence` frames report devices joining and leaving. `Relay{to_device_id, payload}` forwards an opaque `SignedPeerMessage`, and the server stamps `from_device_id` with your authenticated identity. The server never inspects `payload`.

## 4. Pairing

```
Host                                   Server                         Client
 | shows QR (invite URL)                                                |
 |-- PairingWindow{ttl 300} ----------->|                               |
 |                                      |<--- WS join (guest) ---------| scans QR
 |<---------------- PairingRelay{PairRequest} -------------------------|
 | verify MAC (secret from QR) + client signature + device id          |
 |----------------- PairingRelay{PairChallenge(host_nonce)} ---------->|
 | both compute SAS from X25519 + nonces, show "123 456"                |
 | user clicks Approve                                                  |
 |-- POST /pairings ------------------->|                               |
 |----------------- PairingRelay{PairResult(approved)} --------------->|
 | rotate invite secret, close window                                   | store host keys
```

**Invite URL** (the QR content). It is a fragment URL, so the secret is never sent to a server:

```
https://farhand.pmnotes.ai/pair#v=1&h=<host_device_id>&k=<b64url ed25519>&x=<b64url x25519>&s=<b64url 16-byte secret>&n=<host name>[&u=<api base>]
```

The client must check that `deviceId(k) == h`. The host must check all of the following before replying:

- The `PairRequest.mac` matches.
- `client.device_id == deviceId(client.keys.ed25519)`.
- The client signature is valid.
- `host_device_id` is its own ID.
- The nonce is 16 bytes.

**SAS (short authentication string):**

```
ikm  = X25519(own_private, peer_public)
salt = SHA-256(invite_secret)
info = utf8("farhand/v1/pairing-sas") || 0x00 || host_ed25519 || client_ed25519 || host_nonce || client_nonce
code = uint32_be(HKDF-SHA256(ikm, salt, info, 4)) mod 1_000_000   → 6 digits, zero-padded
```

The client verifies `PairChallenge` and `PairResult` against the host Ed25519 key from the QR, not one supplied by the server. Vectors: `pairing.json` (expected code `475344`).

## 5. Sessions (signed SDP)

The client always makes the offer. One connection attempt runs as follows:

1. The client calls `GET /ice` and creates the peer connection, with `iceTransportPolicy=relay` if `force_relay` is set.
2. The client creates data channels `fh-u` (`ordered:false, maxRetransmits:0`) and `fh-r` (reliable), plus a `recvonly` video transceiver that prefers H.264.
3. The client sends `PeerMessageBody{offer}` wrapped in `SignedPeerMessage`, inside `Relay`.
4. The host verifies it (rules below) and replies `answer` with `DisplayInfo`, or `reject`.
5. Both sides trickle `ice` messages, each one signed the same way.
6. Either side ends with `end`, sent over the data channel first (fastest), then signed via the room.

**Receivers MUST reject a `SignedPeerMessage` unless all of these hold:**

1. The body decodes, and `from_device_id` is in the receiver's own list of paired peers (the host's paired-client list, or the client's host list). Revoked devices are not in that list.
2. The Ed25519 signature over `"farhand/v1/peer" || 0x00 || body` verifies with that peer's stored key.
3. `to_device_id` equals the receiver's ID.
4. `|now - timestamp_ms| <= 120000`.
5. `(from_device_id, nonce)` has not been seen before (keep a cache for at least 240 s).

The SDP carries the DTLS certificate fingerprint. Because the SDP is signed, the signaling server can't substitute its own certificate, so it can't MITM the media or data channels. Vectors: `peer-messages.json`. The vectors include tampered SDP, a flipped signature bit, an impostor key, an unpaired sender, a revoked sender, the wrong recipient, a stale timestamp, and a replay.

To recover from a network change, the client sends a new offer with `ice_restart=true` and the same `session_id`. The host keeps the session (and the last frame stays on the client's screen) for up to 30 s while waiting.

## 6. Data channels

Every message is one `ChannelMessage`.

- **Pointer.** Positions are absolute and normalized to the captured display: `x, y ∈ [0,1]`, origin top-left. `PointerMove` goes on `fh-u` with a `seq` (serial-number arithmetic, RFC 1982). The host drops moves that aren't newer than the last one it applied. Buttons repeat the position, and `click_count` gives double or triple clicks.
- **Scroll.** Deltas are in host points. Positive `dy` scrolls content down. The client applies natural or reversed direction before sending. `phase` carries trackpad gesture phases, and `NONE` means a discrete wheel tick.
- **Keys.** USB HID usage page 0x07. Modifiers are sent as their own key events (`0xE0–0xE7`). Every event also carries the full modifier byte (boot-protocol layout), so the host can resync. `TextInput` types Unicode directly. Use it for soft keyboards, IME and emoji: it doesn't depend on the host's keyboard layout.
- **Ctrl↔⌘.** With `SessionOptions.swap_ctrl_cmd`, the host swaps `0xE0↔0xE3` and `0xE4↔0xE7`, and the matching modifier bits.
- **ReleaseAll.** Send it on focus loss and before ending the session.
- **Host → client.** The host sends `DisplayInfo` (also after resolution changes), `CursorPosition` (when the cursor moves locally) and `HostStatus`.

`hid-usages.json` maps every usage Farhand supports to a macOS `kVK_*` code (what the host injects) and a PC set-1 scan code (for a Windows client).

## 7. Video

The video is one H.264 track (profile constrained-baseline or high, `packetization-mode=1`). It has no B-frames, and the host sends a keyframe on PLI/FIR or `KeyframeRequest`. The host sizes the stream from `VideoQuality`: `HIGH` is native resolution at up to 60 fps, `BALANCED` is at most 1920 px wide, and `LOW` is at most 1280 px wide at 30 fps. Audio is not part of v1.

## 8. Versioning

The service path, the signature domains and the proto package all say `v1`. Unknown fields must be ignored (proto3 default). A breaking change gets a new `v2` package and new domains.
