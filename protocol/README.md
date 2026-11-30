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
| `POST /pairings` | Bearer (host) | `{ client_device_id, client_ed25519_public, client_name, client_platform }` → `{ ok }`. Call this after the user approves a pairing. `client_ed25519_public` is required and must be the key the server registered for that device (400 if missing, 409 `key_mismatch` on mismatch). The client must also have sent a pairing message in this host's currently open pairing window (409 `not_pairing` otherwise), so a host can't pair a device, or undo its revoke, on its own; register the pairing before closing the window. |
| `DELETE /pairings/{client_device_id}` | Bearer (host) | → `{ ok, revoked }`. Revokes the pairing and drops the client's live socket immediately. |
| `DELETE /pairings/{host_device_id}?as=client` | Bearer (client) | → `{ ok, revoked }`. The client forgets a host: its pairing with that host is removed on the server. |
| `GET /ice` | Bearer | → `{ ice_servers: [{ urls, username?, credential? }], force_relay, ttl_seconds }` |
| `GET /rooms/{host_device_id}/ws` | Bearer | WebSocket upgrade (§3) |

`signature` in `/auth/token` is `Ed25519(device, "farhand/v1/auth" || 0x00 || utf8(challenge))` (vector: `auth.json`). Tokens last 1 hour. Re-authenticate when you get a 401. Browsers can't set headers on WebSockets, so for `/ws` they send the subprotocols `["farhand.v1", "bearer.<token>"]`.

`GET /ice` returns `stun:stun.cloudflare.com:3478` plus, **only for a device that holds at least one active pairing** (as host or client), short-lived Cloudflare TURN credentials. An unpaired or fully revoked device gets STUN only. TURN credentials are also capped per client IP (60/hour); past the cap the answer is STUN only, not an error. `ttl_seconds` defaults to 600 (10 minutes). When `force_relay` is true, both peers must set `iceTransportPolicy = "relay"`.

**Challenges are single-use.** Each `challenge` can be redeemed once. A reuse returns 401 `challenge_used`: fetch a new challenge and sign that. A request rejected for another reason does not use up its challenge.

**Methods.** A known path called with the wrong method returns 405 with an `Allow` header, before any auth check. Public pages (`/pair`, the AASA, `/appcast.xml`, downloads) accept only `GET` and `HEAD`. Unknown paths return 404.

**Rate limits.** Any route can return 429 `rate_limited` with a `Retry-After` header (seconds). Clients must wait at least that long and must not retry in a tight loop. Current limits (fixed one-minute or one-hour windows): auth calls 30/min per IP; new device registrations 10/hour per IP; authenticated calls 600/min per IP and 120/min per device (the token is verified first; a bad token is a plain 401); `GET /ice` 10/min per device; `POST /pairings` 60/hour per host.

## 3. Signaling room

Each host Mac has one room, keyed by its device ID. Every binary WebSocket message carries exactly one `SignalingFrame`. Clients send the text message `ping` every 20 s, and the server answers `pong` without processing anything. Any other text message closes the socket with code 1003. The server drops sockets that stay silent for more than 60 s.

When you connect, the server sends `Welcome` with your role:

- `ROLE_HOST`: your device ID equals the room ID.
- `ROLE_CLIENT`: you hold an active pairing with the host.
- `ROLE_PAIRING_GUEST`: you are unpaired, the host currently has a pairing window open, and (if the host set a window token) your join request carries it in the `X-Farhand-Window` header as lowercase hex (§4). Guests may only send `PairingRelay`. A wrong or missing token gets the same 403 as a closed window.
- Anyone else is rejected with HTTP 403.

**Limits.** A room accepts at most 4 concurrent pairing guests and 32 sockets in all; further joins get HTTP 429 `room_full` (the host can always join its own room, and a device reconnecting doesn't count against itself). Each socket may send binary frames at a burst of 100, refilled at 20 per second. A frame over the limit is dropped and answered with an error (code 429); after more than 50 dropped frames the socket is closed with code 4008 (one dropped frame is forgiven every 6 s, so occasional bursts never add up to a close). The bucket and the drop count belong to the device, not the socket: reconnecting does not reset them. Per pairing window, a guest device may join at most 6 times (further joins get HTTP 429 `rate_limited`) and send at most 8 pairing frames in total, across reconnects, before it is closed with 4008. A new window (new token) resets these allowances and closes guests admitted under the previous token. Clients should treat 429 `room_full` and close code 4008 as transient and reconnect with backoff.

`Presence` frames report devices joining and leaving. `Relay{to_device_id, payload}` forwards an opaque `SignedPeerMessage`, and the server stamps `from_device_id` with your authenticated identity. The server never inspects `payload`.

## 4. Pairing

```
Host                                   Server                         Client
 | shows QR (invite URL)                                                |
 |-- PairingWindow{ttl 120, token} ---->|                               |
 |                                      |<--- WS join (guest, token) --| scans QR
 |<---------------- PairingRelay{PairRequest} -------------------------|
 | verify MAC (secret from QR) + client signature + device id          |
 |----------------- PairingRelay{PairChallenge(host_nonce)} ---------->|
 | both compute SAS from X25519 + nonces; client shows "123 456"        |
 | user types the client's code on the host; host compares with its SAS |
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

**Window token.** `window_token = SHA-256(utf8("farhand/v1/pairing-window") || 0x00 || invite_secret)[0..16]`. The host sends it in `PairingWindow`, and a window can't be opened without one (error 400); a guest derives it from the scanned invite and sends it, hex-encoded, in the `X-Farhand-Window` header when joining. Devices that don't hold the invite therefore can't occupy the room's guest slots. The token reveals nothing usable about the secret (one-way, 128-bit secret). The invite (and its window) lasts 120 s; a pending confirmation extends the window by up to 120 s so the result can still be delivered.

**SAS (short authentication string):**

```
ikm  = X25519(own_private, peer_public)
salt = SHA-256(invite_secret)
info = utf8("farhand/v1/pairing-sas") || 0x00 || host_ed25519 || client_ed25519 || host_nonce || client_nonce
code = uint32_be(HKDF-SHA256(ikm, salt, info, 4)) mod 1_000_000   → 6 digits, zero-padded
```

The client verifies `PairChallenge` and `PairResult` against the host Ed25519 key from the QR, not one supplied by the server. Vectors: `pairing.json` (expected code `475344`).

**Confirmation ceremony (enforced on the host).** The host never displays its SAS. The user types the 6 digits shown on the client into the host, and the host approves only if they equal its own SAS (constant-time compare). There is no default "Approve" button. After 3 wrong codes, or if a second valid `PairRequest` from a different device (or with a different nonce) arrives while one is pending, the host sends a signed rejection, destroys the invite secret and closes the window; the user must start over with a new code. A byte-identical duplicate request is ignored. Client names are sanitized (control, bidi and zero-width characters stripped, at most 40 characters) before they are shown or stored. A client app may additionally hold a host-signed approval until its own user confirms on the client.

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

To recover from a network change, the client sends a new offer with `ice_restart=true` and the same `session_id`. The host keeps the session (and the last frame stays on the client's screen) for up to 30 s while waiting. If the host app restarted in the meantime, it has no such session and answers the offer as a new one, from a new DTLS certificate. Media would come back on the old connection, but its data channels belonged to the old process and never reopen. So when the answer to a restart carries a different `a=fingerprint` than the connection had, the client closes that connection and sends a fresh offer (`ice_restart=false`) on a new connection with a new `session_id`, more than 1 s after the restart offer (the host's per-peer offer spacing).

## 6. Data channels

Every message is one `ChannelMessage`, at most 256 KiB serialized (the SCTP max-message-size that libwebrtc negotiates; it closes a channel that is handed a bigger message). Senders must check the size first and never send a bigger one: a closed `fh-r` silently ends all input. `Clipboard` text is at most 240 KiB of UTF-8, so a sender refuses longer text (the apps say it's too long) and a receiver drops it.

- **Pointer.** Positions are absolute and normalized to the captured display: `x, y ∈ [0,1]`, origin top-left. `PointerMove` goes on `fh-u` with a `seq` (serial-number arithmetic, RFC 1982). The host drops moves that aren't newer than the last one it applied. Buttons repeat the position, and `click_count` gives double or triple clicks.
- **Scroll.** Deltas are in host points. Positive `dy` scrolls content down. The client applies natural or reversed direction before sending. `phase` carries trackpad gesture phases, and `NONE` means a discrete wheel tick.
- **Keys.** USB HID usage page 0x07. Modifiers are sent as their own key events (`0xE0–0xE7`). Every event also carries the full modifier byte (boot-protocol layout), so the host can resync. `TextInput` types Unicode directly. Use it for soft keyboards, IME and emoji: it doesn't depend on the host's keyboard layout.
- **Ctrl↔⌘.** With `SessionOptions.swap_ctrl_cmd`, the host swaps `0xE0↔0xE3` and `0xE4↔0xE7`, and the matching modifier bits.
- **ReleaseAll.** Send it on focus loss and before ending the session.
- **Host → client.** The host sends `DisplayInfo` (also after resolution changes), `CursorPosition` (when the cursor moves locally) and `HostStatus`: once when the channels open, then whenever it changes. `screen_locked` is set while the host shows its lock screen (screen sessions only); a client may then offer to type the password, as one `TextInput` per character followed by the Return key (HID 0x28). The password is typed like any other input and is never stored.
- **HostFeatures** (host → client, once the channels open, again when a setting changes): `files` (accepts file transfer on `fh-f`), `display_select` (accepts `SelectDisplay`) and `resolution` (accepts `SetResolution`). A host that predates a field leaves it false; clients hide that feature.

### Displays

The host sends `DisplayList{displays, current_display_id}` when the channels open and whenever a display is plugged in, unplugged or resized. Each `DisplayInfo` has `is_main` for the display with the menu bar; mirrored displays are left out. `SelectDisplay{display_id}` (client → host) moves capture to that display: the host answers with `DisplayInfo` and a new `DisplayList` once the stream runs there, and ignores unknown ids. From then on pointer coordinates are normalized to the new display. If the chosen display disappears, the host falls back to the main display.

**Resolution.** By default the host's display keeps the owner's resolution, and a client sends nothing. When the host allows changes (`HostFeatures.resolution`, the Mac setting "Allow devices to change the resolution", on by default), `DisplayList.modes` lists the captured display's resolutions as `DisplayMode{width_pt, height_pt, hidpi}`, largest first, one per point size (HiDPI preferred), none narrower than 800 pt. `SetResolution{mode}` (client → host, full-control sessions only) runs the display at one of those modes. The host ignores a mode it didn't list. It answers with a `DisplayList` whose `resolution_changed` is true, then `DisplayInfo` and another `DisplayList` once capture runs at the new size. A zero-size mode puts the owner's resolution back. The host also puts it back when the session ends, when it switches displays, and when the owner turns the setting off; macOS undoes it if the host app quits or crashes. Clients pick modes from the list: the reference clients offer "the Mac's own" (default), "fit this screen or window" (the mode closest in shape to the client's view, matched in landscape, then closest in width but at least 1024 pt), or a listed mode, and remember the choice per host.

### Files

File transfer uses a third channel, `fh-f` (reliable, ordered), so bulk data never waits in front of input on `fh-r`. Clients create it with the other two; a host that doesn't know it closes it. Only `FileOffer`, `FileChunk`, `FileEnd`, `FileCancel` and `FileRequest` may travel on it, and they travel nowhere else.

- **Sending** (either direction): `FileOffer{id, name, size, mime_type, purpose, index, count}`, then `FileChunk{id, offset, data}` in order (at most 64 KiB each, `offset` = bytes so far), then `FileEnd{id, sha256}`. Clients use odd ids, hosts even ones. Senders stop reading while the channel has more than 1 MiB queued and resume below 256 KiB.
- **Receiving:** the receiver strips the name to its last path component (no control or bidi characters, no leading dots), saves to a hidden `.part` file next to the destination and keeps it only if size and SHA-256 match. It then echoes the `FileEnd` back as the confirmation. `FileCancel{id, reason}` from the receiver refuses or aborts a file (turned off, too big, no space, damaged); from the sender it stops sending. Partial files are deleted when a transfer fails or the session ends.
- **Purpose:** `SAVE` files go to the Mac's Downloads folder, or to the app's Documents on iPhone/iPad (Files › On My iPhone › Farhand). `CLIPBOARD` data (an image, at most 64 MiB) is put on the receiver's clipboard instead.
- **`FileRequest`** (client → host): "send me what is copied on the Mac". Copied files come back as `SAVE` offers, a copied image as a `CLIPBOARD` offer, copied text as `Clipboard` on `fh-r`, and nothing copied as `FileCancel{id: 0, reason}`.
- **Shared clipboard** (host → client): with `SessionOptions.clipboard_sync`, a host that allows it (`HostFeatures.clipboard_sync`) sends `Clipboard` on `fh-r` within about a second of text being copied on it, in a live screen session that isn't paused. It sends only new copies, never what was already copied when the session started, never text it put there itself (a client's `Clipboard`), and never pasteboard items marked `org.nspasteboard.ConcealedType`, `TransientType` or `AutoGeneratedType` (password managers). The client puts the text on its own clipboard (iOS: local only, not Universal Clipboard).
- Hosts ignore file messages in terminal-only and paused sessions (as they ignore `Clipboard`). The Mac marks received files as downloaded (quarantine), so Gatekeeper checks them before they first open.
- Hosts accept files of up to 16 GiB, at most 8 at once. A host with file transfer turned off sends `HostFeatures.files = false` and refuses offers and requests with `FileCancel`.

### Terminal

A paired client can open a shell on the host, like SSH but over the session's authenticated data channel. All terminal messages go on `fh-r` (reliable, ordered); bytes are opaque and passed through unchanged.

- **Terminal-only sessions.** With `SessionOptions.terminal_only`, the host starts no screen capture and adds no video track (the client's `recvonly` video m-line is answered inactive), so it needs no Screen Recording permission. `SessionAnswer.display` is then unset. The host ignores pointer, scroll, key, text and clipboard input in such a session. Pausing, revoking, ending and the host's emergency hotkey stop it like any other session.
- **`TerminalOpen{cols, rows, term}`** (client → host). The host starts the user's login shell in their home directory on a new pseudo-terminal of `cols × rows` cells (each clamped to `1…1000`; `0` means 80×24), with `TERM=term` (empty, or anything outside `[A-Za-z0-9._+-]{1,64}`, means `xterm-256color`), `COLORTERM=truecolor` and a UTF-8 locale. One terminal per session: a second `TerminalOpen` ends the first. A host that has terminal access turned off answers `TerminalExit{status: -1, reason}` instead.
- **`TerminalInput{data}`** (client → host). Bytes written to the PTY as typed (Return is `CR`, Ctrl-C is `0x03`). Clients send at most 16 KiB per message; the host drops a message over 256 KiB.
- **`TerminalResize{cols, rows}`** (client → host). New size in cells, clamped like `TerminalOpen`; the shell gets `SIGWINCH`.
- **`TerminalOutput{data}`** (host → client). PTY output in order, coalesced into chunks of at most 16 KiB (about 8 ms of output). While the channel's send buffer is above 1 MiB the host stops reading the PTY, so a fast producer is slowed down instead of being buffered without bound.
- **`TerminalExit{status, reason}`** (host → client). The shell ended: `status` is its exit status, `128 + n` if signal `n` killed it, `-1` if it never started. `reason` is empty for a normal exit, otherwise a short sentence for the user. When the session itself ends the host hangs up the terminal (`SIGHUP` to the shell's session, `SIGKILL` shortly after) and sends no `TerminalExit`.

Vectors: the `terminal_*` cases in `channel-messages.json` and `offer_terminal_only` in `peer-messages.json`.

`hid-usages.json` maps every usage Farhand supports to a macOS `kVK_*` code (what the host injects) and a PC set-1 scan code (for a Windows client).

## 7. Video

The video is one track, H.265 (HEVC, Main profile, RFC 7798 packetization) when both ends have hardware HEVC, otherwise H.264 (profile constrained-baseline or high, `packetization-mode=1`). Apple clients put H.265 first in their offer. A host answering an offer that has H.265 leaves out RTX, RED and ULPFEC (libwebrtc's H.265 receive path stalls on RTX padding; NACK retransmits on the video stream itself); H.264 sessions negotiate them as before. It has no B-frames, and the host sends a keyframe on PLI/FIR or `KeyframeRequest`. When the screen stops changing, the Mac host re-encodes the still picture at a lower quantizer over two frames so small text ends up sharp. The host sizes the stream from `VideoQuality`: `HIGH` is native resolution at up to 60 fps, `BALANCED` is at most 1920 px wide, and `LOW` is at most 1280 px wide at 30 fps. Audio is not part of v1.

## 8. Versioning

The service path, the signature domains and the proto package all say `v1`. Unknown fields must be ignored (proto3 default). A breaking change gets a new `v2` package and new domains.
