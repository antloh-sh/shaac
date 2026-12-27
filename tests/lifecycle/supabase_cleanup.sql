-- SHAAC-Test-only cleanup. No CASCADE. Run with default psql transaction mode
-- (never psql -1 / --single-transaction): Phase 1 MUST commit separately before
-- the worker gate and Phase 2 destructive transaction.
\set ON_ERROR_STOP on

-- ============================================================================
-- PHASE 1: validate provenance, verify Cron run logging, and commit unschedule.
-- ============================================================================
BEGIN;

DO $preflight$
DECLARE
  n name;
  r record;
  v_jobid bigint;
BEGIN
  IF current_database()<>'postgres' OR current_user<>'postgres'
     OR current_setting('server_version_num')::int NOT BETWEEN 170000 AND 179999 THEN
    RAISE EXCEPTION 'Cleanup refused: wrong database, role or PostgreSQL version.';
  END IF;
  IF current_setting('cron.log_run',true) IS DISTINCT FROM 'on'
     OR to_regclass('cron.job') IS NULL
     OR to_regclass('cron.job_run_details') IS NULL THEN
    RAISE EXCEPTION 'Cleanup refused: Cron run logging or run-details catalog is unavailable; worker state cannot be established.';
  END IF;

  FOR n IN SELECT unnest(ARRAY[
    'aac_events','event_registrations','shaac_fixture_baseline','shaac_fixture_cron_baseline',
    'event_lifecycle_history'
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
    ('public','is_admin'),('public','is_staff_or_admin'),
    ('public','events_set_updated_at'),('public','sync_aac_event_instants'),
    ('public','audit_aac_event_lifecycle'),('public','guard_aac_event_lifecycle_transition'),
    ('public','prevent_event_lifecycle_history_mutation'),('public','get_event_lifecycle_history'),
    ('public','guard_aac_event_soft_delete'),('public','guard_event_registration_lifecycle'),
    ('public','_set_event_lifecycle'),('public','publish_event'),('public','close_event'),
    ('public','reopen_event'),('public','cancel_event'),('public','process_event_lifecycle'),
    ('public','guard_event_registration_status_update'),('public','upsert_event'),
    ('public','register_for_event'),('public','cancel_event_registration'),
    ('public','promote_waitlisted_member'),('public','update_event_registration')
  ) AS x(s,n) LOOP
    IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace s ON s.oid=p.pronamespace
      WHERE s.nspname=r.s AND p.proname=r.n AND pg_get_userbyid(p.proowner)<>current_user) THEN
      RAISE EXCEPTION 'Cleanup refused: function %.% has an unexpected owner.',r.s,r.n;
    END IF;
  END LOOP;

  -- Test-role provenance is mandatory whenever any harness role remains.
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
        'oid',role_row.oid,'rolname',role_row.rolname,'rolsuper',role_row.rolsuper,
        'rolinherit',role_row.rolinherit,'rolcreaterole',role_row.rolcreaterole,
        'rolcreatedb',role_row.rolcreatedb,'rolcanlogin',role_row.rolcanlogin,
        'rolreplication',role_row.rolreplication,'rolbypassrls',role_row.rolbypassrls,
        'rolconnlimit',role_row.rolconnlimit,'rolvaliduntil',role_row.rolvaliduntil,
        'rolconfig',role_row.rolconfig
      ) ORDER BY role_row.rolname)
      FROM pg_roles AS role_row
      WHERE role_row.rolname IN ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised')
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

  -- Resolve provenance dynamically so cleanup also works after a partial run
  -- that stopped before shaac_cron_jobid was added.
  IF to_regclass('public.shaac_fixture_baseline') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='shaac_fixture_baseline'
         AND column_name='shaac_cron_jobid') THEN
    EXECUTE 'SELECT shaac_cron_jobid FROM public.shaac_fixture_baseline LIMIT 1' INTO v_jobid;
  END IF;

  IF (SELECT count(*) FROM cron.job WHERE jobname='shaac-event-lifecycle-5min') > 1 THEN
    RAISE EXCEPTION 'Cleanup refused: duplicate lifecycle Cron job names.';
  END IF;
  IF v_jobid IS NOT NULL AND EXISTS (
    SELECT 1 FROM cron.job WHERE jobid=v_jobid AND jobname<>'shaac-event-lifecycle-5min'
  ) THEN
    RAISE EXCEPTION 'Cleanup refused: recorded Cron job ID now belongs to a different job name.';
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname='shaac-event-lifecycle-5min'
    AND (jobid IS DISTINCT FROM v_jobid OR schedule IS DISTINCT FROM '*/5 * * * *'
      OR btrim(command) IS DISTINCT FROM 'select public.process_event_lifecycle();'
      OR active IS DISTINCT FROM true OR username IS DISTINCT FROM current_user
      OR database IS DISTINCT FROM current_database())) THEN
    RAISE EXCEPTION 'Cleanup refused: lifecycle Cron job does not match exact recorded job ID and configuration.';
  END IF;
END
$preflight$;

DO $cron$
DECLARE v_jobid bigint;
BEGIN
  IF to_regclass('public.shaac_fixture_baseline') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='shaac_fixture_baseline'
         AND column_name='shaac_cron_jobid') THEN
    EXECUTE 'SELECT shaac_cron_jobid FROM public.shaac_fixture_baseline LIMIT 1' INTO v_jobid;
  END IF;
  IF v_jobid IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM cron.job WHERE jobid=v_jobid) THEN
      IF NOT cron.unschedule(v_jobid) THEN
        RAISE EXCEPTION 'Could not unschedule verified SHAAC lifecycle job %.',v_jobid;
      END IF;
      IF EXISTS (SELECT 1 FROM cron.job WHERE jobid=v_jobid OR jobname='shaac-event-lifecycle-5min') THEN
        RAISE EXCEPTION 'Verified SHAAC lifecycle job % remains after unschedule.',v_jobid;
      END IF;
    END IF;
  END IF;
END
$cron$;

COMMIT; -- Mandatory separate commit of cron.unschedule.

-- ============================================================================
-- WORKER GATE: outside Phase 1 and before Phase 2 BEGIN. Fail closed on unknown
-- logging/worker state. Active run-detail states include starting, connecting,
-- running and sending; any matching live pg_cron backend also blocks cleanup.
-- ============================================================================
DO $worker_gate$
DECLARE v_jobid bigint;
BEGIN
  IF current_setting('cron.log_run',true) IS DISTINCT FROM 'on'
     OR to_regclass('cron.job_run_details') IS NULL THEN
    RAISE EXCEPTION 'Worker gate refused: cron.log_run or cron.job_run_details unavailable.';
  END IF;
  IF to_regclass('public.shaac_fixture_baseline') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='shaac_fixture_baseline'
         AND column_name='shaac_cron_jobid') THEN
    EXECUTE 'SELECT shaac_cron_jobid FROM public.shaac_fixture_baseline LIMIT 1' INTO v_jobid;
  END IF;
  IF v_jobid IS NOT NULL AND EXISTS (
    SELECT 1 FROM cron.job_run_details
    WHERE jobid=v_jobid AND (status IS NULL OR status NOT IN ('succeeded','failed'))
  ) THEN
    RAISE EXCEPTION 'Worker gate refused: lifecycle job % still has an active/unknown run in cron.job_run_details (starting/connecting/running/sending). Investigate before cleanup; no rows were deleted here.',v_jobid;
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_stat_activity
    WHERE pid<>pg_backend_pid()
      AND (backend_type='pg_cron worker' OR application_name='shaac-event-lifecycle-5min')
      AND (application_name='shaac-event-lifecycle-5min'
           OR query ILIKE '%process_event_lifecycle()%')
  ) THEN
    RAISE EXCEPTION 'Worker gate refused: a live pg_cron worker backend for the lifecycle job is still present in pg_stat_activity (state unknown or non-terminal). Re-run after it exits.';
  END IF;
END
$worker_gate$;

-- ============================================================================
-- PHASE 2: separate destructive transaction. Re-check quiescence inside it too.
-- ============================================================================
BEGIN;

DO $pre_destructive_recheck$
DECLARE v_jobid bigint;
BEGIN
  IF to_regclass('public.shaac_fixture_baseline') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='shaac_fixture_baseline'
         AND column_name='shaac_cron_jobid') THEN
    EXECUTE 'SELECT shaac_cron_jobid FROM public.shaac_fixture_baseline LIMIT 1' INTO v_jobid;
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname='shaac-event-lifecycle-5min'
             OR (v_jobid IS NOT NULL AND jobid=v_jobid)) THEN
    RAISE EXCEPTION 'Phase 2 refused: lifecycle Cron job reappeared after Phase 1 commit.';
  END IF;
  IF v_jobid IS NOT NULL AND EXISTS (
    SELECT 1 FROM cron.job_run_details
    WHERE jobid=v_jobid AND (status IS NULL OR status NOT IN ('succeeded','failed'))
  ) OR EXISTS (
    SELECT 1 FROM pg_stat_activity
    WHERE pid<>pg_backend_pid()
      AND (backend_type='pg_cron worker' OR application_name='shaac-event-lifecycle-5min')
      AND (application_name='shaac-event-lifecycle-5min'
           OR query ILIKE '%process_event_lifecycle()%')
  ) THEN
    RAISE EXCEPTION 'Phase 2 refused: lifecycle worker activity appeared before destructive cleanup.';
  END IF;
END
$pre_destructive_recheck$;

-- Dependency order: triggers first; wrapper/trigger functions next; audit/marker
-- tables before fixture parent tables; private schema last. RESTRICT (no CASCADE).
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

-- Policies depend on public.is_admin(); remove only the two harness policies
-- (conditionally, inside Phase 2) before dropping that function. RESTRICT on
-- functions still protects against any unexpected remaining policy dependency.
DO $policies$
BEGIN
  IF to_regclass('public.event_registrations') IS NOT NULL THEN
    DROP POLICY IF EXISTS "Admins have full access" ON public.event_registrations;
  END IF;
  IF to_regclass('public.aac_events') IS NOT NULL THEN
    DROP POLICY IF EXISTS "Admins have full access" ON public.aac_events;
  END IF;
END
$policies$;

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
DROP TABLE IF EXISTS public.shaac_fixture_cron_baseline;
DROP TABLE IF EXISTS public.shaac_fixture_baseline;
DROP TABLE IF EXISTS public.event_registrations;
DROP TABLE IF EXISTS public.aac_events;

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

DROP ROLE IF EXISTS shaac_test_unauthorised;
DROP ROLE IF EXISTS shaac_test_staff;
DROP ROLE IF EXISTS shaac_test_admin;

COMMIT;

-- Read-only migration-history advisory. Never DELETE from schema_migrations,
-- never alter any other version (including the pg_cron setup migration record),
-- and never run db push. Exact version/name verification gates CLI advice.
DO $history_advisory$
DECLARE
  r record;
BEGIN
  IF to_regclass('supabase_migrations.schema_migrations') IS NULL THEN
    RAISE NOTICE 'Migration history: supabase_migrations.schema_migrations is absent; no history repair is indicated.';
    RETURN;
  END IF;

  -- Inspect by BOTH name and version so a renamed/re-versioned row is surfaced,
  -- not missed. Exact SHAAC-Test pairs supplied by the reviewer are the only
  -- repair candidates. Version 20261227120936 is pg_cron setup and is never a
  -- repair candidate or modified here.
  IF EXISTS (
    SELECT 1 FROM supabase_migrations.schema_migrations
    WHERE (name IN ('event_lifecycle_foundation','registration_status_update_guard')
           OR version IN ('20261227121517','20261227121532'))
      AND (version,name) NOT IN (
        ('20261227121517','event_lifecycle_foundation'),
        ('20261227121532','registration_status_update_guard')
      )
  ) THEN
    RAISE WARNING 'Migration history: lifecycle name/version mismatch found. Do NOT run CLI repair until investigated manually.';
  ELSE
    FOR r IN
      SELECT version,name FROM supabase_migrations.schema_migrations
      WHERE (version='20261227121517' AND name='event_lifecycle_foundation')
         OR (version='20261227121532' AND name='registration_status_update_guard')
      ORDER BY version
    LOOP
      RAISE NOTICE 'Migration history: verified exact SHAAC-Test pair (%, %). Only after separate approval and confirming SHAAC-Test linkage: supabase migration repair --status reverted % --remote',r.version,r.name,r.version;
    END LOOP;
    IF NOT EXISTS (
      SELECT 1 FROM supabase_migrations.schema_migrations
      WHERE version='20261227121517' AND name='event_lifecycle_foundation'
    ) AND NOT EXISTS (
      SELECT 1 FROM supabase_migrations.schema_migrations
      WHERE version='20261227121532' AND name='registration_status_update_guard'
    ) THEN
      RAISE NOTICE 'Migration history: neither exact SHAAC-Test lifecycle pair was found; no history repair is recommended.';
    END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261227120936') THEN
    RAISE NOTICE 'Migration history: pg_cron setup record version 20261227120936 is present and untouched.';
  ELSE
    RAISE NOTICE 'Migration history: pg_cron setup record version 20261227120936 was not found; no migration-history row was modified by this script.';
  END IF;
END
$history_advisory$;
