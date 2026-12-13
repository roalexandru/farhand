// Static assets for /admin: plain HTML, CSS and vanilla JS, no third parties. The page's
// CSP allows only /admin/app.js and /admin/app.css. Data is rendered with textContent
// (never innerHTML), and styles computed at runtime go through element.style (CSSOM),
// which a CSP without 'unsafe-inline' still permits.
//
// The page reads as a story, top to bottom: a one-sentence summary, a verdict per area
// (on track / watch / needs attention / no data yet), then one section per question:
// who uses it, where people get stuck, how they use it, how good connections are,
// releases and stability, security. Most numbers come from /admin/api/overview.
// Colours follow site/assets/styles.css.

export const ADMIN_HTML = `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer">
<meta name="robots" content="noindex"><title>Farhand admin</title><link rel="stylesheet" href="/admin/app.css"></head>
<body>
<header><div class="brand"><strong>Farhand</strong><span>admin</span></div>
<nav id="nav"></nav><div id="who" class="who"></div></header>
<main>
<section id="summary" class="hero"><div class="body"><p class="loading">Loading…</p></div></section>
<section id="people"><h2>Who uses Farhand</h2><div class="body"></div></section>
<section id="funnel"><h2>Where new users get stuck <small>last 30 days</small></h2><div class="body"></div></section>
<section id="web"><h2>Website <small>last 30 days</small></h2><div class="body"></div></section>
<section id="usage"><h2>How they use it</h2><div class="body"></div></section>
<section id="quality"><h2>Connection quality <small>last 30 days, as seen by the viewer</small></h2><div class="body"></div></section>
<section id="releases"><h2>Releases and stability</h2><div class="body"></div></section>
<section id="security"><h2>Security</h2><div class="body"></div></section>
<footer id="notes"></footer>
</main>
<script src="/admin/app.js"></script>
</body></html>`;

export const ADMIN_CSS = `:root{--bg:#0B0D10;--surface:#13161B;--raised:#1B1F25;--stroke:rgba(255,255,255,.07);--stroke-2:rgba(255,255,255,.13);
--accent:#2DD4BF;--accent-2:#7DD3FC;--amber:#F5A524;--red:#F87171;--green:#4ADE80;--text:rgba(255,255,255,.94);--text-2:rgba(255,255,255,.66);--text-3:rgba(255,255,255,.42);
--font:-apple-system,BlinkMacSystemFont,"SF Pro Text","Inter","Segoe UI",Roboto,sans-serif;--mono:ui-monospace,"SF Mono",Menlo,monospace;color-scheme:dark}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:14px/1.5 var(--font);-webkit-font-smoothing:antialiased}
header{position:sticky;top:0;z-index:5;display:flex;gap:20px;align-items:center;padding:10px 24px;background:rgba(11,13,16,.9);border-bottom:1px solid var(--stroke);backdrop-filter:blur(10px)}
.brand strong{font-size:15px}.brand span{color:var(--text-3);margin-left:6px}
nav{display:flex;gap:2px;flex-wrap:wrap;flex:1}nav a{color:var(--text-2);text-decoration:none;padding:4px 10px;border-radius:999px;font-size:13px}nav a:hover{background:var(--raised);color:var(--text)}
.who{color:var(--text-3);font-size:12px;text-align:right}
main{max-width:1180px;margin:0 auto;padding:20px 24px 80px}
section{margin:0 0 44px}h2{font-size:19px;letter-spacing:-.01em;margin:0 0 4px}h2 small{font-size:13px;font-weight:400;color:var(--text-3);margin-left:8px}
h3{font-size:12px;margin:0 0 10px;color:var(--text-3);text-transform:uppercase;letter-spacing:.07em;font-weight:600}
.lede{color:var(--text-2);margin:0 0 16px;max-width:760px}
.card{background:var(--surface);border:1px solid var(--stroke);border-radius:14px;padding:16px 18px}
.row{display:grid;gap:14px;grid-template-columns:repeat(auto-fit,minmax(320px,1fr))}.row.three{grid-template-columns:repeat(auto-fit,minmax(260px,1fr))}
.hero{padding:22px 0 8px}.hero .when{color:var(--text-3);font-size:12px;text-transform:uppercase;letter-spacing:.08em;margin:0 0 8px}
.hero .headline{font-size:24px;line-height:1.35;letter-spacing:-.015em;margin:0 0 22px;max-width:900px;font-weight:600}
.verdicts{display:grid;gap:12px;grid-template-columns:repeat(auto-fill,minmax(250px,1fr))}
.verdict{background:var(--surface);border:1px solid var(--stroke);border-left:3px solid var(--text-3);border-radius:12px;padding:12px 14px;text-decoration:none;color:inherit;display:block}
.verdict:hover{border-color:var(--stroke-2)}.verdict .top{display:flex;justify-content:space-between;align-items:center;margin-bottom:4px}
.verdict .t{font-size:12px;color:var(--text-2);font-weight:600;text-transform:uppercase;letter-spacing:.06em}
.verdict .v{font-size:20px;font-weight:650;letter-spacing:-.01em;margin:2px 0}.verdict .d{color:var(--text-2);font-size:12.5px}
.pill{font-size:11px;font-weight:600;padding:1px 8px;border-radius:999px;background:var(--raised);color:var(--text-2)}
.s-good{border-left-color:var(--green)}.s-good .pill{background:rgba(74,222,128,.14);color:var(--green)}
.s-watch{border-left-color:var(--amber)}.s-watch .pill{background:rgba(245,165,36,.15);color:var(--amber)}
.s-bad{border-left-color:var(--red)}.s-bad .pill{background:rgba(248,113,113,.15);color:var(--red)}
.s-none .pill{color:var(--text-3)}
.big{display:flex;gap:28px;flex-wrap:wrap;margin:4px 0 14px}.big div b{display:block;font-size:28px;font-weight:650;letter-spacing:-.02em;font-variant-numeric:tabular-nums}
.big div span{color:var(--text-2);font-size:12.5px}
.chart{display:flex;align-items:flex-end;gap:3px;height:120px;border-bottom:1px solid var(--stroke-2);position:relative}
.chart .col{flex:1;display:flex;flex-direction:column-reverse;height:100%;min-width:4px}.chart .col:hover{background:rgba(255,255,255,.03)}
.chart .seg{background:var(--accent);border-radius:2px 2px 0 0}.chart .seg.b{background:var(--accent-2)}.chart .seg.c{background:var(--amber)}
.chart .max{position:absolute;top:-2px;left:0;font-size:11px;color:var(--text-3)}
.axis{display:flex;justify-content:space-between;color:var(--text-3);font-size:11px;margin-top:4px}
.legend{display:flex;gap:14px;font-size:12px;color:var(--text-2);margin:0 0 8px}.legend i{display:inline-block;width:9px;height:9px;border-radius:2px;margin-right:5px;background:var(--accent)}
.legend i.b{background:var(--accent-2)}.legend i.c{background:var(--amber)}
.steps{display:flex;flex-direction:column;gap:8px}.step{display:grid;grid-template-columns:230px 1fr 56px 150px;gap:12px;align-items:center}
.step .l{color:var(--text)}.step .l small{display:block;color:var(--text-3);font-size:11px}.step .track{background:var(--raised);border-radius:6px;height:22px;overflow:hidden}
.step .fill{background:var(--accent);height:100%;border-radius:6px;min-width:2px}.step.worst .fill{background:var(--amber)}.step .n{text-align:right;font-weight:650;font-variant-numeric:tabular-nums}
.step .r{color:var(--text-2);font-size:12.5px;font-variant-numeric:tabular-nums}.step.worst .r{color:var(--amber);font-weight:600}.step.zero .l{color:var(--text-3)}
.metrics{display:flex;flex-direction:column}.metric{display:grid;grid-template-columns:1fr auto auto;gap:14px;align-items:baseline;padding:10px 0;border-bottom:1px solid var(--stroke)}
.metric:last-child{border-bottom:0}.metric .k{color:var(--text)}.metric .k small{display:block;color:var(--text-3);font-size:12px}.metric .val{font-size:17px;font-weight:650;font-variant-numeric:tabular-nums}
.dot{width:8px;height:8px;border-radius:50%;display:inline-block;background:var(--text-3)}.dot.good{background:var(--green)}.dot.watch{background:var(--amber)}.dot.bad{background:var(--red)}
.list{display:flex;flex-direction:column;gap:6px}.li{display:grid;grid-template-columns:1fr 120px 40px;gap:10px;align-items:center;font-size:13px}
.li .bar{background:var(--raised);height:8px;border-radius:4px;overflow:hidden}.li .bar div{background:var(--accent-2);height:100%}.li .c{text-align:right;color:var(--text-2);font-variant-numeric:tabular-nums}
.empty{color:var(--text-3);font-size:13px;padding:14px 0}.note{color:var(--text-2);font-size:12.5px;margin:10px 0 0}.note.warn{color:var(--amber)}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums;font-size:13px}th,td{text-align:left;padding:6px 8px;border-bottom:1px solid var(--stroke);vertical-align:top}
th{color:var(--text-3);font-weight:600;font-size:11.5px;text-transform:uppercase;letter-spacing:.05em;white-space:nowrap}td.num,th.num{text-align:right}.scroll{max-height:460px;overflow:auto}
.tag{font-size:11px;padding:1px 6px;border-radius:5px;background:rgba(45,212,191,.14);color:var(--accent);margin-left:6px}
.ev-bad{color:var(--red)}.ev-warn{color:var(--amber)}.ev-ok{color:var(--text-2)}
details{margin-top:14px}details>summary{cursor:pointer;color:var(--accent-2);font-size:13px;list-style:none}details>summary::before{content:"▸ ";color:var(--text-3)}details[open]>summary::before{content:"▾ "}
form.inline{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin:10px 0}input,select,button{font:inherit;font-size:13px;color:var(--text);background:var(--raised);border:1px solid var(--stroke-2);border-radius:7px;padding:5px 9px}
button{cursor:pointer}button.primary{background:var(--accent);color:#062421;border-color:transparent;font-weight:600}button.danger{color:var(--red)}
code,pre{font-family:var(--mono);font-size:11.5px}pre{white-space:pre-wrap;margin:4px 0;color:var(--text-2)}a{color:var(--accent-2)}
footer{color:var(--text-3);font-size:12px;border-top:1px solid var(--stroke);padding-top:16px}footer p{margin:4px 0}.err{color:var(--red)}.gap{margin-top:14px}
@media (max-width:700px){.step{grid-template-columns:1fr 54px 70px}.step .track{display:none}header{flex-wrap:wrap}.hero .headline{font-size:20px}}`;

// Plain ES2017, no template literals (this file embeds it in one).
export const ADMIN_JS = String.raw`(function () {
"use strict";
var NAV = [["summary", "Summary"], ["people", "Users"], ["funnel", "Onboarding"], ["web", "Website"], ["usage", "Usage"], ["quality", "Quality"], ["releases", "Releases"], ["security", "Security"]];
var STATUS_LABEL = { good: "On track", watch: "Watch", bad: "Needs attention", none: "No data yet" };
var SECTION_OF = { growth: "people", quality: "quality", stability: "releases", updates: "releases", cost: "quality", security: "security" };
var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

function el(tag, attrs) {
  var n = document.createElement(tag);
  if (attrs) for (var k in attrs) {
    if (k === "text") n.textContent = attrs[k];
    else if (k === "cls") n.className = attrs[k];
    else if (k === "on") for (var ev in attrs.on) n.addEventListener(ev, attrs.on[ev]);
    else n.setAttribute(k, attrs[k]);
  }
  for (var i = 2; i < arguments.length; i++) add(n, arguments[i]);
  return n;
}
function add(n, c) {
  if (c == null || c === false) return;
  if (Array.isArray(c)) { c.forEach(function (x) { add(n, x); }); return; }
  n.appendChild(typeof c === "object" ? c : document.createTextNode(String(c)));
}
function body(id) { var b = document.querySelector("#" + id + " .body"); b.textContent = ""; return b; }
function num(v) { return v == null ? "n/a" : Number(v).toLocaleString("en", { maximumFractionDigits: v < 10 && v % 1 ? 1 : 0 }); }
function pct(v) { return v == null ? "n/a" : Math.round(v * 100) + "%"; }
function plural(n, one, many) { return num(n) + " " + (n === 1 ? one : (many || one + "s")); }
function day(s) { var p = s.split("-"); return MONTHS[Number(p[1]) - 1] + " " + Number(p[2]); }
function msLabel(q, over, unit) {
  if (over) return "slower than the top bucket";
  if (q == null) return "n/a";
  if (unit === "fps") return q + " fps";
  return q >= 1000 ? "≤ " + (q / 1000) + " s" : "≤ " + q + " ms";
}
function api(path, opts) {
  return fetch("/admin/api/" + path, Object.assign({ credentials: "same-origin", headers: { "Accept": "application/json" } }, opts || {}))
    .then(function (r) { return r.json().then(function (j) { if (!r.ok) throw new Error((j && (j.message || j.error)) || r.status); return j; }); });
}
function empty(text) { return el("p", { cls: "empty", text: text }); }
function lastDays(n, to) {
  var out = [], t = Date.parse(to + "T00:00:00Z");
  for (var i = n - 1; i >= 0; i--) out.push(new Date(t - i * 86400000).toISOString().slice(0, 10));
  return out;
}
/** Stacked daily bars. series: [{cls, label, get(day) -> number}] */
function bars(days, series, unit) {
  var totals = days.map(function (d) { return series.reduce(function (s, x) { return s + x.get(d); }, 0); });
  var max = Math.max.apply(null, totals.concat([1]));
  var chart = el("div", { cls: "chart" }, el("span", { cls: "max", text: num(max) + (unit ? " " + unit : "") }));
  days.forEach(function (d, i) {
    var col = el("div", { cls: "col", title: day(d) + ": " + series.map(function (x) { return x.label + " " + num(x.get(d)); }).join(", ") });
    series.forEach(function (x) {
      var v = x.get(d);
      if (!v) return;
      var seg = el("div", { cls: "seg " + (x.cls || "") });
      seg.style.height = (100 * v / max) + "%";
      col.appendChild(seg);
    });
    chart.appendChild(col);
  });
  return el("div", null,
    series.length > 1 ? el("div", { cls: "legend" }, series.map(function (x) { return el("span", null, el("i", { cls: x.cls || "" }), x.label); })) : null,
    chart, el("div", { cls: "axis" }, el("span", { text: day(days[0]) }), el("span", { text: day(days[days.length - 1]) })));
}
function list(rows, labelOf, valueOf) {
  var max = Math.max.apply(null, rows.map(valueOf).concat([1]));
  return el("div", { cls: "list" }, rows.map(function (r) {
    var fill = el("div"); fill.style.width = (100 * valueOf(r) / max) + "%";
    return el("div", { cls: "li" }, el("span", { text: labelOf(r) }), el("div", { cls: "bar" }, fill), el("span", { cls: "c", text: num(valueOf(r)) }));
  }));
}
function table(cols, rows) {
  return el("table", null,
    el("thead", null, el("tr", null, cols.map(function (c) { return el("th", { cls: c.num ? "num" : "", text: c.label }); }))),
    el("tbody", null, rows.map(function (r) {
      return el("tr", null, cols.map(function (c) {
        var v = c.get ? c.get(r) : r[c.key];
        var td = el("td", { cls: (c.num ? "num " : "") + (c.cls ? c.cls(r) : "") });
        if (v instanceof Node) td.appendChild(v); else td.textContent = c.num ? num(v) : (v == null ? "" : String(v));
        return td;
      }));
    })));
}
var ROUTE_ORDER = [["lan", "local"], ["ipv6", "IPv6"], ["router", "router"], ["internet", "internet"], ["relay", "relay"]];
function routeLabel(r) {
  var parts = ROUTE_ORDER.filter(function (x) { return r[x[0]]; }).map(function (x) { return x[1] + " " + r[x[0]]; });
  return parts.length ? parts.join(" · ") : "n/a";
}

function metric(label, sub, value, status) {
  return el("div", { cls: "metric" }, el("div", { cls: "k" }, label, sub ? el("small", { text: sub }) : null),
    el("span", { cls: "val", text: value }), el("span", { cls: "dot " + (status || ""), title: STATUS_LABEL[status || "none"] }));
}
function nice(s) { s = String(s || "").replace(/_/g, " "); return s.charAt(0).toUpperCase() + s.slice(1); }

// ---------------- summary ----------------
function summary(o) {
  var b = body("summary");
  b.appendChild(el("p", { cls: "when", text: "Last " + o.days + " days · " + day(o.from) + " – " + day(o.to) }));
  b.appendChild(el("p", { cls: "headline", text: o.headline }));
  b.appendChild(el("div", { cls: "verdicts" }, o.verdicts.map(function (v) {
    return el("a", { cls: "verdict s-" + v.status, href: "#" + (SECTION_OF[v.key] || "summary") },
      el("div", { cls: "top" }, el("span", { cls: "t", text: v.title }), el("span", { cls: "pill", text: STATUS_LABEL[v.status] })),
      el("div", { cls: "v", text: v.value }), el("div", { cls: "d", text: v.detail }));
  })));
}

// ---------------- people ----------------
function people(o) {
  var b = body("people"), p = o.people;
  var r = p.retention;
  var back = r.cohort ? pct(r.back / r.cohort) + " came back" : "—";
  b.appendChild(el("p", { cls: "lede", text: p.active
    ? plural(p.active, "device") + " were active this week, " + (p.new ? p.new + " of them new" : "none of them new") + ". " +
      (r.cohort ? r.back + " of the " + plural(r.cohort, "device") + " first seen 8–30 days ago were active again this week." : "Too early to measure whether people come back: no device is older than a week yet.")
    : "No active devices this week." }));
  b.appendChild(el("div", { cls: "big" },
    el("div", null, el("b", { text: num(p.active) }), el("span", { text: "active this week" })),
    el("div", null, el("b", { text: num(p.mac) }), el("span", { text: "Macs" })),
    el("div", null, el("b", { text: num(p.ios) }), el("span", { text: "iPhones / iPads" })),
    el("div", null, el("b", { text: num(p.new) }), el("span", { text: "new" })),
    el("div", null, el("b", { text: back }), el("span", { text: "retention (8–30 day old devices)" }))));
  var days = lastDays(30, o.to);
  var by = {};
  p.daily.forEach(function (x) { var k = x.day + "|" + (x.platform === "ipados" ? "ios" : x.platform); by[k] = (by[k] || 0) + x.n; });
  b.appendChild(el("div", { cls: "row" },
    el("div", { cls: "card" }, el("h3", { text: "Active devices per day, 30 days" }),
      bars(days, [{ label: "Mac", get: function (d) { return by[d + "|mac"] || 0; } }, { cls: "b", label: "iPhone / iPad", get: function (d) { return by[d + "|ios"] || 0; } }])),
    el("div", { cls: "card" }, el("h3", { text: "Where they are, 30 days" }),
      o.countries.length ? list(o.countries, function (c) { return c.country || "unknown"; }, function (c) { return c.n; }) : empty("No devices yet."))));
}

// ---------------- funnel ----------------
function funnel(o) {
  var b = body("funnel"), f = o.funnel;
  var top = Math.max.apply(null, f.steps.map(function (s) { return s.n; }).concat([1]));
  b.appendChild(el("p", { cls: "lede", text: f.worst
    ? "The biggest drop is at “" + f.worst.label + "”: only " + pct(f.worst.rate) + " of people get past the step before it."
    : "Not enough people have gone through setup yet to see where they drop out." }));
  b.appendChild(el("div", { cls: "card" }, el("div", { cls: "steps" }, f.steps.map(function (s) {
    var fill = el("div", { cls: "fill" }); fill.style.width = (100 * s.n / top) + "%";
    var isWorst = f.worst && f.worst.label === s.label;
    return el("div", { cls: "step" + (isWorst ? " worst" : "") + (s.n === 0 ? " zero" : "") },
      el("div", { cls: "l" }, s.label, el("small", { text: s.source === "app" ? "reported by the Mac app" : s.source === "website" ? "DMG downloads" : "seen by the server" })),
      el("div", { cls: "track" }, fill), el("div", { cls: "n", text: num(s.n) }),
      el("div", { cls: "r", text: s.unmeasured ? "not measured yet*" : s.rate != null ? pct(s.rate) + " of previous" : s.exceeds ? "more than previous*" : "" }));
  }))));
  var notes = [];
  if (f.inconsistent) notes.push("* Steps come from different places. The Mac app reports its own steps only from 0.1.2 on, and Macs installed from a local build never download a DMG, so early on a later step can be larger than the one before it, and some steps read 0 only because nobody has gone through them on 0.1.2 yet.");
  if (f.pair_failed) notes.push(plural(f.pair_failed, "pairing attempt") + " failed in the same period.");
  notes.forEach(function (t) { b.appendChild(el("p", { cls: "note", text: t })); });
}

// ---------------- website ----------------
function web(o) {
  var b = body("web"), w = o.web;
  if (!w.views) { b.appendChild(empty("No page views counted yet. They appear once the site with the new analytics beacon is deployed.")); return; }
  var clickN = w.clicks.reduce(function (a, c) { return a + c.n; }, 0);
  b.appendChild(el("p", { cls: "lede", text: plural(w.views, "page view") + " and " + plural(clickN, "button click") + ". Bots, and visitors who block scripts, aren't counted." }));
  var lab = function (r) { return nice(r.key); };
  b.appendChild(el("div", { cls: "row" },
    el("div", { cls: "card" }, el("h3", { text: "Pages" }), list(w.pages, function (r) { return r.key; }, function (r) { return r.n; })),
    el("div", { cls: "card" }, el("h3", { text: "Where visitors came from" }), list(w.sources, lab, function (r) { return r.n; }))));
  b.appendChild(el("div", { cls: "row" },
    el("div", { cls: "card" }, el("h3", { text: "Clicks" }), w.clicks.length ? list(w.clicks, lab, function (r) { return r.n; }) : empty("None yet.")),
    el("div", { cls: "card" }, el("h3", { text: "Devices" }), list(w.devices, lab, function (r) { return r.n; })),
    el("div", { cls: "card" }, el("h3", { text: "Countries" }), list(w.countries, function (r) { return r.key; }, function (r) { return r.n; }))));
}

// ---------------- usage ----------------
function usage(o) {
  var b = body("usage"), s = o.sessions;
  var delta = s.prev ? Math.round(100 * (s.count - s.prev) / s.prev) : null;
  b.appendChild(el("p", { cls: "lede", text: s.count
    ? plural(s.count, "session") + " this week" + (delta != null ? " (" + (delta >= 0 ? "+" : "") + delta + "% vs last week)" : "") + ": " +
      s.screen + " screen, " + s.terminal + " terminal" + (s.avg_minutes != null ? ", " + (s.avg_minutes < 1 ? "under a minute" : Math.round(s.avg_minutes) + " minutes") + " on average." : ".")
    : "No sessions this week." }));
  var days = lastDays(30, o.to), by = {};
  s.daily.forEach(function (x) { by[x.day] = x; });
  var hours = s.by_local_hour, anyHour = hours.some(function (h) { return h > 0; });
  var hourChart = null;
  if (anyHour) {
    var max = Math.max.apply(null, hours.concat([1]));
    hourChart = el("div", null, el("div", { cls: "chart" }, el("span", { cls: "max", text: num(max) }), hours.map(function (h, i) {
      var col = el("div", { cls: "col", title: i + ":00 — " + plural(h, "session") });
      if (h) { var seg = el("div", { cls: "seg b" }); seg.style.height = (100 * h / max) + "%"; col.appendChild(seg); }
      return col;
    })), el("div", { cls: "axis" }, el("span", { text: "0:00" }), el("span", { text: "12:00" }), el("span", { text: "23:00" })));
  }
  b.appendChild(el("div", { cls: "row" },
    el("div", { cls: "card" }, el("h3", { text: "Sessions per day, 30 days" }),
      s.daily.length ? bars(days, [{ label: "Screen", get: function (d) { return by[d] ? by[d].screen : 0; } }, { cls: "c", label: "Terminal", get: function (d) { return by[d] ? by[d].terminal : 0; } }]) : empty("No sessions in 30 days.")),
    el("div", { cls: "card" }, el("h3", { text: "Time of day (viewer's local time)" }),
      hourChart || empty("Arrives with session reports from apps on 0.1.2+."))));
  b.appendChild(el("div", { cls: "card gap" }, el("h3", { text: "Features used, 30 days" }),
    o.features.length ? list(o.features.slice(0, 10), function (f) { return nice(f.name); }, function (f) { return f.n; }) : empty("No feature use reported yet.")));
}

// ---------------- quality ----------------
function quality(o, ae) {
  var b = body("quality"), q = o.quality, t = o.targets;
  if (!q.reports) {
    b.appendChild(el("p", { cls: "lede", text: "No session reports yet. Apps on 0.1.2 and later report first frame, latency, frame rate and the network path when a session ends." }));
  } else {
    b.appendChild(el("p", { cls: "lede", text: plural(q.reports, "session report") + ". " + (q.relayed_share != null ? pct(1 - q.relayed_share) + " of sessions connected directly; " + pct(q.relayed_share) + " went through the TURN relay." : "") }));
  }
  var ff = q.first_frame, rtt = q.rtt, fps = q.fps, rec = q.recovery;
  var st = function (n, bad) { return n ? (bad ? "watch" : "good") : "none"; };
  b.appendChild(el("div", { cls: "row" },
    el("div", { cls: "card" }, el("h3", { text: "Against the targets" }), el("div", { cls: "metrics" },
      metric("Time to first frame (p95)", "target under 2 s on Wi-Fi, 3 s on 5G · median " + msLabel(ff.p50, ff.p50Over), ff.n ? msLabel(ff.p95, ff.p95Over) : "n/a", st(ff.n, ff.p95Over || ff.p95 > t.firstFrameP95Ms)),
      metric("Round-trip latency (median)", "target under 100 ms", rtt.n ? msLabel(rtt.p50, rtt.p50Over) : "n/a", st(rtt.n, rtt.p50Over || rtt.p50 > t.rttP50Ms)),
      metric("Frame rate (median)", "target 30 fps or more; an idle screen sends fewer frames", fps.n ? msLabel(fps.p50, false, "fps") : "n/a", st(fps.n, fps.p50 != null && fps.p50 < t.fpsP50)),
      metric("Wi-Fi ↔ cellular recovery (p95)", "target under 5 s, never a black frame", rec.n ? msLabel(rec.p95, rec.p95Over) : "n/a", rec.n ? (rec.p95Over || rec.p95 > t.recoveryP95Ms || q.black_frames ? "watch" : "good") : "none"))),
    el("div", { cls: "card" }, el("h3", { text: "Network and cost" }), el("div", { cls: "metrics" },
      metric("Direct vs relayed", q.direct + " direct · " + q.relayed + " relayed", q.relayed_share == null ? "n/a" : pct(q.relayed_share) + " relayed", q.relayed_share == null ? "none" : "good"),
      metric("How sessions connected", "fallback order: local network, IPv6, router, internet, relay", routeLabel(q.routes || {}), Object.keys(q.routes || {}).length ? "good" : "none"),
      metric("Networks", Object.keys(q.network).map(function (k) { return nice(k) + " " + q.network[k]; }).join(" · ") || "none reported", "", Object.keys(q.network).length ? "good" : "none"),
      metric("TURN this month", "projected " + num(o.cost.projected_gb) + " GB of " + num(o.cost.free_gb) + " GB free", num(o.cost.mtd_gb) + " GB", o.cost.pace_share >= t.turnPaceBad ? "bad" : o.cost.pace_share >= t.turnPaceWatch ? "watch" : "good"),
      metric("TURN credentials issued", "every session asks; relaying happens only when direct fails", num(q.ice.turn), "good")))));
  var pic = q.picture;
  if (pic && pic.reports) {
    var u = pic.unused, l = pic.loss, perSession = pic.freezes / pic.reports;
    var byPlat = Object.keys(pic.unused_by_platform || {}).map(function (k) { var x = pic.unused_by_platform[k]; return nice(k) + " ≤ " + (x.p50 == null ? "n/a" : x.p50 + "%"); }).join(" · ");
    var counts = function (o) { return Object.keys(o).sort(function (a, c) { return o[c] - o[a]; }).map(function (k) { return nice(k) + " " + o[k]; }).join(" · ") || "none reported"; };
    b.appendChild(el("div", { cls: "row" },
      el("div", { cls: "card" }, el("h3", { text: "Picture (screen sessions)" }), el("div", { cls: "metrics" },
        metric("Screen left empty (median)", "black bars with the whole picture fitted · " + (byPlat || "by platform n/a"), u.n ? (u.p50 == null ? "over 45%" : "≤ " + u.p50 + "%") : "n/a", u.n ? (u.p50 == null || u.p50 > 10 ? "watch" : "good") : "none"),
        metric("Resolution asked for", "the viewer's choice for the Mac's display", counts(pic.resolution), "good"),
        metric("Freezes", num(pic.freezes) + " in " + plural(pic.reports, "session") + " · " + num(pic.freeze_s) + " s frozen", num(perSession) + " per session", perSession > 1 ? "watch" : "good"),
        metric("Packet loss (median)", "received video packets lost", l.n ? (l.p50 == null ? "over 10%" : "≤ " + l.p50 + "%") : "n/a", l.n ? (l.p50 == null || l.p50 > 2 ? "watch" : "good") : "none"),
        metric("Encoder held back by", "host reports: what limited quality most", counts(pic.limited), "good")))));
  }
  b.appendChild(el("p", { cls: "note", text: "Percentiles are bucket upper bounds (≤). " + (ae && ae.available && !ae.error ? "Exact values are in Analytics Engine." : "Exact percentiles need an Analytics Engine API token (docs/setup.md §1c, optional).") }));
}

// ---------------- releases ----------------
function releases(o) {
  var b = body("releases"), v = o.versions, s = o.stability;
  b.appendChild(el("p", { cls: "lede", text: (v.latest_mac ? "The latest Mac release is " + v.latest_mac + "; " + v.mac_on_latest + " of " + plural(v.mac_devices, "active Mac") + " run it. " : "") +
    (s.crashes || s.hangs ? plural(s.crashes, "crash", "crashes") + " and " + plural(s.hangs, "hang") + " this week." : "No crashes or hangs reported this week.") }));
  var crashOf = {};
  s.by_version.forEach(function (r) { var k = r.platform + "|" + r.version; crashOf[k] = crashOf[k] || { crash: 0, hang: 0 }; crashOf[k][r.kind] = (crashOf[k][r.kind] || 0) + r.n; });
  b.appendChild(el("div", { cls: "row" },
    el("div", { cls: "card" }, el("h3", { text: "Versions in use this week" }), v.rows.length ? table([
      { label: "Platform", get: function (r) { return r.platform === "mac" ? "Mac" : r.platform === "ios" ? "iPhone" : nice(r.platform); } },
      { label: "Version", get: function (r) { return el("span", null, r.version || "unknown", r.platform === "mac" && r.version === v.latest_mac ? el("span", { cls: "tag", text: "latest" }) : null); } },
      { label: "Devices", key: "n", num: true },
      { label: "Crashes", num: true, get: function (r) { var c = crashOf[r.platform + "|" + r.version]; return c ? c.crash : 0; } },
      { label: "Hangs", num: true, get: function (r) { var c = crashOf[r.platform + "|" + r.version]; return c ? c.hang : 0; } }], v.rows) : empty("No active devices.")),
    el("div", { cls: "card" }, el("h3", { text: "App errors this week" }), s.errors.length ? list(s.errors, function (e) { return nice(e.code); }, function (e) { return e.n; }) : empty("No errors reported."))));
  var det = el("details", null, el("summary", { text: "Recent crash and hang reports" }));
  det.addEventListener("toggle", function once() {
    det.removeEventListener("toggle", once);
    var box = el("div", { text: "Loading…" }); det.appendChild(box);
    api("stability").then(function (d) {
      box.textContent = "";
      if (!d.recent.length) { box.appendChild(empty("None yet.")); return; }
      box.appendChild(el("div", { cls: "scroll" }, table([
        { label: "When (UTC)", get: function (r) { return new Date(r.ts).toISOString().replace("T", " ").slice(0, 16); } },
        { label: "Kind", key: "kind" }, { label: "Version", get: function (r) { return r.platform + " " + r.version + (r.build ? " (" + r.build + ")" : ""); } },
        { label: "OS", key: "os" }, { label: "Exception", get: function (r) { return [r.exception_type, r.signal, r.termination_reason].filter(Boolean).join(" · "); } },
        { label: "Top frames", get: function (r) { return r.frames ? el("pre", { text: String(r.frames).split("\n").slice(0, 6).join("\n") }) : ""; } }], d.recent)));
    }).catch(function (e) { box.textContent = ""; box.appendChild(el("p", { cls: "err", text: e.message })); });
  });
  b.appendChild(det);
}

// ---------------- security ----------------
var EVENT_LABEL = {
  auth_failed: ["Sign-in failed", "ev-warn"], rate_limited: ["Rate limited", "ev-warn"], device_registered: ["New device", "ev-ok"],
  pair_failed: ["Pairing failed", "ev-warn"], pair_completed: ["Paired", "ev-ok"], revoke: ["Device revoked", "ev-ok"],
  revoked_retry: ["Revoked device retried", "ev-bad"], apple_link: ["Apple ID linked", "ev-ok"], device_deleted: ["Device deleted", "ev-ok"], blocked: ["Blocked request", "ev-bad"],
  auto_block: ["Auto-blocked", "ev-bad"], admin_block_add: ["Block added", "ev-ok"], admin_block_remove: ["Block removed", "ev-ok"]
};
var secFilter = { ip: "", asn: "", device: "", event: "" };
function security(o) {
  var b = body("security"), s = o.security;
  var fails = s.auth_failed_24h + s.pair_failed_24h;
  var parts = [];
  parts.push(fails ? plural(fails, "failed sign-in or pairing attempt") + " in the last 24 hours" : "No failed sign-ins or pairings in the last 24 hours");
  if (s.top_ip_24h) parts.push("the noisiest address made " + plural(s.top_ip_24h.n, "attempt") + " (AS" + (s.top_ip_24h.asn || "?") + ", " + (s.top_ip_24h.country || "?") + ")");
  b.appendChild(el("p", { cls: "lede", text: parts.join("; ") + ". " + (s.auto_blocks_24h ? plural(s.auto_blocks_24h, "address was", "addresses were") + " blocked automatically." : "Nothing was blocked automatically.") + " This log keeps full IP addresses for 30 days and only serves abuse prevention." }));
  b.appendChild(el("div", { cls: "big" },
    el("div", null, el("b", { text: num(s.registrations_7d) }), el("span", { text: "new devices (7 d, test runs excluded)" })),
    el("div", null, el("b", { text: num(s.pairings_7d) }), el("span", { text: "pairings (7 d)" })),
    el("div", null, el("b", { text: num(fails) }), el("span", { text: "failures (24 h)" })),
    el("div", null, el("b", { text: num(s.revoked_retry_7d) }), el("span", { text: "revoked devices retrying (7 d)" })),
    el("div", null, el("b", { text: num(s.active_blocks) }), el("span", { text: "active blocks" }))));
  var logBox = el("div"), blockBox = el("div");
  var d1 = el("details", null, el("summary", { text: "Security log" }), logBox);
  var d2 = el("details", null, el("summary", { text: "Blocked networks" }), blockBox);
  d1.addEventListener("toggle", function () { if (d1.open) loadLog(logBox); });
  d2.addEventListener("toggle", function () { if (d2.open) loadBlocks(blockBox); });
  b.appendChild(d1); b.appendChild(d2);
}
function short(id) { return id ? String(id).slice(0, 8) + "…" : ""; }
function loadLog(box) {
  box.textContent = "";
  var inputs = {};
  var form = el("form", { cls: "inline" }, ["ip", "asn", "device"].map(function (k) {
    inputs[k] = el("input", { placeholder: k === "device" ? "device id" : k.toUpperCase(), value: secFilter[k], size: k === "device" ? 30 : 16 }); return inputs[k];
  }), (inputs.event = el("select", null, [""].concat(Object.keys(EVENT_LABEL)).map(function (e) { var o = el("option", { value: e, text: e ? EVENT_LABEL[e][0] : "Any event" }); if (e === secFilter.event) o.selected = true; return o; }))),
  el("button", { cls: "primary", type: "submit", text: "Filter" }), el("button", { type: "button", text: "Clear", on: { click: function () { secFilter = { ip: "", asn: "", device: "", event: "" }; loadLog(box); } } }));
  form.addEventListener("submit", function (e) { e.preventDefault(); Object.keys(inputs).forEach(function (k) { secFilter[k] = inputs[k].value.trim(); }); loadLog(box); });
  box.appendChild(form);
  var q = Object.keys(secFilter).filter(function (k) { return secFilter[k]; }).map(function (k) { return k + "=" + encodeURIComponent(secFilter[k]); }).join("&");
  var out = el("div", { text: "Loading…" }); box.appendChild(out);
  var by = function (k, v, text) { return el("a", { href: "#security", text: text || String(v), title: String(v), on: { click: function (e) { e.preventDefault(); secFilter[k] = String(v); loadLog(box); } } }); };
  api("security" + (q ? "?" + q : "")).then(function (d) {
    out.textContent = "";
    if (!d.events.length) { out.appendChild(empty("No events match.")); return; }
    out.appendChild(el("div", { cls: "scroll" }, table([
      { label: "When (UTC)", get: function (r) { return new Date(r.ts).toISOString().replace("T", " ").slice(5, 19); } },
      { label: "Event", cls: function (r) { return (EVENT_LABEL[r.event] || [0, ""])[1]; }, get: function (r) { return by("event", r.event, (EVENT_LABEL[r.event] || [r.event])[0]); } },
      { label: "Device", get: function (r) { return r.device_id ? by("device", r.device_id, short(r.device_id)) : ""; } },
      { label: "From", get: function (r) { return el("span", null, by("ip", r.ip, r.ip.length > 22 ? r.ip.slice(0, 20) + "…" : r.ip), " ", r.asn != null ? by("asn", r.asn, "AS" + r.asn) : "", " ", r.country || ""); } },
      { label: "Detail", get: function (r) { return [r.outcome, r.detail].filter(Boolean).join(" · ").replace(/[0-9a-f]{32}/g, function (h) { return h.slice(0, 8) + "…"; }); } }], d.events)));
  }).catch(function (e) { out.textContent = ""; out.appendChild(el("p", { cls: "err", text: e.message })); });
}
function loadBlocks(box) {
  box.textContent = "Loading…";
  api("blocks").then(function (rows) {
    box.textContent = "";
    var kind = el("select", null, [["ip", "IP address"], ["cidr", "IP range"], ["asn", "Network (ASN)"]].map(function (k) { return el("option", { value: k[0], text: k[1] }); }));
    var value = el("input", { placeholder: "1.2.3.4, 2001:db8::/32 or 64500", size: 26 });
    var reason = el("input", { placeholder: "reason", size: 18 });
    var hours = el("input", { placeholder: "hours (blank = permanent)", size: 20, inputmode: "numeric" });
    var msg = el("span", { cls: "note" });
    var form = el("form", { cls: "inline" }, kind, value, reason, hours, el("button", { cls: "primary", type: "submit", text: "Block" }), msg);
    form.addEventListener("submit", function (e) {
      e.preventDefault();
      var h = Number(hours.value);
      api("blocks", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ kind: kind.value, value: value.value.trim(), reason: reason.value.trim(), hours: hours.value && h > 0 ? h : null }) })
        .then(function () { loadBlocks(box); }).catch(function (err) { msg.textContent = "Failed: " + err.message; });
    });
    box.appendChild(form);
    if (!rows.length) { box.appendChild(empty("Nothing is blocked.")); return; }
    var now = Date.now();
    box.appendChild(table([{ label: "Kind", key: "kind" }, { label: "Value", key: "value" }, { label: "Reason", key: "reason" },
      { label: "Until", get: function (r) { return r.until == null ? "permanent" : (r.until < now ? "expired " : "") + new Date(r.until).toISOString().replace("T", " ").slice(0, 16); } },
      { label: "Auto", get: function (r) { return r.auto ? "yes" : ""; } },
      { label: "", get: function (r) { return el("button", { cls: "danger", text: "Remove", on: { click: function () { api("blocks/" + r.id, { method: "DELETE" }).then(function () { loadBlocks(box); }).catch(function (err) { alert(err.message); }); } } }); } }], rows));
  }).catch(function (e) { box.textContent = ""; box.appendChild(el("p", { cls: "err", text: e.message })); });
}

// ---------------- boot ----------------
var nav = document.getElementById("nav");
NAV.forEach(function (n) { nav.appendChild(el("a", { href: "#" + n[0], text: n[1] })); });
api("whoami").then(function (who) {
  var flags = [];
  if (!who.salt) flags.push("TELEMETRY_SALT missing");
  if (!who.analytics_engine) flags.push("no Analytics Engine");
  if (!who.alerts) flags.push("email alerts not set up");
  document.getElementById("who").textContent = who.email + (flags.length ? " · " + flags.join(" · ") : "");
  return Promise.all([api("overview"), who.ae_sql ? api("ae-quality").catch(function () { return null; }) : Promise.resolve(null)]);
}).then(function (r) {
  var o = r[0];
  [["summary", summary], ["people", people], ["funnel", funnel], ["web", web], ["usage", usage], ["quality", function (x) { quality(x, r[1]); }], ["releases", releases], ["security", security]].forEach(function (s) {
    try { s[1](o); } catch (e) { var b = body(s[0]); b.appendChild(el("p", { cls: "err", text: "Couldn't draw this section: " + e.message })); }
  });
  document.getElementById("notes").appendChild(el("div", null,
    el("p", { text: "Users are counted as devices (one Mac and one iPhone are two). Test runs and devices that turned off usage data are left out; server-side counts (pairings, sessions) still include devices that turned it off, without identifying them." }),
    el("p", { text: "Updated " + new Date(o.generated_at).toLocaleString() + ". Days are UTC." })));
}).catch(function (e) { var b = body("summary"); b.appendChild(el("p", { cls: "err", text: "Couldn't load the dashboard: " + e.message })); });
})();`;
