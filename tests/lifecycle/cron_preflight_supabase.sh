#!/usr/bin/env bash
# Transaction-isolated test of the migration's four Cron suitability predicates.
# This DOES NOT execute the migration. Full migration rollback is impossible
# because the unchanged migration contains its own BEGIN/COMMIT.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/tests/lifecycle/supabase_connection.sh"
shaac_connection_check

# Positive control: a valid configuration must satisfy all four properties.
# Use a temporary relation only; the real pg_cron catalog is never modified.
shaac_psql -c "BEGIN;
  CREATE TEMP TABLE shaac_cron_positive_case ON COMMIT DROP AS
    SELECT jobname,schedule,command,active,username FROM cron.job WITH NO DATA;
  INSERT INTO shaac_cron_positive_case(jobname,schedule,command,active,username)
    VALUES ('shaac-event-lifecycle-5min','*/5 * * * *',
            'select public.process_event_lifecycle();',true,current_user);
  DO \$positive\$
  DECLARE v shaac_cron_positive_case%ROWTYPE;
  BEGIN
    SELECT * INTO STRICT v FROM shaac_cron_positive_case
      WHERE jobname='shaac-event-lifecycle-5min';
    IF NOT (
      v.schedule IS NOT DISTINCT FROM '*/5 * * * *'
      AND btrim(v.command) IS NOT DISTINCT FROM 'select public.process_event_lifecycle();'
      AND v.active IS TRUE
      AND v.username IS NOT DISTINCT FROM current_user
    ) THEN
      RAISE EXCEPTION 'Positive control failed: valid Cron configuration did not satisfy all four properties.';
    END IF;
  END
  \$positive\$;
  ROLLBACK;"
shaac_psql -c "DO \$positive_catalog\$ BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname='shaac-event-lifecycle-5min') THEN
    RAISE EXCEPTION 'Positive control unexpectedly changed real cron.job.';
  END IF;
END \$positive_catalog\$;"
echo "PASS: positive control satisfied schedule, command, active and username predicates; real cron.job unchanged."

for bad in schedule command active username; do
  case "$bad" in
    schedule) S="0 1 * * *"; C="select public.process_event_lifecycle();"; A=true; U="current_user" ;;
    command)  S="*/5 * * * *"; C="select 42;"; A=true; U="current_user" ;;
    active)   S="*/5 * * * *"; C="select public.process_event_lifecycle();"; A=false; U="current_user" ;;
    username) S="*/5 * * * *"; C="select public.process_event_lifecycle();"; A=true; U="'shaac_test_staff'" ;;
  esac

  # Use a temporary relation with the same predicate fields. Do not INSERT into
  # cron.job: pg_cron uses nextval('cron.jobid_seq'), and PostgreSQL sequences
  # are non-transactional (nextval is not undone by ROLLBACK).
  shaac_psql -c "BEGIN;
    CREATE TEMP TABLE shaac_cron_negative_case ON COMMIT DROP AS
      SELECT jobname,schedule,command,active,username FROM cron.job WITH NO DATA;
    SAVEPOINT isolated_bad_config;
    INSERT INTO shaac_cron_negative_case(jobname,schedule,command,active,username)
      VALUES ('shaac-event-lifecycle-5min','$S','$C',$A,$U);
    DO \$test\$
    DECLARE v shaac_cron_negative_case%ROWTYPE;
    BEGIN
      SELECT * INTO STRICT v FROM shaac_cron_negative_case
      WHERE jobname='shaac-event-lifecycle-5min';
      -- Same four mismatch dimensions checked by the migration's DO block.
      IF v.schedule IS NOT DISTINCT FROM '*/5 * * * *'
         AND btrim(v.command) IS NOT DISTINCT FROM 'select public.process_event_lifecycle();'
         AND v.active IS TRUE AND v.username IS NOT DISTINCT FROM current_user THEN
        RAISE EXCEPTION 'Predicate failed to reject deliberately invalid % case.', '$bad';
      END IF;
    END
    \$test\$;
    ROLLBACK TO SAVEPOINT isolated_bad_config;
    DO \$verify\$ BEGIN
      IF EXISTS (SELECT 1 FROM shaac_cron_negative_case
        WHERE jobname='shaac-event-lifecycle-5min') THEN
        RAISE EXCEPTION 'Rollback verification failed: temporary conflicting row remains after % case.', '$bad';
      END IF;
    END \$verify\$;
    ROLLBACK;"
  # The actual pg_cron catalog must remain untouched and the target name absent.
  shaac_psql -c "DO \$verify_real\$ BEGIN
    IF EXISTS (SELECT 1 FROM cron.job WHERE jobname='shaac-event-lifecycle-5min') THEN
      RAISE EXCEPTION 'Unexpected real pg_cron job exists after % predicate test.', '$bad';
    END IF;
  END \$verify_real\$;"
  echo "PASS: $bad predicate case rejected; transaction rolled back; job name absent."
done

echo "LIMITATION: these are isolated predicate tests, not full migration-negative tests."
echo "The migration's explicit COMMIT would commit an outer transaction; do not wrap it expecting ROLLBACK."
