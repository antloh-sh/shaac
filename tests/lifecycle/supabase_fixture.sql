-- SHAAC Supabase harness preflight.
-- Run only after supabase_connection.sh has verified the direct TLS connection.
-- The runner then builds a temporary fixture from fixture.sql, removing only the
-- local auth/cron mocks. This file deliberately does not create/replace Auth or Cron.
DO $preflight$
DECLARE
  v_version integer := current_setting('server_version_num')::integer;
BEGIN
  IF current_database() <> 'postgres' OR current_user <> 'postgres' THEN
    RAISE EXCEPTION 'SHAAC harness requires database postgres and role postgres.';
  END IF;
  IF v_version < 170000 OR v_version >= 180000 THEN
    RAISE EXCEPTION 'SHAAC harness expects PostgreSQL 17; found %.', current_setting('server_version');
  END IF;
  IF to_regprocedure('auth.uid()') IS NULL OR to_regprocedure('auth.jwt()') IS NULL THEN
    RAISE EXCEPTION 'Real Supabase Auth functions auth.uid() and auth.jwt() are required.';
  END IF;
  IF to_regclass('cron.job') IS NULL
     OR to_regclass('cron.job_run_details') IS NULL
     OR to_regprocedure('cron.schedule(text,text,text)') IS NULL
     OR to_regprocedure('cron.unschedule(bigint)') IS NULL THEN
    RAISE EXCEPTION 'Real pg_cron objects are required; no mock fallback is permitted.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN
      ('shaac_test_admin','shaac_test_staff','shaac_test_unauthorised')) THEN
    RAISE EXCEPTION 'A SHAAC test role already exists; inspect it before preparing this harness.';
  END IF;
  IF to_regnamespace('shaac_private') IS NOT NULL THEN
    RAISE EXCEPTION 'shaac_private already exists; refusing to reuse an existing schema.';
  END IF;
  IF to_regclass('public.aac_events') IS NOT NULL
     OR to_regclass('public.event_registrations') IS NOT NULL
     OR to_regclass('public.event_lifecycle_history') IS NOT NULL
     OR to_regclass('shaac_private.event_lifecycle_context') IS NOT NULL
     OR to_regclass('shaac_private.registration_status_marker') IS NOT NULL THEN
    RAISE EXCEPTION 'A SHAAC fixture/migration object already exists; refusing to overwrite it.';
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname='shaac-event-lifecycle-5min') THEN
    RAISE EXCEPTION 'The lifecycle Cron job name is already occupied; inspect it before proceeding.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND p.proname = ANY(ARRAY[
      'is_admin','is_staff_or_admin','events_set_updated_at','upsert_event',
      'register_for_event','cancel_event_registration','promote_waitlisted_member',
      'update_event_registration','sync_aac_event_instants','audit_aac_event_lifecycle',
      'guard_aac_event_lifecycle_transition','prevent_event_lifecycle_history_mutation',
      'get_event_lifecycle_history','guard_aac_event_soft_delete',
      'guard_event_registration_lifecycle','_set_event_lifecycle','publish_event',
      'close_event','reopen_event','cancel_event','process_event_lifecycle',
      'guard_event_registration_status_update'
    ])) THEN
    RAISE EXCEPTION 'A SHAAC fixture/migration function name already exists in public; refusing to replace it.';
  END IF;
END
$preflight$;
