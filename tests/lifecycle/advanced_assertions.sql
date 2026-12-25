\set ON_ERROR_STOP on
SELECT set_config('shaac.test_role','admin',false);
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

CREATE OR REPLACE FUNCTION public.fixture_fail_cancel_audit()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.new_status='Cancelled' THEN RAISE EXCEPTION 'fixture forced audit failure'; END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER fixture_fail_cancel_audit
BEFORE INSERT ON public.event_lifecycle_history
FOR EACH ROW EXECUTE FUNCTION public.fixture_fail_cancel_audit();

DO $advanced$
DECLARE
  e uuid;
  ended uuid;
  before_count bigint;
  old_start timestamptz;
  changed_date date;
  v_count integer;
BEGIN
  e:=public.upsert_event(NULL,'advanced timestamp event',(now() AT TIME ZONE 'Asia/Singapore')::date+5,
       '10:00','11:00','Fixture venue',NULL,NULL,5,false,NULL,false,false,NULL);
  PERFORM public.publish_event(e);
  PERFORM set_config('shaac.test_role','unauthorised',false);
  BEGIN
    PERFORM public.register_for_event(e,'S1234567D','Unauthorised','1980-01-01');
    RAISE EXCEPTION 'Unauthorised registration unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Unauthorised registration unexpectedly succeeded' THEN RAISE; END IF;
  END;
  PERFORM set_config('shaac.test_role','admin',false);
  before_count:=(SELECT count(*) FROM public.event_lifecycle_history WHERE event_id=e);
  BEGIN
    PERFORM public.cancel_event(e,'forced failure');
    RAISE EXCEPTION 'Audit trigger failure was not raised';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Audit trigger failure was not raised' THEN RAISE; END IF;
  END;
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=e)<>'Open'
     OR (SELECT count(*) FROM public.event_lifecycle_history WHERE event_id=e)<>before_count
     OR EXISTS(SELECT 1 FROM shaac_private.event_lifecycle_context WHERE event_id=e) THEN
    RAISE EXCEPTION 'Audit rollback/marker-consumption assertion failed';
  END IF;

  -- Direct lifecycle edits without an authority marker must fail.
  before_count:=(SELECT count(*) FROM public.event_lifecycle_history WHERE event_id=e);
  BEGIN
    UPDATE public.aac_events SET lifecycle_status='Closed' WHERE id=e;
    RAISE EXCEPTION 'Unauthorised direct lifecycle update unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Unauthorised direct lifecycle update unexpectedly succeeded' THEN RAISE; END IF;
  END;
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=e)<>'Open'
     OR (SELECT count(*) FROM public.event_lifecycle_history WHERE event_id=e)<>before_count THEN
    RAISE EXCEPTION 'Rejected direct lifecycle update changed state or history';
  END IF;

  PERFORM public.close_event(e);
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=e)<>'Closed'
     OR EXISTS(SELECT 1 FROM shaac_private.event_lifecycle_context WHERE event_id=e) THEN
    RAISE EXCEPTION 'Manual close or marker consumption failed';
  END IF;
  PERFORM public.reopen_event(e);
  IF (SELECT lifecycle_status FROM public.aac_events WHERE id=e)<>'Open'
     OR EXISTS(SELECT 1 FROM shaac_private.event_lifecycle_context WHERE event_id=e) THEN
    RAISE EXCEPTION 'Manual reopen or marker consumption failed';
  END IF;

  SELECT event_start_at INTO old_start FROM public.aac_events WHERE id=e;
  changed_date:=(SELECT event_date+1 FROM public.aac_events WHERE id=e);
  PERFORM public.upsert_event(e,'advanced timestamp event',changed_date,'09:30','10:30',
       'Fixture venue',NULL,NULL,5,false,NULL,false,false,NULL);
  IF (SELECT event_start_at FROM public.aac_events WHERE id=e)
       IS DISTINCT FROM ((SELECT event_date+start_time FROM public.aac_events WHERE id=e) AT TIME ZONE 'Asia/Singapore')
     OR (SELECT event_end_at FROM public.aac_events WHERE id=e)
       IS DISTINCT FROM ((SELECT event_date+end_time FROM public.aac_events WHERE id=e) AT TIME ZONE 'Asia/Singapore') THEN
    RAISE EXCEPTION 'Legacy date/time fields did not synchronize both absolute instants';
  END IF;
  old_start:=(SELECT event_start_at FROM public.aac_events WHERE id=e);
  BEGIN
    UPDATE public.aac_events SET event_start_at=event_start_at+interval '1 hour' WHERE id=e;
    RAISE EXCEPTION 'Inconsistent direct instant update unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Inconsistent direct instant update unexpectedly succeeded' THEN RAISE; END IF;
  END;
  IF (SELECT event_start_at FROM public.aac_events WHERE id=e) IS DISTINCT FROM old_start THEN
    RAISE EXCEPTION 'Rejected direct instant update changed the stored instant';
  END IF;
  BEGIN
    UPDATE public.aac_events SET event_end_at=event_end_at+interval '1 hour' WHERE id=e;
    RAISE EXCEPTION 'Inconsistent direct end-instant update unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='Inconsistent direct end-instant update unexpectedly succeeded' THEN RAISE; END IF;
  END;
  IF (SELECT event_end_at FROM public.aac_events WHERE id=e)
       IS DISTINCT FROM ((SELECT event_date+end_time FROM public.aac_events WHERE id=e) AT TIME ZONE 'Asia/Singapore') THEN
    RAISE EXCEPTION 'Rejected end-instant update changed stored representation';
  END IF;

  ended:=public.upsert_event(NULL,'scheduler completion event',(now() AT TIME ZONE 'Asia/Singapore')::date+5,
       '10:00','11:00','Fixture venue',NULL,NULL,5,false,NULL,false,false,NULL);
  PERFORM public.publish_event(ended);
  PERFORM public.upsert_event(ended,'scheduler completion event',(now() AT TIME ZONE 'Asia/Singapore')::date-1,
       '10:00','11:00','Fixture venue',NULL,NULL,5,false,NULL,false,false,NULL);
  PERFORM set_config('request.jwt.claim.sub','',false); -- Cron has no authenticated JWT subject.
  v_count:=public.process_event_lifecycle();
  IF v_count<1 OR (SELECT lifecycle_status FROM public.aac_events WHERE id=ended)<>'Completed' THEN
    RAISE EXCEPTION 'Scheduler did not complete the overdue event';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM public.event_lifecycle_history
       WHERE event_id=ended AND new_status='Completed' AND actor_type='scheduler' AND actor_user_id IS NULL) THEN
    RAISE EXCEPTION 'Scheduler audit attribution incorrect';
  END IF;
  before_count:=(SELECT count(*) FROM public.event_lifecycle_history);
  IF public.process_event_lifecycle()<>0 OR (SELECT count(*) FROM public.event_lifecycle_history)<>before_count THEN
    RAISE EXCEPTION 'Repeated scheduler run was not idempotent';
  END IF;

  IF has_function_privilege('service_role','public.process_event_lifecycle()','EXECUTE') THEN
    RAISE EXCEPTION 'service_role unexpectedly has scheduler EXECUTE';
  END IF;
  IF NOT has_function_privilege(current_user,'public.process_event_lifecycle()','EXECUTE') THEN
    RAISE EXCEPTION 'Cron execution role lacks scheduler EXECUTE';
  END IF;
  IF EXISTS (
    (SELECT * FROM public.shaac_fixture_cron_baseline EXCEPT ALL
       SELECT * FROM cron.job WHERE jobname<>'shaac-event-lifecycle-5min')
    UNION ALL
    (SELECT * FROM cron.job WHERE jobname<>'shaac-event-lifecycle-5min'
       EXCEPT ALL SELECT * FROM public.shaac_fixture_cron_baseline)
  ) THEN
    RAISE EXCEPTION 'A pre-existing synthetic Cron job was modified or removed';
  END IF;
END $advanced$;

DROP TRIGGER fixture_fail_cancel_audit ON public.event_lifecycle_history;
DROP FUNCTION public.fixture_fail_cancel_audit();
