-- Run only inside the disposable local shaac_lifecycle_test_* database.
-- This resets schemas created by fixture.sql and the lifecycle migration.
DROP SCHEMA IF EXISTS shaac_private CASCADE;
DROP SCHEMA IF EXISTS cron CASCADE;
DROP SCHEMA IF EXISTS auth CASCADE;
DROP SCHEMA public CASCADE;
CREATE SCHEMA public;

DROP ROLE IF EXISTS shaac_test_admin;
DROP ROLE IF EXISTS shaac_test_staff;
DROP ROLE IF EXISTS shaac_test_unauthorised;
