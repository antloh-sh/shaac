# SHAAC Stage 2B-1 — Event lifecycle migration

## Scope and migration-history decision

This repository has no established `supabase/migrations/` directory or tracked migration history. This change introduces `supabase/migrations/` as the forward-migration location. The existing root-level `event_registration.sql` is a legacy re-runnable script and is **not** treated as the deployed database baseline.

The migration is additive. It does not replace the existing `upsert_event`, `get_active_events`, `register_for_event`, `get_event_registrations`, `export_event_registrations`, or `soft_delete_event` function bodies. Instead it adds lifecycle columns, database guards, lifecycle RPCs, an append-only lifecycle audit table, and a scheduler. Existing `event_change_history` is not read, altered, truncated, or dropped.

**Do not run `supabase db push` until the manually maintained production schema has been reconciled with Supabase migration history and the owner has approved a baseline procedure.** This migration is not a complete fresh-install schema.

## What it adds

- `aac_events.lifecycle_status`: Draft, Open, Closed, Completed, Cancelled; default Draft.
- `event_start_at` / `event_end_at`: absolute `timestamptz` instants converted from legacy date/time columns using `Asia/Singapore`.
- `registration_deadline_override`: set when an administrator reopens a Closed event after its deadline; the registration guard and scheduler both respect it.
- `event_lifecycle_history`: append-only history of creation and lifecycle status transitions. It records old/new status, timestamp, actor type, optional actor UUID (administrator only), and reason. A separate table is used because the supplied database facts describe `event_change_history` as field-level history with an administrator UUID, which cannot safely represent automated scheduler actions without fabricating a user.
- Admin RPCs: `publish_event(uuid)`, `close_event(uuid)`, `reopen_event(uuid)`, `cancel_event(uuid,text)`.
- `process_event_lifecycle()`, scheduled every five minutes under the unique job name `shaac-event-lifecycle-5min`.

## Event date/time representation and single-day limitation

The deployed application contract has one event_date, one start_time, and one end_time. The deployed table also enforces end_time > start_time; the existing 14-argument upsert_event accepts one date and two time values. The migration therefore derives both instants from the same event_date:

- event_start_at = (event_date + start_time) AT TIME ZONE 'Asia/Singapore'
- event_end_at = (event_date + end_time) AT TIME ZONE 'Asia/Singapore'

This is a same-calendar-day representation. It does not support an event whose end is on the following date or any later date. The current table constraint and upsert validation also reject an end time earlier than or equal to the start time, so an overnight event cannot be represented by the existing application contract. Do not infer that the business will never need multi-day events: the current schema simply has no separate end-date field.

If multi-day events are required, make a separate, coordinated schema/application change before extending this migration:
1. Add explicit event_start_date and event_end_date (or an equivalent pair of local date-time fields) and validate the end instant is later than the start instant.
2. Update the event editor, validation, display, event queries, exports, registration deadline comparisons and scheduler to use the two dates.
3. Introduce a versioned upsert RPC or a carefully reviewed signature migration that accepts both dates. Preserve the existing 14-argument upsert_event and its impact-review safeguards until callers have been migrated.
4. Define a deterministic legacy backfill for existing same-day rows and a compatibility/deprecation plan for event_date, start_time and end_time.
5. Add tests for overnight, multi-day, daylight/time-zone boundaries and end-before-start rejection.

This lifecycle migration deliberately preserves the deployed same-day contract; it does not silently invent end dates.

## Backfill

Lifecycle audit history for events that already exist begins at the migration's installation time. The migration does not create synthetic Draft or other historical transition rows for pre-existing events. Their initial lifecycle status is derived by the backfill below, but that derived status is not represented as a fabricated historical transition. Audit history records new event creation and lifecycle changes occurring after the audit triggers are installed.

The migration uses actual rows, not event names, IDs or supplied example counts:

1. Event end instant at or before migration time → Completed.
2. Future event with any registration row (including Cancelled history) → Open.
3. Future event with no registration rows → Draft.

It updates no rows in `event_registrations`. Legacy `event_date`, `start_time`, `end_time`, and `registration_closes_at` remain in place. The trigger keeps the new instants synchronized when existing application code writes the legacy date/time fields.

## Transition and guard behaviour

- Creation defaults to Draft.
- Publishing validates future start/end instants, end after start, and any optional registration deadline (future and no later than start).
- Only admins can publish, manually close, reopen, cancel or soft-delete.
- Cancellation requires a nonblank reason; Cancelled cannot be reopened.
- Registration inserts are rejected unless the event exists, is not soft-deleted, is Open, has not ended, and is before its registration deadline unless the reopening override is active. Existing RPC logic still owns duplicate, advisory-lock, capacity/waitlist and resident snapshot handling.
- Only Draft events can be soft-deleted; no hard deletes are introduced.
- Scheduler completes Open/Closed events at end time before considering deadline closure. It leaves Draft/Cancelled unchanged and skips deadline closure while the override is active.
- Every status/override transition is checked by a BEFORE trigger. Direct table updates without a private, transaction-scoped authority marker are rejected, even for administrators. The marker is inserted only by the SECURITY DEFINER administrator transition RPCs or the restricted scheduler function, and is consumed by the AFTER audit trigger.
- Administrator markers carry the authenticated administrator UUID and a reason. Scheduler markers are explicit, transaction-scoped entries with actor type `scheduler` and a NULL user UUID; a NULL `auth.uid()` alone is never interpreted as scheduler authority.
- Status changes are audited once by an AFTER trigger. The marker is removed in the same transaction after audit insertion, so failed transitions roll back both the event update and audit record.
- Lifecycle history is readable through `get_event_lifecycle_history(uuid,text,integer,integer)` by authenticated staff and administrators (role checked with the existing `is_staff_or_admin()`). It supports optional event ID and text search, with a 1–100 row page size and non-negative offset. Direct table reads remain revoked.
- `event_lifecycle_history` has RLS enabled with no application policies, explicit table/identity-sequence ACL revocations including `service_role`, and BEFORE UPDATE/DELETE/TRUNCATE rejection triggers. The migration does not change broad default privileges in the public schema, avoiding collateral changes to unrelated future tables. Internal trigger writes run through SECURITY DEFINER ownership.

## Cron safety

The migration never unschedules, updates or replaces existing jobs. It adds a new uniquely named job only if that name is unused. If the name already exists with a different schedule/command, migration fails with a clear error. If the exact job already exists, it is left untouched only when its schedule is */5 * * * *, command is select public.process_event_lifecycle();, active is true, and username equals the migration execution role (current_user). A same-name job with any mismatch—including an inactive job or a different execution role—causes a clear exception; it is never silently repaired. The birthday notifier and every other existing job remain untouched.

## Pre-application checks still required

Read-only live inspection has confirmed the deployed 14-argument upsert_event signature and its impact-review safeguards, the register/cancel/detail-update RPC signatures and relevant bodies, the event/registration triggers and indexes, key constraints, and the current Cron jobs. This inspection was not a full schema-only export and did not verify every table ACL, RLS policy, dependency or status-writing path. Before live application, the database owner must still reconcile the full deployed DDL and migration history and verify:

- Confirm `aac_events.id` is UUID and that `event_registrations.event_id` references it.
- Confirm the exact deployed `aac_events` legacy column types and the `event_registrations(event_id,status)` columns.
- Confirm `public.is_admin()`, `public.is_staff_or_admin()` and `auth.uid()` are callable in the deployed project and behave as expected under authenticated admin, staff, and cron execution contexts. Confirm the lifecycle migration's SECURITY DEFINER owner can write the audit table under its RLS/ACL configuration.
- Confirm the legacy event upsert writes `event_date`, `start_time`, and `end_time` consistently and that its trigger interactions do not conflict with the new instant-sync trigger.
- Confirm the current `register_for_event` function inserts into `event_registrations` (the trigger guard is designed to protect that path) and no alternate registration path bypasses inserts.
- Confirm no existing trigger name collision has an unrelated purpose; the migration replaces only its own specifically named triggers.
- Confirm `pg_cron` is enabled and the job name `shaac-event-lifecycle-5min` is available. The migration aborts on a conflicting job and does not modify it.
- Confirm the project owner's current `event_change_history` schema is retained and remains operational; this migration does not modify it. Confirm `service_role` has no inherited/direct ACL on the new lifecycle history table or identity sequence.

The migration deliberately fails if required legacy date/time fields contain NULL values, rather than guessing how to construct an absolute instant.

## Registration status-write inventory and remaining ACL/RLS confirmation

The reviewed registration paths must be considered separately; the lifecycle INSERT trigger is not an UPDATE guard:

- **INSERT:** `public.register_for_event(uuid,text,text,date,text,text,text,text,text)` inserts a new registration after acquiring the event advisory transaction lock and checking event/capacity/duplicate conditions. New registration after cancellation is a new INSERT and is subject to the lifecycle INSERT guard.
- **Cancellation UPDATE:** `public.cancel_event_registration(uuid,text)` changes an existing registration to `Cancelled` after obtaining the shared event advisory lock and re-reading/locking the registration. It does not insert a row or reactivate a cancelled row.
- **Participant-detail UPDATE:** `public.update_event_registration(uuid,text,date,text,text,text,text,text)` changes participant detail columns and filters out `Cancelled` rows. The inspected body does not change registration status.
- **Waitlist-promotion UPDATE:** The available live function inventory did not establish a separately deployed waitlist-promotion function. The `event_registrations` table contains `promoted_by` and `promoted_at` columns, but those columns alone do not prove a promotion routine exists. Any promotion routine must be found by inspecting all deployed function definitions and trigger functions for writes to `event_registrations.status`. Promotion is an UPDATE of an already-active Waitlisted row to Registered; it must preserve the shared per-event lock and capacity serialization used by registration/cancellation. Do not add a broad status UPDATE trigger until the promotion path, lock order, capacity invariant and legitimate state transitions have been analysed.
- **Other status paths:** Direct SQL by table owners/privileged roles, additional SECURITY DEFINER functions, triggers, background workers and service-role code can potentially update status independently. The three named RPCs do not constitute a complete status-write inventory.

Before approval, obtain read-only confirmation from the exact target project for these specific objects:

1. `pg_get_functiondef()` and full identity/security metadata (arguments, owner, `prosecdef`, `proconfig`, ACL) for the three RPCs above, every other function whose definition references `public.event_registrations` or writes `status`, and every trigger function attached to `public.event_registrations`. Include any waitlist-promotion routine if one exists.
2. `GRANT`/ACL state for `public.event_registrations` at table and column level, including effective privileges inherited through role membership, for `PUBLIC`, `anon`, `authenticated`, `service_role`, staff/admin roles, and the table owner. Confirm INSERT/UPDATE/DELETE/TRUNCATE and relevant SELECT grants.
3. `pg_class.relrowsecurity` and `relforcerowsecurity` for `public.event_registrations`, plus every row in `pg_policies` for that table (including command, roles, USING and WITH CHECK expressions). Confirm whether RLS is enabled/forced and whether any policy permits direct status updates.
4. All triggers on `public.event_registrations`, including internal/non-internal distinction, enabled state, trigger definition and called function body.
5. Role membership and ownership for the table and status-writing functions, including whether privileged roles can bypass RLS or invoke a path that changes status without the event advisory lock.

The current read-only inspection established the bodies and broad behaviour of the three named RPCs and the known update timestamp trigger. It did **not** conclusively establish the complete effective table/column ACLs, all RLS policies, inherited privileges, or every function/trigger/privileged status-writing path. These are explicit approval blockers, not assumed-safe omissions.

The lifecycle INSERT guard protects only INSERT operations. It does not prevent a privileged UPDATE from changing `status`, including an invalid reactivation or a waitlist promotion. This migration deliberately does not add a broad registration status UPDATE trigger. If the inventory finds an additional status-writing path, design and review a targeted control that preserves the established per-event lock order and legitimate promotion semantics before changing the migration.

## Migration-history adoption

Because the project has manually maintained database objects, do not infer that adding a file under `supabase/migrations/` makes the existing production database migration-aware. The owner must first reconcile the deployed schema with Supabase CLI migration history (for example, using a reviewed baseline procedure in a separate change). Do not mark this migration applied or run it against production as part of this commit.

## Registration-path review

The inspected deployed functions have distinct write behaviours:

- register_for_event(uuid,text,text,date,text,text,text,text,text) inserts a row into event_registrations. The new BEFORE INSERT lifecycle trigger therefore applies to the existing SECURITY DEFINER RPC without replacing its body. The RPC retains its advisory-lock, duplicate, capacity/waitlist, resident snapshot and registration-start timestamp behaviour.
- cancel_event_registration(uuid,text) updates an existing row to Cancelled; it does not insert or reactivate a row.
- update_event_registration(uuid,text,date,text,text,text,text,text) updates participant detail fields only and filters out already-cancelled rows. It does not change status and cannot reactivate a cancelled registration.

A new registration after cancellation is a new INSERT and is subject to the lifecycle INSERT guard. A waitlist promotion, if present in a deployed build, is an UPDATE of an already-active Waitlisted row to Registered, not creation or reactivation of a cancelled row; the INSERT guard does not govern that UPDATE. The reviewed live function inventory did not establish a deployed promote_waitlisted_member function, so its existence and any other direct status-writing path must be checked against the exact target schema before execution. The fixture tests the confirmed register/cancel/detail-update paths and separately asserts that the migration's INSERT guard cannot be mistaken for an UPDATE guard.

Direct privileged SQL or a separately granted table UPDATE can bypass an INSERT-only trigger by changing registration status. This migration does not add a registration status UPDATE guard. Confirm deployed table ACLs/RLS and all status-writing functions before approval; if arbitrary active-status updates are permitted, design a separate guard and lock-order review rather than assuming this migration covers them.

## Validation status

- No PostgreSQL runtime tests were executed in this work session. The revised transition guard, history RPC, append-only controls, fixture, concurrency scripts and Cron preflight have not been executed against PostgreSQL.
- No migration was applied. Read-only schema/catalog inspection was performed separately; no event or registration records, audit history, or Cron jobs were modified.
- The SQL test plan is in `tests/event_lifecycle_test_plan.md`. It must be run against a disposable PostgreSQL/Supabase-compatible environment after the deployed schema details are verified.

## Audit trigger attachment and timestamp integrity

The migration attaches two audit triggers to `public.aac_events`: `trg_audit_aac_event_lifecycle_insert` runs AFTER INSERT and records exactly one initial Draft history row; `trg_audit_aac_event_lifecycle_update` runs AFTER UPDATE OF `lifecycle_status` and `registration_deadline_override` and records one row for an actual lifecycle/override change. Both invoke `public.audit_aac_event_lifecycle()`. The BEFORE transition guard validates the authority marker before the AFTER trigger reads it. The AFTER trigger inserts the history row and then deletes the marker. These operations and the event write are transactional, so an exception rolls back the status update, audit row and marker changes together.

The instant synchronization trigger is `trg_00_sync_aac_event_instants`. PostgreSQL orders same-kind triggers alphabetically, so this trigger runs before the lifecycle BEFORE guard when one UPDATE changes both event times and lifecycle state. Changes to legacy `event_date`, `start_time` or `end_time` are authoritative and recalculate both `event_start_at` and `event_end_at` in `Asia/Singapore`, preserving the existing 14-argument `upsert_event` write path without replacing its body or impact-review safeguards. Direct changes to either instant are accepted only if both resulting instants exactly match the legacy date/time representation; inconsistent writes raise an exception.

All new SECURITY DEFINER functions use `SET search_path = pg_catalog` only. Application relations, functions and private context objects are schema-qualified (`public.`, `auth.`, and `shaac_private.`); no writable or untrusted schema is placed ahead of system objects.
