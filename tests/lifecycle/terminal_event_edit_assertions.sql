\set ON_ERROR_STOP on
-- Local-only Stage 2C acceptance assertions. Requires fixture.sql and all Stage 2B migrations.
-- Tests are intentionally synthetic; never point tests/lifecycle/run.sh at Supabase.

CREATE TABLE public.shaac_fixture_terminal_edit_ids (
  closed_id uuid, cancelled_id uuid, completed_id uuid, open_id uuid, draft_id uuid
);
GRANT SELECT ON public.shaac_fixture_terminal_edit_ids TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.fixture_fail_event_edit_history()
RETURNS trigger
LANGUAGE plpgsql
AS $fixture$
BEGIN
  IF NEW.edit_reason = 'force rollback' THEN
    RAISE EXCEPTION 'fixture forced terminal edit audit failure';
  END IF;
  RETURN NEW;
END;
$fixture$;

CREATE TRIGGER fixture_fail_event_edit_history
BEFORE INSERT ON public.event_edit_history
FOR EACH ROW EXECUTE FUNCTION public.fixture_fail_event_edit_history();

DO $terminal_edit$
DECLARE
  d date := (now() AT TIME ZONE 'Asia/Singapore')::date;
  c uuid; x uuid; z uuid; o uuid; dr uuid;
  v jsonb; n bigint; old_desc text;
  v_lifecycle_before bigint;
  v_change_history_count bigint;
  v_edit_operation_id uuid;
  v_edit_field_count integer;
BEGIN
  PERFORM set_config('shaac.test_role','admin',false);
  PERFORM set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

  -- 1 Closed edit; preserve one existing registration for test 18.
  c := public.upsert_event_v2(NULL,'Closed original',d+6,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
  PERFORM public.publish_event(c);
  v := public.register_for_event(c,'S1234567D','Resident','1980-01-01');
  IF v->>'status' <> 'Registered' THEN RAISE EXCEPTION 'Test 18 setup failed'; END IF;
  PERFORM public.close_event(c);
  SELECT count(*) INTO v_lifecycle_before FROM public.event_lifecycle_history WHERE event_id=c;
  PERFORM public.upsert_event_v2(c,'Closed corrected',d+6,'10:00','11:00','Venue corrected',ARRAY['Adults'],NULL,10,false,NULL,false,true,'Stage 1 reason unchanged',' ' || chr(9) || 'Terminal edit reason separate' || chr(10) || ' ');
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=c) <> 'Closed'
     OR (SELECT count(*) FROM public.event_lifecycle_history WHERE event_id=c) <> v_lifecycle_before THEN
    RAISE EXCEPTION 'Test 1/18 failed: content edit changed lifecycle status or added a lifecycle-transition audit.';
  END IF;

  -- 2 Cancelled edit.
  x := public.upsert_event_v2(NULL,'Cancelled original',d+7,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
  PERFORM public.publish_event(x);
  PERFORM public.cancel_event(x,'Cancellation reason');
  PERFORM public.upsert_event_v2(x,'Cancelled corrected',d+7,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,'Cancelled edit reason');
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=x) <> 'Cancelled' THEN RAISE EXCEPTION 'Test 2 failed'; END IF;

  -- 3 Completed edit through the scheduler.
  z := public.upsert_event_v2(NULL,'Completed original',d+8,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
  PERFORM public.publish_event(z);
  PERFORM public.upsert_event(z,'Completed original',d-1,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL);
  PERFORM public.process_event_lifecycle();
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=z) <> 'Completed' THEN RAISE EXCEPTION 'Test 3 setup failed'; END IF;
  PERFORM public.upsert_event_v2(z,'Completed corrected',d-1,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,'Completed edit reason');
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=z) <> 'Completed' THEN RAISE EXCEPTION 'Test 3 failed'; END IF;

  -- 4 Missing reason; 5 whitespace reason.
  SELECT description INTO old_desc FROM public.aac_events WHERE id=c;
  BEGIN
    PERFORM public.upsert_event_v2(c,'Missing reason',d+6,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
    RAISE EXCEPTION 'Test 4 failed: missing reason accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 4 failed: missing reason accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'A non-blank terminal-event edit reason is required%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.upsert_event_v2(c,'Whitespace reason',d+6,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,'  ' || chr(9) || chr(10));
    RAISE EXCEPTION 'Test 5 failed: whitespace reason accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 5 failed: whitespace reason accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'A non-blank terminal-event edit reason is required%' THEN RAISE; END IF;
  END;
  IF (SELECT description FROM public.aac_events WHERE id=c) IS DISTINCT FROM old_desc THEN RAISE EXCEPTION 'Tests 4/5 changed data'; END IF;

  -- 6 Staff RPC rejection.
  PERFORM set_config('shaac.test_role','staff',false);
  PERFORM set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
  BEGIN
    PERFORM public.upsert_event_v2(c,'Staff attempt',d+6,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,'Reason');
    RAISE EXCEPTION 'Test 6 failed: staff accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 6 failed: staff accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Access denied: authenticated administrator required%' THEN RAISE; END IF;
  END;
  PERFORM set_config('shaac.test_role','admin',false);
  PERFORM set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

  -- 10 Successful marker is consumed; a second direct update is rejected.
  IF EXISTS(SELECT 1 FROM shaac_private.terminal_event_edit_marker WHERE event_id=c) THEN RAISE EXCEPTION 'Test 10 failed: marker remains'; END IF;
  BEGIN
    UPDATE public.aac_events SET description='Marker reuse' WHERE id=c;
    RAISE EXCEPTION 'Test 10 failed: marker reused';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 10 failed: marker reused' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Terminal-event content changes require the authorised upsert_event_v2 RPC%' THEN RAISE; END IF;
  END;

  -- 11 Mismatched transaction/backend markers do not authorise an update.
  INSERT INTO shaac_private.terminal_event_edit_marker(transaction_id,backend_pid,event_id,actor_user_id,edit_operation_id,edit_reason)
  VALUES
    (txid_current()+1,pg_backend_pid(),c,auth.uid(),gen_random_uuid(),'Wrong transaction'),
    (txid_current(),pg_backend_pid()+1,c,auth.uid(),gen_random_uuid(),'Wrong backend'),
    (txid_current(),pg_backend_pid(),x,auth.uid(),gen_random_uuid(),'Wrong event'),
    (txid_current(),pg_backend_pid(),c,'22222222-2222-4222-8222-222222222222',gen_random_uuid(),'Wrong actor');
  BEGIN
    UPDATE public.aac_events SET description='Wrong marker binding' WHERE id=c;
    RAISE EXCEPTION 'Test 11 failed: mismatched marker accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 11 failed: mismatched marker accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Terminal-event content changes require the authorised upsert_event_v2 RPC%' THEN RAISE; END IF;
  END;
  DELETE FROM shaac_private.terminal_event_edit_marker
  WHERE edit_reason IN ('Wrong transaction','Wrong backend','Wrong event','Wrong actor');

  -- 12 No-op creates no field-level or terminal-edit audit row and leaves no marker.
  SELECT count(*) INTO n FROM public.event_edit_history WHERE event_id=c;
  SELECT count(*) INTO v_change_history_count FROM public.event_change_history WHERE event_id=c;
  PERFORM public.upsert_event_v2(c,' Closed corrected ',d+6,'10:00','11:00',' Venue corrected ',ARRAY['Adults'],'   ',10,false,NULL,false,false,NULL,NULL);
  IF (SELECT count(*) FROM public.event_edit_history WHERE event_id=c)<>n
     OR (SELECT count(*) FROM public.event_change_history WHERE event_id=c)<>v_change_history_count
     OR EXISTS(SELECT 1 FROM shaac_private.terminal_event_edit_marker WHERE event_id=c) THEN
    RAISE EXCEPTION 'Test 12 failed';
  END IF;

  -- 13 A failure after marker creation/consumption rolls back content,
  -- both audit streams and the marker in the same transaction.
  SELECT description INTO old_desc FROM public.aac_events WHERE id=c;
  SELECT count(*) INTO n FROM public.event_edit_history WHERE event_id=c;
  SELECT count(*) INTO v_change_history_count FROM public.event_change_history WHERE event_id=c;
  BEGIN
    PERFORM public.upsert_event_v2(c,'Rollback must preserve old content',d+6,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,'force rollback');
    RAISE EXCEPTION 'Test 13 failed: forced audit failure did not abort the edit';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 13 failed: forced audit failure did not abort the edit' THEN RAISE; END IF;
    IF SQLERRM <> 'fixture forced terminal edit audit failure' THEN RAISE; END IF;
  END;
  IF (SELECT description FROM public.aac_events WHERE id=c) IS DISTINCT FROM old_desc
     OR (SELECT count(*) FROM public.event_edit_history WHERE event_id=c) <> n
     OR (SELECT count(*) FROM public.event_change_history WHERE event_id=c) <> v_change_history_count
     OR EXISTS (SELECT 1 FROM shaac_private.terminal_event_edit_marker WHERE event_id=c) THEN
    RAISE EXCEPTION 'Test 13 failed: rollback did not restore content/audit/marker state';
  END IF;

  -- 14 Draft creation and 15 Open editing remain supported.
  dr := public.upsert_event_v2(NULL,'Draft',d+9,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=dr)<>'Draft' THEN RAISE EXCEPTION 'Test 14 failed'; END IF;
  o := public.upsert_event_v2(NULL,'Open original',d+10,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
  PERFORM public.publish_event(o);
  PERFORM public.upsert_event_v2(o,'Open corrected',d+10,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=o)<>'Open' THEN RAISE EXCEPTION 'Test 15 failed'; END IF;

  -- 16 Stage 1 impact review, confirmation and p_change_reason pass-through.
  v := public.register_for_event(o,'S7654321D','Impact Resident','1980-01-01');
  BEGIN
    PERFORM public.upsert_event_v2(o,'Open corrected',d+11,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,false,false,NULL,NULL);
    RAISE EXCEPTION 'Test 16 failed: missing impact review accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 16 failed: missing impact review accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Impact review required%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.upsert_event_v2(o,'Open corrected',d+11,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,true,false,'Stage 1 reason',NULL);
    RAISE EXCEPTION 'Test 16 failed: missing confirmation accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 16 failed: missing confirmation accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Impact confirmation required%' THEN RAISE; END IF;
  END;
  PERFORM public.upsert_event_v2(o,'Open corrected',d+11,'10:00','11:00','Venue',ARRAY['Adults'],NULL,10,false,NULL,true,true,'Stage 1 reason preserved exactly',NULL);
  IF NOT EXISTS(SELECT 1 FROM public.shaac_fixture_upsert_calls WHERE event_id=o AND change_reason='Stage 1 reason preserved exactly') THEN
    RAISE EXCEPTION 'Test 16 failed: p_change_reason was not passed unchanged';
  END IF;

  -- 17 Both reasons remain independent; one terminal edit records two
  -- changed fields under one operation ID with exact old/new values.
  SELECT edit_operation_id INTO v_edit_operation_id
  FROM public.event_edit_history
  WHERE event_id=c AND field_name='description'
    AND edit_reason='Terminal edit reason separate'
    AND old_value=to_jsonb('Closed original'::text)
    AND new_value=to_jsonb('Closed corrected'::text);

  SELECT count(*) INTO v_edit_field_count
  FROM public.event_edit_history
  WHERE event_id=c
    AND edit_operation_id=v_edit_operation_id
    AND edit_reason='Terminal edit reason separate';

  IF v_edit_operation_id IS NULL OR v_edit_field_count <> 2
     OR NOT EXISTS(
       SELECT 1 FROM public.event_change_history
       WHERE event_id=c AND field_name='description'
         AND reason='Stage 1 reason unchanged'
         AND old_value=to_jsonb('Closed original'::text)
         AND new_value=to_jsonb('Closed corrected'::text)
     )
     OR NOT EXISTS(
       SELECT 1 FROM public.event_edit_history
       WHERE event_id=c AND edit_operation_id=v_edit_operation_id
         AND edit_reason='Terminal edit reason separate'
         AND field_name='description'
         AND old_value=to_jsonb('Closed original'::text)
         AND new_value=to_jsonb('Closed corrected'::text)
     )
     OR NOT EXISTS(
       SELECT 1 FROM public.event_edit_history
       WHERE event_id=c AND edit_operation_id=v_edit_operation_id
         AND edit_reason='Terminal edit reason separate'
         AND field_name='venue'
         AND old_value=to_jsonb('Venue'::text)
         AND new_value=to_jsonb('Venue corrected'::text)
     ) THEN
    RAISE EXCEPTION 'Test 17 failed: two field audit rows do not share one operation/reason with correct old/new values, or Stage 1 reason was not retained.';
  END IF;

  -- 18 Lifecycle and registration rows/statuses are preserved.
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=c)<>'Closed'
     OR (SELECT count(*) FROM public.event_registrations WHERE event_id=c)<>1
     OR (SELECT status FROM public.event_registrations WHERE event_id=c LIMIT 1)<>'Registered' THEN
    RAISE EXCEPTION 'Test 18 failed';
  END IF;

  INSERT INTO public.shaac_fixture_terminal_edit_ids VALUES(c,x,z,o,dr);
END;
$terminal_edit$;

-- 7/8 Direct authenticated and service_role content updates must be rejected
-- by the content trigger itself. The fixture grants table UPDATE to both roles.
SET ROLE authenticated;
DO $direct_authenticated$
DECLARE v_id uuid;
BEGIN
  SELECT closed_id INTO v_id FROM public.shaac_fixture_terminal_edit_ids;
  BEGIN
    UPDATE public.aac_events SET description='Authenticated bypass' WHERE id=v_id;
    RAISE EXCEPTION 'Test 7 failed: direct authenticated update accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 7 failed: direct authenticated update accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Terminal-event content changes require the authorised upsert_event_v2 RPC%' THEN RAISE; END IF;
  END;
END;
$direct_authenticated$;
RESET ROLE;

SET ROLE service_role;
DO $direct_service_role$
DECLARE v_id uuid;
BEGIN
  SELECT closed_id INTO v_id FROM public.shaac_fixture_terminal_edit_ids;
  BEGIN
    UPDATE public.aac_events SET description='Service role bypass' WHERE id=v_id;
    RAISE EXCEPTION 'Test 8 failed: direct service_role update accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 8 failed: direct service_role update accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Terminal-event content changes require the authorised upsert_event_v2 RPC%' THEN RAISE; END IF;
  END;
END;
$direct_service_role$;
RESET ROLE;

-- 9 The Stage 2B lifecycle guard independently rejects direct status mutation.
SET ROLE authenticated;
DO $direct_lifecycle$
DECLARE v_id uuid;
BEGIN
  SELECT closed_id INTO v_id FROM public.shaac_fixture_terminal_edit_ids;
  BEGIN
    UPDATE public.aac_events SET lifecycle_status='Open' WHERE id=v_id;
    RAISE EXCEPTION 'Test 9 failed: direct lifecycle update accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Test 9 failed: direct lifecycle update accepted' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE 'Direct lifecycle status/override updates are prohibited%' THEN RAISE; END IF;
  END;
END;
$direct_lifecycle$;
RESET ROLE;

-- Verify marker and wrapper ACLs.
DO $acl$
BEGIN
  IF (SELECT pg_get_userbyid(relowner) FROM pg_class WHERE oid='shaac_private.terminal_event_edit_marker'::regclass) <> 'postgres'
     OR (SELECT pg_get_userbyid(relowner) FROM pg_class WHERE oid='public.event_edit_history'::regclass) <> 'postgres'
     OR (SELECT pg_get_userbyid(proowner) FROM pg_proc WHERE oid='public.upsert_event_v2(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text,text)'::regprocedure) <> 'postgres' THEN
    RAISE EXCEPTION 'Stage 2C ownership failure: expected postgres ownership of marker, audit table and wrapper.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM unnest(ARRAY['anon','authenticated','service_role']::text[]) AS r(role_name)
    CROSS JOIN unnest(ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER']::text[]) AS p(privilege_name)
    WHERE has_table_privilege(r.role_name,'shaac_private.terminal_event_edit_marker',p.privilege_name)
  ) THEN
    RAISE EXCEPTION 'Marker ACL failure: an application role has marker-table privileges.';
  END IF;
  IF NOT has_table_privilege('authenticated','public.event_edit_history','SELECT')
     OR has_table_privilege('anon','public.event_edit_history','SELECT')
     OR has_table_privilege('service_role','public.event_edit_history','SELECT')
     OR has_table_privilege('authenticated','public.event_edit_history','INSERT')
     OR has_table_privilege('authenticated','public.event_edit_history','UPDATE')
     OR has_table_privilege('authenticated','public.event_edit_history','DELETE')
     OR has_table_privilege('authenticated','public.event_edit_history','TRUNCATE')
     OR has_table_privilege('service_role','public.event_edit_history','INSERT')
     OR has_table_privilege('service_role','public.event_edit_history','UPDATE')
     OR has_table_privilege('service_role','public.event_edit_history','DELETE')
     OR has_table_privilege('service_role','public.event_edit_history','TRUNCATE') THEN
    RAISE EXCEPTION 'Event edit history ACL failure: expected admin-readable, application-write-protected audit table.';
  END IF;
  IF NOT has_function_privilege('authenticated',
       'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)',
       'EXECUTE')
     OR has_function_privilege('anon',
       'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)',
       'EXECUTE')
     OR has_function_privilege('service_role',
       'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)',
       'EXECUTE') THEN
    RAISE EXCEPTION 'Stage 1 upsert ACL failure: existing grants were not preserved.';
  END IF;
  IF NOT has_function_privilege('authenticated',
       'public.upsert_event_v2(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text,text)',
       'EXECUTE')
     OR has_function_privilege('anon',
       'public.upsert_event_v2(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text,text)',
       'EXECUTE')
     OR has_function_privilege('service_role',
       'public.upsert_event_v2(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text,text)',
       'EXECUTE') THEN
    RAISE EXCEPTION 'Wrapper ACL failure: only authenticated may execute the controlled RPC.';
  END IF;
END;
$acl$;

SELECT 'Stage 2C terminal event edit assertions completed.' AS result;
