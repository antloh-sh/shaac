# Local lifecycle verification harness

## Safety boundary

This package is for an independently controlled local PostgreSQL database only. It refuses URLs whose host is not localhost/127.0.0.1 or whose database name does not begin with shaac_lifecycle_test_. It never connects to Supabase and does not create a Supabase branch or database.

Create an empty local database yourself, for example:

```sh
createdb shaac_lifecycle_test_local
export SHAAC_TEST_DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:5432/shaac_lifecycle_test_local'
bash tests/lifecycle/run.sh
```

The local PostgreSQL server must support PL/pgSQL and pgcrypto/gen_random_uuid. The fixture supplies a local mock cron.job table and cron.schedule function; it does not install or run pg_cron.

## Package contents

- fixture.sql: schema-contract fixture using the inspected deployed event/registration column and function signatures, synthetic role helpers and a test-only 14-argument upsert_event baseline.
- assertions.sql: checks event INSERT audit, lifecycle publication, registration INSERT guard, duplicate prevention, cancellation, re-registration after cancellation, detail update, Cron job properties and unchanged 14-argument upsert function definition.
- advanced_assertions.sql: forces an audit failure to verify transaction rollback and marker cleanup; checks timestamp synchronization/rejection, scheduler completion and attribution, scheduler EXECUTE permissions and preservation of pre-existing synthetic Cron rows.
- concurrency.sh: opens two independent psql sessions to contend for the final seat; expects one Registered and one Waitlisted.
- teardown.sql: resets fixture schemas. Use only in the disposable database.

The fixture's RPC bodies are deliberately small test doubles, not copies of the complete deployed SECURITY DEFINER implementations. They preserve the observed signatures and the relevant lock/insert/cancel/detail-update semantics. The fixture is not a full production schema export. The migration itself and all fixture SQL must be reviewed against the target PostgreSQL/Supabase version before execution.

## What this does not yet execute

The harness does not yet implement all 60 rows in tests/event_lifecycle_test_plan.md. In particular, forced audit-trigger rollback, marker-consumption failure injection, RLS/ACL matrix, every lifecycle transition edge, Cron conflict variants, deadline exact-boundary cases, scheduler role invocation, and all registration validation branches still require dedicated cases. Separate-session concurrency is included for capacity only; duplicate concurrency should be added in a follow-up.

No PostgreSQL runtime is available in the current work environment, so none of these scripts has been executed here. Do not interpret a checked-in harness as a passing test report.
