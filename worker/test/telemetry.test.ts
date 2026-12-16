// Client telemetry: allowlist validation, endpoints, opt-out, device_days, counters,
// histograms, diagnostics and server-side session events (docs/telemetry.md).
import { afterEach, describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { create, toBinary } from "@bufbuild/protobuf";
import worker from "../src/index";
import type { Env } from "../src/env";
import { BASE_BLOBS, aidFor, purgeTestDeviceDays, resetAnalyticsCaches, setEventTap, utcDay } from "../src/analytics";
import {
  BUCKETS, EVENTS, LIMITS, MAX_FUTURE_SKEW_MS, bucketOf, clientColumns, countersFor, histQuantile, stripUserPaths, validateApp, validateEvent,
} from "../src/telemetry";
import { RULES } from "../src/ratelimit";
import { PeerMessageBodySchema, SignedPeerMessageSchema, EndReason } from "../src/gen/farhand/v1/peer_pb";
import { b64url } from "../src/crypto";
import { api, loggedIn, login, mustConnect, newDevice, pairDevices, randomIp, type TestDevice } from "./helpers";

const E = env as unknown as Env;
const DB = E.DB;
const APP = { platform: "mac", version: "0.2.0", build: 61, os: "27.1", install_age_days: 3 };
const now = () => Date.now();
const ev = (name: string, s: Record<string, unknown> = {}, n: Record<string, unknown> = {}, ts = now()) => ({ name, ts, s, n });

function post(d: TestDevice, body: unknown, path = "/telemetry", headers: Record<string, string> = {}) {
  return api(path, { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body), headers }, d.token);
}

async function counterValue(metric: string, key: string, day = utcDay(now())): Promise<number> {
  const r = await DB.prepare(`SELECT value FROM daily_counters WHERE day = ?1 AND metric = ?2 AND key = ?3`).bind(day, metric, key).first<{ value: number }>();
  return r?.value ?? 0;
}

function tapPoints(): AnalyticsEngineDataPoint[] {
  const pts: AnalyticsEngineDataPoint[] = [];
  setEventTap((p) => pts.push(p));
  return pts;
}
afterEach(() => setEventTap(null));

/** A valid instance of every allowlisted event: first enum value, range minimum. */
function sampleOf(name: string) {
  const es = EVENTS[name]!;
  return ev(name, Object.fromEntries(Object.entries(es.strings).map(([k, v]) => [k, v[0]])), Object.fromEntries(Object.entries(es.numbers).map(([k, r]) => [k, r[0]])));
}

describe("telemetry allowlist validation", () => {
  it("accepts a valid instance of every event in events.json, with and without props", () => {
    for (const name of Object.keys(EVENTS)) {
      expect(validateEvent(sampleOf(name), now()), name).not.toBeNull();
      expect(validateEvent({ name, ts: now() }, now()), name).not.toBeNull();
    }
  });

  it("accepts both ends of every number range and rejects just outside", () => {
    for (const [name, es] of Object.entries(EVENTS)) {
      for (const [k, [min, max]] of Object.entries(es.numbers)) {
        expect(validateEvent(ev(name, {}, { [k]: min }), now()), `${name}.${k}=min`).not.toBeNull();
        expect(validateEvent(ev(name, {}, { [k]: max }), now()), `${name}.${k}=max`).not.toBeNull();
        expect(validateEvent(ev(name, {}, { [k]: min - 1 }), now()), `${name}.${k}<min`).toBeNull();
        expect(validateEvent(ev(name, {}, { [k]: max + 1 }), now()), `${name}.${k}>max`).toBeNull();
      }
    }
  });

  it("rejects unknown names and fields, values outside the enums, bad types and long strings", () => {
    const t = now();
    const bad: unknown[] = [
      null, [], "app_launch", 42,
      { ts: t },                                                        // no name
      ev("no_such_event"),
      ev("__proto__"), ev("toString"),
      { name: "app_launch", ts: t, extra: 1 },                          // unknown top-level key
      { name: "app_launch" },                                           // no ts
      { name: "app_launch", ts: String(t) },
      { name: "app_launch", ts: t + 0.5 },
      ev("onboarding", { step: "made_up" }),
      ev("onboarding", { step: 1 }),
      ev("onboarding", { stepx: "paired" }),
      ev("onboarding", { step: "p".repeat(LIMITS.max_string_chars + 1) }),
      ev("onboarding", { window_title: "Secret.docx" }),               // content is never allowed
      ev("app_launch", {}, { first_launch: "1" }),
      ev("app_launch", {}, { first_launch: Number.NaN }),
      ev("app_launch", {}, { first_launch: Infinity }),
      ev("app_launch", {}, { keystrokes: 1 }),
      { name: "app_launch", ts: t, s: ["x"] },
      { name: "app_launch", ts: t, n: "x" },
    ];
    for (const b of bad) expect(validateEvent(b, t), JSON.stringify(b)).toBeNull();
  });

  it("enforces max_event_age_days and a bounded future skew", () => {
    const t = now();
    const day = 86_400_000;
    expect(validateEvent(ev("app_launch", {}, {}, t - LIMITS.max_event_age_days * day + 1000), t)).not.toBeNull();
    expect(validateEvent(ev("app_launch", {}, {}, t - LIMITS.max_event_age_days * day - 1000), t)).toBeNull();
    expect(validateEvent(ev("app_launch", {}, {}, t + MAX_FUTURE_SKEW_MS - 1000), t)).not.toBeNull();
    expect(validateEvent(ev("app_launch", {}, {}, t + MAX_FUTURE_SKEW_MS + 1000), t)).toBeNull();
  });

  it("validates the app object", () => {
    expect(validateApp(APP)).toEqual(APP);
    expect(validateApp({ platform: "ios", version: "1.2.3" })).toBeTruthy();
    const bad = [
      undefined, null, [], {},
      { version: "1.0.0" }, { platform: "mac" },
      { ...APP, platform: "windows" }, { ...APP, version: "1.0" }, { ...APP, version: "1.0.0-beta" },
      { ...APP, build: 1.5 }, { ...APP, build: -1 }, { ...APP, build: 100000001 }, { ...APP, build: "61" },
      { ...APP, os: "27.1.2.3" }, { ...APP, os: "macOS 27" },
      { ...APP, install_age_days: -1 }, { ...APP, install_age_days: 100001 },
      { ...APP, device_name: "Alex's Mac" },
    ];
    for (const b of bad) expect(() => validateApp(b), JSON.stringify(b)).toThrow();
  });

  it("maps client props to stable Analytics Engine columns", () => {
    const c = clientColumns("session_quality");
    expect(c.build).toBe("double1");
    expect(c.install_age_days).toBe("double2");
    expect(c.role).toBe("blob10");
    expect(c.path).toBe("blob13");
    expect(c.first_frame_ms).toBe("double3");
    expect(c.local_hour).toBe(`double${3 + Object.keys(EVENTS.session_quality!.numbers).length - 1}`);
  });

  it("keeps every event within Analytics Engine's 20 blobs and 20 doubles", () => {
    for (const [name, es] of Object.entries(EVENTS)) {
      expect(1 + BASE_BLOBS + Object.keys(es.strings).length, `${name} blobs`).toBeLessThanOrEqual(20);
      expect(2 + Object.keys(es.numbers).length, `${name} doubles`).toBeLessThanOrEqual(20);
    }
  });

  it("counts session_video: the viewer's picture and the host's encoder", () => {
    const t = Date.UTC(2026, 11, 10, 12);
    const viewer = validateEvent(ev("session_video", { role: "client", resolution: "fit" },
      { view_w_pt: 951, view_h_pt: 669, view_scale: 3, unused_view_pct: 6.2, loss_pct: 0.3, freezes: 2, freeze_s: 0.75, fps_p5: 2 }, t), t)!;
    const host = validateEvent(ev("session_video", { role: "host", resolution: "unknown", limitation: "bandwidth" }, { limited_pct: 75, encode_ms_p50: 4 }, t), t)!;
    const app = { platform: "ios", version: "0.1.19" };
    const keys = (e: typeof viewer) => countersFor(e, app, t).map((c) => `${c.metric}=${c.key}:${c.value}`);
    expect(keys(viewer)).toEqual([
      "sv_sessions=client|fit|ios:1", "h_unused_view_pct=ios|10:1", "h_loss_pct=0.5:1", "sv_freezes=ios:2", "sv_freeze_s=ios:0.75",
    ]);
    expect(keys(host)).toEqual(["sv_sessions=host|unknown|ios:1", "sv_limited=bandwidth:1"]);
    expect(validateEvent(ev("session_video", { role: "client", resolution: "huge" }, {}, t), t)).toBeNull();
    expect(validateEvent(ev("session_video", {}, { unused_view_pct: 101 }, t), t)).toBeNull();
  });

  it("buckets values and estimates quantiles from histograms", () => {
    expect(bucketOf(0, BUCKETS.ms)).toBe("100");
    expect(bucketOf(100, BUCKETS.ms)).toBe("100");
    expect(bucketOf(101, BUCKETS.ms)).toBe("250");
    expect(bucketOf(10001, BUCKETS.ms)).toBe("inf");
    expect(histQuantile({}, 0.5)).toBeNull();
    const h = { "100": 50, "250": 30, "500": 15, inf: 5 };
    expect(histQuantile(h, 0.5)).toBe(100);
    expect(histQuantile(h, 0.8)).toBe(250);
    expect(histQuantile(h, 0.95)).toBe(500);
    expect(histQuantile(h, 0.99)).toBe(Infinity);
  });

  it("strips user names from paths", () => {
    expect(stripUserPaths("0 Farhand /Users/jane/Library/Developer/Farhand.app + 12\n1 /home/bob/x")).toBe("0 Farhand /Users/_/Library/Developer/Farhand.app + 12\n1 /home/_/x");
    expect(stripUserPaths("libsystem_kernel.dylib __pthread_kill + 8")).toBe("libsystem_kernel.dylib __pthread_kill + 8");
  });
});

describe("POST /api/v1/telemetry", () => {
  it("accepts valid events, drops invalid ones individually and reports counts", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const res = await post(d, { app: APP, events: [sampleOf("app_launch"), ev("nope"), ev("onboarding", { step: "paired" }), ev("feature", { name: "bad" })] });
    expect(res.status).toBe(202);
    expect(await res.json()).toEqual({ accepted: 2, rejected: 2 });
  });

  it("rejects a bad app object, unknown top-level fields and bad JSON with 400", async () => {
    const d = await loggedIn();
    expect((await post(d, { app: { ...APP, platform: "pc" }, events: [] })).status).toBe(400);
    expect((await post(d, { app: APP, events: [], extra: 1 })).status).toBe(400);
    expect((await post(d, { app: APP, events: {} })).status).toBe(400);
    expect((await post(d, "{not json")).status).toBe(400);
  });

  it(`allows ${LIMITS.max_events_per_batch} events per batch, not more`, async () => {
    const d = await loggedIn();
    const many = (n: number) => Array.from({ length: n }, () => ev("feature", { name: "zoom_used" }, { count: 1 }));
    const ok = await post(d, { app: APP, events: many(LIMITS.max_events_per_batch) });
    expect(ok.status).toBe(202);
    expect(((await ok.json()) as { accepted: number }).accepted).toBe(LIMITS.max_events_per_batch);
    const tooMany = await post(d, { app: APP, events: many(LIMITS.max_events_per_batch + 1) });
    expect(tooMany.status).toBe(400);
    expect(((await tooMany.json()) as { error: string }).error).toBe("too_many_events");
  });

  it(`answers 413 above ${LIMITS.max_body_bytes} bytes`, async () => {
    const d = await loggedIn();
    const base = JSON.stringify({ app: APP, events: [] });
    const padded = base.slice(0, -1) + "," + JSON.stringify("pad") + ":" + JSON.stringify("x".repeat(LIMITS.max_body_bytes)) + "}";
    expect((await post(d, padded)).status).toBe(413);
    // Just under the limit is parsed (and then refused for its unknown field, not its size).
    const under = base.slice(0, -1) + ',"pad":"' + "x".repeat(LIMITS.max_body_bytes - base.length - 10) + '"}';
    expect(new TextEncoder().encode(under).length).toBeLessThanOrEqual(LIMITS.max_body_bytes);
    expect((await post(d, under)).status).toBe(400);
  });

  it("is rate-limited per device", async () => {
    const d = await loggedIn();
    for (let i = 0; i < RULES.telemetryPerDevice.limit; i++) expect((await post(d, { app: APP, events: [] })).status).toBe(202);
    const res = await post(d, { app: APP, events: [] });
    expect(res.status).toBe(429);
    expect(Number(res.headers.get("Retry-After"))).toBeGreaterThan(0);
  });

  it("requires a device token", async () => {
    expect((await api("/telemetry", { method: "POST", body: JSON.stringify({ app: APP, events: [] }) })).status).toBe(401);
  });

  it("writes Analytics Engine points in the documented layout", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const pts = tapPoints();
    const e = ev("session_quality", { role: "client", path: "relayed", kind: "screen" }, { first_frame_ms: 420, duration_s: 60 });
    const res = await worker.fetch(new Request("https://farhand.test/api/v1/telemetry", {
      method: "POST", body: JSON.stringify({ app: APP, events: [e] }),
      headers: { Authorization: `Bearer ${d.token}`, "Content-Type": "application/json", "CF-Connecting-IP": randomIp() },
      cf: { country: "RO", region: "Bucharest", asn: 8708, asOrganization: "RCS & RDS", colo: "OTP", city: "Bucharest" },
    } as RequestInit), E);
    expect(res.status).toBe(202);
    const p = pts.find((x) => x.blobs?.[0] === "session_quality")!;
    expect(p.indexes).toEqual([await aidFor(E, d.id)]);
    expect(p.blobs!.slice(0, 9)).toEqual(["session_quality", "mac", "0.2.0", "27.1", "RO", "Bucharest", "8708", "RCS & RDS", "OTP"]);
    expect(p.blobs).not.toContain("Bucharest-city");
    const cols = clientColumns("session_quality");
    const col = (name: string) => Number(cols[name]!.replace(/\D+/g, "")) - 1;
    expect(p.blobs![col("role")]).toBe("client");
    expect(p.blobs![col("path")]).toBe("relayed");
    expect(p.blobs![col("network")]).toBe("");
    expect(p.doubles![0]).toBe(61);
    expect(p.doubles![1]).toBe(3);
    expect(p.doubles![col("first_frame_ms")]).toBe(420);
    expect(p.doubles![col("rtt_p50_ms")]).toBe(-1);
    // The aid is not the device id.
    expect(p.indexes![0]).not.toBe(d.id);
  });

  it("increments counters and histograms", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const keys = {
      sessions: ["sq_sessions", "screen|relayed|cellular|client"], relayed: ["sq_relayed_bytes", "client"],
      dur: ["sq_duration_s", "screen"], hour: ["sq_local_hour", "21"], ff: ["h_first_frame_ms", "relayed|500"],
      rtt: ["h_rtt_p50_ms", "relayed|60"], fps: ["h_fps_p50", "relayed|30"], ffHost: ["h_first_frame_ms", "direct|100"],
      rec: ["h_recovery_ms", "2000"], black: ["ns_black_frames", ""], sw: ["ns_switches", "wifi>cellular"],
      onb: ["onboarding", "screen_recording_granted|mac"], feat: ["feature", "zoom_used|mac"], err: ["error", "ice_failed|mac|0.2.0"],
      launch: ["launch", "mac"], first: ["first_launch", "mac"],
    } as const;
    const before = Object.fromEntries(await Promise.all(Object.entries(keys).map(async ([k, [m, key]]) => [k, await counterValue(m, key)])));
    const res = await post(d, {
      app: APP,
      events: [
        ev("session_quality", { role: "client", kind: "screen", path: "relayed", network: "cellular" },
          { relayed_bytes: 2e9, duration_s: 300, local_hour: 21, first_frame_ms: 480, rtt_p50_ms: 55, fps_p50: 30 }),
        ev("session_quality", { role: "host", kind: "screen", path: "direct", network: "wifi" }, { first_frame_ms: 50, relayed_bytes: 0 }),
        ev("network_switch", { from: "wifi", to: "cellular" }, { recovery_ms: 1500, black_frames: 2 }),
        ev("onboarding", { step: "screen_recording_granted" }, { seconds_since_first_launch: 40 }),
        ev("feature", { name: "zoom_used" }, { count: 7 }),
        ev("error", { code: "ice_failed" }),
        ev("app_launch", {}, { first_launch: 1 }),
        ev("app_launch", {}, { first_launch: 0 }),
      ],
    });
    expect(await res.json()).toEqual({ accepted: 8, rejected: 0 });
    const delta = async (k: keyof typeof keys) => (await counterValue(keys[k][0], keys[k][1])) - (before[k] as number);
    expect(await delta("sessions")).toBe(1);
    expect(await delta("relayed")).toBe(2e9);
    expect(await delta("dur")).toBe(300);
    expect(await delta("hour")).toBe(1);
    expect(await delta("ff")).toBe(1);
    expect(await delta("rtt")).toBe(1);
    expect(await delta("fps")).toBe(1);
    expect(await delta("ffHost")).toBe(0); // host-side reports stay out of the histograms
    expect(await delta("rec")).toBe(1);
    expect(await delta("black")).toBe(2);
    expect(await delta("sw")).toBe(1);
    expect(await delta("onb")).toBe(1);
    expect(await delta("feat")).toBe(7);
    expect(await delta("err")).toBe(1);
    expect(await delta("launch")).toBe(2);
    expect(await delta("first")).toBe(1);
    const row = await DB.prepare(`SELECT os, app_version, first_version FROM devices WHERE id = ?1`).bind(d.id).first<{ os: string; app_version: string; first_version: string }>();
    expect(row).toEqual({ os: "27.1", app_version: "0.2.0", first_version: "0.9.0" });
  });
});

describe("opt-out", () => {
  it("PUT /telemetry/preference stores the choice and validates the body", async () => {
    const d = await loggedIn();
    const put = (body: unknown) => api("/telemetry/preference", { method: "PUT", body: JSON.stringify(body) }, d.token);
    expect((await put({ enabled: "no" })).status).toBe(400);
    expect((await put({ enabled: false, x: 1 })).status).toBe(400);
    expect((await put({ enabled: false })).status).toBe(204);
    expect((await DB.prepare(`SELECT telemetry_opt_out AS o FROM devices WHERE id = ?1`).bind(d.id).first<{ o: number }>())?.o).toBe(1);
    expect((await put({ enabled: true })).status).toBe(204);
    expect((await DB.prepare(`SELECT telemetry_opt_out AS o FROM devices WHERE id = ?1`).bind(d.id).first<{ o: number }>())?.o).toBe(0);
  });

  it("an opted-out device gets 202 {accepted:0}, no AE points and no counters, except for telemetry_opt_out", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    expect((await api("/telemetry/preference", { method: "PUT", body: JSON.stringify({ enabled: false }) }, d.token)).status).toBe(204);
    const pts = tapPoints();
    const launches = await counterValue("launch", "mac");
    const optOuts = await counterValue("opt_out", "mac");
    const res = await post(d, { app: APP, events: [sampleOf("app_launch"), sampleOf("telemetry_opt_out"), ev("bogus")] });
    expect(res.status).toBe(202);
    expect(await res.json()).toEqual({ accepted: 1, rejected: 0 });
    expect(pts).toHaveLength(0);
    expect(await counterValue("launch", "mac")).toBe(launches);
    expect(await counterValue("opt_out", "mac")).toBe(optOuts + 1);
  });

  it("a telemetry_opt_out event switches the device off server-side", async () => {
    const d = await loggedIn();
    await post(d, { app: APP, events: [sampleOf("telemetry_opt_out")] });
    expect((await DB.prepare(`SELECT telemetry_opt_out AS o FROM devices WHERE id = ?1`).bind(d.id).first<{ o: number }>())?.o).toBe(1);
  });

  it("skips device_days and server-side AE events but keeps the security log", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const client = await loggedIn("iPhone", "PLATFORM_IOS");
    await DB.prepare(`UPDATE devices SET telemetry_opt_out = 1 WHERE id = ?1`).bind(host.id).run();
    resetAnalyticsCaches();
    const pts = tapPoints();
    const res = await pairDevices(host, client);
    expect(res.status).toBe(200);
    expect((await api("/ice", {}, host.token)).status).toBe(200);
    const hostAid = await aidFor(E, host.id);
    expect(pts.filter((p) => p.indexes?.[0] === hostAid)).toHaveLength(0);
    expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(hostAid).first()).toBeNull();
    const sec = await DB.prepare(`SELECT event, device_id FROM security_events WHERE event = 'pair_completed' AND device_id = ?1`).bind(client.id).first();
    expect(sec).toEqual({ event: "pair_completed", device_id: client.id });
    // The client did not opt out: its activity is recorded.
    expect((await api("/hosts", {}, client.token)).status).toBe(200);
    expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(await aidFor(E, client.id)).first()).not.toBeNull();
  });

  it("ignores diagnostics from an opted-out device", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    await api("/telemetry/preference", { method: "PUT", body: JSON.stringify({ enabled: false }) }, d.token);
    const marker = `opted-out-${crypto.randomUUID()}`;
    const res = await post(d, { app: APP, kind: "crash", exception_type: marker.slice(0, 60) }, "/telemetry/diagnostics");
    expect(res.status).toBe(202);
    expect(await DB.prepare(`SELECT 1 FROM crash_reports WHERE exception_type = ?1`).bind(marker.slice(0, 60)).first()).toBeNull();
  });
});

describe("device_days", () => {
  it("records one row per device per day, with platform, version and country", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const aid = await aidFor(E, d.id);
    const call = () => worker.fetch(new Request("https://farhand.test/api/v1/hosts", {
      headers: { Authorization: `Bearer ${d.token}`, "CF-Connecting-IP": randomIp() }, cf: { country: "DE", asn: 3320 },
    } as RequestInit), E);
    expect((await call()).status).toBe(200);
    expect((await call()).status).toBe(200);
    resetAnalyticsCaches(); // a fresh isolate would write again; the primary key still dedupes
    expect((await call()).status).toBe(200);
    const rows = await DB.prepare(`SELECT day, platform, country, version FROM device_days WHERE aid = ?1`).bind(aid).all();
    expect(rows.results).toEqual([{ day: utcDay(now()), platform: "mac", country: "DE", version: "0.9.0" }]);
    expect((await DB.prepare(`SELECT country FROM devices WHERE id = ?1`).bind(d.id).first<{ country: string }>())?.country).toBe("DE");
  });

  // Published builds that aren't people: a simulator, an emulator, a virtual Mac, App Review.
  it.each([
    { what: "a simulator", name: "My iPhone", version: "sim" },
    { what: "an Android emulator", name: "My phone", version: "emu" },
    { what: "a virtual Mac", name: "My Mac", version: "vm" },
    { what: "an emulator from an older app", name: "sdk_gphone64_arm64", version: "0.9.0" },
    { what: "an iOS Simulator from an older app", name: "iPhone 18 Pro (emulator)", version: "0.9.0" },
    { what: "App Review (Apple's network)", name: "iPhone", version: "0.9.0", asn: 714 },
  ])("leaves $what out of every product number, for good", async ({ name, version, asn }) => {
    const pts = tapPoints();
    const d = Object.assign(await newDevice(name, "PLATFORM_IOS"), { appVersion: version });
    await login(d, asn ? { asn, country: "US" } : undefined);
    const call = () => worker.fetch(new Request("https://farhand.test/api/v1/hosts", {
      headers: { Authorization: `Bearer ${d.token}`, "CF-Connecting-IP": randomIp() }, cf: { country: "DE", asn: 3320 },
    } as RequestInit), E);
    expect((await call()).status).toBe(200);
    const aid = await aidFor(E, d.id);
    expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(aid).first()).toBeNull();
    expect(pts.filter((p) => p.indexes?.[0] === aid)).toEqual([]);
    // Later from an ordinary network, or a normal-looking version: still a test device.
    d.appVersion = "0.9.0";
    await login(d);
    resetAnalyticsCaches();
    expect((await call()).status).toBe(200);
    expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(aid).first()).toBeNull();
  });

  it("doesn't take an existing user on Apple's network for App Review", async () => {
    const d = await loggedIn("iPhone", "PLATFORM_IOS");
    await login(d, { asn: 714, country: "US" });
    expect((await DB.prepare(`SELECT test_device FROM devices WHERE id = ?1`).bind(d.id).first<{ test_device: number }>())?.test_device).toBe(0);
  });

  it("removes the activity of devices marked as test devices later", async () => {
    const d = await loggedIn("iPhone", "PLATFORM_IOS");
    const aid = await aidFor(E, d.id);
    await worker.fetch(new Request("https://farhand.test/api/v1/hosts", {
      headers: { Authorization: `Bearer ${d.token}`, "CF-Connecting-IP": randomIp() }, cf: { country: "DE" },
    } as RequestInit), E);
    expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(aid).first()).not.toBeNull();
    await DB.prepare(`UPDATE devices SET test_device = 1 WHERE id = ?1`).bind(d.id).run();
    expect(await purgeTestDeviceDays(E)).toBeGreaterThanOrEqual(1);
    expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(aid).first()).toBeNull();
  });

  it.each(["test", "dev"])("leaves %s devices (test runs, Debug builds) out of every product number", async (version) => {
    const pts = tapPoints();
    const host = await login(Object.assign(await newDevice("xctest Mac", "PLATFORM_MACOS"), { appVersion: version }));
    const regBefore = await counterValue("device_registered", "mac");
    const call = () => worker.fetch(new Request("https://farhand.test/api/v1/hosts", {
      headers: { Authorization: `Bearer ${host.token}`, "CF-Connecting-IP": randomIp() }, cf: { country: "DE" },
    } as RequestInit), E);
    expect((await call()).status).toBe(200);
    expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(await aidFor(E, host.id)).first()).toBeNull();
    const hostAid = await aidFor(E, host.id);
    expect(pts.filter((p) => p.indexes?.[0] === hostAid)).toEqual([]);
    expect(await counterValue("device_registered", "mac")).toBe(regBefore);
    // The security log still records it: abuse doesn't care about versions.
    expect(await DB.prepare(`SELECT 1 FROM security_events WHERE device_id = ?1 AND event = 'device_registered'`).bind(host.id).first()).not.toBeNull();
  });
});

describe("POST /api/v1/telemetry/diagnostics", () => {
  it("stores a crash report with user paths stripped", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const marker = `EXC_${crypto.randomUUID().slice(0, 8)}`;
    const frames = "0 Farhand 0x1000 /Users/jane/Projects/Farhand/Host.swift:42\n1 libsystem_c.dylib abort + 12";
    const res = await post(d, { app: APP, kind: "crash", exception_type: marker, exception_code: "0x1", signal: "SIGABRT", termination_reason: "Namespace SIGNAL /Users/jane/x", frames }, "/telemetry/diagnostics");
    expect(res.status).toBe(202);
    const row = await DB.prepare(`SELECT * FROM crash_reports WHERE exception_type = ?1`).bind(marker).first<Record<string, unknown>>();
    expect(row).toMatchObject({ aid: await aidFor(E, d.id), platform: "mac", version: "0.2.0", build: 61, os: "27.1", kind: "crash", signal: "SIGABRT" });
    expect(row!.frames).toBe("0 Farhand 0x1000 /Users/_/Projects/Farhand/Host.swift:42\n1 libsystem_c.dylib abort + 12");
    expect(row!.termination_reason).toBe("Namespace SIGNAL /Users/_/x");
    expect(JSON.stringify(row)).not.toContain(d.id);
  });

  it("rejects unknown kinds and fields and over-long values", async () => {
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const send = (body: unknown) => post(d, body, "/telemetry/diagnostics");
    expect((await send({ app: APP, kind: "explosion" })).status).toBe(400);
    expect((await send({ app: APP, kind: "crash", user_name: "alex" })).status).toBe(400);
    expect((await send({ app: APP, kind: "crash", frames: "x".repeat(8193) })).status).toBe(400);
    expect((await send({ app: APP, kind: "crash", signal: "x".repeat(33) })).status).toBe(400);
    expect((await send({ app: APP, kind: "crash", exception_type: "x".repeat(65) })).status).toBe(400);
    expect((await send({ app: APP, kind: "hang", frames: "x".repeat(8192) })).status).toBe(202);
    expect((await send({ kind: "crash" })).status).toBe(400);
  });
});

describe("server-side product events", () => {
  function peer(from: TestDevice, to: TestDevice, sessionId: string, kind: Record<string, unknown>) {
    const body = toBinary(PeerMessageBodySchema, create(PeerMessageBodySchema, {
      fromDeviceId: from.id, toDeviceId: to.id, sessionId, timestampMs: BigInt(now()), nonce: crypto.getRandomValues(new Uint8Array(16)), kind: kind as never,
    }));
    return toBinary(SignedPeerMessageSchema, create(SignedPeerMessageSchema, { body, signature: new Uint8Array(64) }));
  }
  const settle = () => new Promise((r) => setTimeout(r, 80));

  it("counts a session start from the client's offer and its end, once each", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone", "PLATFORM_IOS");
    expect((await pairDevices(host, phone)).status).toBe(200);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const phoneWs = await mustConnect(phone, host.id);
    await phoneWs.nextOf("welcome");
    const pts = tapPoints();
    const firstSessions = await counterValue("first_session", "ios");
    const sessions = await counterValue("srv_session", "terminal|ios");
    const sid = crypto.randomUUID().replace(/-/g, "");
    const offer = { case: "offer", value: { sdp: "v=0", iceRestart: false, options: { terminalOnly: true } } };
    phoneWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phone, host, sid, offer) } });
    await hostWs.nextOf("relay");
    // A retransmitted offer and an ICE restart are the same session.
    phoneWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phone, host, sid, offer) } });
    await hostWs.nextOf("relay");
    phoneWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phone, host, sid, { case: "offer", value: { sdp: "v=0", iceRestart: true } }) } });
    await hostWs.nextOf("relay");
    await settle();
    const starts = pts.filter((p) => p.blobs?.[0] === "session_start");
    expect(starts).toHaveLength(1);
    expect(starts[0]!.indexes).toEqual([await aidFor(E, phone.id)]);
    expect(starts[0]!.blobs!.slice(9)).toEqual(["client", "mac", "terminal", "0"]);
    expect(await counterValue("srv_session", "terminal|ios")).toBe(sessions + 1);
    expect(await counterValue("first_session", "ios")).toBe(firstSessions + 1);

    hostWs.send({ case: "relay", value: { toDeviceId: phone.id, fromDeviceId: "", payload: peer(host, phone, sid, { case: "end", value: { reason: EndReason.HOTKEY } }) } });
    await phoneWs.nextOf("relay");
    phoneWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phone, host, sid, { case: "end", value: { reason: EndReason.USER } }) } });
    await hostWs.nextOf("relay");
    await settle();
    const ends = pts.filter((p) => p.blobs?.[0] === "session_end");
    expect(ends).toHaveLength(1);
    expect(ends[0]!.blobs!.slice(9)).toEqual(["hotkey", "host"]);
    expect(ends[0]!.doubles![0]).toBeGreaterThanOrEqual(0);

    // A second session of the same client is not a "first session".
    const sid2 = crypto.randomUUID().replace(/-/g, "");
    phoneWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phone, host, sid2, { case: "offer", value: { sdp: "v=0" } }) } });
    await hostWs.nextOf("relay");
    await settle();
    expect(await counterValue("first_session", "ios")).toBe(firstSessions + 1);
    expect(pts.filter((p) => p.blobs?.[0] === "session_start")).toHaveLength(2);
    hostWs.close();
    phoneWs.close();
  });

  it("writes no session events for a client that opted out, but still counts anonymously", async () => {
    const host = await loggedIn("Mac", "PLATFORM_MACOS");
    const phone = await loggedIn("iPhone", "PLATFORM_IOS");
    await pairDevices(host, phone);
    await api("/telemetry/preference", { method: "PUT", body: JSON.stringify({ enabled: false }) }, phone.token);
    const hostWs = await mustConnect(host, host.id);
    await hostWs.nextOf("welcome");
    const phoneWs = await mustConnect(phone, host.id);
    await phoneWs.nextOf("welcome");
    const pts = tapPoints();
    const sessions = await counterValue("srv_session", "screen|ios");
    phoneWs.send({ case: "relay", value: { toDeviceId: host.id, fromDeviceId: "", payload: peer(phone, host, crypto.randomUUID().replace(/-/g, ""), { case: "offer", value: { sdp: "v=0" } }) } });
    await hostWs.nextOf("relay");
    await settle();
    expect(pts.filter((p) => p.blobs?.[0] === "session_start")).toHaveLength(0);
    expect(await counterValue("srv_session", "screen|ios")).toBe(sessions + 1);
    hostWs.close();
    phoneWs.close();
  });

  it("records auth, registration and ICE events", async () => {
    const pts = tapPoints();
    const d = await loggedIn("Mac", "PLATFORM_MACOS");
    const aid = await aidFor(E, d.id);
    expect(pts.find((p) => p.blobs?.[0] === "device_registered")?.indexes).toEqual([aid]);
    expect(pts.find((p) => p.blobs?.[0] === "auth")?.blobs?.slice(9)).toEqual(["ok", "token"]);
    await api("/ice", {}, d.token);
    expect(pts.find((p) => p.blobs?.[0] === "ice_request")?.blobs?.slice(9)).toEqual(["stun", "0"]);
  });

  it("leaves builds of a version never published out, once a release list exists", async () => {
    const tag = Math.floor(Math.random() * 1000);
    const released = `7.${tag}.0`;
    await E.UPDATES!.put("downloads/releases.json", JSON.stringify({ releases: [{ version: released, dmg: "Farhand.dmg" }] }));
    resetAnalyticsCaches();
    try {
      const regBefore = await counterValue("device_registered", "mac");
      const launches = await counterValue("launch", "mac");
      const local = await login(Object.assign(await newDevice("Local build", "PLATFORM_MACOS"), { appVersion: `7.${tag}.1` }));
      const user = await login(Object.assign(await newDevice("Released", "PLATFORM_MACOS"), { appVersion: released }));
      expect(await counterValue("device_registered", "mac")).toBe(regBefore + 1);
      for (const d of [local, user]) expect((await api("/hosts", {}, d.token)).status).toBe(200);
      expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(await aidFor(E, local.id)).first()).toBeNull();
      expect(await DB.prepare(`SELECT 1 FROM device_days WHERE aid = ?1`).bind(await aidFor(E, user.id)).first()).not.toBeNull();
      // Telemetry: the local build's goes to the dev channel (dataset farhand_events_dev,
      // "dev:" counters), even claiming a released version; users' numbers don't move.
      const channels: string[] = [];
      setEventTap((_p, channel) => channels.push(channel));
      const devLaunches = await counterValue("dev:launch", "mac");
      const res = await post(local, { app: { ...APP, version: `7.${tag}.1` }, events: [sampleOf("app_launch")] });
      expect(res.status).toBe(202);
      expect(await res.json()).toEqual({ accepted: 1, rejected: 0 });
      await post(local, { app: { ...APP, version: released }, events: [sampleOf("app_launch")] });
      expect(await counterValue("launch", "mac")).toBe(launches);
      expect(await counterValue("dev:launch", "mac")).toBe(devLaunches + 2);
      expect(channels).toEqual(["dev", "dev"]);
      setEventTap(null);
      await post(user, { app: { ...APP, version: released }, events: [sampleOf("app_launch")] });
      expect(await counterValue("launch", "mac")).toBe(launches + 1);
      const marker = `local-${crypto.randomUUID()}`.slice(0, 60);
      expect((await post(local, { app: { ...APP, version: `7.${tag}.1` }, kind: "crash", exception_type: marker }, "/telemetry/diagnostics")).status).toBe(202);
      expect(await DB.prepare(`SELECT 1 FROM crash_reports WHERE exception_type = ?1`).bind(marker).first()).toBeNull();
      expect(await counterValue("dev:diagnostic", "crash|mac|dev")).toBeGreaterThan(0);
    } finally {
      setEventTap(null);
      await E.UPDATES!.delete("downloads/releases.json");
      resetAnalyticsCaches();
    }
  });
});
