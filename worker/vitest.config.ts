import { defineConfig } from "vitest/config";
import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";

export default defineConfig(async () => {
  const migrations = await readD1Migrations("./migrations");
  return {
    plugins: [
      cloudflareTest({
        wrangler: { configPath: "./wrangler.jsonc" },
        miniflare: {
          bindings: {
            TEST_MIGRATIONS: migrations,
            TOKEN_SECRET: "test-secret-test-secret-test-secret-0123456789",
            TURN_API_BASE: "https://turn.mock",
            // TURN is "configured" so the /ice pairing gate is exercised end to end.
            TURN_KEY_ID: "kid",
            TURN_KEY_API_TOKEN: "turn-token",
          },
          r2Buckets: ["UPDATES"],
          // Mock outbound calls (Cloudflare TURN API).
          outboundService: async (req: Request) => {
            const url = new URL(req.url);
            if (url.host === "turn.mock" && url.pathname.endsWith("/credentials/generate-ice-servers")) {
              if (req.headers.get("Authorization") !== "Bearer turn-token") return new Response("nope", { status: 401 });
              return Response.json({
                iceServers: [
                  { urls: ["stun:stun.cloudflare.com:3478", "stun:stun.cloudflare.com:53"] },
                  {
                    urls: ["turn:turn.cloudflare.com:3478?transport=udp", "turn:turn.cloudflare.com:53?transport=udp", "turns:turn.cloudflare.com:443?transport=tcp"],
                    username: "u-test",
                    credential: "c-test",
                  },
                ],
              });
            }
            return new Response("unexpected outbound " + req.url, { status: 599 });
          },
        },
      }),
    ],
    test: { setupFiles: ["./test/setup.ts"] },
  };
});
