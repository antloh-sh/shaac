-- Local-only schema-contract fixture. Synthetic data and identities only.
-- This is NOT a production dump; function bodies are test doubles matching the inspected contract.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='shaac_test_admin') THEN CREATE ROLE shaac_test_admin NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='shaac_test_staff') THEN CREATE ROLE shaac_test_staff NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='shaac_test_unauthorised') THEN CREATE ROLE shaac_test_unauthorised NOLOGIN; END IF;
END $roles$;

CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT NULLIF(current_setting('request.jwt.claim.sub', true),'')::uuid
$$;

CREATE SCHEMA cron;
CREATE TABLE cron.job (
  jobid bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  jobname text UNIQUE,
  schedule text NOT NULL,
  command text NOT NULL,
  username name NOT NULL,
  active boolean NOT NULL DEFAULT true,
  database name NOT NULL DEFAULT current_database(),
  nodename text NOT NULL DEFAULT 'localhost',
  nodeport integer NOT NULL DEFAULT 5432
);
INSERT INTO cron.job(jobname,schedule,command,username,active)
VALUES ('fixture-existing-inactive','0 1 * * 1','select 1;',current_user,false),
       ('fixture-existing-active','0 23 * * 0','select 2;',current_user,true);
CREATE TABLE public.shaac_fixture_cron_baseline AS SELECT * FROM cron.job;

CREATE FUNCTION cron.schedule(text,text,text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_id bigint;
BEGIN
  INSERT INTO cron.job(jobname,schedule,command,username,active)
  VALUES ($1,$2,$3,current_user,true) RETURNING jobid INTO v_id;
  RETURN v_id;
END $$;

CREATE TABLE public.aac_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  description text NOT NULL,
  event_date date NOT NULL,
  start_time time NOT NULL,
  end_time time NOT NULL,
  venue text NOT NULL,
  suitable_for text[],
  note text,
  max_capacity integer NOT NULL DEFAULT 999 CHECK(max_capacity >= 1),
  in_boundary_only boolean NOT NULL DEFAULT false,
  registration_closes_at timestamptz,
  is_deleted boolean NOT NULL DEFAULT false,
  registration_started_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT aac_events_time_order CHECK(end_time > start_time)
);

CREATE TABLE public.event_change_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  event_id uuid NOT NULL REFERENCES public.aac_events(id) ON DELETE RESTRICT,
  change_operation_id uuid NOT NULL,
  field_name text NOT NULL CHECK(length(btrim(field_name)) > 0),
  old_value jsonb,
  new_value jsonb,
  reason text NOT NULL CHECK(length(btrim(reason)) > 0),
  changed_by uuid NOT NULL,
  changed_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_event_change_history_event_time
  ON public.event_change_history(event_id, changed_at DESC);
CREATE INDEX idx_event_change_history_operation
  ON public.event_change_history(change_operation_id);

CREATE TABLE public.shaac_fixture_upsert_calls (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id uuid,
  change_reason text,
  called_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.event_registrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  event_id uuid NOT NULL REFERENCES public.aac_events(id) ON DELETE RESTRICT,
  nric text NOT NULL,
  fullname text NOT NULL,
  dateofbirth date NOT NULL,
  gender text,
  contactnumber text,
  postalcode text,
  dietaryrequirement text NOT NULL DEFAULT 'Regular',
  comments text,
  status text NOT NULL CHECK(status IN ('Registered','Waitlisted','Cancelled')),
  cancellation_reason text,
  outside_boundary boolean NOT NULL DEFAULT false,
  membershipstatus text,
  householdid text,
  registered_by uuid,
  cancelled_by uuid,
  promoted_by uuid,
  promoted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT event_reg_cancel_reason CHECK(status <> 'Cancelled' OR NULLIF(btrim(cancellation_reason),'') IS NOT NULL),
  CONSTRAINT event_reg_dietary CHECK(dietaryrequirement IN ('Regular','Halal','Vegetarian','Others')),
  CONSTRAINT event_reg_nric_format CHECK(nric ~ '^[STFGM][0-9]{7}[A-Z]$')
);
CREATE UNIQUE INDEX event_registrations_active_unique
  ON public.event_registrations(event_id,nric) WHERE status <> 'Cancelled';
CREATE INDEX idx_event_reg_event_status ON public.event_registrations(event_id,status,created_at);

CREATE FUNCTION public.is_admin() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
  SELECT current_setting('shaac.test_role',true)='admin'
$$;
CREATE FUNCTION public.is_staff_or_admin() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
  SELECT current_setting('shaac.test_role',true) IN ('admin','staff')
$$;
CREATE FUNCTION public.events_set_updated_at() RETURNS trigger
LANGUAGE plpgsql AS $$ BEGIN NEW.updated_at=clock_timestamp(); RETURN NEW; END $$;
CREATE TRIGGER trg_events_updated_at BEFORE UPDATE ON public.aac_events
FOR EACH ROW EXECUTE FUNCTION public.events_set_updated_at();
CREATE TRIGGER trg_event_reg_updated_at BEFORE UPDATE ON public.event_registrations
FOR EACH ROW EXECUTE FUNCTION public.events_set_updated_at();

-- Contract-compatible 14-argument baseline stub. The real deployed body is richer.
CREATE FUNCTION public.upsert_event(
 p_id uuid, p_description text, p_event_date date, p_start_time time, p_end_time time,
 p_venue text, p_suitable_for text[], p_note text,
 p_max_capacity integer DEFAULT 999, p_in_boundary_only boolean DEFAULT false,
 p_registration_closes_at timestamptz DEFAULT NULL,
 p_impact_reviewed boolean DEFAULT false, p_confirm_impact boolean DEFAULT false,
 p_change_reason text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_id uuid; v_started timestamptz; v_old public.aac_events%ROWTYPE;
 v_new_description text := btrim(p_description);
 v_new_venue text := btrim(p_venue);
 v_new_note text := NULLIF(btrim(coalesce(p_note,'')), '');
 v_new_boundary boolean := coalesce(p_in_boundary_only,false);
BEGIN
 IF NOT public.is_admin() THEN RAISE EXCEPTION 'Access denied: admin role required'; END IF;
 IF p_id IS NULL THEN
   INSERT INTO public.aac_events(description,event_date,start_time,end_time,venue,suitable_for,note,
     max_capacity,in_boundary_only,registration_closes_at)
   VALUES(v_new_description,p_event_date,p_start_time,p_end_time,v_new_venue,p_suitable_for,v_new_note,
     p_max_capacity,v_new_boundary,p_registration_closes_at)
   RETURNING id INTO v_id;
 ELSE
   PERFORM 1 FROM public.aac_events WHERE id=p_id AND is_deleted=false;
   IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
   PERFORM pg_advisory_xact_lock(hashtextextended('event_registration:' || p_id::text, 0));
   SELECT * INTO v_old FROM public.aac_events WHERE id=p_id AND is_deleted=false FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
   IF ROW(v_old.description,v_old.event_date,v_old.start_time,v_old.end_time,v_old.venue,
          v_old.suitable_for,v_old.note,v_old.max_capacity,v_old.in_boundary_only,
          v_old.registration_closes_at)
      IS NOT DISTINCT FROM
      ROW(v_new_description,p_event_date,p_start_time,p_end_time,v_new_venue,
          p_suitable_for,v_new_note,p_max_capacity,v_new_boundary,p_registration_closes_at) THEN
     RETURN p_id;
   END IF;
   v_started := v_old.registration_started_at;
   IF v_started IS NOT NULL AND
      (p_event_date IS DISTINCT FROM (SELECT event_date FROM public.aac_events WHERE id=p_id)
       OR p_start_time IS DISTINCT FROM (SELECT start_time FROM public.aac_events WHERE id=p_id)
       OR p_end_time IS DISTINCT FROM (SELECT end_time FROM public.aac_events WHERE id=p_id)
       OR p_registration_closes_at IS DISTINCT FROM (SELECT registration_closes_at FROM public.aac_events WHERE id=p_id)) THEN
     IF NOT p_impact_reviewed THEN RAISE EXCEPTION 'Impact review required'; END IF;
     IF (p_event_date IS DISTINCT FROM (SELECT event_date FROM public.aac_events WHERE id=p_id)
       OR p_start_time IS DISTINCT FROM (SELECT start_time FROM public.aac_events WHERE id=p_id)
       OR p_end_time IS DISTINCT FROM (SELECT end_time FROM public.aac_events WHERE id=p_id)
       OR p_venue IS DISTINCT FROM (SELECT venue FROM public.aac_events WHERE id=p_id))
       AND NOT p_confirm_impact THEN RAISE EXCEPTION 'Impact confirmation required'; END IF;
     IF NULLIF(btrim(p_change_reason),'') IS NULL THEN RAISE EXCEPTION 'Change reason required'; END IF;
   END IF;
   IF v_old.description IS DISTINCT FROM v_new_description THEN
     INSERT INTO public.event_change_history(
       event_id,change_operation_id,field_name,old_value,new_value,reason,changed_by
     ) VALUES (
       p_id,gen_random_uuid(),'description',to_jsonb(v_old.description),
       to_jsonb(v_new_description),coalesce(nullif(btrim(p_change_reason),''),'Fixture default event change'),auth.uid()
     );
   END IF;
   INSERT INTO public.shaac_fixture_upsert_calls(event_id,change_reason)
   VALUES(p_id,p_change_reason);
   UPDATE public.aac_events SET description=v_new_description,event_date=p_event_date,
     start_time=p_start_time,end_time=p_end_time,venue=v_new_venue,suitable_for=p_suitable_for,
     note=v_new_note,max_capacity=p_max_capacity,in_boundary_only=v_new_boundary,
     registration_closes_at=p_registration_closes_at WHERE id=p_id;
   v_id:=p_id;
 END IF;
 RETURN v_id;
END $$;

-- Behaviour-compatible test doubles for the inspected deployed RPC signatures.
CREATE FUNCTION public.register_for_event(
 p_event_id uuid,p_nric text,p_fullname text,p_dateofbirth date,
 p_gender text DEFAULT NULL,p_contactnumber text DEFAULT NULL,p_postalcode text DEFAULT NULL,
 p_dietaryrequirement text DEFAULT 'Regular',p_comments text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_catalog AS $$
DECLARE v_cap int; v_reg int; v_wait int; v_status text; v_id uuid;
BEGIN
 IF NOT public.is_staff_or_admin() THEN RAISE EXCEPTION 'Access denied'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('event_registration:'||p_event_id::text,0));
 SELECT max_capacity INTO v_cap FROM public.aac_events WHERE id=p_event_id AND NOT is_deleted;
 IF NOT FOUND THEN RAISE EXCEPTION 'EVENT_NOT_FOUND'; END IF;
 IF EXISTS(SELECT 1 FROM public.event_registrations WHERE event_id=p_event_id AND nric=upper(p_nric) AND status<>'Cancelled') THEN
   RAISE EXCEPTION 'DUPLICATE_REGISTRATION';
 END IF;
 SELECT count(*) FILTER(WHERE status='Registered'),count(*) FILTER(WHERE status='Waitlisted')
 INTO v_reg,v_wait FROM public.event_registrations WHERE event_id=p_event_id;
 v_status:=CASE WHEN v_cap<999 AND (v_reg>=v_cap OR v_wait>0) THEN 'Waitlisted' ELSE 'Registered' END;
 INSERT INTO public.event_registrations(event_id,nric,fullname,dateofbirth,dietaryrequirement,status,registered_by)
 VALUES(p_event_id,upper(p_nric),p_fullname,p_dateofbirth,coalesce(p_dietaryrequirement,'Regular'),v_status,auth.uid())
 RETURNING id INTO v_id;
 UPDATE public.aac_events SET registration_started_at=coalesce(registration_started_at,clock_timestamp()) WHERE id=p_event_id;
 RETURN jsonb_build_object('id',v_id,'status',v_status);
END $$;

-- Baseline test double mirrors the supplied deployed cancellation logic;
-- Stage 2B-2 replaces it with the same body plus the private marker INSERT.
CREATE FUNCTION public.cancel_event_registration(p_reg_id uuid, p_reason text)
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
    SELECT er.event_id INTO v_event_id
    FROM public.event_registrations er WHERE er.id = p_reg_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('event_registration:' || v_event_id::text, 0));
    SELECT * INTO v_registration
    FROM public.event_registrations er WHERE er.id = p_reg_id FOR UPDATE;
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
    UPDATE public.event_registrations er
    SET status = 'Cancelled', cancellation_reason = btrim(p_reason), cancelled_by = auth.uid()
    WHERE er.id = p_reg_id AND er.event_id = v_event_id
      AND er.status IN ('Registered', 'Waitlisted');
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Registration is no longer eligible for cancellation.';
    END IF;
END;
$function$;

-- Baseline test double mirrors the supplied deployed promotion logic.
CREATE FUNCTION public.promote_waitlisted_member(p_reg_id uuid)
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
    SELECT er.event_id INTO v_event_id
    FROM public.event_registrations er WHERE er.id = p_reg_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.'; END IF;
    PERFORM pg_advisory_xact_lock(
        hashtextextended('event_registration:' || v_event_id::text, 0));
    SELECT * INTO v_reg
    FROM public.event_registrations er
    WHERE er.id = p_reg_id AND er.event_id = v_event_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found or event changed.'; END IF;
    IF v_reg.status <> 'Waitlisted' THEN
        RAISE EXCEPTION 'Only waitlisted registrations can be promoted.';
    END IF;
    SELECT e.max_capacity INTO v_capacity
    FROM public.aac_events e
    WHERE e.id = v_event_id AND e.is_deleted = false FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.'; END IF;
    SELECT er.id INTO v_first_id
    FROM public.event_registrations er
    WHERE er.event_id = v_event_id AND er.status = 'Waitlisted'
    ORDER BY er.created_at ASC NULLS LAST, er.id ASC LIMIT 1;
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
    UPDATE public.event_registrations er
    SET status = 'Registered', promoted_at = now(), promoted_by = auth.uid()
    WHERE er.id = p_reg_id AND er.event_id = v_event_id AND er.status = 'Waitlisted';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Registration is no longer waitlisted.';
    END IF;
    RETURN jsonb_build_object('status', 'Registered', 'over_capacity', false);
END;
$function$;

CREATE FUNCTION public.update_event_registration(
 p_reg_id uuid,p_fullname text,p_dateofbirth date,p_gender text,p_contactnumber text,
 p_postalcode text,p_dietaryrequirement text,p_comments text
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_catalog AS $$
BEGIN
 IF NOT public.is_staff_or_admin() THEN RAISE EXCEPTION 'Access denied'; END IF;
 UPDATE public.event_registrations SET fullname=p_fullname,dateofbirth=p_dateofbirth,
   gender=p_gender,contactnumber=p_contactnumber,postalcode=p_postalcode,
   dietaryrequirement=p_dietaryrequirement,comments=p_comments
 WHERE id=p_reg_id AND status<>'Cancelled';
 IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found or already cancelled'; END IF;
END $$;

CREATE TABLE public.shaac_fixture_baseline AS
SELECT pg_get_functiondef('public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)'::regprocedure) AS definition;


-- Local fixture permissions deliberately simulate direct UPDATE capability for
-- authenticated administrators and service_role (which bypasses RLS in production).
GRANT SELECT, UPDATE ON TABLE public.aac_events TO authenticated, service_role;
GRANT SELECT ON TABLE public.event_change_history, public.shaac_fixture_upsert_calls TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.upsert_event(
  uuid,text,date,time without time zone,time without time zone,text,text[],text,
  integer,boolean,timestamp with time zone,boolean,boolean,text
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.upsert_event(
  uuid,text,date,time without time zone,time without time zone,text,text[],text,
  integer,boolean,timestamp with time zone,boolean,boolean,text
) TO authenticated;

GRANT SELECT, UPDATE ON TABLE public.event_registrations TO authenticated, service_role;

-- Baseline test doubles for the three legacy read RPCs used by Stage 2D-A.
-- These mirror the deployed event_registration.sql signatures and result shapes.
CREATE FUNCTION public.get_active_events(include_past boolean DEFAULT false)
RETURNS TABLE (
    id uuid, description text, event_date date, start_time time, end_time time,
    venue text, suitable_for text[], note text, max_capacity integer,
    registered_count bigint, waitlisted_count bigint,
    in_boundary_only boolean, registration_closes_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $legacy$
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    RETURN QUERY
    SELECT e.id,e.description,e.event_date,e.start_time,e.end_time,e.venue,
           e.suitable_for,e.note,e.max_capacity,
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Registered'),
           (SELECT count(*) FROM public.event_registrations er
            WHERE er.event_id=e.id AND er.status='Waitlisted'),
           e.in_boundary_only,e.registration_closes_at
    FROM public.aac_events e
    WHERE e.is_deleted=false
      AND (include_past OR e.event_date >= (now() AT TIME ZONE 'Asia/Singapore')::date)
    ORDER BY e.event_date,e.start_time;
END;
$legacy$;

CREATE FUNCTION public.get_event_registrations(p_event_id uuid)
RETURNS TABLE (
    id uuid, nric text, fullname text, dateofbirth date, gender text,
    contactnumber text, postalcode text, dietaryrequirement text, comments text,
    status text, cancellation_reason text, outside_boundary boolean, membershipstatus text,
    householdid text, created_at timestamptz, promoted_at timestamptz, waitlist_position bigint
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $legacy$
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    RETURN QUERY
    SELECT er.id,er.nric,er.fullname,er.dateofbirth,er.gender,er.contactnumber,
           er.postalcode,er.dietaryrequirement,er.comments,er.status,
           er.cancellation_reason,er.outside_boundary,er.membershipstatus,
           er.householdid,er.created_at,er.promoted_at,
           CASE WHEN er.status='Waitlisted'
                THEN row_number() OVER (PARTITION BY er.status ORDER BY er.created_at) END
    FROM public.event_registrations er
    WHERE er.event_id=p_event_id
    ORDER BY CASE er.status WHEN 'Registered' THEN 1 WHEN 'Waitlisted' THEN 2 ELSE 3 END,
             er.created_at;
END;
$legacy$;

CREATE FUNCTION public.export_event_registrations(p_event_id uuid)
RETURNS TABLE (
    event_description text, event_date date, registration_closes_sgt text,
    nric text, fullname text, age_on_event_date integer,
    gender text, contactnumber text, postalcode text, dietaryrequirement text, comments text,
    status text, cancellation_reason text, outside_boundary boolean, membership_status text,
    household_id text, registered_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_catalog
AS $legacy$
BEGIN
    IF NOT public.is_staff_or_admin() THEN
        RAISE EXCEPTION 'Access denied: staff or admin role required';
    END IF;
    RETURN QUERY
    SELECT e.description,e.event_date,
           to_char(e.registration_closes_at AT TIME ZONE 'Asia/Singapore','DD Mon YYYY HH24:MI'),
           er.nric,er.fullname,
           date_part('year',age(e.event_date::timestamp,er.dateofbirth::timestamp))::integer,
           er.gender,er.contactnumber,er.postalcode,er.dietaryrequirement,er.comments,
           er.status,er.cancellation_reason,er.outside_boundary,er.membershipstatus,
           er.householdid,er.created_at
    FROM public.event_registrations er
    JOIN public.aac_events e ON e.id=er.event_id
    WHERE er.event_id=p_event_id
    ORDER BY CASE er.status WHEN 'Registered' THEN 1 WHEN 'Waitlisted' THEN 2 ELSE 3 END,
             er.created_at;
END;
$legacy$;

REVOKE EXECUTE ON FUNCTION public.get_active_events(boolean),
    public.get_event_registrations(uuid),
    public.export_event_registrations(uuid)
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_active_events(boolean),
    public.get_event_registrations(uuid),
    public.export_event_registrations(uuid)
TO authenticated;

