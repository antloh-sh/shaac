#!/usr/bin/env bash
set -euo pipefail
: "${SHAAC_TEST_DATABASE_URL:?Set SHAAC_TEST_DATABASE_URL to a separate empty local shaac_lifecycle_test_* database}"
: "${SHAAC_CRON_BAD_FIELD:?Set to schedule, command, active, or username}"
URL="$SHAAC_TEST_DATABASE_URL"
case "$URL" in postgresql://*@localhost/*|postgresql://*@127.0.0.1/*) ;; *) echo "Refusing non-local database URL" >&2; exit 2;; esac
DB="${URL%%\?*}"; DB="${DB##*/}"
case "$DB" in shaac_lifecycle_test_*) ;; *) echo "Database name must begin shaac_lifecycle_test_" >&2; exit 2;; esac
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/tests/lifecycle/fixture.sql"
case "$SHAAC_CRON_BAD_FIELD" in
  schedule) SCHEDULE='0 1 * * *'; COMMAND='select public.process_event_lifecycle();'; ACTIVE=true; USERNAME_EXPR=current_user ;;
  command) SCHEDULE='*/5 * * * *'; COMMAND='select 42;'; ACTIVE=true; USERNAME_EXPR=current_user ;;
  active) SCHEDULE='*/5 * * * *'; COMMAND='select public.process_event_lifecycle();'; ACTIVE=false; USERNAME_EXPR=current_user ;;
  username) SCHEDULE='*/5 * * * *'; COMMAND='select public.process_event_lifecycle();'; ACTIVE=true; USERNAME_EXPR="'shaac_test_staff'" ;;
  *) echo "SHAAC_CRON_BAD_FIELD must be schedule, command, active, or username" >&2; exit 2 ;;
esac
psql "$URL" -v ON_ERROR_STOP=1 -c "insert into cron.job(jobname,schedule,command,username,active) values ('shaac-event-lifecycle-5min','$SCHEDULE','$COMMAND',$USERNAME_EXPR,$ACTIVE); create table public.shaac_bad_cron_snapshot as select * from cron.job where jobname='shaac-event-lifecycle-5min';"
if psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/supabase/migrations/20261225090000_event_lifecycle_foundation.sql"; then
  echo "ERROR: migration accepted an unsuitable existing lifecycle Cron job" >&2
  exit 1
fi
psql "$URL" -v ON_ERROR_STOP=1 -c "DO \$\$ BEGIN IF EXISTS ((SELECT * FROM public.shaac_bad_cron_snapshot EXCEPT ALL SELECT * FROM cron.job WHERE jobname='shaac-event-lifecycle-5min') UNION ALL (SELECT * FROM cron.job WHERE jobname='shaac-event-lifecycle-5min' EXCEPT ALL SELECT * FROM public.shaac_bad_cron_snapshot)) THEN RAISE EXCEPTION 'Unsuitable Cron job was modified'; END IF; IF to_regclass('public.event_lifecycle_history') IS NOT NULL THEN RAISE EXCEPTION 'Failed migration did not roll back its DDL'; END IF; END \$\$;"
echo "PASS: migration rejected the unsuitable $SHAAC_CRON_BAD_FIELD Cron job and left it unchanged."
