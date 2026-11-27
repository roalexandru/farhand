-- Farhand D1 schema v3: telemetry (docs/telemetry.md). Two kinds of data, kept apart:
--   product analytics (pseudonymous, opt-out per device): device_days, daily_counters, crash_reports;
--   security log (full IPs, always on, 30 days): security_events, blocked_networks.

-- Per-device telemetry state. os/country are the latest seen (product analytics only;
-- not updated for devices that opted out). first_version is the version at registration.
-- first_session_at drives the funnel's "first session" step (an anonymous counter).
ALTER TABLE devices ADD COLUMN telemetry_opt_out INTEGER NOT NULL DEFAULT 0;
ALTER TABLE devices ADD COLUMN os TEXT NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN country TEXT NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN first_version TEXT NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN first_session_at INTEGER;

-- One row per active device per UTC day. aid = hex(HMAC-SHA256(TELEMETRY_SALT, device_id)[0..16]).
-- Drives DAU/WAU/MAU, new devices (first day per aid), cohort retention and splits.
CREATE TABLE device_days (
  aid       TEXT NOT NULL,
  day       TEXT NOT NULL,              -- 'YYYY-MM-DD' (UTC)
  platform  TEXT NOT NULL DEFAULT '',   -- mac | ios | windows | web | unknown
  country   TEXT NOT NULL DEFAULT '',
  version   TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (aid, day)
) WITHOUT ROWID;
CREATE INDEX device_days_day ON device_days(day);

-- Anonymous daily aggregates (no ids), bumped with UPSERT. key is a '|'-joined tuple;
-- see src/telemetry.ts for each metric's key layout.
CREATE TABLE daily_counters (
  day     TEXT NOT NULL,
  metric  TEXT NOT NULL,
  key     TEXT NOT NULL DEFAULT '',
  value   REAL NOT NULL DEFAULT 0,
  PRIMARY KEY (day, metric, key)
) WITHOUT ROWID;

-- Security log: always on, full IP, purged after 30 days by the cron.
CREATE TABLE security_events (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  ts         INTEGER NOT NULL,            -- ms
  ip         TEXT NOT NULL DEFAULT '',
  asn        INTEGER,
  country    TEXT NOT NULL DEFAULT '',
  event      TEXT NOT NULL,
  device_id  TEXT,
  outcome    TEXT NOT NULL DEFAULT '',
  detail     TEXT NOT NULL DEFAULT ''
);
CREATE INDEX security_events_ts ON security_events(ts);
CREATE INDEX security_events_ip ON security_events(ip, ts);
CREATE INDEX security_events_event ON security_events(event, ts);

-- Manual and automatic blocks for /api/v1. until NULL = permanent.
CREATE TABLE blocked_networks (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  kind        TEXT NOT NULL CHECK (kind IN ('ip', 'cidr', 'asn')),
  value       TEXT NOT NULL,
  reason      TEXT NOT NULL DEFAULT '',
  created_at  INTEGER NOT NULL,
  until       INTEGER,
  auto        INTEGER NOT NULL DEFAULT 0
);

-- MetricKit diagnostics (Mac), kept 90 days. No device id: aid only.
CREATE TABLE crash_reports (
  id                  INTEGER PRIMARY KEY AUTOINCREMENT,
  ts                  INTEGER NOT NULL,
  aid                 TEXT NOT NULL DEFAULT '',
  platform            TEXT NOT NULL DEFAULT '',
  version             TEXT NOT NULL DEFAULT '',
  build               INTEGER,
  os                  TEXT NOT NULL DEFAULT '',
  kind                TEXT NOT NULL,
  exception_type      TEXT NOT NULL DEFAULT '',
  exception_code      TEXT NOT NULL DEFAULT '',
  signal              TEXT NOT NULL DEFAULT '',
  termination_reason  TEXT NOT NULL DEFAULT '',
  frames              TEXT NOT NULL DEFAULT ''
);
CREATE INDEX crash_reports_ts ON crash_reports(ts);
CREATE INDEX crash_reports_version ON crash_reports(version, ts);
