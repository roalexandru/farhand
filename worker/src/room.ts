// HostRoom: one Durable Object per host Mac. Holds the WebSockets of the host,
// its paired clients and (while a pairing window is open) pairing guests.
// Relays signaling frames, tracks presence, and enforces who may talk to whom.
// Uses the WebSocket Hibernation API so idle rooms cost nothing.
import { DurableObject } from "cloudflare:workers";
import { create, fromBinary, toBinary, type MessageInitShape } from "@bufbuild/protobuf";
import type { Env } from "./env";
import {
  KickReason, Role, SignalingFrameSchema, type SignalingFrame,
} from "./gen/farhand/v1/signaling_pb";
import { Platform } from "./gen/farhand/v1/common_pb";
import { EndReason, PeerMessageBodySchema, SignedPeerMessageSchema } from "./gen/farhand/v1/peer_pb";
import { PairResultBodySchema } from "./gen/farhand/v1/pairing_pb";
import { setOnline, touchDevice } from "./db";
import { bumpCounters, counter, platformName, serverEvent, type GeoMeta, type ProductCtx } from "./analytics";
import { securityLog } from "./security";
import { DEVICE_ID_RE } from "./crypto";

export const HEARTBEAT_TIMEOUT_MS = 60_000;
export const SWEEP_INTERVAL_MS = 30_000;
export const MAX_PAIRING_TTL_S = 600;
export const MAX_FRAME_BYTES = 64 * 1024;
// Abuse limits (security review F-09).
/** Concurrent pairing guests per room. A real pairing needs one. */
export const MAX_GUESTS = 4;
/** Concurrent sockets per room: host + paired clients + guests. */
export const MAX_SOCKETS = 32;
/** Per-socket token bucket for binary frames: burst size and refill per second. ICE trickle is the burst case. */
export const FRAME_BURST = 100;
export const FRAME_REFILL_PER_S = 20;
/** Frames dropped for rate before the socket is closed. */
export const MAX_RATE_VIOLATIONS = 50;
/**
 * One recorded violation is forgiven per this many ms, so a long-lived socket that
 * bursts now and then (ICE trickle) is never closed for drops spread over days,
 * while a flood (hundreds of drops a minute) still crosses the limit within seconds.
 */
export const VIOLATION_DECAY_MS = 6_000;
/**
 * Pairing frames one guest *device* may send per pairing window, across reconnects;
 * the real exchange takes two or three.
 */
export const MAX_GUEST_PAIRING_FRAMES = 8;
/** Guest joins one device may make per pairing window (reconnects included). */
export const MAX_GUEST_JOINS = 6;
export const CLOSE_RATE_LIMITED = 4008;
/** Close code for a text frame other than "ping" (RFC 6455 1003: unsupported data). */
export const CLOSE_UNSUPPORTED_DATA = 1003;
/** Join header carrying the pairing-window token (hex), protocol README §3/§4. */
export const WINDOW_HEADER = "X-Farhand-Window";
/**
 * Shortest pairing-window token a host may open a window with. Every released host sends
 * 16 bytes (PairingInvite.windowToken: SHA-256 of the invite secret, truncated); a
 * shorter one would be guessable.
 */
export const MIN_WINDOW_TOKEN_BYTES = 16;
/**
 * Session telemetry caps (security review W2). A paired client chooses the session ids
 * it sends, and each new one used to cost a stored mark and two D1 writes. Marks per
 * room: a host runs one screen session and a few terminals at a time. Counted offers
 * per device: a token bucket, a short burst (ending a session and starting the next)
 * then one every few seconds, kept across reconnects like the frame bucket. Past
 * either, the frame is still relayed, only not counted.
 */
export const MAX_SESSION_MARKS = 8;
export const OFFER_COUNT_BURST = 3;
export const OFFER_COUNT_INTERVAL_MS = 5_000;
/** At the cap, the oldest mark makes room once it is this old (its end message never came). */
export const SESSION_MARK_EVICT_MS = 2 * 3600 * 1000;

/** The answer to a guest that may not join: no pairing, and no open window it holds the invite to. */
export function notPaired(): Response {
  return new Response(JSON.stringify({ error: "not_paired" }), { status: 403 });
}

interface Attachment {
  deviceId: string;
  role: Role;
  name: string;
  platform: Platform;
  connectedAt: number;
  lastActivity: number;
  /** Set once the socket has been handled as gone, so the sweep never re-processes it. */
  gone?: boolean;
  /** Frame token bucket (absent on attachments from before the limit existed). */
  tokens?: number;
  refilledAt?: number;
  violations?: number;
  /** When `violations` last decayed (ms). */
  violationsAt?: number;
  /** Telemetry context from the Worker (absent on older attachments or without TELEMETRY_SALT). */
  tele?: ProductCtx | null;
  geo?: GeoMeta;
  /** Client IP, kept only for the security log (pairing failures). */
  ip?: string;
  /** Bucket for counted session offers: tokens left and when they were last refilled (ms). */
  offerTokens?: number;
  offerAt?: number;
}

/** Who a telemetry record is about. */
interface Subject { deviceId: string; tele?: ProductCtx | null; geo?: GeoMeta; ip?: string }

/** An in-progress session, stored under `sess:<session_id>` from the first offer until its end. */
interface SessionMark { start: number; kind: string }
const SESSION_PREFIX = "sess:";
const SESSION_MAX_AGE_MS = 24 * 3600 * 1000;

/**
 * Rate state that outlives a socket. Kept in DO storage under `rate:<deviceId>` so a
 * reconnect doesn't hand out a fresh burst or clear the violation count (F-09).
 */
interface RateState {
  tokens: number;
  refilledAt: number;
  violations: number;
  violationsAt: number;
  offerTokens?: number;
  offerAt?: number;
}

/** Storage-key prefix for per-device, per-window guest counters (cleared when a window opens or closes). */
const WINDOW_PREFIX = "pw:";

type FrameInit = NonNullable<MessageInitShape<typeof SignalingFrameSchema>["kind"]>;

const ROLE_BY_NAME: Record<string, Role> = { host: Role.HOST, client: Role.CLIENT, guest: Role.PAIRING_GUEST };

export class HostRoom extends DurableObject<Env> {
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    // Keepalive answered by the runtime without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  // ---------------- HTTP entry (called only by the Worker) ----------------
  override async fetch(req: Request): Promise<Response> {
    const url = new URL(req.url);
    switch (url.pathname) {
      case "/ws":
        return this.accept(req);
      case "/kick": {
        const { deviceId, reason, forget } = (await req.json()) as { deviceId: string; reason: KickReason; forget?: boolean };
        const n = await this.kick(deviceId, reason);
        // The device was deleted (DELETE /device): nothing named after it stays here.
        if (forget) await this.ctx.storage.delete([`rate:${deviceId}`, `${WINDOW_PREFIX}j:${deviceId}`, `${WINDOW_PREFIX}p:${deviceId}`]);
        return Response.json({ kicked: n });
      }
      case "/purge": {
        // The host this room belongs to was deleted: everyone is dropped the way a
        // revoke drops a client, and the room keeps nothing (window, marks, rate state).
        const sockets = this.ctx.getWebSockets();
        for (const ws of sockets) await this.closeWith(ws, KickReason.REVOKED);
        await this.ctx.storage.deleteAlarm();
        await this.ctx.storage.deleteAll();
        return Response.json({ kicked: sockets.length });
      }
      case "/state":
        return Response.json(await this.state());
      case "/window":
        return Response.json({ openedAt: (await this.ctx.storage.get<number>("windowOpenedAt")) ?? 0 });
      case "/took-part": {
        // Did this device send a pairing message during the current window?
        const { deviceId } = (await req.json()) as { deviceId: string };
        const open = (await this.pairingUntil()) > Date.now();
        const tookPart = open && (await this.ctx.storage.get<number>(`${WINDOW_PREFIX}p:${deviceId}`)) === 1;
        return Response.json({ tookPart });
      }
      default:
        return new Response("not found", { status: 404 });
    }
  }

  private async state() {
    const now = Date.now();
    return {
      hostOnline: this.socketsFor(Role.HOST).length > 0,
      pairingOpen: (await this.pairingUntil()) > now,
      peers: this.ctx.getWebSockets().map((ws) => this.att(ws)).map((a) => ({ deviceId: a.deviceId, role: a.role })),
    };
  }

  private async pairingUntil(): Promise<number> {
    return (await this.ctx.storage.get<number>("pairingUntil")) ?? 0;
  }

  private async accept(req: Request): Promise<Response> {
    if (req.headers.get("Upgrade")?.toLowerCase() !== "websocket") return new Response("expected websocket", { status: 426 });
    const deviceId = req.headers.get("X-Farhand-Device") ?? "";
    const hostId = req.headers.get("X-Farhand-Host") ?? "";
    let role = ROLE_BY_NAME[req.headers.get("X-Farhand-Role") ?? ""] ?? Role.UNSPECIFIED;
    const name = req.headers.get("X-Farhand-Name") ?? "";
    const platform = Number(req.headers.get("X-Farhand-Platform") ?? "0") as Platform;
    if (!deviceId || role === Role.UNSPECIFIED) return new Response("forbidden", { status: 403 });
    const subject: Subject = { deviceId, tele: parseHeaderJson<ProductCtx>(req, "X-Farhand-Tele"), geo: parseHeaderJson<GeoMeta>(req, "X-Farhand-Geo") ?? undefined, ip: req.headers.get("X-Farhand-Ip") ?? "" };

    const now = Date.now();
    if (role === Role.PAIRING_GUEST) {
      // A closed window and a wrong or missing window token get the same answer, so a
      // device without the invite can neither join nor tell whether a window is open (F-24).
      // The same work too: both keys are read and compared either way, and a wrong token
      // is recorded after the answer has gone, so the timing doesn't tell them apart.
      const w = await this.ctx.storage.get<number | string>(["pairingUntil", "windowToken"]);
      const open = ((w.get("pairingUntil") as number | undefined) ?? 0) > now;
      const expected = (w.get("windowToken") as string | undefined) ?? "";
      // A window always has a token (the host refuses to open one without); an empty one
      // admits nobody rather than everybody.
      const matches = timingSafeEqualHex(req.headers.get(WINDOW_HEADER) ?? "", expected) && !!expected;
      if (!open || !matches) {
        if (open) this.ctx.waitUntil(this.pairFailed(subject, "bad_window"));
        return notPaired();
      }
      // Per device and window, so reconnecting doesn't reset the allowance (F-09).
      const joins = ((await this.ctx.storage.get<number>(`${WINDOW_PREFIX}j:${deviceId}`)) ?? 0) + 1;
      if (joins > MAX_GUEST_JOINS) {
        await this.pairFailed(subject, "rate_limited");
        return new Response(JSON.stringify({ error: "rate_limited" }), { status: 429 });
      }
      await this.ctx.storage.put(`${WINDOW_PREFIX}j:${deviceId}`, joins);
    }
    // Caps count live sockets of other devices: a reconnect replaces its own socket below.
    const others = this.ctx.getWebSockets().filter((ws) => ws.readyState === WebSocket.OPEN && !this.att(ws).gone && this.att(ws).deviceId !== deviceId);
    if (role === Role.PAIRING_GUEST && others.filter((ws) => this.att(ws).role === Role.PAIRING_GUEST).length >= MAX_GUESTS) {
      return new Response(JSON.stringify({ error: "room_full" }), { status: 429 });
    }
    // The host itself is never locked out of its own room.
    if (role !== Role.HOST && others.length >= MAX_SOCKETS) {
      return new Response(JSON.stringify({ error: "room_full" }), { status: 429 });
    }
    if (hostId) await this.ctx.storage.put("hostId", hostId);

    // A device reconnecting replaces its previous socket, and inherits its rate state.
    let rate = (await this.ctx.storage.get<RateState>(`rate:${deviceId}`)) ?? null;
    for (const old of this.ctx.getWebSockets(deviceId)) {
      const oldAtt = this.att(old);
      rate = worstRate(rate, rateOf(oldAtt));
      this.sendFrame(old, { case: "kick", value: { reason: KickReason.REPLACED } });
      try { old.close(4001, "replaced"); } catch { /* already closed */ }
      // Its close can take a while to complete; nothing it still sends is handled.
      this.markGone(old, oldAtt);
    }

    const pair = new WebSocketPair();
    const [clientEnd, serverEnd] = [pair[0], pair[1]];
    const att: Attachment = {
      deviceId, role, name, platform, connectedAt: now, lastActivity: now,
      tokens: rate?.tokens ?? FRAME_BURST, refilledAt: rate?.refilledAt ?? now,
      violations: rate?.violations ?? 0, violationsAt: rate?.violationsAt ?? now,
      tele: subject.tele, geo: subject.geo, ip: subject.ip, offerTokens: rate?.offerTokens, offerAt: rate?.offerAt,
    };
    this.ctx.acceptWebSocket(serverEnd, [deviceId, `role:${role}`]);
    serverEnd.serializeAttachment(att);

    const peers = this.ctx
      .getWebSockets()
      .filter((ws) => ws !== serverEnd)
      .map((ws) => this.att(ws))
      .filter((a) => this.visibleTo(role, a))
      .map((a) => ({ deviceId: a.deviceId, role: a.role, name: a.name, platform: a.platform }));
    this.sendFrame(serverEnd, {
      case: "welcome",
      value: {
        role,
        deviceId,
        hostDeviceId: (await this.ctx.storage.get<string>("hostId")) ?? hostId,
        hostOnline: role === Role.HOST || this.socketsFor(Role.HOST).length > 0,
        peers,
        serverTimeMs: BigInt(now),
      },
    });
    this.broadcastPresence(att, true, serverEnd);
    if (role === Role.HOST) await setOnline(this.env.DB, deviceId, true, now);
    else await touchDevice(this.env.DB, deviceId, now);
    await this.ensureAlarm();

    const headers = new Headers();
    const proto = req.headers.get("Sec-WebSocket-Protocol");
    if (proto?.split(",").map((s) => s.trim()).includes("farhand.v1")) headers.set("Sec-WebSocket-Protocol", "farhand.v1");
    return new Response(null, { status: 101, webSocket: clientEnd, headers });
  }

  // ---------------- WebSocket events ----------------
  override async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const att = this.att(ws);
    // Kicked, revoked, replaced or closed for flooding: we closed it, but the peer can
    // keep sending until its side of the close arrives. None of that is handled.
    if (att.gone) return;
    const now = Date.now();
    att.lastActivity = now;
    if (typeof message === "string") {
      // "ping" is normally answered by the runtime without waking us. Any other text
      // frame is not part of the protocol: close instead of letting it wake the object
      // for free (F-09).
      if (message === "ping") { ws.serializeAttachment(att); return; }
      return this.closeUnsupported(ws);
    }
    if (!this.takeToken(att, now)) {
      decayViolations(att, now);
      att.violations = (att.violations ?? 0) + 1;
      ws.serializeAttachment(att);
      if (att.violations > MAX_RATE_VIOLATIONS) return this.closeRateLimited(ws);
      return this.error(ws, 429, "rate limited");
    }
    ws.serializeAttachment(att);
    if (message.byteLength > MAX_FRAME_BYTES) return this.error(ws, 413, "frame too large");

    let frame: SignalingFrame;
    try {
      frame = fromBinary(SignalingFrameSchema, new Uint8Array(message));
    } catch {
      return this.error(ws, 400, "malformed frame");
    }

    switch (frame.kind.case) {
      case "relay": {
        if (att.role !== Role.HOST && att.role !== Role.CLIENT) return this.error(ws, 403, "relay not allowed");
        const to = frame.kind.value.toDeviceId;
        const target = this.liveSocket(to);
        if (!target) return this.error(ws, 404, "peer offline");
        const targetAtt = this.att(target);
        // Clients may only reach the host; the host may only reach paired clients.
        const allowed =
          (att.role === Role.CLIENT && targetAtt.role === Role.HOST) ||
          (att.role === Role.HOST && targetAtt.role === Role.CLIENT);
        if (!allowed) return this.error(ws, 403, "relay target not allowed");
        this.sendFrame(target, { case: "relay", value: { toDeviceId: to, fromDeviceId: att.deviceId, payload: frame.kind.value.payload } });
        await this.observeRelay(ws, att, targetAtt, frame.kind.value.payload);
        return;
      }
      case "pairing": {
        const v = frame.kind.value;
        // Paired clients may re-pair too (e.g. after reinstalling the app).
        if (att.role === Role.PAIRING_GUEST || att.role === Role.CLIENT) {
          if (att.role === Role.PAIRING_GUEST) {
            // Re-checked per frame: a guest outlives its window only until the next sweep (F-24).
            if ((await this.pairingUntil()) <= now) return this.closeWith(ws, KickReason.PAIRING_CLOSED);
            // Every pairing frame reaches the host; a guest device only needs a handful
            // per window, however often it reconnects (F-09).
            const key = `${WINDOW_PREFIX}f:${att.deviceId}`;
            const sent = ((await this.ctx.storage.get<number>(key)) ?? 0) + 1;
            await this.ctx.storage.put(key, sent);
            if (sent > MAX_GUEST_PAIRING_FRAMES) {
              await this.pairFailed(att, "rate_limited");
              return this.closeRateLimited(ws);
            }
          }
          const host = this.socketsFor(Role.HOST)[0];
          if (!host) return this.error(ws, 404, "host offline");
          // Evidence that this device took part in the open window: POST /pairings needs it,
          // so a host can't create a pairing to a device on its own. Cleared with the window.
          if ((await this.pairingUntil()) > now) await this.ctx.storage.put(`${WINDOW_PREFIX}p:${att.deviceId}`, 1);
          this.sendFrame(host, { case: "pairing", value: { toDeviceId: this.att(host).deviceId, fromDeviceId: att.deviceId, message: v.message } });
        } else if (att.role === Role.HOST) {
          const target = this.liveSocket(v.toDeviceId);
          if (!target) return this.error(ws, 404, "guest offline");
          const r = this.att(target).role;
          if (r !== Role.PAIRING_GUEST && r !== Role.CLIENT) return this.error(ws, 403, "not a guest");
          this.sendFrame(target, { case: "pairing", value: { toDeviceId: v.toDeviceId, fromDeviceId: att.deviceId, message: v.message } });
          // A rejected pairing (wrong 6-digit code, or the user declined) is a pairing failure.
          // It is the host's verdict, so it is logged against the guest but never counts
          // toward blocking the guest's address (security.ts HOSTILE_OUTCOMES).
          if (v.message?.kind.case === "result") {
            let approved = true;
            try { approved = fromBinary(PairResultBodySchema, v.message.kind.value.body).approved; } catch { /* unreadable: not ours to judge */ }
            if (!approved) await this.pairFailed(this.att(target), "rejected");
          }
        } else {
          return this.error(ws, 403, "pairing not allowed");
        }
        return;
      }
      case "pairingWindow": {
        if (att.role !== Role.HOST) return this.error(ws, 403, "host only");
        const ttl = Math.min(frame.kind.value.ttlSeconds, MAX_PAIRING_TTL_S);
        const token = hexOf(frame.kind.value.windowToken);
        if (ttl > 0 && token.length < MIN_WINDOW_TOKEN_BYTES * 2) return this.error(ws, 400, "pairing window needs a token");
        if (ttl > 0) {
          const previous = (await this.ctx.storage.get<string>("windowToken")) ?? "";
          const wasOpen = (await this.pairingUntil()) > now;
          // A new invite (new token) starts fresh guest allowances; a refresh of the same
          // window (host reconnect) keeps them.
          const fresh = !wasOpen || previous !== token;
          if (fresh) await this.clearWindowCounters();
          await this.ctx.storage.put({ pairingUntil: Date.now() + ttl * 1000, windowToken: token });
          if (fresh) {
            await this.ctx.storage.put("windowOpenedAt", now);
            if (!att.tele?.test) await bumpCounters(this.env.DB, [counter("pair", "window_opened", 1, now)]);
            serverEvent(this.env, "pair_window_opened", att.tele ?? null, att.geo ?? null, [], [ttl]);
          }
          // Guests admitted under another invite don't hold slots in this one.
          if (previous !== token) for (const g of this.socketsFor(Role.PAIRING_GUEST)) await this.closeWith(g, KickReason.PAIRING_CLOSED);
          await this.ensureAlarm();
        } else {
          await this.closeWindow();
        }
        return;
      }
      default:
        return this.error(ws, 400, "unexpected frame");
    }
  }

  override async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    await this.onGone(ws);
    try { ws.close(code === 1005 ? 1000 : code, reason); } catch { /* already closed */ }
  }

  override async webSocketError(ws: WebSocket): Promise<void> {
    await this.onGone(ws);
  }

  private async onGone(ws: WebSocket, lastSeen = Date.now()) {
    const att = this.att(ws);
    // A socket whose peer vanished can sit half-closed in getWebSockets() for a long
    // time. Handle it once; re-handling would keep stamping last_seen with "now".
    if (att.gone) return;
    this.markGone(ws, att);
    await this.saveRate(att);
    // Another live socket for the same device (replacement) means it's still present.
    const stillHere = this.ctx.getWebSockets(att.deviceId).some((s) => s !== ws && s.readyState === WebSocket.OPEN && !this.att(s).gone);
    if (stillHere) return;
    this.broadcastPresence(att, false, ws);
    if (att.role === Role.HOST) await setOnline(this.env.DB, att.deviceId, false, lastSeen);
  }

  // ---------------- heartbeat sweep ----------------
  override async alarm(): Promise<void> {
    const now = Date.now();
    for (const ws of this.ctx.getWebSockets()) {
      const att = this.att(ws);
      if (att.gone) continue;
      const pinged = this.ctx.getWebSocketAutoResponseTimestamp(ws)?.getTime() ?? 0;
      const last = Math.max(att.lastActivity, pinged);
      if (now - last > HEARTBEAT_TIMEOUT_MS) {
        try { ws.close(4000, "heartbeat timeout"); } catch { /* ignore */ }
        await this.onGone(ws, last);   // last seen is the last sign of life, not now
      }
    }
    const until = await this.pairingUntil();
    if (until && until <= now) {
      // Guests still waiting when the window times out never finished pairing.
      for (const g of this.socketsFor(Role.PAIRING_GUEST)) await this.pairFailed(this.att(g), "expired");
      await this.closeWindow();
    }
    await this.dropStaleSessions(now);
    if (this.ctx.getWebSockets().some((ws) => !this.att(ws).gone)) await this.ctx.storage.setAlarm(now + SWEEP_INTERVAL_MS);
  }

  private markGone(ws: WebSocket, att: Attachment) {
    att.gone = true;
    try { ws.serializeAttachment(att); } catch { /* closed sockets may refuse */ }
  }

  private async ensureAlarm() {
    if ((await this.ctx.storage.getAlarm()) === null) await this.ctx.storage.setAlarm(Date.now() + SWEEP_INTERVAL_MS);
  }

  // ---------------- telemetry ----------------
  /**
   * Session analytics from relayed peer messages. The payload is signed end to end, so
   * the room can read but not change it; parsing failures are ignored. A client's first
   * offer of a session id (not an ICE restart) is a session start; the first end message
   * for it is the end.
   */
  private async observeRelay(ws: WebSocket, from: Attachment, to: Attachment, payload: Uint8Array) {
    let body;
    try {
      body = fromBinary(PeerMessageBodySchema, fromBinary(SignedPeerMessageSchema, payload).body);
    } catch {
      return; // not a peer message we can read; relayed as-is
    }
    try {
      const sid = body.sessionId.slice(0, 64);
      if (!sid) return;
      const key = SESSION_PREFIX + sid;
      const now = Date.now();
      const k = body.kind;
      if (from.tele?.test) return; // test runs aren't sessions
      if (k.case === "offer" && !k.value.iceRestart && from.role === Role.CLIENT) {
        const tokens = Math.min(OFFER_COUNT_BURST, (from.offerTokens ?? OFFER_COUNT_BURST) + (now - (from.offerAt ?? now)) / OFFER_COUNT_INTERVAL_MS);
        if (tokens < 1) return;
        if (await this.ctx.storage.get(key)) return;
        if (!(await this.roomForMark(now))) return;
        from.offerTokens = tokens - 1;
        from.offerAt = now;
        ws.serializeAttachment(from);
        const kind = k.value.options?.terminalOnly ? "terminal" : "screen";
        await this.ctx.storage.put(key, { start: now, kind } satisfies SessionMark);
        const platform = from.tele?.platform ?? platformName(from.platform);
        const incs = [counter("srv_session", `${kind}|${platform}`, 1, now)];
        const first = await this.env.DB.prepare(`UPDATE devices SET first_session_at = ?2 WHERE id = ?1 AND first_session_at IS NULL`)
          .bind(from.deviceId, now).run();
        if ((first.meta.changes ?? 0) > 0) incs.push(counter("first_session", platform, 1, now));
        await bumpCounters(this.env.DB, incs);
        serverEvent(this.env, "session_start", from.tele ?? null, from.geo ?? null,
          ["client", platformName(to.platform), kind, k.value.options?.forceRelay ? "1" : "0"]);
      } else if (k.case === "end") {
        const mark = await this.ctx.storage.get<SessionMark>(key);
        if (!mark) return;
        await this.ctx.storage.delete(key);
        const duration = Math.max(0, Math.round((now - mark.start) / 1000));
        const reason = (EndReason[k.value.reason] ?? "UNSPECIFIED").toLowerCase();
        await bumpCounters(this.env.DB, [counter("srv_session_end", reason, 1, now), counter("srv_session_s", mark.kind, duration, now)]);
        serverEvent(this.env, "session_end", from.tele ?? null, from.geo ?? null, [reason, from.role === Role.HOST ? "host" : "client"], [duration]);
      }
    } catch (e) {
      console.error("session telemetry failed", e);
    }
  }

  /** Whether a new session mark fits under MAX_SESSION_MARKS, evicting the oldest if it is old enough. */
  private async roomForMark(now: number): Promise<boolean> {
    const marks = [...(await this.ctx.storage.list<SessionMark>({ prefix: SESSION_PREFIX, limit: MAX_SESSION_MARKS + 1 }))];
    if (marks.length < MAX_SESSION_MARKS) return true;
    const [oldestKey, oldest] = marks.reduce((a, b) => ((b[1]?.start ?? 0) < (a[1]?.start ?? 0) ? b : a));
    if (now - (oldest?.start ?? 0) < SESSION_MARK_EVICT_MS) return false;
    await this.ctx.storage.delete(oldestKey);
    return marks.length - 1 < MAX_SESSION_MARKS;
  }

  private async dropStaleSessions(now: number) {
    const marks = await this.ctx.storage.list<SessionMark>({ prefix: SESSION_PREFIX });
    const stale = [...marks].filter(([, m]) => now - (m?.start ?? 0) > SESSION_MAX_AGE_MS).map(([k]) => k);
    if (stale.length) await this.ctx.storage.delete(stale);
  }

  /** Records a failed pairing: security log (with IP), anonymous counter, product event. */
  private async pairFailed(who: Subject, reason: string) {
    const now = Date.now();
    const opened = (await this.ctx.storage.get<number>("windowOpenedAt")) ?? 0;
    const since = opened ? Math.max(0, Math.round((now - opened) / 1000)) : -1;
    const hostId = (await this.ctx.storage.get<string>("hostId")) ?? "";
    await securityLog(this.env, { ip: who.ip ?? "", asn: who.geo?.asn ?? null, country: who.geo?.country ?? "" },
      { event: "pair_failed", deviceId: who.deviceId, outcome: reason, detail: `host=${hostId}` }, now);
    await bumpCounters(this.env.DB, [counter("pair", `failed:${reason}`, 1, now)]);
    serverEvent(this.env, "pair_failed", who.tele ?? null, who.geo ?? null, [reason], [since]);
  }

  // ---------------- helpers ----------------
  /** Refills the socket's frame bucket and takes one token. Mutates `att`; the caller persists it. */
  private takeToken(att: Attachment, now: number): boolean {
    const last = att.refilledAt ?? now;
    const tokens = Math.min(FRAME_BURST, (att.tokens ?? FRAME_BURST) + ((now - last) / 1000) * FRAME_REFILL_PER_S);
    att.refilledAt = now;
    if (tokens < 1) {
      att.tokens = tokens;
      return false;
    }
    att.tokens = tokens - 1;
    return true;
  }

  private async closeRateLimited(ws: WebSocket) {
    this.error(ws, 429, "rate limited");
    try { ws.close(CLOSE_RATE_LIMITED, "rate limited"); } catch { /* ignore */ }
    await this.onGone(ws);
  }

  private async closeUnsupported(ws: WebSocket) {
    try { ws.close(CLOSE_UNSUPPORTED_DATA, "binary frames only"); } catch { /* ignore */ }
    await this.onGone(ws);
  }

  /** Remembers a device's bucket and violations for its next socket. */
  private async saveRate(att: Attachment) {
    const r = rateOf(att);
    if (r) await this.ctx.storage.put(`rate:${att.deviceId}`, r);
  }

  private async closeWindow() {
    await this.ctx.storage.put({ pairingUntil: 0, windowToken: "" });
    await this.clearWindowCounters();
    for (const g of this.socketsFor(Role.PAIRING_GUEST)) await this.closeWith(g, KickReason.PAIRING_CLOSED);
  }

  private async clearWindowCounters() {
    const keys = [...(await this.ctx.storage.list({ prefix: WINDOW_PREFIX })).keys()];
    if (keys.length) await this.ctx.storage.delete(keys);
  }

  private async kick(deviceId: string, reason: KickReason): Promise<number> {
    const sockets = this.ctx.getWebSockets(deviceId);
    for (const ws of sockets) await this.closeWith(ws, reason);
    return sockets.length;
  }

  /**
   * Kicks and closes a socket, and handles it as gone at once (presence, rate state,
   * host offline) instead of when its close completes: from here on its frames are dropped.
   */
  private async closeWith(ws: WebSocket, reason: KickReason) {
    this.sendFrame(ws, { case: "kick", value: { reason } });
    try { ws.close(4003, `kick:${reason}`); } catch { /* ignore */ }
    await this.onGone(ws);
  }

  private att(ws: WebSocket): Attachment {
    return ws.deserializeAttachment() as Attachment;
  }

  /** The device's current socket: see `pickLiveSocket`. */
  private liveSocket(deviceId: string): WebSocket | undefined {
    // Sockets carry two tags, the device ID and "role:<n>". A frame's target is client
    // input: only a device ID may select a socket, never a role tag (F-43).
    if (!DEVICE_ID_RE.test(deviceId)) return undefined;
    return pickLiveSocket(this.ctx.getWebSockets(deviceId), (ws) => this.att(ws));
  }

  private socketsFor(role: Role): WebSocket[] {
    return this.ctx.getWebSockets(`role:${role}`).filter((ws) => ws.readyState === WebSocket.OPEN && !this.att(ws).gone);
  }

  /** Guests and clients see the host; the host sees everyone; guests are invisible to clients. */
  private visibleTo(viewer: Role, peer: Attachment): boolean {
    if (viewer === Role.HOST) return true;
    return peer.role === Role.HOST;
  }

  private broadcastPresence(att: Attachment, online: boolean, except: WebSocket) {
    for (const ws of this.ctx.getWebSockets()) {
      if (ws === except || ws.readyState !== WebSocket.OPEN) continue;
      if (!this.visibleTo(this.att(ws).role, att)) continue;
      this.sendFrame(ws, {
        case: "presence",
        value: { online, peer: { deviceId: att.deviceId, role: att.role, name: att.name, platform: att.platform } },
      });
    }
  }

  private error(ws: WebSocket, code: number, message: string) {
    this.sendFrame(ws, { case: "error", value: { code, message } });
  }

  private sendFrame(ws: WebSocket, kind: FrameInit) {
    try {
      ws.send(toBinary(SignalingFrameSchema, create(SignalingFrameSchema, { kind })));
    } catch {
      /* socket closing */
    }
  }
}

/** The attachment's rate state, if it has one (attachments from before the limit don't). */
/**
 * The socket to deliver to for a device: open, not marked gone, newest first. A socket
 * replaced by a reconnect is closed by us, but if its network vanished (Wi-Fi -> 5G)
 * the close never completes and it lingers in getWebSockets(), possibly first.
 */
export function pickLiveSocket<S extends { readyState: number }>(
  sockets: S[],
  att: (s: S) => { connectedAt: number; gone?: boolean },
): S | undefined {
  return sockets
    .filter((s) => s.readyState === WebSocket.OPEN && !att(s).gone)
    .sort((a, b) => att(b).connectedAt - att(a).connectedAt)[0];
}

function rateOf(a: Attachment): RateState | null {
  if (a.tokens === undefined || a.refilledAt === undefined) return null;
  return { tokens: a.tokens, refilledAt: a.refilledAt, violations: a.violations ?? 0, violationsAt: a.violationsAt ?? a.refilledAt, offerTokens: a.offerTokens, offerAt: a.offerAt };
}

/** The stricter of two rate states: fewer tokens, more violations. */
function worstRate(a: RateState | null, b: RateState | null): RateState | null {
  if (!a) return b;
  if (!b) return a;
  return {
    tokens: Math.min(a.tokens, b.tokens), refilledAt: Math.max(a.refilledAt, b.refilledAt),
    violations: Math.max(a.violations, b.violations), violationsAt: Math.max(a.violationsAt, b.violationsAt),
    offerTokens: Math.min(a.offerTokens ?? OFFER_COUNT_BURST, b.offerTokens ?? OFFER_COUNT_BURST),
    offerAt: Math.max(a.offerAt ?? 0, b.offerAt ?? 0) || undefined,
  };
}

/** Forgives one violation per VIOLATION_DECAY_MS elapsed. Mutates `att`. */
export function decayViolations(att: { violations?: number; violationsAt?: number }, now: number) {
  const since = att.violationsAt ?? now;
  const forgiven = Math.floor((now - since) / VIOLATION_DECAY_MS);
  if (forgiven > 0) {
    att.violations = Math.max(0, (att.violations ?? 0) - forgiven);
    att.violationsAt = since + forgiven * VIOLATION_DECAY_MS;
  } else if (att.violationsAt === undefined) {
    att.violationsAt = now;
  }
  if ((att.violations ?? 0) === 0) att.violationsAt = now;
}

/** A URI-encoded JSON header set by the Worker, or null. */
function parseHeaderJson<T>(req: Request, name: string): T | null {
  const v = req.headers.get(name);
  if (!v) return null;
  try {
    return JSON.parse(decodeURIComponent(v)) as T;
  } catch {
    return null;
  }
}

function hexOf(b: Uint8Array): string {
  return Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
}

/** Constant-time comparison of two lowercase hex strings. */
function timingSafeEqualHex(a: string, b: string): boolean {
  const x = a.toLowerCase();
  if (x.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
