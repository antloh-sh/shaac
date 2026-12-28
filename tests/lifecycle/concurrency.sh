#!/usr/bin/env bash
set -euo pipefail
: "${SHAAC_TEST_DATABASE_URL:?Set SHAAC_TEST_DATABASE_URL to a local shaac_lifecycle_test_* database}"
URL="$SHAAC_TEST_DATABASE_URL"
if [[ ! "$URL" =~ ^postgresql://[^/@]+@(localhost|127\.0\.0\.1)(:[0-9]+)?/ ]]; then
  echo "Refusing non-local database URL" >&2
  exit 2
fi
DB="${URL%%\?*}"; DB="${DB##*/}"
case "$DB" in shaac_lifecycle_test_*) ;; *) echo "Database name must begin shaac_lifecycle_test_" >&2; exit 2;; esac
EVENT=22222222-2222-4222-8222-222222222222
psql "$URL" -v ON_ERROR_STOP=1 -c "select set_config('shaac.test_role','admin',false),set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false); insert into public.aac_events(id,description,event_date,start_time,end_time,venue,max_capacity) values ('$EVENT','capacity race',(now() at time zone 'Asia/Singapore')::date+4,'10:00','11:00','Fixture venue',1); select public.publish_event('$EVENT');"
(psql "$URL" -v ON_ERROR_STOP=1 -c "select set_config('shaac.test_role','staff',false); select public.register_for_event('$EVENT','S1234567D','Concurrent A','1980-01-01');" >/tmp/shaac-reg-a.log 2>&1) &
P1=$!
(psql "$URL" -v ON_ERROR_STOP=1 -c "select set_config('shaac.test_role','staff',false); select public.register_for_event('$EVENT','S7654321A','Concurrent B','1980-01-01');" >/tmp/shaac-reg-b.log 2>&1) &
P2=$!
wait "$P1"; wait "$P2"
psql "$URL" -v ON_ERROR_STOP=1 -c "DO \$\$ DECLARE r int; w int; BEGIN SELECT count(*) FILTER(WHERE status='Registered'),count(*) FILTER(WHERE status='Waitlisted') INTO r,w FROM public.event_registrations WHERE event_id='$EVENT'; IF r<>1 OR w<>1 THEN RAISE EXCEPTION 'Expected exactly one Registered and one Waitlisted; got %, %',r,w; END IF; END \$\$;"
echo "PASS: two separate psql sessions serialized at capacity; one Registered, one Waitlisted."

# A second pair of independent sessions submits the same resident to another event.
DUP_EVENT=33333333-3333-4333-8333-333333333333
psql "$URL" -v ON_ERROR_STOP=1 -c "select set_config('shaac.test_role','admin',false),set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false); insert into public.aac_events(id,description,event_date,start_time,end_time,venue,max_capacity) values ('$DUP_EVENT','duplicate race',(now() at time zone 'Asia/Singapore')::date+4,'10:00','11:00','Fixture venue',5); select public.publish_event('$DUP_EVENT');"
(psql "$URL" -v ON_ERROR_STOP=1 -c "select set_config('shaac.test_role','staff',false); select public.register_for_event('$DUP_EVENT','S1234567D','Duplicate A','1980-01-01');" >/tmp/shaac-dup-a.log 2>&1) &
D1=$!
(psql "$URL" -v ON_ERROR_STOP=1 -c "select set_config('shaac.test_role','staff',false); select public.register_for_event('$DUP_EVENT','S1234567D','Duplicate B','1980-01-01');" >/tmp/shaac-dup-b.log 2>&1) &
D2=$!
S1=0; S2=0
wait "$D1" || S1=$?
wait "$D2" || S2=$?
if { [ "$S1" -eq 0 ] && [ "$S2" -eq 0 ]; } || { [ "$S1" -ne 0 ] && [ "$S2" -ne 0 ]; }; then
  echo "Expected exactly one concurrent duplicate request to succeed" >&2
  cat /tmp/shaac-dup-a.log /tmp/shaac-dup-b.log >&2
  exit 1
fi
psql "$URL" -v ON_ERROR_STOP=1 -c "DO \$\$ DECLARE n int; BEGIN SELECT count(*) INTO n FROM public.event_registrations WHERE event_id='$DUP_EVENT' AND nric='S1234567D' AND status<>'Cancelled'; IF n<>1 THEN RAISE EXCEPTION 'Expected exactly one active duplicate registration, got %',n; END IF; END \$\$;"
echo "PASS: two separate sessions submitting the same NRIC produced exactly one active registration."
