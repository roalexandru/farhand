// Short-lived Cloudflare Realtime TURN credentials.
import type { Env } from "./env";

export interface IceServer {
  urls: string[];
  username?: string;
  credential?: string;
}

/**
 * Default TURN credential lifetime. `/ice` is fetched once per session and the clients never
 * refresh it, while a relayed session (or an ICE restart after a network change) keeps using the
 * same credential. Cloudflare drops a relayed allocation whose credential has expired, so the
 * lifetime must outlast a long session: 6 hours. Credentials are only minted for devices with an
 * active pairing, and can't be used to reach anything but the relay.
 * Override with the TURN_TTL_SECONDS var, clamped to [MIN, MAX].
 */
export const TURN_TTL_SECONDS = 6 * 60 * 60;
export const MIN_TURN_TTL_SECONDS = 60;
export const MAX_TURN_TTL_SECONDS = 24 * 60 * 60;
export const CLOUDFLARE_STUN = "stun:stun.cloudflare.com:3478";

export function turnTtl(env: Env): number {
  const v = Number(env.TURN_TTL_SECONDS);
  if (!env.TURN_TTL_SECONDS || !Number.isFinite(v)) return TURN_TTL_SECONDS;
  return Math.min(MAX_TURN_TTL_SECONDS, Math.max(MIN_TURN_TTL_SECONDS, Math.floor(v)));
}

/**
 * ICE servers for one session. TURN credentials are minted only when `allowTurn` is set
 * (the caller has checked the device has an active pairing); otherwise STUN only.
 */
export async function iceServers(env: Env, allowTurn: boolean): Promise<{ servers: IceServer[]; ttl: number }> {
  const servers: IceServer[] = [];
  const ttl = turnTtl(env);
  if (allowTurn && env.TURN_KEY_ID && env.TURN_KEY_API_TOKEN) {
    const base = env.TURN_API_BASE ?? "https://rtc.live.cloudflare.com";
    const res = await fetch(`${base}/v1/turn/keys/${env.TURN_KEY_ID}/credentials/generate-ice-servers`, {
      method: "POST",
      headers: { Authorization: `Bearer ${env.TURN_KEY_API_TOKEN}`, "Content-Type": "application/json" },
      body: JSON.stringify({ ttl }),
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
  return { servers, ttl };
}
