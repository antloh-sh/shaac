\set ON_ERROR_STOP on
SELECT set_config('shaac.test_role','admin',false);
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
DO $test$
DECLARE
 v_event uuid;
 v_reg uuid;
 v_result jsonb;
 v_before text;
 v_after text;
 v_hist bigint;
BEGIN
 -- FIXTURE-LEVEL ONLY: snapshot of the synthetic 14-argument test double.\n -- This comparison is not evidence that the deployed production function was preserved.\n SELECT definition INTO v_before FROM public.shaac_fixture_baseline;
 IF to_regprocedure('public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)') IS NULL THEN
   RAISE EXCEPTION '14-argument upsert_event signature missing';
 END IF;
 IF position('p_impact_reviewed' in v_before)=0 OR position('p_confirm_impact' in v_before)=0 OR position('p_change_reason' in v_before)=0 THEN
   RAISE EXCEPTION 'Fixture baseline does not include impact safeguards';
 END IF;
 v_event:=public.upsert_event(NULL,'fixture event',(now() AT TIME ZONE 'Asia/Singapore')::date+3,'10:00','11:00','Fixture venue',ARRAY['Adults'],NULL,1,false,NULL,false,false,NULL);
 IF (SELECT lifecycle_status FROM public.aac_events WHERE id=v_event)<>'Draft' THEN RAISE EXCEPTION 'New event not Draft'; END IF;
 IF (SELECT count(*) FROM public.event_lifecycle_history WHERE event_id=v_event)<>1 THEN RAISE EXCEPTION 'Initial Draft audit row missing'; END IF;

 PERFORM set_config('shaac.test_role','staff',false);
 BEGIN
   PERFORM public.register_for_event(v_event,'S1234567D','Fixture Resident','1980-01-01');
   RAISE EXCEPTION 'Draft registration unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='Draft registration unexpectedly succeeded' THEN RAISE; END IF;
 END;

 PERFORM set_config('shaac.test_role','admin',false);
 PERFORM public.publish_event(v_event);
 IF (SELECT lifecycle_status FROM public.aac_events WHERE id=v_event)<>'Open' THEN RAISE EXCEPTION 'Publish failed'; END IF;
 PERFORM set_config('shaac.test_role','staff',false);
 v_result:=public.register_for_event(v_event,'S1234567D','Fixture Resident','1980-01-01');
 v_reg:=(v_result->>'id')::uuid;
 IF v_result->>'status'<>'Registered' THEN RAISE EXCEPTION 'First registration not Registered'; END IF;
 BEGIN
   PERFORM public.register_for_event(v_event,'S1234567D','Duplicate','1980-01-01');
   RAISE EXCEPTION 'Duplicate registration unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='Duplicate registration unexpectedly succeeded' THEN RAISE; END IF;
 END;
 PERFORM public.update_event_registration(v_reg,'Updated Resident','1980-01-01',NULL,NULL,NULL,'Regular',NULL);
 IF (SELECT status FROM public.event_registrations WHERE id=v_reg)<>'Registered' THEN RAISE EXCEPTION 'Detail update changed status'; END IF;
 PERFORM public.cancel_event_registration(v_reg,'Synthetic cancellation');
 IF (SELECT status FROM public.event_registrations WHERE id=v_reg)<>'Cancelled' THEN RAISE EXCEPTION 'Cancellation failed'; END IF;
 v_result:=public.register_for_event(v_event,'S1234567D','Re-registered','1980-01-01');
 IF v_result->>'status'<>'Registered' THEN RAISE EXCEPTION 'Re-registration after cancellation failed'; END IF;

 PERFORM set_config('shaac.test_role','admin',false);
 v_after:=pg_get_functiondef('public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)'::regprocedure);
 IF v_after IS DISTINCT FROM v_before THEN RAISE EXCEPTION 'Fixture-level 14-argument upsert_event test-double definition changed'; END IF;

 -- Exercise the preserved 14-argument upsert impact safeguards after the
 -- first registration has populated registration_started_at.
 BEGIN
   PERFORM public.upsert_event(v_event,'fixture event',(now() AT TIME ZONE 'Asia/Singapore')::date+4,
     '10:00','11:00','Fixture venue',ARRAY['Adults'],NULL,1,false,NULL,false,false,NULL);
   RAISE EXCEPTION 'Date change without impact review unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='Date change without impact review unexpectedly succeeded' THEN RAISE; END IF;
 END;
 BEGIN
   PERFORM public.upsert_event(v_event,'fixture event',(now() AT TIME ZONE 'Asia/Singapore')::date+4,
     '10:00','11:00','Fixture venue',ARRAY['Adults'],NULL,1,false,NULL,true,false,NULL);
   RAISE EXCEPTION 'Date change without explicit confirmation unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='Date change without explicit confirmation unexpectedly succeeded' THEN RAISE; END IF;
 END;
 BEGIN
   PERFORM public.upsert_event(v_event,'fixture event',(now() AT TIME ZONE 'Asia/Singapore')::date+4,
     '10:00','11:00','Fixture venue',ARRAY['Adults'],NULL,1,false,NULL,true,true,NULL);
   RAISE EXCEPTION 'Material change without reason unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='Material change without reason unexpectedly succeeded' THEN RAISE; END IF;
 END;
 PERFORM public.upsert_event(v_event,'fixture event',(now() AT TIME ZONE 'Asia/Singapore')::date+4,
   '10:00','11:00','Fixture venue',ARRAY['Adults'],NULL,1,false,NULL,true,true,'approved fixture change');

 -- The INSERT guard is not an UPDATE guard: explicitly document and test that
 -- the confirmed RPCs do not set status. A privileged direct UPDATE is outside
 -- this migration's protection and is not attempted here.
 IF position('p_impact_reviewed' in v_after)=0 OR position('p_confirm_impact' in v_after)=0 OR position('p_change_reason' in v_after)=0 THEN
   RAISE EXCEPTION 'Fixture test-double impact-review safeguards missing after migration';
 END IF;
END $test$;

DO $cron$
DECLARE j record;
BEGIN
 SELECT * INTO j FROM cron.job WHERE jobname='shaac-event-lifecycle-5min';
 IF NOT FOUND THEN RAISE EXCEPTION 'Lifecycle Cron job missing'; END IF;
 IF j.schedule<>'*/5 * * * *' OR btrim(j.command)<>'select public.process_event_lifecycle();'
    OR NOT j.active OR j.username<>current_user THEN
   RAISE EXCEPTION 'Lifecycle Cron job schedule/command/active/role mismatch';
 END IF;
END $cron$;
