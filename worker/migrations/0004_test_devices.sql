-- Test runs (swift test / xctest) registered against production before the apps sent
-- app_version "test": they reported the xctest runner's version (e.g. "27.2"). Mark them as
-- test devices and drop them from the activity rollup. Real app versions are 0.x.
UPDATE devices SET app_version = 'test' WHERE app_version GLOB '2[0-9].*';
DELETE FROM device_days WHERE version GLOB '2[0-9].*';
