-- SHAAC-Test-only cleanup. No CASCADE. Run as postgres over verified direct TLS.
-- Every object is owner-checked before any destructive statement. DROP ... RESTRICT
-- semantics are retained: an unexpected dependency aborts the transaction.
BEGIN;

DO $preflight$
DECLARE
  n name;
  r record;
BEGIN
  IF current_database()<>'postgres' OR current_user<>'postgres'
     OR current_setting('server_version_num')::int NOT BETWEEN 170000 AND 179999 THEN
    RAISE EXCEPTION 'Cleanup refused: wrong database, role or PostgreSQL version.';
  END IF;

  -- Exact fixture/migration relations. Missing objects are expected after partial failure.
  FOR n IN SELECT unnest(ARRAY[
    'aac_events','event_registrations','shaac_fixture_baseline','event_lifecycle_history'
  ]::name[]) LOOP
    IF to_regclass(format('public.%I',n)) IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM pg_class c JOIN pg_namespace s ON s.oid=c.relnamespace
      WHERE s.nspname='public' AND c.relname=n AND c.relkind IN ('r','p')
        AND pg_get_userbyid(c.relowner)=current_user
    ) THEN RAISE EXCEPTION 'Cleanup refused: public.% is not owned by current role.',n; END IF;
  END LOOP;

  IF to_regnamespace('shaac_private') IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM pg_namespace WHERE nspname='shaac_private'
      AND pg_get_userbyid(nspowner)=current_user
  ) THEN RAISE EXCEPTION 'Cleanup refused: shaac_private has an unexpected owner.'; END IF;
  FOR n IN SELECT unnest(ARRAY['event_lifecycle_context','registration_status_marker']::name[]) LOOP
    IF to_regclass(format('shaac_private.%I',n)) IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM pg_class c JOIN pg_namespace s ON s.oid=c.relnamespace
      WHERE s.nspname='shaac_private' AND c.relname=n
        AND pg_get_userbyid(c.relowner)=current_user
    ) THEN RAISE EXCEPTION 'Cleanup refused: shaac_private.% has an unexpected owner.',n; END IF;
  END LOOP;

  FOR r IN SELECT * FROM (VALUES
    ('public','is_admin',''),
    ('public','is_staff_or_admin',''),
    ('public','events_set_updated_at',''),
    ('public','sync_aac_event_instants',''),
    ('public','audit_aac_event_lifecycle',''),
    ('public','guard_aac_event_lifecycle_transition',''),
    ('public','prevent_event_lifecycle_history_mutation',''),
    ('public','get_event_lifecycle_history',''),
    ('public','guard_aac_event_soft_delete',''),
    ('public','guard_event_registration_lifecycle',''),
    ('public','_set_event_lifecycle',''),
    ('public','publish_event',''),
    ('public','close_event',''),
    ('public','reopen_event',''),
    ('public','cancel_event',''),
    ('public','process_event_lifecycle',''),
    ('public','guard_event_registration_status_update',''),
    ('public','upsert_event',''),
    ('public','register_for_event',''),
    ('public','cancel_event_registration',''),
    ('public','promote_waitlisted_member',''),
    ('public','update_event_registration','')
  ) AS x(s,n,unused) LOOP
    IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace s ON s.oid=p.pronamespace
      WHERE s.nspname=r.s AND p.proname=r.n AND pg_get_userbyid(p.proowner)<>current_user) THEN
      RAISE EXCEPTION 'Cleanup refused: function %.% has an unexpected owner.',r.s,r.n;
    END IF;
  END LOOP;

  -- Test-role provenance is mandatory whenever any harness role remains.
  -- Compare OIDs and every recorded role attribute before any DROP ROLE.
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN
      ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised')) THEN
    IF to_regclass('public.shaac_fixture_baseline') IS NULL
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='shaac_fixture_baseline'
           AND column_name='shaac_test_roles')
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='shaac_fixture_baseline'
           AND column_name='shaac_test_role_memberships')
       OR (SELECT count(*) FROM public.shaac_fixture_baseline)<>1
       OR (SELECT shaac_test_roles IS NULL OR shaac_test_role_memberships IS NULL
           FROM public.shaac_fixture_baseline) THEN
      RAISE EXCEPTION 'Cleanup refused: test-role identity/attribute/membership provenance is missing or incomplete.';
    END IF;
    IF (SELECT shaac_test_roles FROM public.shaac_fixture_baseline) IS DISTINCT FROM (
      SELECT jsonb_agg(jsonb_build_object(
        'oid',r.oid,'rolname',r.rolname,'rolsuper',r.rolsuper,
        'rolinherit',r.rolinherit,'rolcreaterole',r.rolcreaterole,
        'rolcreatedb',r.rolcreatedb,'rolcanlogin',r.rolcanlogin,
        'rolreplication',r.rolreplication,'rolbypassrls',r.rolbypassrls,
        'rolconnlimit',r.rolconnlimit,'rolvaliduntil',r.rolvaliduntil,
        'rolconfig',r.rolconfig
      ) ORDER BY r.rolname)
      FROM pg_roles r
      WHERE r.rolname IN ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised')
    ) THEN
      RAISE EXCEPTION 'Cleanup refused: one or more harness role OIDs/attributes differ from recorded provenance.';
    END IF;
    IF (SELECT shaac_test_role_memberships FROM public.shaac_fixture_baseline) IS DISTINCT FROM (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'roleid',am.roleid,'role_name',gr.rolname,
        'member',am.member,'member_name',mr.rolname,
        'grantor',am.grantor,'grantor_name',xr.rolname,
        'admin_option',am.admin_option,'inherit_option',am.inherit_option,
        'set_option',am.set_option
      ) ORDER BY am.roleid,am.member,am.grantor), '[]'::jsonb)
      FROM pg_auth_members am
      JOIN pg_roles gr ON gr.oid=am.roleid
      JOIN pg_roles mr ON mr.oid=am.member
      JOIN pg_roles xr ON xr.oid=am.grantor
      WHERE am.roleid IN (SELECT oid FROM pg_roles WHERE rolname IN
        ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'))
         OR am.member IN (SELECT oid FROM pg_roles WHERE rolname IN
        ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'))
         OR am.grantor IN (SELECT oid FROM pg_roles WHERE rolname IN
        ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'))
    ) THEN
      RAISE EXCEPTION 'Cleanup refused: harness role memberships/grantors differ from recorded provenance.';
    END IF;
  END IF;

  -- Never unschedule a job unless it exactly matches the one the runner required
  -- to be absent before migration execution.
  IF (SELECT count(*) FROM cron.job WHERE jobname='shaac-event-lifecycle-5min') > 1 THEN
    RAISE EXCEPTION 'Cleanup refused: duplicate lifecycle Cron job names.';
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname='shaac-event-lifecycle-5min'
    AND (schedule IS DISTINCT FROM '*/5 * * * *'
      OR btrim(command) IS DISTINCT FROM 'select public.process_event_lifecycle();'
      OR active IS DISTINCT FROM true OR username IS DISTINCT FROM current_user)) THEN
    RAISE EXCEPTION 'Cleanup refused: lifecycle Cron job does not match expected harness-created identity.';
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname='shaac-event-lifecycle-5min') AND (
    to_regclass('public.shaac_fixture_baseline') IS NULL
    OR NOT EXISTS (SELECT 1 FROM information_schema.columns
      WHERE table_schema='public' AND table_name='shaac_fixture_baseline'
        AND column_name='shaac_cron_jobid')
    OR NOT EXISTS (SELECT 1 FROM public.shaac_fixture_baseline b
      JOIN cron.job j ON j.jobid=b.shaac_cron_jobid
      WHERE j.jobname='shaac-event-lifecycle-5min')
  ) THEN
    RAISE EXCEPTION 'Cleanup refused: exact Cron job ID provenance is missing; no job will be unscheduled.';
  END IF;
END
$preflight$;

-- Cron is removed first, after exact identity validation above.
DO $cron$
DECLARE v_id bigint;
BEGIN
  IF to_regclass('public.shaac_fixture_baseline') IS NOT NULL THEN
    SELECT j.jobid INTO v_id FROM cron.job j
    JOIN public.shaac_fixture_baseline b ON b.shaac_cron_jobid=j.jobid
    WHERE j.jobname='shaac-event-lifecycle-5min';
  END IF;
  IF v_id IS NOT NULL THEN
    IF NOT cron.unschedule(v_id) THEN RAISE EXCEPTION 'Could not unschedule verified SHAAC lifecycle job %.',v_id; END IF;
    IF EXISTS (SELECT 1 FROM cron.job WHERE jobid=v_id) THEN
      RAISE EXCEPTION 'Verified SHAAC lifecycle job % remains after unschedule.',v_id;
    END IF;
  END IF;
END
$cron$;

-- Dependency order: triggers first; wrapper/trigger functions next; audit/marker
-- tables before the fixture parent tables; private schema last. No CASCADE.
DO $triggers$
BEGIN
  IF to_regclass('public.event_registrations') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_guard_event_registration_status_update ON public.event_registrations;
    DROP TRIGGER IF EXISTS trg_guard_event_registration_lifecycle ON public.event_registrations;
    DROP TRIGGER IF EXISTS trg_event_reg_updated_at ON public.event_registrations;
  END IF;
  IF to_regclass('public.aac_events') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_00_sync_aac_event_instants ON public.aac_events;
    DROP TRIGGER IF EXISTS trg_guard_aac_event_lifecycle_transition ON public.aac_events;
    DROP TRIGGER IF EXISTS trg_audit_aac_event_lifecycle_insert ON public.aac_events;
    DROP TRIGGER IF EXISTS trg_audit_aac_event_lifecycle_update ON public.aac_events;
    DROP TRIGGER IF EXISTS trg_guard_aac_event_soft_delete ON public.aac_events;
    DROP TRIGGER IF EXISTS trg_events_updated_at ON public.aac_events;
  END IF;
  IF to_regclass('public.event_lifecycle_history') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_event_lifecycle_history_no_update_delete ON public.event_lifecycle_history;
    DROP TRIGGER IF EXISTS trg_event_lifecycle_history_no_truncate ON public.event_lifecycle_history;
  END IF;
END
$triggers$;

-- Explicit signatures avoid broad name-based drops. RESTRICT is PostgreSQL's default.
DROP FUNCTION IF EXISTS public.cancel_event_registration(uuid,text);
DROP FUNCTION IF EXISTS public.promote_waitlisted_member(uuid);
DROP FUNCTION IF EXISTS public.guard_event_registration_status_update();
DROP FUNCTION IF EXISTS public.process_event_lifecycle();
DROP FUNCTION IF EXISTS public.publish_event(uuid);
DROP FUNCTION IF EXISTS public.close_event(uuid);
DROP FUNCTION IF EXISTS public.reopen_event(uuid);
DROP FUNCTION IF EXISTS public.cancel_event(uuid,text);
DROP FUNCTION IF EXISTS public.get_event_lifecycle_history(uuid,text,integer,integer);
DROP FUNCTION IF EXISTS public._set_event_lifecycle(uuid,text,text);
DROP FUNCTION IF EXISTS public.guard_event_registration_lifecycle();
DROP FUNCTION IF EXISTS public.guard_aac_event_soft_delete();
DROP FUNCTION IF EXISTS public.prevent_event_lifecycle_history_mutation();
DROP FUNCTION IF EXISTS public.audit_aac_event_lifecycle();
DROP FUNCTION IF EXISTS public.guard_aac_event_lifecycle_transition();
DROP FUNCTION IF EXISTS public.sync_aac_event_instants();
DROP FUNCTION IF EXISTS public.update_event_registration(uuid,text,date,text,text,text,text,text);
DROP FUNCTION IF EXISTS public.register_for_event(uuid,text,text,date,text,text,text,text,text);
DROP FUNCTION IF EXISTS public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text);
DROP FUNCTION IF EXISTS public.events_set_updated_at();
DROP FUNCTION IF EXISTS public.is_admin();
DROP FUNCTION IF EXISTS public.is_staff_or_admin();

DROP TABLE IF EXISTS public.event_lifecycle_history;
DROP TABLE IF EXISTS shaac_private.registration_status_marker;
DROP TABLE IF EXISTS shaac_private.event_lifecycle_context;
DROP TABLE IF EXISTS public.shaac_fixture_baseline;
DROP TABLE IF EXISTS public.event_registrations;
DROP TABLE IF EXISTS public.aac_events;

-- RESTRICT: any unexpected object in the private schema causes a safe failure.
DO $schema$
BEGIN
  IF to_regnamespace('shaac_private') IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='shaac_private') OR EXISTS (
      SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='shaac_private'
    ) THEN
      RAISE EXCEPTION 'Cleanup stopped: shaac_private contains unexpected remaining objects.';
    END IF;
    DROP SCHEMA shaac_private;
  END IF;
END
$schema$;

-- Only roles created by this fixture are considered. DROP ROLE fails safely if
-- another object/grant/membership unexpectedly depends on one.
DROP ROLE IF EXISTS shaac_test_unauthorised;
DROP ROLE IF EXISTS shaac_test_staff;
DROP ROLE IF EXISTS shaac_test_admin;

COMMIT;
