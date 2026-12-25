# AAC Staff Portal

Internal single-page web app for Active Ageing Centre (AAC) staff: member lookup, event registration, activity reporting, and data imports. Hosted on GitHub Pages, backed by Supabase (Postgres, Auth, Edge Functions).

**Live app:** https://antloh-sh.github.io/shaac/

---

## Contents

1. [Features by role](#features-by-role)
2. [Using the app](#using-the-app)
3. [Access control and sign-in](#access-control-and-sign-in)
4. [Repository layout](#repository-layout)
5. [Supabase backend](#supabase-backend)
6. [Security model](#security-model)
7. [Operations runbook](#operations-runbook)
8. [Tests](#tests)
9. [Dependencies](#dependencies)
10. [Known limitations and open items](#known-limitations-and-open-items)

---

## Features by role

Tabs appear in this order:

| Tab | Staff | Admin | Purpose |
| :--- | :---: | :---: | :--- |
| Search | yes | yes | Look up members; view NOK, household and activity history |
| Registration | yes | yes | Register residents for events; manage the registration list |
| Events | - | yes | Create, edit and remove events |
| Reports | - | yes | Activity reports, attendance report, inactive members |
| Members | - | yes | Upload member and family CSV files; replace the residents list |
| Activities | - | yes | Transform and upload activity attendance data |

Roles live in `profiles.role` (`admin` or `staff`). Hidden tabs are a convenience only; every admin function is also enforced in the database (see [Security model](#security-model)).

Every signed-in user also sees a **Last Data Sync** bar above the tabs: the date of the last member import, and the date of the most recent activity on record.

---

## Using the app

### Member Search (all users)

- Search by name, alias, NRIC or phone number. Minimum 2 characters, maximum 100.
- A search must match **5 members or fewer**. Broader searches return "Too many results" and ask you to refine.
- Each result card shows name (and alias), a red **Terminated** label where applicable, gender, date of birth, NRIC, phone, address, and whether the member lives within the service boundary.
- Buttons on each card (click again to collapse):
  - **NOK** - next-of-kin contacts.
  - **Household** - other members sharing the same household ID, with gender, age, date of birth and phone. Terminated members are flagged. The button and a count badge appear only when there are other household members.
  - **Activities** - every activity the member has attended, latest first (scrolls after about 5 rows).

### Event Registration (staff and admin)

The tab has two sub-tabs.

**New Registration**

1. Choose an event. The panel shows date, time, venue, capacity, whether registration is closed or when it closes (Singapore time), whether the event is open to all or limited to people inside the service boundary, and any note. Tick **Include past events** to view or export an event that has taken place (registering for it is not possible).
2. Search the **residents list** by name, NRIC or phone (2 to 100 characters, at most 5 matches). Results open in a pop-up. Tap a person, or press **Select**, to fill the form. Close the pop-up with the X, a tap outside it, or Escape; the form is left as it was.
3. **Household members.** If the person shares a household ID with others, they appear under the card with tick boxes. Tick the ones to register together with the person you select. Members who are already registered or waitlisted, and members with no date of birth, cannot be ticked. A household of more than 12 people is not listed.
4. Check or edit the form: NRIC, full name, date of birth (age is worked out from it), gender, contact number, postal code, dietary requirement (Regular, Halal, Vegetarian, Others) and comments. Dietary and comments apply to everyone registered together; each household member keeps their own name, date of birth, phone and postal code.
5. Press **Register**.

What the form checks:
- **NRIC.** A number picked from the search is trusted. A number typed by hand must pass the NRIC/FIN checksum (S, T, F, G and M series), otherwise registration is blocked with "Invalid NRIC checksum". An empty NRIC gets "NRIC is required".
- **Date of birth** is required. Some residents have none on record; staff type it in.
- **In-boundary-only events.** If the person is, or may be, outside the service boundary, a yellow warning appears. It does not block registration. It also appears for hand-typed people and whenever the postal code is changed from the one on record.
- **Registration closed.** If the closing time has passed, the page asks whether to register anyway.
- **Capacity.** Registering several people at once asks for confirmation if the event would go over capacity; some will then be waitlisted.

What happens next:
- One person: "<Name> registered." or "<Name> added to the waitlist."
- Several people: one summary, for example "Registered: A. Added to the waitlist: B. Skipped (already registered): C."
- A person already registered for the event gets a prompt to **View**, **Update details** or **Cancel registration**.
- After registering, the page opens the **Registrations** sub-tab.

**Registrations**

Shows the chosen event's list: Registered, then Waitlisted (with queue position), then Cancelled. Each card shows status, membership status, a household mark (🏠), the outside-boundary chip, contact, dietary and comments. Staff and admins can **Edit** or **Cancel** (a reason is required). Admins can **Promote** a waitlisted person, even if the event is full (the page warns). **Export as CSV** downloads the list.

Waitlist rule: while anyone is waitlisted, new sign-ups join the end of the queue, even if a seat has been freed. An admin promotes people from the waitlist in order.

### Events (admin)

Create and edit events with description, date, start and end time, venue, "Suitable for" tick boxes, a note, capacity (1 to 998, or Unlimited), **Who can attend** (Open to all, or Within service boundary only) and an optional **Registration closes at** time in Singapore time. **Remove** hides an event from the lists; its registrations are kept. The "Suitable for" choices are the constant `EVENT_SUITABLE_FOR` near the top of the Events code in `index.html`.

### Reports (admin)

The Reports tab has three sub-tabs. Month pickers keep the end month on or after the start month. Browsers without a native month picker (Firefox desktop) get Month and Year dropdowns instead.

**Activity Reports** - choose a report and a month range, then Execute Query. Scalar results show as a large number; tabular results show as a table with **Export as CSV**. Reports are defined in `reports.json`:

| Report ID | Display name |
| :--- | :--- |
| `get_gui_session_count` | GUI Session Count |
| `get_gui_activity_breakdown` | GUI Activity List |
| `get_gui_unique_member_count_in_boundary` | GUI Unique Members (In Boundary, Age 60+) |
| `count_robust_members_activity` | Engaged Robust Seniors (In Boundary, 60+, CFS 1-3, 2+ sessions) |
| `count_frail_members_activity` | Engaged Frail Seniors (In Boundary, 60+, CFS 4 and 5, 6+ sessions) |
| `members_cfs_678_activity` | Engaged CFS 6~8 Seniors (In Boundary, 60+, CFS 6, 7 and 8, 2+ sessions) |
| `list_active_seniors_without_cfs` | Active Seniors without CFS (In Boundary, 60+, 1+ sessions) |
| `get_all_cfs_breakdown` | Activity Session Count and CFS Averages (all members) |
| `get_member_activity_summary` | Member Activity Summary (In Boundary, 60+) |

**Attendance** - pick one activity (list loaded from the data), a month range, and optionally "In-boundary members only". Output: name, NRIC, phone and number of sessions in the range, sorted by sessions. Includes Joined members and Terminated members who attended (flagged "Terminated"). Export as CSV sits above the table.

**Inactive** - members with no activity since a cutoff:
- **Since start of current FY** (financial year runs 1 April to 31 March), or
- **Enter number of months** (1 or more) counted back from today.

Optional in-boundary filter. Joined members only. Output: name, NRIC, phone, last activity date (**Never** if the member has no attendance on record), and total sessions. Sorted longest-inactive first, never-attended at the top. CSV export available. (See the open item about the total sessions column.)

### Members sync (admin)

Upload either or both files, then Upload and Sync. Each file is parsed in the browser, validated, and sent to the database.

| File | Source columns used | Behaviour |
| :--- | :--- | :--- |
| AACMemberDetails CSV | `RegistrationDocumentNumber`, `FullNameNative`, `ToAddressAs`, `DateOfBirth`, `Gender`, `Phone`, `ResidesWithinServiceBoundaryStr`, `FullAddress`, `CurrentMembershipStatus` | Upsert by NRIC through a staging table. Membership status comes from this file. |
| FamilyMembersListing CSV | `Patient_NRIC_Fin_Passport_No___`, `Family_Member_Name__`, `Relationship____To_follow_ILTC_Master_List_`, `Home_Phone`, `Mobile_Phone` | For every member present in the file, existing family rows are replaced by the new list. |

### Residents list (admin, Members tab)

The residents list feeds Event Registration search. It is a separate section at the bottom of the Members tab with its own **Replace Residents List** button, so a routine member sync cannot wipe it by accident.

Choose the `DataListing-AACMembership` CSV and press the button. The page reads the file, shows a confirmation with counts, and only then replaces the list. Registrations for past events are not affected.

How the list is built:
1. **From the CSV:** people whose `MembershipStatus` is Pending, Withdrawn or Terminated.
2. **From the member records (`aac_member_details`):** every Joined member. If a person is in both, the member record wins. Joined rows in the CSV are ignored.

CSV rules:
- Required columns: `NRIC`, `MembershipStatus`, and a name column. The name is read from `FullName`; `NativeName` is only a fallback, because it is blank on almost every row.
- Optional columns: `DOB` (DD-Mon-YYYY), `Gender`, `HomePhone`, `MobilePhone`, `PersonAddressPostalCode`, `PersonAddressBlockNo`, `PersonAddressStoreyUnit`, `PersonAddressStreetName`, `ResidesWithinServiceBoundary` (Yes/No).
- Only an NRIC and a name are compulsory per row. A missing or unreadable date of birth is stored as empty.
- The export has one row per next-of-kin line, so people appear more than once; the page keeps one entry per NRIC (the last row wins).
- Rows with a blank or unrecognised status are skipped.

Household IDs: for CSV people, the page's database function builds the address from block, street, unit and postal code and runs the existing `fn_generate_household_id`, so a Pending person at the same flat as a Joined member gets the same household ID. A person whose address has no block number or no postal code gets no household ID. Joined members keep the household ID already stored on their member record.

After the import the page shows a summary that stays on screen: how many people came from the CSV and from the member records, how many have a household ID, what was skipped, which Joined people in the CSV were not imported (not Joined in the member records), and how many people have no date of birth.

The residents list is a snapshot. After a monthly member sync, re-import the residents list so that new Joined members and household changes show up.

### Activities ETL (admin)

Select three files and click Transform and Sync. Everything is transformed in the browser; only the final rows are sent to the database.

1. **Activity Master** (`.xlsx`) - needs `Activity` (or `ActivityDisplay`), `GUI` and `AAP` columns.
2. **CPR file** (`.xlsx`) - header row located automatically (`UIN / NRIC`, `CFS (1-9)`).
3. **Attendance** (`.csv`) - raw export; only rows with `Attendance = 1` are used.

Rules applied:
- Activities whose `AAP` is not "Yes" in the Activity Master are excluded.
- `GUI` "Yes..." becomes `true`.
- Activity name is cut to its first line; dates `DD-Mon-YYYY` become `YYYY-MM-DD`.
- CFS is joined from the CPR file by NRIC.
- Rows with a missing NRIC or an unparseable date are skipped and counted.
- Upserts run in batches of 500 with progress, keyed on date + activity + NRIC, so re-uploading the same file is safe.
- The result message reports rows upserted and rows skipped by reason (absent, non-AAP, missing NRIC, bad date).

### Weekly birthday email (automatic)

A Supabase Edge Function (`birthday-notifier`) emails the admin a list of **Joined** members with birthdays in the next 30 days: name, birthday, age they are turning, days away, and service-boundary status. It is triggered by a `pg_cron` job (`weekly-birthday-notifier`, originally Mondays 09:00 Singapore time; check `cron.job` for the live schedule) and sends through Resend. No email is sent when there are no birthdays.

---

## Access control and sign-in

- **Accounts are invite-only.** Public sign-up and anonymous sign-ins are switched off in Supabase.
- **New staff** receive an invitation email. The link opens the app and forces a **Set New Password** screen before anything else loads. The gate is `profiles.has_set_password`; the app treats anything other than an explicit `true` as "not set up yet".
- New accounts default to the `staff` role. Admins are promoted manually (see runbook). A database trigger blocks anyone from changing a `role` from inside the app; dashboard and SQL Editor edits still work.
- **Forgot Password** sends a reset link back to the app.
- **Sessions** use `sessionStorage` (closing the tab signs you out) and auto-logout after **15 minutes** of inactivity.
- Sign-in attempts are rate limited in Supabase Auth (5 requests per 5 minutes per IP).
- Password rules in the app: 6 to 72 characters. The show/hide toggle re-hides itself after 5 seconds.

---

## Repository layout

| Path | Description |
| :--- | :--- |
| `index.html` | App page markup and tab/panel structure; loads the CSS and classic JavaScript modules |
| `auth-config.js` | Supabase client setup (project URL and publishable key), session storage, idle timer and sign-out |
| `css/styles.css` | Application styles |
| `js/auth.js` | Sign-in, password setup/reset, session and authentication flow |
| `js/core.js` | Shared state, utilities, common UI helpers and member data helpers |
| `js/events-registration.js` | Event registration, registration list and related workflows |
| `js/reports.js` | Activity, attendance and inactive-member reports and CSV exports |
| `js/members-sync.js` | Member and family data import/synchronisation |
| `js/activities-etl.js` | Activity master, CPR and attendance transformation and import |
| `js/member-search.js` | Member search and member detail panels |
| `js/residents-import.js` | Residents CSV parsing, confirmation summary and import RPC workflow |
| `js/init.js` | Shared initialisation and startup wiring |
| `reports.json` | Report definitions shown in the Activity Reports dropdown |
| `event_registration.sql` | Legacy re-runnable Events and Registration SQL script; not assumed to be the deployed database baseline |
| `supabase/migrations/` | Forward-only, versioned database migrations (production migration-history baseline must be reconciled before use) |
| `docs/EVENT_LIFECYCLE_MIGRATION.md` | Stage 2B-1 lifecycle migration scope, safety notes and deployment checklist |
| `tests/event_lifecycle_test_plan.md` | Stage 2B-1 lifecycle SQL acceptance plan |
| `tests/` | Automated SQL and simulated-browser checks, with setup notes in `tests/README.md` |
| `README.md` | This file |

The app is plain HTML, CSS and JavaScript; there is no build step or bundler. JavaScript is split into classic browser scripts, loaded in dependency order by `index.html`. Keep the script references and their order in sync with the files in `js/`.

Deployment: GitHub Pages deploys from the `main` branch. Develop on a focused branch created from `main`, test and review the branch changes, then open a pull request to merge approved changes into `main`. Confirm the GitHub Pages workflow triggered by the update to `main` succeeds, then perform a live smoke test against the deployed app.

The repository is public, so it must never contain secrets, real member data or CSV exports. `auth-config.js` contains only the project URL and the **publishable** key, which is designed to be public. The service-role key must never be committed; it lives only in Supabase (Edge Function secrets and the cron job).

---

## Supabase backend

Everything below lives in Supabase. The Events and Registration part is defined in `event_registration.sql`; the older parts were built directly in Supabase, so keep your own migration notes for them.

### Main tables

| Table | Purpose |
| :--- | :--- |
| `aac_member_details` | Members (NRIC primary key, including `householdid` and `currentmembershipstatus`) |
| `aac_member_details_staging` | Truncated and refilled on each member import |
| `family_members_listing` (+ `_staging`) | Next-of-kin records, linked to members by NRIC |
| `activities` | Attendance rows; unique on activity date + activity name + NRIC |
| `profiles` | One row per user: `role`, `username`, `has_set_password` |
| `sync_metadata` | Last-sync dates shown in the sync bar (written only by the import functions) |
| `residents` | Searchable list for Event Registration: NRIC, name, optional date of birth, contact, address, `membershipstatus`, `resideswithinserviceboundary`, `householdid`. Rebuilt by `import_residents` |
| `aac_events` | Events: date, times, venue, suitable-for, note, capacity (999 = unlimited), `in_boundary_only`, `registration_closes_at`, `is_deleted` |
| `event_registrations` | One row per registration: person details, `status` (Registered, Waitlisted, Cancelled), cancellation reason, `outside_boundary`, `membershipstatus` and `householdid` as they were when registering. Cancelled rows are kept |

### Functions the front end calls

| Function | Who can call it |
| :--- | :--- |
| `search_members_generic`, `get_member_nok` | Signed-in staff and admins (runs with the caller's RLS) |
| `get_household_members`, `get_member_activities`, `get_sync_metadata` | Signed-in staff and admins |
| `search_residents_for_event`, `get_household_members_for_registration`, `get_active_events`, `register_for_event`, `update_event_registration`, `cancel_event_registration`, `get_event_registrations`, `export_event_registrations` | Staff and admins (checked inside the function) |
| `promote_waitlisted_member`, `upsert_event`, `soft_delete_event`, `import_residents` | Admin only |
| Reports in `reports.json`, `get_activity_names`, `get_activity_attendance_report`, `get_inactive_members` | Admin only |
| `import_and_merge_members`, `import_and_merge_family`, `import_and_merge_activity` | Admin only |
| `get_upcoming_birthdays` | Admin, or the service role (used by the Edge Function) |

Helpers: `is_admin()`, `is_staff_or_admin()`, `get_my_role()`, `get_user_role()`, `nric_in_service_boundary()` and `safe_to_date()` (internal, not callable from the app), `fn_generate_household_id()` (existing, reused by the residents import), and trigger functions `handle_new_user` (creates a `staff` profile for every new user), `prevent_role_escalation` and `events_set_updated_at`.

### How the service boundary and membership status are decided for a registration

Both are worked out by the database when someone is registered and stored on the registration, so a later re-import does not rewrite history.

- **Outside boundary:** the resident's own flag wins (the member record's flag for Joined members, the CSV's Yes/No for others). A resident with no flag counts as inside. A person not on the residents list uses their member record. A person on neither is recorded as outside.
- **Membership status:** the residents list first, then the member records, otherwise "Not on record".

### Auth settings (Supabase dashboard)

- Authentication > Sign In / Providers: **Allow new users to sign up = off**, **Allow anonymous sign-ins = off**.
- Authentication > URL Configuration: **Site URL** and the redirect list must be `https://antloh-sh.github.io/shaac/`. Invite and reset links go to the Site URL; if it points elsewhere, users land on the wrong page.
- The built-in email sender is rate limited (about 2 emails per hour on the free plan). Invite people one at a time, or configure custom SMTP.

---

## Security model

The browser is never trusted. Hiding a tab does not protect data; the database does.

- **Admin functions check the caller's role themselves** (`IF NOT is_admin() THEN RAISE EXCEPTION ...`), so calling them from the browser console as a staff user fails.
- **No anonymous access.** `EXECUTE` is revoked from `PUBLIC` and `anon` on every data function. `REVOKE ... FROM anon` alone is not enough, because `anon` inherits `PUBLIC`.
- **Row Level Security** is enabled on the data tables. Staff have read-only access to member and next-of-kin tables.
- **Events and registration tables are locked to admins.** Staff reach `residents`, `aac_events` and `event_registrations` only through functions that check the role. This keeps the 5-result resident search a real limit, and stops staff from changing a registration's status directly (for example, skipping the waitlist or the admin-only promote).
- **Nothing is deleted.** Events are hidden with `is_deleted`, registrations are marked Cancelled, and the API cannot `DELETE` or `TRUNCATE` the events tables. The one exception is the residents list, which `import_residents` replaces in a single all-or-nothing step.
- **Role changes** from inside the app are blocked by the `prevent_role_escalation` trigger.
- **XSS defence.** All database values are escaped (`sanitise()`) before being written into the page.
- **CSV export defence.** Cells that start like a spreadsheet formula are neutralised in the registration export.
- **Supply chain.** Third-party scripts are pinned to exact versions with Subresource Integrity hashes.
- **Sessions** are per-tab and expire after 15 minutes idle.

Accepted by design:
- The publishable key is public. Its safety rests on the database rules above.
- Staff can see next-of-kin contacts (they need them from the search card) and, through household lookup, the other residents at a searched person's address.
- `has_set_password` is writable by the signed-in user, because the app sets it after the password is saved. It is a usability gate, not a security boundary.
- Supabase's linter reports "security definer function executable by authenticated" for the functions above. These are expected: each one checks the caller's role inside the function.

---

## Operations runbook

**Deploy a change**
1. Develop on a focused branch created from `main`. Keep changes focused and test/review the branch diff before merging.
2. If the change requires SQL, apply and verify the database change in the appropriate environment before publishing frontend code. Do not make production database changes without approval.
3. Commit all changed files on the branch, including `index.html`, `css/styles.css` and/or the relevant `js/*.js` modules. The app has no build step; GitHub Pages deploys from `main`.
4. Open a pull request into `main`, complete review, and merge only after approval.
5. Confirm the GitHub Pages workflow triggered by the merge to `main` completes successfully, then perform a live smoke test on the app. A successful Pages deployment confirms publication, not that every app workflow has been tested.

**Invite a new staff member**
1. Supabase > Authentication > Users > Invite user.
2. They click the link, set a password, and land in the app as `staff`.
3. To make them an admin: Table Editor > `profiles` > set `role` to `admin`.

**Monthly data refresh**
1. Members tab: upload the member and family CSVs.
2. Members tab, Residents list: replace the residents list with the latest `DataListing-AACMembership` CSV, and read the summary.
3. Activities tab: upload the Activity Master, CPR and attendance files.
4. Confirm the Last Data Sync bar shows the new dates.

**Run an event**
1. Events tab: create the event (capacity, who can attend, closing time if any).
2. Registration tab: choose the event, search residents, register.
3. Registrations sub-tab: review the list, promote from the waitlist (admin), then **Export as CSV** for the attendance sheet. Past events stay viewable under "Include past events".

**Set up the Events and Registration module (first time, or after changes)**
1. In the SQL Editor, run `event_registration.sql`. It stops with a clear message if `fn_generate_household_id` is missing.
2. Publish the matching `index.html`.
3. Replace the residents list (Members tab).

**Add a report**
1. Create the function with parameters `(start_date date, end_date date)`.
2. Put the admin check as its first statement.
3. Revoke access from `PUBLIC` and `anon`, grant to `authenticated`:
   `REVOKE EXECUTE ON FUNCTION f(date, date) FROM PUBLIC, anon; GRANT EXECUTE ON FUNCTION f(date, date) TO authenticated;`
4. Add an entry to `reports.json` (`id` must equal the function name). A scalar result shows as a big number; a table result shows as a table with CSV export.
5. In functions that use `RETURNS TABLE`, qualify column names with a table alias to avoid "column reference is ambiguous" errors.

**Change a function's inputs or outputs**
Adding a parameter or changing a return type creates a second version of the function (or fails). `DROP FUNCTION IF EXISTS` the old version first, re-grant access afterwards, and re-run the checks. Two versions side by side make calls ambiguous.

**Update a CDN library**
Change to a new exact version, generate its SRI hash (for example at srihash.org), and update both the URL and the `integrity` attribute. A mismatched hash blocks the script and breaks sign-in.

**Check who has access**
```sql
SELECT u.email, u.invited_at, u.last_sign_in_at, p.role, p.has_set_password
FROM auth.users u LEFT JOIN public.profiles p ON p.id = u.id
ORDER BY u.created_at DESC;
```

**Troubleshooting**
- *Sign-in button does nothing:* open the browser console; usually a script failed to load (wrong integrity hash) or the file has a syntax error.
- *Report shows 0 or "Access denied":* check the signed-in user is `admin` and the function's privileges.
- *Invite or reset link opens the wrong page:* check the Site URL and redirect list.
- *Birthday email missing:* check Edge Functions > `birthday-notifier` > Logs for a 200.
- *Residents search finds nobody, or finds an old list:* replace the residents list.
- *A resident cannot be registered ("Invalid NRIC format"):* their ID is not an NRIC or FIN (one person in the current file has a different kind of ID). Register them from the source system, or correct the ID there.
- *Household tick boxes missing:* the person has no household ID (incomplete address), or the residents list has not been replaced since the household feature was added.

---

## Tests

`tests/` contains SQL smoke checks (run against a scratch Postgres) and a simulated-browser UI suite (jsdom with mocked Supabase). See `tests/README.md` for setup, coverage and known portability limitations. The current scripts contain machine-specific paths and depend on a real residents CSV that must remain outside the public repository; they are not yet portable as-is to a clean Windows environment. Do not treat the UI suite as passed unless it has actually been run successfully. Always finish with a manual browser smoke test.

---

## Dependencies

| Library | Version | Use |
| :--- | :--- | :--- |
| `@supabase/supabase-js` | 2.80.0 | Auth, queries, RPC calls |
| PapaParse | 5.3.2 | CSV parsing |
| SheetJS (`xlsx`) | 0.18.5 | Excel parsing for the Activities ETL |

All three load from a CDN with pinned versions and SRI hashes.

---

## Known limitations and open items

- **No Content-Security-Policy.** GitHub Pages cannot set custom response headers. Output escaping and pinned scripts are the mitigations.
- **The residents list is a snapshot.** It reflects the member records and the CSV as of the last import.
- **Registration closing time is only checked by the page.** The database accepts late registrations, so staff can override after the confirmation prompt.
- **Typed postal codes are not looked up.** The boundary warning follows the person's own record; a hand-typed person is treated as "unknown".
- **Joined people in the CSV who are not Joined in the member records** are not on the residents list (for example people with no date of birth, which member records require). The import summary counts them.
- **Households with an incomplete address** (no block number or postal code) cannot be grouped.
- **Large households** (more than 12 people sharing an ID) are not listed, so one search cannot reveal a whole building.
- **Inactive report, "Total Sessions" column.** It counts sessions on or after the cutoff date. Members listed have no activity since the cutoff, so it is always 0 for them. What this column should show is still to be decided.
- **The 5-result search cap on members is a usability limit, not a privacy control.** Staff can read the member tables through RLS.
- **Free-tier projects can be paused after a period of inactivity.** The scheduled job helps keep the project active but is not a guarantee.
