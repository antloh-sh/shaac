-- SHAAC Stage 2C: guarded terminal-event content editing.
-- Adds a separate RPC and transaction-bound single-use authority marker.
-- The existing 14-argument public.upsert_event implementation is not changed.

BEGIN;

DO $preflight$
DECLARE
    v_required text[] := ARRAY[
        'description','event_date','start_time','end_time','venue','suitable_for',
        'note','max_capacity','in_boundary_only','registration_closes_at',
        'event_start_at','event_end_at','lifecycle_status'
    ];
    v_missing text[];
BEGIN
    IF to_regclass('public.aac_events') IS NULL
       OR to_regclass('public.event_change_history') IS NULL
       OR to_regclass('shaac_private.event_lifecycle_context') IS NULL THEN
        RAISE EXCEPTION 'Stage 2C preflight failed: expected Stage 2B event/lifecycle objects are missing.';
    END IF;

    -- Do not install the Stage 2C guard unless the independent Stage 2B
    -- timestamp, lifecycle and soft-delete guards are already present.
    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgrelid='public.aac_events'::regclass
          AND tgname='trg_00_sync_aac_event_instants'
          AND NOT tgisinternal
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgrelid='public.aac_events'::regclass
          AND tgname='trg_guard_aac_event_lifecycle_transition'
          AND NOT tgisinternal
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgrelid='public.aac_events'::regclass
          AND tgname='trg_guard_aac_event_soft_delete'
          AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Stage 2C preflight failed: Stage 2B timestamp/lifecycle/soft-delete trigger set is incomplete.';
    END IF;

    IF to_regprocedure(
        'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)'
    ) IS NULL THEN
        RAISE EXCEPTION 'Stage 2C preflight failed: the existing 14-argument upsert_event is missing.';
    END IF;

    SELECT array_agg(x.column_name ORDER BY x.column_name)
    INTO v_missing
    FROM unnest(v_required) AS x(column_name)
    WHERE NOT EXISTS (
        SELECT 1
        FROM information_schema.columns c
        WHERE c.table_schema='public'
          AND c.table_name='aac_events'
          AND c.column_name=x.column_name
    );
    IF v_missing IS NOT NULL THEN
        RAISE EXCEPTION 'Stage 2C preflight failed: aac_events is missing required columns: %', v_missing;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_change_history'
          AND column_name='reason' AND data_type='text'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_change_history'
          AND column_name='field_name' AND data_type='text'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_change_history'
          AND column_name='old_value' AND data_type='jsonb'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_change_history'
          AND column_name='new_value' AND data_type='jsonb'
    ) THEN
        RAISE EXCEPTION 'Stage 2C preflight failed: event_change_history does not match the inspected field-level audit schema.';
    END IF;

    IF to_regclass('public.event_edit_history') IS NOT NULL
       OR to_regclass('shaac_private.terminal_event_edit_marker') IS NOT NULL
       OR to_regprocedure('shaac_private.prevent_event_edit_history_mutation()') IS NOT NULL
       OR to_regprocedure('shaac_private.guard_terminal_event_content_edit()') IS NOT NULL
       OR to_regprocedure('public.upsert_event_v2(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text,text)') IS NOT NULL
       OR EXISTS (
           SELECT 1 FROM pg_trigger
           WHERE tgrelid='public.aac_events'::regclass
             AND tgname='trg_10_guard_terminal_event_content'
             AND NOT tgisinternal
       ) THEN
        RAISE EXCEPTION 'Stage 2C preflight failed: one or more Stage 2C objects already exist; inspect before retrying.';
    END IF;
END;
$preflight$;

-- Separate append-only audit for the terminal-edit reason. The existing
-- event_change_history.reason remains owned by the original Stage 1 upsert.
CREATE TABLE public.event_edit_history (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    edit_operation_id uuid NOT NULL UNIQUE,
    event_id uuid NOT NULL
        REFERENCES public.aac_events(id) ON DELETE RESTRICT,
    changed_fields text[] NOT NULL
        CHECK (cardinality(changed_fields) > 0),
    edit_reason text NOT NULL
        CHECK (edit_reason ~ '[^[:space:]]'),
    changed_by uuid NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.event_edit_history OWNER TO postgres;
CREATE INDEX idx_event_edit_history_event_time
    ON public.event_edit_history(event_id, changed_at DESC);

ALTER TABLE public.event_edit_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.event_edit_history
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.event_edit_history TO authenticated;

CREATE POLICY "Admins can read event edit history"
    ON public.event_edit_history
    FOR SELECT
    TO authenticated
    USING (COALESCE(public.is_admin(), false));

CREATE TABLE shaac_private.terminal_event_edit_marker (
    transaction_id bigint NOT NULL,
    backend_pid integer NOT NULL,
    event_id uuid NOT NULL
        REFERENCES public.aac_events(id) ON DELETE RESTRICT,
    actor_user_id uuid NOT NULL,
    edit_operation_id uuid NOT NULL UNIQUE,
    edit_reason text NOT NULL
        CHECK (edit_reason ~ '[^[:space:]]'),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (transaction_id, backend_pid, event_id, actor_user_id)
);

ALTER TABLE shaac_private.terminal_event_edit_marker OWNER TO postgres;
REVOKE ALL ON TABLE shaac_private.terminal_event_edit_marker
    FROM PUBLIC, anon, authenticated, service_role;

-- Defense in depth: application roles have no write/truncate grants, and even
-- privileged non-owner SQL paths cannot mutate or truncate the append-only log.
CREATE FUNCTION shaac_private.prevent_event_edit_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'event_edit_history is append-only.';
END;
$$;

ALTER FUNCTION shaac_private.prevent_event_edit_history_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION shaac_private.prevent_event_edit_history_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_event_edit_history_no_update_delete
BEFORE UPDATE OR DELETE ON public.event_edit_history
FOR EACH ROW
EXECUTE FUNCTION shaac_private.prevent_event_edit_history_mutation();

CREATE TRIGGER trg_event_edit_history_no_truncate
BEFORE TRUNCATE ON public.event_edit_history
FOR EACH STATEMENT
EXECUTE FUNCTION shaac_private.prevent_event_edit_history_mutation();

-- The content guard runs alphabetically after trg_00_sync_aac_event_instants,
-- so it sees the final event_start_at/event_end_at values.
CREATE FUNCTION shaac_private.guard_terminal_event_content_edit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
    v_marker shaac_private.terminal_event_edit_marker%ROWTYPE;
    v_changed_fields text[] := ARRAY[]::text[];
BEGIN
    IF ROW(
        OLD.description, OLD.event_date, OLD.start_time, OLD.end_time,
        OLD.venue, OLD.suitable_for, OLD.note, OLD.max_capacity,
        OLD.in_boundary_only, OLD.registration_closes_at,
        OLD.event_start_at, OLD.event_end_at
    ) IS NOT DISTINCT FROM ROW(
        NEW.description, NEW.event_date, NEW.start_time, NEW.end_time,
        NEW.venue, NEW.suitable_for, NEW.note, NEW.max_capacity,
        NEW.in_boundary_only, NEW.registration_closes_at,
        NEW.event_start_at, NEW.event_end_at
    ) THEN
        RETURN NEW;
    END IF;

    IF NEW.lifecycle_status IS DISTINCT FROM OLD.lifecycle_status THEN
        RAISE EXCEPTION 'A terminal-event content edit cannot change lifecycle_status.';
    END IF;

    IF OLD.lifecycle_status NOT IN ('Closed','Completed','Cancelled') THEN
        RETURN NEW;
    END IF;

    IF OLD.description IS DISTINCT FROM NEW.description THEN
        v_changed_fields := array_append(v_changed_fields, 'description');
    END IF;
    IF OLD.event_date IS DISTINCT FROM NEW.event_date THEN
        v_changed_fields := array_append(v_changed_fields, 'event_date');
    END IF;
    IF OLD.start_time IS DISTINCT FROM NEW.start_time THEN
        v_changed_fields := array_append(v_changed_fields, 'start_time');
    END IF;
    IF OLD.end_time IS DISTINCT FROM NEW.end_time THEN
        v_changed_fields := array_append(v_changed_fields, 'end_time');
    END IF;
    IF OLD.venue IS DISTINCT FROM NEW.venue THEN
        v_changed_fields := array_append(v_changed_fields, 'venue');
    END IF;
    IF OLD.suitable_for IS DISTINCT FROM NEW.suitable_for THEN
        v_changed_fields := array_append(v_changed_fields, 'suitable_for');
    END IF;
    IF OLD.note IS DISTINCT FROM NEW.note THEN
        v_changed_fields := array_append(v_changed_fields, 'note');
    END IF;
    IF OLD.max_capacity IS DISTINCT FROM NEW.max_capacity THEN
        v_changed_fields := array_append(v_changed_fields, 'max_capacity');
    END IF;
    IF OLD.in_boundary_only IS DISTINCT FROM NEW.in_boundary_only THEN
        v_changed_fields := array_append(v_changed_fields, 'in_boundary_only');
    END IF;
    IF OLD.registration_closes_at IS DISTINCT FROM NEW.registration_closes_at THEN
        v_changed_fields := array_append(v_changed_fields, 'registration_closes_at');
    END IF;
    IF OLD.event_start_at IS DISTINCT FROM NEW.event_start_at THEN
        v_changed_fields := array_append(v_changed_fields, 'event_start_at');
    END IF;
    IF OLD.event_end_at IS DISTINCT FROM NEW.event_end_at THEN
        v_changed_fields := array_append(v_changed_fields, 'event_end_at');
    END IF;

    DELETE FROM shaac_private.terminal_event_edit_marker m
    WHERE m.transaction_id = txid_current()
      AND m.backend_pid = pg_backend_pid()
      AND m.event_id = OLD.id
      AND m.actor_user_id = auth.uid()
    RETURNING m.* INTO v_marker;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Terminal-event content changes require the authorised upsert_event_v2 RPC and a valid edit reason.';
    END IF;

    INSERT INTO public.event_edit_history (
        edit_operation_id, event_id, changed_fields,
        edit_reason, changed_by
    ) VALUES (
        v_marker.edit_operation_id, OLD.id, v_changed_fields,
        v_marker.edit_reason, v_marker.actor_user_id
    );

    RETURN NEW;
END;
$$;

ALTER FUNCTION shaac_private.guard_terminal_event_content_edit() OWNER TO postgres;
REVOKE ALL ON FUNCTION shaac_private.guard_terminal_event_content_edit()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_10_guard_terminal_event_content
BEFORE UPDATE OF
    description, event_date, start_time, end_time, venue, suitable_for,
    note, max_capacity, in_boundary_only, registration_closes_at,
    event_start_at, event_end_at, lifecycle_status
ON public.aac_events
FOR EACH ROW
EXECUTE FUNCTION shaac_private.guard_terminal_event_content_edit();

-- Controlled 15-argument wrapper. Parameter 14 is passed unchanged to the
-- existing 14-argument function; parameter 15 is recorded only in the
-- independent event_edit_history audit for actual terminal-content edits.
CREATE FUNCTION public.upsert_event_v2(
    p_id uuid,
    p_description text,
    p_event_date date,
    p_start_time time without time zone,
    p_end_time time without time zone,
    p_venue text,
    p_suitable_for text[],
    p_note text,
    p_max_capacity integer DEFAULT 999,
    p_in_boundary_only boolean DEFAULT false,
    p_registration_closes_at timestamp with time zone DEFAULT NULL,
    p_impact_reviewed boolean DEFAULT false,
    p_confirm_impact boolean DEFAULT false,
    p_change_reason text DEFAULT NULL,
    p_edit_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
    v_actor uuid := auth.uid();
    v_existing public.aac_events%ROWTYPE;
    v_content_changed boolean := false;
    v_edit_operation_id uuid;
    v_edit_reason text;
    v_result uuid;
BEGIN
    IF v_actor IS NULL OR NOT COALESCE(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: authenticated administrator required.';
    END IF;

    IF p_id IS NOT NULL THEN
        -- Lock and re-read before inspecting lifecycle status or content. The
        -- lock remains held while the original upsert is called below.
        PERFORM 1
        FROM public.aac_events e
        WHERE e.id = p_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Event not found.';
        END IF;

        -- Re-read only after the row lock is held. No concurrent transaction
        -- can change lifecycle_status or the compared content before delegation.
        SELECT e.*
        INTO v_existing
        FROM public.aac_events e
        WHERE e.id = p_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Event not found after acquiring the row lock.';
        END IF;

        v_content_changed :=
            ROW(
                v_existing.description, v_existing.event_date,
                v_existing.start_time, v_existing.end_time,
                v_existing.venue, v_existing.suitable_for, v_existing.note,
                v_existing.max_capacity, v_existing.in_boundary_only,
                v_existing.registration_closes_at,
                v_existing.event_start_at, v_existing.event_end_at
            ) IS DISTINCT FROM ROW(
                p_description, p_event_date, p_start_time, p_end_time,
                p_venue, p_suitable_for, p_note,
                COALESCE(p_max_capacity, 999),
                COALESCE(p_in_boundary_only, false),
                p_registration_closes_at,
                (p_event_date + p_start_time) AT TIME ZONE 'Asia/Singapore',
                (p_event_date + p_end_time) AT TIME ZONE 'Asia/Singapore'
            );

        IF v_existing.lifecycle_status IN ('Closed','Completed','Cancelled')
           AND v_content_changed THEN
            v_edit_reason := p_edit_reason;
            IF COALESCE(v_edit_reason, '') !~ '[^[:space:]]' THEN
                RAISE EXCEPTION 'A non-blank terminal-event edit reason is required.';
            END IF;


            INSERT INTO shaac_private.terminal_event_edit_marker (
                transaction_id, backend_pid, event_id, actor_user_id,
                edit_operation_id, edit_reason
            ) VALUES (
                txid_current(), pg_backend_pid(), p_id, v_actor,
                v_edit_operation_id, v_edit_reason
            );
        END IF;
    END IF;

    -- Preserve all Stage 1 validation, locking, impact-review, confirmation
    -- and field-level audit behaviour. Do not alter p_change_reason.
    v_result := public.upsert_event(
        p_id, p_description, p_event_date, p_start_time, p_end_time,
        p_venue, p_suitable_for, p_note, p_max_capacity,
        p_in_boundary_only, p_registration_closes_at,
        p_impact_reviewed, p_confirm_impact, p_change_reason
    );

    -- Defensive cleanup for a no-op/early-return path. A failed call rolls the
    -- marker back with the surrounding transaction.
    IF v_edit_operation_id IS NOT NULL THEN
        DELETE FROM shaac_private.terminal_event_edit_marker
        WHERE transaction_id = txid_current()
          AND backend_pid = pg_backend_pid()
          AND event_id = p_id
          AND actor_user_id = v_actor
          AND edit_operation_id = v_edit_operation_id;
    END IF;

    RETURN v_result;
END;
$$;

ALTER FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) TO authenticated;

COMMENT ON FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) IS 'Controlled event upsert. Preserves the Stage 1 p_change_reason and separately audits p_edit_reason for actual terminal-event content edits.';

COMMENT ON TABLE public.event_edit_history IS
    'Append-only audit of authorised content edits to Closed, Completed and Cancelled events. Separate from lifecycle-transition history and event_change_history.';

COMMIT;
,
                '',
                'g'
            );
            IF v_edit_reason = '' THEN
                RAISE EXCEPTION 'A non-blank terminal-event edit reason is required.';
            END IF;

            v_edit_operation_id := gen_random_uuid();
            INSERT INTO shaac_private.terminal_event_edit_marker (
                transaction_id, backend_pid, event_id, actor_user_id,
                edit_operation_id, edit_reason
            ) VALUES (
                txid_current(), pg_backend_pid(), p_id, v_actor,
                v_edit_operation_id, btrim(p_edit_reason)
            );
        END IF;
    END IF;

    -- Preserve all Stage 1 validation, locking, impact-review, confirmation
    -- and field-level audit behaviour. Do not alter p_change_reason.
    v_result := public.upsert_event(
        p_id, p_description, p_event_date, p_start_time, p_end_time,
        p_venue, p_suitable_for, p_note, p_max_capacity,
        p_in_boundary_only, p_registration_closes_at,
        p_impact_reviewed, p_confirm_impact, p_change_reason
    );

    -- Defensive cleanup for a no-op/early-return path. A failed call rolls the
    -- marker back with the surrounding transaction.
    IF v_edit_operation_id IS NOT NULL THEN
        DELETE FROM shaac_private.terminal_event_edit_marker
        WHERE transaction_id = txid_current()
          AND backend_pid = pg_backend_pid()
          AND event_id = p_id
          AND actor_user_id = v_actor
          AND edit_operation_id = v_edit_operation_id;
    END IF;

    RETURN v_result;
END;
$$;

ALTER FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) TO authenticated;

COMMENT ON FUNCTION public.upsert_event_v2(
    uuid,text,date,time without time zone,time without time zone,text,text[],text,
    integer,boolean,timestamp with time zone,boolean,boolean,text,text
) IS 'Controlled event upsert. Preserves the Stage 1 p_change_reason and separately audits p_edit_reason for actual terminal-event content edits.';

COMMENT ON TABLE public.event_edit_history IS
    'Append-only audit of authorised content edits to Closed, Completed and Cancelled events. Separate from lifecycle-transition history and event_change_history.';

COMMIT;
