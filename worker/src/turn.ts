// Short-lived Cloudflare Realtime TURN credentials.
import type { Env } from "./env";

export interface IceServer {
  urls: string[];
  username?: string;
  credential?: string;
}

export const TURN_TTL_SECONDS = 4 * 60 * 60;
export const CLOUDFLARE_STUN = "stun:stun.cloudflare.com:3478";

export async function iceServers(env: Env): Promise<{ servers: IceServer[]; ttl: number }> {
  const servers: IceServer[] = [];
  if (env.TURN_KEY_ID && env.TURN_KEY_API_TOKEN) {
    const base = env.TURN_API_BASE ?? "https://rtc.live.cloudflare.com";
    const res = await fetch(`${base}/v1/turn/keys/${env.TURN_KEY_ID}/credentials/generate-ice-servers`, {
      method: "POST",
      headers: { Authorization: `Bearer ${env.TURN_KEY_API_TOKEN}`, "Content-Type": "application/json" },
      body: JSON.stringify({ ttl: TURN_TTL_SECONDS }),
    });
    if (res.ok) {
      const body = (await res.json()) as { iceServers?: unknown };
      // generate-ice-servers returns an array; the older /generate returns one object.
      const list = Array.isArray(body.iceServers) ? body.iceServers : body.iceServers ? [body.iceServers] : [];
      for (const s of list as Array<{ urls?: string | string[]; username?: string; credential?: string }>) {
        if (!s.urls) continue;
        const urls = (Array.isArray(s.urls) ? s.urls : [s.urls]).filter(
          // Port 53 is blocked by many networks and browsers; skip it.
          (u) => !/:53(\?|$)/.test(u),
        );
        if (urls.length) servers.push({ urls, ...(s.username ? { username: s.username, credential: s.credential } : {}) });
      }
    } else {
      console.error("TURN credential request failed", res.status);
    }
  }
  if (!servers.some((s) => s.urls.some((u) => u.startsWith("stun:")))) servers.unshift({ urls: [CLOUDFLARE_STUN] });
  return { servers, ttl: TURN_TTL_SECONDS };
}
