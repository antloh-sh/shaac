-- SHAAC-Test fixture security hardening and effective-privilege verification.
-- Safe to run once after the synthetic fixture and again after both migrations.
-- Never grants privileges to make a test pass without checking the result with
-- has_table_privilege()/has_function_privilege() and catalog ACL inspection.
\set ON_ERROR_STOP on

DO $harden$
DECLARE
  t text;
  sig text;
BEGIN
  IF current_database() <> 'postgres' OR current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Fixture hardening requires database postgres and role postgres.';
  END IF;

  -- Synthetic application tables: match the baseline posture (RLS enabled, an
  -- authenticated-admin policy, and no anonymous direct access). RLS is not
  -- FORCEd, just as in the supplied baseline; table owners and BYPASSRLS roles
  -- therefore bypass policies. service_role retains only the SELECT/UPDATE ACL
  -- needed by the direct-update guard assertion; its UPDATE still hits the trigger.
  FOREACH t IN ARRAY ARRAY['aac_events','event_registrations'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon', t);
    EXECUTE format(
      'REVOKE INSERT, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.%I FROM authenticated, service_role',
      t);
    FOREACH sig IN ARRAY ARRAY[
      'shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'
    ] LOOP
      EXECUTE format('REVOKE ALL ON TABLE public.%I FROM %I', t, sig);
    END LOOP;
    -- Recreate our own named policy deterministically; verification below also
    -- rejects any additional policy of any name on the fixture tables.
    EXECUTE format('DROP POLICY IF EXISTS "Admins have full access" ON public.%I', t);
    EXECUTE format(
      'CREATE POLICY "Admins have full access" ON public.%I FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin())',
      t);
  END LOOP;

  -- Fixture ACLs intentionally mirror the deployed baseline's narrow direct ACLs.
  EXECUTE 'REVOKE ALL ON TABLE public.aac_events FROM authenticated, service_role';
  EXECUTE 'GRANT SELECT, UPDATE ON TABLE public.event_registrations TO authenticated, service_role';

  -- Provenance and pre-existing Cron snapshots are private to postgres. Lock
  -- them down before the runner writes any trusted provenance rows.
  FOREACH t IN ARRAY ARRAY['shaac_fixture_baseline','shaac_fixture_cron_baseline'] LOOP
    IF to_regclass(format('public.%I',t)) IS NOT NULL THEN
      EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role', t);
      EXECUTE format('REVOKE ALL ON TABLE public.%I FROM shaac_test_admin, shaac_test_staff, shaac_test_unauthorised', t);
      EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    END IF;
  END LOOP;

  -- Remove PostgreSQL's default PUBLIC EXECUTE and narrow function ACLs to the
  -- explicit application-role contract. Missing migration functions are skipped
  -- during the pre-migration pass and verified once the first migration exists.
  FOREACH sig IN ARRAY ARRAY[
    'public.is_admin()',
    'public.is_staff_or_admin()',
    'public.events_set_updated_at()',
    'public.sync_aac_event_instants()',
    'public.audit_aac_event_lifecycle()',
    'public.guard_aac_event_lifecycle_transition()',
    'public.prevent_event_lifecycle_history_mutation()',
    'public.get_event_lifecycle_history(uuid,text,integer,integer)',
    'public.guard_aac_event_soft_delete()',
    'public.guard_event_registration_lifecycle()',
    'public._set_event_lifecycle(uuid,text,text)',
    'public.publish_event(uuid)',
    'public.close_event(uuid)',
    'public.reopen_event(uuid)',
    'public.cancel_event(uuid,text)',
    'public.process_event_lifecycle()',
    'public.guard_event_registration_status_update()',
    'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)',
    'public.register_for_event(uuid,text,text,date,text,text,text,text,text)',
    'public.cancel_event_registration(uuid,text)',
    'public.promote_waitlisted_member(uuid)',
    'public.update_event_registration(uuid,text,date,text,text,text,text,text)'
  ] LOOP
    IF to_regprocedure(sig) IS NOT NULL THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, service_role', sig);
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM shaac_test_admin, shaac_test_staff, shaac_test_unauthorised', sig);
      IF sig NOT IN (
        'public.is_admin()',
        'public.is_staff_or_admin()',
        'public.get_event_lifecycle_history(uuid,text,integer,integer)',
        'public.publish_event(uuid)',
        'public.close_event(uuid)',
        'public.reopen_event(uuid)',
        'public.cancel_event(uuid,text)',
        'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)',
        'public.register_for_event(uuid,text,text,date,text,text,text,text,text)',
        'public.cancel_event_registration(uuid,text)',
        'public.promote_waitlisted_member(uuid)',
        'public.update_event_registration(uuid,text,date,text,text,text,text,text)'
      ) THEN
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', sig);
      ELSE
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', sig);
      END IF;
    END IF;
  END LOOP;
END
$harden$;

DO $verify$
DECLARE
  t text;
  sig text;
  r text;
  cfg text;
  path_value text;
  pro record;
  allowed boolean;
BEGIN
  -- Verify effective table privileges (which include PUBLIC and inherited ACLs).
  FOREACH t IN ARRAY ARRAY['aac_events','event_registrations'] LOOP
    IF NOT (SELECT relrowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
            WHERE n.nspname='public' AND c.relname=t) THEN
      RAISE EXCEPTION 'RLS is not enabled on public.%', t;
    END IF;
    -- Exactly one policy may exist on each synthetic table, and it must be the
    -- permissive authenticated-admin policy. Deparsed expressions must be a bare
    -- (optionally parenthesised) call to public.is_admin(), with no OR/bypass term.
    IF (SELECT count(*) FROM pg_policy p JOIN pg_class c ON c.oid=p.polrelid
        JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='public' AND c.relname=t) <> 1
       OR NOT EXISTS (
      SELECT 1 FROM pg_policy p JOIN pg_class c ON c.oid=p.polrelid
      JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='public' AND c.relname=t AND p.polname='Admins have full access'
        AND p.polpermissive IS TRUE AND p.polcmd='*'
        AND p.polroles=ARRAY[(SELECT oid FROM pg_roles WHERE rolname='authenticated')]::oid[]
        AND p.polqual IS NOT NULL AND p.polwithcheck IS NOT NULL
        AND pg_get_expr(p.polqual,p.polrelid) ~ '^\(*[[:space:]]*(public\.)?is_admin[[:space:]]*\([[:space:]]*\)[[:space:]]*\)*$'
        AND pg_get_expr(p.polwithcheck,p.polrelid) ~ '^\(*[[:space:]]*(public\.)?is_admin[[:space:]]*\([[:space:]]*\)[[:space:]]*\)*$'
    ) THEN
      RAISE EXCEPTION 'RLS policy set/expression verification failed on public.% (expected sole permissive authenticated policy enforcing public.is_admin())', t;
    END IF;
    FOREACH r IN ARRAY ARRAY['anon','shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'] LOOP
      IF has_table_privilege(r,format('public.%I',t),'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
        RAISE EXCEPTION 'Effective forbidden table privilege on public.% for %',t,r;
      END IF;
    END LOOP;
  END LOOP;

  FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role','shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'] LOOP
    IF has_table_privilege(r,'public.aac_events','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
      RAISE EXCEPTION 'Role % unexpectedly has direct ACL on public.aac_events',r;
    END IF;
  END LOOP;
  IF has_table_privilege('anon','public.event_registrations','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
     OR has_table_privilege('authenticated','public.event_registrations','INSERT,DELETE,TRUNCATE,REFERENCES,TRIGGER')
     OR has_table_privilege('service_role','public.event_registrations','INSERT,DELETE,TRUNCATE,REFERENCES,TRIGGER')
     OR NOT has_table_privilege('authenticated','public.event_registrations','SELECT,UPDATE')
     OR NOT has_table_privilege('service_role','public.event_registrations','SELECT,UPDATE') THEN
    RAISE EXCEPTION 'Effective event_registrations table ACL verification failed.';
  END IF;

  FOREACH t IN ARRAY ARRAY['shaac_fixture_baseline','shaac_fixture_cron_baseline'] LOOP
    IF to_regclass(format('public.%I',t)) IS NOT NULL THEN
      FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role','shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'] LOOP
        IF has_table_privilege(r,format('public.%I',t),'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
          RAISE EXCEPTION 'Provenance table public.% is readable or writable by %',t,r;
        END IF;
      END LOOP;
    END IF;
  END LOOP;

  FOREACH sig IN ARRAY ARRAY[
    'public.is_admin()',
    'public.is_staff_or_admin()',
    'public.events_set_updated_at()',
    'public.sync_aac_event_instants()',
    'public.audit_aac_event_lifecycle()',
    'public.guard_aac_event_lifecycle_transition()',
    'public.prevent_event_lifecycle_history_mutation()',
    'public.get_event_lifecycle_history(uuid,text,integer,integer)',
    'public.guard_aac_event_soft_delete()',
    'public.guard_event_registration_lifecycle()',
    'public._set_event_lifecycle(uuid,text,text)',
    'public.publish_event(uuid)',
    'public.close_event(uuid)',
    'public.reopen_event(uuid)',
    'public.cancel_event(uuid,text)',
    'public.process_event_lifecycle()',
    'public.guard_event_registration_status_update()',
    'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)',
    'public.register_for_event(uuid,text,text,date,text,text,text,text,text)',
    'public.cancel_event_registration(uuid,text)',
    'public.promote_waitlisted_member(uuid)',
    'public.update_event_registration(uuid,text,date,text,text,text,text,text)'
  ] LOOP
    IF to_regprocedure(sig) IS NULL THEN
      IF to_regprocedure('public.process_event_lifecycle()') IS NOT NULL THEN
        RAISE EXCEPTION 'Expected harness function % is missing after migration.',sig;
      END IF;
      CONTINUE;
    END IF;

    allowed := sig IN (
      'public.is_admin()','public.is_staff_or_admin()',
      'public.get_event_lifecycle_history(uuid,text,integer,integer)',
      'public.publish_event(uuid)','public.close_event(uuid)','public.reopen_event(uuid)',
      'public.cancel_event(uuid,text)',
      'public.upsert_event(uuid,text,date,time without time zone,time without time zone,text,text[],text,integer,boolean,timestamp with time zone,boolean,boolean,text)',
      'public.register_for_event(uuid,text,text,date,text,text,text,text,text)',
      'public.cancel_event_registration(uuid,text)','public.promote_waitlisted_member(uuid)',
      'public.update_event_registration(uuid,text,date,text,text,text,text,text)'
    );
    FOREACH r IN ARRAY ARRAY['anon','service_role','shaac_test_admin','shaac_test_staff','shaac_test_unauthorised'] LOOP
      IF has_function_privilege(r,sig,'EXECUTE') THEN
        RAISE EXCEPTION 'Effective forbidden EXECUTE on % for %',sig,r;
      END IF;
    END LOOP;
    IF has_function_privilege('authenticated',sig,'EXECUTE') IS DISTINCT FROM allowed THEN
      RAISE EXCEPTION 'Effective authenticated EXECUTE mismatch on %',sig;
    END IF;

    SELECT p.*, n.nspname INTO pro FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE p.oid=to_regprocedure(sig);
    -- No application function in this list may retain an implicit PUBLIC grant.
    IF EXISTS (
      SELECT 1 FROM aclexplode(COALESCE(pro.proacl,acldefault('f',pro.proowner))) x
      WHERE x.grantee=0 AND x.privilege_type='EXECUTE'
    ) THEN
      RAISE EXCEPTION 'PUBLIC retains effective EXECUTE on %',sig;
    END IF;
    IF pro.prosecdef THEN
      SELECT x INTO cfg FROM unnest(COALESCE(pro.proconfig,ARRAY[]::text[])) u(x)
        WHERE x LIKE 'search_path=%' LIMIT 1;
      IF cfg IS NULL THEN
        RAISE EXCEPTION 'SECURITY DEFINER function % has no explicit search_path',sig;
      END IF;
      path_value := substring(cfg FROM length('search_path=')+1);
      IF btrim(split_part(path_value,',',1),E' \t\"') <> 'pg_catalog'
         OR path_value LIKE '%pg_temp%' OR path_value LIKE '%$user%' THEN
        RAISE EXCEPTION 'Unsafe search_path on SECURITY DEFINER function %: %',sig,path_value;
      END IF;
    END IF;
  END LOOP;

  -- Untrusted roles must not be able to create objects in a schema searched by
  -- SECURITY DEFINER functions or otherwise escalate via role attributes.
  IF has_schema_privilege('anon','public','CREATE')
     OR has_schema_privilege('authenticated','public','CREATE') THEN
    RAISE EXCEPTION 'Application roles have CREATE on public schema; refusing unsafe SECURITY DEFINER setup.';
  END IF;
END
$verify$;
