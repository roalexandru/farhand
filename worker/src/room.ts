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
import { setOnline, touchDevice } from "./db";

export const HEARTBEAT_TIMEOUT_MS = 60_000;
export const SWEEP_INTERVAL_MS = 30_000;
export const MAX_PAIRING_TTL_S = 600;
export const MAX_FRAME_BYTES = 64 * 1024;

interface Attachment {
  deviceId: string;
  role: Role;
  name: string;
  platform: Platform;
  connectedAt: number;
  lastActivity: number;
  /** Set once the socket has been handled as gone, so the sweep never re-processes it. */
  gone?: boolean;
}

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
        const { deviceId, reason } = (await req.json()) as { deviceId: string; reason: KickReason };
        const n = this.kick(deviceId, reason);
        return Response.json({ kicked: n });
      }
      case "/state":
        return Response.json(await this.state());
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

    const now = Date.now();
    if (role === Role.PAIRING_GUEST && (await this.pairingUntil()) <= now) {
      return new Response(JSON.stringify({ error: "not_paired" }), { status: 403 });
    }
    if (hostId) await this.ctx.storage.put("hostId", hostId);

    // A device reconnecting replaces its previous socket.
    for (const old of this.ctx.getWebSockets(deviceId)) {
      this.sendFrame(old, { case: "kick", value: { reason: KickReason.REPLACED } });
      try { old.close(4001, "replaced"); } catch { /* already closed */ }
    }

    const pair = new WebSocketPair();
    const [clientEnd, serverEnd] = [pair[0], pair[1]];
    const att: Attachment = { deviceId, role, name, platform, connectedAt: now, lastActivity: now };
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
    att.lastActivity = Date.now();
    ws.serializeAttachment(att);
    if (typeof message === "string") return; // "ping" is auto-answered; other text ignored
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
        const target = this.ctx.getWebSockets(to)[0];
        if (!target) return this.error(ws, 404, "peer offline");
        const targetAtt = this.att(target);
        // Clients may only reach the host; the host may only reach paired clients.
        const allowed =
          (att.role === Role.CLIENT && targetAtt.role === Role.HOST) ||
          (att.role === Role.HOST && targetAtt.role === Role.CLIENT);
        if (!allowed) return this.error(ws, 403, "relay target not allowed");
        this.sendFrame(target, { case: "relay", value: { toDeviceId: to, fromDeviceId: att.deviceId, payload: frame.kind.value.payload } });
        return;
      }
      case "pairing": {
        const v = frame.kind.value;
        // Paired clients may re-pair too (e.g. after reinstalling the app).
        if (att.role === Role.PAIRING_GUEST || att.role === Role.CLIENT) {
          const host = this.socketsFor(Role.HOST)[0];
          if (!host) return this.error(ws, 404, "host offline");
          this.sendFrame(host, { case: "pairing", value: { toDeviceId: this.att(host).deviceId, fromDeviceId: att.deviceId, message: v.message } });
        } else if (att.role === Role.HOST) {
          const target = this.ctx.getWebSockets(v.toDeviceId)[0];
          if (!target) return this.error(ws, 404, "guest offline");
          const r = this.att(target).role;
          if (r !== Role.PAIRING_GUEST && r !== Role.CLIENT) return this.error(ws, 403, "not a guest");
          this.sendFrame(target, { case: "pairing", value: { toDeviceId: v.toDeviceId, fromDeviceId: att.deviceId, message: v.message } });
        } else {
          return this.error(ws, 403, "pairing not allowed");
        }
        return;
      }
      case "pairingWindow": {
        if (att.role !== Role.HOST) return this.error(ws, 403, "host only");
        const ttl = Math.min(frame.kind.value.ttlSeconds, MAX_PAIRING_TTL_S);
        if (ttl > 0) {
          await this.ctx.storage.put("pairingUntil", Date.now() + ttl * 1000);
          await this.ensureAlarm();
        } else {
          await this.ctx.storage.put("pairingUntil", 0);
          for (const g of this.socketsFor(Role.PAIRING_GUEST)) this.closeWith(g, KickReason.PAIRING_CLOSED);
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
    att.gone = true;
    try { ws.serializeAttachment(att); } catch { /* closed sockets may refuse */ }
    // Another live socket for the same device (replacement) means it's still present.
    const stillHere = this.ctx.getWebSockets(att.deviceId).some((s) => s !== ws && s.readyState === WebSocket.OPEN);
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
      await this.ctx.storage.put("pairingUntil", 0);
      for (const g of this.socketsFor(Role.PAIRING_GUEST)) this.closeWith(g, KickReason.PAIRING_CLOSED);
    }
    if (this.ctx.getWebSockets().some((ws) => !this.att(ws).gone)) await this.ctx.storage.setAlarm(now + SWEEP_INTERVAL_MS);
  }

  private async ensureAlarm() {
    if ((await this.ctx.storage.getAlarm()) === null) await this.ctx.storage.setAlarm(Date.now() + SWEEP_INTERVAL_MS);
  }

  // ---------------- helpers ----------------
  private kick(deviceId: string, reason: KickReason): number {
    const sockets = this.ctx.getWebSockets(deviceId);
    for (const ws of sockets) this.closeWith(ws, reason);
    return sockets.length;
  }

  private closeWith(ws: WebSocket, reason: KickReason) {
    this.sendFrame(ws, { case: "kick", value: { reason } });
    try { ws.close(4003, `kick:${reason}`); } catch { /* ignore */ }
    const att = this.att(ws);
    this.broadcastPresence(att, false, ws);
  }

  private att(ws: WebSocket): Attachment {
    return ws.deserializeAttachment() as Attachment;
  }

  private socketsFor(role: Role): WebSocket[] {
    return this.ctx.getWebSockets(`role:${role}`).filter((ws) => ws.readyState === WebSocket.OPEN);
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
