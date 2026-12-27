#!/usr/bin/env bash
# Executable SHAAC-Test preparation/execution runner.
# Preparation/execution runner for the dedicated SHAAC-Test project only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/tests/lifecycle/supabase_connection.sh"
shaac_connection_check

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

# Strip only the local fixture's mock auth/cron section. The local fixture remains
# unchanged; the resulting temporary fixture uses Supabase's real auth.uid().
# Put pg_catalog before public in fixture SECURITY DEFINER search paths before the
# baseline function definition is captured. Existing safe paths are untouched.
awk '
  /^[[:space:]]*CREATE SCHEMA auth;$/ { skip=1; next }
  skip && /^[[:space:]]*CREATE TABLE public\.aac_events \(/ { skip=0; print; next }
  !skip {
    gsub(/search_path=public,pg_catalog/, "search_path=pg_catalog,public")
    print
  }
' "$ROOT/tests/lifecycle/fixture.sql" > "$TMP"

shaac_psql -f "$ROOT/tests/lifecycle/supabase_fixture.sql"
shaac_psql -f "$TMP"

# advanced_assertions.sql checks preservation of pre-existing Cron jobs against
# this snapshot. Snapshot before migration 1 schedules the lifecycle job and lock
# it down through supabase_security.sql (the local snapshot table was stripped).
shaac_psql -c "CREATE TABLE public.shaac_fixture_cron_baseline AS SELECT * FROM cron.job;"

# Enable RLS, restrict table/function ACLs, lock down shaac_fixture_baseline and
# verify effective privileges before recording any trusted cleanup provenance.
shaac_psql -f "$ROOT/tests/lifecycle/supabase_security.sql"

# Record immutable role identity (OID) and all security-relevant attributes.
# Re-assert baseline lockdown immediately before the provenance write, in the
# same explicit transaction. Cleanup compares the current catalog rows with
# this exact snapshot before DROP ROLE.
shaac_psql -c "BEGIN;
  REVOKE ALL ON TABLE public.shaac_fixture_baseline FROM PUBLIC, anon, authenticated, service_role;
  REVOKE ALL ON TABLE public.shaac_fixture_baseline FROM shaac_test_admin, shaac_test_staff, shaac_test_unauthorised;
  ALTER TABLE public.shaac_fixture_baseline ENABLE ROW LEVEL SECURITY;
  ALTER TABLE public.shaac_fixture_baseline
    ADD COLUMN IF NOT EXISTS shaac_test_roles jsonb,
    ADD COLUMN IF NOT EXISTS shaac_test_role_memberships jsonb;
  UPDATE public.shaac_fixture_baseline
  SET shaac_test_roles=(
    SELECT jsonb_agg(jsonb_build_object(
      'oid',r.oid,'rolname',r.rolname,'rolsuper',r.rolsuper,
      'rolinherit',r.rolinherit,'rolcreaterole',r.rolcreaterole,
      'rolcreatedb',r.rolcreatedb,'rolcanlogin',r.rolcanlogin,
      'rolreplication',r.rolreplication,'rolbypassrls',r.rolbypassrls,
      'rolconnlimit',r.rolconnlimit,'rolvaliduntil',r.rolvaliduntil,
      'rolconfig',r.rolconfig
    ) ORDER BY r.rolname)
    FROM pg_roles r
    WHERE r.rolname IN ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised')
  ),
  shaac_test_role_memberships=(
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'roleid',am.roleid,'role_name',gr.rolname,
      'member',am.member,'member_name',mr.rolname,
      'grantor',am.grantor,'grantor_name',xr.rolname,
      'admin_option',am.admin_option,'inherit_option',am.inherit_option,
      'set_option',am.set_option
    ) ORDER BY am.roleid,am.member,am.grantor), '[]'::jsonb)
    FROM pg_auth_members am
    JOIN pg_roles gr ON gr.oid=am.roleid
    JOIN pg_roles mr ON mr.oid=am.member
    JOIN pg_roles xr ON xr.oid=am.grantor
    WHERE am.roleid IN (SELECT oid FROM pg_roles WHERE rolname IN
      ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'))
       OR am.member IN (SELECT oid FROM pg_roles WHERE rolname IN
      ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'))
       OR am.grantor IN (SELECT oid FROM pg_roles WHERE rolname IN
      ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'))
  );
  DO \$role_provenance\$ BEGIN
    IF (SELECT count(*) FROM public.shaac_fixture_baseline)<>1
       OR COALESCE((SELECT jsonb_array_length(shaac_test_roles) FROM public.shaac_fixture_baseline),0)<>3
       OR (SELECT shaac_test_role_memberships IS NULL FROM public.shaac_fixture_baseline) THEN
      RAISE EXCEPTION 'Could not record role identities, attributes and memberships for all three harness roles.';
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.shaac_fixture_baseline'::regclass)
       OR EXISTS (
      SELECT 1 FROM pg_roles r
      WHERE r.rolname IN ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised')
        AND (r.rolsuper IS DISTINCT FROM false
          OR r.rolinherit IS DISTINCT FROM true
          OR r.rolcreaterole IS DISTINCT FROM false
          OR r.rolcreatedb IS DISTINCT FROM false
          OR r.rolcanlogin IS DISTINCT FROM false
          OR r.rolreplication IS DISTINCT FROM false
          OR r.rolbypassrls IS DISTINCT FROM false
          OR r.rolconnlimit IS DISTINCT FROM -1
          OR r.rolvaliduntil IS NOT NULL
          OR r.rolconfig IS NOT NULL)
    ) THEN
      RAISE EXCEPTION 'Harness role attributes or baseline RLS lockdown verification failed.';
    END IF;
  END \$role_provenance\$;
COMMIT;"

# Migration history is intentionally NOT written or modified by this SQL runner;
# it executes the two migration files directly. Never run db push to compensate.

# The migration is unchanged. Each migration owns its transaction boundary.
shaac_psql -f "$ROOT/supabase/migrations/20261225090000_event_lifecycle_foundation.sql"

# Record the exact job ID created by the migration. Cleanup refuses to unschedule
# a name-only match if this provenance record was not written.
shaac_psql -c "BEGIN;
  ALTER TABLE public.shaac_fixture_baseline
    ADD COLUMN IF NOT EXISTS shaac_cron_jobid bigint;
  UPDATE public.shaac_fixture_baseline
  SET shaac_cron_jobid=(SELECT jobid FROM cron.job
    WHERE jobname='shaac-event-lifecycle-5min'
      AND schedule='*/5 * * * *'
      AND btrim(command)='select public.process_event_lifecycle();'
      AND active IS TRUE AND username=current_user
      AND database=current_database());
  DO \$record\$ BEGIN
    IF (SELECT count(*) FROM public.shaac_fixture_baseline)<>1
       OR (SELECT count(*) FROM public.shaac_fixture_baseline WHERE shaac_cron_jobid IS NOT NULL)<>1
       OR (SELECT count(*) FROM cron.job j JOIN public.shaac_fixture_baseline b ON b.shaac_cron_jobid=j.jobid
           WHERE j.jobname='shaac-event-lifecycle-5min')<>1 THEN
      RAISE EXCEPTION 'Could not record the exact migration-created Cron job ID.';
    END IF;
  END \$record\$;
COMMIT;"

shaac_psql -f "$ROOT/supabase/migrations/20261225100000_registration_status_update_guard.sql"

# Re-apply and verify effective ACL/RLS/search_path invariants after CREATE OR
# REPLACE functions and migration-owned ACL changes. Also verify run logging
# before cron_supabase.sh is permitted to rely on cron.job_run_details.
shaac_psql -f "$ROOT/tests/lifecycle/supabase_security.sql"
shaac_psql -c "DO \$log\$ BEGIN
  IF current_setting('cron.log_run',true) IS DISTINCT FROM 'on'
     OR to_regclass('cron.job_run_details') IS NULL THEN
    RAISE EXCEPTION 'cron.log_run is not enabled; refusing to rely on cron.job_run_details.';
  END IF;
END \$log\$;"

shaac_psql -f "$ROOT/tests/lifecycle/assertions.sql"
shaac_psql -f "$ROOT/tests/lifecycle/registration_status_assertions.sql"
shaac_psql -f "$ROOT/tests/lifecycle/advanced_assertions.sql"

"$ROOT/tests/lifecycle/concurrency_supabase.sh"
"$ROOT/tests/lifecycle/cron_supabase.sh"

echo "PASS: Supabase-specific schema assertions, independent-session concurrency and real pg_cron worker test completed."
echo "NOTE: fixture RPC bodies are test doubles; this is not production-data or complete application acceptance testing."
