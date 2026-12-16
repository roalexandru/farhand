-- A device that ever looked like a test run stays one (devices.test_device, sticky): a
-- simulator, emulator or VM (app_version "sim"/"emu"/"vm" from 0.1.20 apps, or its name),
-- a Debug build or test run, or a first registration from Apple's network (App Review).
-- Published release builds run on an emulator or by App Review used to count as users,
-- because only the version was checked (isUserBuild).
ALTER TABLE devices ADD COLUMN test_device INTEGER NOT NULL DEFAULT 0;

UPDATE devices SET test_device = 1
 WHERE app_version IN ('test', 'dev', 'sim', 'emu', 'vm')
    OR first_version IN ('test', 'dev', 'sim', 'emu', 'vm')
    OR name GLOB 'sdk_gphone*' OR name GLOB 'sdk_phone*' OR name GLOB 'Android SDK built for*'
    OR name GLOB 'generic_*' OR name LIKE '%(emulator)%' OR name LIKE '%Simulator%';
-- Their device_days rows are keyed by the salted aid, which SQL can't compute: the hourly
-- job removes them (purgeTestDeviceDays in analytics.ts).

-- App Review: devices first registered from Apple's own networks (AS714, AS6185).
UPDATE devices SET test_device = 1
 WHERE id IN (SELECT device_id FROM security_events
               WHERE event = 'device_registered' AND asn IN (714, 6185) AND device_id IS NOT NULL);
