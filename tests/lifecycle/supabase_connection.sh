#!/usr/bin/env bash
# Shared fail-closed connection guard. Never prints the connection URI.
# SHAAC_TEST_PROJECT_REF is a caller-supplied configuration assertion, not
# independent server-side project identity evidence. The fixed hostname check
# binds the connection target to the configured SHAAC-Test endpoint; TLS
# verify-full validates the certificate chain and that certificate hostname.
set -euo pipefail

shaac_connection_check() {
  : "${SHAAC_TEST_PROJECT_REF:?Set SHAAC_TEST_PROJECT_REF}"
  : "${SHAAC_TEST_DATABASE_URL:?Set SHAAC_TEST_DATABASE_URL to the direct postgres connection URI}"
  [[ "$SHAAC_TEST_PROJECT_REF" == "gcceqxblhmhwoxpitpgi" ]] || {
    echo "Refusing: project ref is not the approved SHAAC-Test project." >&2; return 2;
  }

  local parsed
  parsed="$(python3 - "$SHAAC_TEST_DATABASE_URL" <<'PY'
import sys
from urllib.parse import urlsplit, parse_qs, unquote
u=urlsplit(sys.argv[1])
q=parse_qs(u.query)
if u.scheme not in ("postgres", "postgresql"):
    raise SystemExit(2)
print("\t".join([u.hostname or "", (u.path or "").lstrip("/"),
                 unquote(u.username or ""), q.get("sslmode", [""])[0]]))
PY
)" || { echo "Refusing: invalid PostgreSQL URI." >&2; return 2; }

  local host db user sslmode
  IFS=$'\t' read -r host db user sslmode <<<"$parsed"
  [[ "$host" == "db.gcceqxblhmhwoxpitpgi.supabase.co" ]] || {
    echo "Refusing: connection hostname does not identify SHAAC-Test." >&2; return 2;
  }
  [[ "$db" == "postgres" && "$user" == "postgres" ]] || {
    echo "Refusing: expected database=postgres and role=postgres." >&2; return 2;
  }
  [[ "$sslmode" == "verify-full" ]] || {
    echo "Refusing: sslmode=verify-full is mandatory; no TLS downgrade is allowed." >&2; return 2;
  }

  # The project-ref environment variable is not returned by PostgreSQL and is
  # not independent proof of project identity. The configured ref is checked
  # against the fixed Supabase hostname above. sslmode=verify-full makes libpq
  # validate the server certificate chain and hostname against the URI host.
  # Server-side SQL independently checks database, role, PostgreSQL major and
  # that this backend connection is using SSL; it cannot independently attest
  # the Supabase project ref. This is a direct connection, never a fallback.
  local facts
  facts="$(psql "$SHAAC_TEST_DATABASE_URL" -X -A -t -v ON_ERROR_STOP=1 -c \
    "SELECT current_database() || '|' || current_user || '|' ||
            current_setting('server_version_num') || '|' ||
            COALESCE((SELECT ssl::text FROM pg_stat_ssl WHERE pid=pg_backend_pid()),'false');")"
  [[ "$facts" == postgres\|postgres\|17[0-9][0-9][0-9][0-9]\|true ]] || {
    echo "Refusing: server identity/version/TLS verification failed." >&2; return 2;
  }
}

shaac_psql() {
  shaac_connection_check
  psql "$SHAAC_TEST_DATABASE_URL" -X -v ON_ERROR_STOP=1 "$@"
}
