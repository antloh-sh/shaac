# SHAAC Stage 2B-2 — Supabase-specific lifecycle harness

## Scope and safety

This harness targets only the dedicated **SHAAC-Test** project:

- Project ref: `gcceqxblhmhwoxpitpgi`
- Direct host: `db.gcceqxblhmhwoxpitpgi.supabase.co`
- Database/role: `postgres` / `postgres`
- PostgreSQL: 17.x
- TLS: `sslmode=verify-full`

The project-ref environment variable is checked against the fixed expected value, and the URI hostname is separately required to be the fixed SHAAC-Test database hostname. The environment variable is caller-supplied configuration; it is **not** independent server-side evidence of project identity. `sslmode=verify-full` makes libpq validate the server certificate chain and confirm that the certificate hostname matches the hostname in the URI. Server-side SQL independently verifies the connected database, role, PostgreSQL major version and SSL use, but PostgreSQL does not independently attest the Supabase project ref. The script does not use a pooler or fallback connection. Never set the URL to Membership (`qesgfxwgbggjyvngftee`).

The existing local `fixture.sql`, `run.sh`, `concurrency.sh`, `cron_preflight_negative.sh`, `teardown.sql`, and both lifecycle migrations remain unchanged. The Supabase runner derives a temporary fixture from the local fixture by removing only the mock `auth` and `cron` block. It uses the real Supabase `auth.uid()`, `auth.jwt()`, and real pg_cron catalog/functions.

## What the fixture tests

The fixture creates synthetic `aac_events` and `event_registrations` tables and test-double versions of the legacy RPCs. The lifecycle migrations are then applied unchanged. The SQL assertions exercise lifecycle state transitions, audit rows, private transaction markers, status-transition guards, authorization boundaries and rollback behavior. The concurrency script launches separate `psql` processes, hence separate PostgreSQL sessions, for capacity and duplicate-registration races.

This verifies the migration and selected database contracts against PostgreSQL 17 and Supabase-provided Auth/Cron objects. It does **not** prove:
- correctness of the full deployed SHAAC application RPC bodies (the fixture's baseline RPC bodies are test doubles);
- all 60 acceptance scenarios, browser behavior, Edge Functions, Data API exposure or frontend integration;
- production data compatibility, load/concurrent-user capacity, or production operational readiness;
- pg_cron worker execution merely because a `cron.job` row exists.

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

Each of the four invalid configurations (schedule, command, active flag, username) is isolated in its own transaction and temporary relation shaped from the real `cron.job` columns. The test checks the same four mismatch dimensions as the migration, rolls back to a savepoint, verifies the temporary conflicting row is absent, then uses a new connection to verify the real `cron.job` catalog has no row with that name. It never inserts, updates or deletes a real pg_cron job.

**Important limitation:** this tests the rejection predicate and transaction cleanup, not the complete migration. The foundation migration has its own explicit `BEGIN` and `COMMIT`. PostgreSQL warns when `BEGIN` is issued inside an active transaction; the migration's `COMMIT` then commits that active transaction. An outer transaction cannot safely wrap the unchanged migration and later roll it back. Also, pg_cron allocates `jobid` through `nextval('cron.jobid_seq')`, and PostgreSQL does not roll sequence advancement back. For those reasons the predicate test uses a temporary relation rather than mutating `cron.job`. Full migration-negative tests for the four invalid existing-job cases therefore require a separate disposable database/project (or a migration refactor, which is out of scope and prohibited here). Do not claim those full migration-negative tests passed.

## Run

The harness requires real pg_cron to be installed and usable. It does not enable extensions or alter PostgreSQL settings.

```bash
tests/lifecycle/run_supabase.sh
```

The runner applies the two unchanged migrations and records the three test roles' OIDs and security-relevant attributes in `shaac_fixture_baseline`, as well as the exact migration-created Cron job ID. Cleanup compares the current role identities and attributes with that recorded snapshot before dropping any test role; missing or changed provenance causes cleanup to stop. Cleanup also requires the Cron job ID provenance and will not unschedule a name-only match. It then runs the SQL assertions, separate-session concurrency checks and a real worker check. The worker check requires a `succeeded` row in `cron.job_run_details` for the exact migration-created job. A job row without a successful worker record is not a pass.

If the project has pg_cron installed but its worker is disabled, the worker test will fail/timeout. Enabling pg_cron or changing worker settings requires separate explicit approval; this harness does neither.

## Cleanup

After inspection and approval to remove the test objects:

```bash
source tests/lifecycle/supabase_connection.sh
shaac_connection_check
shaac_psql -f tests/lifecycle/supabase_cleanup.sql
```

Cleanup checks the exact database/role/version and ownership of the known relations/functions/schema before destructive statements. It removes the exact expected Cron job only when its name, schedule, command, active flag and username match. It drops triggers before their functions, dependent audit/marker tables before fixture parent tables, and the private schema last. No `CASCADE` is used. PostgreSQL's default `RESTRICT` behavior makes unexpected dependencies abort cleanup rather than remove them. Role drops occur last, only after each role's OID and recorded attributes have matched the baseline exactly; PostgreSQL also refuses a role drop when unexpected dependencies remain.

The cleanup script is designed to be rerunnable after partial test failure: missing harness objects are tolerated; an object with an unexpected owner, an unsuitable Cron row, or an unexpected dependency causes a safe stop. It never drops `auth`, `cron`, `public`, extensions, Supabase-managed roles, or unrelated objects.

## Status reporting

Report each result separately as PASSED, FAILED, BLOCKED or NOT EXECUTED. Do not label a static inspection as a runtime test. Do not execute `tests/lifecycle/teardown.sql` against Supabase.
