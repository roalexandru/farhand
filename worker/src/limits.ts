/** Devices the cron deletes per run. Each also costs one Durable Object call (its room), so the batch stays small. */
export const DEVICE_PURGE_BATCH = 25;

const HOUR_MS = 3600 * 1000;

/**
 * A last-seen time as shown to another device: rounded down to the hour (F-23), so a
 * peer polling the API can't follow when someone connects and disconnects. Storage
 * keeps the exact time; 0 ("never") stays 0.
 */
export function coarseLastSeen(ms: number): number {
  return ms > 0 ? ms - (ms % HOUR_MS) : 0;
}
