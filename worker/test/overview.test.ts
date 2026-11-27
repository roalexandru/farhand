// Verdict rules for the /admin overview (src/overview.ts judge()).
import { describe, expect, it } from "vitest";
import { judge } from "../src/overview";

const q = (n: number, p50: number | null, p95: number | null, over = false) => ({ n, p50, p95, p95Over: over, p50Over: false });
const base = () => ({
  people: { active: 4, prev: 4, new: 1 },
  sessions: { count: 3, prev: 2 },
  funnel: { worst: null },
  quality: { reports: 0, first_frame: q(0, null, null), rtt: q(0, null, null), fps: q(0, null, null), relayed_share: null as number | null, black_frames: 0 },
  stability: { crashes: 0, hangs: 0, errors: [] as Array<{ code: string; n: number }> },
  versions: { latest_mac: "0.1.2", mac_devices: 2, mac_on_latest: 2 },
  cost: { projected_gb: 1, pace_share: 0.001, free_gb: 1000 },
  security: { auth_failed_24h: 0, pair_failed_24h: 0, auto_blocks_24h: 0, active_blocks: 0, top_ip_24h: null as { n: number } | null },
});
const status = (p: ReturnType<typeof base>, key: string) => judge(p).find((v) => v.key === key)!.status;

describe("overview verdicts", () => {
  it("says 'no data yet' instead of judging empty numbers", () => {
    const p = base();
    expect(status(p, "quality")).toBe("none");
    p.people.active = 0;
    expect(status(p, "growth")).toBe("none");
    expect(status(p, "stability")).toBe("none");
  });
  it("judges connections against the 2 s / 3 s first-frame targets and black frames", () => {
    const p = base();
    p.quality = { ...p.quality, reports: 5, first_frame: q(5, 500, 1000), rtt: q(5, 20, 40), fps: q(5, 60, 60), relayed_share: 0.2 };
    expect(status(p, "quality")).toBe("good");
    p.quality.first_frame = q(5, 1000, 2500);
    expect(status(p, "quality")).toBe("watch");
    p.quality.first_frame = q(5, 1000, null, true);
    expect(status(p, "quality")).toBe("bad");
    p.quality.first_frame = q(5, 500, 1000);
    p.quality.black_frames = 2;
    expect(status(p, "quality")).toBe("bad");
  });
  it("flags crashes, slow update adoption, TURN pace and auto-blocks", () => {
    const p = base();
    expect(judge(p).filter((v) => v.status === "bad")).toEqual([]);
    p.stability.crashes = 1;
    expect(status(p, "stability")).toBe("bad"); // 1 crash / 4 devices > 5 %
    p.versions.mac_on_latest = 0;
    expect(status(p, "updates")).toBe("watch");
    p.cost.pace_share = 0.85;
    expect(status(p, "cost")).toBe("bad");
    p.security.auto_blocks_24h = 1;
    expect(status(p, "security")).toBe("bad");
  });
});
