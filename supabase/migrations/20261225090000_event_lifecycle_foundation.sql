-- SHAAC Stage 2B-1: additive event lifecycle foundation
-- Forward-only migration from the manually maintained Supabase baseline.
-- Do not run until the deployment checklist in docs/EVENT_LIFECYCLE_MIGRATION.md is complete.
-- This migration does not replace existing RPC bodies or alter event_change_history.
-- It preserves all event_registrations rows and statuses.

BEGIN;

DO $preflight$
BEGIN
    IF to_regclass('public.aac_events') IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: public.aac_events is missing.';
    END IF;
    IF to_regclass('public.event_registrations') IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: public.event_registrations is missing.';
    END IF;
    IF to_regprocedure('public.is_admin()') IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: public.is_admin() is missing.';
    END IF;
    IF to_regprocedure('public.is_staff_or_admin()') IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: public.is_staff_or_admin() is missing.';
    END IF;
    IF to_regprocedure('auth.uid()') IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: auth.uid() is missing.';
    END IF;
    IF to_regclass('cron.job') IS NULL THEN
        RAISE EXCEPTION 'Stage 2B-1 requires pg_cron (cron.job is missing). Enable pg_cron in Supabase before applying this migration.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='event_date'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='start_time'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='end_time'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='registration_closes_at'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='is_deleted'
    ) THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: aac_events is missing one or more expected legacy columns (event_date, start_time, end_time, registration_closes_at, is_deleted).';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_registrations' AND column_name='event_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_registrations' AND column_name='status'
    ) THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: event_registrations must contain event_id and status.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.aac_events
        WHERE event_date IS NULL OR start_time IS NULL OR end_time IS NULL
    ) THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: one or more existing events have a NULL date/start/end time. Resolve those records explicitly before applying the timezone backfill.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='id' AND data_type='uuid'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_registrations' AND column_name='event_id' AND data_type='uuid'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='event_date' AND data_type='date'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='start_time' AND data_type='time without time zone'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='end_time' AND data_type='time without time zone'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='registration_closes_at' AND data_type='timestamp with time zone'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='aac_events' AND column_name='is_deleted' AND data_type='boolean'
    ) THEN
        RAISE EXCEPTION 'Stage 2B-1 preflight failed: deployed event/registration column types differ from the expected UUID, date, time, timestamptz and boolean contract.';
    END IF;
END
$preflight$;

-- Preserve legacy date/time fields for the current application while introducing
-- absolute instants. The trigger below keeps them synchronized for legacy RPC writes.
ALTER TABLE public.aac_events
    ADD COLUMN IF NOT EXISTS event_start_at timestamptz,
    ADD COLUMN IF NOT EXISTS event_end_at timestamptz,
    ADD COLUMN IF NOT EXISTS lifecycle_status text,
    ADD COLUMN IF NOT EXISTS registration_deadline_override boolean;

-- Backfill only when the lifecycle columns are first introduced / still NULL.
-- Any registration row, including a historical Cancelled row, counts as activity.
UPDATE public.aac_events e
SET event_start_at = (e.event_date + e.start_time) AT TIME ZONE 'Asia/Singapore',
    event_end_at   = (e.event_date + e.end_time) AT TIME ZONE 'Asia/Singapore'
WHERE e.event_start_at IS NULL OR e.event_end_at IS NULL;

UPDATE public.aac_events e
SET lifecycle_status = CASE
        WHEN e.event_end_at <= statement_timestamp() THEN 'Completed'
        WHEN EXISTS (
            SELECT 1 FROM public.event_registrations r WHERE r.event_id = e.id
        ) THEN 'Open'
        ELSE 'Draft'
    END
WHERE e.lifecycle_status IS NULL;

UPDATE public.aac_events
SET registration_deadline_override = false
WHERE registration_deadline_override IS NULL;

ALTER TABLE public.aac_events
    ALTER COLUMN lifecycle_status SET DEFAULT 'Draft',
    ALTER COLUMN lifecycle_status SET NOT NULL,
    ALTER COLUMN registration_deadline_override SET DEFAULT false,
    ALTER COLUMN registration_deadline_override SET NOT NULL;

DO $constraints$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid='public.aac_events'::regclass
          AND conname='aac_events_lifecycle_status_check'
    ) THEN
        ALTER TABLE public.aac_events
            ADD CONSTRAINT aac_events_lifecycle_status_check
            CHECK (lifecycle_status IN ('Draft','Open','Closed','Completed','Cancelled')) NOT VALID;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid='public.aac_events'::regclass
          AND conname='aac_events_event_instants_order_check'
    ) THEN
        ALTER TABLE public.aac_events
            ADD CONSTRAINT aac_events_event_instants_order_check
            CHECK (event_start_at IS NULL OR event_end_at IS NULL OR event_end_at > event_start_at) NOT VALID;
    END IF;
END
$constraints$;

ALTER TABLE public.aac_events VALIDATE CONSTRAINT aac_events_lifecycle_status_check;
ALTER TABLE public.aac_events VALIDATE CONSTRAINT aac_events_event_instants_order_check;

CREATE INDEX IF NOT EXISTS aac_events_lifecycle_due_idx
    ON public.aac_events (lifecycle_status, event_end_at)
    WHERE is_deleted = false;

CREATE TABLE IF NOT EXISTS public.event_lifecycle_history (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id uuid NOT NULL REFERENCES public.aac_events(id) ON DELETE RESTRICT,
    previous_status text,
    new_status text NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    actor_type text NOT NULL CHECK (actor_type IN ('administrator','scheduler')),
    actor_user_id uuid,
    reason text NOT NULL CHECK (length(btrim(reason)) > 0),
    CONSTRAINT event_lifecycle_history_actor_check CHECK (
        (actor_type='administrator' AND actor_user_id IS NOT NULL)
        OR (actor_type='scheduler' AND actor_user_id IS NULL)
    )
);

CREATE INDEX IF NOT EXISTS event_lifecycle_history_event_changed_idx
    ON public.event_lifecycle_history(event_id, changed_at DESC);

-- Private transaction-scoped authority marker. Only SECURITY DEFINER lifecycle
-- functions can create it; application roles (including service_role) cannot
-- read or write this schema. A marker is consumed by the AFTER transition trigger.
CREATE SCHEMA IF NOT EXISTS shaac_private;
REVOKE ALL ON SCHEMA shaac_private FROM PUBLIC, anon, authenticated, service_role;
CREATE TABLE IF NOT EXISTS shaac_private.event_lifecycle_context (
    transaction_id bigint NOT NULL,
    backend_pid integer NOT NULL,
    event_id uuid NOT NULL,
    target_status text NOT NULL,
    actor_type text NOT NULL CHECK (actor_type IN ('administrator','scheduler')),
    actor_user_id uuid,
    reason text NOT NULL,
    PRIMARY KEY (transaction_id, backend_pid, event_id),
    CHECK ((actor_type='administrator' AND actor_user_id IS NOT NULL)
        OR (actor_type='scheduler' AND actor_user_id IS NULL))
);
REVOKE ALL ON TABLE shaac_private.event_lifecycle_context FROM PUBLIC, anon, authenticated, service_role;

-- Audit rows are readable only through the role-checked history RPC and writable
-- only by the SECURITY DEFINER trigger path. service_role receives no table ACL.
ALTER TABLE public.event_lifecycle_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.event_lifecycle_history FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON SEQUENCE public.event_lifecycle_history_id_seq FROM PUBLIC, anon, authenticated, service_role;
-- No broad ALTER DEFAULT PRIVILEGES change is made: that would alter unrelated
-- future public tables. This table and its identity sequence are explicitly ACL-locked.

CREATE OR REPLACE FUNCTION public.sync_aac_event_instants()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
    v_legacy_fields_changed boolean := false;
    v_instant_fields_changed boolean := false;
    v_expected_start timestamptz;
    v_expected_end timestamptz;
BEGIN
    IF NEW.event_date IS NULL OR NEW.start_time IS NULL OR NEW.end_time IS NULL THEN
        RAISE EXCEPTION 'Event date, start time and end time are required.';
    END IF;

    IF TG_OP = 'INSERT' THEN
        v_legacy_fields_changed := true;
    ELSE
        v_legacy_fields_changed :=
            NEW.event_date IS DISTINCT FROM OLD.event_date
            OR NEW.start_time IS DISTINCT FROM OLD.start_time
            OR NEW.end_time IS DISTINCT FROM OLD.end_time;
        v_instant_fields_changed :=
            NEW.event_start_at IS DISTINCT FROM OLD.event_start_at
            OR NEW.event_end_at IS DISTINCT FROM OLD.event_end_at;
    END IF;

    v_expected_start := (NEW.event_date + NEW.start_time) AT TIME ZONE 'Asia/Singapore';
    v_expected_end := (NEW.event_date + NEW.end_time) AT TIME ZONE 'Asia/Singapore';

    -- Legacy date/time writes remain authoritative for the existing upsert_event
    -- RPC. If those fields change, derive both absolute instants from them.
    IF v_legacy_fields_changed THEN
        NEW.event_start_at := v_expected_start;
        NEW.event_end_at := v_expected_end;
    -- Direct instant writes are allowed only when they exactly preserve the
    -- Singapore-local legacy representation; otherwise reject the statement.
    ELSIF v_instant_fields_changed
       AND (NEW.event_start_at IS DISTINCT FROM v_expected_start
            OR NEW.event_end_at IS DISTINCT FROM v_expected_end) THEN
        RAISE EXCEPTION 'event_start_at/event_end_at must match event_date/start_time/end_time in Asia/Singapore.';
    END IF;

    IF NEW.event_start_at IS NULL OR NEW.event_end_at IS NULL
       OR NEW.event_end_at <= NEW.event_start_at THEN
        RAISE EXCEPTION 'Event end must be later than event start.';
    END IF;

    IF NEW.lifecycle_status IS NULL THEN
        NEW.lifecycle_status := 'Draft';
    END IF;
    IF NEW.registration_deadline_override IS NULL THEN
        NEW.registration_deadline_override := false;
    END IF;
    RETURN NEW;
END;
$$;

-- PostgreSQL runs same-kind triggers alphabetically. The 00 prefix ensures
-- timestamp synchronization runs before the lifecycle BEFORE guard when one
-- UPDATE statement changes both legacy event times and lifecycle fields.
DROP TRIGGER IF EXISTS trg_sync_aac_event_instants ON public.aac_events;
DROP TRIGGER IF EXISTS trg_00_sync_aac_event_instants ON public.aac_events;
CREATE TRIGGER trg_00_sync_aac_event_instants
BEFORE INSERT OR UPDATE OF event_date, start_time, end_time, event_start_at, event_end_at
ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.sync_aac_event_instants();

CREATE OR REPLACE FUNCTION public.audit_aac_event_lifecycle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_context shaac_private.event_lifecycle_context%ROWTYPE;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF v_uid IS NULL OR NOT COALESCE(public.is_admin(), false)
           OR NEW.lifecycle_status <> 'Draft' THEN
            RAISE EXCEPTION 'Event creation requires an authenticated administrator and Draft status.';
        END IF;
        INSERT INTO public.event_lifecycle_history
            (event_id, previous_status, new_status, actor_type, actor_user_id, reason)
        VALUES (NEW.id, NULL, 'Draft', 'administrator', v_uid, 'Event created in Draft.');
        RETURN NEW;
    END IF;

    IF NEW.lifecycle_status IS DISTINCT FROM OLD.lifecycle_status
       OR NEW.registration_deadline_override IS DISTINCT FROM OLD.registration_deadline_override THEN
        SELECT * INTO v_context
        FROM shaac_private.event_lifecycle_context
        WHERE transaction_id=txid_current()
          AND backend_pid=pg_backend_pid()
          AND event_id=NEW.id
          AND target_status=NEW.lifecycle_status
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Lifecycle fields may only be changed through an authorised lifecycle operation.';
        END IF;

        INSERT INTO public.event_lifecycle_history
            (event_id, previous_status, new_status, actor_type, actor_user_id, reason)
        VALUES (NEW.id, OLD.lifecycle_status, NEW.lifecycle_status,
                v_context.actor_type, v_context.actor_user_id, v_context.reason);

        DELETE FROM shaac_private.event_lifecycle_context
        WHERE transaction_id=txid_current()
          AND backend_pid=pg_backend_pid()
          AND event_id=NEW.id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_aac_event_lifecycle_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
    v_context shaac_private.event_lifecycle_context%ROWTYPE;
    v_now timestamptz := clock_timestamp();
BEGIN
    IF TG_OP='INSERT' THEN
        IF NEW.lifecycle_status IS NULL THEN
            NEW.lifecycle_status := 'Draft';
        END IF;
        IF NEW.registration_deadline_override IS NULL THEN
            NEW.registration_deadline_override := false;
        END IF;
        IF NEW.lifecycle_status IS DISTINCT FROM 'Draft'
           OR auth.uid() IS NULL
           OR NOT COALESCE(public.is_admin(), false) THEN
            RAISE EXCEPTION 'New events must be created by an administrator in Draft status.';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.lifecycle_status IS NOT DISTINCT FROM OLD.lifecycle_status
       AND NEW.registration_deadline_override IS NOT DISTINCT FROM OLD.registration_deadline_override THEN
        RETURN NEW;
    END IF;

    SELECT * INTO v_context
    FROM shaac_private.event_lifecycle_context
    WHERE transaction_id=txid_current()
      AND backend_pid=pg_backend_pid()
      AND event_id=NEW.id
      AND target_status=NEW.lifecycle_status
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Direct lifecycle status/override updates are prohibited; use the authorised lifecycle RPC.';
    END IF;

    IF v_context.actor_type='administrator' THEN
        IF auth.uid() IS NULL OR auth.uid() IS DISTINCT FROM v_context.actor_user_id
           OR NOT COALESCE(public.is_admin(), false) THEN
            RAISE EXCEPTION 'Administrator lifecycle authority could not be verified.';
        END IF;
        IF v_context.target_status='Open' AND OLD.lifecycle_status='Draft' THEN
            IF NEW.event_start_at IS NULL OR NEW.event_end_at IS NULL
               OR NEW.event_start_at <= v_now OR NEW.event_end_at <= v_now
               OR NEW.event_end_at <= NEW.event_start_at THEN
                RAISE EXCEPTION 'Publishing requires valid future event start and end instants.';
            END IF;
            IF NEW.registration_closes_at IS NOT NULL
               AND (NEW.registration_closes_at <= v_now
                    OR NEW.registration_closes_at > NEW.event_start_at) THEN
                RAISE EXCEPTION 'Registration deadline must be in the future and no later than event start.';
            END IF;
            IF NEW.registration_deadline_override IS DISTINCT FROM false THEN
                RAISE EXCEPTION 'Publishing a Draft event cannot enable the registration deadline override.';
            END IF;
        ELSIF v_context.target_status='Open' AND OLD.lifecycle_status='Closed' THEN
            IF NEW.event_end_at IS NULL OR NEW.event_end_at <= v_now THEN
                RAISE EXCEPTION 'An event that has ended cannot be reopened.';
            END IF;
            IF NEW.registration_deadline_override IS DISTINCT FROM
               (NEW.registration_closes_at IS NOT NULL AND NEW.registration_closes_at <= v_now) THEN
                RAISE EXCEPTION 'Reopening must set the deadline override consistently.';
            END IF;
        ELSIF v_context.target_status='Closed' AND OLD.lifecycle_status='Open' THEN
            IF NEW.registration_deadline_override IS DISTINCT FROM false THEN
                RAISE EXCEPTION 'Manual closing must clear the registration deadline override.';
            END IF;
        ELSIF v_context.target_status='Cancelled'
              AND OLD.lifecycle_status IN ('Draft','Open','Closed') THEN
            IF length(btrim(v_context.reason))=0 THEN
                RAISE EXCEPTION 'Cancellation requires a non-empty administrator reason.';
            END IF;
            IF NEW.registration_deadline_override IS DISTINCT FROM false THEN
                RAISE EXCEPTION 'Cancellation must clear the registration deadline override.';
            END IF;
        ELSE
            RAISE EXCEPTION 'Prohibited administrator lifecycle transition: % -> %.',
                OLD.lifecycle_status, NEW.lifecycle_status;
        END IF;
    ELSIF v_context.actor_type='scheduler' THEN
        IF v_context.actor_user_id IS NOT NULL
           OR OLD.lifecycle_status NOT IN ('Open','Closed')
           OR NEW.lifecycle_status NOT IN ('Closed','Completed') THEN
            RAISE EXCEPTION 'Invalid scheduler lifecycle transition.';
        END IF;
        IF NEW.lifecycle_status='Closed' THEN
            IF OLD.lifecycle_status <> 'Open'
               OR OLD.registration_deadline_override
               OR NEW.registration_deadline_override IS DISTINCT FROM false
               OR NEW.registration_closes_at IS NULL
               OR NEW.registration_closes_at > v_now
               OR NEW.event_end_at <= v_now THEN
                RAISE EXCEPTION 'Scheduler close preconditions are not satisfied.';
            END IF;
        ELSIF NEW.lifecycle_status='Completed' THEN
            IF NEW.event_end_at IS NULL OR NEW.event_end_at > v_now
               OR NEW.registration_deadline_override IS DISTINCT FROM false THEN
                RAISE EXCEPTION 'Scheduler completion requires a reached event end instant.';
            END IF;
        END IF;
    ELSE
        RAISE EXCEPTION 'Unrecognised lifecycle actor.';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_aac_event_lifecycle_transition ON public.aac_events;
CREATE TRIGGER trg_guard_aac_event_lifecycle_transition
BEFORE INSERT OR UPDATE OF lifecycle_status, registration_deadline_override
ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.guard_aac_event_lifecycle_transition();

DROP TRIGGER IF EXISTS trg_audit_aac_event_lifecycle_insert ON public.aac_events;
CREATE TRIGGER trg_audit_aac_event_lifecycle_insert
AFTER INSERT ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.audit_aac_event_lifecycle();

DROP TRIGGER IF EXISTS trg_audit_aac_event_lifecycle_update ON public.aac_events;
CREATE TRIGGER trg_audit_aac_event_lifecycle_update
AFTER UPDATE OF lifecycle_status, registration_deadline_override
ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.audit_aac_event_lifecycle();

CREATE OR REPLACE FUNCTION public.prevent_event_lifecycle_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'event_lifecycle_history is append-only; UPDATE, DELETE and TRUNCATE are prohibited.';
END;
$$;

DROP TRIGGER IF EXISTS trg_event_lifecycle_history_no_update_delete ON public.event_lifecycle_history;
CREATE TRIGGER trg_event_lifecycle_history_no_update_delete
BEFORE UPDATE OR DELETE ON public.event_lifecycle_history
FOR EACH ROW EXECUTE FUNCTION public.prevent_event_lifecycle_history_mutation();

DROP TRIGGER IF EXISTS trg_event_lifecycle_history_no_truncate ON public.event_lifecycle_history;
CREATE TRIGGER trg_event_lifecycle_history_no_truncate
BEFORE TRUNCATE ON public.event_lifecycle_history
FOR EACH STATEMENT EXECUTE FUNCTION public.prevent_event_lifecycle_history_mutation();

CREATE OR REPLACE FUNCTION public.get_event_lifecycle_history(
    p_event_id uuid DEFAULT NULL,
    p_search text DEFAULT NULL,
    p_limit integer DEFAULT 50,
    p_offset integer DEFAULT 0
)
RETURNS TABLE (
    id bigint, event_id uuid, event_description text,
    previous_status text, new_status text, changed_at timestamptz,
    actor_type text, actor_user_id uuid, reason text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT COALESCE(public.is_staff_or_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: staff or administrator role required.';
    END IF;
    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'Invalid history pagination: limit must be 1..100 and offset must be non-negative.';
    END IF;
    RETURN QUERY
    SELECT h.id, h.event_id, e.description, h.previous_status, h.new_status,
           h.changed_at, h.actor_type, h.actor_user_id, h.reason
    FROM public.event_lifecycle_history h
    JOIN public.aac_events e ON e.id=h.event_id
    WHERE (p_event_id IS NULL OR h.event_id=p_event_id)
      AND (NULLIF(btrim(p_search),'') IS NULL
           OR h.reason ILIKE '%'||btrim(p_search)||'%'
           OR h.previous_status ILIKE '%'||btrim(p_search)||'%'
           OR h.new_status ILIKE '%'||btrim(p_search)||'%'
           OR e.description ILIKE '%'||btrim(p_search)||'%')
    ORDER BY h.changed_at DESC, h.id DESC
    LIMIT p_limit OFFSET p_offset;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_aac_event_soft_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
    IF NEW.is_deleted IS TRUE AND OLD.is_deleted IS DISTINCT FROM TRUE THEN
        IF NOT COALESCE(public.is_admin(), false) THEN
            RAISE EXCEPTION 'Access denied: admin role required.';
        END IF;
        IF OLD.lifecycle_status <> 'Draft' THEN
            RAISE EXCEPTION 'Only Draft events can be soft-deleted.';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_aac_event_soft_delete ON public.aac_events;
CREATE TRIGGER trg_guard_aac_event_soft_delete
BEFORE UPDATE OF is_deleted ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.guard_aac_event_soft_delete();

-- All registration insert paths, including the existing SECURITY DEFINER RPC,
-- pass through this guard. It deliberately does not rewrite the existing RPC body.
CREATE OR REPLACE FUNCTION public.guard_event_registration_lifecycle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
    v_event public.aac_events%ROWTYPE;
BEGIN
    SELECT * INTO v_event
    FROM public.aac_events e
    WHERE e.id = NEW.event_id AND e.is_deleted = false
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;
    IF v_event.lifecycle_status <> 'Open' THEN
        RAISE EXCEPTION 'EVENT_NOT_OPEN';
    END IF;
    IF v_event.event_end_at IS NULL OR v_event.event_end_at <= clock_timestamp() THEN
        RAISE EXCEPTION 'EVENT_ENDED';
    END IF;
    IF v_event.registration_closes_at IS NOT NULL
       AND v_event.registration_closes_at <= clock_timestamp()
       AND NOT v_event.registration_deadline_override THEN
        RAISE EXCEPTION 'REGISTRATION_CLOSED';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_event_registration_lifecycle ON public.event_registrations;
CREATE TRIGGER trg_guard_event_registration_lifecycle
BEFORE INSERT ON public.event_registrations
FOR EACH ROW EXECUTE FUNCTION public.guard_event_registration_lifecycle();

-- Internal transition primitive. Publicly callable lifecycle RPCs below are
-- admin-only and deliberately separate from the existing upsert_event function.
CREATE OR REPLACE FUNCTION public._set_event_lifecycle(
    p_event_id uuid,
    p_target_status text,
    p_reason text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
    v_event public.aac_events%ROWTYPE;
    v_now timestamptz := clock_timestamp();
    v_override boolean := false;
    v_reason text;
BEGIN
    IF NOT COALESCE(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: admin role required.';
    END IF;

    SELECT * INTO v_event
    FROM public.aac_events e
    WHERE e.id = p_event_id
    FOR UPDATE;
    IF NOT FOUND OR v_event.is_deleted THEN
        RAISE EXCEPTION 'Event not found.';
    END IF;

    CASE p_target_status
      WHEN 'Open' THEN
        IF v_event.lifecycle_status = 'Draft' THEN
            IF v_event.event_start_at IS NULL OR v_event.event_end_at IS NULL
               OR v_event.event_start_at <= v_now OR v_event.event_end_at <= v_now
               OR v_event.event_end_at <= v_event.event_start_at THEN
                RAISE EXCEPTION 'Publishing requires valid future event start and end instants.';
            END IF;
            IF v_event.registration_closes_at IS NOT NULL
               AND (v_event.registration_closes_at <= v_now
                    OR v_event.registration_closes_at > v_event.event_start_at) THEN
                RAISE EXCEPTION 'Registration deadline must be in the future and no later than event start.';
            END IF;
            v_reason := 'Event published by administrator.';
        ELSIF v_event.lifecycle_status = 'Closed' THEN
            IF v_event.event_end_at IS NULL OR v_event.event_end_at <= v_now THEN
                RAISE EXCEPTION 'An event that has ended cannot be reopened.';
            END IF;
            v_override := v_event.registration_closes_at IS NOT NULL
                          AND v_event.registration_closes_at <= v_now;
            v_reason := CASE WHEN v_override
                THEN 'Event reopened by administrator after registration deadline; deadline override enabled.'
                ELSE 'Event reopened by administrator.' END;
        ELSE
            RAISE EXCEPTION 'Only Draft events can be published and only Closed events can be reopened.';
        END IF;
      WHEN 'Closed' THEN
        IF v_event.lifecycle_status <> 'Open' THEN
            RAISE EXCEPTION 'Only Open events can be manually closed.';
        END IF;
        v_reason := 'Event manually closed by administrator.';
      WHEN 'Cancelled' THEN
        IF v_event.lifecycle_status NOT IN ('Draft','Open','Closed') THEN
            RAISE EXCEPTION 'Only Draft, Open or Closed events can be cancelled.';
        END IF;
        IF NULLIF(btrim(coalesce(p_reason,'')), '') IS NULL THEN
            RAISE EXCEPTION 'A cancellation reason is required.';
        END IF;
        v_reason := btrim(p_reason);
      ELSE
        RAISE EXCEPTION 'Unsupported event lifecycle transition.';
    END CASE;

    INSERT INTO shaac_private.event_lifecycle_context
        (transaction_id, backend_pid, event_id, target_status, actor_type, actor_user_id, reason)
    VALUES (txid_current(), pg_backend_pid(), p_event_id, p_target_status,
            'administrator', auth.uid(), v_reason);

    UPDATE public.aac_events
    SET lifecycle_status = p_target_status,
        registration_deadline_override = v_override
    WHERE id = p_event_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.publish_event(p_event_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$ SELECT public._set_event_lifecycle(p_event_id, 'Open', NULL); $$;

CREATE OR REPLACE FUNCTION public.close_event(p_event_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
    PERFORM public._set_event_lifecycle(p_event_id, 'Closed', NULL);
END;
$$;

CREATE OR REPLACE FUNCTION public.reopen_event(p_event_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$ SELECT public._set_event_lifecycle(p_event_id, 'Open', NULL); $$;

CREATE OR REPLACE FUNCTION public.cancel_event(p_event_id uuid, p_reason text)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$ SELECT public._set_event_lifecycle(p_event_id, 'Cancelled', p_reason); $$;

CREATE OR REPLACE FUNCTION public.process_event_lifecycle()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
    v_event_id uuid;
    v_count integer := 0;
    v_target text;
    v_reason text;
BEGIN
    -- This function is the only issuer of the explicit scheduler actor marker.
    -- Completion is processed first so it takes precedence over deadline closure.
    FOR v_event_id IN
        SELECT id FROM public.aac_events
        WHERE is_deleted=false
          AND lifecycle_status IN ('Open','Closed')
          AND event_end_at IS NOT NULL
          AND event_end_at <= clock_timestamp()
        FOR UPDATE SKIP LOCKED
    LOOP
        v_target := 'Completed';
        v_reason := 'Automatically completed when the event end instant was reached.';
        INSERT INTO shaac_private.event_lifecycle_context
            (transaction_id, backend_pid, event_id, target_status, actor_type, actor_user_id, reason)
        VALUES (txid_current(), pg_backend_pid(), v_event_id, v_target,
                'scheduler', NULL, v_reason);
        UPDATE public.aac_events
        SET lifecycle_status=v_target, registration_deadline_override=false
        WHERE id=v_event_id;
        v_count := v_count + 1;
    END LOOP;

    FOR v_event_id IN
        SELECT id FROM public.aac_events
        WHERE is_deleted=false
          AND lifecycle_status='Open'
          AND registration_deadline_override=false
          AND registration_closes_at IS NOT NULL
          AND registration_closes_at <= clock_timestamp()
          AND event_end_at > clock_timestamp()
        FOR UPDATE SKIP LOCKED
    LOOP
        v_target := 'Closed';
        v_reason := 'Automatically closed when the registration deadline was reached.';
        INSERT INTO shaac_private.event_lifecycle_context
            (transaction_id, backend_pid, event_id, target_status, actor_type, actor_user_id, reason)
        VALUES (txid_current(), pg_backend_pid(), v_event_id, v_target,
                'scheduler', NULL, v_reason);
        UPDATE public.aac_events
        SET lifecycle_status=v_target, registration_deadline_override=false
        WHERE id=v_event_id;
        v_count := v_count + 1;
    END LOOP;
    RETURN v_count;
END;
$$;

-- Function/table access: lifecycle RPCs are authenticated-admin only.
REVOKE EXECUTE ON FUNCTION public.sync_aac_event_instants() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.guard_aac_event_lifecycle_transition() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.guard_aac_event_soft_delete() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.guard_event_registration_lifecycle() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.audit_aac_event_lifecycle() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public._set_event_lifecycle(uuid,text,text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.publish_event(uuid) FROM PUBLIC, anon, service_role;
REVOKE EXECUTE ON FUNCTION public.close_event(uuid) FROM PUBLIC, anon, service_role;
REVOKE EXECUTE ON FUNCTION public.reopen_event(uuid) FROM PUBLIC, anon, service_role;
REVOKE EXECUTE ON FUNCTION public.cancel_event(uuid,text) FROM PUBLIC, anon, service_role;
REVOKE EXECUTE ON FUNCTION public.process_event_lifecycle() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.prevent_event_lifecycle_history_mutation() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.get_event_lifecycle_history(uuid,text,integer,integer) FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.publish_event(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.close_event(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reopen_event(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_event(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_event_lifecycle_history(uuid,text,integer,integer) TO authenticated;

-- Do not replace, unschedule or alter any existing job. If this job name is
-- already occupied by a different command, abort rather than overwrite it.
DO $cron$
DECLARE
    v_existing record;
    v_verified record;
    v_matches integer;
    v_jobid bigint;
    v_command text := 'select public.process_event_lifecycle();';
BEGIN
    SELECT count(*) INTO v_matches
    FROM cron.job
    WHERE jobname='shaac-event-lifecycle-5min';
    IF v_matches > 1 THEN
        RAISE EXCEPTION 'Multiple Cron jobs already use shaac-event-lifecycle-5min; none were modified.';
    END IF;

    SELECT jobid, schedule, command, active, username INTO v_existing
    FROM cron.job
    WHERE jobname='shaac-event-lifecycle-5min'
    ORDER BY jobid
    LIMIT 1;

    IF FOUND THEN
        IF v_existing.schedule IS DISTINCT FROM '*/5 * * * *'
           OR btrim(v_existing.command) IS DISTINCT FROM v_command
           OR v_existing.active IS DISTINCT FROM true
           OR v_existing.username IS DISTINCT FROM current_user THEN
            RAISE EXCEPTION
                'Cron job shaac-event-lifecycle-5min is unsuitable (expected schedule */5 * * * *, command %, active=true, username=%; found schedule %, active %, username %). The existing job was not modified.',
                v_command, current_user, v_existing.schedule,
                v_existing.active, v_existing.username;
        END IF;
        -- Exact active job under the migration execution role: leave untouched.
        v_jobid := v_existing.jobid;
    ELSE
        v_jobid := cron.schedule('shaac-event-lifecycle-5min', '*/5 * * * *', v_command);
    END IF;

    -- Verify the postcondition for both the untouched-existing and newly-created
    -- paths. A bad/missing row aborts this transaction, rolling back the migration.
    SELECT jobid, jobname, schedule, command, active, username
      INTO v_verified
    FROM cron.job
    WHERE jobid = v_jobid
      AND jobname = 'shaac-event-lifecycle-5min';

    IF NOT FOUND
       OR v_verified.jobname IS DISTINCT FROM 'shaac-event-lifecycle-5min'
       OR v_verified.schedule IS DISTINCT FROM '*/5 * * * *'
       OR btrim(v_verified.command) IS DISTINCT FROM v_command
       OR v_verified.active IS DISTINCT FROM true
       OR v_verified.username IS DISTINCT FROM current_user THEN
        RAISE EXCEPTION
            'Cron postcondition failed for shaac-event-lifecycle-5min (expected schedule */5 * * * *, command %, active=true, username=%). Migration transaction will roll back.',
            v_command, current_user;
    END IF;
END
$cron$;

COMMIT;
