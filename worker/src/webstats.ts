// Anonymous website analytics. app.js sends one small beacon per page view (and per click on a
// download or store button); the counts go to daily_counters like every other anonymous total.
// No cookie, no IP address and no device ID is stored, and nothing is kept per visitor.
// Anyone can send these requests, so every part of a counter key comes from a closed set.
import { bumpCounters, counter, type ReqMeta } from "./analytics";
import type { Env } from "./env";
import { readBounded } from "./http";

const PAGES = new Set(["/", "/mac/", "/ios/", "/android/", "/support/", "/privacy/", "/releases/"]);
/** Buttons and links worth counting. */
export const WEB_EVENTS = new Set(["appstore", "download_mac", "download_android", "github", "support_issues"]);

const REFERRERS: ReadonlyArray<readonly [RegExp, string]> = [
  [/(^|\.)google\./, "google"],
  [/(^|\.)bing\.com$/, "bing"],
  [/(^|\.)duckduckgo\.com$/, "duckduckgo"],
  [/(^|\.)(kagi|brave|ecosia|yahoo|yandex|baidu)\./, "search"],
  [/(^|\.)(chatgpt|openai)\.com$/, "ai"],
  [/(^|\.)(claude|anthropic)\.(ai|com)$/, "ai"],
  [/(^|\.)(perplexity\.ai|gemini\.google\.com|copilot\.microsoft\.com|you\.com|phind\.com)$/, "ai"],
  [/(^|\.)(reddit\.com|redd\.it)$/, "reddit"],
  [/(^|\.)(news\.ycombinator\.com)$/, "hackernews"],
  [/(^|\.)(twitter\.com|x\.com|t\.co)$/, "x"],
  [/(^|\.)(linkedin\.com|lnkd\.in)$/, "linkedin"],
  [/(^|\.)(facebook\.com|fb\.com|instagram\.com|threads\.net|mastodon\.[a-z]+|bsky\.app|youtube\.com|youtu\.be)$/, "social"],
  [/(^|\.)github\.com$/, "github"],
  [/(^|\.)(apple\.com)$/, "apple"],
  [/(^|\.)(producthunt\.com|alternativeto\.net|slant\.co)$/, "directory"],
];

/** Where the visitor came from, as one of a fixed list of groups. The full referrer is never kept. */
export function referrerGroup(ref: unknown): string {
  if (typeof ref !== "string" || ref === "") return "direct";
  let host: string;
  try { host = new URL(ref).hostname.toLowerCase(); } catch { return "other"; }
  if (host === "farhand.pmnotes.ai") return "internal";
  return REFERRERS.find(([re]) => re.test(host))?.[1] ?? "other";
}

export function deviceClass(ua: string): string {
  if (/bot|crawl|spider|slurp|preview|headless|curl|wget|python|node-fetch|axios|go-http/i.test(ua)) return "bot";
  if (/iPad|Tablet/i.test(ua)) return "tablet";
  if (/iPhone|Android.+Mobile|Mobile/i.test(ua)) return "phone";
  return "desktop";
}

/** POST /api/v1/web/hit {p: "/path", r: "referrer URL", e?: "event"} → 204. */
export async function handleWebHit(env: Env, req: Request, meta: ReqMeta): Promise<Response> {
  let text: string;
  try { text = new TextDecoder().decode(await readBounded(req, 1024)); } catch { return new Response(null, { status: 204 }); }
  let b: { p?: unknown; r?: unknown; e?: unknown } = {};
  try { b = JSON.parse(text) as typeof b; } catch { return new Response(null, { status: 204 }); }
  const device = deviceClass(req.headers.get("User-Agent") ?? "");
  if (device === "bot") return new Response(null, { status: 204 });
  const country = /^[A-Z0-9]{2}$/.test(meta.country) ? meta.country : "XX";
  const page = typeof b.p === "string" && PAGES.has(b.p) ? b.p : "other";
  if (typeof b.e === "string") {
    if (WEB_EVENTS.has(b.e)) await bumpCounters(env.DB, [counter("web_click", `${b.e}|${page}|${country}`)]);
  } else {
    await bumpCounters(env.DB, [counter("web_view", `${page}|${referrerGroup(b.r)}|${device}|${country}`)]);
  }
  return new Response(null, { status: 204, headers: { "Cache-Control": "no-store" } });
}
