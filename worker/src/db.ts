// D1 access. All SQL lives here.

export interface DeviceRow {
  id: string;
  ed25519_public: string;
  x25519_public: string;
  name: string;
  platform: string;
  app_version: string;
  user_id: string | null;
  force_relay: number;
  online: number;
  created_at: number;
  last_seen_at: number;
  telemetry_opt_out: number;
  os: string;
  country: string;
  first_version: string;
  /** Sticky: the device was ever seen as a test run, simulator, emulator, VM or App Review. */
  test_device: number;
  first_session_at: number | null;
}

export async function upsertDevice(
  db: D1Database,
  d: { id: string; ed25519: string; x25519: string; name: string; platform: string; appVersion: string; now: number; testDevice?: boolean },
) {
  await db
    .prepare(
      `INSERT INTO devices (id, ed25519_public, x25519_public, name, platform, app_version, first_version, created_at, last_seen_at, test_device)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6, ?7, ?7, ?8)
       ON CONFLICT(id) DO UPDATE SET x25519_public = ?3, name = ?4, platform = ?5, app_version = ?6, last_seen_at = ?7,
         first_version = CASE WHEN first_version = '' THEN ?6 ELSE first_version END,
         test_device = MAX(test_device, ?8)`,
    )
    .bind(d.id, d.ed25519, d.x25519, d.name, d.platform, d.appVersion, d.now, d.testDevice ? 1 : 0)
    .run();
}

export async function getDevice(db: D1Database, id: string): Promise<DeviceRow | null> {
  return db.prepare(`SELECT * FROM devices WHERE id = ?1`).bind(id).first<DeviceRow>();
}

export async function setOnline(db: D1Database, id: string, online: boolean, now: number) {
  await db.prepare(`UPDATE devices SET online = ?2, last_seen_at = ?3 WHERE id = ?1`).bind(id, online ? 1 : 0, now).run();
}

export async function touchDevice(db: D1Database, id: string, now: number) {
  await db.prepare(`UPDATE devices SET last_seen_at = ?2 WHERE id = ?1`).bind(id, now).run();
}

export async function isPaired(db: D1Database, hostId: string, clientId: string): Promise<boolean> {
  const row = await db
    .prepare(`SELECT 1 AS ok FROM pairings WHERE host_id = ?1 AND client_id = ?2 AND revoked_at IS NULL`)
    .bind(hostId, clientId)
    .first<{ ok: number }>();
  return !!row;
}

/** "active", "revoked" (a pairing existed and was revoked) or null (never paired). */
export async function pairingState(db: D1Database, hostId: string, clientId: string): Promise<"active" | "revoked" | null> {
  const row = await db
    .prepare(`SELECT revoked_at FROM pairings WHERE host_id = ?1 AND client_id = ?2`)
    .bind(hostId, clientId)
    .first<{ revoked_at: number | null }>();
  if (!row) return null;
  return row.revoked_at === null ? "active" : "revoked";
}

export async function addPairing(db: D1Database, hostId: string, clientId: string, now: number) {
  await db
    .prepare(
      `INSERT INTO pairings (host_id, client_id, created_at, revoked_at) VALUES (?1, ?2, ?3, NULL)
       ON CONFLICT(host_id, client_id) DO UPDATE SET created_at = ?3, revoked_at = NULL`,
    )
    .bind(hostId, clientId, now)
    .run();
}

export async function revokePairing(db: D1Database, hostId: string, clientId: string, now: number): Promise<boolean> {
  const r = await db
    .prepare(`UPDATE pairings SET revoked_at = ?3 WHERE host_id = ?1 AND client_id = ?2 AND revoked_at IS NULL`)
    .bind(hostId, clientId, now)
    .run();
  return (r.meta.changes ?? 0) > 0;
}

export async function hostsForClient(db: D1Database, clientId: string) {
  const r = await db
    .prepare(
      `SELECT d.id, d.name, d.platform, d.online, d.last_seen_at, d.ed25519_public, d.x25519_public
       FROM pairings p JOIN devices d ON d.id = p.host_id
       WHERE p.client_id = ?1 AND p.revoked_at IS NULL ORDER BY d.name`,
    )
    .bind(clientId)
    .all<Pick<DeviceRow, "id" | "name" | "platform" | "online" | "last_seen_at" | "ed25519_public" | "x25519_public">>();
  return r.results;
}

export async function clientsForHost(db: D1Database, hostId: string) {
  const r = await db
    .prepare(
      `SELECT d.id, d.name, d.platform, d.last_seen_at, p.created_at AS paired_at
       FROM pairings p JOIN devices d ON d.id = p.client_id
       WHERE p.host_id = ?1 AND p.revoked_at IS NULL ORDER BY p.created_at DESC`,
    )
    .bind(hostId)
    .all<{ id: string; name: string; platform: string; last_seen_at: number; paired_at: number }>();
  return r.results;
}

/** Links the device to the user for this Apple subject, creating the user on first sight. Nothing else from the token is kept. */
export async function linkAppleUser(db: D1Database, deviceId: string, appleSub: string, newUserId: string, now: number) {
  await db
    .prepare(`INSERT INTO users (id, apple_sub, created_at) VALUES (?1, ?2, ?3) ON CONFLICT(apple_sub) DO NOTHING`)
    .bind(newUserId, appleSub, now)
    .run();
  const user = await db.prepare(`SELECT id FROM users WHERE apple_sub = ?1`).bind(appleSub).first<{ id: string }>();
  if (!user) throw new Error("user upsert failed");
  await db.prepare(`UPDATE devices SET user_id = ?2 WHERE id = ?1`).bind(deviceId, user.id).run();
  return user.id;
}

/**
 * Unlinks this device from its user; a user left with no devices is deleted. Returns
 * whether the device was linked. Keyed by the caller's own device id only.
 */
export async function unlinkAppleUser(db: D1Database, deviceId: string): Promise<boolean> {
  const d = await db.prepare(`SELECT user_id FROM devices WHERE id = ?1`).bind(deviceId).first<{ user_id: string | null }>();
  if (!d?.user_id) return false;
  await db.batch([
    db.prepare(`UPDATE devices SET user_id = NULL WHERE id = ?1`).bind(deviceId),
    db.prepare(`DELETE FROM users WHERE id = ?1 AND NOT EXISTS (SELECT 1 FROM devices WHERE user_id = ?1)`).bind(d.user_id),
  ]);
  return true;
}

/**
 * Deletes the user this device is linked to and unlinks every device of that user.
 * Returns how many devices were unlinked (0 = the device had no user).
 */
export async function deleteUserOf(db: D1Database, deviceId: string): Promise<number> {
  const d = await db.prepare(`SELECT user_id FROM devices WHERE id = ?1`).bind(deviceId).first<{ user_id: string | null }>();
  if (!d?.user_id) return 0;
  const [unlinked] = await db.batch([
    db.prepare(`UPDATE devices SET user_id = NULL WHERE user_id = ?1`).bind(d.user_id),
    db.prepare(`DELETE FROM users WHERE id = ?1`).bind(d.user_id),
  ]);
  return unlinked?.meta.changes ?? 0;
}

export async function devicesForUser(db: D1Database, userId: string) {
  const r = await db
    .prepare(`SELECT id, name, platform, online, last_seen_at FROM devices WHERE user_id = ?1 ORDER BY name`)
    .bind(userId)
    .all<Pick<DeviceRow, "id" | "name" | "platform" | "online" | "last_seen_at">>();
  return r.results;
}

/** True if the device has at least one active pairing, as host or as client (gates TURN, F-07). */
export async function hasActivePairing(db: D1Database, deviceId: string): Promise<boolean> {
  const row = await db
    .prepare(`SELECT 1 AS ok FROM pairings WHERE (host_id = ?1 OR client_id = ?1) AND revoked_at IS NULL LIMIT 1`)
    .bind(deviceId)
    .first<{ ok: number }>();
  return !!row;
}

/**
 * Fixed-window counters: bumps each key in the window starting at its `windowStart`
 * and returns the counts including this hit, in one D1 round trip. A row from an
 * older window is reset in place. (In SQLite's UPDATE every SET expression sees the
 * old row, so `count` is computed against the old `window_start`.)
 */
export async function bumpRateLimits(db: D1Database, items: ReadonlyArray<{ key: string; windowStart: number }>): Promise<number[]> {
  if (items.length === 0) return [];
  const stmt = db.prepare(
    `INSERT INTO rate_limits (key, window_start, count) VALUES (?1, ?2, 1)
     ON CONFLICT(key) DO UPDATE SET
       count = CASE WHEN window_start = ?2 THEN count + 1 ELSE 1 END,
       window_start = ?2
     RETURNING count`,
  );
  const results = await db.batch<{ count: number }>(items.map((it) => stmt.bind(it.key, it.windowStart)));
  return results.map((r) => r.results[0]?.count ?? 1);
}

/** Marks an auth challenge as redeemed. Returns false if it was already used. */
export async function consumeChallenge(db: D1Database, id: string, expiresAt: number): Promise<boolean> {
  const r = await db
    .prepare(`INSERT INTO used_challenges (id, expires_at) VALUES (?1, ?2) ON CONFLICT(id) DO NOTHING`)
    .bind(id, expiresAt)
    .run();
  return (r.meta.changes ?? 0) > 0;
}

/**
 * Drops expired challenge ids and rate-limit rows whose window ended before `cutoff`.
 * Buckets named in `dayBuckets` have day-long windows and go by `dayCutoff` instead.
 */
export async function purgeAbuseState(db: D1Database, now: number, cutoff: number, dayBuckets: readonly string[] = [], dayCutoff = cutoff) {
  const keep = dayBuckets.map((_, i) => ` AND key NOT LIKE ?${i + 2}`).join("");
  await db.batch([
    db.prepare(`DELETE FROM used_challenges WHERE expires_at <= ?1`).bind(now),
    db.prepare(`DELETE FROM rate_limits WHERE window_start < ?1${keep}`).bind(cutoff, ...dayBuckets.map((b) => `${b}:%`)),
    db.prepare(`DELETE FROM rate_limits WHERE window_start < ?1`).bind(dayCutoff),
  ]);
}

// ---------------------------------------------------------------------------
// Device deletion and retention (security review F-08, F-37)
// ---------------------------------------------------------------------------

/** A device nobody has seen for this long is deleted by the cron, with its pairings. */
export const STALE_DEVICE_MS = 400 * 24 * 3600 * 1000;
/** A device that registered but never paired or linked an Apple user goes after this long unseen (F-08). */
export const UNPAIRED_DEVICE_MS = 30 * 24 * 3600 * 1000;
/** A revoked pairing row is kept this long (it only labels a retry as "revoked" in the security log). */
export const REVOKED_PAIRING_MS = STALE_DEVICE_MS;

/**
 * Devices the cron should delete, longest unseen first:
 *   - not seen for 400 days, whatever they are paired or linked to;
 *   - not seen for 30 days with no pairing row at all (as host or as client, a revoked
 *     one counts) and no Apple user: they registered and never did anything.
 * `last_seen_at` moves on every /auth/token (at least hourly for an app in use) and on
 * every room connect, so it is never older than `created_at`. A host that is connected
 * right now (`online`) is never deleted, however old its last connect.
 */
export async function staleDeviceIds(db: D1Database, now: number, limit: number): Promise<string[]> {
  const r = await db
    .prepare(
      `SELECT d.id FROM devices d
       WHERE d.online = 0 AND (
         d.last_seen_at < ?1
         OR (d.last_seen_at < ?2 AND d.user_id IS NULL
             AND NOT EXISTS (SELECT 1 FROM pairings p WHERE p.host_id = d.id)
             AND NOT EXISTS (SELECT 1 FROM pairings p WHERE p.client_id = d.id)))
       ORDER BY d.last_seen_at LIMIT ?3`,
    )
    .bind(now - STALE_DEVICE_MS, now - UNPAIRED_DEVICE_MS, limit)
    .all<{ id: string }>();
  return r.results.map((x) => x.id);
}

/** Hosts this device is actively paired to as a client (the rooms it can hold a socket in). */
export async function activeHostIdsOf(db: D1Database, clientId: string, limit: number): Promise<string[]> {
  const r = await db
    .prepare(`SELECT host_id FROM pairings WHERE client_id = ?1 AND revoked_at IS NULL ORDER BY created_at DESC LIMIT ?2`)
    .bind(clientId, limit)
    .all<{ host_id: string }>();
  return r.results.map((x) => x.host_id);
}

export interface DeletedDevices { devices: number; pairings: number; users: number }

/**
 * Deletes device rows and what hangs off them, in one transaction:
 *   - every pairing they are part of, as host or as client, revoked ones too;
 *   - their link to an Apple user, and the user once no device is left on it;
 *   - the device id on their security-log rows. The rows stay for their 30 days (IP,
 *     event, outcome): deleting them would let a caller wipe its own failures out of
 *     the auto-block's count by deleting and re-registering.
 *   - with `aids` (explicit deletion only): the pseudonymous activity and crash rows.
 * Left alone on purpose: `rate_limits` rows named after the device. They expire within
 * an hour (a day for TURN), and dropping them would hand a re-registered key (same
 * device id) a fresh allowance.
 * Pairings go first and users last: D1 enforces the foreign keys.
 */
export async function deleteDevices(db: D1Database, ids: readonly string[], aids: readonly string[] = []): Promise<DeletedDevices> {
  if (ids.length === 0) return { devices: 0, pairings: 0, users: 0 };
  const list = JSON.stringify(ids);
  const IN = `IN (SELECT value FROM json_each(?1))`;
  const users = await db.prepare(`SELECT DISTINCT user_id FROM devices WHERE id ${IN} AND user_id IS NOT NULL`).bind(list).all<{ user_id: string }>();
  const stmts = [
    db.prepare(`DELETE FROM pairings WHERE host_id ${IN} OR client_id ${IN}`).bind(list),
    db.prepare(`DELETE FROM devices WHERE id ${IN}`).bind(list),
    db.prepare(`DELETE FROM users WHERE id ${IN} AND NOT EXISTS (SELECT 1 FROM devices WHERE user_id = users.id)`)
      .bind(JSON.stringify(users.results.map((u) => u.user_id))),
    db.prepare(`UPDATE security_events SET device_id = NULL WHERE device_id ${IN}`).bind(list),
  ];
  if (aids.length) {
    const aidList = JSON.stringify(aids);
    stmts.push(
      db.prepare(`DELETE FROM device_days WHERE aid ${IN}`).bind(aidList),
      db.prepare(`DELETE FROM crash_reports WHERE aid ${IN}`).bind(aidList),
    );
  }
  const [pairings, devices, gone] = await db.batch(stmts);
  return { devices: devices?.meta.changes ?? 0, pairings: pairings?.meta.changes ?? 0, users: gone?.meta.changes ?? 0 };
}

/** Drops pairing rows revoked more than `REVOKED_PAIRING_MS` ago. */
export async function purgeRevokedPairings(db: D1Database, now: number) {
  await db.prepare(`DELETE FROM pairings WHERE revoked_at IS NOT NULL AND revoked_at < ?1`).bind(now - REVOKED_PAIRING_MS).run();
}
