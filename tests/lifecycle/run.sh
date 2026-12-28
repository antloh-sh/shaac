#!/usr/bin/env bash
set -euo pipefail
: "${SHAAC_TEST_DATABASE_URL:?Set SHAAC_TEST_DATABASE_URL to a local shaac_lifecycle_test_* database}"
URL="$SHAAC_TEST_DATABASE_URL"
case "$URL" in postgresql://*@localhost/*|postgresql://*@127.0.0.1/*) ;; *) echo "Refusing non-local database URL" >&2; exit 2;; esac
DB="${URL%%\?*}"; DB="${DB##*/}"
case "$DB" in shaac_lifecycle_test_*) ;; *) echo "Database name must begin shaac_lifecycle_test_" >&2; exit 2;; esac
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/tests/lifecycle/fixture.sql"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/supabase/migrations/20261225090000_event_lifecycle_foundation.sql"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/supabase/migrations/20261225100000_registration_status_update_guard.sql"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/tests/lifecycle/assertions.sql"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/tests/lifecycle/registration_status_assertions.sql"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/supabase/migrations/20261228120000_terminal_event_content_edit.sql"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/tests/lifecycle/terminal_event_edit_assertions.sql"
psql "$URL" -v ON_ERROR_STOP=1 -f "$ROOT/tests/lifecycle/advanced_assertions.sql"
"$ROOT/tests/lifecycle/concurrency.sh"
echo "PASS: local schema-contract assertions and separate-session concurrency test completed."
echo "NOTE: This harness is not a full production dump and does not certify all 60 acceptance scenarios."
