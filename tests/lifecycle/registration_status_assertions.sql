\set ON_ERROR_STOP on
SELECT set_config('shaac.test_role','staff',false);
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

DO $marker_acl$
BEGIN
    IF has_schema_privilege('authenticated','shaac_private','USAGE')
       OR has_schema_privilege('service_role','shaac_private','USAGE')
       OR has_table_privilege('authenticated','shaac_private.registration_status_marker','INSERT')
       OR has_table_privilege('service_role','shaac_private.registration_status_marker','INSERT') THEN
        RAISE EXCEPTION 'An application role can access or issue private registration status markers.';
    END IF;
END;
$marker_acl$;

DO $registration_status_guard$
DECLARE
    v_cancel_event uuid;
    v_reg_registered uuid;
    v_reg_waitlisted uuid;
    v_reg_re_registered uuid;
    v_promotion_event uuid;
    v_p1 uuid;
    v_p2 uuid;
    v_p3 uuid;
    v_result jsonb;
BEGIN
    -- Event creation is admin-only; create before returning to staff for registrations.
    PERFORM set_config('shaac.test_role','admin',false);
    v_cancel_event := public.upsert_event(NULL,'status guard cancellation event',
        (now() AT TIME ZONE 'Asia/Singapore')::date+6,'10:00','11:00',
        'Fixture venue',NULL,NULL,1,false,NULL,false,false,NULL);
    PERFORM set_config('shaac.test_role','admin',false);
    PERFORM public.publish_event(v_cancel_event);
    PERFORM set_config('shaac.test_role','staff',false);

    v_result := public.register_for_event(v_cancel_event,'S1111111A','Registered person','1980-01-01');
    v_reg_registered := (v_result->>'id')::uuid;
    v_result := public.register_for_event(v_cancel_event,'S2222222B','Waitlisted person','1980-01-02');
    v_reg_waitlisted := (v_result->>'id')::uuid;
    IF (SELECT status FROM public.event_registrations WHERE id=v_reg_registered)<>'Registered'
       OR (SELECT status FROM public.event_registrations WHERE id=v_reg_waitlisted)<>'Waitlisted' THEN
        RAISE EXCEPTION 'Cancellation fixture did not create Registered and Waitlisted rows.';
    END IF;

    PERFORM public.cancel_event_registration(v_reg_registered,'Registered cancellation test');
    IF (SELECT status FROM public.event_registrations WHERE id=v_reg_registered)<>'Cancelled'
       OR (SELECT cancellation_reason FROM public.event_registrations WHERE id=v_reg_registered)<>'Registered cancellation test'
       OR (SELECT cancelled_by FROM public.event_registrations WHERE id=v_reg_registered)
            IS DISTINCT FROM auth.uid()
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_reg_registered) THEN
        RAISE EXCEPTION 'Registered -> Cancelled RPC path or audit fields failed.';
    END IF;

    PERFORM public.cancel_event_registration(v_reg_waitlisted,'Waitlisted cancellation test');
    IF (SELECT status FROM public.event_registrations WHERE id=v_reg_waitlisted)<>'Cancelled'
       OR (SELECT cancelled_by FROM public.event_registrations WHERE id=v_reg_waitlisted)
            IS DISTINCT FROM auth.uid()
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_reg_waitlisted) THEN
        RAISE EXCEPTION 'Waitlisted -> Cancelled RPC path or audit fields failed.';
    END IF;

    -- Re-registration creates a new registration row; it does not reactivate the
    -- historical Cancelled row.
    v_result := public.register_for_event(v_cancel_event,'S1111111A','Registered person again','1980-01-01');
    v_reg_re_registered := (v_result->>'id')::uuid;
    IF v_reg_re_registered=v_reg_registered
       OR (SELECT status FROM public.event_registrations WHERE id=v_reg_registered)<>'Cancelled'
       OR (SELECT status FROM public.event_registrations WHERE id=v_reg_re_registered)<>'Registered' THEN
        RAISE EXCEPTION 'Re-registration after cancellation did not create a distinct row.';
    END IF;

    -- Event creation is admin-only; create before returning to staff for registrations.
    PERFORM set_config('shaac.test_role','admin',false);
    v_promotion_event := public.upsert_event(NULL,'status guard promotion event',
        (now() AT TIME ZONE 'Asia/Singapore')::date+7,'10:00','11:00',
        'Fixture venue',NULL,NULL,1,false,NULL,false,false,NULL);
    PERFORM set_config('shaac.test_role','admin',false);
    PERFORM public.publish_event(v_promotion_event);
    PERFORM set_config('shaac.test_role','staff',false);

    v_result := public.register_for_event(v_promotion_event,'S3333333C','First registrant','1980-01-03');
    v_p1 := (v_result->>'id')::uuid;
    v_result := public.register_for_event(v_promotion_event,'S4444444D','First waitlisted','1980-01-04');
    v_p2 := (v_result->>'id')::uuid;
    v_result := public.register_for_event(v_promotion_event,'S5555555E','Second waitlisted','1980-01-05');
    v_p3 := (v_result->>'id')::uuid;
    UPDATE public.event_registrations SET created_at=now()-interval '2 minutes' WHERE id=v_p2;
    UPDATE public.event_registrations SET created_at=now()-interval '1 minute' WHERE id=v_p3;

    PERFORM set_config('shaac.test_role','admin',false);
    BEGIN
        PERFORM public.promote_waitlisted_member(v_p2);
        RAISE EXCEPTION 'Promotion succeeded while event capacity was full.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Promotion succeeded while event capacity was full.' THEN RAISE; END IF;
    END;
    IF (SELECT status FROM public.event_registrations WHERE id=v_p2)<>'Waitlisted'
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_p2) THEN
        RAISE EXCEPTION 'Capacity rejection changed status or left an authorisation marker.';
    END IF;

    PERFORM set_config('shaac.test_role','staff',false);
    PERFORM public.cancel_event_registration(v_p1,'Free capacity for promotion test');
    PERFORM set_config('shaac.test_role','admin',false);
    BEGIN
        PERFORM public.promote_waitlisted_member(v_p3);
        RAISE EXCEPTION 'Non-earliest waitlisted registration was promoted.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Non-earliest waitlisted registration was promoted.' THEN RAISE; END IF;
    END;
    IF (SELECT status FROM public.event_registrations WHERE id=v_p3)<>'Waitlisted'
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_p3) THEN
        RAISE EXCEPTION 'Rejected non-earliest promotion changed status or left a marker.';
    END IF;

    v_result := public.promote_waitlisted_member(v_p2);
    IF v_result->>'status'<>'Registered'
       OR v_result->>'over_capacity'<>'false'
       OR (SELECT status FROM public.event_registrations WHERE id=v_p2)<>'Registered'
       OR (SELECT promoted_at FROM public.event_registrations WHERE id=v_p2) IS NULL
       OR (SELECT promoted_by FROM public.event_registrations WHERE id=v_p2) IS DISTINCT FROM auth.uid()
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_p2) THEN
        RAISE EXCEPTION 'Earliest eligible promotion failed or audit fields/JSON changed.';
    END IF;

    -- Participant-detail updates remain available and do not alter status.
    PERFORM set_config('shaac.test_role','staff',false);
    PERFORM public.update_event_registration(v_p2,'Updated promoted person','1980-01-04',
        NULL,NULL,NULL,'Regular','detail-only test');
    IF (SELECT status FROM public.event_registrations WHERE id=v_p2)<>'Registered'
       OR (SELECT comments FROM public.event_registrations WHERE id=v_p2)<>'detail-only test' THEN
        RAISE EXCEPTION 'Participant-detail update changed status or failed.';
    END IF;

    -- A Cancelled row cannot be reactivated or moved to Waitlisted.
    BEGIN
        UPDATE public.event_registrations SET status='Registered' WHERE id=v_reg_registered;
        RAISE EXCEPTION 'Cancelled -> Registered direct update unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Cancelled -> Registered direct update unexpectedly succeeded.' THEN RAISE; END IF;
    END;
    BEGIN
        UPDATE public.event_registrations SET status='Waitlisted' WHERE id=v_reg_registered;
        RAISE EXCEPTION 'Cancelled -> Waitlisted direct update unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Cancelled -> Waitlisted direct update unexpectedly succeeded.' THEN RAISE; END IF;
    END;

    -- Registered -> Waitlisted is also prohibited.
    BEGIN
        UPDATE public.event_registrations SET status='Waitlisted' WHERE id=v_reg_re_registered;
        RAISE EXCEPTION 'Registered -> Waitlisted direct update unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Registered -> Waitlisted direct update unexpectedly succeeded.' THEN RAISE; END IF;
    END;

    -- Exact marker mismatch by registration ID must not authorise a transition.
    INSERT INTO shaac_private.registration_status_marker
        (transaction_id,backend_pid,registration_id,old_status,new_status,operation)
    VALUES (txid_current(),pg_backend_pid(),gen_random_uuid(),'Registered','Cancelled','cancellation');
    BEGIN
        UPDATE public.event_registrations SET status='Cancelled' WHERE id=v_reg_re_registered;
        RAISE EXCEPTION 'Mismatched registration marker unexpectedly authorised update.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Mismatched registration marker unexpectedly authorised update.' THEN RAISE; END IF;
    END;
    DELETE FROM shaac_private.registration_status_marker
    WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid();

    -- Exact registration ID but mismatched old/new status pair must not authorise.
    INSERT INTO shaac_private.registration_status_marker
        (transaction_id,backend_pid,registration_id,old_status,new_status,operation)
    VALUES (txid_current(),pg_backend_pid(),v_reg_re_registered,'Waitlisted','Cancelled','cancellation');
    BEGIN
        UPDATE public.event_registrations SET status='Cancelled' WHERE id=v_reg_re_registered;
        RAISE EXCEPTION 'Mismatched status-pair marker unexpectedly authorised update.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Mismatched status-pair marker unexpectedly authorised update.' THEN RAISE; END IF;
    END;
    DELETE FROM shaac_private.registration_status_marker
    WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid();

    -- A valid marker is consumed once. A subsequent direct transition cannot reuse it.
    INSERT INTO shaac_private.registration_status_marker
        (transaction_id,backend_pid,registration_id,old_status,new_status,operation)
    VALUES (txid_current(),pg_backend_pid(),v_reg_re_registered,'Registered','Cancelled','cancellation');
    UPDATE public.event_registrations SET status='Cancelled',
        cancellation_reason='single-use marker test',cancelled_by=auth.uid()
    WHERE id=v_reg_re_registered;
    IF EXISTS (SELECT 1 FROM shaac_private.registration_status_marker
        WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid()
          AND registration_id=v_reg_re_registered) THEN
        RAISE EXCEPTION 'Consumed marker remained available for reuse.';
    END IF;
    BEGIN
        UPDATE public.event_registrations SET status='Registered' WHERE id=v_reg_re_registered;
        RAISE EXCEPTION 'A consumed marker authorised a second status transition.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='A consumed marker authorised a second status transition.' THEN RAISE; END IF;
    END;
END;
$registration_status_guard$;

-- Direct UPDATE attempts under both application roles must fail even when the
-- authenticated role represents an administrator and service_role bypasses RLS.
SELECT set_config('shaac.test_role','admin',false);
SET ROLE authenticated;
DO $authenticated_direct$
DECLARE v_id uuid;
BEGIN
    SELECT id INTO v_id FROM public.event_registrations WHERE status='Registered' LIMIT 1;
    IF v_id IS NULL THEN RAISE EXCEPTION 'No Registered fixture row for authenticated direct-update test.'; END IF;
    BEGIN
        UPDATE public.event_registrations SET status='Cancelled',
            cancellation_reason='unauthorised direct update' WHERE id=v_id;
        RAISE EXCEPTION 'Authenticated administrator direct status update unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Authenticated administrator direct status update unexpectedly succeeded.' THEN RAISE; END IF;
    END;
END;
$authenticated_direct$;
RESET ROLE;

SET ROLE service_role;
DO $service_direct$
DECLARE v_id uuid;
BEGIN
    SELECT id INTO v_id FROM public.event_registrations WHERE status='Registered' LIMIT 1;
    IF v_id IS NULL THEN RAISE EXCEPTION 'No Registered fixture row for service_role direct-update test.'; END IF;
    BEGIN
        UPDATE public.event_registrations SET status='Cancelled',
            cancellation_reason='service_role direct update' WHERE id=v_id;
        RAISE EXCEPTION 'service_role direct status update unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='service_role direct status update unexpectedly succeeded.' THEN RAISE; END IF;
    END;
END;
$service_direct$;
RESET ROLE;

-- Force a zero-row UPDATE after the guard has consumed its marker. The RPC's
-- NOT FOUND exception must roll the marker insertion/deletion back atomically.
CREATE OR REPLACE FUNCTION public.fixture_registration_update_fault()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_mode text;
BEGIN
    IF NEW.id::text IS DISTINCT FROM current_setting('shaac.fixture_fault_reg',true) THEN
        RETURN NEW;
    END IF;
    v_mode:=current_setting('shaac.fixture_fault_mode',true);
    IF v_mode='skip' THEN RETURN NULL; END IF;
    IF v_mode='raise' THEN RAISE EXCEPTION 'fixture forced registration update exception'; END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER zz_fixture_registration_update_fault
BEFORE UPDATE OF status ON public.event_registrations
FOR EACH ROW EXECUTE FUNCTION public.fixture_registration_update_fault();

CREATE OR REPLACE FUNCTION public.fixture_registration_nested_status_update()
RETURNS trigger LANGUAGE plpgsql AS $nested$
DECLARE
    v_nested_id uuid;
BEGIN
    IF NEW.status='Cancelled'
       AND NEW.id::text=current_setting('shaac.fixture_fault_reg',true)
       AND current_setting('shaac.fixture_fault_mode',true)='nested' THEN
        v_nested_id:=current_setting('shaac.fixture_nested_target_reg',true)::uuid;
        -- The outer marker is for A; this otherwise-permitted transition targets B.
        UPDATE public.event_registrations SET status='Cancelled'
        WHERE id=v_nested_id AND status='Registered';
    END IF;
    RETURN NULL;
END $nested$;
CREATE TRIGGER fixture_registration_nested_status_update
AFTER UPDATE OF status ON public.event_registrations
FOR EACH ROW EXECUTE FUNCTION public.fixture_registration_nested_status_update();

DO $marker_rollback$
DECLARE
    v_event uuid;
    v_id uuid;
    v_nested_id uuid;
    v_result jsonb;
    v_prom_event uuid;
    v_prom_first uuid;
    v_prom_id uuid;
    v_prom_result jsonb;
BEGIN
    PERFORM set_config('shaac.test_role','admin',false);
    v_event:=public.upsert_event(NULL,'marker rollback event',
        (now() AT TIME ZONE 'Asia/Singapore')::date+8,'10:00','11:00',
        'Fixture venue',NULL,NULL,2,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_event);
    PERFORM set_config('shaac.test_role','staff',false);
    v_result:=public.register_for_event(v_event,'S6666666F','Rollback resident A','1980-01-06');
    v_id:=(v_result->>'id')::uuid;
    v_result:=public.register_for_event(v_event,'S9999999J','Rollback resident B','1980-01-09');
    v_nested_id:=(v_result->>'id')::uuid;
    IF (SELECT status FROM public.event_registrations WHERE id=v_id)<>'Registered'
       OR (SELECT status FROM public.event_registrations WHERE id=v_nested_id)<>'Registered' THEN
        RAISE EXCEPTION 'Nested fixture requires both registrations to start Registered.';
    END IF;

    -- Zero-row update path.
    PERFORM set_config('shaac.fixture_fault_reg',v_id::text,true);
    PERFORM set_config('shaac.fixture_fault_mode','skip',true);
    BEGIN
        PERFORM public.cancel_event_registration(v_id,'zero row test');
        RAISE EXCEPTION 'Zero-row cancellation unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Zero-row cancellation unexpectedly succeeded.' THEN RAISE; END IF;
    END;
    IF (SELECT status FROM public.event_registrations WHERE id=v_id)<>'Registered'
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_id) THEN
        RAISE EXCEPTION 'Zero-row cancellation left changed state or an authorisation marker.';
    END IF;

    -- The same zero-row/rollback guarantee applies to promotion.
    PERFORM set_config('shaac.test_role','admin',true);
    v_prom_event:=public.upsert_event(NULL,'promotion zero-row event',
        (now() AT TIME ZONE 'Asia/Singapore')::date+9,'10:00','11:00',
        'Fixture venue',NULL,NULL,1,false,NULL,false,false,NULL);
    PERFORM public.publish_event(v_prom_event);
    PERFORM set_config('shaac.test_role','staff',true);
    v_result:=public.register_for_event(v_prom_event,'S7777777G','Promotion seat','1980-01-07');
    v_prom_first:=(v_result->>'id')::uuid;
    v_result:=public.register_for_event(v_prom_event,'S8888888H','Promotion waitlist','1980-01-08');
    v_prom_id:=(v_result->>'id')::uuid;
    PERFORM public.cancel_event_registration(v_prom_first,'Free promotion capacity');
    PERFORM set_config('shaac.test_role','admin',true);
    PERFORM set_config('shaac.fixture_fault_reg',v_prom_id::text,true);
    PERFORM set_config('shaac.fixture_fault_mode','skip',true);
    BEGIN
        v_prom_result:=public.promote_waitlisted_member(v_prom_id);
        RAISE EXCEPTION 'Zero-row promotion unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Zero-row promotion unexpectedly succeeded.' THEN RAISE; END IF;
    END;
    IF (SELECT status FROM public.event_registrations WHERE id=v_prom_id)<>'Waitlisted'
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_prom_id) THEN
        RAISE EXCEPTION 'Zero-row promotion left changed state or an authorisation marker.';
    END IF;

    -- Restore the cancellation row target, then force an exception after its marker is consumed.
    PERFORM set_config('shaac.test_role','staff',true);
    PERFORM set_config('shaac.fixture_fault_reg',v_id::text,true);
    PERFORM set_config('shaac.fixture_fault_mode','raise',true);
    BEGIN
        PERFORM public.cancel_event_registration(v_id,'exception rollback test');
        RAISE EXCEPTION 'Forced update exception was not raised.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Forced update exception was not raised.' THEN RAISE; END IF;
    END;
    IF (SELECT status FROM public.event_registrations WHERE id=v_id)<>'Registered'
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id=v_id) THEN
        RAISE EXCEPTION 'Exception rollback left changed state or an authorisation marker.';
    END IF;

    -- A's marker is consumed before the AFTER trigger attempts the otherwise
    -- permitted Registered -> Cancelled transition on different registration B.
    -- B has no marker, so rejection must roll back A and leave both rows unchanged.
    PERFORM set_config('shaac.fixture_fault_mode','nested',true);
    PERFORM set_config('shaac.fixture_nested_target_reg',v_nested_id::text,true);
    BEGIN
        PERFORM public.cancel_event_registration(v_id,'nested update isolation test');
        RAISE EXCEPTION 'Nested update on a different registration unexpectedly succeeded.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='Nested update on a different registration unexpectedly succeeded.' THEN RAISE; END IF;
    END;
    IF (SELECT status FROM public.event_registrations WHERE id=v_id)<>'Registered'
       OR (SELECT status FROM public.event_registrations WHERE id=v_nested_id)<>'Registered'
       OR EXISTS (SELECT 1 FROM shaac_private.registration_status_marker WHERE registration_id IN (v_id,v_nested_id)) THEN
        RAISE EXCEPTION 'Nested marker isolation did not roll back both registrations and all markers.';
    END IF;
END;
$marker_rollback$;

DROP TRIGGER fixture_registration_nested_status_update ON public.event_registrations;
DROP FUNCTION public.fixture_registration_nested_status_update();
DROP TRIGGER zz_fixture_registration_update_fault ON public.event_registrations;
DROP FUNCTION public.fixture_registration_update_fault();
