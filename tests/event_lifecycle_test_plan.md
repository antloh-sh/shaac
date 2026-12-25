# Event lifecycle — SQL verification plan (Stage 2B-1)

This is a reproducible acceptance plan, not a claim that the tests have passed. Run only against a disposable Supabase-compatible PostgreSQL database with synthetic events and registrations. Do not use resident data.

## Preconditions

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
