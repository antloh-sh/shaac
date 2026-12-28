# Local lifecycle verification harness

## Safety boundary

This package is for an independently controlled local PostgreSQL database only. It refuses URLs whose host is not localhost/127.0.0.1 or whose database name does not begin with shaac_lifecycle_test_. It never connects to Supabase and does not create a Supabase branch or database.

Create an empty local database yourself, for example:

```sh
createdb shaac_lifecycle_test_local
export SHAAC_TEST_DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:5432/shaac_lifecycle_test_local'
bash tests/lifecycle/run.sh
```

The local PostgreSQL server must support PL/pgSQL and pgcrypto/gen_random_uuid. The fixture supplies a local mock cron.job table and cron.schedule function; it does not install or run pg_cron. Connect as the database owner (normally postgres) so the fixture's Cron username and function ownership checks are meaningful.

## Package contents

- `supabase/migrations/20261225100000_registration_status_update_guard.sql`: Stage 2B-2 follow-up migration; adds the private transaction/backend/registration/status marker, atomic single-use trigger, and the narrowly amended deployed cancellation and promotion RPCs.\n- `supabase/migrations/20261228120000_terminal_event_content_edit.sql`: Stage 2C migration; adds the 15-argument `upsert_event_v2`, a separate transaction/backend/event/actor-bound terminal-content marker, a post-timestamp-sync content trigger, and append-only field-level `event_edit_history` without changing the existing 14-argument `upsert_event`.
- fixture.sql: schema-contract fixture using the inspected deployed event/registration column and function signatures, synthetic role helpers and a test-only 14-argument upsert_event baseline.
- assertions.sql: checks event INSERT audit, lifecycle publication, registration INSERT guard, duplicate prevention, cancellation, re-registration after cancellation, detail update, Cron job properties and unchanged **fixture test-double** 14-argument upsert definition.
- registration_status_assertions.sql: checks both permitted cancellation source statuses, promotion capacity and FIFO fairness, promotion audit fields/JSON, participant-detail updates, re-registration, prohibited direct transitions, authenticated/service_role direct UPDATE denial, marker mismatch/reuse, zero-row rollback, forced exceptions and nested-update rejection.
- advanced_assertions.sql: forces an audit failure to verify transaction rollback and marker cleanup; checks timestamp synchronization/rejection, scheduler completion and attribution, scheduler EXECUTE permissions and preservation of pre-existing synthetic Cron rows.\n- terminal_event_edit_assertions.sql: Stage 2C fixture assertions for Closed/Completed/Cancelled edits, reason separation, admin/staff authorization, direct authenticated/service_role trigger rejection, marker binding/consumption, no-op and rollback behaviour, Draft/Open compatibility, Stage 1 impact safeguards, and registration/lifecycle preservation.
- concurrency.sh: runs two independent-session races: final-seat contention (one Registered/one Waitlisted) and same-NRIC duplicate submission (one succeeds, one receives the duplicate error).
- cron_preflight_negative.sh: in a separate empty local test database, verifies the migration rejects a pre-existing same-name job with a deliberately unsuitable schedule, command, active flag or username without modifying it.
- teardown.sql: resets fixture schemas. Use only in the disposable database.

The fixture's RPC bodies are local test doubles, not a production schema export. The cancellation and promotion test doubles mirror the exact deployed definitions supplied for Stage 2B-2 (including advisory-lock ordering, authoritative row locks/re-reads, FIFO selection, capacity checks and audit fields); the follow-up migration replaces them with those definitions plus only the marker INSERT. The registration and participant-detail RPCs remain test doubles. The fixture is not a full production schema export. The migration itself and all fixture SQL must be reviewed against the target PostgreSQL/Supabase version before execution.

**Important scope of the upsert assertion:** `assertions.sql` compares `pg_get_functiondef()` before and after the migration for the fixture's synthetic 14-argument `upsert_event`. This is strictly a fixture-level regression assertion. It does not prove that the deployed production function was preserved. Production preservation must be checked against a separately obtained, read-only schema snapshot from the exact target project: capture the complete deployed `pg_get_functiondef()` (and signature/owner/security/search_path/ACL metadata) before migration, then compare it with a new read-only snapshot after an independently authorised migration run. The migration must not replace, simplify or redefine the deployed 14-argument function.

## Verification categories

### Automated in the current fixture

The scripts currently automate the subset listed below using synthetic roles, test-double RPCs and a mock `cron.job`/`cron.schedule`: Draft creation/audit, selected lifecycle transitions, INSERT guard behaviour, duplicate/cancel/re-register/detail-update paths, registration status cancellation/promotion authorization, FIFO/capacity checks, direct administrator/service_role UPDATE rejection, marker mismatch/reuse and marker rollback/exception/nested-update checks, selected impact-review test-double checks, fixture-level function-definition comparison, selected timestamp/audit rollback/scheduler assertions, Cron row checks and two separate-session concurrency races. Negative Cron tests exercise unsuitable pre-existing job variants against the mock. These results, when eventually run, establish fixture behaviour only.

### Documented but not automated

The acceptance plan describes additional transition/deadline branches, history pagination/search, full validation branches, soft-delete matrix, full scheduler lock-skipping matrix and data-preservation checks that are not fully automated by the current scripts.

### Requires actual deployed-schema inspection

Before migration approval, inspect the exact target project's `pg_get_functiondef()` for every function that inserts or changes registration rows/status, table ACLs (including inherited role membership), RLS enabled/forced flags and every policy on `public.event_registrations`, plus column-level grants. Specifically confirm deployed definitions for `register_for_event(uuid,text,text,date,text,text,text,text,text)`, `cancel_event_registration(uuid,text)`, `update_event_registration(uuid,text,date,text,text,text,text,text)`, `promote_waitlisted_member(uuid)`, any other function referencing `event_registrations.status`, and any trigger function attached to that table. Also inspect direct/indirect grants of INSERT/UPDATE/DELETE/TRUNCATE and `service_role`/owner privileges. The exact deployed cancellation and promotion definitions supplied for Stage 2B-2 are the source used by the follow-up migration. The broader ACL/RLS/function inventory still requires independent deployed-schema confirmation.

### Requires a real PostgreSQL/pg_cron runtime

The fixture's Cron mock cannot establish actual `pg_cron` job ownership, transaction visibility, worker execution identity, scheduling or lock behaviour. These require a supported PostgreSQL runtime with the actual pg_cron extension and an independently authorised disposable database. Runtime SQL assertions, separate-session tests and real scheduler execution remain unexecuted in this environment.

## What this does not yet execute

The harness currently defines a meaningful subset of the 60-case matrix (not executed in this work session): new-event Draft audit, Draft registration rejection, publish, registration insert, duplicate rejection, detail update, cancellation and re-registration, 14-argument upsert definition/safeguard checks, forced audit rollback, marker cleanup, direct lifecycle guard, close/reopen, Singapore timestamp synchronization and inconsistent-instant rejection, scheduler completion/idempotency/attribution, Cron role and preservation assertions, plus separate-session capacity and duplicate races. The negative Cron script covers unsuitable schedule, command, active flag and username when run once per fresh database. The remaining acceptance cases are not yet automated: all deadline exact-boundary/override branches, the complete transition/soft-delete matrix, history pagination and text search, direct audit-table ACL/RLS and append-only denial for every role, initial legacy data/status checksums, all registration validation branches, and the full scheduler deadline/lock-skipping matrix. Treat these as outstanding package work, not as passed tests.

No PostgreSQL runtime is available in the current work environment, so none of these scripts has been executed here. The scripts are committed as an executable starting package, not a certified completion of the full acceptance matrix. Do not interpret a checked-in harness as a passing test report.

## Negative Cron preflight cases

Use a second, separate empty local database for each case. Set SHAAC_CRON_BAD_FIELD to schedule, command, active, or username, point SHAAC_TEST_DATABASE_URL at that database, then run:

```sh
SHAAC_CRON_BAD_FIELD=active bash tests/lifecycle/cron_preflight_negative.sh
```

Repeat with each of the four values and a fresh database each time. Each run expects the migration to fail transactionally and verifies the pre-existing same-name job remains unchanged. These are local test databases only.
