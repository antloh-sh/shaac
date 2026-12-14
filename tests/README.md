# Tests

Automated checks for the AAC Staff Portal. Run them before publishing any change.

| File | What it is | Result when everything is healthy |
| :--- | :--- | :--- |
| `sql_smoke.py` | Builds a scratch Postgres, loads `stub.sql`, applies `event_registration.sql` (twice, to prove it can be re-run), then checks the Events and Registration module: permissions, the residents import, household IDs, events, registrations, exports | `41/41 SQL smoke checks passed` |
| `stub.sql` | A stand-in for the Supabase parts the module depends on: the `anon` / `authenticated` roles, `auth.uid()`, `profiles`, `is_admin()`, `get_my_role()`, the real shape of `aac_member_details`, and a copy of `fn_generate_household_id`. All names and NRICs in it are made up | n/a |
| `ui_test.js` | Loads the real `index.html` into a simulated browser (jsdom) with a mocked Supabase, then clicks through both roles: tabs, pop-up, household tick boxes, bulk registration, warnings and confirms, the Events form, the residents import, the export | `113/113 UI checks passed` |

## What they do not cover

- A real browser, real phones, or the real layout (for example the six tabs wrapping on a narrow screen).
- The real Supabase: PostgREST behaviour, real default grants, real data.
- The older parts of the portal (Search, Reports, Members sync, Activities ETL). They are only checked for not breaking the page.

Always finish a change with a short manual check in a real browser.

## Setup

- Python 3 with `pip install pgserver` (a self-contained Postgres for tests).
- Node 18 or newer, then `npm install jsdom papaparse singapore-nric`.

## Current state: the scripts still contain paths from the machine they were built on

These are the paths to change, or to recreate on your machine, before the scripts will run elsewhere. Making them portable is the first task in `HANDOVER.md`.

| File | Line | Path in the script | Meaning |
| :--- | :--- | :--- | :--- |
| `sql_smoke.py` | 2 | `/usr/local/lib/python3.*/dist-packages/pgserver/pginstall/bin/psql` | where `pgserver` put its `psql` program |
| `sql_smoke.py` | 3 | `/mnt/user-data/outputs/.work/` | folder holding `stub.sql`; the script also writes two temporary SQL files there |
| `sql_smoke.py` | 3 | `/mnt/user-data/outputs/event_registration.sql` | the migration under test |
| `sql_smoke.py` | 84 | `/mnt/user-data/uploads/DataListing-AACMembership.csv` | the real residents CSV (see below) |
| `ui_test.js` | 1, 5, 319, 357 | `/tmp/t/node_modules/...` | where `jsdom`, `papaparse` and `singapore-nric` were installed |
| `ui_test.js` | 3 | `/mnt/user-data/outputs/index.html` | the page under test (can be overridden with the `PAGE` environment variable) |
| `ui_test.js` | 320 | `/mnt/user-data/uploads/DataListing-AACMembership.csv` | the real residents CSV (see below) |

## The real CSV

Both scripts also run the real `DataListing-AACMembership.csv` through the import, to check numbers at full scale. **That file holds real people's NRICs. It must never be committed or pasted anywhere.** Keep it outside the repository and add `*.csv` to `.gitignore`. Until the scripts can skip these checks when the file is absent, they stop with an error if it is missing.

## Running

From a folder where the paths above resolve:

```
python3 sql_smoke.py
node ui_test.js
```

To try a modified page without replacing `index.html`: `PAGE=/path/to/copy.html node ui_test.js`.

## Keeping them honest

- Every change adds or adjusts tests for what it changes.
- A test that cannot fail proves nothing. When adding a check, break the behaviour on purpose in a throwaway copy of the page (for example with `PAGE=`) and confirm the check fails.
- The page tests depend on element ids in `index.html`. Renaming an id means updating the tests in the same change.
