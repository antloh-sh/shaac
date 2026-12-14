-- =====================================================================
-- AAC Staff Portal - Event Registration module
-- Run once in the Supabase SQL Editor. Safe to re-run.
-- Requires existing functions: public.is_admin(), public.get_my_role()
--
-- Design notes
--  * Staff never touch the new tables directly. All staff access goes through
--    SECURITY DEFINER functions that check the caller is admin or staff, so the
--    5-match cap on resident search is a real limit, not just a UI limit.
--  * "Outside boundary" is worked out when the registration is saved, by
--    nric_in_service_boundary(): the resident's own flag from the CSV
--    (ResidesWithinServiceBoundary Yes/No) wins; then the member record; a person
--    on the list with a blank flag counts as inside; anyone on neither list is outside.
--  * While anyone is waitlisted, new sign-ups join the waitlist (queue order).
--  * Membership status is kept on residents (from the CSV) and copied onto each
--    registration when it is made (a snapshot: later imports do not rewrite history).
--    Looked up from the NRIC in this order: residents list, member records,
--    otherwise 'Not on record'. It is never typed in by staff.
--  * Nothing is deleted: events use is_deleted, registrations use status =
--    'Cancelled'. Cancelled rows are kept as history; the same person can
--    register again later (partial unique index, not a table-wide UNIQUE).
--  * Only exception: TRUNCATE public.residents inside import_residents().
-- =====================================================================

-- ---------- Pre-flight ------------------------------------------------------
-- The residents import reuses the existing household-ID function from the member records.
DO $$
BEGIN
    IF to_regprocedure('public.fn_generate_household_id(text)') IS NULL THEN
        RAISE EXCEPTION 'public.fn_generate_household_id(text) was not found. It is needed so residents get the same household IDs as members.';
    END IF;
END $$;

-- ---------- 0. Helpers -----------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_staff_or_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$ SELECT COALESCE(public.get_my_role() IN ('admin', 'staff'), false); $$;

-- Internal: parse DD-Mon-YYYY or YYYY-MM-DD; anything else (or an impossible date) becomes NULL instead of an error
CREATE OR REPLACE FUNCTION public.safe_to_date(p_text text)
RETURNS date
LANGUAGE plpgsql STABLE
SET search_path = public, pg_catalog
AS $$
DECLARE
    v text := btrim(coalesce(p_text, ''));
BEGIN
    IF v ~ '^\d{1,2}-[A-Za-z]{3}-\d{4}$' THEN
        RETURN to_date(v, 'DD-Mon-YYYY');
    ELSIF v ~ '^\d{4}-\d{2}-\d{2}$' THEN
        RETURN v::date;
    END IF;
    RETURN NULL;
EXCEPTION WHEN others THEN
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.events_set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_catalog
AS $$ BEGIN NEW.updated_at := now(); RETURN NEW; END; $$;

-- ---------- 1. Tables ------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.residents (
    id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    nric           text UNIQUE NOT NULL,
    fullnamenative text NOT NULL,
    dateofbirth    date NOT NULL,
    gender         text,
    homephone      text,
    mobilephone    text,
    postalcode     text,
    fulladdress    text,
    membershipstatus text,                      -- from the CSV (Joined / Pending / blank)
    resideswithinserviceboundary boolean,       -- from the CSV (Yes / No / blank = unknown)
    created_at     timestamptz DEFAULT now(),
    updated_at     timestamptz DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.aac_events (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    description   text NOT NULL,
    event_date    date NOT NULL,
    start_time    time NOT NULL,
    end_time      time NOT NULL,
    venue         text NOT NULL,
    suitable_for  text[],
    note          text,
    max_capacity  int  NOT NULL DEFAULT 999 CHECK (max_capacity >= 1),  -- 999 = unlimited
    is_deleted    boolean NOT NULL DEFAULT false,
    created_at    timestamptz DEFAULT now(),
    updated_at    timestamptz DEFAULT now(),
    CONSTRAINT aac_events_time_order CHECK (end_time > start_time)
);

CREATE TABLE IF NOT EXISTS public.event_registrations (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id            uuid NOT NULL REFERENCES public.aac_events(id),
    nric                text NOT NULL,
    fullname            text NOT NULL,
    dateofbirth         date NOT NULL,
    gender              text,
    contactnumber       text,
    postalcode          text,
    dietaryrequirement  text NOT NULL DEFAULT 'Regular',
    comments            text,
    status              text NOT NULL DEFAULT 'Registered',
    cancellation_reason text,
    outside_boundary    boolean NOT NULL DEFAULT false,
    membershipstatus    text NOT NULL DEFAULT 'Not on record',   -- snapshot at registration
    registered_by       uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    cancelled_by        uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    promoted_at         timestamptz,
    promoted_by         uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at          timestamptz DEFAULT now(),
    updated_at          timestamptz DEFAULT now(),
    CONSTRAINT event_reg_nric_format CHECK (nric ~ '^[STFGM][0-9]{7}[A-Z]$'),
    CONSTRAINT event_reg_status CHECK (status IN ('Registered', 'Waitlisted', 'Cancelled')),
    CONSTRAINT event_reg_dietary CHECK (dietaryrequirement IN ('Regular', 'Halal', 'Vegetarian', 'Others')),
    CONSTRAINT event_reg_cancel_reason CHECK (status <> 'Cancelled' OR length(btrim(coalesce(cancellation_reason, ''))) > 0)
);

-- If the tables already exist from an earlier run, add the membership-status columns
ALTER TABLE public.residents           ADD COLUMN IF NOT EXISTS membershipstatus text;
ALTER TABLE public.residents           ADD COLUMN IF NOT EXISTS resideswithinserviceboundary boolean;
ALTER TABLE public.event_registrations ADD COLUMN IF NOT EXISTS membershipstatus text NOT NULL DEFAULT 'Not on record';

-- Household ID, optional date of birth, in-boundary-only events, registration closing time
ALTER TABLE public.residents           ADD COLUMN IF NOT EXISTS householdid text;
ALTER TABLE public.residents           ALTER COLUMN dateofbirth DROP NOT NULL;
ALTER TABLE public.aac_events          ADD COLUMN IF NOT EXISTS in_boundary_only boolean NOT NULL DEFAULT false;
ALTER TABLE public.aac_events          ADD COLUMN IF NOT EXISTS registration_closes_at timestamptz;
ALTER TABLE public.event_registrations ADD COLUMN IF NOT EXISTS householdid text;   -- snapshot taken when registering
CREATE INDEX IF NOT EXISTS idx_residents_householdid ON public.residents (householdid) WHERE householdid IS NOT NULL;

-- One ACTIVE registration per person per event; cancelled rows stay as history
CREATE UNIQUE INDEX IF NOT EXISTS event_registrations_active_unique
    ON public.event_registrations (event_id, nric) WHERE status <> 'Cancelled';
CREATE INDEX IF NOT EXISTS idx_event_reg_event_status
    ON public.event_registrations (event_id, status, created_at);
CREATE INDEX IF NOT EXISTS idx_events_date
    ON public.aac_events (event_date) WHERE is_deleted = false;

DROP TRIGGER IF EXISTS trg_residents_updated_at  ON public.residents;
DROP TRIGGER IF EXISTS trg_events_updated_at     ON public.aac_events;
DROP TRIGGER IF EXISTS trg_event_reg_updated_at  ON public.event_registrations;
CREATE TRIGGER trg_residents_updated_at BEFORE UPDATE ON public.residents
    FOR EACH ROW EXECUTE FUNCTION public.events_set_updated_at();
CREATE TRIGGER trg_events_updated_at BEFORE UPDATE ON public.aac_events
    FOR EACH ROW EXECUTE FUNCTION public.events_set_updated_at();
CREATE TRIGGER trg_event_reg_updated_at BEFORE UPDATE ON public.event_registrations
    FOR EACH ROW EXECUTE FUNCTION public.events_set_updated_at();

-- ---------- 2. Row Level Security -----------------------------------------
ALTER TABLE public.residents           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.aac_events          ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.event_registrations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Admins have full access" ON public.residents;
DROP POLICY IF EXISTS "Admins have full access" ON public.aac_events;
DROP POLICY IF EXISTS "Admins have full access" ON public.event_registrations;
CREATE POLICY "Admins have full access" ON public.residents
    FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY "Admins have full access" ON public.aac_events
    FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY "Admins have full access" ON public.event_registrations
    FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
-- (No staff policies on purpose: staff use the functions below.)

REVOKE ALL ON public.residents, public.aac_events, public.event_registrations FROM anon;
-- Enforce "never delete": even admins cannot DELETE/TRUNCATE through the API
REVOKE DELETE, TRUNCATE ON public.residents, public.aac_events, public.event_registrations FROM authenticated;

-- ---------- 2b. Service-boundary rule (internal; one place for the logic) --
CREATE OR REPLACE FUNCTION public.nric_in_service_boundary(p_nric text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
    SELECT coalesce(
        (SELECT r.resideswithinserviceboundary FROM public.residents r WHERE r.nric = p_nric),
        (SELECT m.resideswithinserviceboundarystr FROM public.aac_member_details m WHERE m.registrationdocumentnumber = p_nric),
        EXISTS (SELECT 1 FROM public.residents r2 WHERE r2.nric = p_nric)
    );
$$;

-- Rebuilds the residents list in two steps:
--   1. People from the CSV whose status is Pending / Withdrawn / Terminated. Their household ID comes from the
--      existing fn_generate_household_id(), run on the address built from the CSV columns, so a Pending person at
--      the same flat as a Joined member gets the same ID. (If the block or postal code is missing the function
--      only returns a hash; those people get no household ID.)
--   2. Every Joined member from aac_member_details (household ID copied as-is). If a person is in both, the
--      member record wins. Joined rows in the CSV are not used.
-- Only the NRIC and a name are compulsory; a missing or unreadable date of birth is stored as NULL.
-- CSV keys: membershipstatus, nric, fullnamenative, dateofbirth, gender, homephone, mobilephone, postalcode,
--           blockno, storeyunit, streetname, resideswithinserviceboundary (Yes / No / blank)
CREATE OR REPLACE FUNCTION public.import_residents(import_data jsonb)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_old            bigint;
    v_rows           bigint;
    v_valid          bigint;
    v_people         bigint;
    v_skipped_id     bigint;
    v_merged         bigint;
    v_other_status   bigint;
    v_csv_joined     bigint;
    v_joined_missing bigint;
    v_csv_in         bigint;
    v_csv_hh         bigint;
    v_overridden     bigint;
    v_member_in      bigint;
    v_member_hh      bigint;
    v_total          bigint;
    v_null_dob       bigint;
BEGIN
    IF NOT COALESCE(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: admin role required';
    END IF;
    IF import_data IS NULL OR jsonb_typeof(import_data) <> 'array' OR jsonb_array_length(import_data) = 0 THEN
        RAISE EXCEPTION 'Import data is empty - existing residents were not changed.';
    END IF;

    v_rows := jsonb_array_length(import_data);
    SELECT count(*) INTO v_old FROM public.residents;

    CREATE TEMP TABLE _res_all ON COMMIT DROP AS
    SELECT
        t.ord,
        upper(btrim(t.obj->>'nric'))                              AS nric,
        btrim(t.obj->>'fullnamenative')                           AS fullname,
        public.safe_to_date(t.obj->>'dateofbirth')                AS dob,
        NULLIF(btrim(t.obj->>'gender'), '')                       AS gender,
        NULLIF(btrim(t.obj->>'homephone'), '')                    AS homephone,
        NULLIF(btrim(t.obj->>'mobilephone'), '')                  AS mobilephone,
        NULLIF(btrim(t.obj->>'postalcode'), '')                   AS postal,
        lower(btrim(coalesce(t.obj->>'membershipstatus', '')))    AS mstatus,
        NULLIF(btrim(t.obj->>'membershipstatus'), '')             AS mstatus_text,
        CASE lower(btrim(coalesce(t.obj->>'resideswithinserviceboundary', '')))
            WHEN 'yes' THEN true  WHEN 'y' THEN true  WHEN 'true'  THEN true
            WHEN 'no'  THEN false WHEN 'n' THEN false WHEN 'false' THEN false
        END                                                       AS inbound,
        NULLIF(btrim(t.obj->>'blockno'), '')                      AS blockno,
        NULLIF(btrim(t.obj->>'streetname'), '')                   AS streetname,
        NULLIF(btrim(t.obj->>'storeyunit'), '')                   AS storeyunit
    FROM jsonb_array_elements(import_data) WITH ORDINALITY AS t(obj, ord);

    -- one entry per NRIC; the last row wins
    CREATE TEMP TABLE _res_people ON COMMIT DROP AS
    SELECT s.* FROM (
        SELECT a.*, row_number() OVER (PARTITION BY a.nric ORDER BY a.ord DESC) AS rn
        FROM _res_all a
        WHERE a.nric <> '' AND a.fullname <> ''
    ) s WHERE s.rn = 1;

    SELECT count(*) INTO v_valid  FROM _res_all a WHERE a.nric <> '' AND a.fullname <> '';
    SELECT count(*) INTO v_people FROM _res_people;
    v_skipped_id := v_rows - v_valid;
    v_merged     := v_valid - v_people;
    IF v_people = 0 THEN
        RAISE EXCEPTION 'No valid rows found (each row needs an NRIC and a name) - existing residents were not changed.';
    END IF;

    SELECT count(*) INTO v_csv_joined   FROM _res_people p WHERE p.mstatus = 'joined';
    SELECT count(*) INTO v_other_status FROM _res_people p WHERE p.mstatus NOT IN ('pending', 'withdrawn', 'terminated', 'joined');
    SELECT count(*) INTO v_joined_missing
    FROM _res_people p
    WHERE p.mstatus = 'joined'
      AND NOT EXISTS (SELECT 1 FROM public.aac_member_details m
                      WHERE upper(btrim(m.registrationdocumentnumber)) = p.nric
                        AND lower(btrim(coalesce(m.currentmembershipstatus, ''))) = 'joined');

    TRUNCATE public.residents;   -- full refresh; rolled back automatically if anything below fails

    -- 1. CSV people (Pending / Withdrawn / Terminated)
    INSERT INTO public.residents
        (nric, fullnamenative, dateofbirth, gender, homephone, mobilephone, postalcode,
         membershipstatus, resideswithinserviceboundary, fulladdress, householdid)
    SELECT c.nric, c.fullname, c.dob, c.gender, c.homephone, c.mobilephone, c.postal,
           c.mstatus_text, c.inbound, c.addr,
           CASE WHEN c.hid ~ '^[0-9a-f]{32}$' THEN NULL ELSE c.hid END
    FROM (
        SELECT p.*, a.addr,
               CASE WHEN a.addr IS NULL THEN NULL ELSE public.fn_generate_household_id(a.addr) END AS hid
        FROM _res_people p
        CROSS JOIN LATERAL (
            SELECT NULLIF(concat_ws(', ',
                       p.blockno,
                       p.streetname,
                       CASE WHEN p.storeyunit IS NOT NULL THEN '#' || ltrim(p.storeyunit, '#') END,
                       CASE WHEN p.postal     IS NOT NULL THEN 'Singapore ' || p.postal END), '') AS addr
        ) a
        WHERE p.mstatus IN ('pending', 'withdrawn', 'terminated')
    ) c;
    GET DIAGNOSTICS v_csv_in = ROW_COUNT;
    SELECT count(*) INTO v_csv_hh FROM public.residents r WHERE r.householdid IS NOT NULL;

    -- 2. Joined members from the member records (they win over a CSV row for the same NRIC)
    SELECT count(*) INTO v_overridden
    FROM public.residents r
    WHERE EXISTS (SELECT 1 FROM public.aac_member_details m
                  WHERE upper(btrim(m.registrationdocumentnumber)) = r.nric
                    AND lower(btrim(coalesce(m.currentmembershipstatus, ''))) = 'joined');

    INSERT INTO public.residents
        (nric, fullnamenative, dateofbirth, gender, homephone, mobilephone, postalcode,
         membershipstatus, resideswithinserviceboundary, fulladdress, householdid)
    SELECT
        upper(btrim(m.registrationdocumentnumber)),
        btrim(m.fullnamenative),
        m.dateofbirth,
        NULLIF(btrim(coalesce(m.gender, '')), ''),
        substring(m.phone FROM '\(H\)\s*(\d+)'),                                   -- "(H) 6123 4567" -> home
        coalesce(substring(m.phone FROM '\(M\)\s*(\d+)'),                          -- "(M) 9123 4567" -> mobile
                 CASE WHEN m.phone !~ '\((M|H)\)' THEN NULLIF(regexp_replace(m.phone, '\D', '', 'g'), '') END),
        coalesce(substring(upper(m.fulladdress) FROM 'SINGAPORE\s+(\d{6})'),      -- best-effort postal code
                 substring(upper(btrim(m.fulladdress)) FROM '(\d{6})$')),
        'Joined',
        m.resideswithinserviceboundarystr,
        m.fulladdress,
        m.householdid
    FROM public.aac_member_details m
    WHERE lower(btrim(coalesce(m.currentmembershipstatus, ''))) = 'joined'
    ON CONFLICT (nric) DO UPDATE SET
        fullnamenative              = EXCLUDED.fullnamenative,
        dateofbirth                 = EXCLUDED.dateofbirth,
        gender                      = EXCLUDED.gender,
        homephone                   = EXCLUDED.homephone,
        mobilephone                 = EXCLUDED.mobilephone,
        postalcode                  = EXCLUDED.postalcode,
        membershipstatus            = EXCLUDED.membershipstatus,
        resideswithinserviceboundary = EXCLUDED.resideswithinserviceboundary,
        fulladdress                 = EXCLUDED.fulladdress,
        householdid                 = EXCLUDED.householdid;
    GET DIAGNOSTICS v_member_in = ROW_COUNT;

    SELECT count(*) INTO v_member_hh FROM public.residents r
    WHERE lower(coalesce(r.membershipstatus, '')) = 'joined' AND r.householdid IS NOT NULL;
    SELECT count(*) INTO v_total    FROM public.residents;
    SELECT count(*) INTO v_null_dob FROM public.residents r WHERE r.dateofbirth IS NULL;

    RETURN format(
        E'Replaced %s existing residents with %s.\n'
        'From the CSV: %s people (Pending / Withdrawn / Terminated), %s with a household ID, %s without one (address incomplete).\n'
        'From member records: %s Joined members (%s with a household ID); %s CSV people were replaced by their member record.\n'
        'Skipped from the CSV: %s rows without an NRIC or name, %s with another status; %s repeated rows merged.\n'
        'Not imported: %s Joined people in the CSV who are not Joined in the member records.\n'
        'People with no date of birth: %s.',
        v_old, v_total,
        v_csv_in, v_csv_hh, v_csv_in - v_csv_hh,
        v_member_in, v_member_hh, v_overridden,
        v_skipped_id, v_other_status, v_merged,
        v_joined_missing,
        v_null_dob);
END;
$$;

DROP FUNCTION IF EXISTS public.search_residents_for_event(text);
CREATE OR REPLACE FUNCTION public.search_residents_for_event(search_term text)
RETURNS TABLE (
    nric text, fullnamenative text, dateofbirth date, gender text,
    homephone text, mobilephone text, postalcode text, fulladdress text,
    is_in_boundary boolean, membershipstatus text, householdid text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_term  text;
    v_like  text;
    v_count bigint;
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    v_term := btrim(coalesce(search_term, ''));
    IF length(v_term) < 2 THEN
        RAISE EXCEPTION 'Please enter at least 2 characters.';
    END IF;
    v_like := '%' || replace(replace(replace(v_term, '\', '\\'), '%', '\%'), '_', '\_') || '%';

    SELECT count(*) INTO v_count
    FROM public.residents r
    WHERE r.nric ILIKE v_like OR r.fullnamenative ILIKE v_like
       OR r.mobilephone ILIKE v_like OR r.homephone ILIKE v_like;

    IF v_count > 5 THEN
        RAISE EXCEPTION 'Too many results (%) found. Please refine your search.', v_count;
    END IF;

    RETURN QUERY
    SELECT r.nric, r.fullnamenative, r.dateofbirth, r.gender, r.homephone, r.mobilephone,
           r.postalcode, r.fulladdress,
           public.nric_in_service_boundary(r.nric),
           r.membershipstatus, r.householdid
    FROM public.residents r
    WHERE r.nric ILIKE v_like OR r.fullnamenative ILIKE v_like
       OR r.mobilephone ILIKE v_like OR r.homephone ILIKE v_like
    ORDER BY r.fullnamenative;
END;
$$;

-- People who share a household ID with a search result (staff + admin). Capped so one search cannot
-- list a whole building: more than 12 people sharing an ID is refused.
CREATE OR REPLACE FUNCTION public.get_household_members_for_registration(p_householdid text)
RETURNS TABLE (
    nric text, fullnamenative text, dateofbirth date, gender text,
    mobilephone text, homephone text, postalcode text, fulladdress text,
    is_in_boundary boolean, membershipstatus text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_hh    text := btrim(coalesce(p_householdid, ''));
    v_count bigint;
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    IF v_hh = '' THEN RETURN; END IF;

    SELECT count(*) INTO v_count FROM public.residents r WHERE r.householdid = v_hh;
    IF v_count > 12 THEN
        RAISE EXCEPTION 'This household has % people - too many to list. Search for each person individually.', v_count;
    END IF;

    RETURN QUERY
    SELECT r.nric, r.fullnamenative, r.dateofbirth, r.gender, r.mobilephone, r.homephone,
           r.postalcode, r.fulladdress, public.nric_in_service_boundary(r.nric), r.membershipstatus
    FROM public.residents r
    WHERE r.householdid = v_hh
    ORDER BY r.fullnamenative;
END;
$$;

DROP FUNCTION IF EXISTS public.get_active_events(boolean);
CREATE OR REPLACE FUNCTION public.get_active_events(include_past boolean DEFAULT false)
RETURNS TABLE (
    id uuid, description text, event_date date, start_time time, end_time time,
    venue text, suitable_for text[], note text, max_capacity int,
    registered_count bigint, waitlisted_count bigint,
    in_boundary_only boolean, registration_closes_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    RETURN QUERY
    SELECT e.id, e.description, e.event_date, e.start_time, e.end_time, e.venue,
           e.suitable_for, e.note, e.max_capacity,
           (SELECT count(*) FROM public.event_registrations er WHERE er.event_id = e.id AND er.status = 'Registered'),
           (SELECT count(*) FROM public.event_registrations er WHERE er.event_id = e.id AND er.status = 'Waitlisted'),
           e.in_boundary_only, e.registration_closes_at
    FROM public.aac_events e
    WHERE e.is_deleted = false
      AND (include_past OR e.event_date >= (now() AT TIME ZONE 'Asia/Singapore')::date)
    ORDER BY e.event_date, e.start_time;
END;
$$;

-- (Signature changed: two optional parameters were added, so the old 9-argument version is dropped first.)
DROP FUNCTION IF EXISTS public.upsert_event(uuid, text, date, time, time, text, text[], text, integer);
CREATE OR REPLACE FUNCTION public.upsert_event(
    p_id                      uuid,
    p_description             text,
    p_event_date              date,
    p_start_time              time,
    p_end_time                time,
    p_venue                   text,
    p_suitable_for            text[],
    p_note                    text,
    p_max_capacity            int         DEFAULT 999,
    p_in_boundary_only        boolean     DEFAULT false,
    p_registration_closes_at  timestamptz DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_id uuid;
BEGIN
    IF NOT COALESCE(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: admin role required';
    END IF;
    IF btrim(coalesce(p_description, '')) = '' THEN RAISE EXCEPTION 'Description is required.'; END IF;
    IF btrim(coalesce(p_venue, '')) = ''       THEN RAISE EXCEPTION 'Venue is required.'; END IF;
    IF p_event_date IS NULL OR p_start_time IS NULL OR p_end_time IS NULL THEN
        RAISE EXCEPTION 'Date, start time and end time are required.';
    END IF;
    IF p_end_time <= p_start_time THEN RAISE EXCEPTION 'End time must be after start time.'; END IF;
    IF coalesce(p_max_capacity, 0) < 1 THEN RAISE EXCEPTION 'Capacity must be at least 1 (999 = unlimited).'; END IF;

    IF p_id IS NULL THEN
        INSERT INTO public.aac_events
            (description, event_date, start_time, end_time, venue, suitable_for, note, max_capacity,
             in_boundary_only, registration_closes_at)
        VALUES (btrim(p_description), p_event_date, p_start_time, p_end_time, btrim(p_venue),
                p_suitable_for, NULLIF(btrim(coalesce(p_note, '')), ''), p_max_capacity,
                coalesce(p_in_boundary_only, false), p_registration_closes_at)
        RETURNING id INTO v_id;
    ELSE
        UPDATE public.aac_events e
        SET description = btrim(p_description), event_date = p_event_date, start_time = p_start_time,
            end_time = p_end_time, venue = btrim(p_venue), suitable_for = p_suitable_for,
            note = NULLIF(btrim(coalesce(p_note, '')), ''), max_capacity = p_max_capacity,
            in_boundary_only = coalesce(p_in_boundary_only, false),
            registration_closes_at = p_registration_closes_at
        WHERE e.id = p_id AND e.is_deleted = false;
        IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.'; END IF;
        v_id := p_id;
    END IF;
    RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.soft_delete_event(p_event_id uuid)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
BEGIN
    IF NOT COALESCE(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: admin role required';
    END IF;
    UPDATE public.aac_events e SET is_deleted = true WHERE e.id = p_event_id AND e.is_deleted = false;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.'; END IF;
END;
$$;

-- ---------- 6. Registrations ----------------------------------------------
-- Returns {"id", "status", "outside_boundary", "membershipstatus"}.
-- Errors: DUPLICATE_REGISTRATION (DETAIL = existing registration id, HINT = its status),
--         EVENT_NOT_FOUND, EVENT_ENDED, plus readable validation messages.
CREATE OR REPLACE FUNCTION public.register_for_event(
    p_event_id           uuid,
    p_nric               text,
    p_fullname           text,
    p_dateofbirth        date,
    p_gender             text DEFAULT NULL,
    p_contactnumber      text DEFAULT NULL,
    p_postalcode         text DEFAULT NULL,
    p_dietaryrequirement text DEFAULT 'Regular',
    p_comments           text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_nric       text := upper(btrim(coalesce(p_nric, '')));
    v_name       text := btrim(coalesce(p_fullname, ''));
    v_diet       text := coalesce(NULLIF(btrim(coalesce(p_dietaryrequirement, '')), ''), 'Regular');
    v_event      public.aac_events%ROWTYPE;
    v_existing   public.event_registrations%ROWTYPE;
    v_registered bigint;
    v_waitlisted bigint;
    v_status     text;
    v_outside    boolean;
    v_mstatus    text;
    v_household  text;
    v_id         uuid;
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    IF v_nric = ''                              THEN RAISE EXCEPTION 'NRIC is required.'; END IF;
    IF v_nric !~ '^[STFGM][0-9]{7}[A-Z]$'      THEN RAISE EXCEPTION 'Invalid NRIC format.'; END IF;
    IF v_name = ''                              THEN RAISE EXCEPTION 'Full name is required.'; END IF;
    IF p_dateofbirth IS NULL                    THEN RAISE EXCEPTION 'Date of birth is required.'; END IF;
    IF v_diet NOT IN ('Regular', 'Halal', 'Vegetarian', 'Others') THEN
        RAISE EXCEPTION 'Invalid dietary requirement.';
    END IF;

    SELECT * INTO v_event FROM public.aac_events e WHERE e.id = p_event_id AND e.is_deleted = false;
    IF NOT FOUND THEN RAISE EXCEPTION 'EVENT_NOT_FOUND'; END IF;
    IF v_event.event_date < (now() AT TIME ZONE 'Asia/Singapore')::date THEN
        RAISE EXCEPTION 'EVENT_ENDED';
    END IF;

    -- One registration at a time per event, so two staff cannot both take the last seat
    PERFORM pg_advisory_xact_lock(hashtextextended('event_registration:' || p_event_id::text, 0));

    SELECT * INTO v_existing FROM public.event_registrations er
    WHERE er.event_id = p_event_id AND er.nric = v_nric AND er.status <> 'Cancelled';
    IF FOUND THEN
        RAISE EXCEPTION 'DUPLICATE_REGISTRATION' USING DETAIL = v_existing.id::text, HINT = v_existing.status;
    END IF;

    SELECT count(*) FILTER (WHERE er.status = 'Registered'),
           count(*) FILTER (WHERE er.status = 'Waitlisted')
      INTO v_registered, v_waitlisted
    FROM public.event_registrations er WHERE er.event_id = p_event_id;

    -- Full, or people already waiting: join the queue. (999 = unlimited)
    IF v_event.max_capacity < 999 AND (v_registered >= v_event.max_capacity OR v_waitlisted > 0) THEN
        v_status := 'Waitlisted';
    ELSE
        v_status := 'Registered';
    END IF;

    v_outside := NOT public.nric_in_service_boundary(v_nric);

    -- Membership status as it stands today: residents list, then member records, else 'Not on record'
    v_mstatus := coalesce(
        (SELECT r.membershipstatus FROM public.residents r WHERE r.nric = v_nric),
        (SELECT m.currentmembershipstatus FROM public.aac_member_details m WHERE m.registrationdocumentnumber = v_nric),
        'Not on record');

    -- Household snapshot (NULL for someone typed in who is not on the residents list)
    SELECT r.householdid INTO v_household FROM public.residents r WHERE r.nric = v_nric;

    BEGIN
        INSERT INTO public.event_registrations
            (event_id, nric, fullname, dateofbirth, gender, contactnumber, postalcode,
             dietaryrequirement, comments, status, outside_boundary, membershipstatus, householdid, registered_by)
        VALUES
            (p_event_id, v_nric, v_name, p_dateofbirth,
             NULLIF(btrim(coalesce(p_gender, '')), ''),
             NULLIF(btrim(coalesce(p_contactnumber, '')), ''),
             NULLIF(btrim(coalesce(p_postalcode, '')), ''),
             v_diet, NULLIF(btrim(coalesce(p_comments, '')), ''),
             v_status, v_outside, v_mstatus, v_household, auth.uid())
        RETURNING id INTO v_id;
    EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'DUPLICATE_REGISTRATION';
    END;

    RETURN jsonb_build_object('id', v_id, 'status', v_status, 'outside_boundary', v_outside, 'membershipstatus', v_mstatus);
END;
$$;

-- Edit details of an active registration (never the event, NRIC or status)
CREATE OR REPLACE FUNCTION public.update_event_registration(
    p_reg_id             uuid,
    p_fullname           text,
    p_dateofbirth        date,
    p_gender             text,
    p_contactnumber      text,
    p_postalcode         text,
    p_dietaryrequirement text,
    p_comments           text
)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_diet text := coalesce(NULLIF(btrim(coalesce(p_dietaryrequirement, '')), ''), 'Regular');
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    IF btrim(coalesce(p_fullname, '')) = '' THEN RAISE EXCEPTION 'Full name is required.'; END IF;
    IF p_dateofbirth IS NULL                THEN RAISE EXCEPTION 'Date of birth is required.'; END IF;
    IF v_diet NOT IN ('Regular', 'Halal', 'Vegetarian', 'Others') THEN
        RAISE EXCEPTION 'Invalid dietary requirement.';
    END IF;

    UPDATE public.event_registrations er
    SET fullname = btrim(p_fullname),
        dateofbirth = p_dateofbirth,
        gender = NULLIF(btrim(coalesce(p_gender, '')), ''),
        contactnumber = NULLIF(btrim(coalesce(p_contactnumber, '')), ''),
        postalcode = NULLIF(btrim(coalesce(p_postalcode, '')), ''),
        dietaryrequirement = v_diet,
        comments = NULLIF(btrim(coalesce(p_comments, '')), '')
    WHERE er.id = p_reg_id AND er.status <> 'Cancelled';
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found or already cancelled.'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_event_registration(p_reg_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_event_id uuid;
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    IF btrim(coalesce(p_reason, '')) = '' THEN
        RAISE EXCEPTION 'A cancellation reason is required.';
    END IF;

    SELECT er.event_id INTO v_event_id FROM public.event_registrations er WHERE er.id = p_reg_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('event_registration:' || v_event_id::text, 0));

    UPDATE public.event_registrations er
    SET status = 'Cancelled', cancellation_reason = btrim(p_reason), cancelled_by = auth.uid()
    WHERE er.id = p_reg_id AND er.status <> 'Cancelled';
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration is already cancelled.'; END IF;
END;
$$;

-- Admin only. Returns {"status", "over_capacity"}; promotes even if the event is full (admin override).
CREATE OR REPLACE FUNCTION public.promote_waitlisted_member(p_reg_id uuid)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
    v_reg        public.event_registrations%ROWTYPE;
    v_capacity   int;
    v_registered bigint;
    v_over       boolean;
BEGIN
    IF NOT COALESCE(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Access denied: admin role required';
    END IF;

    SELECT * INTO v_reg FROM public.event_registrations er WHERE er.id = p_reg_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('event_registration:' || v_reg.event_id::text, 0));

    SELECT er.status INTO v_reg.status FROM public.event_registrations er WHERE er.id = p_reg_id;  -- re-read after lock
    IF v_reg.status <> 'Waitlisted' THEN RAISE EXCEPTION 'Only waitlisted registrations can be promoted.'; END IF;

    SELECT e.max_capacity INTO v_capacity FROM public.aac_events e WHERE e.id = v_reg.event_id;
    SELECT count(*) INTO v_registered FROM public.event_registrations er
    WHERE er.event_id = v_reg.event_id AND er.status = 'Registered';
    v_over := v_capacity < 999 AND v_registered >= v_capacity;

    UPDATE public.event_registrations er
    SET status = 'Registered', promoted_at = now(), promoted_by = auth.uid()
    WHERE er.id = p_reg_id;

    RETURN jsonb_build_object('status', 'Registered', 'over_capacity', v_over);
END;
$$;

DROP FUNCTION IF EXISTS public.get_event_registrations(uuid);
CREATE OR REPLACE FUNCTION public.get_event_registrations(p_event_id uuid)
RETURNS TABLE (
    id uuid, nric text, fullname text, dateofbirth date, gender text,
    contactnumber text, postalcode text, dietaryrequirement text, comments text,
    status text, cancellation_reason text, outside_boundary boolean, membershipstatus text,
    householdid text, created_at timestamptz, promoted_at timestamptz, waitlist_position bigint
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    RETURN QUERY
    SELECT er.id, er.nric, er.fullname, er.dateofbirth, er.gender, er.contactnumber, er.postalcode,
           er.dietaryrequirement, er.comments, er.status, er.cancellation_reason, er.outside_boundary,
           er.membershipstatus, er.householdid, er.created_at, er.promoted_at,
           CASE WHEN er.status = 'Waitlisted'
                THEN row_number() OVER (PARTITION BY er.status ORDER BY er.created_at) END
    FROM public.event_registrations er
    WHERE er.event_id = p_event_id
    ORDER BY CASE er.status WHEN 'Registered' THEN 1 WHEN 'Waitlisted' THEN 2 ELSE 3 END, er.created_at;
END;
$$;

DROP FUNCTION IF EXISTS public.export_event_registrations(uuid);
CREATE OR REPLACE FUNCTION public.export_event_registrations(p_event_id uuid)
RETURNS TABLE (
    event_description text, event_date date, registration_closes_sgt text,
    nric text, fullname text, age_on_event_date int,
    gender text, contactnumber text, postalcode text, dietaryrequirement text, comments text,
    status text, cancellation_reason text, outside_boundary boolean, membership_status text,
    household_id text, registered_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    RETURN QUERY
    SELECT e.description, e.event_date,
           to_char(e.registration_closes_at AT TIME ZONE 'Asia/Singapore', 'DD Mon YYYY HH24:MI'),
           er.nric, er.fullname,
           date_part('year', age(e.event_date::timestamp, er.dateofbirth::timestamp))::int,
           er.gender, er.contactnumber, er.postalcode, er.dietaryrequirement, er.comments,
           er.status, er.cancellation_reason, er.outside_boundary, er.membershipstatus,
           er.householdid, er.created_at
    FROM public.event_registrations er
    JOIN public.aac_events e ON e.id = er.event_id
    WHERE er.event_id = p_event_id
    ORDER BY CASE er.status WHEN 'Registered' THEN 1 WHEN 'Waitlisted' THEN 2 ELSE 3 END, er.created_at;
END;
$$;

-- ---------- 7. Permissions: no anonymous access, signed-in users only -----
REVOKE EXECUTE ON FUNCTION
    public.is_staff_or_admin(),
    public.events_set_updated_at(),
    public.import_residents(jsonb),
    public.search_residents_for_event(text),
    public.get_active_events(boolean),
    public.upsert_event(uuid, text, date, time, time, text, text[], text, integer, boolean, timestamptz),
    public.get_household_members_for_registration(text),
    public.soft_delete_event(uuid),
    public.register_for_event(uuid, text, text, date, text, text, text, text, text),
    public.update_event_registration(uuid, text, date, text, text, text, text, text),
    public.cancel_event_registration(uuid, text),
    public.promote_waitlisted_member(uuid),
    public.get_event_registrations(uuid),
    public.export_event_registrations(uuid)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
    public.is_staff_or_admin(),
    public.import_residents(jsonb),
    public.search_residents_for_event(text),
    public.get_active_events(boolean),
    public.upsert_event(uuid, text, date, time, time, text, text[], text, integer, boolean, timestamptz),
    public.get_household_members_for_registration(text),
    public.soft_delete_event(uuid),
    public.register_for_event(uuid, text, text, date, text, text, text, text, text),
    public.update_event_registration(uuid, text, date, text, text, text, text, text),
    public.cancel_event_registration(uuid, text),
    public.promote_waitlisted_member(uuid),
    public.get_event_registrations(uuid),
    public.export_event_registrations(uuid)
TO authenticated;

-- The boundary helper is internal: only the functions above call it (they run as the owner)
REVOKE EXECUTE ON FUNCTION public.nric_in_service_boundary(text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.safe_to_date(text)             FROM PUBLIC, anon, authenticated;
