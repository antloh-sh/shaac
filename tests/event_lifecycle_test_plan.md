# Event lifecycle — SQL verification plan (Stage 2B-1)

This is a reproducible acceptance plan, not a claim that the tests have passed. Run only against a disposable Supabase-compatible PostgreSQL database with synthetic events and registrations. Do not use resident data.

## Verification categories\n\n- **Automated in the current fixture:** only the subset explicitly enumerated in `tests/lifecycle/README.md`; these are assertions against synthetic schema objects and test-double RPCs, not production evidence. The upsert before/after comparison is fixture-level only.\n- **Documented but not automated:** acceptance scenarios in this plan that have no corresponding assertion/script, including remaining deadline/override branches, full transition/soft-delete matrix, history search/pagination and complete scheduler cases.\n- **Requires actual deployed-schema inspection:** exact function definitions for every registration status-writing path; table/column ACLs, inherited grants, RLS flags and policies; triggers; and pre/post read-only snapshots of the deployed 14-argument `upsert_event` definition and security metadata.\n- **Requires a real PostgreSQL/pg_cron runtime:** migration execution, transaction rollback, actual scheduler job ownership and execution, and all separate-session races. A mock Cron table is not evidence of real pg_cron behaviour. No such runtime test is claimed as passed.\n\n## Preconditions and local execution package

A starter executable package is provided in tests/lifecycle/README.md. It contains fixture/setup SQL, assertions, teardown SQL, a runner, separate-session concurrency scripts and negative Cron preflight cases. It uses a local schema-contract fixture with synthetic data; it is not a complete dump of the deployed database and does not yet automate every acceptance row. The README identifies the automated subset and remaining manual/automated work.

For the local harness, create an empty database whose name begins shaac_lifecycle_test_, connect only to localhost/127.0.0.1, and run bash tests/lifecycle/run.sh. Never point the scripts at Supabase or another remote database. Use a separate fresh local database for each cron_preflight_negative.sh case. The scripts have not been executed in the current environment. Fixture-level function comparison does not certify deployed production function preservation.

1. Build a schema-only test fixture matching the deployed `aac_events`, `event_registrations`, `profiles`, `is_admin()`, `auth.uid()`, and existing registration RPC signatures.
2. Apply the migration to the disposable database.
3. Create one synthetic admin identity and one synthetic staff identity. Set the test JWT subject/role using the same mechanism used by the existing SQL test harness.
4. Use event times relative to `clock_timestamp()`; do not hardcode production IDs or registration counts.
5. Wrap each test case in a transaction and roll it back, except where the test runner requires separate sessions for concurrency tests.

## Required cases

| # | Scenario | Expected result |
|---:|---|---|
| 1 | Insert event through existing admin upsert | `lifecycle_status = 'Draft'`; Singapore-local start/end instants are correct |
| 2 | Staff attempts registration for Draft | Rejected by lifecycle trigger |
| 3 | Admin publishes valid future Draft | Status becomes Open; one administrator audit row |
| 4 | Publish with past start or end | Rejected; status unchanged |
| 5 | Publish with end <= start | Rejected |
| 6 | Publish with expired registration deadline | Rejected |
| 7 | Publish with deadline later than event start | Rejected |
| 8 | Staff registers for valid Open event | Existing registration RPC succeeds and preserves its normal snapshots |
| 9 | Staff attempts registration for Closed, Completed, Cancelled | Rejected for each state |
| 10 | Admin manually closes Open | Status Closed; new registration rejected |
| 11 | Admin reopens Closed before deadline | Status Open; registration permitted |
| 12 | Admin reopens Closed after deadline | Override true; registration permitted; two or more scheduler runs leave it Open |
| 13 | Admin manually closes after reopening | Status Closed; override false; registration rejected |
| 14 | Scheduler reaches deadline for ordinary Open event | Status Closed; one scheduler audit row |
| 15 | Scheduler reaches end instant for Open and Closed events | Both become Completed; end transition takes precedence |
| 16 | Scheduler processes Draft and Cancelled events | Both remain unchanged |
| 17 | Admin cancels without reason / whitespace reason | Rejected |
| 18 | Admin cancels with reason, then tries reopening | Cancellation succeeds; reopening rejected |
| 19 | Admin soft-deletes Draft / Open / Closed / Completed / Cancelled | Only Draft succeeds; others rejected; rows remain present |
| 20 | Apply migration to fixture containing existing registration history | Every registration row and status is byte-for-byte unchanged |
| 21 | Concurrent registration at final capacity / duplicate resident | Existing advisory-lock, unique and waitlist protections still hold |
| 22 | Run scheduler repeatedly with no due transitions | Second run changes zero rows and adds zero audit rows |
| 23 | Snapshot `cron.job` before and after migration | Every pre-existing job row is unchanged; only the new named job may be added |
| 24 | Admin directly updates Draft → Open without lifecycle RPC | Rejected by BEFORE transition guard; status and audit unchanged |
| 25 | Admin directly updates Open → Cancelled without reason/marker | Rejected; no status change or audit row |
| 26 | Admin directly updates Cancelled → Open or Completed → Open | Rejected |
| 27 | Staff directly updates lifecycle status or override | Rejected |
| 28 | Staff calls history RPC with event filter, search and pagination | Allowed; only matching lifecycle history returned |
| 29 | Administrator calls history RPC | Allowed; matching history returned |
| 30 | Anonymous or user with no staff/admin role calls history RPC | Rejected |
| 31 | Authenticated staff/admin attempts SELECT directly on audit table | Denied by ACL/RLS |
| 32 | Authenticated or service_role attempts UPDATE, DELETE or TRUNCATE on audit table | Denied by ACL and append-only triggers; no audit row changes |
| 33 | Admin publishes/cancels via authorised RPC | Audit actor_type=administrator, actor_user_id equals auth.uid(), reason present |
| 34 | Scheduler processes due transition with auth.uid() NULL | Audit actor_type=scheduler, actor_user_id NULL, scheduler reason present |
| 35 | Non-scheduler transaction with auth.uid() NULL directly updates lifecycle status | Rejected; must not be attributed as scheduler |
| 36 | Create an event through the existing admin upsert | Exactly one history row exists: previous_status NULL, new_status Draft, actor_type administrator, actor_user_id equals auth.uid(), creation reason present and changed_at non-NULL |
| 37 | Publish a valid Draft event | Exactly one additional row records Draft → Open, administrator UUID, publish reason and timestamp |
| 38 | Manually close an Open event | Exactly one additional row records Open → Closed with administrator UUID and close reason |
| 39 | Reopen a Closed event before its deadline | Exactly one additional row records Closed → Open with administrator UUID and reopen reason |
| 40 | Reopen a Closed event after its deadline | Exactly one additional row records Closed → Open with administrator UUID and deadline-override reason; override is true |
| 41 | Cancel a Draft, Open or Closed event with a valid reason | Exactly one additional row records the actual previous status → Cancelled, administrator UUID and exact supplied reason |
| 42 | Scheduler closes an Open event at its registration deadline | Exactly one Open → Closed row; actor_type scheduler, actor_user_id NULL, scheduler reason and timestamp |
| 43 | Scheduler completes an Open or Closed event at event end | Exactly one previous-status → Completed row per event; actor_type scheduler, actor_user_id NULL and scheduler reason |
| 44 | A lifecycle RPC fails after its private marker has been inserted (force a guard failure in the disposable fixture) | Event status and history count remain unchanged; failed subtransaction leaves no matching marker for the transaction/backend/event |
| 45 | A lifecycle RPC rejects a transition before writing a marker | Event status and history count remain unchanged; no marker and no history row exist |
| 46 | Staff/admin retrieves history after creation and each permitted transition | History RPC returns the newly generated rows with correct event filter, order, actor, reason and timestamp |
| 47 | Legacy upsert changes event_date, start_time and/or end_time | Both absolute instants are recalculated from resulting legacy values in Asia/Singapore; legacy RPC signature/body and impact-review behavior remain unchanged |
| 48 | Directly change event_start_at to an instant inconsistent with legacy fields | Statement is rejected; both stored instants and all legacy fields remain unchanged |
| 49 | Directly change event_end_at to an instant inconsistent with legacy fields | Statement is rejected; both stored instants and all legacy fields remain unchanged |
| 50 | Change legacy date/time and supply conflicting instant values in the same UPDATE | Legacy values remain authoritative; trigger replaces both supplied instants with exact derived values |
| 51 | Update an instant column to its already-correct derived value | Accepted; the two representations remain equal |

## Security and attribution assertions

Run these assertions as the named test roles against synthetic rows.

**Direct-update bypass attempts (as admin):**

```sql
-- No marker is created by a caller's direct UPDATE. Each statement must fail.
UPDATE public.aac_events SET lifecycle_status='Open' WHERE id=:draft_id;
UPDATE public.aac_events SET lifecycle_status='Cancelled' WHERE id=:open_id;
UPDATE public.aac_events SET lifecycle_status='Open' WHERE id=:cancelled_id;
```

After each failed statement, assert the original status and lifecycle-history row count are unchanged. Repeat as staff; all direct status/override updates must fail.

**History retrieval:**

```sql
SELECT * FROM public.get_event_lifecycle_history(:event_id, 'published', 25, 0);
SELECT * FROM public.get_event_lifecycle_history(NULL, NULL, 50, 0);
```

Run as staff and admin (success), then anon and an authenticated user with no staff/admin role (failure). Check event filtering, case-insensitive text search, ordering and page boundaries.

**Append-only protection:**

```sql
UPDATE public.event_lifecycle_history SET reason='tampered' WHERE id=:history_id;
DELETE FROM public.event_lifecycle_history WHERE id=:history_id;
TRUNCATE public.event_lifecycle_history;
```

Each must fail for authenticated staff/admin and for `service_role`. Confirm table ACLs and identity-sequence ACLs do not grant direct access, RLS is enabled, and no application policy grants access.

**Actor attribution:**

- Invoke publish/cancel as an authenticated admin and verify `actor_type='administrator'`, `actor_user_id=auth.uid()`, and the supplied/generated reason.
- Run the scheduler under the configured Cron execution role with no JWT subject and verify `actor_type='scheduler'` and `actor_user_id IS NULL`.
- Set `auth.uid()` to NULL in a non-scheduler session and attempt a direct lifecycle UPDATE; it must fail and create no history row. A NULL UID alone must never produce scheduler attribution.

## Suggested assertions

After creating an event, assert:

```sql
SELECT lifecycle_status = 'Draft',
       event_start_at = (event_date + start_time) AT TIME ZONE 'Asia/Singapore',
       event_end_at = (event_date + end_time) AT TIME ZONE 'Asia/Singapore'
FROM public.aac_events
WHERE id = :test_event_id;
```

After an expired-deadline reopen, run:

```sql
SELECT public.process_event_lifecycle();
SELECT lifecycle_status, registration_deadline_override
FROM public.aac_events WHERE id = :test_event_id;
SELECT public.process_event_lifecycle();
```

Expected both times: `Open`, `true`, until event end is reached or an admin manually closes it.

For registration preservation, take a count and deterministic checksum of synthetic `event_registrations` rows before applying the migration and compare after. The migration must not issue UPDATE/DELETE against that table.

For Cron preservation, snapshot all existing `cron.job` columns (excluding any volatile runtime metadata) before and after. Compare every pre-existing job by `jobid`; the migration must not unschedule or update any of them.

## Important limitations to resolve before execution

- This repository's root `event_registration.sql` is not the deployed baseline and must not be used as the test fixture without reconciling it.
- The supplied review does not include current deployed RPC bodies or full DDL. The tests must use an approved schema-only export to validate compatibility.
- The existing frontend has not been modified. The new lifecycle RPCs are database APIs; exposing publish/close/reopen/cancel controls in the portal is a separate frontend task.
- The migration's registration guard protects INSERT paths. Verify the deployed registration workflow does not use a different write path.
- Verify the deployed `is_staff_or_admin()` role helper is the intended existing staff/admin authorization source for history retrieval.
- Verify the Cron job execution role owns or can execute the restricted scheduler SECURITY DEFINER function; application roles, including `service_role`, must not receive scheduler-function EXECUTE.

## Additional end-to-end audit and timestamp assertions

**Audit cardinality, rollback and marker consumption**

- Take the history count before each operation. Event creation must add exactly one Draft row. Each permitted administrator or scheduler transition must add exactly one row with the expected previous/new status, actor type, administrator UUID where applicable, reason and non-NULL timestamp. An update that changes both lifecycle status and deadline override still creates one row, not two.
- Force a transition-guard failure after the lifecycle RPC has inserted its private marker, inside a PL/pgSQL exception subtransaction. After catching the exception, assert the event status and history count are unchanged and no matching `(txid_current(), pg_backend_pid(), event_id)` marker remains in `shaac_private.event_lifecycle_context` when inspected by the fixture owner. Repeat with a failure before marker insertion.
- After successful auditing, assert no matching marker remains. If the AFTER audit trigger raises, the event update, audit insert and marker deletion must all roll back.

**Timestamp consistency**

```sql
-- Legacy fields remain authoritative; verify both instants after the legacy upsert.
SELECT event_start_at = (event_date + start_time) AT TIME ZONE 'Asia/Singapore',
       event_end_at = (event_date + end_time) AT TIME ZONE 'Asia/Singapore'
FROM public.aac_events WHERE id = :test_event_id;

-- Each intentionally inconsistent direct instant update must raise an exception.
UPDATE public.aac_events
SET event_start_at = event_start_at + interval '1 hour'
WHERE id = :test_event_id;
UPDATE public.aac_events
SET event_end_at = event_end_at + interval '1 hour'
WHERE id = :test_event_id;
```

The failed direct updates must leave all old values unchanged. Also test a statement changing legacy fields and supplying conflicting instants: legacy-derived values must win. Verify the existing 14-argument `upsert_event` definition/body and impact-review behavior are unchanged.


## Additional registration-path and deployment assertions (52–60)

| # | Scenario | Expected result |
|---:|---|---|
| 52 | Existing register_for_event inserts for an Open event | Insert succeeds and passes the new BEFORE INSERT lifecycle guard; existing advisory-lock and capacity logic remain in effect |
| 53 | Existing register_for_event attempts Draft/Closed/Completed/Cancelled event | Rejected by lifecycle INSERT guard; no registration row is created |
| 54 | Cancel an active registration, then re-register the same NRIC through register_for_event | Cancellation remains; new INSERT is allowed only while event is Open and before deadline; unique partial index permits the new row after cancellation |
| 55 | update_event_registration changes details on Registered or Waitlisted row | Detail update succeeds; status is unchanged |
| 56 | update_event_registration targets Cancelled row | Rejected/not found; status remains Cancelled |
| 57 | Attempt to reactivate a Cancelled row through the confirmed registration RPCs | No confirmed RPC path performs this; status remains Cancelled |
| 58 | Existing matching lifecycle Cron job is inactive | Migration preflight fails clearly; job row is unchanged |
| 59 | Existing matching lifecycle Cron job has wrong username | Migration preflight fails clearly; job row is unchanged |
| 60 | Existing matching lifecycle Cron job has wrong schedule or command | Migration preflight fails clearly; job row is unchanged |

The lifecycle INSERT guard does not prevent an UPDATE from changing a registration's status. Verify table UPDATE grants/RLS and every deployed status-writing function. If a waitlist-promotion function exists, test that it only promotes an already-active Waitlisted row and does not reactivate Cancelled rows. This is a separate UPDATE-path concern, not evidence that the INSERT guard is bypassed for a new registration.
