-- SHAAC Stage 2B-2: guard event registration status changes.
-- Forward-only follow-up to 20261225090000_event_lifecycle_foundation.sql.
-- Apply only after independent review; this migration is NOT approved for execution.
-- No Supabase access or database execution is performed by this change.

BEGIN;

DO $preflight$
DECLARE
    v_cancel oid := to_regprocedure('public.cancel_event_registration(uuid,text)');
    v_promote oid := to_regprocedure('public.promote_waitlisted_member(uuid)');
BEGIN
    IF to_regclass('public.event_registrations') IS NULL
       OR to_regclass('shaac_private.event_lifecycle_context') IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-2 preflight failed: Stage 2B-1 and public.event_registrations must exist.';
    END IF;
    IF v_cancel IS NULL OR v_promote IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-2 preflight failed: deployed cancellation and promotion RPC signatures are required.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_registrations'
          AND column_name IN ('id','status')
        GROUP BY table_schema, table_name
        HAVING count(*)=2
    ) THEN
        RAISE EXCEPTION 'Stage 2B-2 preflight failed: event_registrations.id/status columns are required.';
    END IF;
    IF NOT has_schema_privilege(current_user, 'shaac_private', 'USAGE') THEN
        RAISE EXCEPTION 'Stage 2B-2 preflight failed: migration role needs USAGE on shaac_private.';
    END IF;
    -- CREATE SCHEMA IF NOT EXISTS does not transfer ownership.
    IF current_user IN ('anon','authenticated','service_role') THEN
        RAISE EXCEPTION 'Stage 2B-2 preflight failed: application role cannot own shaac_private.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_namespace n JOIN pg_roles r ON r.oid=n.nspowner
                   WHERE n.nspname='shaac_private' AND r.rolname=current_user) THEN
        RAISE EXCEPTION 'Stage 2B-2 preflight failed: shaac_private must be owned by trusted migration role (%).', current_user;
    END IF;
    IF pg_has_role('anon',current_user,'MEMBER')
       OR pg_has_role('authenticated',current_user,'MEMBER')
       OR pg_has_role('service_role',current_user,'MEMBER') THEN
        RAISE EXCEPTION 'Stage 2B-2 preflight failed: application role can inherit schema-owner privileges (%).', current_user;
    END IF;
END
$preflight$;

-- The marker table is private. A marker is issued only by the two existing
-- SECURITY DEFINER RPC bodies below, immediately before their status UPDATE.
-- Its unique transition key prevents duplicate authorisations in one transaction.
CREATE SCHEMA IF NOT EXISTS shaac_private;
REVOKE ALL ON SCHEMA shaac_private FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE shaac_private.registration_status_marker (
    marker_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    transaction_id bigint NOT NULL,
    backend_pid integer NOT NULL,
    registration_id uuid NOT NULL,
    old_status text NOT NULL,
    new_status text NOT NULL,
    operation text NOT NULL CHECK (operation IN ('cancellation','promotion')),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT registration_status_marker_transition_check CHECK (
        (operation='cancellation' AND old_status IN ('Registered','Waitlisted')
             AND new_status='Cancelled')
        OR
        (operation='promotion' AND old_status='Waitlisted'
             AND new_status='Registered')
    ),
    CONSTRAINT registration_status_marker_once UNIQUE
        (transaction_id, backend_pid, registration_id, old_status, new_status, operation)
);

REVOKE ALL ON TABLE shaac_private.registration_status_marker
    FROM PUBLIC, anon, authenticated, service_role;

-- The pre-existing SECURITY DEFINER RPC owners need INSERT only. This does not
-- expose marker creation to callers: privileges are granted to the definer role,
-- while the only INSERT statements are embedded in the two fixed RPC bodies.
DO $owners$
DECLARE
    v_owner name;
BEGIN
    IF pg_has_role('anon', current_user, 'MEMBER')
       OR pg_has_role('authenticated', current_user, 'MEMBER')
       OR pg_has_role('service_role', current_user, 'MEMBER') THEN
        RAISE EXCEPTION 'Stage 2B-2 refuses an application role that inherits the marker-table owner role.';
    END IF;

    FOR v_owner IN
        SELECT DISTINCT pg_get_userbyid(p.proowner)::name
        FROM pg_proc p
        WHERE p.oid IN (
            to_regprocedure('public.cancel_event_registration(uuid,text)'),
            to_regprocedure('public.promote_waitlisted_member(uuid)')
        )
    LOOP
        IF v_owner IN ('anon','authenticated','service_role') THEN
            RAISE EXCEPTION 'Stage 2B-2 refuses an application role as SECURITY DEFINER RPC owner: %', v_owner;
        END IF;
        IF pg_has_role('anon', v_owner, 'MEMBER')
           OR pg_has_role('authenticated', v_owner, 'MEMBER')
           OR pg_has_role('service_role', v_owner, 'MEMBER') THEN
            RAISE EXCEPTION 'Stage 2B-2 refuses a marker-writer role inherited by an application role: %', v_owner;
        END IF;
        EXECUTE format('GRANT USAGE ON SCHEMA shaac_private TO %I', v_owner);
        EXECUTE format('GRANT INSERT ON TABLE shaac_private.registration_status_marker TO %I', v_owner);
    END LOOP;
END
$owners$;

CREATE OR REPLACE FUNCTION public.guard_event_registration_status_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_operation text;
    v_marker_id uuid;
BEGIN
    -- Mentioning status without changing its value is not a status transition.
    IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
        RETURN NEW;
    END IF;

    IF OLD.status IN ('Registered','Waitlisted') AND NEW.status='Cancelled' THEN
        v_operation := 'cancellation';
    ELSIF OLD.status='Waitlisted' AND NEW.status='Registered' THEN
        v_operation := 'promotion';
    ELSE
        RAISE EXCEPTION 'Unauthorised event registration status transition: % -> %.',
            OLD.status, NEW.status;
    END IF;

    -- Atomic, single-use consumption. The UNIQUE transition constraint ensures
    -- at most one exact marker can match. A missing/mismatched/reused marker fails.
    DELETE FROM shaac_private.registration_status_marker
    WHERE transaction_id=txid_current()
      AND backend_pid=pg_backend_pid()
      AND registration_id=OLD.id
      AND old_status=OLD.status
      AND new_status=NEW.status
      AND operation=v_operation
    RETURNING marker_id INTO v_marker_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event registration status changes are permitted only through the authorised cancellation or promotion RPC.';
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_event_registration_status_update()
    FROM PUBLIC, anon, authenticated, service_role;

DO $private_owner_check$
DECLARE
    v_schema_owner name;
    v_table_owner name;
    v_function_owner name;
BEGIN
    SELECT pg_get_userbyid(n.nspowner)::name INTO v_schema_owner
    FROM pg_namespace n WHERE n.nspname='shaac_private';
    SELECT pg_get_userbyid(c.relowner)::name INTO v_table_owner
    FROM pg_class c WHERE c.oid='shaac_private.registration_status_marker'::regclass;
    SELECT pg_get_userbyid(p.proowner)::name INTO v_function_owner
    FROM pg_proc p WHERE p.oid='public.guard_event_registration_status_update()'::regprocedure;
    IF v_schema_owner IS DISTINCT FROM current_user
       OR v_table_owner IS DISTINCT FROM current_user
       OR v_function_owner IS DISTINCT FROM current_user THEN
        RAISE EXCEPTION 'Stage 2B-2 ownership check failed: schema, marker table and trigger function must be owned by trusted migration role (%).', current_user;
    END IF;
    IF pg_has_role('anon',v_schema_owner,'MEMBER')
       OR pg_has_role('authenticated',v_schema_owner,'MEMBER')
       OR pg_has_role('service_role',v_schema_owner,'MEMBER')
       OR pg_has_role('anon',v_table_owner,'MEMBER')
       OR pg_has_role('authenticated',v_table_owner,'MEMBER')
       OR pg_has_role('service_role',v_table_owner,'MEMBER')
       OR pg_has_role('anon',v_function_owner,'MEMBER')
       OR pg_has_role('authenticated',v_function_owner,'MEMBER')
       OR pg_has_role('service_role',v_function_owner,'MEMBER') THEN
        RAISE EXCEPTION 'Stage 2B-2 ownership check failed: application role can inherit private object-owner privileges.';
    END IF;
    IF has_schema_privilege('anon','shaac_private','USAGE')
       OR has_schema_privilege('authenticated','shaac_private','USAGE')
       OR has_schema_privilege('service_role','shaac_private','USAGE')
       OR has_table_privilege('anon','shaac_private.registration_status_marker','INSERT')
       OR has_table_privilege('authenticated','shaac_private.registration_status_marker','INSERT')
       OR has_table_privilege('service_role','shaac_private.registration_status_marker','INSERT')
       OR has_function_privilege('anon','public.guard_event_registration_status_update()','EXECUTE')
       OR has_function_privilege('authenticated','public.guard_event_registration_status_update()','EXECUTE')
       OR has_function_privilege('service_role','public.guard_event_registration_status_update()','EXECUTE') THEN
        RAISE EXCEPTION 'Stage 2B-2 ownership check failed: application role has direct or inherited marker-object privileges.';
    END IF;
END
$private_owner_check$;

DROP TRIGGER IF EXISTS trg_guard_event_registration_status_update
    ON public.event_registrations;
CREATE TRIGGER trg_guard_event_registration_status_update
BEFORE UPDATE OF status ON public.event_registrations
FOR EACH ROW
EXECUTE FUNCTION public.guard_event_registration_status_update();

-- Exact deployed cancellation RPC, with only the marker INSERT added immediately
-- before its existing status UPDATE. Locking, re-read, validation and audit fields
-- are otherwise unchanged.
CREATE OR REPLACE FUNCTION public.cancel_event_registration(p_reg_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_event_id uuid;
    v_registration public.event_registrations%ROWTYPE;
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    IF btrim(coalesce(p_reason, '')) = '' THEN
        RAISE EXCEPTION 'A cancellation reason is required.';
    END IF;

    -- Initial lookup is solely to determine the shared event lock key.
    SELECT er.event_id INTO v_event_id
    FROM public.event_registrations er WHERE er.id = p_reg_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.'; END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('event_registration:' || v_event_id::text, 0));

    -- Re-read authoritatively under the shared lock and lock the registration row.
    SELECT * INTO v_registration
    FROM public.event_registrations er
    WHERE er.id = p_reg_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.'; END IF;
    IF v_registration.event_id IS DISTINCT FROM v_event_id THEN
        RAISE EXCEPTION 'Registration event changed during cancellation.';
    END IF;
    IF v_registration.status = 'Cancelled' THEN
        RAISE EXCEPTION 'Registration is already cancelled.';
    END IF;
    IF v_registration.status NOT IN ('Registered', 'Waitlisted') THEN
        RAISE EXCEPTION 'Only Registered or Waitlisted registrations can be cancelled.';
    END IF;

    INSERT INTO shaac_private.registration_status_marker
        (transaction_id, backend_pid, registration_id, old_status, new_status, operation)
    VALUES
        (txid_current(), pg_backend_pid(), p_reg_id, v_registration.status, 'Cancelled', 'cancellation');

    UPDATE public.event_registrations er
    SET status = 'Cancelled', cancellation_reason = btrim(p_reason), cancelled_by = auth.uid()
    WHERE er.id = p_reg_id AND er.event_id = v_event_id
      AND er.status IN ('Registered', 'Waitlisted');
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Registration is no longer eligible for cancellation.';
    END IF;
END;
$function$;

-- Exact deployed promotion RPC, with only the marker INSERT added immediately
-- before its existing status UPDATE. Admin check, shared lock, authoritative row
-- locks/re-reads, FIFO selection, capacity check, audit fields and JSON are intact.
CREATE OR REPLACE FUNCTION public.promote_waitlisted_member(p_reg_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_event_id uuid;
    v_reg public.event_registrations%ROWTYPE;
    v_capacity int;
    v_registered bigint;
    v_first_id uuid;
BEGIN
    IF NOT COALESCE(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: admin role required';
    END IF;

    -- Locate only the event ID needed to choose the shared lock.
    -- Do not use this pre-lock read to decide eligibility or capacity.
    SELECT er.event_id INTO v_event_id
    FROM public.event_registrations er WHERE er.id = p_reg_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.'; END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended('event_registration:' || v_event_id::text, 0));

    -- Authoritative reads after acquiring the shared lock.
    SELECT * INTO v_reg
    FROM public.event_registrations er
    WHERE er.id = p_reg_id AND er.event_id = v_event_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found or event changed.'; END IF;
    IF v_reg.status <> 'Waitlisted' THEN
        RAISE EXCEPTION 'Only waitlisted registrations can be promoted.';
    END IF;

    SELECT e.max_capacity INTO v_capacity
    FROM public.aac_events e
    WHERE e.id = v_event_id AND e.is_deleted = false
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.'; END IF;

    SELECT er.id INTO v_first_id
    FROM public.event_registrations er
    WHERE er.event_id = v_event_id AND er.status = 'Waitlisted'
    ORDER BY er.created_at ASC NULLS LAST, er.id ASC
    LIMIT 1;
    IF v_first_id IS DISTINCT FROM p_reg_id THEN
        RAISE EXCEPTION 'Only the earliest waitlisted registration can be promoted.';
    END IF;

    SELECT count(*) INTO v_registered
    FROM public.event_registrations er
    WHERE er.event_id = v_event_id AND er.status = 'Registered';
    IF v_capacity <> 999 AND v_registered >= v_capacity THEN
        RAISE EXCEPTION 'Cannot promote: event capacity % is full (% Registered).',
            v_capacity, v_registered;
    END IF;

    INSERT INTO shaac_private.registration_status_marker
        (transaction_id, backend_pid, registration_id, old_status, new_status, operation)
    VALUES
        (txid_current(), pg_backend_pid(), p_reg_id, v_reg.status, 'Registered', 'promotion');

    UPDATE public.event_registrations er
    SET status = 'Registered', promoted_at = now(), promoted_by = auth.uid()
    WHERE er.id = p_reg_id AND er.event_id = v_event_id AND er.status = 'Waitlisted';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Registration is no longer waitlisted.';
    END IF;

    -- Keep the existing JSON keys for caller compatibility.
    RETURN jsonb_build_object('status', 'Registered', 'over_capacity', false);
END;
$function$;

COMMIT;
