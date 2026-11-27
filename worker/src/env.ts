export interface Env {
  DB: D1Database;
  ROOMS: DurableObjectNamespace;
  /** HMAC key for auth challenges and device tokens (wrangler secret). */
  TOKEN_SECRET: string;
  /** Cloudflare Realtime TURN key id + API token (wrangler secrets). Optional: without them only STUN is returned. */
  TURN_KEY_ID?: string;
  TURN_KEY_API_TOKEN?: string;
  /** TURN credential lifetime in seconds (default 600, clamped to 60..3600). */
  TURN_TTL_SECONDS?: string;
  /** "true" forces every session through TURN (testing). */
  FORCE_RELAY?: string;
  /** Comma-separated bundle ids / service ids accepted as Sign in with Apple audiences. */
  APPLE_AUDIENCES?: string;
  /** Apple developer team id, used in apple-app-site-association. */
  APPLE_TEAM_ID?: string;
  /** Optional R2 bucket with appcast.xml and downloads/* for Sparkle updates. */
  UPDATES?: R2Bucket;
  /** Overridable for tests. */
  TURN_API_BASE?: string;
  APPLE_JWKS_URL?: string;
}
