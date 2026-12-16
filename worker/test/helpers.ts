import { exports } from "cloudflare:workers";
import { create, fromBinary, toBinary, type MessageInitShape } from "@bufbuild/protobuf";
import { SignalingFrameSchema, type SignalingFrame } from "../src/gen/farhand/v1/signaling_pb";
import { b64url, deviceIdFor, domainSeparated, utf8 } from "../src/crypto";

const worker = (exports as unknown as { default: { fetch(req: Request): Promise<Response> } }).default;

/** A random client IP, so per-IP rate limits don't couple unrelated tests. */
export function randomIp(): string {
  const b = crypto.getRandomValues(new Uint8Array(3));
  return `10.${b[0]}.${b[1]}.${b[2]}`;
}

export function api(path: string, init: RequestInit = {}, token?: string): Promise<Response> {
  const headers = new Headers(init.headers);
  if (token) headers.set("Authorization", `Bearer ${token}`);
  if (!headers.has("CF-Connecting-IP")) headers.set("CF-Connecting-IP", randomIp());
  if (init.body && !headers.has("Content-Type")) headers.set("Content-Type", "application/json");
  return worker.fetch(new Request(`https://farhand.test/api/v1${path}`, { ...init, headers }));
}

export function raw(url: string, init: RequestInit = {}): Promise<Response> {
  return worker.fetch(new Request(url, init));
}

export interface TestDevice {
  id: string;
  pub: Uint8Array;
  x: Uint8Array;
  keys: CryptoKeyPair;
  name: string;
  platform: string;
  token: string;
  /** Defaults to a real-looking version; "test" marks a test-run device (left out of analytics). */
  appVersion?: string;
}

export async function newDevice(name = "Test device", platform = "PLATFORM_IOS"): Promise<TestDevice> {
  const keys = (await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pub = new Uint8Array((await crypto.subtle.exportKey("raw", keys.publicKey)) as ArrayBuffer);
  return { id: await deviceIdFor(pub), pub, x: crypto.getRandomValues(new Uint8Array(32)), keys, name, platform, token: "" };
}

export async function sign(d: TestDevice, message: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.sign({ name: "Ed25519" }, d.keys.privateKey, message));
}

export async function login(d: TestDevice, cf?: Record<string, unknown>): Promise<TestDevice> {
  const { challenge } = (await (await api("/auth/challenge", { method: "POST", body: "{}" })).json()) as { challenge: string };
  const signature = await sign(d, domainSeparated("farhand/v1/auth", utf8(challenge)));
  const res = await api("/auth/token", {
    method: "POST",
    body: JSON.stringify({
      challenge, ed25519_public: b64url(d.pub), x25519_public: b64url(d.x), signature: b64url(signature),
      name: d.name, platform: d.platform, app_version: d.appVersion ?? "0.9.0",
    }),
    ...(cf ? { cf } : {}),
  } as RequestInit);
  if (res.status !== 200) throw new Error(`login failed ${res.status} ${await res.text()}`);
  const body = (await res.json()) as { token: string; device_id: string };
  if (body.device_id !== d.id) throw new Error("device id mismatch");
  d.token = body.token;
  return d;
}

export async function loggedIn(name?: string, platform?: string) {
  return login(await newDevice(name, platform));
}

export class Socket {
  private queue: SignalingFrame[] = [];
  private waiters: Array<(f: SignalingFrame) => void> = [];
  closed: { code: number; reason: string } | null = null;
  private closeWaiters: Array<() => void> = [];

  constructor(readonly ws: WebSocket) {
    ws.accept();
    // Binary messages may arrive as Blob; decode them in arrival order.
    let chain = Promise.resolve();
    ws.addEventListener("message", (ev) => {
      if (typeof ev.data === "string") return;
      const data = ev.data as ArrayBuffer | Blob;
      chain = chain.then(async () => {
        const buf = data instanceof Blob ? await data.arrayBuffer() : data;
        const f = fromBinary(SignalingFrameSchema, new Uint8Array(buf));
        const w = this.waiters.shift();
        if (w) w(f);
        else this.queue.push(f);
      });
    });
    ws.addEventListener("close", (ev) => {
      this.closed = { code: ev.code, reason: ev.reason };
      this.closeWaiters.splice(0).forEach((f) => f());
    });
  }

  next(timeoutMs = 2000): Promise<SignalingFrame> {
    const f = this.queue.shift();
    if (f) return Promise.resolve(f);
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => reject(new Error("timeout waiting for frame")), timeoutMs);
      this.waiters.push((x) => { clearTimeout(t); resolve(x); });
    });
  }

  /** Next frame of a given kind, skipping others (e.g. presence). */
  async nextOf<K extends NonNullable<SignalingFrame["kind"]["case"]>>(kind: K, timeoutMs = 2000) {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const f = await this.next(Math.max(1, deadline - Date.now()));
      if (f.kind.case === kind) return f.kind.value as Extract<SignalingFrame["kind"], { case: K }>["value"];
    }
  }

  send(kind: NonNullable<MessageInitShape<typeof SignalingFrameSchema>["kind"]>) {
    this.ws.send(toBinary(SignalingFrameSchema, create(SignalingFrameSchema, { kind })));
  }

  waitClosed(timeoutMs = 2000): Promise<{ code: number; reason: string }> {
    if (this.closed) return Promise.resolve(this.closed);
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => reject(new Error("timeout waiting for close")), timeoutMs);
      this.closeWaiters.push(() => { clearTimeout(t); resolve(this.closed!); });
    });
  }

  close() {
    try { this.ws.close(1000, "bye"); } catch { /* ignore */ }
  }
}

export async function connect(d: TestDevice, hostId: string, headers: Record<string, string> = {}): Promise<{ status: number; socket?: Socket; body?: string }> {
  const res = await api(`/rooms/${hostId}/ws`, { headers: { Upgrade: "websocket", ...headers } }, d.token);
  if (res.status !== 101 || !res.webSocket) return { status: res.status, body: await res.text() };
  return { status: 101, socket: new Socket(res.webSocket) };
}

export async function mustConnect(d: TestDevice, hostId: string, headers: Record<string, string> = {}): Promise<Socket> {
  const r = await connect(d, hostId, headers);
  if (!r.socket) throw new Error(`connect failed ${r.status} ${r.body}`);
  return r.socket;
}

const hex = (b: Uint8Array) => Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");

/**
 * Pairs `client` with `host` the way the apps do: the host opens a pairing window, the
 * client joins it with the window token and sends a pairing message, and the host
 * registers the pairing (POST /pairings requires that participation). Uses `hostWs` if
 * the test already has the host connected, else a socket of its own. Returns the POST
 * response; the window is closed again afterwards.
 */
export async function pairDevices(host: TestDevice, client: TestDevice, hostWs?: Socket): Promise<Response> {
  const own = !hostWs;
  const hws = hostWs ?? (await mustConnect(host, host.id));
  if (own) await hws.nextOf("welcome");
  const token = crypto.getRandomValues(new Uint8Array(16));
  hws.send({ case: "pairingWindow", value: { ttlSeconds: 300, windowToken: token } });
  await new Promise((r) => setTimeout(r, 50));
  const guest = await mustConnect(client, host.id, { "X-Farhand-Window": hex(token) });
  await guest.nextOf("welcome");
  guest.send({ case: "pairing", value: { toDeviceId: "", fromDeviceId: "", message: { kind: { case: "request", value: { body: new Uint8Array([1]), mac: new Uint8Array(32), signature: new Uint8Array(64) } } } } });
  await hws.nextOf("pairing");
  const res = await api("/pairings", { method: "POST", body: JSON.stringify({ client_device_id: client.id, client_ed25519_public: b64url(client.pub) }) }, host.token);
  hws.send({ case: "pairingWindow", value: { ttlSeconds: 0 } });
  guest.close();
  if (own) hws.close();
  await new Promise((r) => setTimeout(r, 20));
  return res;
}
