import pgserver, tempfile, pathlib, subprocess, sys, json, time, re, glob
psql_bin = glob.glob('/usr/local/lib/python3.*/dist-packages/pgserver/pginstall/bin/psql')[0]
W = '/mnt/user-data/outputs/.work/'; SQL = '/mnt/user-data/outputs/event_registration.sql'
A='00000000-0000-0000-0000-0000000000aa'; S='00000000-0000-0000-0000-0000000000bb'; N='00000000-0000-0000-0000-0000000000cc'
uri = pgserver.get_server(pathlib.Path(tempfile.mkdtemp())).get_uri()
def run_file(p):
    r = subprocess.run([psql_bin, uri,'-X','-q','-v','ON_ERROR_STOP=1','-f',p],capture_output=True,text=True); return r.returncode, r.stderr.strip()
def sql(role, uid, stmt, full=False):
    pre = (f"SET ROLE {role}; " if role else "") + (f"SELECT set_config('request.jwt.claim.sub','{uid}',false); " if uid else "")
    r = subprocess.run([psql_bin, uri,'-X','-A','-t','-q','-c', pre+stmt], capture_output=True, text=True)
    lines = [l for l in r.stdout.strip().splitlines() if l.strip()]
    return (r.returncode, r.stdout if full else (lines[-1] if lines else ''), r.stderr.strip())
su = lambda s_: sql(None, None, s_)[1]
res = []
def chk(n, c, x=''): res.append(bool(c)); print(('PASS  ' if c else 'FAIL  ') + n + (('   <- ' + str(x)[:160]) if (not c and x) else ''))
js = lambda o: (json.loads(o) if o.startswith('{') else {})
assert run_file(W+'stub.sql')[0] == 0
rc,e = run_file(SQL);  chk('delivered SQL runs cleanly', rc==0, e)
rc,e = run_file(SQL);  chk('...and is re-runnable', rc==0, e)
TOM = "(now() AT TIME ZONE 'Asia/Singapore')::date + 1"
fns = "'is_staff_or_admin','import_residents','search_residents_for_event','get_active_events','upsert_event','soft_delete_event','register_for_event','update_event_registration','cancel_event_registration','promote_waitlisted_member','get_event_registrations','export_event_registrations','get_household_members_for_registration'"
chk('anon can execute none of the 13 functions; signed-in users all 13', su(f"SELECT count(*) FROM pg_proc p WHERE pronamespace='public'::regnamespace AND proname IN ({fns}) AND has_function_privilege('anon', p.oid, 'EXECUTE')")=='0' and su(f"SELECT count(*) FROM pg_proc p WHERE pronamespace='public'::regnamespace AND proname IN ({fns}) AND has_function_privilege('authenticated', p.oid, 'EXECUTE')")=='13')
chk('only one upsert_event overload exists', su("SELECT count(*) FROM pg_proc WHERE proname='upsert_event'")=='1')
chk('internal helpers are not callable by signed-in users', all(sql('authenticated', S, f"SELECT public.{h}")[0]!=0 for h in ["safe_to_date('01-Jan-2000')", "nric_in_service_boundary('S1111111A')"]))

# ----- import: CSV Pending/Withdrawn/Terminated + Joined from member records -----
PAY = """$j$[
 {"resideswithinserviceboundary":"Yes","membershipstatus":"Joined","nric":"s1111111a","fullnamenative":"JOINED MEMBER (CSV copy - ignored)","dateofbirth":"01-May-1950"},
 {"resideswithinserviceboundary":"No","membershipstatus":"Pending","nric":"S2222222B","fullnamenative":"PENDING PERSON","dateofbirth":"1948-02-02","gender":"Female","mobilephone":"92222222","postalcode":"222222","blockno":"12","streetname":"ANG MO KIO AVE 3","storeyunit":"#05-123"},
 {"membershipstatus":"Withdrawn","nric":"S3333333C","fullnamenative":"DUP FIRST","dateofbirth":"03-Mar-1945"},
 {"resideswithinserviceboundary":"","membershipstatus":"Withdrawn","nric":"S3333333C","fullnamenative":"DUP LAST","dateofbirth":"03-Mar-1945","mobilephone":"93333333"},
 {"membershipstatus":"Pending","nric":"S4444444D","fullnamenative":"NO DOB"},
 {"membershipstatus":"Pending","nric":"S5050505K","fullnamenative":"IMPOSSIBLE DATE","dateofbirth":"31-Feb-1950"},
 {"resideswithinserviceboundary":"No","membershipstatus":"Pending","nric":"S6666666F","fullnamenative":"CONFLICT (CSV)","dateofbirth":"1952-02-02","postalcode":"222222","blockno":"12","streetname":"ANG MO KIO AVE 3","storeyunit":"05-123"},
 {"membershipstatus":"","nric":"S7070707G","fullnamenative":"BLANK STATUS","dateofbirth":"01-Jan-1950"},
 {"membershipstatus":"Joined","nric":"S8080808H","fullnamenative":"JOINED NOT IN MEMBERS","dateofbirth":"01-Jan-1950"},
 {"resideswithinserviceboundary":"No","membershipstatus":"Terminated","nric":"S9090909J","fullnamenative":"TERMINATED PERSON","dateofbirth":"09-Sep-1949","postalcode":"555555","blockno":"5","streetname":"X ROAD"},
 {"membershipstatus":"Pending","nric":"","fullnamenative":"NO NRIC","dateofbirth":"01-Jan-1950"}
]$j$::jsonb"""
chk('staff / anon cannot import', sql('authenticated',S,f"SELECT public.import_residents({PAY})")[0]!=0 and sql('anon',None,f"SELECT public.import_residents({PAY})")[0]!=0)
rc,msg,err = sql('authenticated', A, f"SELECT public.import_residents({PAY})", full=True); chk('admin import succeeds', rc==0, err)
chk('8 residents (6 from CSV + 3 Joined members - 1 overlap)', su("SELECT count(*) FROM public.residents")=='8')
for part in ['6 people (Pending / Withdrawn / Terminated), 3 with a household ID, 3 without one', '3 Joined members (3 with a household ID); 1 CSV people were replaced', '1 rows without an NRIC or name, 1 with another status; 1 repeated rows merged', 'Not imported: 1 Joined people', 'People with no date of birth: 2.']:
    chk('summary line: ' + part[:48], part in msg, msg)
chk('status/flag per person; member record wins for Joined', su("SELECT string_agg(nric||'='||membershipstatus||'/'||coalesce(resideswithinserviceboundary::text,'NULL'), ',' ORDER BY nric) FROM public.residents")=='S1111111A=Joined/true,S1313131Y=Joined/false,S2222222B=Pending/false,S3333333C=Withdrawn/NULL,S4444444D=Pending/NULL,S5050505K=Pending/NULL,S6666666F=Joined/true,S9090909J=Terminated/false')
chk('DOB optional: missing and impossible dates import as NULL', su("SELECT count(*) FROM public.residents WHERE nric IN ('S4444444D','S5050505K') AND dateofbirth IS NULL")=='2')
chk('Pending person at the same flat as a Joined member shares the SAME household ID', su("SELECT string_agg(DISTINCT householdid, ',') FROM public.residents WHERE nric IN ('S2222222B','S6666666F')")=='222222_12_05-123')
chk('no address -> no household ID (not a hash)', su("SELECT count(*) FROM public.residents WHERE nric IN ('S3333333C','S4444444D','S5050505K') AND householdid IS NULL")=='3')
chk('phones split into home / mobile', su("SELECT homephone||'|'||mobilephone FROM public.residents WHERE nric='S1313131Y'")=='69999999|98888888')
chk('empty / all-invalid imports refused and nothing wiped', sql('authenticated',A,"SELECT public.import_residents('[]'::jsonb)")[0]!=0 and sql('authenticated',A,"""SELECT public.import_residents($j$[{"nric":"","fullnamenative":"x"}]$j$::jsonb)""")[0]!=0 and su("SELECT count(*) FROM public.residents")=='8')

# ----- household RPC -----
HH = '222222_12_05-123'
chk('search results carry householdid', sql('authenticated',S,"SELECT householdid FROM public.search_residents_for_event('S2222222B')")[1]==HH)
chk('household RPC lists members with status + boundary flag', sql('authenticated',S,f"SELECT string_agg(nric||':'||membershipstatus||':'||is_in_boundary::text, ',' ORDER BY nric) FROM public.get_household_members_for_registration('{HH}')")[1]=='S2222222B:Pending:false,S6666666F:Joined:true')
chk('blank / NULL / unknown household -> nobody', all(sql('authenticated',S,f"SELECT count(*) FROM public.get_household_members_for_registration({x})")[1]=='0' for x in ["''","NULL","'NOPE'"]))
chk('household RPC denied to anon and to users with no role', sql('anon',None,f"SELECT * FROM public.get_household_members_for_registration('{HH}')")[0]!=0 and 'Access denied' in sql('authenticated',N,f"SELECT * FROM public.get_household_members_for_registration('{HH}')")[2])
su("INSERT INTO public.residents (nric, fullnamenative, householdid) SELECT 'S90000'||lpad(g::text,2,'0')||'Z','CROWD '||g,'BIG_HH' FROM generate_series(1,13) g")
chk('a household of more than 12 is refused', 'too many to list' in sql('authenticated',S,"SELECT * FROM public.get_household_members_for_registration('BIG_HH')")[2]); su("DELETE FROM public.residents WHERE householdid='BIG_HH'")

# ----- events: new fields -----
rc,E,e = sql('authenticated',A,f"SELECT public.upsert_event(NULL,'Boundary Event',{TOM},'10:00','11:00','Hall',NULL,NULL,5,true,'2026-12-31 10:30:00+08')"); chk('create an in-boundary-only event with a closing time', rc==0, e)
chk('get_active_events returns the flag and the closing time', sql('authenticated',S,"SELECT in_boundary_only::text||'|'||to_char(registration_closes_at AT TIME ZONE 'Asia/Singapore','YYYY-MM-DD HH24:MI') FROM public.get_active_events() WHERE description='Boundary Event'")[1]=='true|2026-12-31 10:30')
rc,E2,e = sql('authenticated',A,f"SELECT public.upsert_event(NULL,'Old Style',{TOM},'10:00','11:00','Hall',NULL,NULL,2)")
chk('an event created with the old 9 arguments defaults to open-to-all / no closing time', sql('authenticated',S,"SELECT in_boundary_only::text||'|'||coalesce(registration_closes_at::text,'NULL') FROM public.get_active_events() WHERE description='Old Style'")[1]=='false|NULL')
rc,E3,e = sql('authenticated',A,f"SELECT public.upsert_event(NULL,'Closed Event',{TOM},'10:00','11:00','Hall',NULL,NULL,5,false,'2020-01-01 00:00:00+08')")

# ----- registration: snapshots, boundary, late registration, export -----
reg = lambda uid, ev, nric, name, dob='1950-01-01': sql('authenticated', uid, f"SELECT public.register_for_event('{ev}','{nric}','{name}','{dob}','Male','9{nric[1:8]}','111111','Regular',NULL)")
rc,o,e = reg(S,E,'S2222222B','PENDING PERSON','1948-02-02'); r=js(o)
chk('out-of-boundary resident CAN register for an in-boundary-only event (flag only informs)', rc==0 and r.get('outside_boundary') is True and r.get('membershipstatus')=='Pending', o+e)
chk('registration stores the household snapshot', su(f"SELECT householdid FROM public.event_registrations WHERE id='{r.get('id')}'")==HH)
rc,o,e = reg(S,E,'S5555555E','MANUAL PERSON'); chk('manual entry: outside boundary, household NULL, status "Not on record"', js(o).get('outside_boundary') is True and js(o).get('membershipstatus')=='Not on record' and su(f"SELECT coalesce(householdid,'NULL') FROM public.event_registrations WHERE id='{js(o).get('id')}'")=='NULL', o+e)
rc,o,e = reg(S,E3,'S1111111A','JOINED MEMBER','1950-05-01'); chk('registering AFTER the closing time is accepted by the server', rc==0 and js(o).get('status')=='Registered', o+e)
rc,o,e = reg(S,E,'S2222222B','PENDING PERSON'); chk('duplicate -> DUPLICATE_REGISTRATION', rc!=0 and 'DUPLICATE_REGISTRATION' in e, e)
chk('registrations list + export carry household ID and SGT closing time', sql('authenticated',S,f"SELECT householdid FROM public.get_event_registrations('{E}') WHERE nric='S2222222B'")[1]==HH and sql('authenticated',S,f"SELECT registration_closes_sgt||'|'||household_id FROM public.export_event_registrations('{E}') WHERE nric='S2222222B'")[1]=='31 Dec 2026 10:30|'+HH)
rc,o,e = reg(S,E2,'S1111111A','JOINED MEMBER','1950-05-01'); rc2,o2,e2 = reg(S,E2,'S1313131Y','OUTSIDE MEMBER','1951-03-03'); rc3,o3,e3 = reg(S,E2,'S6666666F','CONFLICT MEMBER','1952-02-02')
chk('capacity 2 + queue rule: 3rd person is waitlisted', js(o3).get('status')=='Waitlisted', o3+e3)
chk('boundary rule per person: member flag false -> outside; member flag true -> inside', js(o2).get('outside_boundary') is True and js(o).get('outside_boundary') is False)
chk('staff cannot write the tables directly', sql('authenticated',S,f"INSERT INTO public.event_registrations (event_id,nric,fullname,dateofbirth) VALUES ('{E}','S9999999H','X','1950-01-01')")[0]!=0 and sql('authenticated',A,"DELETE FROM public.event_registrations")[0]!=0)

# ----- the REAL csv through the page's own parsing rules, with member records emulated from its Joined rows -----
import csv, io
raw = open('/mnt/user-data/uploads/DataListing-AACMembership.csv', encoding='utf-8-sig', newline='').read()
rows = list(csv.DictReader(io.StringIO(raw)))
def dob_iso(v):
    m = re.fullmatch(r'(\d{1,2})-([A-Za-z]{3})-(\d{4})', (v or '').strip())
    if not m: return ''
    mon = ['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'].index(m.group(2).lower())+1
    return f"{m.group(3)}-{mon:02d}-{int(m.group(1)):02d}"
people = {}
for r in rows:
    nr, nm = r['NRIC'].strip().upper(), (r['FullName'].strip() or r['NativeName'].strip())
    if nr and nm: people[nr] = {'membershipstatus': r['MembershipStatus'].strip(), 'nric': nr, 'fullnamenative': nm, 'dateofbirth': dob_iso(r['DOB']), 'gender': r['Gender'].strip(), 'homephone': r['HomePhone'].strip(), 'mobilephone': r['MobilePhone'].strip(), 'postalcode': r['PersonAddressPostalCode'].strip(), 'blockno': r['PersonAddressBlockNo'].strip(), 'storeyunit': r['PersonAddressStoreyUnit'].strip(), 'streetname': r['PersonAddressStreetName'].strip(), 'resideswithinserviceboundary': r['ResidesWithinServiceBoundary'].strip()}
def addr(p):
    parts = [p['blockno'], p['streetname'], ('#'+p['storeyunit'].lstrip('#')) if p['storeyunit'] else '', ('Singapore '+p['postalcode']) if p['postalcode'] else '']
    return ', '.join(x for x in parts if x)
q = lambda s_: s_.replace("'", "''")
su("TRUNCATE public.aac_member_details, public.residents CASCADE")
with open(W+'members_real.sql','w') as fh:
    for p in people.values():
        if p['membershipstatus']=='Joined' and p['dateofbirth']:
            ph = ('(M) '+p['mobilephone']) if p['mobilephone'] else (('(H) '+p['homephone']) if p['homephone'] else None)
            fh.write("INSERT INTO public.aac_member_details (registrationdocumentnumber, fullnamenative, dateofbirth, gender, phone, resideswithinserviceboundarystr, fulladdress, currentmembershipstatus) VALUES ('%s','%s','%s','%s',%s,%s,'%s','Joined');\n" % (q(p['nric']), q(p['fullnamenative']), p['dateofbirth'], q(p['gender'] or 'Unknown'), ("'"+q(ph)+"'") if ph else 'NULL', 'false' if p['resideswithinserviceboundary']=='No' else 'true', q(addr(p) or 'Singapore')))
    fh.write("UPDATE public.aac_member_details SET householdid = public.fn_generate_household_id(fulladdress);\n")
run_file(W+'members_real.sql')
open(W+'import_real.sql','w').write("SELECT public.import_residents($j$"+json.dumps(list(people.values()))+"$j$::jsonb);")
t0=time.time(); r = subprocess.run([psql_bin, uri,'-X','-A','-t','-q','-c', f"SET ROLE authenticated; SELECT set_config('request.jwt.claim.sub','{A}',false);", '-f', W+'import_real.sql'], capture_output=True, text=True)
print(f"      real import: {time.time()-t0:.1f}s\n      " + "\n      ".join(r.stdout.strip().splitlines()[1:]))
chk('REAL FILE: 2,987 residents in total', su("SELECT count(*) FROM public.residents")=='2987', su("SELECT count(*) FROM public.residents"))
chk('REAL FILE: 1,022 Joined (member records) + 1,965 from the CSV', su("SELECT count(*) FILTER (WHERE membershipstatus='Joined')||'/'||count(*) FILTER (WHERE membershipstatus<>'Joined') FROM public.residents")=='1022/1965')
chk('REAL FILE: 198 people flagged outside', su("SELECT count(*) FROM public.residents WHERE resideswithinserviceboundary IS FALSE")=='198')
chk('REAL FILE: 210 Pending people share a household ID with a Joined member', su("SELECT count(*) FROM public.residents p WHERE p.membershipstatus='Pending' AND p.householdid IS NOT NULL AND EXISTS (SELECT 1 FROM public.residents j WHERE j.householdid=p.householdid AND j.membershipstatus='Joined')")=='210')
chk('REAL FILE: no household exceeds the 12-person cap', int(su("SELECT max(c) FROM (SELECT count(*) c FROM public.residents WHERE householdid IS NOT NULL GROUP BY householdid) t"))<=12)
print(f"\n{sum(res)}/{len(res)} SQL smoke checks passed"); sys.exit(0 if all(res) else 1)
