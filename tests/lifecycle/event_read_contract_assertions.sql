\set ON_ERROR_STOP on
-- Stage 2D-A local-only read-contract assertions.
-- Requires fixture.sql, Stage 2B-1, Stage 2B-2 and Stage 2C migrations/tests.
-- Synthetic identities and events only; never execute this suite against Supabase.

CREATE TEMP TABLE shaac_2da_ids (
    draft_id uuid,
    open_id uuid,
    closed_id uuid,
    completed_id uuid,
    cancelled_id uuid,
    deleted_id uuid,
    override_id uuid,
    expired_id uuid,
    ended_id uuid,
    full_id uuid,
    started_id uuid
);

DO $stage2da$
DECLARE
    d date := (now() AT TIME ZONE 'Asia/Singapore')::date;
    v_draft uuid;
    v_open uuid;
    v_closed uuid;
    v_completed uuid;
    v_cancelled uuid;
    v_deleted uuid;
    v_override uuid;
    v_expired uuid;
    v_ended uuid;
    v_full uuid;
    v_started uuid;
    v_count bigint;
    v_found boolean;
    v_result text;
BEGIN
    PERFORM set_config('shaac.test_role','admin',false);
    PERFORM set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

    -- One event for each lifecycle status.
    v_draft := public.upsert_event(NULL,'2DA Draft visibility sentinel',d+20,'10:00','11:00','2DA Draft venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    v_open := public.upsert_event(NULL,'2DA Open visibility sentinel',d+21,'10:00','11:00','2DA Open venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_open);
    -- A Cancelled registration on an otherwise Open event proves that history
    -- detection counts cancelled rows without requiring an impossible Draft insert.
    INSERT INTO public.event_registrations(event_id,nric,fullname,dateofbirth,status,cancellation_reason)
    VALUES(v_open,'S1234567D','2DA Open Cancelled History','1980-01-01','Cancelled','Historical cancelled row');

    v_closed := public.upsert_event(NULL,'2DA Closed visibility sentinel',d+22,'10:00','11:00','2DA Closed venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_closed);
    INSERT INTO public.event_registrations(event_id,nric,fullname,dateofbirth,status)
    VALUES(v_closed,'S1234568D','2DA Closed Resident','1980-01-01','Registered');
    PERFORM public.close_event(v_closed);

    v_completed := public.upsert_event(NULL,'2DA Completed visibility sentinel',d+23,'10:00','11:00','2DA Completed venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_completed);
    INSERT INTO public.event_registrations(event_id,nric,fullname,dateofbirth,status)
    VALUES(v_completed,'S1234569D','2DA Completed Resident','1980-01-01','Registered');
    PERFORM public.upsert_event(v_completed,'2DA Completed visibility sentinel',d-2,'10:00','11:00','2DA Completed venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.process_event_lifecycle();

    v_cancelled := public.upsert_event(NULL,'2DA Cancelled visibility sentinel',d+24,'10:00','11:00','2DA Cancelled venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_cancelled);
    INSERT INTO public.event_registrations(event_id,nric,fullname,dateofbirth,status)
    VALUES(v_cancelled,'S1234570D','2DA Cancelled Resident','1980-01-01','Registered');
    PERFORM public.cancel_event(v_cancelled,'Stage 2D-A fixture cancellation');

    v_deleted := public.upsert_event(NULL,'2DA Deleted Draft sentinel',d+25,'10:00','11:00','2DA Deleted venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    UPDATE public.aac_events SET is_deleted=true WHERE id=v_deleted;

    -- Reopened event whose deadline has elapsed: the lifecycle RPC must enable override.
    v_override := public.upsert_event(NULL,'2DA Deadline override sentinel',d+26,'10:00','11:00','2DA Override venue',ARRAY['Adults'],NULL,5,false,clock_timestamp()+interval '2 days',false,false,NULL);
    PERFORM public.publish_event(v_override);
    PERFORM public.upsert_event(v_override,'2DA Deadline override sentinel',d+26,'10:00','11:00','2DA Override venue',ARRAY['Adults'],NULL,5,false,clock_timestamp()-interval '1 minute',false,false,NULL);
    PERFORM public.close_event(v_override);
    PERFORM public.reopen_event(v_override);

    -- Open event with an elapsed deadline and no override must be excluded.
    v_expired := public.upsert_event(NULL,'2DA Expired deadline sentinel',d+27,'10:00','11:00','2DA Expired venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_expired);
    PERFORM public.upsert_event(v_expired,'2DA Expired deadline sentinel',d+27,'10:00','11:00','2DA Expired venue',ARRAY['Adults'],NULL,5,false,clock_timestamp()-interval '1 minute',false,false,NULL);

    -- Open but ended event remains lifecycle Open until the scheduler runs.
    v_ended := public.upsert_event(NULL,'2DA Ended event sentinel',d+28,'10:00','11:00','2DA Ended venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_ended);
    PERFORM public.upsert_event(v_ended,'2DA Ended event sentinel',d-1,'10:00','11:00','2DA Ended venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);

    -- A full Open event must remain selectable (waitlisting is supported).
    v_full := public.upsert_event(NULL,'2DA Full event sentinel',d+29,'10:00','11:00','2DA Full venue',ARRAY['Adults'],NULL,1,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_full);
    INSERT INTO public.event_registrations(event_id,nric,fullname,dateofbirth,status)
    VALUES(v_full,'S1234571D','2DA Full Resident','1980-01-01','Registered');

    -- Event has started but not ended: the registration guard allows it, so selector must too.
    v_started := public.upsert_event(NULL,'2DA Started not ended sentinel',d+30,'10:00','11:00','2DA Started venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_started);
    PERFORM public.upsert_event(v_started,'2DA Started not ended sentinel',d,'00:00','23:59','2DA Started venue',ARRAY['Adults'],NULL,5,false,NULL,false,false,NULL);

    INSERT INTO shaac_2da_ids VALUES
      (v_draft,v_open,v_closed,v_completed,v_cancelled,v_deleted,
       v_override,v_expired,v_ended,v_full,v_started);

    -- 1. Admin sees all five non-deleted lifecycle statuses.
    SELECT count(*) INTO v_count
    FROM public.get_events_for_management(
      ARRAY['Draft','Open','Closed','Completed','Cancelled'],NULL,100,0
    ) m
    WHERE m.id IN (v_draft,v_open,v_closed,v_completed,v_cancelled);
    IF v_count<>5 THEN RAISE EXCEPTION 'Test 1 failed: administrator did not see all five non-deleted statuses (found %).',v_count; END IF;

    -- has_registration_history includes Cancelled-only history.
    IF NOT (SELECT m.has_registration_history
            FROM public.get_events_for_management(ARRAY['Open'],NULL,100,0) m
            WHERE m.id=v_open) THEN
        RAISE EXCEPTION 'Test 1b failed: Cancelled registration row was not counted as registration history.';
    END IF;

    -- 2. Staff default management query excludes Draft.
    PERFORM set_config('shaac.test_role','staff',false);
    PERFORM set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
    IF EXISTS (SELECT 1 FROM public.get_events_for_management(NULL,NULL,100,0) m WHERE m.id=v_draft) THEN
        RAISE EXCEPTION 'Test 2 failed: staff default management query exposed Draft.';
    END IF;

    -- 3. Explicit Draft filter cannot bypass the server-side role restriction.
    IF EXISTS (SELECT 1 FROM public.get_events_for_management(ARRAY['Draft'],NULL,100,0) m WHERE m.id=v_draft) THEN
        RAISE EXCEPTION 'Test 3 failed: explicit Draft filter exposed Draft to staff.';
    END IF;

    -- 4. Deleted events are excluded.
    IF EXISTS (SELECT 1 FROM public.get_events_for_management(NULL,NULL,100,0) m WHERE m.id=v_deleted) THEN
        RAISE EXCEPTION 'Test 4 failed: deleted event appeared in staff management list.';
    END IF;

    -- Description/venue search returns matching management records only.
    IF (SELECT count(*) FROM public.get_events_for_management(NULL,'2DA Closed visibility sentinel',100,0) m
        WHERE m.id=v_closed)<>1 THEN
      RAISE EXCEPTION 'Test 4a failed: description search did not return its matching event.';
    END IF;

    -- Management filter validation and search/pagination are enforced.
    BEGIN
      PERFORM * FROM public.get_events_for_management(ARRAY['NotAStatus'],NULL,50,0);
      RAISE EXCEPTION 'Test 4b failed: invalid lifecycle status filter was accepted.';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM='Test 4b failed: invalid lifecycle status filter was accepted.' THEN RAISE; END IF;
      IF SQLERRM<>'Invalid lifecycle status filter.' THEN RAISE; END IF;
    END;
    BEGIN
      PERFORM * FROM public.get_events_for_management(NULL,NULL,101,0);
      RAISE EXCEPTION 'Test 4c failed: out-of-range page size was accepted.';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM='Test 4c failed: out-of-range page size was accepted.' THEN RAISE; END IF;
      IF SQLERRM NOT LIKE 'Invalid management pagination:%' THEN RAISE; END IF;
    END;

    -- 5-8. Registration selector eligibility for staff and administrators.
    IF NOT EXISTS (SELECT 1 FROM public.get_open_events_for_registration() e WHERE e.id=v_open) THEN
      RAISE EXCEPTION 'Test 5 failed: eligible Open event was absent from staff registration selector.';
    END IF;
    PERFORM set_config('shaac.test_role','admin',false);
    PERFORM set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
    IF NOT EXISTS (SELECT 1 FROM public.get_open_events_for_registration() e WHERE e.id=v_open) THEN
      RAISE EXCEPTION 'Test 5b failed: eligible Open event was absent from administrator registration selector.';
    END IF;
    PERFORM set_config('shaac.test_role','staff',false);
    PERFORM set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
    IF NOT EXISTS (SELECT 1 FROM public.get_open_events_for_registration() e
                   WHERE e.id=v_override AND e.registration_deadline_override) THEN
      RAISE EXCEPTION 'Test 6 failed: reopened event with approved deadline override was excluded.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.get_open_events_for_registration() e WHERE e.id IN (v_expired,v_ended)) THEN
      RAISE EXCEPTION 'Test 7 failed: expired non-override or ended event was selectable.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.get_open_events_for_registration() e WHERE e.id=v_full) THEN
      RAISE EXCEPTION 'Test 8 failed: full Open event was excluded instead of remaining waitlist-selectable.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.get_open_events_for_registration() e WHERE e.id=v_started) THEN
      RAISE EXCEPTION 'Test 8b failed: event that started but has not ended was excluded.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.get_open_events_for_registration() e WHERE e.id IN (v_draft,v_closed,v_completed,v_cancelled,v_deleted)) THEN
      RAISE EXCEPTION 'Test 8c failed: non-eligible lifecycle status or deleted event appeared in registration selector.';
    END IF;

    -- 9. Legacy RPC signature and result contract remain unchanged.
    IF pg_get_function_result('public.get_active_events(boolean)'::regprocedure)
       IS DISTINCT FROM 'TABLE(id uuid, description text, event_date date, start_time time without time zone, end_time time without time zone, venue text, suitable_for text[], note text, max_capacity integer, registered_count bigint, waitlisted_count bigint, in_boundary_only boolean, registration_closes_at timestamp with time zone)' THEN
      RAISE EXCEPTION 'Test 9 failed: legacy get_active_events return contract changed.';
    END IF;

    -- 10. Staff cannot retrieve Draft via either legacy date-filter mode.
    IF EXISTS (SELECT 1 FROM public.get_active_events(false) e WHERE e.id=v_draft)
       OR EXISTS (SELECT 1 FROM public.get_active_events(true) e WHERE e.id=v_draft) THEN
      RAISE EXCEPTION 'Test 10 failed: staff retrieved Draft through legacy get_active_events.';
    END IF;

    -- 11-14. Guessed UUID reads/exports for Draft and deleted events are rejected,
    -- not merely represented by an empty result.
    FOREACH v_result IN ARRAY ARRAY['get_event_registrations','export_event_registrations'] LOOP
      BEGIN
        IF v_result='get_event_registrations' THEN
          PERFORM * FROM public.get_event_registrations(v_draft);
        ELSE
          PERFORM * FROM public.export_event_registrations(v_draft);
        END IF;
        RAISE EXCEPTION 'Test 11/13 failed: % accepted a hidden Draft UUID.',v_result;
      EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE 'Test 11/13 failed:%' THEN RAISE; END IF;
        IF SQLERRM<>'Event not found or not available.' THEN RAISE; END IF;
      END;
      BEGIN
        IF v_result='get_event_registrations' THEN
          PERFORM * FROM public.get_event_registrations(v_deleted);
        ELSE
          PERFORM * FROM public.export_event_registrations(v_deleted);
        END IF;
        RAISE EXCEPTION 'Test 12/14 failed: % accepted a deleted-event UUID.',v_result;
      EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE 'Test 12/14 failed:%' THEN RAISE; END IF;
        IF SQLERRM<>'Event not found or not available.' THEN RAISE; END IF;
      END;
    END LOOP;

    -- 15. Staff retain registration access for Closed, Completed and Cancelled events.
    IF (SELECT count(*) FROM public.get_event_registrations(v_closed))<>1
       OR (SELECT count(*) FROM public.get_event_registrations(v_completed))<>1
       OR (SELECT count(*) FROM public.get_event_registrations(v_cancelled))<>1 THEN
      RAISE EXCEPTION 'Test 15 failed: staff historical registration access was lost.';
    END IF;
    IF (SELECT count(*) FROM public.export_event_registrations(v_closed))<>1
       OR (SELECT count(*) FROM public.export_event_registrations(v_completed))<>1
       OR (SELECT count(*) FROM public.export_event_registrations(v_cancelled))<>1 THEN
      RAISE EXCEPTION 'Test 15b failed: staff historical export access was lost.';
    END IF;

    -- 16. Global lifecycle history never exposes Draft event details.
    IF EXISTS (SELECT 1 FROM public.get_event_lifecycle_history(NULL,NULL,100,0) h WHERE h.event_id=v_draft) THEN
      RAISE EXCEPTION 'Test 16 failed: global staff lifecycle-history query exposed Draft.';
    END IF;

    -- 17. A guessed Draft UUID is rejected for targeted lifecycle-history queries.
    BEGIN
      PERFORM * FROM public.get_event_lifecycle_history(v_draft,NULL,50,0);
      RAISE EXCEPTION 'Test 17 failed: targeted staff lifecycle-history query accepted Draft UUID.';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM='Test 17 failed: targeted staff lifecycle-history query accepted Draft UUID.' THEN RAISE; END IF;
      IF SQLERRM<>'Event not found or not available.' THEN RAISE; END IF;
    END;

    -- 18. Staff can read non-deleted historical lifecycle history.
    IF (SELECT count(*) FROM public.get_event_lifecycle_history(v_closed,NULL,50,0))<1
       OR (SELECT count(*) FROM public.get_event_lifecycle_history(v_completed,NULL,50,0))<1
       OR (SELECT count(*) FROM public.get_event_lifecycle_history(v_cancelled,NULL,50,0))<1 THEN
      RAISE EXCEPTION 'Test 18 failed: staff historical lifecycle-history access was lost.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.get_event_lifecycle_history(NULL,NULL,100,0) h WHERE h.event_id=v_deleted) THEN
      RAISE EXCEPTION 'Test 18b failed: deleted-event history appeared in global staff history.';
    END IF;
    BEGIN
      PERFORM * FROM public.get_event_lifecycle_history(v_deleted,NULL,50,0);
      RAISE EXCEPTION 'Test 18c failed: targeted history accepted deleted-event UUID.';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM='Test 18c failed: targeted history accepted deleted-event UUID.' THEN RAISE; END IF;
      IF SQLERRM<>'Event not found or not available.' THEN RAISE; END IF;
    END;

    -- Unauthenticated and authenticated-but-unauthorised callers are rejected.
    PERFORM set_config('request.jwt.claim.sub','',false);
    BEGIN
      PERFORM * FROM public.get_events_for_management(NULL,NULL,50,0);
      RAISE EXCEPTION 'Test 18c failed: unauthenticated management read was accepted.';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM='Test 18c failed: unauthenticated management read was accepted.' THEN RAISE; END IF;
      IF SQLERRM NOT LIKE 'Access denied:%' THEN RAISE; END IF;
    END;
    PERFORM set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
    PERFORM set_config('shaac.test_role','unauthorised',false);
    BEGIN
      PERFORM * FROM public.get_event_registrations(v_closed);
      RAISE EXCEPTION 'Test 18d failed: unauthorised role read was accepted.';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM='Test 18d failed: unauthorised role read was accepted.' THEN RAISE; END IF;
      IF SQLERRM NOT LIKE 'Access denied:%' THEN RAISE; END IF;
    END;

    -- Admin may inspect Draft registrations and Draft lifecycle history.
    PERFORM set_config('shaac.test_role','admin',false);
    PERFORM set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
    IF (SELECT count(*) FROM public.get_event_registrations(v_draft))<>0
       OR (SELECT count(*) FROM public.get_event_lifecycle_history(v_draft,NULL,50,0))<1 THEN
      RAISE EXCEPTION 'Test 18e failed: administrator Draft inspection was not preserved.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.get_active_events(false) e WHERE e.id=v_draft)
       OR NOT EXISTS (SELECT 1 FROM public.get_active_events(true) e WHERE e.id=v_draft) THEN
      RAISE EXCEPTION 'Test 18f failed: administrator Draft visibility through legacy get_active_events was lost.';
    END IF;
END;
$stage2da$;

-- 19. ACLs: authenticated only; no PUBLIC, anon or service_role execution.
DO $acl$
DECLARE
    v_signature text;
BEGIN
    FOREACH v_signature IN ARRAY ARRAY[
      'public.get_events_for_management(text[],text,integer,integer)',
      'public.get_open_events_for_registration()',
      'public.get_active_events(boolean)',
      'public.get_event_registrations(uuid)',
      'public.export_event_registrations(uuid)',
      'public.get_event_lifecycle_history(uuid,text,integer,integer)'
    ] LOOP
      IF NOT has_function_privilege('authenticated',v_signature,'EXECUTE')
         OR has_function_privilege('anon',v_signature,'EXECUTE')
         OR has_function_privilege('service_role',v_signature,'EXECUTE')
         OR EXISTS (
           SELECT 1 FROM pg_proc p
           CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl,acldefault('f',p.proowner))) a
           WHERE p.oid=to_regprocedure(v_signature)
             AND a.grantee=0 AND a.privilege_type='EXECUTE'
         ) THEN
        RAISE EXCEPTION 'Test 19 failed: function ACL is not authenticated-only for %.',v_signature;
      END IF;
      IF (SELECT pg_get_userbyid(p.proowner) FROM pg_proc p WHERE p.oid=to_regprocedure(v_signature))<>'postgres'
         OR NOT (SELECT p.prosecdef FROM pg_proc p WHERE p.oid=to_regprocedure(v_signature))
         OR NOT EXISTS (
           SELECT 1 FROM pg_proc p, unnest(COALESCE(p.proconfig,ARRAY[]::text[])) c(setting)
           WHERE p.oid=to_regprocedure(v_signature)
             AND replace(c.setting,' ','')='search_path=pg_catalog'
         ) THEN
        RAISE EXCEPTION 'Test 19b failed: function owner, SECURITY DEFINER or safe search_path differs for %.',v_signature;
      END IF;
    END LOOP;
END;
$acl$;

-- 20. Direct table grants and RLS policies are unchanged from the local fixture.
DO $table_acl$
BEGIN
    IF NOT has_table_privilege('authenticated','public.aac_events','SELECT')
       OR NOT has_table_privilege('authenticated','public.aac_events','UPDATE')
       OR NOT has_table_privilege('service_role','public.aac_events','SELECT')
       OR NOT has_table_privilege('service_role','public.aac_events','UPDATE')
       OR has_table_privilege('anon','public.aac_events','SELECT')
       OR has_table_privilege('anon','public.aac_events','UPDATE')
       OR NOT has_table_privilege('authenticated','public.event_registrations','SELECT')
       OR NOT has_table_privilege('authenticated','public.event_registrations','UPDATE')
       OR NOT has_table_privilege('service_role','public.event_registrations','SELECT')
       OR NOT has_table_privilege('service_role','public.event_registrations','UPDATE')
       OR has_table_privilege('anon','public.event_registrations','SELECT')
       OR has_table_privilege('anon','public.event_registrations','UPDATE') THEN
        RAISE EXCEPTION 'Test 20 failed: direct event/registration table ACLs differ from fixture baseline.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname='public' AND tablename IN ('aac_events','event_registrations')
    ) THEN
      RAISE EXCEPTION 'Test 20b failed: Stage 2D-A unexpectedly added or changed direct table RLS policies in the local fixture.';
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.event_lifecycle_history'::regclass)
       OR has_table_privilege('authenticated','public.event_lifecycle_history','SELECT')
       OR has_table_privilege('anon','public.event_lifecycle_history','SELECT')
       OR has_table_privilege('service_role','public.event_lifecycle_history','SELECT') THEN
      RAISE EXCEPTION 'Test 20c failed: Stage 2B lifecycle-history table RLS/ACL protections were broadened.';
    END IF;
END;
$table_acl$;

SELECT 'Stage 2D-A event read-contract assertions completed.' AS result;
