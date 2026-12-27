#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/tests/lifecycle/supabase_connection.sh"
shaac_connection_check

EVENT=22222222-2222-4222-8222-222222222222
DUP_EVENT=33333333-3333-4333-8333-333333333333
shaac_psql -c "SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false), set_config('shaac.test_role','admin',false);
 SELECT public.upsert_event('$EVENT','capacity race',(now() at time zone 'Asia/Singapore')::date+4,
 '10:00','11:00','Fixture venue',NULL,NULL,1,false,NULL,false,false,NULL);
 SELECT public.publish_event('$EVENT');"

# Each background psql invocation establishes its own independent TLS session.
(shaac_psql -c "SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false), set_config('shaac.test_role','staff',false);
 SELECT public.register_for_event('$EVENT','S1234567D','Concurrent A','1980-01-01');" > /tmp/shaac-supabase-cap-a.log 2>&1) & A=$!
(shaac_psql -c "SELECT set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false), set_config('shaac.test_role','staff',false);
 SELECT public.register_for_event('$EVENT','S7654321A','Concurrent B','1980-01-01');" > /tmp/shaac-supabase-cap-b.log 2>&1) & B=$!
CA=0
CB=0
if wait "$A"; then CA=0; else CA=$?; fi
if wait "$B"; then CB=0; else CB=$?; fi
if [[ "$CA" -ne 0 || "$CB" -ne 0 ]]; then
  echo "FAIL: capacity concurrency session exit codes: A=$CA B=$CB" >&2
  echo "--- capacity session A log ---" >&2
  cat /tmp/shaac-supabase-cap-a.log >&2
  echo "--- capacity session B log ---" >&2
  cat /tmp/shaac-supabase-cap-b.log >&2
  exit 1
fi
shaac_psql -c "DO \$\$ DECLARE r int; w int; BEGIN
 SELECT count(*) FILTER(WHERE status='Registered'),count(*) FILTER(WHERE status='Waitlisted')
 INTO r,w FROM public.event_registrations WHERE event_id='$EVENT';
 IF r<>1 OR w<>1 THEN RAISE EXCEPTION 'Capacity race expected 1 Registered/1 Waitlisted; got %/%',r,w; END IF;
END \$\$;"
echo "PASS: capacity race used two independent PostgreSQL sessions."

shaac_psql -c "SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false), set_config('shaac.test_role','admin',false);
 SELECT public.upsert_event('$DUP_EVENT','duplicate race',(now() at time zone 'Asia/Singapore')::date+4,
 '10:00','11:00','Fixture venue',NULL,NULL,5,false,NULL,false,false,NULL);
 SELECT public.publish_event('$DUP_EVENT');"
(shaac_psql -c "SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false), set_config('shaac.test_role','staff',false);
 SELECT public.register_for_event('$DUP_EVENT','S1234567D','Duplicate A','1980-01-01');" > /tmp/shaac-supabase-dup-a.log 2>&1) & A=$!
(shaac_psql -c "SELECT set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false), set_config('shaac.test_role','staff',false);
 SELECT public.register_for_event('$DUP_EVENT','S1234567D','Duplicate B','1980-01-01');" > /tmp/shaac-supabase-dup-b.log 2>&1) & B=$!
SA=0; SB=0; wait "$A" || SA=$?; wait "$B" || SB=$?
if { [ "$SA" -eq 0 ] && [ "$SB" -eq 0 ]; } || { [ "$SA" -ne 0 ] && [ "$SB" -ne 0 ]; }; then
  cat /tmp/shaac-supabase-dup-a.log /tmp/shaac-supabase-dup-b.log >&2
  echo "FAIL: duplicate race did not produce exactly one successful request." >&2; exit 1
fi
shaac_psql -c "DO \$\$ DECLARE n int; BEGIN
 SELECT count(*) INTO n FROM public.event_registrations
 WHERE event_id='$DUP_EVENT' AND nric='S1234567D' AND status<>'Cancelled';
 IF n<>1 THEN RAISE EXCEPTION 'Expected exactly one active duplicate registration; got %',n; END IF;
END \$\$;"
echo "PASS: duplicate race used two independent PostgreSQL sessions."
