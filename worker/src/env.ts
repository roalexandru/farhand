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
  /** "true" makes the challenge-bound nonce mandatory on POST /auth/apple (src/apple.ts appleNonce). Default off: optional. */
  APPLE_REQUIRE_NONCE?: string;
  /** Apple developer team id, used in apple-app-site-association. */
  APPLE_TEAM_ID?: string;
  /** Android signing certificate SHA-256 (AA:BB:…, comma-separated for several), used in assetlinks.json. */
  ANDROID_CERT_SHA256?: string;
  /** Optional R2 bucket with appcast.xml and downloads/* for Sparkle updates. */
  UPDATES?: R2Bucket;
  /** Overridable for tests. */
  TURN_API_BASE?: string;
  APPLE_JWKS_URL?: string;

  // ---- Telemetry (docs/telemetry.md). All optional: without them the Worker still works. ----
  /** Analytics Engine dataset farhand_events (product analytics). Layout: src/analytics.ts. */
  EVENTS?: AnalyticsEngineDataset;
  /** Telemetry from builds that aren't users' (Debug, test runs, never published): kept
   * apart so telemetry can be tested without touching product numbers. */
  EVENTS_DEV?: AnalyticsEngineDataset;
  /** HMAC key for the pseudonymous analytics id (wrangler secret). Without it no per-device product data is written. */
  TELEMETRY_SALT?: string;
  /** Cloudflare Access team domain (e.g. "farhand.cloudflareaccess.com") and the /admin application's AUD tag. Both empty = /admin is a 404. */
  ACCESS_TEAM_DOMAIN?: string;
  ACCESS_AUD?: string;
  /** Overridable for tests; default https://<ACCESS_TEAM_DOMAIN>/cdn-cgi/access/certs. */
  ACCESS_CERTS_URL?: string;
  /** Optional: account id + API token with "Account Analytics: Read", for exact percentiles via AE SQL in /admin. */
  CF_ACCOUNT_ID?: string;
  CF_ANALYTICS_TOKEN?: string;
  /** Optional send_email binding (needs Email Routing) plus the verified sender and destination addresses. */
  ALERT_EMAIL?: SendEmail;
  ALERT_FROM?: string;
  ALERT_TO?: string;
  /** Overridable for tests. */
  CF_API_BASE?: string;
}
