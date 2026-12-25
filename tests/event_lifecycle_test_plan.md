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
