// Static assets for /admin: plain HTML, CSS and vanilla JS, no third parties. The page's
// CSP allows only /admin/app.js and /admin/app.css. Data is rendered with textContent
// (never innerHTML), and styles computed at runtime go through element.style (CSSOM),
// which a CSP without 'unsafe-inline' still permits.
// Colours follow site/assets/styles.css.

export const ADMIN_HTML = `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer">
<meta name="robots" content="noindex"><title>Farhand admin</title><link rel="stylesheet" href="/admin/app.css"></head>
<body>
<header><strong>Farhand</strong> <span class="dim">admin</span>
<nav id="nav"></nav><span id="who" class="dim"></span></header>
<main>
<section id="users"><h2>Users</h2><div class="body"></div></section>
<section id="funnel"><h2>Funnel <span class="dim">(30 days)</span></h2><div class="body"></div></section>
<section id="activity"><h2>Activity</h2><div class="body"></div></section>
<section id="quality"><h2>Quality <span class="dim">(7 days)</span></h2><div class="body"></div></section>
<section id="cost"><h2>Cost</h2><div class="body"></div></section>
<section id="stability"><h2>Stability</h2><div class="body"></div></section>
<section id="security"><h2>Security</h2><div class="body"></div></section>
</main>
<script src="/admin/app.js"></script>
</body></html>`;

export const ADMIN_CSS = `:root{--bg:#0B0D10;--surface:#16191E;--raised:#1E2228;--stroke:rgba(255,255,255,.08);--stroke-2:rgba(255,255,255,.14);
--accent:#2DD4BF;--accent-2:#7DD3FC;--amber:#F5A524;--red:#F87171;--text:rgba(255,255,255,.94);--text-2:rgba(255,255,255,.64);--text-3:rgba(255,255,255,.42);
--font:-apple-system,BlinkMacSystemFont,"SF Pro Text","Inter","Segoe UI",Roboto,sans-serif;--mono:ui-monospace,"SF Mono",Menlo,monospace;color-scheme:dark}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:13px/1.45 var(--font);-webkit-font-smoothing:antialiased}
header{position:sticky;top:0;z-index:5;display:flex;gap:16px;align-items:center;padding:10px 20px;background:rgba(11,13,16,.92);border-bottom:1px solid var(--stroke);backdrop-filter:blur(8px)}
header strong{font-size:15px}nav{display:flex;gap:4px;flex-wrap:wrap;flex:1}nav a{color:var(--text-2);text-decoration:none;padding:3px 9px;border-radius:999px}
nav a:hover{background:var(--raised);color:var(--text)}main{max-width:1280px;margin:0 auto;padding:16px 20px 60px}
section{background:var(--surface);border:1px solid var(--stroke);border-radius:14px;padding:14px 16px;margin:14px 0}
h2{font-size:15px;margin:0 0 10px}h3{font-size:12px;margin:14px 0 6px;color:var(--text-2);text-transform:uppercase;letter-spacing:.06em}
.dim{color:var(--text-3);font-weight:400}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:14px}
.tiles{display:flex;gap:10px;flex-wrap:wrap}.tile{background:var(--raised);border:1px solid var(--stroke);border-radius:10px;padding:8px 12px;min-width:120px}
.tile b{display:block;font-size:20px}.tile span{color:var(--text-2);font-size:12px}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}th,td{text-align:left;padding:4px 8px;border-bottom:1px solid var(--stroke);vertical-align:top}
th{color:var(--text-2);font-weight:600;font-size:12px;white-space:nowrap}td:first-child{white-space:nowrap}td.num,th.num{text-align:right}.scroll{max-height:420px;overflow:auto}
.chart{display:flex;align-items:flex-end;gap:2px;height:110px;padding:4px 0;border-bottom:1px solid var(--stroke-2)}
.chart .col{flex:1;display:flex;flex-direction:column-reverse;min-width:3px;height:100%}.chart .seg{background:var(--accent);border-radius:2px 2px 0 0}
.chart .seg.b{background:var(--accent-2)}.chart .seg.c{background:var(--amber)}.chart .seg.d{background:var(--text-3)}
.axis{display:flex;justify-content:space-between;color:var(--text-3);font-size:11px}
.legend{display:flex;gap:12px;font-size:11px;color:var(--text-2);margin:4px 0}.legend i{display:inline-block;width:9px;height:9px;border-radius:2px;margin-right:4px;background:var(--accent)}
.legend i.b{background:var(--accent-2)}.legend i.c{background:var(--amber)}.legend i.d{background:var(--text-3)}
.hbar{display:grid;grid-template-columns:200px 1fr 190px;gap:8px;align-items:center;margin:3px 0}.hbar .track{background:var(--raised);border-radius:4px;height:14px;overflow:hidden}
.hbar .fill{background:var(--accent);height:100%}.hbar .v{text-align:right;color:var(--text-2);font-variant-numeric:tabular-nums}
.cell{border-radius:4px;padding:2px 6px;text-align:right}.meter{background:var(--raised);border-radius:6px;height:12px;overflow:hidden;margin:6px 0}.meter div{height:100%;background:var(--accent)}
.meter.warn div{background:var(--amber)}.meter.bad div{background:var(--red)}
form.inline{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin:6px 0}input,select,button{font:inherit;color:var(--text);background:var(--raised);border:1px solid var(--stroke-2);border-radius:7px;padding:4px 8px}
button{cursor:pointer}button.primary{background:var(--accent);color:#062421;border-color:transparent;font-weight:600}button.danger{color:var(--red)}
code,pre{font-family:var(--mono);font-size:11.5px}pre{white-space:pre-wrap;margin:4px 0;color:var(--text-2)}details summary{cursor:pointer;color:var(--accent-2)}
.note{color:var(--text-2);margin:6px 0}.err{color:var(--red)}`;

// Plain ES2017, no template literals (this file embeds it in one).
export const ADMIN_JS = String.raw`(function () {
"use strict";
var SECTIONS = ["users", "funnel", "activity", "quality", "cost", "stability", "security"];
var PLATFORM_CLASS = { mac: "", ios: "b", ipados: "c" };

function el(tag, attrs) {
  var n = document.createElement(tag);
  if (attrs) for (var k in attrs) {
    if (k === "text") n.textContent = attrs[k];
    else if (k === "cls") n.className = attrs[k];
    else if (k === "on") for (var ev in attrs.on) n.addEventListener(ev, attrs.on[ev]);
    else n.setAttribute(k, attrs[k]);
  }
  for (var i = 2; i < arguments.length; i++) {
    var c = arguments[i];
    if (c == null || c === false) continue;
    if (Array.isArray(c)) c.forEach(function (x) { if (x != null) n.appendChild(typeof x === "object" ? x : document.createTextNode(String(x))); });
    else n.appendChild(typeof c === "object" ? c : document.createTextNode(String(c)));
  }
  return n;
}
function fmt(v, digits) {
  if (v == null) return "n/a";
  if (typeof v === "string") return v;
  if (!isFinite(v)) return "inf";
  var d = digits == null ? (Math.abs(v) < 10 && v % 1 ? 2 : 0) : digits;
  return v.toLocaleString(undefined, { maximumFractionDigits: d, minimumFractionDigits: 0 });
}
function pct(a, b) { return b ? Math.round(1000 * a / b) / 10 + "%" : "n/a"; }
function api(path, opts) {
  return fetch("/admin/api/" + path, Object.assign({ credentials: "same-origin", headers: { "Accept": "application/json" } }, opts || {}))
    .then(function (r) { return r.json().then(function (j) { if (!r.ok) throw new Error((j && j.error) || r.status); return j; }); });
}
function table(cols, rows) {
  var thead = el("thead", null, el("tr", null, cols.map(function (c) { return el("th", { cls: c.num ? "num" : "", text: c.label }); })));
  var tbody = el("tbody", null, rows.map(function (r) {
    return el("tr", null, cols.map(function (c) {
      var v = c.get ? c.get(r) : r[c.key];
      var td = el("td", { cls: c.num ? "num" : "" });
      if (v instanceof Node) td.appendChild(v); else td.textContent = c.num ? fmt(v) : (v == null ? "" : String(v));
      return td;
    }));
  }));
  return el("div", { cls: "scroll" }, el("table", null, thead, tbody));
}
function tiles(list) {
  return el("div", { cls: "tiles" }, list.map(function (t) { return el("div", { cls: "tile" }, el("b", { text: fmt(t[1]) }), el("span", { text: t[0] })); }));
}
// Stacked columns: days = [{label, parts: [{v, cls, name}]}]
function chart(days, legend) {
  var max = 0;
  days.forEach(function (d) { var s = 0; d.parts.forEach(function (p) { s += p.v; }); if (s > max) max = s; });
  var c = el("div", { cls: "chart" }, days.map(function (d) {
    var col = el("div", { cls: "col", title: d.label + ": " + d.parts.map(function (p) { return (p.name ? p.name + " " : "") + fmt(p.v); }).join(", ") });
    d.parts.forEach(function (p) { var s = el("div", { cls: "seg " + (p.cls || "") }); s.style.height = (max ? 100 * p.v / max : 0) + "%"; col.appendChild(s); });
    return col;
  }));
  var axis = el("div", { cls: "axis" }, el("span", { text: days.length ? days[0].label : "" }), el("span", { text: "max " + fmt(max) }), el("span", { text: days.length ? days[days.length - 1].label : "" }));
  var lg = legend ? el("div", { cls: "legend" }, legend.map(function (l) { return el("span", null, el("i", { cls: l[1] || "" }), l[0]); })) : null;
  return el("div", null, lg, c, axis);
}
function hbars(items, total) {
  var max = 0; items.forEach(function (i) { if (i.n > max) max = i.n; });
  return el("div", null, items.map(function (i) {
    var fill = el("div", { cls: "fill" }); fill.style.width = (max ? 100 * i.n / max : 0) + "%";
    return el("div", { cls: "hbar" }, el("span", { text: i.label }), el("div", { cls: "track" }, fill), el("span", { cls: "v", text: fmt(i.n) + (i.extra ? " " + i.extra : "") }));
  }));
}
function lastDays(n) {
  var out = [], now = Date.now();
  for (var i = n - 1; i >= 0; i--) out.push(new Date(now - i * 864e5).toISOString().slice(0, 10));
  return out;
}
function byDay(rows, keyFn, valFn) {
  var m = {};
  rows.forEach(function (r) { var d = m[r.day] || (m[r.day] = {}); var k = keyFn(r); d[k] = (d[k] || 0) + valFn(r); });
  return m;
}
function body(id) { var b = document.querySelector("#" + id + " .body"); b.textContent = ""; return b; }
function fail(id, e) { body(id).appendChild(el("p", { cls: "err", text: "Failed to load: " + e.message })); }

// ---------------- sections ----------------
function users(d) {
  var b = body("users");
  var sumP = function (rows) { var s = 0; rows.forEach(function (r) { s += r.n; }); return s; };
  var split = function (rows) { return rows.map(function (r) { return r.platform + " " + r.n; }).join(", "); };
  var today = new Date().toISOString().slice(0, 10);
  var dauToday = d.dau.filter(function (r) { return r.day === today; });
  b.appendChild(tiles([["DAU today (" + (split(dauToday) || "none") + ")", sumP(dauToday)], ["WAU (" + (split(d.wau) || "none") + ")", sumP(d.wau)], ["MAU (" + (split(d.mau) || "none") + ")", sumP(d.mau)]]));
  var platforms = ["mac", "ios", "ipados", "windows", "web", "unknown"];
  var dm = byDay(d.dau, function (r) { return r.platform; }, function (r) { return r.n; });
  var nm = byDay(d.new_devices, function (r) { return r.platform; }, function (r) { return r.n; });
  var days = lastDays(30);
  var mk = function (m) { return days.map(function (day) { return { label: day, parts: platforms.filter(function (p) { return (m[day] || {})[p]; }).map(function (p) { return { v: m[day][p], cls: PLATFORM_CLASS.hasOwnProperty(p) ? PLATFORM_CLASS[p] : "d", name: p }; }) }; }); };
  var legend = [["mac", ""], ["ios", "b"], ["other", "d"]];
  b.appendChild(el("div", { cls: "grid" },
    el("div", null, el("h3", { text: "Daily active devices" }), chart(mk(dm), legend)),
    el("div", null, el("h3", { text: "New devices per day" }), chart(mk(nm), legend))));
  b.appendChild(el("h3", { text: "Weekly cohorts: retention on day 1 / 7 / 30" }));
  var cell = function (n, e) {
    var s = el("span", { cls: "cell", text: e ? pct(n, e) : "" , title: n + " of " + e });
    if (e) s.style.background = "rgba(45,212,191," + (0.08 + 0.6 * n / e).toFixed(2) + ")";
    return s;
  };
  b.appendChild(table([
    { label: "Cohort (week of)", key: "week" }, { label: "Devices", key: "size", num: true },
    { label: "D1", get: function (r) { return cell(r.d1, r.e1); } }, { label: "D7", get: function (r) { return cell(r.d7, r.e7); } },
    { label: "D30", get: function (r) { return cell(r.d30, r.e30); } }], d.cohorts.slice().reverse()));
}

function funnel(d) {
  var b = body("funnel");
  b.appendChild(hbars(d.steps.map(function (s, i) {
    var prev = i ? d.steps[i - 1].n : 0;
    return { label: s.step, n: s.n, extra: i ? "(" + pct(s.n, prev) + " of prev)" : (s.site != null ? "(" + s.site + " from site)" : "") };
  })));
  b.appendChild(el("p", { cls: "note", text: "Onboarding skipped: " + d.skipped + ". Download counts DMG GETs; first launch and onboarding come from apps that share usage data; paired and first session are server-side." }));
}

function activity(d) {
  var b = body("activity");
  var hours = d.sessions_by_local_hour.map(function (n, h) { return { label: h + ":00", parts: [{ v: n }] }; });
  b.appendChild(el("div", { cls: "grid" },
    el("div", null, el("h3", { text: "Active devices by country (30 days)" }), table([{ label: "Country", key: "country" }, { label: "Devices", key: "n", num: true }], d.countries)),
    el("div", null, el("h3", { text: "Sessions by local hour (client reports, 30 days)" }), chart(hours),
      el("h3", { text: "Server-seen sessions per day" }), chart(d.server_sessions_per_day.map(function (r) { return { label: r.day, parts: [{ v: r.n }] }; }))),
    el("div", null, el("h3", { text: "Version adoption: active devices (7 days)" }), table([{ label: "Version", key: "version" }, { label: "Platform", key: "platform" }, { label: "Devices", key: "n", num: true }], d.versions_active_7d),
      el("h3", { text: "Sparkle update checks by version (7 days)" }), table([{ label: "Version", key: "version" }, { label: "Checks", key: "n", num: true }], d.update_checks_7d)),
    el("div", null, el("h3", { text: "Downloads by country (30 days)" }), table([{ label: "Country", key: "country" }, { label: "Downloads", key: "n", num: true }], d.downloads_by_country_30d))));
}

function quality(d, who) {
  var b = body("quality");
  var s = d.sessions;
  b.appendChild(tiles([["direct sessions (30 d)", s.direct], ["relayed sessions (30 d)", s.relayed], ["relayed share", s.share == null ? "n/a" : pct(s.relayed, s.direct + s.relayed)], ["ICE: TURN issued", d.ice.turn], ["ICE: STUN only", d.ice.stun]]));
  b.appendChild(el("h3", { text: "Client sessions per day: direct vs relayed" }));
  b.appendChild(chart(s.series.map(function (r) { return { label: r.day, parts: [{ v: r.direct, name: "direct" }, { v: r.relayed, cls: "c", name: "relayed" }, { v: r.other, cls: "d", name: "unknown" }] }; }), [["direct", ""], ["relayed", "c"], ["unknown", "d"]]));
  var rows = [];
  [["First frame (ms)", d.first_frame_ms], ["RTT p50 (ms)", d.rtt_p50_ms], ["fps p50", d.fps_p50]].forEach(function (m) {
    Object.keys(m[1]).sort().forEach(function (path) { var v = m[1][path]; rows.push({ metric: m[0], path: path, p50: v.p50, p95: v.p95, n: v.n }); });
  });
  b.appendChild(el("h3", { text: "Approximate percentiles from histograms (upper bucket bound)" }));
  b.appendChild(table([{ label: "Metric", key: "metric" }, { label: "Path", key: "path" }, { label: "p50", key: "p50", num: true }, { label: "p95", key: "p95", num: true }, { label: "Sessions", key: "n", num: true }], rows));
  b.appendChild(el("p", { cls: "note", text: "Network switch recovery: p50 " + fmt(d.recovery_ms.p50) + " ms, p95 " + fmt(d.recovery_ms.p95) + " ms over " + d.recovery_ms.n + " switches; black frames " + fmt(d.black_frames) + "." }));
  var ae = el("div");
  b.appendChild(el("h3", { text: "Exact percentiles (Analytics Engine SQL)" }));
  b.appendChild(ae);
  if (!who.ae_sql) { ae.appendChild(el("p", { cls: "note", text: "Not configured: set CF_ACCOUNT_ID and CF_ANALYTICS_TOKEN (Account Analytics: Read) as Worker secrets. The histogram figures above are approximate." })); return; }
  ae.appendChild(el("button", { text: "Query exact percentiles", on: { click: function () {
    ae.textContent = "Loading...";
    api("ae-quality").then(function (r) {
      ae.textContent = "";
      if (r.error) { ae.appendChild(el("p", { cls: "err", text: r.error })); return; }
      var out = [];
      ["first_frame_ms", "rtt_p50_ms", "fps_p50"].forEach(function (k) { (r[k] || []).forEach(function (x) { out.push({ metric: k, path: x.path, p50: Number(x.p50), p95: Number(x.p95), n: Number(x.n) }); }); });
      ae.appendChild(table([{ label: "Metric", key: "metric" }, { label: "Path", key: "path" }, { label: "p50", key: "p50", num: true }, { label: "p95", key: "p95", num: true }, { label: "Sessions (est.)", key: "n", num: true }], out));
    }).catch(function (e) { ae.textContent = ""; ae.appendChild(el("p", { cls: "err", text: e.message })); });
  } } }));
}

function cost(d) {
  var b = body("cost");
  var share = d.pace_share || 0;
  var meter = el("div", { cls: "meter" + (share > 1 ? " bad" : share > 0.8 ? " warn" : "") }, el("div"));
  meter.firstChild.style.width = Math.min(100, 100 * share) + "%";
  b.appendChild(tiles([["TURN GB this month", fmt(d.mtd_gb, 2)], ["projected GB this month", fmt(d.projected_gb, 1)], ["free allowance GB", d.free_gb]]));
  b.appendChild(meter);
  b.appendChild(el("p", { cls: "note", text: "Projected " + pct(d.projected_gb, d.free_gb) + " of the 1 TB/month TURN allowance. Relayed bytes as reported by the apps (each side reports its own relayed traffic)." }));
  b.appendChild(el("h3", { text: "TURN GB per day (30 days)" }));
  b.appendChild(chart(d.turn_gb_per_day.map(function (r) { return { label: r.day, parts: [{ v: r.gb, cls: "c" }] }; })));
}

function stability(d) {
  var b = body("stability");
  b.appendChild(el("h3", { text: "Crashes per version (7 days)" }));
  b.appendChild(table([{ label: "Version", key: "version" }, { label: "Crashes", key: "crashes", num: true }, { label: "Active devices", key: "active", num: true },
    { label: "Crashes / device", get: function (r) { return r.rate == null ? "n/a" : fmt(r.rate, 3); } }], d.per_version_7d));
  b.appendChild(el("h3", { text: "Recent diagnostics" }));
  b.appendChild(table([
    { label: "When", get: function (r) { return new Date(r.ts).toISOString().replace("T", " ").slice(0, 16); } },
    { label: "Kind", key: "kind" }, { label: "Version", get: function (r) { return r.version + (r.build != null ? " (" + r.build + ")" : ""); } },
    { label: "OS", key: "os" }, { label: "Exception", get: function (r) { return [r.exception_type, r.exception_code, r.signal].filter(Boolean).join(" / "); } },
    { label: "Details", get: function (r) { return el("details", null, el("summary", { text: r.termination_reason || "frames" }), el("pre", { text: r.frames || "(none)" })); } }], d.recent));
}

var secFilter = { ip: "", asn: "", device: "", event: "" };
var EVENTS = ["", "auth_failed", "rate_limited", "device_registered", "pair_failed", "pair_completed", "revoke", "revoked_retry", "apple_link", "blocked", "auto_block", "admin_block_add", "admin_block_remove"];
function security() {
  var b = body("security");
  var inputs = {};
  var form = el("form", { cls: "inline" }, ["ip", "asn", "device"].map(function (k) {
    inputs[k] = el("input", { placeholder: k, value: secFilter[k], size: k === "device" ? 34 : 18 }); return inputs[k];
  }), (inputs.event = el("select", null, EVENTS.map(function (e) { var o = el("option", { value: e, text: e || "any event" }); if (e === secFilter.event) o.selected = true; return o; }))),
  el("button", { cls: "primary", type: "submit", text: "Filter" }), el("button", { type: "button", text: "Clear", on: { click: function () { secFilter = { ip: "", asn: "", device: "", event: "" }; security(); } } }));
  form.addEventListener("submit", function (e) { e.preventDefault(); Object.keys(inputs).forEach(function (k) { secFilter[k] = inputs[k].value.trim(); }); security(); });
  b.appendChild(form);
  var q = Object.keys(secFilter).filter(function (k) { return secFilter[k]; }).map(function (k) { return k + "=" + encodeURIComponent(secFilter[k]); }).join("&");
  var evBox = el("div", { text: "Loading..." }), blockBox = el("div", { text: "Loading..." });
  b.appendChild(el("div", null, el("h3", { text: "Security log (newest first, 30-day retention)" }), evBox, el("h3", { text: "Blocked networks" }), blockBox));
  var filterBy = function (k, v) { return el("a", { href: "#security", text: v == null ? "" : String(v), on: { click: function (e) { e.preventDefault(); secFilter[k] = String(v); security(); } } }); };
  api("security" + (q ? "?" + q : "")).then(function (d) {
    evBox.textContent = "";
    evBox.appendChild(table([
      { label: "When (UTC)", get: function (r) { return new Date(r.ts).toISOString().replace("T", " ").slice(0, 19); } },
      { label: "Event", get: function (r) { return filterBy("event", r.event); } }, { label: "Outcome", key: "outcome" },
      { label: "IP", get: function (r) { return filterBy("ip", r.ip); } }, { label: "ASN", get: function (r) { return r.asn == null ? "" : filterBy("asn", r.asn); } },
      { label: "Country", key: "country" }, { label: "Device", get: function (r) { return r.device_id ? filterBy("device", r.device_id) : ""; } }, { label: "Detail", key: "detail" }], d.events));
    evBox.appendChild(el("h3", { text: "Noisiest IPs, last 24 h (failures, rate limits, blocks)" }));
    evBox.appendChild(table([{ label: "IP", get: function (r) { return filterBy("ip", r.ip); } }, { label: "ASN", key: "asn" }, { label: "Country", key: "country" }, { label: "Events", key: "n", num: true }], d.top_ips_24h));
  }).catch(function (e) { evBox.textContent = ""; evBox.appendChild(el("p", { cls: "err", text: e.message })); });
  loadBlocks(blockBox);
}
function loadBlocks(box) {
  api("blocks").then(function (rows) {
    box.textContent = "";
    var kind = el("select", null, ["ip", "cidr", "asn"].map(function (k) { return el("option", { value: k, text: k }); }));
    var value = el("input", { placeholder: "1.2.3.4, 2001:db8::/32 or 64500", size: 26 });
    var reason = el("input", { placeholder: "reason", size: 18 });
    var hours = el("input", { placeholder: "hours (blank = permanent)", size: 20, inputmode: "numeric" });
    var msg = el("span", { cls: "note" });
    var add = el("form", { cls: "inline" }, kind, value, reason, hours, el("button", { cls: "primary", type: "submit", text: "Block" }), msg);
    add.addEventListener("submit", function (e) {
      e.preventDefault();
      var h = Number(hours.value);
      api("blocks", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ kind: kind.value, value: value.value.trim(), reason: reason.value.trim(), hours: hours.value && h > 0 ? h : null }) })
        .then(function () { loadBlocks(box); }).catch(function (err) { msg.textContent = "Failed: " + err.message; });
    });
    box.appendChild(add);
    var now = Date.now();
    box.appendChild(table([{ label: "Kind", key: "kind" }, { label: "Value", key: "value" }, { label: "Reason", key: "reason" },
      { label: "Until", get: function (r) { return r.until == null ? "permanent" : (r.until < now ? "expired " : "") + new Date(r.until).toISOString().replace("T", " ").slice(0, 16); } },
      { label: "Auto", get: function (r) { return r.auto ? "yes" : ""; } },
      { label: "", get: function (r) { return el("button", { cls: "danger", text: "Remove", on: { click: function () { api("blocks/" + r.id, { method: "DELETE" }).then(function () { loadBlocks(box); }).catch(function (err) { alert(err.message); }); } } }); } }], rows));
  }).catch(function (e) { box.textContent = ""; box.appendChild(el("p", { cls: "err", text: e.message })); });
}

// ---------------- boot ----------------
var nav = document.getElementById("nav");
SECTIONS.forEach(function (s) { nav.appendChild(el("a", { href: "#" + s, text: s.charAt(0).toUpperCase() + s.slice(1) })); });
api("whoami").then(function (who) {
  var flags = [];
  if (!who.salt) flags.push("TELEMETRY_SALT missing: no per-device data");
  if (!who.analytics_engine) flags.push("no Analytics Engine binding");
  if (!who.alerts) flags.push("alerts off");
  document.getElementById("who").textContent = who.email + (flags.length ? " | " + flags.join(", ") : "");
  var render = { users: users, funnel: funnel, activity: activity, quality: function (d) { quality(d, who); }, cost: cost, stability: stability };
  Object.keys(render).forEach(function (s) { api(s).then(render[s]).catch(function (e) { fail(s, e); }); });
  security();
}).catch(function (e) { document.getElementById("who").textContent = "Not signed in: " + e.message; });
})();`;
