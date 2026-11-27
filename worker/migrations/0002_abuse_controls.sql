-- Farhand D1 schema v2: abuse controls (security review F-08).

-- Fixed-window request counters. key is "<bucket>:<ip|device>"; one row per key,
-- reset in place when a new window starts. Old rows are purged by the cron trigger.
CREATE TABLE rate_limits (
  key           TEXT PRIMARY KEY,
  window_start  INTEGER NOT NULL,   -- ms, aligned to the bucket's window
  count         INTEGER NOT NULL
);
CREATE INDEX rate_limits_window ON rate_limits(window_start);

-- Auth challenges that have already been redeemed for a token. Kept until the
-- challenge itself expires so each challenge can be used exactly once.
CREATE TABLE used_challenges (
  id          TEXT PRIMARY KEY,     -- random part of the challenge
  expires_at  INTEGER NOT NULL      -- ms
);
CREATE INDEX used_challenges_exp ON used_challenges(expires_at);
