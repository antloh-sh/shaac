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

-- No application role can write or read the internal lifecycle audit table directly.
REVOKE ALL ON TABLE public.event_lifecycle_history FROM PUBLIC, anon, authenticated;
REVOKE ALL ON SEQUENCE public.event_lifecycle_history_id_seq FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.sync_aac_event_instants()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
BEGIN
    IF NEW.event_date IS NULL OR NEW.start_time IS NULL OR NEW.end_time IS NULL THEN
        RAISE EXCEPTION 'Event date, start time and end time are required.';
    END IF;
    NEW.event_start_at := (NEW.event_date + NEW.start_time) AT TIME ZONE 'Asia/Singapore';
    NEW.event_end_at := (NEW.event_date + NEW.end_time) AT TIME ZONE 'Asia/Singapore';
    IF NEW.event_end_at <= NEW.event_start_at THEN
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

DROP TRIGGER IF EXISTS trg_sync_aac_event_instants ON public.aac_events;
CREATE TRIGGER trg_sync_aac_event_instants
BEFORE INSERT OR UPDATE OF event_date, start_time, end_time
ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.sync_aac_event_instants();

CREATE OR REPLACE FUNCTION public.audit_aac_event_lifecycle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_reason text := NULLIF(btrim(current_setting('app.event_lifecycle_reason', true)), '');
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF v_uid IS NOT NULL AND NOT COALESCE(public.is_admin(), false) THEN
            RAISE EXCEPTION 'Access denied: admin role required to create events.';
        END IF;
        INSERT INTO public.event_lifecycle_history
            (event_id, previous_status, new_status, actor_type, actor_user_id, reason)
        VALUES
            (NEW.id, NULL, NEW.lifecycle_status,
             CASE WHEN v_uid IS NULL THEN 'scheduler' ELSE 'administrator' END,
             v_uid, COALESCE(v_reason, 'Event created in Draft.'));
        RETURN NEW;
    END IF;

    IF NEW.lifecycle_status IS DISTINCT FROM OLD.lifecycle_status THEN
        IF v_uid IS NOT NULL AND NOT COALESCE(public.is_admin(), false) THEN
            RAISE EXCEPTION 'Access denied: admin role required to change event lifecycle.';
        END IF;
        INSERT INTO public.event_lifecycle_history
            (event_id, previous_status, new_status, actor_type, actor_user_id, reason)
        VALUES
            (NEW.id, OLD.lifecycle_status, NEW.lifecycle_status,
             CASE WHEN v_uid IS NULL THEN 'scheduler' ELSE 'administrator' END,
             v_uid, COALESCE(v_reason, 'Lifecycle status changed.'));
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_aac_event_lifecycle ON public.aac_events;
CREATE TRIGGER trg_audit_aac_event_lifecycle
AFTER INSERT OR UPDATE OF lifecycle_status
ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.audit_aac_event_lifecycle();

CREATE OR REPLACE FUNCTION public.guard_aac_event_soft_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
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
SET search_path = public, pg_catalog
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
SET search_path = public, pg_catalog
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

    PERFORM set_config('app.event_lifecycle_reason', v_reason, true);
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
SET search_path = public, pg_catalog
AS $$ SELECT public._set_event_lifecycle(p_event_id, 'Open', NULL); $$;

CREATE OR REPLACE FUNCTION public.close_event(p_event_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
BEGIN
    PERFORM public._set_event_lifecycle(p_event_id, 'Closed', NULL);
    UPDATE public.aac_events SET registration_deadline_override=false WHERE id=p_event_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.reopen_event(p_event_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$ SELECT public._set_event_lifecycle(p_event_id, 'Open', NULL); $$;

CREATE OR REPLACE FUNCTION public.cancel_event(p_event_id uuid, p_reason text)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$ SELECT public._set_event_lifecycle(p_event_id, 'Cancelled', p_reason); $$;

CREATE OR REPLACE FUNCTION public.process_event_lifecycle()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_count integer := 0;
    v_changed integer := 0;
BEGIN
    -- End-time completion takes precedence over registration-deadline closure.
    PERFORM set_config('app.event_lifecycle_reason',
        'Automatically completed when the event end instant was reached.', true);
    WITH due AS (
        SELECT id FROM public.aac_events
        WHERE is_deleted=false
          AND lifecycle_status IN ('Open','Closed')
          AND event_end_at IS NOT NULL
          AND event_end_at <= clock_timestamp()
        FOR UPDATE SKIP LOCKED
    )
    UPDATE public.aac_events e
    SET lifecycle_status='Completed', registration_deadline_override=false
    FROM due
    WHERE e.id=due.id;
    GET DIAGNOSTICS v_count = ROW_COUNT;

    PERFORM set_config('app.event_lifecycle_reason',
        'Automatically closed when the registration deadline was reached.', true);
    WITH due AS (
        SELECT id FROM public.aac_events
        WHERE is_deleted=false
          AND lifecycle_status='Open'
          AND registration_deadline_override=false
          AND registration_closes_at IS NOT NULL
          AND registration_closes_at <= clock_timestamp()
          AND (event_end_at IS NULL OR event_end_at > clock_timestamp())
        FOR UPDATE SKIP LOCKED
    )
    UPDATE public.aac_events e
    SET lifecycle_status='Closed'
    FROM due
    WHERE e.id=due.id;
    GET DIAGNOSTICS v_changed = ROW_COUNT;
    v_count := v_count + v_changed;
    RETURN v_count;
END;
$$;

-- Function/table access: lifecycle RPCs are authenticated-admin only.
REVOKE EXECUTE ON FUNCTION public.sync_aac_event_instants() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.audit_aac_event_lifecycle() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_aac_event_soft_delete() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_event_registration_lifecycle() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public._set_event_lifecycle(uuid,text,text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.publish_event(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.close_event(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.reopen_event(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.cancel_event(uuid,text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.process_event_lifecycle() FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.publish_event(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.close_event(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reopen_event(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_event(uuid,text) TO authenticated;

-- Do not replace, unschedule or alter any existing job. If this job name is
-- already occupied by a different command, abort rather than overwrite it.
DO $cron$
DECLARE
    v_existing record;
    v_matches integer;
    v_command text := 'select public.process_event_lifecycle();';
BEGIN
    SELECT count(*) INTO v_matches
    FROM cron.job
    WHERE jobname='shaac-event-lifecycle-5min';
    IF v_matches > 1 THEN
        RAISE EXCEPTION 'Multiple Cron jobs already use shaac-event-lifecycle-5min; none were modified.';
    END IF;

    SELECT jobid, schedule, command INTO v_existing
    FROM cron.job
    WHERE jobname='shaac-event-lifecycle-5min'
    ORDER BY jobid
    LIMIT 1;

    IF FOUND THEN
        IF v_existing.schedule <> '*/5 * * * *' OR btrim(v_existing.command) <> v_command THEN
            RAISE EXCEPTION 'Cron job shaac-event-lifecycle-5min already exists with a different schedule or command; it was not modified.';
        END IF;
        -- Exact existing job: leave it untouched (idempotent re-run).
    ELSE
        PERFORM cron.schedule('shaac-event-lifecycle-5min', '*/5 * * * *', v_command);
    END IF;
END
$cron$;

COMMIT;
