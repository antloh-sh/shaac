# SHAAC Stage 2B-2 — Supabase-specific lifecycle harness

## Scope and safety

This harness targets only the dedicated **SHAAC-Test** project:

- Project ref: `gcceqxblhmhwoxpitpgi`
- Direct host: `db.gcceqxblhmhwoxpitpgi.supabase.co`
- Database/role: `postgres` / `postgres`
- PostgreSQL: 17.x
- TLS: `sslmode=verify-full`

The project-ref environment variable is checked against the fixed expected value, and the URI hostname is separately required to be the fixed SHAAC-Test database hostname. The environment variable is caller-supplied configuration; it is **not** independent server-side evidence of project identity. `sslmode=verify-full` makes libpq validate the server certificate chain and confirm that the certificate hostname matches the hostname in the URI. Server-side SQL independently verifies the connected database, role, PostgreSQL major version and SSL use, but PostgreSQL does not independently attest the Supabase project ref. The script does not use a pooler or fallback connection. Never set the URL to Membership (`qesgfxwgbggjyvngftee`).

The local `fixture.sql`, `run.sh`, `concurrency.sh`, `cron_preflight_negative.sh`, `teardown.sql`, and both lifecycle migrations remain unchanged. The Supabase runner derives a temporary fixture from the local fixture by removing only the mock `auth` and `cron` block and putting `pg_catalog` before `public` in the fixture SECURITY DEFINER search paths. It uses the real Supabase `auth.uid()`, `auth.jwt()`, and real pg_cron catalog/functions. The migrations are executed directly through `psql`, never through `supabase db push`.

## Why `supabase_security.sql` is added

`supabase_security.sql` is a small, standalone hardening and verification stage so the runner does not have to edit `fixture.sql`, either migration, or the shared assertions:

1. It runs **after the synthetic fixture and before trusted cleanup provenance is written**, then again **after both migrations**.
2. It enables RLS on `public.aac_events` and `public.event_registrations` and creates the baseline-style policy `"Admins have full access"` (`FOR ALL TO authenticated`, `USING (public.is_admin())`, `WITH CHECK (public.is_admin())`).
3. It revokes `PUBLIC`/`anon` and test-role table access, limits direct `authenticated`/`service_role` table access on `event_registrations` to `SELECT, UPDATE` (required by the direct-update trigger assertion), and removes direct application-role access on `aac_events`.
4. It locks `shaac_fixture_baseline` and the pre-existing Cron snapshot `public.shaac_fixture_cron_baseline` down to owner-only access, revokes their privileges from application/test roles, and enables RLS on them before provenance is recorded.
5. It removes default `PUBLIC` function `EXECUTE`, revokes execution from `anon`, `service_role` and the three `shaac_test_*` roles, revokes internal/trigger-function execution from `authenticated`, and grants `authenticated` execution only on the reviewed baseline/lifecycle RPC allowlist (plus `is_admin()` for policy evaluation).
6. It verifies **effective** privileges using `has_table_privilege()` and `has_function_privilege()` (which catch PUBLIC/inherited access) and checks `aclexplode()` for remaining `PUBLIC` ACL grants. It also requires each synthetic table to have **exactly one** policy: permissive (`polpermissive`), `FOR ALL`, scoped solely to `authenticated`, with deparsed `USING` and `WITH CHECK` expressions matching only a bare call to `public.is_admin()` (so `OR true` or additional policies are rejected). It verifies that every SECURITY DEFINER harness function has an explicit search path whose first entry is `pg_catalog`, with no `pg_temp` or `$user` entry, and that application roles lack `CREATE` on `public`.

Admin, staff and unauthorised-user scenarios are preserved: the reviewed RPCs run as SECURITY DEFINER owner, and the test doubles continue to use `shaac.test_role` for their synthetic admin/staff/unauthorised decisions. The `authenticated` direct-`UPDATE` test runs with admin context so the RLS policy admits the row and the lifecycle status guard still rejects the update; `service_role` retains the narrow `SELECT, UPDATE` ACL needed for its separate bypass-RLS test.

## What the fixture tests and remaining security differences

The fixture creates synthetic `aac_events` and `event_registrations` tables and test-double versions of the legacy RPCs. The lifecycle migrations are then applied unchanged. The SQL assertions exercise lifecycle state transitions, audit rows, private transaction markers, status-transition guards, authorization boundaries and rollback behavior. The concurrency script launches separate `psql` processes for capacity and duplicate-registration races.

This verifies migration and selected database contracts against PostgreSQL 17 and Supabase Auth/Cron objects. The following production differences are **unverified or intentionally approximated** and must not be reported as production equivalence:

- **RLS is enabled but not `FORCE`d.** This matches the supplied baseline script. `postgres` (table owner) bypasses RLS, and a `service_role` role with `BYPASSRLS` also bypasses it. The harness verifies the RLS/policy/ACL catalog and guard outcomes, not a production dump's exact live `relforcerls` or role attributes.
- **Synthetic role model.** `shaac.test_role` is a session GUC read by test doubles, not Supabase JWT role claims, `get_my_role()`, membership in application roles, or a production authorization table. The NOLOGIN `shaac_test_*` roles exist to test role provenance and DROP ROLE dependencies; application assertions mainly execute as `postgres` after setting the GUC.
- **Baseline function bodies and catalog.** Baseline RPCs are test doubles, not verified production definitions. `is_admin()` itself is a GUC-based test double. Only the 14-argument `upsert_event` fixture-level definition is compared after migration; production preservation still requires a separately captured, read-only production `pg_get_functiondef()` and ACL snapshot.
- **Baseline schema is incomplete.** `residents`, all other deployed tables/policies, Edge Functions, browser clients, Data API exposure and production data are absent. RLS policies are verified structurally, not against the full deployed policy inventory or cross-tenant production data.
- **Direct DML ACLs are narrowed for testability.** `service_role` and `authenticated` retain `SELECT, UPDATE` on `event_registrations` solely so direct-update guard tests exercise the trigger rather than failing early on table ACL. Production column privileges, inherited role memberships, grants to other roles, and live `search_path`/`rolconfig` settings are not proven equivalent.
- **Migration history and project attestation.** Direct `psql` execution bypasses Supabase CLI's history tracking, and SQL cannot independently attest the Supabase project ref. Live production migration history and the pg_cron setup migration record must be inspected separately.

## Preparation

Install `psql` (PostgreSQL 17 client), Python 3, Bash and `awk`. From the repository root:

```bash
chmod +x tests/lifecycle/{supabase_connection.sh,run_supabase.sh,concurrency_supabase.sh,cron_supabase.sh,cron_preflight_supabase.sh}
export SHAAC_TEST_PROJECT_REF=gcceqxblhmhwoxpitpgi
export SHAAC_TEST_DATABASE_URL='postgresql://postgres:<PASSWORD>@db.gcceqxblhmhwoxpitpgi.supabase.co:5432/postgres?sslmode=verify-full'
```

Supply the password through a protected shell environment or `.pgpass`; do not paste it into logs or commit it. Keep the URI quoted. Do not add a pooler host or change `sslmode`.

Verify connection identity without changing the database:

```bash
source tests/lifecycle/supabase_connection.sh
shaac_connection_check
```

## Negative Cron predicate checks

Run before the main harness, while the migration job name is absent:

```bash
tests/lifecycle/cron_preflight_supabase.sh
```

Each invalid configuration (schedule, command, active flag, username) is isolated in its own transaction using a temporary relation. It never inserts, updates or deletes a real pg_cron job.

**Limitation:** this tests the rejection predicate, not the complete migration. The unchanged foundation migration owns its `BEGIN`/`COMMIT`, so an outer rollback wrapper cannot contain it, and pg_cron sequences do not roll back.

## Run

The harness requires real pg_cron to be installed and usable. It does not enable extensions or alter PostgreSQL settings. Before the worker test, the runner now requires `current_setting('cron.log_run', true) = 'on'` and `cron.job_run_details`; it fails closed rather than trusting a job row or unlogged execution. It also creates and locks a pre-migration `shaac_fixture_cron_baseline` snapshot for `advanced_assertions.sql`.

```bash
tests/lifecycle/run_supabase.sh
```

The runner records the three test roles' OIDs/attributes/memberships only after baseline lockdown and effective-privilege verification, then records the exact Cron `jobid` and verifies its full configuration. The worker test requires a `succeeded` row in `cron.job_run_details` for that exact job ID. A job row without a successful worker record is not a pass.

If pg_cron's worker is disabled or run logging is off, the harness fails/blocks; enabling pg_cron, changing `cron.log_run`, or changing worker settings requires separate explicit approval and is never done by this harness.

## Cleanup (two phases; never use single-transaction mode)

Run only after inspection and explicit approval to remove test objects. **Do not use `psql -1` or `--single-transaction`**, which would merge Phase 1's `COMMIT` with destructive cleanup. `supabase_connection.sh` uses ordinary `psql`, and `supabase_cleanup.sql` sets `ON_ERROR_STOP` and contains explicit transaction boundaries.

```bash
source tests/lifecycle/supabase_connection.sh
shaac_connection_check
shaac_psql -f tests/lifecycle/supabase_cleanup.sql
```

What the file does, in order:

1. **Phase 1 — transaction 1:** verifies database/role/version, Cron run logging and `cron.job_run_details`, relation/function/schema ownership, exact role provenance, and exact Cron identity (`jobid` matching `shaac_cron_jobid` plus jobname, schedule, trimmed command, `active=true`, `username=current_user`, and `database=current_database()`). It calls `cron.unschedule(jobid)` only for that verified ID, checks it is gone, and executes `COMMIT`.
2. **Worker gate — separate autocommit statement after Phase 1:** checks `cron.log_run` is still on and fails if `cron.job_run_details` contains a row for the recorded `jobid` whose status is anything other than terminal `succeeded`/`failed` (explicitly including `starting`, `connecting`, `running`, `sending`, and NULL/unknown states). It also checks `pg_stat_activity` for any still-present lifecycle pg_cron worker backend (regardless of reported backend state). If worker state cannot be established, it fails closed; nothing destructive runs. Stale `running`/`starting` log rows or lingering worker backends require manual investigation, not deletion of run logs.
3. **Phase 2 — separate transaction 2:** only after the worker gate passes, starts `BEGIN`, rechecks that the job did not reappear and no worker/run activity returned, and drops only verified harness objects in dependency order with default `RESTRICT` semantics (no `CASCADE`). It conditionally drops the two fixture policies (`"Admins have full access"`) before dropping `public.is_admin()`, then drops the locked snapshot/baseline tables, private schema (only when empty of unexpected relations/functions) and provenance-verified test roles last. Missing objects from partial failure are tolerated.

Cleanup never drops native Supabase schemas (`auth`, `cron`, `public`, `storage`, etc.), never drops or alters extensions (including `pg_cron`), never touches pre-existing Cron jobs, and never touches the Membership project.

### Migration history is separate from physical cleanup

`supabase_cleanup.sql` never inserts, updates or deletes migration-history rows. Its final block is read-only and only prints an advisory notice/warning. Physical cleanup and migration-history repair are separate operations requiring separate review.

Before considering any CLI repair, run this **read-only** query through the verified SHAAC-Test connection. It deliberately searches by **both** migration name and version so mismatched names/versions are visible, and also displays the pg_cron setup record for verification:

```sql
SELECT version, name
FROM supabase_migrations.schema_migrations
WHERE name IN ('event_lifecycle_foundation', 'registration_status_update_guard')
   OR version IN ('20261227121517', '20261227121532', '20261227120936')
ORDER BY version;
```

The actual previously recorded SHAAC-Test remote pairs supplied by the technical reviewer are:

- `('20261227121517', 'event_lifecycle_foundation')`
- `('20261227121532', 'registration_status_update_guard')`

The separate pg_cron setup migration record is version **`20261227120936`** and must remain untouched, along with every unrelated migration record. Repository filenames use prefixes `20261225090000` and `20261225100000`, but those filename prefixes are **not** the existing remote history versions to repair. The current runner applies SQL directly with `psql` and neither creates nor removes history records, so always inspect the live rows rather than assuming whether they exist.

If either lifecycle name appears under another version, or either target version appears with another name, stop: do not recommend or run repair. Also compare with `supabase migration list --remote` while linked to SHAAC-Test. Never mark a version `applied` when its objects were physically removed.

Only if the exact SHAAC-Test version/name pairs above are verified and their history repair is separately approved, run `supabase link --project-ref gcceqxblhmhwoxpitpgi` (never Membership), re-verify the remote migration list, and run per verified lifecycle version:

```bash
# Confirm linkage and that neither repair targets 20261227120936 or unrelated rows.
supabase migration list --remote
supabase migration repair --status reverted 20261227121517 --remote
supabase migration repair --status reverted 20261227121532 --remote
supabase migration list --remote
```

Run these separately from `supabase_cleanup.sql` and only after physical cleanup has committed. Do **not** run `supabase db push`, do not bulk-delete migration rows, and do not use date ranges or wildcard predicates. Version `20261227120936` (the pg_cron setup record) and every other non-lifecycle history record must remain untouched.

## Status reporting

Report each result separately as PASSED, FAILED, BLOCKED or NOT EXECUTED. Static SQL/shell validation is not a runtime PostgreSQL or Supabase test. Do not execute `tests/lifecycle/teardown.sql` against Supabase.
