-- SHAAC Stage 2D-A: secure event read contracts.
-- Forward-only migration. Does not alter direct table RLS policies or grants.
-- Local PostgreSQL CI fixture only; never execute against a remote project without separate approval.

BEGIN;

DO $preflight$
DECLARE
    v_required_columns text[] := ARRAY[
        'id:uuid','description:text','event_date:date',
        'start_time:time without time zone','end_time:time without time zone',
        'event_start_at:timestamp with time zone','event_end_at:timestamp with time zone',
        'venue:text','suitable_for:ARRAY','note:text','max_capacity:integer',
        'in_boundary_only:boolean','registration_closes_at:timestamp with time zone',
        'registration_deadline_override:boolean','lifecycle_status:text','is_deleted:boolean'
    ];
    v_column text;
    v_name text;
    v_type text;
    v_proc oid;
    v_result text;
    v_expected text;
    v_admin_helper_owner name;
    v_staff_helper_owner name;
BEGIN
    IF to_regclass('public.aac_events') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.event_lifecycle_history') IS NULL THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: required event, registration or lifecycle-history table is missing.';
    END IF;

    FOREACH v_column IN ARRAY v_required_columns LOOP
        v_name := split_part(v_column, ':', 1);
        v_type := substring(v_column FROM position(':' IN v_column) + 1);
        IF NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema='public' AND c.table_name='aac_events'
              AND c.column_name=v_name
              AND (v_type='ARRAY' AND c.data_type='ARRAY'
                   OR v_type<>'ARRAY' AND format_type(
                       (SELECT a.atttypid FROM pg_attribute a
                        WHERE a.attrelid='public.aac_events'::regclass
                          AND a.attname=v_name AND NOT a.attisdropped), NULL
                   )=v_type)
        ) THEN
            RAISE EXCEPTION 'Stage 2D-A preflight failed: public.aac_events.% is missing or has an unexpected type (expected %).', v_name, v_type;
        END IF;
    END LOOP;

    IF EXISTS (
        SELECT required.column_name
        FROM unnest(ARRAY[
            'id','event_id','nric','fullname','dateofbirth','gender','contactnumber',
            'postalcode','dietaryrequirement','comments','status','cancellation_reason',
            'outside_boundary','membershipstatus','householdid','created_at','promoted_at'
        ]) AS required(column_name)
        WHERE NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema='public' AND c.table_name='event_registrations'
              AND c.column_name=required.column_name
        )
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_registrations'
          AND column_name='event_id' AND data_type='uuid'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_registrations'
          AND column_name='status' AND data_type='text'
    ) THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: event_registrations is missing one or more columns/types used by the preserved read contract.';
    END IF;

    IF EXISTS (
        SELECT required.column_name
        FROM unnest(ARRAY[
            'id','event_id','previous_status','new_status','changed_at',
            'actor_type','actor_user_id','reason'
        ]) AS required(column_name)
        WHERE NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema='public' AND c.table_name='event_lifecycle_history'
              AND c.column_name=required.column_name
        )
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_lifecycle_history'
          AND column_name='event_id' AND data_type='uuid'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_lifecycle_history'
          AND column_name='changed_at' AND data_type='timestamp with time zone'
    ) THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: event_lifecycle_history is missing one or more columns/types used by the preserved history contract.';
    END IF;

    IF to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('public.is_admin()') IS NULL
       OR to_regprocedure('public.is_staff_or_admin()') IS NULL THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: auth.uid(), is_admin() and is_staff_or_admin() are required.';
    END IF;

    IF (SELECT prorettype FROM pg_proc WHERE oid=to_regprocedure('auth.uid()')) <> 'uuid'::regtype
       OR (SELECT prorettype FROM pg_proc WHERE oid=to_regprocedure('public.is_admin()')) <> 'boolean'::regtype
       OR (SELECT prorettype FROM pg_proc WHERE oid=to_regprocedure('public.is_staff_or_admin()')) <> 'boolean'::regtype
       OR NOT (SELECT prosecdef FROM pg_proc WHERE oid=to_regprocedure('public.is_admin()'))
       OR NOT (SELECT prosecdef FROM pg_proc WHERE oid=to_regprocedure('public.is_staff_or_admin()')) THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: auth/role helper return types or SECURITY DEFINER contract differ from the approved baseline.';
    END IF;

    SELECT pg_get_userbyid(p.proowner)::name INTO v_admin_helper_owner
    FROM pg_proc p WHERE p.oid=to_regprocedure('public.is_admin()');
    SELECT pg_get_userbyid(p.proowner)::name INTO v_staff_helper_owner
    FROM pg_proc p WHERE p.oid=to_regprocedure('public.is_staff_or_admin()');
    IF v_admin_helper_owner IN ('anon','authenticated','service_role')
       OR v_staff_helper_owner IN ('anon','authenticated','service_role')
       OR pg_has_role('anon',v_admin_helper_owner,'MEMBER')
       OR pg_has_role('authenticated',v_admin_helper_owner,'MEMBER')
       OR pg_has_role('service_role',v_admin_helper_owner,'MEMBER')
       OR pg_has_role('anon',v_staff_helper_owner,'MEMBER')
       OR pg_has_role('authenticated',v_staff_helper_owner,'MEMBER')
       OR pg_has_role('service_role',v_staff_helper_owner,'MEMBER') THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: role helper SECURITY DEFINER owner is not a trusted database role.';
    END IF;

    -- Existing callable contracts must match exactly before CREATE OR REPLACE.
    v_proc := to_regprocedure('public.get_active_events(boolean)');
    IF v_proc IS NULL THEN RAISE EXCEPTION 'Stage 2D-A preflight failed: get_active_events(boolean) is missing.'; END IF;
    v_expected := 'TABLE(id uuid, description text, event_date date, start_time time without time zone, end_time time without time zone, venue text, suitable_for text[], note text, max_capacity integer, registered_count bigint, waitlisted_count bigint, in_boundary_only boolean, registration_closes_at timestamp with time zone)';
    SELECT pg_get_function_result(v_proc) INTO v_result;
    IF v_result IS DISTINCT FROM v_expected THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: get_active_events return contract differs. Expected %, found %.', v_expected, v_result;
    END IF;

    v_proc := to_regprocedure('public.get_event_registrations(uuid)');
    IF v_proc IS NULL THEN RAISE EXCEPTION 'Stage 2D-A preflight failed: get_event_registrations(uuid) is missing.'; END IF;
    v_expected := 'TABLE(id uuid, nric text, fullname text, dateofbirth date, gender text, contactnumber text, postalcode text, dietaryrequirement text, comments text, status text, cancellation_reason text, outside_boundary boolean, membershipstatus text, householdid text, created_at timestamp with time zone, promoted_at timestamp with time zone, waitlist_position bigint)';
    SELECT pg_get_function_result(v_proc) INTO v_result;
    IF v_result IS DISTINCT FROM v_expected THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: get_event_registrations return contract differs. Expected %, found %.', v_expected, v_result;
    END IF;

    v_proc := to_regprocedure('public.export_event_registrations(uuid)');
    IF v_proc IS NULL THEN RAISE EXCEPTION 'Stage 2D-A preflight failed: export_event_registrations(uuid) is missing.'; END IF;
    v_expected := 'TABLE(event_description text, event_date date, registration_closes_sgt text, nric text, fullname text, age_on_event_date integer, gender text, contactnumber text, postalcode text, dietaryrequirement text, comments text, status text, cancellation_reason text, outside_boundary boolean, membership_status text, household_id text, registered_at timestamp with time zone)';
    SELECT pg_get_function_result(v_proc) INTO v_result;
    IF v_result IS DISTINCT FROM v_expected THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: export_event_registrations return contract differs. Expected %, found %.', v_expected, v_result;
    END IF;

    v_proc := to_regprocedure('public.get_event_lifecycle_history(uuid,text,integer,integer)');
    IF v_proc IS NULL THEN RAISE EXCEPTION 'Stage 2D-A preflight failed: get_event_lifecycle_history signature is missing.'; END IF;
    v_expected := 'TABLE(id bigint, event_id uuid, event_description text, previous_status text, new_status text, changed_at timestamp with time zone, actor_type text, actor_user_id uuid, reason text)';
    SELECT pg_get_function_result(v_proc) INTO v_result;
    IF v_result IS DISTINCT FROM v_expected THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: get_event_lifecycle_history return contract differs. Expected %, found %.', v_expected, v_result;
    END IF;

    -- Preserve the established authenticated-only execution contract.
    FOREACH v_name IN ARRAY ARRAY[
        'public.get_active_events(boolean)',
        'public.get_event_registrations(uuid)',
        'public.export_event_registrations(uuid)',
        'public.get_event_lifecycle_history(uuid,text,integer,integer)'
    ] LOOP
        IF NOT has_function_privilege('authenticated', v_name, 'EXECUTE')
           OR has_function_privilege('anon', v_name, 'EXECUTE')
           OR has_function_privilege('service_role', v_name, 'EXECUTE') THEN
            RAISE EXCEPTION 'Stage 2D-A preflight failed: existing ACL contract differs for %.', v_name;
        END IF;
    END LOOP;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='postgres')
       OR current_user IN ('anon','authenticated','service_role') THEN
        RAISE EXCEPTION 'Stage 2D-A preflight failed: trusted postgres ownership is required.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.get_events_for_management(
    p_lifecycle_statuses text[] DEFAULT NULL,
    p_search text DEFAULT NULL,
    p_limit integer DEFAULT 50,
    p_offset integer DEFAULT 0
)
RETURNS TABLE (
    id uuid,
    description text,
    event_date date,
    start_time time without time zone,
    end_time time without time zone,
    event_start_at timestamp with time zone,
    event_end_at timestamp with time zone,
    venue text,
    suitable_for text[],
    note text,
    max_capacity integer,
    registered_count bigint,
    waitlisted_count bigint,
    in_boundary_only boolean,
    registration_closes_at timestamp with time zone,
    registration_deadline_override boolean,
    lifecycle_status text,
    has_registration_history boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uid uuid := auth.uid();
    v_is_admin boolean := false;
BEGIN
    IF v_uid IS NULL OR NOT COALESCE(public.is_staff_or_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: authenticated staff or administrator role required.';
    END IF;
    v_is_admin := COALESCE(public.is_admin(), false);

    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'Invalid management pagination: limit must be 1..100 and offset must be non-negative.';
    END IF;
    IF p_lifecycle_statuses IS NOT NULL AND EXISTS (
        SELECT 1 FROM unnest(p_lifecycle_statuses) AS s(status)
        WHERE s.status IS NULL
           OR s.status NOT IN ('Draft','Open','Closed','Completed','Cancelled')
    ) THEN
        RAISE EXCEPTION 'Invalid lifecycle status filter.';
    END IF;

    RETURN QUERY
    SELECT e.id, e.description, e.event_date, e.start_time, e.end_time,
           e.event_start_at, e.event_end_at, e.venue, e.suitable_for, e.note,
           e.max_capacity,
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Registered'),
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Waitlisted'),
           e.in_boundary_only, e.registration_closes_at,
           e.registration_deadline_override, e.lifecycle_status,
           EXISTS (SELECT 1 FROM public.event_registrations er WHERE er.event_id=e.id)
    FROM public.aac_events e
    WHERE e.is_deleted=false
      AND (v_is_admin OR e.lifecycle_status <> 'Draft')
      AND (p_lifecycle_statuses IS NULL OR e.lifecycle_status = ANY(p_lifecycle_statuses))
      AND (NULLIF(btrim(p_search),'') IS NULL
           OR e.description ILIKE '%' || btrim(p_search) || '%'
           OR e.venue ILIKE '%' || btrim(p_search) || '%')
    ORDER BY e.event_start_at DESC NULLS LAST, e.id ASC
    LIMIT p_limit OFFSET p_offset;
END;
$function$;

CREATE FUNCTION public.get_open_events_for_registration()
RETURNS TABLE (
    id uuid,
    description text,
    event_date date,
    start_time time without time zone,
    end_time time without time zone,
    event_start_at timestamp with time zone,
    event_end_at timestamp with time zone,
    venue text,
    suitable_for text[],
    note text,
    max_capacity integer,
    registered_count bigint,
    waitlisted_count bigint,
    in_boundary_only boolean,
    registration_closes_at timestamp with time zone,
    registration_deadline_override boolean,
    lifecycle_status text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uid uuid := auth.uid();
BEGIN
    IF v_uid IS NULL OR NOT COALESCE(public.is_staff_or_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: authenticated staff or administrator role required.';
    END IF;

    RETURN QUERY
    SELECT e.id, e.description, e.event_date, e.start_time, e.end_time,
           e.event_start_at, e.event_end_at, e.venue, e.suitable_for, e.note,
           e.max_capacity,
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Registered'),
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Waitlisted'),
           e.in_boundary_only, e.registration_closes_at,
           e.registration_deadline_override, e.lifecycle_status
    FROM public.aac_events e
    WHERE e.is_deleted=false
      AND e.lifecycle_status='Open'
      AND e.event_end_at > statement_timestamp()
      AND (e.registration_closes_at IS NULL
           OR e.registration_closes_at > statement_timestamp()
           OR e.registration_deadline_override=true)
    ORDER BY e.event_start_at ASC, e.id ASC;
END;
$function$;

-- Legacy compatibility: preserve get_active_events(boolean)'s 13-column
-- signature, output types, Singapore-date filter and include_past semantics.
CREATE OR REPLACE FUNCTION public.get_active_events(include_past boolean DEFAULT false)
RETURNS TABLE (
    id uuid, description text, event_date date, start_time time without time zone,
    end_time time without time zone, venue text, suitable_for text[], note text,
    max_capacity integer, registered_count bigint, waitlisted_count bigint,
    in_boundary_only boolean, registration_closes_at timestamp with time zone
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uid uuid := auth.uid();
    v_is_admin boolean := false;
BEGIN
    IF v_uid IS NULL OR NOT COALESCE(public.is_staff_or_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: authenticated staff or administrator role required.';
    END IF;
    v_is_admin := COALESCE(public.is_admin(), false);

    RETURN QUERY
    SELECT e.id, e.description, e.event_date, e.start_time, e.end_time,
           e.venue, e.suitable_for, e.note, e.max_capacity,
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Registered'),
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Waitlisted'),
           e.in_boundary_only, e.registration_closes_at
    FROM public.aac_events e
    WHERE e.is_deleted=false
      AND (v_is_admin OR e.lifecycle_status <> 'Draft')
      AND (include_past OR e.event_date >= (now() AT TIME ZONE 'Asia/Singapore')::date)
    ORDER BY e.event_date, e.start_time, e.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_event_registrations(p_event_id uuid)
RETURNS TABLE (
    id uuid, nric text, fullname text, dateofbirth date, gender text,
    contactnumber text, postalcode text, dietaryrequirement text, comments text,
    status text, cancellation_reason text, outside_boundary boolean, membershipstatus text,
    householdid text, created_at timestamp with time zone, promoted_at timestamp with time zone,
    waitlist_position bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uid uuid := auth.uid();
    v_is_admin boolean := false;
    v_status text;
    v_deleted boolean;
BEGIN
    IF v_uid IS NULL OR NOT COALESCE(public.is_staff_or_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: authenticated staff or administrator role required.';
    END IF;
    v_is_admin := COALESCE(public.is_admin(), false);

    SELECT e.lifecycle_status, e.is_deleted
      INTO v_status, v_deleted
    FROM public.aac_events e
    WHERE e.id=p_event_id;

    IF NOT FOUND OR v_deleted OR (NOT v_is_admin AND v_status='Draft') THEN
        RAISE EXCEPTION 'Event not found or not available.';
    END IF;

    RETURN QUERY
    SELECT er.id, er.nric, er.fullname, er.dateofbirth, er.gender, er.contactnumber,
           er.postalcode, er.dietaryrequirement, er.comments, er.status,
           er.cancellation_reason, er.outside_boundary, er.membershipstatus,
           er.householdid, er.created_at, er.promoted_at,
           CASE WHEN er.status='Waitlisted'
                THEN row_number() OVER (PARTITION BY er.status ORDER BY er.created_at, er.id) END
    FROM public.event_registrations er
    WHERE er.event_id=p_event_id
    ORDER BY CASE er.status WHEN 'Registered' THEN 1 WHEN 'Waitlisted' THEN 2 ELSE 3 END,
             er.created_at, er.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.export_event_registrations(p_event_id uuid)
RETURNS TABLE (
    event_description text, event_date date, registration_closes_sgt text,
    nric text, fullname text, age_on_event_date integer,
    gender text, contactnumber text, postalcode text, dietaryrequirement text, comments text,
    status text, cancellation_reason text, outside_boundary boolean, membership_status text,
    household_id text, registered_at timestamp with time zone
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uid uuid := auth.uid();
    v_is_admin boolean := false;
    v_status text;
    v_deleted boolean;
BEGIN
    IF v_uid IS NULL OR NOT COALESCE(public.is_staff_or_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: authenticated staff or administrator role required.';
    END IF;
    v_is_admin := COALESCE(public.is_admin(), false);

    SELECT e.lifecycle_status, e.is_deleted
      INTO v_status, v_deleted
    FROM public.aac_events e
    WHERE e.id=p_event_id;

    IF NOT FOUND OR v_deleted OR (NOT v_is_admin AND v_status='Draft') THEN
        RAISE EXCEPTION 'Event not found or not available.';
    END IF;

    RETURN QUERY
    SELECT e.description, e.event_date,
           to_char(e.registration_closes_at AT TIME ZONE 'Asia/Singapore', 'DD Mon YYYY HH24:MI'),
           er.nric, er.fullname,
           date_part('year', age(e.event_date::timestamp, er.dateofbirth::timestamp))::integer,
           er.gender, er.contactnumber, er.postalcode, er.dietaryrequirement, er.comments,
           er.status, er.cancellation_reason, er.outside_boundary, er.membershipstatus,
           er.householdid, er.created_at
    FROM public.event_registrations er
    JOIN public.aac_events e ON e.id=er.event_id
    WHERE er.event_id=p_event_id
    ORDER BY CASE er.status WHEN 'Registered' THEN 1 WHEN 'Waitlisted' THEN 2 ELSE 3 END,
             er.created_at, er.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_event_lifecycle_history(
    p_event_id uuid DEFAULT NULL,
    p_search text DEFAULT NULL,
    p_limit integer DEFAULT 50,
    p_offset integer DEFAULT 0
)
RETURNS TABLE (
    id bigint, event_id uuid, event_description text,
    previous_status text, new_status text, changed_at timestamp with time zone,
    actor_type text, actor_user_id uuid, reason text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uid uuid := auth.uid();
    v_is_admin boolean := false;
    v_status text;
    v_deleted boolean;
BEGIN
    IF v_uid IS NULL OR NOT COALESCE(public.is_staff_or_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: authenticated staff or administrator role required.';
    END IF;
    v_is_admin := COALESCE(public.is_admin(), false);

    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'Invalid history pagination: limit must be 1..100 and offset must be non-negative.';
    END IF;

    IF p_event_id IS NOT NULL THEN
        SELECT e.lifecycle_status, e.is_deleted
          INTO v_status, v_deleted
        FROM public.aac_events e
        WHERE e.id=p_event_id;

        IF NOT FOUND OR v_deleted OR (NOT v_is_admin AND v_status='Draft') THEN
            RAISE EXCEPTION 'Event not found or not available.';
        END IF;
    END IF;

    RETURN QUERY
    SELECT h.id, h.event_id, e.description, h.previous_status, h.new_status,
           h.changed_at, h.actor_type, h.actor_user_id, h.reason
    FROM public.event_lifecycle_history h
    JOIN public.aac_events e ON e.id=h.event_id
    WHERE e.is_deleted=false
      AND (v_is_admin OR e.lifecycle_status <> 'Draft')
      AND (p_event_id IS NULL OR h.event_id=p_event_id)
      AND (NULLIF(btrim(p_search),'') IS NULL
           OR h.reason ILIKE '%' || btrim(p_search) || '%'
           OR h.previous_status ILIKE '%' || btrim(p_search) || '%'
           OR h.new_status ILIKE '%' || btrim(p_search) || '%'
           OR e.description ILIKE '%' || btrim(p_search) || '%')
    ORDER BY h.changed_at DESC, h.id DESC
    LIMIT p_limit OFFSET p_offset;
END;
$function$;

-- SECURITY DEFINER functions are owned by postgres, have a fixed catalog-only
-- search_path, and are callable only by authenticated users. Every public object
-- reference in their bodies is schema-qualified.
ALTER FUNCTION public.get_events_for_management(text[],text,integer,integer) OWNER TO postgres;
ALTER FUNCTION public.get_open_events_for_registration() OWNER TO postgres;
ALTER FUNCTION public.get_active_events(boolean) OWNER TO postgres;
ALTER FUNCTION public.get_event_registrations(uuid) OWNER TO postgres;
ALTER FUNCTION public.export_event_registrations(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_event_lifecycle_history(uuid,text,integer,integer) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_events_for_management(text[],text,integer,integer)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_open_events_for_registration()
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_active_events(boolean)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_event_registrations(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.export_event_registrations(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_event_lifecycle_history(uuid,text,integer,integer)
    FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.get_events_for_management(text[],text,integer,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_open_events_for_registration() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_active_events(boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_event_registrations(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.export_event_registrations(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_event_lifecycle_history(uuid,text,integer,integer) TO authenticated;

COMMIT;
