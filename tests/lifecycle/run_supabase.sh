#!/usr/bin/env bash
# Preparation/execution runner for the dedicated SHAAC-Test project only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/tests/lifecycle/supabase_connection.sh"
shaac_connection_check

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

# Strip only the local fixture's mock auth/cron section. The local fixture remains
# unchanged; the resulting temporary fixture uses Supabase's real auth.uid().
awk '
  /^[[:space:]]*CREATE SCHEMA auth;$/ { skip=1; next }
  skip && /^[[:space:]]*CREATE TABLE public\.aac_events \(/ { skip=0; print; next }
  !skip { print }
' "$ROOT/tests/lifecycle/fixture.sql" > "$TMP"

shaac_psql -f "$ROOT/tests/lifecycle/supabase_fixture.sql"
shaac_psql -f "$TMP"

# Record immutable role identity (OID) and all security-relevant attributes.
# Cleanup compares the current catalog rows with this exact snapshot before DROP ROLE.
shaac_psql -c "ALTER TABLE public.shaac_fixture_baseline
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
    IF EXISTS (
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
      RAISE EXCEPTION 'Harness roles do not have the expected NOLOGIN, non-privileged role attributes.';
    END IF;
  END \$role_provenance\$;"

# The migration is unchanged. Each migration owns its transaction boundary.
shaac_psql -f "$ROOT/supabase/migrations/20261225090000_event_lifecycle_foundation.sql"

# Record the exact job ID created by the migration. Cleanup refuses to unschedule
# a name-only match if this provenance record was not written.
shaac_psql -c "ALTER TABLE public.shaac_fixture_baseline
  ADD COLUMN IF NOT EXISTS shaac_cron_jobid bigint;
  UPDATE public.shaac_fixture_baseline
  SET shaac_cron_jobid=(SELECT jobid FROM cron.job
    WHERE jobname='shaac-event-lifecycle-5min'
      AND schedule='*/5 * * * *'
      AND btrim(command)='select public.process_event_lifecycle();'
      AND active IS TRUE AND username=current_user);
  DO \$record\$ BEGIN
    IF (SELECT count(*) FROM public.shaac_fixture_baseline)<>1
       OR (SELECT count(*) FROM public.shaac_fixture_baseline WHERE shaac_cron_jobid IS NOT NULL)<>1 THEN
      RAISE EXCEPTION 'Could not record the exact migration-created Cron job ID.';
    END IF;
  END \$record\$;"

shaac_psql -f "$ROOT/supabase/migrations/20261225100000_registration_status_update_guard.sql"

shaac_psql -f "$ROOT/tests/lifecycle/assertions.sql"
shaac_psql -f "$ROOT/tests/lifecycle/registration_status_assertions.sql"
shaac_psql -f "$ROOT/tests/lifecycle/advanced_assertions.sql"

"$ROOT/tests/lifecycle/concurrency_supabase.sh"
"$ROOT/tests/lifecycle/cron_supabase.sh"

echo "PASS: Supabase-specific schema assertions, independent-session concurrency and real pg_cron worker test completed."
echo "NOTE: fixture RPC bodies are test doubles; this is not production-data or complete application acceptance testing."
