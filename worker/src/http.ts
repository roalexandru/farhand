export class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message?: string,
    /** Extra response headers, e.g. Retry-After or Allow. */
    readonly headers: Record<string, string> = {},
  ) {
    super(message ?? code);
  }
}

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Authorization, Content-Type",
  "Access-Control-Max-Age": "86400",
};

export function json(body: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...CORS, ...headers },
  });
}

export function errorResponse(e: unknown): Response {
  if (e instanceof HttpError) return json({ error: e.code, message: e.message }, e.status, e.headers);
  console.error("unhandled", e);
  return json({ error: "internal", message: "Internal error" }, 500);
}

/**
 * Baseline headers for every non-WebSocket response (F-36). Nothing the Worker serves
 * is meant to run script, be framed, or be content-sniffed, and no URL (the /pair
 * invite in particular) should leak through Referer. Pages that need more (inline
 * style on /pair) set their own Content-Security-Policy, which wins.
 */
export const SECURITY_HEADERS: Readonly<Record<string, string>> = {
  "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
  "X-Frame-Options": "DENY",
  "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
};

/** The same response without CORS headers (/admin never carries them). */
export function withoutCors(res: Response): Response {
  const headers = new Headers(res.headers);
  for (const k of Object.keys(CORS)) headers.delete(k);
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

/** Adds SECURITY_HEADERS that the response doesn't already set. WebSocket upgrades pass through. */
export function withSecurityHeaders(res: Response): Response {
  if (res.status === 101 || res.webSocket) return res;
  const headers = new Headers(res.headers);
  for (const [k, v] of Object.entries(SECURITY_HEADERS)) if (!headers.has(k)) headers.set(k, v);
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

/** 405 with an Allow header. */
export function methodNotAllowed(allowed: readonly string[]): HttpError {
  return new HttpError(405, "method_not_allowed", "Method not allowed", { Allow: allowed.join(", ") });
}

export function preflight(): Response {
  return new Response(null, { status: 204, headers: CORS });
}

/**
 * A JSON object body of at most `maxBytes` (bytes, not characters: a chunked body has no
 * Content-Length, and multibyte text is up to 3 bytes per UTF-16 unit). Anything but an
 * object (null, an array, a number) is a 400, so handlers can read fields without a 500.
 */
export async function readJson<T extends object = Record<string, unknown>>(req: Request, maxBytes = 16 * 1024): Promise<T> {
  const len = Number(req.headers.get("Content-Length") ?? "0");
  if (len > maxBytes) throw new HttpError(413, "too_large");
  const buf = await req.arrayBuffer();
  if (buf.byteLength > maxBytes) throw new HttpError(413, "too_large");
  let value: unknown;
  try {
    value = JSON.parse(new TextDecoder().decode(buf) || "{}");
  } catch {
    throw new HttpError(400, "bad_json");
  }
  if (typeof value !== "object" || value === null || Array.isArray(value)) throw new HttpError(400, "bad_json", "expected a JSON object");
  return value as T;
}

export function str(v: unknown, field: string, max = 256): string {
  if (typeof v !== "string" || v.length > max) throw new HttpError(400, "bad_request", `${field} must be a string`);
  return v;
}
