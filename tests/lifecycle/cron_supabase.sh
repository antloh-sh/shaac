#!/usr/bin/env bash
# Separate from negative Cron predicate tests. Requires real pg_cron worker execution.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/tests/lifecycle/supabase_connection.sh"
shaac_connection_check

JOB_ID="$(shaac_psql -A -t -c "SELECT jobid FROM cron.job
 WHERE jobname='shaac-event-lifecycle-5min'
 AND schedule='*/5 * * * *'
 AND btrim(command)='select public.process_event_lifecycle();'
 AND active IS TRUE AND username=current_user;")"
[[ "$JOB_ID" =~ ^[0-9]+$ ]] || {
  echo "FAIL: expected exactly one correctly configured lifecycle Cron job." >&2; exit 1;
}
COUNT="$(shaac_psql -A -t -c "SELECT count(*) FROM cron.job WHERE jobname='shaac-event-lifecycle-5min';")"
[[ "$COUNT" == "1" ]] || { echo "FAIL: lifecycle Cron job name is not unique." >&2; exit 1; }

START_EPOCH="$(date +%s)"
for _ in $(seq 1 72); do
  shaac_connection_check
  RESULT="$(shaac_psql -A -t -F '|' -c "SELECT status,COALESCE(return_message,'')
    FROM cron.job_run_details
    WHERE jobid=$JOB_ID AND start_time >= to_timestamp($START_EPOCH)
    ORDER BY start_time DESC LIMIT 1;")"
  if [[ "$RESULT == succeeded|"* ]]; then
    echo "PASS: real pg_cron worker recorded a succeeded run for job $JOB_ID."
    exit 0
  fi
  if [[ "$RESULT == failed|"* ]]; then
    echo "FAIL: real pg_cron worker recorded a failed run: ${RESULT#*|}" >&2; exit 1
  fi
  sleep 10
done
echo "BLOCKED/FAILED: no succeeded worker record appeared within 12 minutes. A cron.job row alone is not proof of worker execution." >&2
exit 1
