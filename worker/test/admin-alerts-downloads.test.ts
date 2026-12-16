// Download/update counting, the /admin dashboard behind Cloudflare Access, and alerts.
import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import worker from "../src/index";
import type { Env } from "../src/env";
import { isUserBuild, resetAnalyticsCaches, utcDay } from "../src/analytics";
import { resetAccessCertCache } from "../src/admin";
import { ALERT, SUMMARY_HOUR_UTC, checkAlerts, composeMime, runAlerts, type MessageFactory } from "../src/alerts";
import { resetBlockCache } from "../src/security";
import { overview } from "../src/overview";
import { b64url } from "../src/crypto";
import { randomIp, raw } from "./helpers";

const E = env as unknown as Env;
const DB = E.DB;

async function counterValue(metric: string, key: string, day = utcDay(Date.now())): Promise<number> {
  const r = await DB.prepare(`SELECT value FROM daily_counters WHERE day = ?1 AND metric = ?2 AND key = ?3`).bind(day, metric, key).first<{ value: number }>();
  return r?.value ?? 0;
}

function get(url: string, init: RequestInit & { cf?: Record<string, unknown> } = {}, envOverride: Partial<Env> = {}) {
  return worker.fetch(new Request(url, init as RequestInit), { ...E, ...envOverride } as Env);
}

describe("download and update-check counting", () => {
  it("counts GETs of DMGs and ZIPs by file, src and country; not HEADs or the release list", async () => {
    const bucket = E.UPDATES!;
    const file = `Farhand-9.${Math.floor(Math.random() * 1e6)}.0.dmg`;
    await bucket.put(`downloads/${file}`, new Uint8Array([1, 2]));
    await bucket.put("downloads/releases.json", JSON.stringify({ releases: [{ version: "9.0.0", dmg: file }] }));
    const cf = { country: "RO" };
    expect((await get(`https://farhand.test/downloads/${file}?src=site`, { cf })).status).toBe(200);
    expect((await get(`https://farhand.test/downloads/${file}?src=twitter`, { cf })).status).toBe(200);
    expect((await get(`https://farhand.test/downloads/${file}`, { cf: { country: "DE" } })).status).toBe(200);
    expect((await get(`https://farhand.test/downloads/${file}?src=site`, { method: "HEAD", cf })).status).toBe(200);
    await get("https://farhand.test/downloads/releases.json", { cf });
    expect(await counterValue("download", `${file}|site|RO`)).toBe(1);
    expect(await counterValue("download", `${file}|other|RO`)).toBe(1);
    expect(await counterValue("download", `${file}|other|DE`)).toBe(1);
    expect((await DB.prepare(`SELECT COUNT(*) AS n FROM daily_counters WHERE metric = 'download' AND key LIKE 'releases.json%'`).first<{ n: number }>())?.n).toBe(0);
  });

  it("latest.dmg keeps ?src= on the redirect (and drops junk)", async () => {
    const bucket = E.UPDATES!;
    await bucket.put("downloads/releases.json", JSON.stringify({ releases: [{ version: "9.1.0", dmg: "Farhand-9.1.0.dmg" }] }));
    const r = await get("https://farhand.test/downloads/latest.dmg?src=site", { redirect: "manual" });
    expect(r.status).toBe(302);
    expect(r.headers.get("location")).toBe("/downloads/Farhand-9.1.0.dmg?src=site");
    const junk = await get("https://farhand.test/downloads/latest.dmg?src=" + encodeURIComponent("x\r\nSet-Cookie: a=b"), { redirect: "manual" });
    expect(junk.headers.get("location")).toBe("/downloads/Farhand-9.1.0.dmg");
    expect((await get("https://farhand.test/downloads/latest.dmg", { redirect: "manual" })).headers.get("location")).toBe("/downloads/Farhand-9.1.0.dmg");
  });

  it("counts appcast GETs as update checks by Sparkle's app version and country", async () => {
    await E.UPDATES!.put("appcast.xml", "<rss/>");
    await E.UPDATES!.delete("downloads/releases.json");
    resetAnalyticsCaches();
    const v = `7.${Math.floor(Math.random() * 1000)}.${Math.floor(Math.random() * 1000)}`;
    const ua = { "User-Agent": `Farhand/${v} Sparkle/2.10.1` };
    const before = await counterValue("update_check", "unknown|JP");
    expect((await get("https://farhand.test/appcast.xml", { headers: ua, cf: { country: "JP" } })).status).toBe(200);
    expect((await get("https://farhand.test/appcast.xml", { headers: ua, cf: { country: "JP" } })).status).toBe(200);
    expect((await get("https://farhand.test/appcast.xml", { method: "HEAD", headers: ua, cf: { country: "JP" } })).status).toBe(200);
    expect((await get("https://farhand.test/appcast.xml", { headers: { "User-Agent": "curl/8" }, cf: { country: "JP" } })).status).toBe(200);
    expect(await counterValue("update_check", `${v}|JP`)).toBe(2);
    expect(await counterValue("update_check", "unknown|JP")).toBe(before + 1);
  });

  it("counts an Android version the Mac list doesn't have as a published build", async () => {
    await E.UPDATES!.put("downloads/releases.json", JSON.stringify({ releases: [{ version: "7.1.0", dmg: "Farhand.dmg" }] }));
    await E.UPDATES!.put("downloads/android.json", JSON.stringify({ releases: [{ version: "7.2.0", apk: "Farhand.apk" }] }));
    resetAnalyticsCaches();
    expect(await isUserBuild(E, "7.1.0")).toBe(true);
    expect(await isUserBuild(E, "7.2.0")).toBe(true);
    expect(await isUserBuild(E, "7.3.0")).toBe(false);
    // A broken Android list leaves the Mac's in force.
    await E.UPDATES!.put("downloads/android.json", "not json");
    resetAnalyticsCaches();
    expect(await isUserBuild(E, "7.1.0")).toBe(true);
    expect(await isUserBuild(E, "7.2.0")).toBe(false);
    await E.UPDATES!.delete("downloads/releases.json");
    await E.UPDATES!.delete("downloads/android.json");
    resetAnalyticsCaches();
  });

  it("keeps update-check keys to a closed set: released versions, else other or unknown (W3)", async () => {
    await E.UPDATES!.put("appcast.xml", "<rss/>");
    const tag = Math.floor(Math.random() * 1000);
    const released = `8.${tag}.1`;
    await E.UPDATES!.put("downloads/releases.json", JSON.stringify({ releases: [{ version: released, dmg: "Farhand.dmg" }] }));
    resetAnalyticsCaches();
    const cc = "KR";
    const check = (ua: string, country: unknown = cc) => get("https://farhand.test/appcast.xml", { headers: { "User-Agent": ua }, cf: { country } });
    const rowsBefore = (await DB.prepare(`SELECT COUNT(*) AS n FROM daily_counters WHERE metric = 'update_check'`).first<{ n: number }>())!.n;
    const [other0, unknown0] = [await counterValue("update_check", `other|${cc}`), await counterValue("update_check", `unknown|${cc}`)];
    await check(`Farhand/${released} Sparkle/2.10.1`);
    // Well-formed but never released: one shared bucket, however many are invented.
    for (let i = 0; i < 20; i++) await check(`Farhand/9.${tag}.${i} Sparkle/2.10.1`);
    // Not a version at all (the old pattern took digit runs of any length).
    for (const junk of ["1".repeat(60), "1.2.3.4", "1.2.3456", "0.1.10-beta", "x"]) await check(`Farhand/${junk} Sparkle/2.10.1`);
    // A country that isn't a two-character code can't mint keys either.
    await check(`Farhand/${released} Sparkle/2.10.1`, "not-a-country");
    expect(await counterValue("update_check", `${released}|${cc}`)).toBe(1);
    expect(await counterValue("update_check", `other|${cc}`)).toBe(other0 + 20);
    expect(await counterValue("update_check", `unknown|${cc}`)).toBe(unknown0 + 5);
    const rowsAfter = (await DB.prepare(`SELECT COUNT(*) AS n FROM daily_counters WHERE metric = 'update_check'`).first<{ n: number }>())!.n;
    expect(rowsAfter - rowsBefore).toBeLessThanOrEqual(4); // released, other, unknown for KR, and released|XX
    await E.UPDATES!.delete("downloads/releases.json");
    resetAnalyticsCaches();
  });
});

// ---------------------------------------------------------------------------
// Admin
// ---------------------------------------------------------------------------

const TEAM = "farhand-test.cloudflareaccess.com";
const AUD = "aud-0123456789abcdef";

async function rsaKey() {
  return (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"],
  )) as CryptoKeyPair;
}

async function serveCerts(name: string, keys: Array<{ kid: string; pair: CryptoKeyPair }>) {
  const jwks = { keys: await Promise.all(keys.map(async (k) => ({ ...((await crypto.subtle.exportKey("jwk", k.pair.publicKey)) as JsonWebKey), kid: k.kid, alg: "RS256", use: "sig" }))) };
  const r = await fetch(`https://access.mock/set/${name}`, { method: "POST", body: JSON.stringify(jwks) });
  expect(r.status).toBe(200);
}

async function jwt(pair: CryptoKeyPair, kid: string, claims: Record<string, unknown>, alg = "RS256") {
  const enc = (o: unknown) => b64url(new TextEncoder().encode(JSON.stringify(o)));
  const h = enc({ alg, kid, typ: "JWT" });
  const p = enc(claims);
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", pair.privateKey, new TextEncoder().encode(`${h}.${p}`));
  return `${h}.${p}.${b64url(sig)}`;
}

async function adminSetup() {
  resetAccessCertCache();
  const name = crypto.randomUUID();
  const pair = await rsaKey();
  await serveCerts(name, [{ kid: "k1", pair }]);
  const cfg: Partial<Env> = { ACCESS_TEAM_DOMAIN: TEAM, ACCESS_AUD: AUD, ACCESS_CERTS_URL: `https://access.mock/certs/${name}` };
  const exp = Math.floor(Date.now() / 1000) + 600;
  const good = await jwt(pair, "k1", { aud: [AUD], iss: `https://${TEAM}`, exp, email: "owner@example.com", sub: "u1" });
  const call = (path: string, token: string | null, init: RequestInit = {}) => {
    const headers = new Headers(init.headers);
    if (token) headers.set("Cf-Access-Jwt-Assertion", token);
    headers.set("CF-Connecting-IP", "203.0.113.9");
    return get(`https://farhand.test${path}`, { ...init, headers }, cfg);
  };
  return { pair, cfg, exp, good, call };
}

describe("/admin", () => {
  it("is a 404 everywhere when Access isn't configured (fail closed)", async () => {
    for (const p of ["/admin", "/admin/", "/admin/app.js", "/admin/api/users", "/admin/api/blocks"]) {
      const r = await raw(`https://farhand.pmnotes.ai${p}`, { headers: { "Cf-Access-Jwt-Assertion": "x.y.z" } });
      expect(r.status, p).toBe(404);
      expect(r.headers.get("Access-Control-Allow-Origin"), `${p}: admin errors carry no CORS`).toBeNull();
    }
    expect((await raw("https://farhand.pmnotes.ai/admin/api/blocks", { method: "POST", body: "{}" })).status).toBe(404);
    // Half-configured is still closed.
    expect((await get("https://farhand.test/admin", {}, { ACCESS_TEAM_DOMAIN: TEAM, ACCESS_AUD: "" })).status).toBe(404);
  });

  it("serves the dashboard and API with a valid Access JWT, with a strict CSP and no CORS", async () => {
    const { call, good } = await adminSetup();
    const page = await call("/admin", good);
    expect(page.status).toBe(200);
    const csp = page.headers.get("Content-Security-Policy")!;
    expect(csp).toContain("script-src https://farhand.test/admin/app.js;");
    expect(csp).toContain("default-src 'none'");
    expect(csp).not.toContain("unsafe-inline");
    expect(await page.text()).toContain('<script src="/admin/app.js"></script>');
    expect((await call("/admin/app.js", good)).headers.get("content-type")).toContain("javascript");
    for (const s of ["whoami", "overview", "users", "funnel", "activity", "quality", "cost", "stability", "security", "blocks", "ae-quality"]) {
      const r = await call(`/admin/api/${s}`, good);
      expect(r.status, s).toBe(200);
      expect(r.headers.get("Access-Control-Allow-Origin"), s).toBeNull();
      await r.json();
    }
    const ae = (await (await call("/admin/api/ae-quality", good)).json()) as { available: boolean };
    expect(ae.available).toBe(false);
    expect(((await (await call("/admin/api/whoami", good)).json()) as { email: string }).email).toBe("owner@example.com");
    expect((await call("/admin/api/nope", good)).status).toBe(404);
  });

  it("overview tells the story: a headline, a verdict per area and its series", async () => {
    const { call, good } = await adminSetup();
    const o = (await (await call("/admin/api/overview", good)).json()) as {
      headline: string; days: number; verdicts: Array<{ key: string; status: string; value: string; detail: string }>;
      people: { daily: unknown[] }; funnel: { steps: Array<{ label: string; n: number; rate: number | null }> };
    };
    expect(o.days).toBe(7);
    expect(o.headline.length).toBeGreaterThan(10);
    expect(o.verdicts.map((v) => v.key)).toEqual(["growth", "quality", "stability", "updates", "cost", "security"]);
    for (const v of o.verdicts) expect(["good", "watch", "bad", "none"]).toContain(v.status);
    expect(o.funnel.steps.map((s) => s.label)[0]).toBe("Downloaded the Mac app");
    for (const s of o.funnel.steps) if (s.rate != null) expect(s.rate).toBeLessThanOrEqual(1);
  });

  it("overview counts sessions by route; the host's router reports move out of internet", async () => {
    const { call, good } = await adminSetup();
    const day = new Date().toISOString().slice(0, 10);
    const c = (key: string, v: number) => DB.prepare(`INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, 'sq_route', ?2, ?3)
      ON CONFLICT (day, metric, key) DO UPDATE SET value = value + excluded.value`).bind(day, key, v).run();
    await c("ipv6|cellular|client", 3);
    await c("internet|cellular|client", 4);
    await c("relay|cellular|client", 2);
    await c("router|cellular|host", 3);       // the host knows 3 of the 4 "internet" ones used its mapped port
    await c("internet|cellular|host", 1);     // host-side reports other than router are ignored
    const o = (await (await call("/admin/api/overview", good)).json()) as { quality: { routes: Record<string, number> } };
    expect(o.quality.routes).toEqual({ ipv6: 3, internet: 1, relay: 2, router: 3 });
  });

  it("rejects missing, forged, expired and mis-addressed tokens", async () => {
    const { call, pair, exp } = await adminSetup();
    const other = await rsaKey();
    const base = { aud: [AUD], iss: `https://${TEAM}`, exp, email: "owner@example.com" };
    const bad = {
      none: null,
      garbage: "not.a.jwt",
      wrongAud: await jwt(pair, "k1", { ...base, aud: ["someone-else"] }),
      stringAudWrong: await jwt(pair, "k1", { ...base, aud: "someone-else" }),
      wrongIss: await jwt(pair, "k1", { ...base, iss: "https://evil.cloudflareaccess.com" }),
      expired: await jwt(pair, "k1", { ...base, exp: Math.floor(Date.now() / 1000) - 5 }),
      noExp: await jwt(pair, "k1", { aud: [AUD], iss: `https://${TEAM}` }),
      future: await jwt(pair, "k1", { ...base, nbf: Math.floor(Date.now() / 1000) + 3600 }),
      forged: await jwt(other, "k1", base),
      unknownKid: await jwt(pair, "k9", base),
      hs256: await jwt(pair, "k1", base, "HS256"),
    };
    for (const [name, token] of Object.entries(bad)) {
      expect((await call("/admin/api/users", token)).status, name).toBe(403);
      expect((await call("/admin", token)).status, name).toBe(403);
    }
    // A string aud that matches is fine.
    expect((await call("/admin/api/users", await jwt(pair, "k1", { ...base, aud: AUD }))).status).toBe(200);
  });

  it("adds and removes blocks only from the same origin, and logs the change", async () => {
    const { call, good } = await adminSetup();
    const ip = randomIp();
    const body = JSON.stringify({ kind: "ip", value: ip, reason: "test", hours: 1 });
    const json = { "Content-Type": "application/json" };
    expect((await call("/admin/api/blocks", good, { method: "POST", body, headers: json })).status).toBe(403);
    expect((await call("/admin/api/blocks", good, { method: "POST", body, headers: { ...json, Origin: "https://evil.example" } })).status).toBe(403);
    expect((await call("/admin/api/blocks", good, { method: "POST", body, headers: { ...json, Origin: "https://farhand.test", "Sec-Fetch-Site": "cross-site" } })).status).toBe(403);
    expect((await call("/admin/api/blocks", null, { method: "POST", body, headers: { ...json, Origin: "https://farhand.test" } })).status).toBe(403);
    expect((await call("/admin/api/blocks", good, { method: "POST", body: JSON.stringify({ kind: "ip", value: "not-an-ip" }), headers: { ...json, Origin: "https://farhand.test" } })).status).toBe(400);
    // The body is read through the bounded reader (W6): over 4 KiB is refused, also chunked.
    const big = new TextEncoder().encode(JSON.stringify({ kind: "ip", value: ip, reason: "x".repeat(5000) }));
    const chunked = new ReadableStream<Uint8Array>({ start(c) { c.enqueue(big); c.close(); } });
    // @ts-expect-error: Workers' RequestInit needs duplex for a streamed body
    expect((await call("/admin/api/blocks", good, { method: "POST", body: chunked, duplex: "half", headers: { ...json, Origin: "https://farhand.test" } })).status).toBe(413);
    const add = await call("/admin/api/blocks", good, { method: "POST", body, headers: { ...json, Origin: "https://farhand.test" } });
    expect(add.status).toBe(201);
    const { id, until } = (await add.json()) as { id: number; until: number };
    expect(until).toBeGreaterThan(Date.now() + 3500_000);
    const blocked = await worker.fetch(new Request("https://farhand.test/api/v1/health", { headers: { "CF-Connecting-IP": ip } }), E);
    expect(blocked.status).toBe(403);
    const log = await DB.prepare(`SELECT event, detail FROM security_events WHERE event = 'admin_block_add' AND detail LIKE ?1`).bind(`ip:${ip}%`).first<{ detail: string }>();
    expect(log?.detail).toContain("by owner@example.com");
    const sec = (await (await call(`/admin/api/security?event=admin_block_add&ip=203.0.113.9`, good)).json()) as { events: Array<{ event: string }> };
    expect(sec.events.length).toBeGreaterThan(0);
    expect(sec.events.every((e) => e.event === "admin_block_add")).toBe(true);
    expect((await call(`/admin/api/blocks/${id}`, good, { method: "DELETE" })).status).toBe(403);
    expect((await call(`/admin/api/blocks/${id}`, good, { method: "DELETE", headers: { Origin: "https://farhand.test" } })).status).toBe(200);
    resetBlockCache();
    expect((await worker.fetch(new Request("https://farhand.test/api/v1/health", { headers: { "CF-Connecting-IP": ip } }), E)).status).toBe(200);
  });

  it("computes approximate percentiles and TURN pace from the counters", async () => {
    const { call, good } = await adminSetup();
    const day = utcDay(Date.now());
    // Use a unique path value so other tests' data can't interfere.
    const ins = (metric: string, key: string, value: number) =>
      DB.prepare(`INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, ?2, ?3, ?4) ON CONFLICT DO UPDATE SET value = value + ?4`).bind(day, metric, key, value).run();
    await ins("h_first_frame_ms", "zz-test|250", 90);
    await ins("h_first_frame_ms", "zz-test|1000", 6);
    await ins("h_first_frame_ms", "zz-test|inf", 4);
    const q = (await (await call("/admin/api/quality", good)).json()) as { first_frame_ms: Record<string, { p50: unknown; p95: unknown; n: number }> };
    expect(q.first_frame_ms["zz-test"]).toEqual({ p50: 250, p95: 1000, n: 100 });
    await ins("h_first_frame_ms", "zz-test2|inf", 10);
    const q2 = (await (await call("/admin/api/quality", good)).json()) as typeof q;
    expect(q2.first_frame_ms["zz-test2"]!.p95).toBe(">10000");
    const c = (await (await call("/admin/api/cost", good)).json()) as { mtd_gb: number; free_gb: number };
    expect(c.free_gb).toBe(1000);
    expect(c.mtd_gb).toBeGreaterThanOrEqual(0);
  });
});

// ---------------------------------------------------------------------------
// Alerts
// ---------------------------------------------------------------------------

describe("alerts", () => {
  it("are a no-op without the email binding or addresses", async () => {
    expect(await runAlerts(E, Date.now(), [{ ip: "198.51.100.1", failures: 99 }])).toEqual([]);
    const fake = { send: async () => { throw new Error("must not send"); } } as unknown as SendEmail;
    expect(await runAlerts({ ...E, ALERT_EMAIL: fake, ALERT_FROM: "a@x.test" } as Env, Date.now(), [{ ip: "198.51.100.1", failures: 99 }])).toEqual([]);
    // The cron runs fine without it.
    await worker.scheduled!({ scheduledTime: Date.now(), cron: "17 * * * *", noRetry() {} } as ScheduledController, E);
  });

  it("composes a valid plain-text MIME message", () => {
    const raw = composeMime({ from: "alerts@farhand.test", to: "me@example.com", subject: "Daily ✓ summary", text: "Line one\nLine two ✓\n", date: new Date(Date.UTC(2026, 10, 27, 6, 17)), messageId: "id1@farhand.test" });
    const [head, body] = raw.split("\r\n\r\n") as [string, string];
    expect(head.split("\r\n")).toEqual([
      "From: Farhand <alerts@farhand.test>",
      "To: <me@example.com>",
      `Subject: =?UTF-8?B?${btoa(String.fromCharCode(...new TextEncoder().encode("Daily ✓ summary")))}?=`,
      "Date: Fri, 27 Nov 2026 06:17:00 +0000",
      "Message-ID: <id1@farhand.test>",
      "MIME-Version: 1.0",
      "Content-Type: text/plain; charset=utf-8",
      "Content-Transfer-Encoding: base64",
      "Auto-Submitted: auto-generated",
    ]);
    const decoded = new TextDecoder().decode(Uint8Array.from(atob(body.replace(/\r\n/g, "")), (c) => c.charCodeAt(0)));
    expect(decoded).toBe("Line one\nLine two ✓\n");
    expect(body.split("\r\n").every((l) => l.length <= 76)).toBe(true);
    expect(composeMime({ from: "a@b.test", to: "c@d.test", subject: "x\r\nBcc: evil@x.test", text: "", date: new Date() })).not.toContain("\r\nBcc:");
  });

  it("sends immediate alerts once per day and the summary at 06 UTC through the binding", async () => {
    const sent: Array<{ from: string; to: string; raw: string }> = [];
    const fake = { send: async (m: unknown) => { sent.push(m as { from: string; to: string; raw: string }); return { messageId: "x" }; } } as unknown as SendEmail;
    const factory: MessageFactory = (from, to, raw) => ({ from, to, raw }) as unknown as EmailMessage;
    const alertEnv = { ...E, ALERT_EMAIL: fake, ALERT_FROM: "alerts@farhand.test", ALERT_TO: "me@example.com" } as Env;
    // Pin the clock to 06:30 UTC on a day no other test writes to.
    const at = Date.UTC(2031, 0, 15, SUMMARY_HOUR_UTC, 30);
    const day = utcDay(at);
    // TURN on pace for far more than 1 TB this month, and a pairing-failure spike from one ASN.
    await DB.prepare(`INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, 'sq_relayed_bytes', 'client', ?2)`).bind(day, 900e9).run();
    await DB.batch(Array.from({ length: ALERT.pairFailuresPerAsn + 1 }, (_, i) =>
      DB.prepare(`INSERT INTO security_events (ts, ip, asn, country, event, outcome) VALUES (?1, ?2, 64777, 'XX', 'pair_failed', 'rejected')`).bind(at - 60_000 - i, `192.0.2.${i}`)));
    const keys = await runAlerts(alertEnv, at, [{ ip: "198.51.100.7", failures: 42 }], factory);
    expect(keys).toEqual(expect.arrayContaining(["turn_pace", "pair_fail_asn:64777", "auto_block:198.51.100.7", "daily_summary"]));
    expect(sent.every((m) => m.from === "alerts@farhand.test" && m.to === "me@example.com")).toBe(true);
    const decode = (raw: string) => new TextDecoder().decode(Uint8Array.from(atob(raw.split("\r\n\r\n")[1]!.replace(/\r\n/g, "")), (c) => c.charCodeAt(0)));
    const summary = sent.find((m) => m.raw.includes("Subject: Farhand daily summary"))!;
    expect(decode(summary.raw)).toContain("TURN:");
    expect(decode(summary.raw)).toContain("Active devices:");
    const block = sent.find((m) => m.raw.includes("Auto-blocked 198.51.100.7"))!;
    expect(block.raw).toContain("Subject: [Farhand alert] Auto-blocked 198.51.100.7 for 24 h");
    expect(decode(block.raw)).toContain("42 forged sign-ins or guessed pairing invites");
    // Same day, same conditions: nothing new.
    const again = await runAlerts(alertEnv, at + 3600_000, [{ ip: "198.51.100.7", failures: 50 }], factory);
    expect(again).toEqual([]);
    // Next day the summary goes out again.
    expect(await runAlerts(alertEnv, at + 86_400_000, [], factory)).toContain("daily_summary");
  });

  it("flags a new version crashing more than its predecessor and a jump in relayed share", async () => {
    const at = Date.UTC(2032, 2, 10, 12, 0);
    const day = utcDay(at);
    const ins = (aid: string, d: string, version: string) => DB.prepare(`INSERT OR IGNORE INTO device_days (aid, day, platform, country, version) VALUES (?1, ?2, 'mac', 'RO', ?3)`).bind(aid, d, version).run();
    for (let i = 0; i < 10; i++) { await ins(`old${i}`, day, "88.1.0"); await ins(`new${i}`, day, "88.2.0"); }
    const crash = (version: string) => DB.prepare(`INSERT INTO crash_reports (ts, kind, version) VALUES (?1, 'crash', ?2)`).bind(at - 3600_000, version).run();
    for (let i = 0; i < 4; i++) await crash("88.2.0");
    await crash("88.1.0");
    const c = (d: string, key: string, v: number) => DB.prepare(`INSERT INTO daily_counters (day, metric, key, value) VALUES (?1, 'sq_sessions', ?2, ?3)`).bind(d, key, v).run();
    for (let i = 1; i <= 7; i++) await c(utcDay(at - i * 86_400_000), "screen|direct|wifi|client", 20);
    for (let i = 1; i <= 7; i++) await c(utcDay(at - i * 86_400_000), "screen|relayed|wifi|client", 2);
    await c(day, "screen|direct|wifi|client", 6);
    await c(day, "screen|relayed|wifi|client", 6);
    const alerts = await checkAlerts(DB, at, []);
    const keys = alerts.map((a) => a.key);
    expect(keys).toContain("crash_rate:88.2.0");
    expect(keys).toContain("relayed_share");
    expect(alerts.find((a) => a.key === "crash_rate:88.2.0")!.body).toContain("88.1.0");
  });
});

describe("overview versions", () => {
  it("counts a device that updated during the week once, at its newest version", async () => {
    const at = Date.UTC(2033, 5, 10, 12, 0);
    const ins = (aid: string, d: number, version: string) => DB.prepare(`INSERT OR IGNORE INTO device_days (aid, day, platform, country, version) VALUES (?1, ?2, 'android', 'RO', ?3)`)
      .bind(aid, utcDay(at - d * 86_400_000), version).run();
    await ins("upd1", 3, "91.1.0"); await ins("upd1", 1, "91.2.0");
    await ins("upd2", 2, "91.1.0"); await ins("upd2", 0, "91.2.0");
    await ins("stay", 1, "91.1.0");
    const o = await overview(E, at);
    const rows = o.versions.rows.filter((r) => r.platform === "android");
    expect(rows).toEqual([{ platform: "android", version: "91.2.0", n: 2 }, { platform: "android", version: "91.1.0", n: 1 }]);
  });
});

describe("website analytics beacon", () => {
  const ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit Mobile/15E148";
  const hit = (body: unknown, headers: Record<string, string> = { "User-Agent": ua }) =>
    get("https://farhand.test/api/v1/web/hit", { method: "POST", body: JSON.stringify(body), headers, cf: { country: "RO" } });

  it("counts page views by closed sets and clicks from an allowlist; drops bots and junk", async () => {
    const before = await counterValue("web_view", "/android/|google|phone|RO");
    expect((await hit({ p: "/android/", r: "https://www.google.com/search?q=x" })).status).toBe(204);
    expect(await counterValue("web_view", "/android/|google|phone|RO")).toBe(before + 1);
    await hit({ p: "/evil/" + Math.random(), r: "https://example.org/secret?token=1" });
    expect(await counterValue("web_view", "other|other|phone|RO")).toBeGreaterThan(0);
    await hit({ p: "/", e: "download_mac" });
    expect(await counterValue("web_click", "download_mac|/|RO")).toBe(1);
    await hit({ p: "/", e: "made_up_" + Math.random() });
    await hit({ p: "/", r: "" }, { "User-Agent": "Googlebot/2.1" });
    expect((await DB.prepare(`SELECT COUNT(*) AS n FROM daily_counters WHERE metric LIKE 'web_%' AND key LIKE '%made_up%'`).first<{ n: number }>())?.n).toBe(0);
    expect(await counterValue("web_view", "/|direct|desktop|RO")).toBe(0);
    expect((await hit("not json{")).status).toBe(204);
  });
});
