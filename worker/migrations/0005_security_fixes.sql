-- Farhand D1 schema v5: security-review fixes.

-- Networks (IPv4 address or IPv6 /64) that authenticated a device in the last two hours.
-- The auto-block skips them, so failures from a shared address (CGNAT, an office) can't
-- lock out the real users behind it. One row per network; purged by the cron.
CREATE TABLE auth_ok_networks (
  network  TEXT PRIMARY KEY,
  at       INTEGER NOT NULL      -- ms, last successful /auth/token
) WITHOUT ROWID;

-- The email from Sign in with Apple was stored but never used: stop keeping it.
-- (The column stays; the Worker no longer writes it.)
UPDATE users SET email = NULL WHERE email IS NOT NULL;
