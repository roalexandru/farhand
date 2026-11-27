-- Farhand D1 schema v1
CREATE TABLE users (
  id          TEXT PRIMARY KEY,           -- random 16-byte hex
  apple_sub   TEXT NOT NULL UNIQUE,       -- Sign in with Apple subject
  email       TEXT,
  created_at  INTEGER NOT NULL
);

CREATE TABLE devices (
  id              TEXT PRIMARY KEY,       -- hex(SHA-256(ed25519)[0..16])
  ed25519_public  TEXT NOT NULL,          -- base64url
  x25519_public   TEXT NOT NULL,          -- base64url
  name            TEXT NOT NULL,
  platform        TEXT NOT NULL,          -- Platform enum name
  app_version     TEXT NOT NULL DEFAULT '',
  user_id         TEXT REFERENCES users(id),
  force_relay     INTEGER NOT NULL DEFAULT 0,
  online          INTEGER NOT NULL DEFAULT 0,  -- host connected to its room
  created_at      INTEGER NOT NULL,
  last_seen_at    INTEGER NOT NULL
);
CREATE INDEX devices_user ON devices(user_id);

CREATE TABLE pairings (
  host_id     TEXT NOT NULL REFERENCES devices(id),
  client_id   TEXT NOT NULL REFERENCES devices(id),
  created_at  INTEGER NOT NULL,
  revoked_at  INTEGER,
  PRIMARY KEY (host_id, client_id)
);
CREATE INDEX pairings_client ON pairings(client_id);
