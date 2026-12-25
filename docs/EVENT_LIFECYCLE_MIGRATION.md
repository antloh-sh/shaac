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

## Backfill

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

The migration never unschedules, updates or replaces existing jobs. It adds a new uniquely named job only if that name is unused. If the name already exists with a different schedule/command, migration fails with a clear error. If the exact job already exists, it is left untouched. The birthday notifier and every other existing job remain untouched.

## Pre-application checks still required

The supplied review provided deployed column facts and function names, but did not include the actual current bodies/signatures for the RPCs, the full deployed table DDL, existing triggers/indexes, or the current Cron inventory. Therefore these must be checked by the database owner against a schema-only staging export before live application:

- Confirm `aac_events.id` is UUID and that `event_registrations.event_id` references it.
- Confirm the exact deployed `aac_events` legacy column types and the `event_registrations(event_id,status)` columns.
- Confirm `public.is_admin()`, `public.is_staff_or_admin()` and `auth.uid()` are callable in the deployed project and behave as expected under authenticated admin, staff, and cron execution contexts. Confirm the lifecycle migration's SECURITY DEFINER owner can write the audit table under its RLS/ACL configuration.
- Confirm the legacy event upsert writes `event_date`, `start_time`, and `end_time` consistently and that its trigger interactions do not conflict with the new instant-sync trigger.
- Confirm the current `register_for_event` function inserts into `event_registrations` (the trigger guard is designed to protect that path) and no alternate registration path bypasses inserts.
- Confirm no existing trigger name collision has an unrelated purpose; the migration replaces only its own specifically named triggers.
- Confirm `pg_cron` is enabled and the job name `shaac-event-lifecycle-5min` is available. The migration aborts on a conflicting job and does not modify it.
- Confirm the project owner's current `event_change_history` schema is retained and remains operational; this migration does not modify it. Confirm `service_role` has no inherited/direct ACL on the new lifecycle history table or identity sequence.

The migration deliberately fails if required legacy date/time fields contain NULL values, rather than guessing how to construct an absolute instant.

## Migration-history adoption

Because the project has manually maintained database objects, do not infer that adding a file under `supabase/migrations/` makes the existing production database migration-aware. The owner must first reconcile the deployed schema with Supabase CLI migration history (for example, using a reviewed baseline procedure in a separate change). Do not mark this migration applied or run it against production as part of this commit.

## Validation status

- Static review only; no live Supabase SQL was executed. The revised transition guard, history RPC and append-only controls have not yet been executed against PostgreSQL.
- No migration was applied.
- No database rows, registration data, audit history, or Cron jobs were read or changed by this implementation.
- The SQL test plan is in `tests/event_lifecycle_test_plan.md`. It must be run against a disposable PostgreSQL/Supabase-compatible environment after the deployed schema details are verified.

## Audit trigger attachment and timestamp integrity

The migration attaches two audit triggers to `public.aac_events`: `trg_audit_aac_event_lifecycle_insert` runs AFTER INSERT and records exactly one initial Draft history row; `trg_audit_aac_event_lifecycle_update` runs AFTER UPDATE OF `lifecycle_status` and `registration_deadline_override` and records one row for an actual lifecycle/override change. Both invoke `public.audit_aac_event_lifecycle()`. The BEFORE transition guard validates the authority marker before the AFTER trigger reads it. The AFTER trigger inserts the history row and then deletes the marker. These operations and the event write are transactional, so an exception rolls back the status update, audit row and marker changes together.

The instant synchronization trigger is `trg_00_sync_aac_event_instants`. PostgreSQL orders same-kind triggers alphabetically, so this trigger runs before the lifecycle BEFORE guard when one UPDATE changes both event times and lifecycle state. Changes to legacy `event_date`, `start_time` or `end_time` are authoritative and recalculate both `event_start_at` and `event_end_at` in `Asia/Singapore`, preserving the existing 14-argument `upsert_event` write path without replacing its body or impact-review safeguards. Direct changes to either instant are accepted only if both resulting instants exactly match the legacy date/time representation; inconsistent writes raise an exception.

All new SECURITY DEFINER functions use `SET search_path = pg_catalog` only. Application relations, functions and private context objects are schema-qualified (`public.`, `auth.`, and `shaac_private.`); no writable or untrusted schema is placed ahead of system objects.
