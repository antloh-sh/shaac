function req(name) { try { return require('/tmp/t/node_modules/' + name); } catch (_) { return require(name); } }
const { JSDOM, VirtualConsole } = req('jsdom');
const fs = require('fs');
const path = require('path');
const os = require('os');
const PAGE = process.env.PAGE || '/mnt/user-data/outputs/index.html';
const SYNTHETIC_CSV = `MembershipStatus,NRIC,FullName,NativeName,DOB,Gender,HomePhone,MobilePhone,PersonAddressPostalCode,PersonAddressBlockNo,PersonAddressStoreyUnit,PersonAddressStreetName,ResidesWithinServiceBoundary
Pending,S1111111A,ALPHA,,01-Jan-1950,Male,61234567,91234567,123456,1,01-01,TEST ROAD,Yes
Pending,S2222222B,BETA,,01-May-1952,Female,61234568,91234568,123456,1,01-02,TEST ROAD,Yes
Withdrawn,S3333333C,GAMMA,,03-Mar-1945,Female,,,,,,,,No
Pending,S1111111A,ALPHA UPDATED,,01-Jan-1950,Male,,,,,,,,Yes
Joined,S4444444D,DELTA,,01-Jan-1950,Male,,,,,,,,Yes
Terminated,S5555555E,EPSILON,,01-Jan-1950,Female,,,,,,,,No
Pending,,MISSING NRIC,,01-Jan-1950,Male,,,,,,,,
Pending,S6666666F,,,01-Jan-1950,Male,,,,,,,,
,S7777777G,NO STATUS,,01-Jan-1950,Male,,,,,,,,
`;
const RESIDENTS_CSV = process.env.RESIDENTS_CSV || (fs.existsSync('/mnt/user-data/uploads/DataListing-AACMembership.csv')
  ? '/mnt/user-data/uploads/DataListing-AACMembership.csv' : path.join(os.tmpdir(), 'shaac-synthetic-residents.csv'));
if (!fs.existsSync(RESIDENTS_CSV)) fs.writeFileSync(RESIDENTS_CSV, SYNTHETIC_CSV);
const html = fs.readFileSync(PAGE, 'utf8');
const papaSrc = fs.readFileSync(fs.existsSync('/tmp/t/node_modules/papaparse/papaparse.min.js') ? '/tmp/t/node_modules/papaparse/papaparse.min.js' : require.resolve('papaparse/papaparse.min.js'), 'utf8');
const pageDir = path.dirname(PAGE);
// Collect local scripts in their actual index.html loading order; exclude remote CDN scripts and auth-config.js.
const localScripts = [];
html.replace(/<script[^>]*\ssrc=["']([^"']+)["'][^>]*><\/script>/g, (m, src) => {
  if (/^(https?:)?\/\//.test(src)) return m;            // remote CDN scripts stay excluded
  const clean = src.split(/[?#]/)[0];                     // strip query string / fragment
  if (clean === 'auth-config.js') return m;               // auth stubbed in beforeParse
  const abs = path.resolve(pageDir, clean);
  try { localScripts.push({ clean, code: fs.readFileSync(abs, 'utf8') }); }
  catch (e) { console.error(`HARNESS ERROR: could not load local script "${clean}" from ${abs}: ${e.message}`); process.exit(2); }
  return m;
});
const pageHtml = html.replace(/<script[^>]*\ssrc=[^>]*><\/script>/g, '');
const wait = ms => new Promise(r => setTimeout(r, ms));
const sgDay = off => new Date(Date.now() + off * 86400000).toLocaleDateString('en-CA', { timeZone: 'Asia/Singapore' });
const TOM = sgDay(1), YDAY = sgDay(-1);
const FUTURE = new Date(Date.now() + 5 * 86400000).toISOString(), PAST = new Date(Date.now() - 5 * 86400000).toISOString();
const results = []; const chk = (n, c, x = '') => { results.push(!!c); console.log((c ? 'PASS  ' : 'FAIL  ') + n + (!c && x ? '   <- ' + String(x).slice(0, 220) : '')); };
const ev = (id, o) => ({ id, description: 'Event ' + id[0], event_date: TOM, start_time: '14:00:00', end_time: '16:00:00', venue: 'Hall', suitable_for: null, note: null, max_capacity: 999, registered_count: 0, waitlisted_count: 0, in_boundary_only: false, registration_closes_at: null, ...o });
const EV1   = ev('11111111-1111-1111-1111-111111111111', { description: 'Tea Dance', max_capacity: 2, registered_count: 1, waitlisted_count: 1, suitable_for: ['Robust seniors'], lifecycle_status: 'Open' });
const EV_BND = ev('44444444-4444-4444-4444-444444444444', { description: 'Boundary Event', in_boundary_only: true, registration_closes_at: FUTURE, lifecycle_status: 'Open' });
const EV_CLOSED = ev('55555555-5555-5555-5555-555555555555', { description: 'Closed Event', registration_closes_at: PAST, lifecycle_status: 'Open' });
const EV_UNL = ev('66666666-6666-6666-6666-666666666666', { description: 'Open Day', lifecycle_status: 'Open' });
const EV_PAST = ev('22222222-2222-2222-2222-222222222222', { description: 'Old Outing', event_date: YDAY, registered_count: 5, lifecycle_status: 'Completed' });
const EV_XSS = ev('33333333-3333-3333-3333-333333333333', { description: '<img src=x onerror=alert(1)>', venue: '<b>bold</b>', lifecycle_status: 'Open' });
const EV_DRAFT = ev('77777777-7777-7777-7777-777777777777', { description: 'Draft Workshop', lifecycle_status: 'Draft', registered_count: 0 });
const EV_CLOSED_L = ev('88888888-8888-8888-8888-888888888888', { description: 'Closed Carnival', lifecycle_status: 'Closed', registered_count: 4 });
const EV_COMPLETED_L = ev('99999999-9999-9999-9999-999999999999', { description: 'Completed Lunch', lifecycle_status: 'Completed', registered_count: 8 });
const EV_CANCELLED_L = ev('abababab-abab-abab-abab-abababababab', { description: 'Cancelled Trip', lifecycle_status: 'Cancelled' });
const EV_DELETED_L = ev('cdcdcdcd-cdcd-cdcd-cdcd-cdcdcdcdcdcd', { description: 'Deleted Draft Secret', lifecycle_status: 'Draft', is_deleted: true });
const MGMT_EVENTS = [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS, EV_DRAFT, EV_CLOSED_L, EV_COMPLETED_L, EV_CANCELLED_L, EV_DELETED_L];
const reg = (n, o) => ({ id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa' + n, nric: 'S111111' + n + 'A', fullname: 'Reg ' + n, dateofbirth: '1950-05-01', gender: 'Male', contactnumber: '+65 9123 4567', postalcode: '111111', dietaryrequirement: 'Regular', comments: null, status: 'Registered', cancellation_reason: null, outside_boundary: false, membershipstatus: 'Joined', householdid: null, created_at: '2026-01-01T00:00:00Z', promoted_at: null, waitlist_position: null, ...o });
const R1 = reg(1, { comments: '=HYPERLINK("http://evil")', householdid: '111111_1_LANDED' });
const R2 = reg(2, { status: 'Waitlisted', outside_boundary: true, membershipstatus: 'Not on record', waitlist_position: 1 });
const R3 = reg(3, { status: 'Cancelled', cancellation_reason: 'Unwell' });
const HH1 = '222222_12_05-123';
const PRIMARY = { nric: 'S1234567A', fullnamenative: 'TAN AH KOW', dateofbirth: '1950-05-01', gender: 'Male', homephone: '61234567', mobilephone: '91234567', postalcode: '222222', fulladdress: '12, ANG MO KIO AVE 3, #05-123, Singapore 222222', is_in_boundary: true, membershipstatus: 'Joined', householdid: HH1 };   // bad checksum on purpose
const M_WIFE   = { nric: 'S2222222B', fullnamenative: 'LIM MEI LING', dateofbirth: '1952-02-02', gender: 'Female', mobilephone: '92222222', homephone: null, postalcode: '222222', fulladdress: 'same', is_in_boundary: true, membershipstatus: 'Pending' };
const M_SON    = { nric: 'S5555555E', fullnamenative: 'TAN JUNIOR', dateofbirth: '1980-01-01', gender: 'Male', mobilephone: null, homephone: '63333333', postalcode: '222222', fulladdress: 'same', is_in_boundary: false, membershipstatus: 'Pending' };
const M_NODOB  = { nric: 'S3333333C', fullnamenative: 'NO DOB PERSON', dateofbirth: null, gender: null, mobilephone: null, homephone: null, postalcode: '222222', fulladdress: 'same', is_in_boundary: true, membershipstatus: 'Pending' };
const M_ALREADY = { nric: 'S1111111A', fullnamenative: 'ALREADY REGISTERED', dateofbirth: '1950-05-01', gender: 'Male', mobilephone: null, homephone: null, postalcode: '222222', fulladdress: 'same', is_in_boundary: true, membershipstatus: 'Joined' };
const OUTSIDER = { nric: 'S9999999Z', fullnamenative: 'FAR AWAY', dateofbirth: '1949-09-09', gender: 'Female', mobilephone: '98765432', homephone: null, postalcode: '999999', fulladdress: 'far', is_in_boundary: false, membershipstatus: 'Pending', householdid: null };

function appendClassicScript(doc, code, label) {
  const parent = doc.body || doc.head || doc.documentElement;
  if (!parent) {
    throw new Error(`HARNESS ERROR: no valid parent element available to inject "${label}"`);
  }
  const el = doc.createElement('script');
  el.type = 'text/javascript';
  el.setAttribute('data-source', label);
  el.textContent = code;
  parent.appendChild(el);
}

async function makePage(role) {
  const calls = [], msgs = [], downloads = [], handlers = {}, logs = [], confirms = [];
  const base = { data: null, error: null };
  const rpc = async (name, params) => { calls.push({ name, params }); const h = handlers[name]; return h ? h(params) : { ...base, error: { message: 'no handler: ' + name } }; };
  const supabaseClient = { rpc, auth: { getSession: async () => ({ data: { session: { user: { id: 'u-1' } } }, error: null }), onAuthStateChange: () => {} },
    from: t => t === 'residents' ? { select: async () => ({ count: 10, data: null, error: null }) }
                                  : { select: () => ({ eq: () => ({ single: async () => ({ data: { role, has_set_password: true }, error: null }) }) }) } };
  const EVENTS = [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS];
  Object.assign(handlers, {
    get_sync_metadata: async () => ({ data: [{ key: 'members', last_sync: '2026-01-01' }, { key: 'activities', last_sync: '2026-01-01' }], error: null }),
    get_activity_names: async () => ({ data: [], error: null }),
    get_active_events: async p => ({ data: p.include_past ? [...EVENTS, EV_PAST] : EVENTS, error: null }),
    get_events_for_management: async p => {
      const statuses = p.p_lifecycle_statuses || null;
      const term = String(p.p_search || '').trim().toLowerCase();
      return { data: MGMT_EVENTS.filter(e => !e.is_deleted
        && (role === 'admin' || e.lifecycle_status !== 'Draft')
        && (!statuses || statuses.includes(e.lifecycle_status))
        && (!term || e.description.toLowerCase().includes(term) || String(e.venue || '').toLowerCase().includes(term))), error: null };
    },
    upsert_event_v2: async () => ({ data: '77777777-7777-7777-7777-777777777777', error: null }),
    soft_delete_event: async () => ({ data: null, error: null }),
    get_event_registrations: async () => ({ data: [R1, R2, R3], error: null }),
    search_residents_for_event: async () => ({ data: [PRIMARY], error: null }),
    get_household_members_for_registration: async () => ({ data: [PRIMARY, M_WIFE, M_SON, M_NODOB, M_ALREADY], error: null }),
    register_for_event: async () => ({ data: { id: 'new', status: 'Registered', outside_boundary: false, membershipstatus: 'Joined' }, error: null }),
  });
  const vc = new VirtualConsole(); vc.on('jsdomError', e => logs.push(String(e.message).slice(0, 140)));
  const dom = new JSDOM(pageHtml, { runScripts: 'dangerously', url: 'https://antloh-sh.github.io/shaac/', pretendToBeVisual: true, virtualConsole: vc,
    beforeParse(w) { w.supabaseClient = supabaseClient; w.resetIdleTimer = () => {}; w.signOut = async () => {};
      w.confirm = t => { confirms.push(t); return w.__confirmAnswer !== false; }; w.prompt = () => ''; w.URL.createObjectURL = b => { w.__blob = b; return 'blob:x'; }; w.URL.revokeObjectURL = () => {};
      w.HTMLAnchorElement.prototype.click = function () { downloads.push({ name: this.download }); }; } });
  const w = dom.window;
  appendClassicScript(w.document, papaSrc, 'papaparse.min.js');
  localScripts.forEach(s => appendClassicScript(w.document, s.code, s.clean));
  await wait(700);
  w.showMsg = (text, type) => msgs.push({ text, type });
  const $ = id => w.document.getElementById(id);
  const set = (id, v) => { $(id).value = v; };
  const typeNric = v => { $('reg-nric').value = v; $('reg-nric').dispatchEvent(new w.Event('input', { bubbles: true })); };
  const typePostal = v => { $('reg-postal').value = v; $('reg-postal').dispatchEvent(new w.Event('input', { bubbles: true })); };
  const vis = id => !$(id).classList.contains('hidden');
  const callsOf = n => calls.filter(c => c.name === n);
  const pick = async evObj => { $('register-tab-btn').click(); await wait(120); set('reg-event-select', evObj.id); w.onRegEventChange(); await wait(120); };
  const search = async () => { set('reg-search-input', 'tan'); await w.searchResidentsForEvent(); await wait(120); };
  const readBlob = () => new Promise(res => { const fr = new w.FileReader(); fr.onload = () => res(fr.result); fr.readAsText(w.__blob); });
  return { w, $, set, typeNric, typePostal, vis, calls, callsOf, msgs, handlers, downloads, logs, confirms, wait, pick, search, readBlob, last: () => msgs[msgs.length - 1] || {}, flag: () => w.eval('nricWasAutofilled'), sub: () => w.eval('regActiveSubTab'), pending: () => w.eval('pendingHousehold.length') };
}

(async () => {
  // =============== ROLES, NAV ORDER ===============
  let p = await makePage('admin'), s = await makePage('staff');
  const order = [...p.w.document.querySelectorAll('.tab-nav button')].map(b => b.id.replace('-tab-btn', ''));
  chk('nav order: Search > Registration > Events > Reports > Members > Activities', order.join(',') === 'search,register,events,activity,admin,etl', order.join(','));
  chk('admin sees all six tabs', ['register', 'events', 'activity', 'admin', 'etl'].every(x => p.vis(x + '-tab-btn')));
  chk('staff sees Search + Registration + Events (not admin tabs)', s.vis('register-tab-btn') && s.vis('events-tab-btn') && !['activity', 'admin', 'etl'].some(x => s.vis(x + '-tab-btn')));

  // =============== SUB-TABS ===============
  await p.pick(EV1);
  chk('Registration opens on "New Registration" by default', p.vis('reg-sub-new') && !p.vis('reg-sub-list') && p.sub() === 'reg-sub-new');
  const sharedRegControls = p.$('reg-event-selector-wrap');
  chk('shared event selector, past-events box and event info stay above both sub-tabs', sharedRegControls.contains(p.$('reg-event-select')) && sharedRegControls.contains(p.$('reg-include-past')) && sharedRegControls.contains(p.$('reg-event-info')) && !p.$('reg-sub-new').contains(sharedRegControls) && !p.$('reg-sub-list').contains(sharedRegControls));
  chk('New Registration contains resident search and registration form', p.vis('reg-sub-new') && ['reg-search-input', 'reg-form-box'].every(id => p.$('reg-sub-new').contains(p.$(id))));
  chk('Registrations tab holds: summary, export, list (not the form)', p.$('reg-sub-list').contains(p.$('reg-summary')) && p.$('reg-sub-list').contains(p.$('reg-export-btn')) && p.$('reg-sub-list').contains(p.$('reg-list')) && !p.$('reg-sub-list').contains(p.$('reg-form-box')));
  p.$('reg-sub-list-btn').click();
  chk('switching shows the list with the event name and the 3 registrations', p.vis('reg-sub-list') && !p.vis('reg-sub-new') && /Tea Dance/.test(p.$('reg-list-eventline').textContent) && p.$('reg-list').querySelectorAll('.reg-card').length === 3);
  chk('shared event controls remain visible and enabled on the Registrations sub-tab', p.vis('reg-event-selector-wrap') && p.vis('reg-event-select') && p.vis('reg-include-past') && p.vis('reg-event-info') && !p.$('reg-event-select').disabled && !p.$('reg-include-past').disabled);
  chk('the active sub-tab button is highlighted', p.$('reg-sub-list-btn').style.background === 'rgb(139, 92, 246)' && p.$('reg-sub-new-btn').style.background !== 'rgb(139, 92, 246)');
  p.set('reg-event-select', EV_UNL.id); p.w.onRegEventChange(); await p.wait(80);
  chk('changing the event returns to "New Registration"', p.sub() === 'reg-sub-new' && p.vis('reg-sub-new'));
  let blank = await makePage('admin'); blank.$('register-tab-btn').click(); await blank.wait(100); blank.$('reg-sub-list-btn').click();
  chk('Registrations tab with no event chosen shows a hint, not an empty table', blank.vis('reg-list-empty') && !blank.vis('reg-list-wrap'));

  // =============== SEARCH POP-UP ===============
  await p.pick(EV1);
  p.set('reg-search-input', 'tan'); await p.w.searchResidentsForEvent(); await p.wait(150);
  chk('results found -> pop-up opens with the resident card', p.vis('resident-search-modal') && p.$('resident-modal-list').querySelectorAll('.resident-card').length === 1 && p.$('reg-search-results').innerHTML === '');
  chk('pop-up is a fixed full-screen overlay with a centred card', /modal-overlay/.test(p.$('resident-search-modal').className) && /modal-body/.test(p.$('resident-search-modal').innerHTML));
  p.$('resident-modal-list').querySelector('.modal-body, .resident-card').click();
  chk('clicking inside the pop-up does not close it', p.vis('resident-search-modal'));
  p.set('reg-fullname', 'Typed Before'); 
  p.$('resident-search-modal').querySelector('.modal-close').click();
  chk('X closes the pop-up, clears the list, leaves the form untouched', !p.vis('resident-search-modal') && p.$('resident-modal-list').innerHTML === '' && p.$('reg-fullname').value === 'Typed Before' && p.flag() === false);
  await p.search(); p.$('resident-search-modal').click();
  chk('clicking the backdrop closes it', !p.vis('resident-search-modal') && p.$('resident-modal-list').innerHTML === '');
  await p.search(); p.w.document.dispatchEvent(new p.w.KeyboardEvent('keydown', { key: 'Escape' }));
  chk('Escape closes it', !p.vis('resident-search-modal'));
  p.handlers.search_residents_for_event = async () => ({ data: [], error: null }); await p.search();
  chk('zero results -> no pop-up; inline message instead', !p.vis('resident-search-modal') && /No residents found/.test(p.$('reg-search-results').textContent));
  p.handlers.search_residents_for_event = async () => ({ data: null, error: { message: 'Too many results (7) found. Please refine your search.' } }); await p.search();
  chk('error -> no pop-up; shown inline via the message line', !p.vis('resident-search-modal') && /Too many results \(7\)/.test(p.$('reg-feedback').textContent) && /Too many results/.test(p.last().text), p.$('reg-feedback').textContent);
  p.handlers.search_residents_for_event = async () => ({ data: [PRIMARY], error: null });

  // =============== HOUSEHOLD CHECKBOXES ===============
  await p.search();
  chk('household looked up by the result\'s household ID', p.callsOf('get_household_members_for_registration').some(c => c.params.p_householdid === HH1));
  const cbs = [...p.w.document.querySelectorAll('#hh-0 .hh-cb')];
  chk('household members listed with tick boxes (the person themselves is not repeated)', cbs.length === 4 && !cbs.some(c => c.value === 'S1234567A'));
  chk('all unticked by default', cbs.every(c => !c.checked));
  const hhText = p.$('hh-0').textContent;
  chk('each row shows name, NRIC and age', /LIM MEI LING/.test(hhText) && /S2222222B/.test(hhText) && /yrs/.test(hhText));
  chk('out-of-boundary member carries the boundary chip; in-boundary does not', p.$('hh-0').querySelectorAll('.chip-boundary').length === 1);
  const byVal = v => cbs.find(c => c.value === v);
  chk('already-registered member: box disabled + "Registered" chip', byVal('S1111111A').disabled && /Registered/.test(byVal('S1111111A').parentElement.textContent));
  chk('member with no date of birth: box disabled + hint', byVal('S3333333C').disabled && /no date of birth/.test(byVal('S3333333C').parentElement.textContent));
  chk('ticking a box does not select/close the card', (byVal('S2222222B').click(), p.vis('resident-search-modal')));
  byVal('S5555555E').click();
  p.$('rc-0').querySelector('button').click();
  chk('Select with 2 ticked: pop-up closes, form filled for the primary', !p.vis('resident-search-modal') && p.$('reg-nric').value === 'S1234567A' && p.pending() === 2 && p.flag() === true);
  chk('form summary: "Registering 3 members: ... (primary), B, C."', /Registering 3 members: TAN AH KOW \(primary\), LIM MEI LING, TAN JUNIOR\./.test(p.$('reg-multi-summary').textContent), p.$('reg-multi-summary').textContent);
  p.typeNric('S1234567D');
  chk('typing a different NRIC drops the ticked household members', p.pending() === 0 && !p.vis('reg-multi-summary'));

  // =============== MULTI-MEMBER REGISTRATION ===============
  const tickAndSelect = async (...nrics) => { await p.search(); [...p.w.document.querySelectorAll('#hh-0 .hh-cb')].forEach(c => { if (nrics.includes(c.value)) c.click(); }); p.$('rc-0').querySelector('button').click(); };
  p.w.resetRegistrationForm(); await tickAndSelect('S2222222B', 'S5555555E');
  p.set('reg-dietary', 'Halal'); p.set('reg-comments', 'sit together');
  p.w.__confirmAnswer = false; p.confirms.length = 0; const before0 = p.callsOf('register_for_event').length;
  await p.w.submitRegistration();
  chk('bulk over capacity -> confirm with the exact wording (1/2 registered, 3 being added)', p.confirms.length === 1 && p.confirms[0] === 'Adding 3 more registration(s) will exceed the event capacity (1/2). Some will be added to the waitlist. Continue?', p.confirms[0]);
  chk('declining sends nothing and keeps the form', p.callsOf('register_for_event').length === before0 && p.$('reg-nric').value === 'S1234567A' && p.pending() === 2);
  p.w.__confirmAnswer = true;
  p.handlers.register_for_event = async x => x.p_nric === 'S5555555E' ? { data: null, error: { message: 'DUPLICATE_REGISTRATION', details: R2.id, hint: 'Registered' } }
                                          : { data: { id: 'n', status: x.p_nric === 'S1234567A' ? 'Registered' : 'Waitlisted', outside_boundary: false, membershipstatus: 'Joined' }, error: null };
  await p.w.submitRegistration();
  const rc = p.callsOf('register_for_event').slice(before0);
  chk('3 separate registrations, primary first, in order', rc.length === 3 && rc.map(c => c.params.p_nric).join() === 'S1234567A,S2222222B,S5555555E', rc.map(c => c.params.p_nric).join());
  chk('each member is registered with THEIR OWN details (name, DOB, gender, contact, postal)', rc[1].params.p_fullname === 'LIM MEI LING' && rc[1].params.p_dateofbirth === '1952-02-02' && rc[1].params.p_gender === 'Female' && rc[1].params.p_contactnumber === '92222222' && rc[2].params.p_contactnumber === '63333333', JSON.stringify(rc[1].params));
  chk('dietary + comments from the form are shared by everyone', rc.every(c => c.params.p_dietaryrequirement === 'Halal' && c.params.p_comments === 'sit together'));
  chk('partial-success summary identifies registered / waitlisted / skipped names and uses warning feedback', p.last().text === 'Partial success. Registered: TAN AH KOW. Added to the waitlist: LIM MEI LING. Skipped (already registered): TAN JUNIOR.' && p.last().type === 'warn', p.last().text + ' [' + p.last().type + ']');
  chk('afterwards: form reset, jumped to the Registrations tab, message shown there', p.sub() === 'reg-sub-list' && p.$('reg-nric').value === '' && p.pending() === 0 && /Registered: TAN AH KOW/.test(p.$('reg-list-feedback').textContent));
  chk('the list is refreshed after registering', p.callsOf('get_event_registrations').length >= 3);
  // all fail -> keep the form
  p.$('reg-sub-new-btn').click(); p.w.resetRegistrationForm(); await tickAndSelect('S2222222B');
  p.handlers.register_for_event = async () => ({ data: null, error: { message: 'EVENT_ENDED' } });
  await p.w.submitRegistration();
  chk('if nobody could be registered: error toast, form kept, stays on the same tab', p.last().type === 'error' && /Could not register/.test(p.last().text) && p.$('reg-nric').value === 'S1234567A' && p.sub() === 'reg-sub-new', p.last().text);
  // unlimited event: no capacity prompt
  p.set('reg-event-select', EV_UNL.id); p.w.onRegEventChange(); await p.wait(80); p.w.resetRegistrationForm(); await tickAndSelect('S2222222B', 'S5555555E');
  p.handlers.register_for_event = async x => ({ data: { id: 'n', status: 'Registered' }, error: null }); p.confirms.length = 0;
  await p.w.submitRegistration();
  chk('unlimited event (999): bulk registration needs no capacity confirm', p.confirms.length === 0 && /Registered: TAN AH KOW, LIM MEI LING, TAN JUNIOR\./.test(p.last().text), p.last().text + '|' + p.confirms);

  // =============== SINGLE REGISTRATION (matches item 3) ===============
  await p.pick(EV1); p.w.resetRegistrationForm(); await p.search(); p.$('rc-0').querySelector('button').click();
  p.handlers.register_for_event = async () => ({ data: { id: 'n', status: 'Registered', outside_boundary: true, membershipstatus: 'Pending' }, error: null }); p.confirms.length = 0;
  await p.w.submitRegistration();
  chk('single: toast is just "<Full Name> registered." (no status / boundary suffix)', p.last().text === 'TAN AH KOW registered.' && p.last().type === 'success', p.last().text);
  chk('single: no capacity prompt even though the event is full, and one request only', p.confirms.length === 0 && p.callsOf('register_for_event').slice(-1).length === 1);
  p.w.resetRegistrationForm(); await p.search(); p.$('rc-0').querySelector('button').click();
  p.handlers.register_for_event = async () => ({ data: { id: 'n', status: 'Waitlisted' }, error: null });
  await p.w.submitRegistration();
  chk('single waitlisted: "<Full Name> added to the waitlist."', p.last().text === 'TAN AH KOW added to the waitlist.', p.last().text);
  p.$('reg-sub-new-btn').click(); p.w.resetRegistrationForm(); await p.search(); p.$('rc-0').querySelector('button').click();
  p.handlers.register_for_event = async () => ({ data: null, error: { message: 'DUPLICATE_REGISTRATION', details: R2.id, hint: 'Waitlisted' } });
  await p.w.submitRegistration();
  chk('single duplicate: same prompt as before (View / Update details / Cancel registration)', p.vis('reg-duplicate-panel') && p.$('reg-duplicate-panel').querySelectorAll('button').length === 3 && /already Waitlisted/.test(p.$('reg-duplicate-panel').textContent));
  p.$('reg-duplicate-panel').querySelectorAll('button')[0].click();
  chk('"View" jumps to the Registrations tab and highlights the row', p.sub() === 'reg-sub-list' && p.$('reg-row-' + R2.id).classList.contains('highlight'));
  p.$('reg-sub-new-btn').click(); p.$('reg-duplicate-panel').querySelectorAll('button')[1].click(); await p.wait(60);
  chk('"Update details" fills the form in edit mode on the New Registration tab', p.sub() === 'reg-sub-new' && p.$('reg-nric').readOnly && p.$('reg-submit-btn').textContent === 'Save changes' && p.$('reg-fullname').value === 'Reg 2');
  p.handlers.update_event_registration = async () => ({ data: null, error: null }); p.set('reg-contact', '98765432');
  await p.w.submitRegistration();
  chk('saving an edit calls update_event_registration, refreshes, then shows persistent success feedback on Registrations', (p.callsOf('update_event_registration')[0] || { params: {} }).params.p_reg_id === R2.id && p.sub() === 'reg-sub-list' && p.$('reg-nric').value === '' && p.$('reg-list-feedback').textContent === 'Registration updated.' && p.last().text === 'Registration updated.' && p.last().type === 'success');
  // A successful update followed by a null refresh result must show a stale-list warning.
  p.$('reg-list').querySelector('button[onclick^="startEditRegistration"]').click(); await p.wait(60);
  const updatesBeforeNullRefresh = p.callsOf('update_event_registration').length;
  p.handlers.update_event_registration = async () => ({ data: null, error: null });
  const originalLoadRegistrationEvents = p.w.loadRegistrationEvents;
  p.w.loadRegistrationEvents = async () => null;
  await p.w.submitRegistration();
  chk('successful edit with null refresh result shows stale-list warning, not ordinary success or update failure', p.callsOf('update_event_registration').length === updatesBeforeNullRefresh + 1 && p.sub() === 'reg-sub-list' && p.$('reg-nric').value === '' && p.last().text === 'Registration updated, but the displayed list may be stale. Please refresh the registrations.' && p.last().type === 'warn' && !/Something went wrong|Update failed/i.test(p.last().text));
  p.w.loadRegistrationEvents = originalLoadRegistrationEvents;
  await p.w.loadRegistrationEvents();
  // edit straight from the list
  p.$('reg-list').querySelector('button[onclick^="startEditRegistration"]').click(); await p.wait(60);
  chk('Edit button in the list switches to New Registration and fills the form', p.sub() === 'reg-sub-new' && p.$('reg-nric').readOnly && p.$('reg-nric').value === R1.nric);

  // =============== NRIC RULES (unchanged) ===============
  p.w.resetRegistrationForm(); p.handlers.register_for_event = async () => ({ data: { id: 'n', status: 'Registered' }, error: null });
  await p.search(); p.$('rc-0').querySelector('button').click(); let b = p.callsOf('register_for_event').length;
  await p.w.submitRegistration();
  chk('AUTOFILLED NRIC with a bad checksum is trusted', p.callsOf('register_for_event').length === b + 1 && p.callsOf('register_for_event').slice(-1)[0].params.p_nric === 'S1234567A');
  p.$('reg-sub-new-btn').click(); p.w.resetRegistrationForm(); p.set('reg-fullname', 'Manual'); p.set('reg-dob', '1950-01-01'); p.typeNric('S1234567A'); b = p.callsOf('register_for_event').length;
  await p.w.submitRegistration();
  chk('MANUAL NRIC with a bad checksum is blocked with the exact message', p.callsOf('register_for_event').length === b && p.last().text === 'Invalid NRIC checksum. Please verify the number.' && p.last().type === 'error');
  p.typeNric('s1234567d'); await p.w.submitRegistration();
  chk('MANUAL valid NRIC: allowed and normalised to upper case', p.callsOf('register_for_event').slice(-1)[0].params.p_nric === 'S1234567D');
  p.$('reg-sub-new-btn').click(); p.w.resetRegistrationForm(); p.set('reg-fullname', 'E'); p.set('reg-dob', '1950-01-01'); p.typeNric(''); b = p.callsOf('register_for_event').length;
  await p.w.submitRegistration();
  chk('EMPTY NRIC -> "NRIC is required." (not the checksum error)', p.last().text === 'NRIC is required.' && p.callsOf('register_for_event').length === b);
  await p.search(); p.$('rc-0').querySelector('button').click(); p.typeNric('S1234567A'); b = p.callsOf('register_for_event').length;
  await p.w.submitRegistration();
  chk('autofill, then editing the NRIC, switches validation back on', p.callsOf('register_for_event').length === b && /Invalid NRIC checksum/.test(p.last().text));

  // =============== NULL DATE OF BIRTH (item 5) ===============
  p.w.resetRegistrationForm(); p.handlers.search_residents_for_event = async () => ({ data: [{ ...PRIMARY, nric: 'S4444444D', dateofbirth: null, householdid: null }], error: null });
  await p.search();
  chk('resident with no date of birth: card says "age unknown", not "N/A yrs"', /age unknown/.test(p.$('rc-0').textContent) && !/N\/A/.test(p.$('rc-0').textContent));
  p.$('rc-0').querySelector('button').click();
  chk('...the DOB field is left empty for staff to fill in', p.$('reg-dob').value === '' && p.$('reg-age').value === '');
  b = p.callsOf('register_for_event').length; await p.w.submitRegistration();
  chk('...and registering without it asks for it', /Date of birth is required/.test(p.last().text) && p.callsOf('register_for_event').length === b);
  p.handlers.search_residents_for_event = async () => ({ data: [PRIMARY], error: null });

  // =============== BOUNDARY WARNING (item 7) ===============
  const WARN = '⚠️ This event is for in-boundary residents only. This person appears to live outside the service boundary. You may still register them, but please confirm with the event organiser.';
  await p.pick(EV_BND);
  chk('event panel shows the "In-boundary only" chip', /In-boundary only/.test(p.$('reg-event-info').textContent));
  chk('no warning while the form is empty', !p.vis('reg-boundary-warning'));
  p.handlers.search_residents_for_event = async () => ({ data: [OUTSIDER, { ...PRIMARY, householdid: null }], error: null }); await p.search();
  p.$('rc-0').querySelector('button').click();
  chk('in-boundary-only event + resident OUTSIDE: yellow banner with the exact text', p.vis('reg-boundary-warning') && p.$('reg-boundary-warning').textContent.trim() === WARN, p.$('reg-boundary-warning').textContent);
  p.handlers.register_for_event = async () => ({ data: { id: 'n', status: 'Registered', outside_boundary: true }, error: null }); b = p.callsOf('register_for_event').length;
  await p.w.submitRegistration();
  chk('...but registering is NOT blocked', p.callsOf('register_for_event').length === b + 1 && /FAR AWAY registered\./.test(p.last().text));
  p.$('reg-sub-new-btn').click(); await p.search(); p.$('rc-1').querySelector('button').click();
  chk('resident INSIDE: no banner', !p.vis('reg-boundary-warning'));
  p.typePostal('999999');
  chk('editing the postal code makes the boundary unknown -> banner appears (reactive)', p.vis('reg-boundary-warning'));
  p.typePostal('222222');
  chk('...and typing the original postal code back hides it again', !p.vis('reg-boundary-warning'));
  p.typeNric('S1234567D'); p.set('reg-fullname', 'Typed');
  chk('manual entry (not a known resident): banner shown', p.vis('reg-boundary-warning'));
  await p.pick(EV1); p.typeNric('S1234567D');
  chk('open-to-all event: never a banner', !p.vis('reg-boundary-warning'));
  await p.pick(EV_BND); p.$('reg-sub-list-btn').click();
  p.handlers.get_event_registrations = async () => ({ data: [R1, R2], error: null }); await p.w.loadRegistrations();
  chk('Registrations list: in-boundary-only event adds the "Outside boundary (event is in-boundary only)" chip to out-of-boundary people', /Outside boundary \(event is in-boundary only\)/.test(p.$('reg-row-' + R2.id).textContent) && !/event is in-boundary only/.test(p.$('reg-row-' + R1.id).textContent));
  chk('Registrations list: 🏠 shown for people with a household ID, not for others', p.$('reg-row-' + R1.id).textContent.includes('🏠') && !p.$('reg-row-' + R2.id).textContent.includes('🏠'));
  p.handlers.get_event_registrations = async () => ({ data: [R1, R2, R3], error: null });

  // =============== REGISTRATION CLOSING DATE (item 8) ===============
  await p.pick(EV_BND);
  chk('event panel: future closing date -> "Registration closes ... SGT"', /Registration closes .*SGT/.test(p.$('reg-event-info').textContent), p.$('reg-event-info').textContent);
  await p.pick(EV_CLOSED);
  chk('event panel: past closing date -> "Registration closed on ... SGT"', /Registration closed on .*SGT/.test(p.$('reg-event-info').textContent));
  await p.pick(EV1);
  chk('event panel: no closing date -> "No closing date"', /No closing date/.test(p.$('reg-event-info').textContent));
  await p.pick(EV_CLOSED); p.w.resetRegistrationForm(); p.handlers.search_residents_for_event = async () => ({ data: [PRIMARY], error: null });
  await p.search(); p.$('rc-0').querySelector('button').click();
  p.handlers.register_for_event = async () => ({ data: { id: 'n', status: 'Registered' }, error: null });
  p.w.__confirmAnswer = true; p.confirms.length = 0; b = p.callsOf('register_for_event').length;
  await p.w.submitRegistration();
  chk('closed event: registration is rejected without a bypass prompt or RPC', p.confirms.length === 0 && p.callsOf('register_for_event').length === b && /Registration for this event closed on/.test(p.last().text), p.last().text);
  p.$('reg-sub-new-btn').click(); p.w.resetRegistrationForm(); await p.search(); [...p.w.document.querySelectorAll('#hh-0 .hh-cb')].find(c => c.value === 'S2222222B').click(); p.$('rc-0').querySelector('button').click();
  p.confirms.length = 0; await p.w.submitRegistration();
  chk('closed event + household: all members are rejected before any registration RPC', p.confirms.length === 0 && p.callsOf('register_for_event').length === b && /Registration for this event closed on/.test(p.last().text), p.last().text);
  p.$('reg-sub-new-btn').click(); p.w.resetRegistrationForm(); await p.pick(EV1);

  // =============== EVENTS TAB (admin) ===============
  p.$('events-tab-btn').click(); await p.wait(100);
  p.$('ev-sub-new-btn').click(); await p.wait(50);
  chk('events list shows closing line + type chip for every event', /No closing date/.test(p.$('events-list').textContent) && /Closes .*SGT/.test(p.$('events-list').textContent) && /Open to all/.test(p.$('events-list').textContent) && /In-boundary only/.test(p.$('events-list').textContent));
  chk('events list escapes HTML', !p.$('events-list').querySelector('img') && !p.$('events-list').querySelector('b'));
  chk('form has "Open to all" (default) and "Within service boundary only"', p.$('ev-boundary-all').checked && !p.$('ev-boundary-in').checked && p.$('ev-boundary-in').closest('label').textContent.includes('Within service boundary only'));
  chk('closing field: datetime-local, labelled optional, Singapore time hint', p.$('ev-closes').type === 'datetime-local' && /optional/.test(p.$('ev-closes').previousElementSibling.textContent) && /Singapore time \(SGT\)/.test(p.$('ev-closes').nextElementSibling.textContent));
  chk('suitable-for choices are the 3 updated ones', [...p.w.document.querySelectorAll('.ev-suitable-cb')].map(c => c.value).join() === 'Robust seniors,Frail seniors,Wheelchair Users');
  p.handlers.upsert_event_v2 = async () => ({ data: 'id', error: null });
  const fill = (o = {}) => { p.set('ev-description', 'Craft Day'); p.set('ev-date', TOM); p.set('ev-start', '10:00'); p.set('ev-end', '12:00'); p.set('ev-venue', 'Room 2'); Object.entries(o).forEach(([k, v]) => p.set(k, v)); };
  fill(); await p.w.saveEvent();
  let up = (p.callsOf('upsert_event_v2')[0] || { params: {} }).params;
  chk('defaults sent: open to all, no closing date, unlimited', up.p_in_boundary_only === false && up.p_registration_closes_at === null && up.p_max_capacity === 999 && up.p_id === null, JSON.stringify(up));
  fill({ 'ev-closes': '2026-12-31T10:30' }); p.$('ev-boundary-in').checked = true; await p.w.saveEvent();
  up = p.callsOf('upsert_event_v2')[1].params;
  chk('"Within service boundary only" is saved', up.p_in_boundary_only === true);
  chk('closing time typed as SGT is sent as UTC (10:30 SGT = 02:30Z)', up.p_registration_closes_at === '2026-12-31T02:30:00.000Z', up.p_registration_closes_at);
  chk('form resets to the defaults after saving', p.$('ev-boundary-all').checked && p.$('ev-closes').value === '');
  p.w.eval('eventsAdminCache = ' + JSON.stringify([{ ...EV_BND, registration_closes_at: '2026-12-31T02:30:00Z' }])); p.w.editEvent(EV_BND.id);
  chk('edit: radio and closing time come back (UTC shown as SGT 10:30)', p.$('ev-boundary-in').checked && p.$('ev-closes').value === '2026-12-31T10:30', p.$('ev-closes').value);
  await p.w.saveEvent();
  const unchangedEdit = p.callsOf('upsert_event_v2')[2].params;
  const expectedClosingTime = Date.parse('2026-12-31T02:30:00Z');
  chk('edit: closing timestamp is semantically unchanged, boundary flag stays true and correct event ID is sent', Number.isFinite(Date.parse(unchangedEdit.p_registration_closes_at)) && Date.parse(unchangedEdit.p_registration_closes_at) === expectedClosingTime && unchangedEdit.p_in_boundary_only === true && unchangedEdit.p_id === EV_BND.id, JSON.stringify(unchangedEdit));
  p.w.eval('eventsAdminCache = ' + JSON.stringify([EV1])); p.w.editEvent(EV1.id);
  chk('edit an event with no closing date: field empty, radio "Open to all"', p.$('ev-closes').value === '' && p.$('ev-boundary-all').checked);
  p.w.resetEventForm();

  // =============== RESIDENTS IMPORT (items 5 + 6) ===============
  p.$('admin-tab-btn').click();
  const file = (name, text) => new p.w.File([text], name, { type: 'text/csv' });
  const attach = f => Object.defineProperty(p.$('csvResidents'), 'files', { value: [f], configurable: true });
  p.handlers.import_residents = async () => ({ data: 'Replaced 10 existing residents with 5.\nFrom the CSV: 3 people.\nPeople with no date of birth: 1.', error: null });
  let ctext = null; p.w.confirm = t => { ctext = t; return p.w.__confirmAnswer !== false; };
  const H = 'MembershipStatus,NRIC,FullName,NativeName,DOB,Gender,HomePhone,MobilePhone,PersonAddressPostalCode,PersonAddressBlockNo,PersonAddressStoreyUnit,PersonAddressStreetName,ResidesWithinServiceBoundary';
  attach(file('a.csv', 'NRIC,FullName\nS1,X\n')); await p.w.runResidentsImport();
  chk('wrong file: names the missing columns, nothing is asked or sent', ctext === null && p.callsOf('import_residents').length === 0 && /missing required columns: MembershipStatus/.test(p.last().text), p.last().text);
  attach(file('b.csv', 'MembershipStatus,NRIC,DOB\nPending,S1,01-Jan-1950\n')); await p.w.runResidentsImport();
  chk('a CSV with neither FullName nor NativeName is rejected', /missing required columns: FullName/.test(p.last().text) && p.callsOf('import_residents').length === 0, p.last().text);
  attach(file('c.csv', 'MembershipStatus,NRIC,NativeName\nPending,s1111111a,OLD STYLE NAME\n')); p.w.__confirmAnswer = false; await p.w.runResidentsImport();
  chk('NativeName alone is accepted as the name; DOB / address columns are not needed', ctext && /Residents|CSV/.test(ctext) && /From the CSV: 1 people/.test(ctext), ctext);
  const csv = [H,
    'Pending,s1111111a,ONE,,01-May-1950,Male,6111,9111,111111,12,05-123,ANG MO KIO AVE 3,Yes',
    'Pending,S2222222B,TWO,,,,,,,,,,No',                       // no DOB at all
    'Withdrawn,S3333333C,THREE,,31-Feb-1950,,,,,,,,',          // impossible DOB
    'Pending,S3333333C,THREE AGAIN,,03-Mar-1945,,,,,,,,',      // repeated NRIC
    'Joined,S4444444D,FOUR,,01-Jan-1950,,,,,,,,Yes',
    'Terminated,S5555555E,FIVE,,01-Jan-1950,,,,,,,,No',
    'Pending,,NO NRIC,,01-Jan-1950,,,,,,,,',
    'Pending,S6666666F,,,01-Jan-1950,,,,,,,,',                 // no name
    ',S7777777G,NO STATUS,,01-Jan-1950,Male,,,,,,,,'].join('\n');
  attach(file('d.csv', csv)); p.w.__confirmAnswer = false; p.calls.length = 0; await p.w.runResidentsImport();
  chk('confirm starts with the spec wording', ctext.startsWith('⚠️ Importing the Residents CSV will wipe the existing residents table and replace it with the contents of the new file. Registration records for past events are unaffected. Continue?'));
  chk('confirm: rows 9, repeated merged 1, skipped (missing NRIC or name) 2', /Rows in file: 9/.test(ctext) && /merged \(same NRIC\): 1/.test(ctext) && /Skipped \(missing NRIC or name\): 2/.test(ctext), ctext);
  chk('confirm: 3 CSV people (Pending/Withdrawn/Terminated), 1 outside, 1 without DOB... counted per person', /From the CSV: 4 people/.test(ctext) && /marked outside the service boundary: 2/.test(ctext) && /without a date of birth: 1/.test(ctext), ctext);
  chk('confirm: Joined people in the CSV are not used; other status skipped', /Joined people in the CSV: 1 - not used/.test(ctext) && /Other status \(skipped\): 1/.test(ctext), ctext);
  p.w.__confirmAnswer = true; await p.w.runResidentsImport();
  const imp = (p.callsOf('import_residents')[0] || { params: { import_data: [] } }).params.import_data;
  chk('DOB optional: people with a missing / impossible DOB are still sent (blank date)', imp.some(r => r.nric === 'S2222222B' && r.dateofbirth === '') && imp.some(r => r.nric === 'S3333333C'), JSON.stringify(imp.map(r => [r.nric, r.dateofbirth])));
  chk('repeated NRIC: last row wins; NRIC upper-cased; name from FullName', imp.find(r => r.nric === 'S3333333C').fullnamenative === 'THREE AGAIN' && imp.find(r => r.nric === 'S1111111A').fullnamenative === 'ONE');
  chk('Joined rows are still sent (the database needs them to report who is missing)', imp.some(r => r.nric === 'S4444444D' && r.membershipstatus === 'Joined'));
  chk('payload keys match the SQL function', JSON.stringify(Object.keys(imp[0]).sort()) === JSON.stringify(['blockno', 'dateofbirth', 'fullnamenative', 'gender', 'homephone', 'membershipstatus', 'mobilephone', 'nric', 'postalcode', 'resideswithinserviceboundary', 'storeyunit', 'streetname']), Object.keys(imp[0]).sort().join());
  chk("the server's multi-line summary stays visible in a result box", /Replaced 10 existing residents with 5\./.test(p.$('residents-import-result').textContent) && /People with no date of birth: 1\./.test(p.$('residents-import-result').textContent) && p.$('residents-import-result').style.whiteSpace === 'pre-line' && p.vis('residents-import-result'));

  // ---- the real file ----
  const Papa = require('/tmp/t/node_modules/papaparse');
  const realText = fs.readFileSync(RESIDENTS_CSV, 'utf8');
  const parsed = Papa.parse(realText.replace(/^\uFEFF/, ''), { header: true, skipEmptyLines: true });
  const uniq = new Map(); let skip = 0; parsed.data.forEach(r => { const n = (r.NRIC || '').trim().toUpperCase(), nm = (r.FullName || '').trim() || (r.NativeName || '').trim(); if (!n || !nm) skip++; else uniq.set(n, r); });
  const st = x => (x.MembershipStatus || '').trim().toLowerCase(); const E = { rows: parsed.data.length, merged: parsed.data.length - skip - uniq.size, kept: [...uniq.values()].filter(r => ['pending', 'withdrawn', 'terminated'].includes(st(r))).length, joined: [...uniq.values()].filter(r => st(r) === 'joined').length, noDob: [...uniq.values()].filter(r => ['pending', 'withdrawn', 'terminated'].includes(st(r)) && !/^\d{1,2}-[A-Za-z]{3}-\d{4}$/.test((r.DOB || '').trim())).length };
  p.calls.length = 0; ctext = null; attach(file('DataListing-AACMembership.csv', realText)); p.w.__confirmAnswer = true; await p.w.runResidentsImport();
  chk(`REAL FILE: ${E.rows} rows, ${E.merged} merged`, new RegExp('Rows in file: ' + E.rows + '\\b').test(ctext) && new RegExp('merged \\(same NRIC\\): ' + E.merged + '\\b').test(ctext), ctext);
  chk(`REAL FILE: ${E.kept} people come from the CSV, ${E.joined} Joined are left to the member records`, new RegExp('From the CSV: ' + E.kept + ' people').test(ctext) && new RegExp('Joined people in the CSV: ' + E.joined + ' - not used').test(ctext), ctext);
  chk('REAL FILE: people without a usable DOB are counted, not dropped (' + E.noDob + ')', E.noDob === 0 ? !/without a date of birth/.test(ctext) : new RegExp('without a date of birth: ' + E.noDob + '\\b').test(ctext), ctext);
  const realImp = (p.callsOf('import_residents')[0] || { params: { import_data: [] } }).params.import_data;
  chk('REAL FILE: one entry per person is sent (' + uniq.size + ')', realImp.length === uniq.size, realImp.length);

  // =============== REGISTRATIONS LIST, EXPORT, ACTIONS, SAFETY ===============
  await p.pick(EV1); p.$('reg-sub-list-btn').click();
  chk('admin sees Promote on the waitlisted card only; staff sees none', p.$('reg-list').querySelectorAll('button[onclick^="promoteRegistration"]').length === 1);
  await s.pick(EV1); s.$('reg-sub-list-btn').click();
  chk('staff: list visible, no Promote button', s.$('reg-list').querySelectorAll('.reg-card').length === 3 && s.$('reg-list').querySelectorAll('button[onclick^="promoteRegistration"]').length === 0);
  chk('names/comments are escaped in the list', !p.$('reg-list').querySelector('a') && !p.$('reg-list').querySelector('img'));
  // ---- 4E cancellation reliability ----
  const cancelButtons = () => [...p.w.document.querySelectorAll('button[onclick]')]
    .filter(b => (b.getAttribute('onclick') || '').includes('promptCancelRegistration('));
  const buttonSnapshot = () => cancelButtons().map(b => ({ button: b, disabled: b.disabled }));
  const buttonsRestored = snapshot => snapshot.every(x => x.button.disabled === x.disabled);
  const guardClear = () => p.w.eval('cancelRegistrationInProgress') === false;
  const messageSince = (start, type, phrase) => p.msgs.slice(start).some(m =>
    (!type || m.type === type) && m.text.includes(phrase)
  );
  p.handlers.cancel_event_registration = async () => ({ data: null, error: null });

  let before = p.callsOf('cancel_event_registration').length;
  let msgStart = p.msgs.length;
  let snapshot = buttonSnapshot();
  if (snapshot.length) snapshot[0].button.disabled = true;
  snapshot = buttonSnapshot();
  p.w.prompt = () => null;
  await p.w.promptCancelRegistration(R1.id);
  chk('prompt cancellation sends no RPC', p.callsOf('cancel_event_registration').length === before);
  chk('prompt cancellation restores every button original disabled state', buttonsRestored(snapshot));
  chk('prompt cancellation restores cancellation guard', guardClear());
  chk('prompt cancellation produces no success notification', !messageSince(msgStart, 'success', 'Registration cancelled'));

  for (const [label, reason] of [['empty', ''], ['whitespace-only', '     ']]) {
    before = p.callsOf('cancel_event_registration').length;
    msgStart = p.msgs.length;
    snapshot = buttonSnapshot();
    p.w.prompt = () => reason;
    await p.w.promptCancelRegistration(R1.id);
    chk(label + ' reason sends no RPC and reports validation', p.callsOf('cancel_event_registration').length === before &&
      messageSince(msgStart, 'error', 'A cancellation reason is required.'));
    chk(label + ' reason restores guard and exact button states', guardClear() && buttonsRestored(snapshot));
  }

  before = p.callsOf('cancel_event_registration').length;
  p.w.prompt = () => '  Unwell  ';
  await p.w.promptCancelRegistration(R1.id);
  const validCall = p.callsOf('cancel_event_registration')[before];
  chk('valid cancellation sends correct registration ID and trimmed reason',
    !!validCall && validCall.params.p_reg_id === R1.id && validCall.params.p_reason === 'Unwell');

  msgStart = p.msgs.length;
  snapshot = buttonSnapshot();
  p.handlers.cancel_event_registration = async () => ({ data: null, error: { message: 'Cancellation denied' } });
  p.w.prompt = () => 'Denied';
  await p.w.promptCancelRegistration(R1.id);
  chk('returned RPC error is reported without success',
    messageSince(msgStart, 'error', 'Cancellation denied') && !messageSince(msgStart, 'success', 'Registration cancelled'));
  chk('returned RPC error restores guard and exact button states', guardClear() && buttonsRestored(snapshot));

  msgStart = p.msgs.length;
  snapshot = buttonSnapshot();
  p.handlers.cancel_event_registration = async () => { throw new Error('Simulated cancellation exception'); };
  p.w.prompt = () => 'Throw';
  await p.w.promptCancelRegistration(R1.id);
  chk('thrown RPC exception is reported without success',
    messageSince(msgStart, 'error', 'Simulated cancellation exception') && !messageSince(msgStart, 'success', 'Registration cancelled'));
  chk('thrown RPC exception restores guard and exact button states', guardClear() && buttonsRestored(snapshot));

  for (const [label, response] of [['missing response', undefined], ['malformed response', { data: null }], ['unexpected data', { data: [], error: null }]]) {
    msgStart = p.msgs.length;
    snapshot = buttonSnapshot();
    p.handlers.cancel_event_registration = async () => response;
    p.w.prompt = () => 'Malformed';
    await p.w.promptCancelRegistration(R1.id);
    chk(label + ' is rejected without success', messageSince(msgStart, 'error', 'Unexpected response') &&
      !messageSince(msgStart, 'success', 'Registration cancelled'));
    chk(label + ' restores guard and exact button states', guardClear() && buttonsRestored(snapshot));
  }

  let finishCancel;
  p.handlers.cancel_event_registration = () => new Promise(resolve => { finishCancel = resolve; });
  p.w.prompt = () => 'Duplicate invocation';
  before = p.callsOf('cancel_event_registration').length;
  snapshot = buttonSnapshot();
  const firstCancel = p.w.promptCancelRegistration(R1.id);
  await Promise.resolve();
  await p.w.promptCancelRegistration(R1.id);
  chk('duplicate invocation while pending sends only one RPC',
    p.callsOf('cancel_event_registration').length === before + 1);
  chk('guard and cancellation buttons remain locked while pending',
    p.w.eval('cancelRegistrationInProgress') === true && cancelButtons().every(b => b.disabled));
  finishCancel({ data: null, error: null });
  msgStart = p.msgs.length;
  await firstCancel;
  chk('valid null-data response is accepted and guard restored', guardClear());
  chk('successful cancellation restores original button states', buttonsRestored(snapshot));

  p.handlers.cancel_event_registration = async () => ({ data: null, error: null });
  p.handlers.get_active_events = async params => ({ data: params.include_past ? [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS, EV_PAST] : [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS], error: null });
  p.handlers.get_event_registrations = async () => ({ data: [R1, R2, R3], error: null });
  msgStart = p.msgs.length;
  snapshot = buttonSnapshot();
  let finishRefreshList;
  p.handlers.get_event_registrations = () => new Promise(resolve => { finishRefreshList = resolve; });
  p.w.prompt = () => 'Success refresh';
  const successfulCancelWithPendingRefresh = p.w.promptCancelRegistration(R1.id);
  await p.wait(30);
  chk('newly rendered cancellation buttons stay disabled during the refresh',
    cancelButtons().length > 0 && cancelButtons().every(b => b.disabled));
  finishRefreshList({ data: [R1, R2, R3], error: null });
  await successfulCancelWithPendingRefresh;
  // Restore the shared mock before subsequent cancellation and promotion scenarios.
  p.handlers.get_event_registrations = async () => ({ data: [R1, R2, R3], error: null });
  chk('successful cancellation followed by successful refresh reports success', messageSince(msgStart, 'success', 'Registration cancelled.'));
  chk('successful refresh restores guard and original button states', guardClear() && buttonsRestored(snapshot) && cancelButtons().every(b => !b.disabled));

  await p.w.startEditRegistration(R2.id);
  p.handlers.cancel_event_registration = async () => ({ data: null, error: { message: 'Do not reset edit' } });
  p.w.prompt = () => 'Failure while editing';
  await p.w.promptCancelRegistration(R1.id);
  chk('failed cancellation preserves matching edit form',
    p.w.eval('editingRegId') === R2.id && p.$('reg-fullname').value === R2.fullname);
  p.handlers.cancel_event_registration = async () => ({ data: null, error: null });
  p.w.prompt = () => 'Confirmed different registration';
  await p.w.promptCancelRegistration(R1.id);
  chk('cancelling a different registration does not reset the current edit form',
    p.w.eval('editingRegId') === R2.id && p.$('reg-fullname').value === R2.fullname);
  p.w.prompt = () => 'Cancel edited registration';
  await p.w.promptCancelRegistration(R2.id);
  chk('confirmed cancellation resets the matching edit form', p.w.eval('editingRegId') === null);

  p.handlers.get_active_events = async () => ({ data: null, error: { message: 'Simulated event refresh failure' } });
  msgStart = p.msgs.length;
  p.w.prompt = () => 'Event refresh failure';
  await p.w.promptCancelRegistration(R1.id);
  chk('confirmed cancellation remains successful after event-list refresh failure',
    messageSince(msgStart, 'warn', 'Registration cancelled successfully') &&
    messageSince(msgStart, 'warn', 'displayed list may be outdated'));
  chk('event-list refresh failure restores guard', guardClear());

  p.handlers.get_active_events = async params => ({ data: params.include_past ? [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS, EV_PAST] : [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS], error: null });
  p.handlers.get_event_registrations = async () => ({ data: null, error: { message: 'Simulated registration refresh failure' } });
  msgStart = p.msgs.length;
  p.w.prompt = () => 'Registration refresh failure';
  await p.w.promptCancelRegistration(R1.id);
  chk('confirmed cancellation remains successful after registration-list refresh failure',
    messageSince(msgStart, 'warn', 'Registration cancelled successfully'));
  chk('registration-list failure feedback is separate and guard restored',
    p.$('reg-list-feedback').textContent.includes('Could not load registrations') && guardClear());

  const realLoadRegistrationEvents = p.w.loadRegistrationEvents;
  p.w.loadRegistrationEvents = async () => null;
  msgStart = p.msgs.length;
  p.w.prompt = () => 'Superseded refresh';
  await p.w.promptCancelRegistration(R1.id);
  chk('superseded refresh warns list may be outdated without claiming refresh success',
    messageSince(msgStart, 'warn', 'superseded by another request') &&
    !messageSince(msgStart, 'success', 'Registration cancelled'));
  chk('superseded refresh restores guard', guardClear());
  p.w.loadRegistrationEvents = realLoadRegistrationEvents;

  await p.pick(EV1);
  let finishOldList;
  let registrationReads = 0;
  p.handlers.get_event_registrations = () => {
    registrationReads++;
    return registrationReads === 1
      ? new Promise(resolve => { finishOldList = resolve; })
      : Promise.resolve({ data: [R2], error: null });
  };
  const oldListRequest = p.w.loadRegistrations();
  await Promise.resolve();
  p.set('reg-event-select', EV_UNL.id);
  p.w.onRegEventChange();
  await p.wait(80);
  finishOldList({ data: [R1], error: null });
  await oldListRequest;
  chk('stale registration response cannot overwrite current event list',
    p.w.eval('regSelectedEventId') === EV_UNL.id &&
    p.w.eval('regListCache.map(r => r.id).join(",")') === R2.id);

  p.set('reg-event-select', EV1.id);
  p.w.onRegEventChange();
  await p.wait(40);
  p.handlers.get_active_events = async () => ({ data: [EV_BND, EV_CLOSED, EV_UNL, EV_XSS], error: null });
  const missingSelectedResult = await p.w.loadRegistrationEvents();
  chk('selected event missing from refreshed cache is not treated as success', missingSelectedResult === false);

  p.handlers.get_active_events = async params => ({ data: params.include_past ? [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS, EV_PAST] : [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS], error: null });
  p.handlers.get_event_registrations = async () => ({ data: [R1, R2, R3], error: null });
  await p.pick(EV1);
  p.$('reg-sub-list-btn').click();
  // ---- 4F waitlist promotion reliability ----
  const promotionButtons = () => [...p.w.document.querySelectorAll('button[onclick]')]
    .filter(b => (b.getAttribute('onclick') || '').includes('promoteRegistration('));
  const promotionSnapshot = () => promotionButtons().map(b => ({ button: b, disabled: b.disabled }));
  const promotionButtonsRestored = snapshot => snapshot.every(x => x.button.disabled === x.disabled);
  const promotionGuardClear = () => p.w.eval('promotionInProgress') === false;
  const promotionMessageSince = (start, type, phrase) => p.msgs.slice(start).some(m =>
    (!type || m.type === type) && m.text.includes(phrase)
  );
  const promotionCallCount = () => p.callsOf('promote_waitlisted_member').length;
  const validPromotion = { data: { status: 'Registered', over_capacity: false }, error: null };

  let promotionBefore = promotionCallCount();
  let promotionMsgStart = p.msgs.length;
  let promotionSnapshotBefore = promotionSnapshot();
  if (promotionSnapshotBefore.length) promotionSnapshotBefore[0].button.disabled = true;
  promotionSnapshotBefore = promotionSnapshot();
  p.confirms.length = 0;
  p.w.confirm = t => { p.confirms.push(t); return p.w.__confirmAnswer !== false; };
  p.w.__confirmAnswer = false;
  await p.w.promoteRegistration(R2.id);
  chk('promotion confirmation cancelled sends no RPC', promotionCallCount() === promotionBefore);
  chk('promotion retains the explicit confirmation prompt',
    p.confirms.includes('Promote this person from the waitlist to Registered?'));
  chk('promotion confirmation cancelled restores original button states and guard',
    promotionButtonsRestored(promotionSnapshotBefore) && promotionGuardClear());
  chk('promotion confirmation cancelled reports no success',
    !promotionMessageSince(promotionMsgStart, 'success', 'Promoted to Registered'));

  p.w.__confirmAnswer = true;
  p.handlers.promote_waitlisted_member = () => new Promise(resolve => { finishPromotion = resolve; });
  promotionBefore = promotionCallCount();
  promotionSnapshotBefore = promotionSnapshot();
  let finishPromotion;
  const pendingPromotion = p.w.promoteRegistration(R2.id);
  await Promise.resolve();
  await p.w.promoteRegistration(R2.id);
  chk('duplicate promotion invocation while pending sends exactly one RPC',
    promotionCallCount() === promotionBefore + 1);
  chk('promotion buttons are disabled while RPC is pending',
    promotionButtons().length > 0 && promotionButtons().every(b => b.disabled));
  finishPromotion(validPromotion);
  await pendingPromotion;
  chk('valid promotion response reports confirmed success',
    promotionMessageSince(promotionMsgStart, 'success', 'Promoted to Registered'));
  const validPromotionCall = p.callsOf('promote_waitlisted_member')[promotionBefore];
  chk('promotion calls the existing RPC with the exact registration argument',
    !!validPromotionCall && validPromotionCall.params.p_reg_id === R2.id &&
    Object.keys(validPromotionCall.params).join(',') === 'p_reg_id');
  chk('valid promotion restores guard and exact original button states',
    promotionGuardClear() && promotionButtonsRestored(promotionSnapshotBefore));

  const invalidPromotionResponses = [
    ['missing response', undefined],
    ['malformed response', { data: { status: 'Registered' }, error: null }],
    ['unexpected status', { data: { status: 'Waitlisted', over_capacity: false }, error: null }],
    ['unexpected over_capacity true', { data: { status: 'Registered', over_capacity: true }, error: null }],
    ['unexpected over_capacity type', { data: { status: 'Registered', over_capacity: 'false' }, error: null }]
  ];
  for (const [label, response] of invalidPromotionResponses) {
    promotionMsgStart = p.msgs.length;
    promotionSnapshotBefore = promotionSnapshot();
    p.handlers.promote_waitlisted_member = async () => response;
    await p.w.promoteRegistration(R2.id);
    chk(label + ' is rejected without false success',
      promotionMessageSince(promotionMsgStart, 'error', 'Unexpected') &&
      !promotionMessageSince(promotionMsgStart, 'success', 'Promoted to Registered'));
    chk(label + ' restores promotion guard and button states',
      promotionGuardClear() && promotionButtonsRestored(promotionSnapshotBefore));
  }

  promotionMsgStart = p.msgs.length;
  promotionSnapshotBefore = promotionSnapshot();
  p.handlers.promote_waitlisted_member = async () => ({ data: null, error: { message: 'Promotion denied' } });
  await p.w.promoteRegistration(R2.id);
  chk('promotion RPC error is reported without success',
    promotionMessageSince(promotionMsgStart, 'error', 'Promotion denied') &&
    !promotionMessageSince(promotionMsgStart, 'success', 'Promotion denied'));
  chk('promotion RPC error restores guard and buttons',
    promotionGuardClear() && promotionButtonsRestored(promotionSnapshotBefore));

  promotionMsgStart = p.msgs.length;
  promotionSnapshotBefore = promotionSnapshot();
  p.handlers.promote_waitlisted_member = async () => { throw new Error('Simulated promotion exception'); };
  await p.w.promoteRegistration(R2.id);
  chk('thrown promotion exception is reported without success',
    promotionMessageSince(promotionMsgStart, 'error', 'Simulated promotion exception') &&
    !promotionMessageSince(promotionMsgStart, 'success', 'Promotion denied'));
  chk('thrown promotion exception restores guard and buttons',
    promotionGuardClear() && promotionButtonsRestored(promotionSnapshotBefore));

  // The live RPC reports capacity exhaustion through its error message.
  promotionMsgStart = p.msgs.length;
  promotionSnapshotBefore = promotionSnapshot();
  p.handlers.promote_waitlisted_member = async () => ({
    data: null,
    error: { message: 'Cannot promote: event capacity 10 is full (10 Registered).' }
  });
  await p.w.promoteRegistration(R2.id);
  chk('capacity-full RPC error displays the live database capacity explanation without false success',
    promotionMessageSince(promotionMsgStart, 'error', 'event capacity 10 is full (10 Registered)') &&
    !promotionMessageSince(promotionMsgStart, 'success', 'Promoted to Registered'));
  chk('capacity-full RPC error restores promotion guard and button states',
    promotionGuardClear() && promotionButtonsRestored(promotionSnapshotBefore));

  p.handlers.promote_waitlisted_member = async () => validPromotion;
  let finishPromotionRefresh;
  p.handlers.get_active_events = () => new Promise(resolve => { finishPromotionRefresh = resolve; });
  promotionMsgStart = p.msgs.length;
  promotionSnapshotBefore = promotionSnapshot();
  const confirmedPromotionWithPendingRefresh = p.w.promoteRegistration(R2.id);
  await p.wait(20);
  p.w.renderRegistrations();
  const newlyRenderedPromotionButtons = promotionButtons();
  chk('newly rendered promotion buttons remain disabled during pending refresh',
    newlyRenderedPromotionButtons.length > 0 && newlyRenderedPromotionButtons.every(b => b.disabled));
  finishPromotionRefresh({ data: null, error: { message: 'Simulated promotion refresh failure' } });
  await confirmedPromotionWithPendingRefresh;
  chk('newly rendered promotion buttons restore their original enabled state after completion',
    newlyRenderedPromotionButtons.length > 0 && newlyRenderedPromotionButtons.every(b => !b.disabled));
  chk('confirmed promotion remains successful when event refresh fails',
    promotionMessageSince(promotionMsgStart, 'success', 'Promoted to Registered') &&
    promotionMessageSince(promotionMsgStart, 'warn', 'Promotion was successful'));
  chk('promotion refresh failure restores guard and original buttons',
    promotionGuardClear() && promotionButtonsRestored(promotionSnapshotBefore));

  p.handlers.get_active_events = async params => ({ data: params.include_past ? [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS, EV_PAST] : [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS], error: null });
  promotionMsgStart = p.msgs.length;
  p.w.loadRegistrationEvents = async () => null;
  const supersededPromotion = p.w.promoteRegistration(R2.id);
  await supersededPromotion;
  chk('confirmed promotion followed by superseded refresh is not reported as failed',
    promotionMessageSince(promotionMsgStart, 'success', 'Promoted to Registered') &&
    promotionMessageSince(promotionMsgStart, 'warn', 'superseded by another request') &&
    !promotionMessageSince(promotionMsgStart, 'error', 'Promotion'));
  chk('superseded promotion refresh restores guard and buttons', promotionGuardClear());
  p.w.loadRegistrationEvents = realLoadRegistrationEvents;
  p.handlers.get_active_events = async params => ({ data: params.include_past ? [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS, EV_PAST] : [EV1, EV_BND, EV_CLOSED, EV_UNL, EV_XSS], error: null });

  // Restore a valid response for subsequent 4C/4D/4E regression checks.
  p.handlers.promote_waitlisted_member = async () => validPromotion;
  p.handlers.export_event_registrations = async () => ({ data: [{ event_description: 'Tea Dance', event_date: TOM, registration_closes_sgt: '31 Dec 2026 10:30', nric: 'S1111111A', fullname: 'Reg One', age_on_event_date: 75, gender: 'Male', contactnumber: '+65 9123 4567', postalcode: '111111', dietaryrequirement: 'Regular', comments: '=HYPERLINK("http://evil")', status: 'Registered', cancellation_reason: null, outside_boundary: false, membership_status: 'Joined', household_id: HH1, registered_at: '2026-01-01' }], error: null });
  await p.w.exportEventRegistrationsCSV(); const csvOut = await p.readBlob();
  chk('export: file named after the event', p.downloads.length === 1 && /^Registrations_Tea_Dance_/.test(p.downloads[0].name));
  chk('export: has "Registration closes (SGT)" and "Household ID" columns with their values', /Registration closes \(SGT\)/.test(csvOut) && /Household ID/.test(csvOut) && csvOut.includes('31 Dec 2026 10:30') && csvOut.includes(HH1));
  chk("export: formulas defused, phone numbers intact", csvOut.includes(`"'=HYPERLINK(""http://evil"")"`) && csvOut.includes('+65 9123 4567') && !csvOut.includes("'+65"));
  p.$('register-tab-btn').click(); await p.wait(80); p.$('reg-include-past').checked = true; await p.w.loadRegistrationEvents(); await p.pick(EV_PAST); p.$('reg-sub-list-btn').click();
  chk('past event: its registrations are listed, but with no Edit / Cancel / Promote buttons', p.$('reg-list').querySelectorAll('.reg-card').length === 3 && p.$('reg-list').querySelectorAll('.reg-actions').length === 0, p.$('reg-list').querySelectorAll('.reg-card').length);
  p.$('reg-sub-new-btn').click();
  chk('past event: the entry form is hidden', !p.vis('reg-entry-box') && /view \/ export only/.test(p.$('reg-event-info').textContent));

  // =============== STAGE 2D-B: THREE-SCREEN EVENT MANAGEMENT ===============
  const adm = await makePage('admin'), stf = await makePage('staff');
  const mgmtCalls = pg => pg.callsOf('get_events_for_management');
  const lastMgmt = pg => mgmtCalls(pg)[mgmtCalls(pg).length - 1];
  const listText = (pg, id = 'events-list') => pg.$(id).textContent;

  // 1 & 2. Admin opens creation; staff never sees or accesses creation
  stf.$('events-tab-btn').click(); await stf.wait(80);
  chk('2D-B: staff sees Events tab but NOT New Event button or creation panel', stf.vis('events-tab-btn') && !stf.vis('ev-sub-new-btn') && !stf.vis('ev-sub-new'));
  chk('2D-B: staff Current filter dropdown (with Draft option) is hidden', !stf.vis('ev-current-status-filter-wrap'));
  const staffDirectSwitch = stf.w.switchEventsSubTab('ev-sub-new');
  await stf.wait(30);
  chk('2D-B: staff direct navigation to creation is refused and redirected to Current', staffDirectSwitch === false && !stf.vis('ev-sub-new') && stf.vis('ev-sub-current'));
  stf.$('ev-sub-new-btn').classList.remove('hidden');   // simulate DOM tampering
  stf.$('ev-sub-new-btn').click(); await stf.wait(30);
  chk('2D-B: staff unhiding and clicking creation button still cannot open it', !stf.vis('ev-sub-new'));
  const staffEditAttempt = stf.w.editEvent(EV_DRAFT.id);
  const staffUpsertsBefore = stf.callsOf('upsert_event_v2').length;
  stf.set('ev-description', 'Staff sneaky draft'); stf.set('ev-date', TOM); stf.set('ev-start', '10:00'); stf.set('ev-end', '11:00'); stf.set('ev-venue', 'Hall');
  await stf.w.saveEvent();
  chk('2D-B: staff editEvent and direct saveEvent are blocked without RPC', staffEditAttempt === false && stf.callsOf('upsert_event_v2').length === staffUpsertsBefore && !stf.vis('ev-sub-new'));

  adm.$('events-tab-btn').click(); await adm.wait(80);
  adm.$('ev-sub-new-btn').click(); await adm.wait(30);
  chk('2D-B: admin opens New Event Creation screen with full form', adm.vis('ev-sub-new') && !adm.vis('ev-sub-current') && !adm.vis('ev-sub-past') && adm.$('ev-sub-new').contains(adm.$('ev-description')) && adm.$('ev-sub-new').contains(adm.$('ev-impact-panel')));
  chk('2D-B: New Event screen states Draft default and has no Publish action', /Draft/.test(adm.$('ev-sub-new').textContent) && !/publish_event|publishEvent\(/.test(adm.$('events-section').innerHTML)));

  // 3 & 4. Admin Current sees Draft + Open; staff sees Open only
  adm.$('ev-sub-current-btn').click(); await adm.wait(80);
  chk('2D-B: admin Current shows Draft and Open, excludes Past statuses', /Draft Workshop/.test(listText(adm)) && /Tea Dance/.test(listText(adm)) && !/Closed Carnival|Completed Lunch|Cancelled Trip/.test(listText(adm)));
  chk('2D-B: admin Current requests [Draft, Open] from get_events_for_management', JSON.stringify(lastMgmt(adm).params.p_lifecycle_statuses) === JSON.stringify(['Draft', 'Open']) && lastMgmt(adm).params.p_limit === 100 && lastMgmt(adm).params.p_offset === 0);
  chk('2D-B: lifecycle labels are visibly rendered as chips', adm.$('events-list').querySelectorAll('.chip-draft').length >= 1 && adm.$('events-list').querySelectorAll('.chip-open').length >= 1);
  const activeBefore = adm.callsOf('get_active_events').length;
  await adm.w.loadEventsAdmin();
  chk('2D-B: management list never falls back to legacy get_active_events', adm.callsOf('get_active_events').length === activeBefore);

  await stf.w.loadEventsAdmin(); await stf.wait(20);
  chk('2D-B: staff Current shows Open events only (not Draft or Past)', /Tea Dance/.test(listText(stf)) && !/Draft Workshop|Closed Carnival|Completed Lunch/.test(listText(stf)));
  chk('2D-B: staff Current RPC filter is strictly [Open]', JSON.stringify(lastMgmt(stf).params.p_lifecycle_statuses) === JSON.stringify(['Open']));
  stf.set('ev-current-status-filter', 'Draft');
  await stf.w.loadEventsAdmin();
  chk('2D-B: staff tampering filter to Draft still requests and shows Open only', JSON.stringify(lastMgmt(stf).params.p_lifecycle_statuses) === JSON.stringify(['Open']) && !/Draft Workshop/.test(listText(stf)));
  const savedStaffHandler = stf.handlers.get_events_for_management;
  stf.handlers.get_events_for_management = async () => ({ data: [EV_DRAFT, { ...EV1, description: 'Deleted Leak Row', is_deleted: true }], error: null });
  await stf.w.loadEventsAdmin();
  chk('2D-B: client defence blocks Draft and deleted rows even if RPC mis-returns them', !/Draft Workshop/.test(listText(stf)) && !/Deleted Leak Row/.test(listText(stf)));
  stf.handlers.get_events_for_management = savedStaffHandler;

  // 5 & 6. Past Events for both roles, read-only; draft cannot leak to staff
  adm.$('ev-sub-past-btn').click(); await adm.wait(80);
  chk('2D-B: Past Events shows Closed, Completed and Cancelled (admin)', adm.vis('ev-sub-past') && !adm.vis('ev-sub-current') && /Closed Carnival/.test(listText(adm, 'events-past-list')) && /Completed Lunch/.test(listText(adm, 'events-past-list')) && /Cancelled Trip/.test(listText(adm, 'events-past-list')) && !/Draft Workshop|Tea Dance/.test(listText(adm, 'events-past-list')));
  chk('2D-B: Past Events is strictly read-only (no action buttons, read-only note)', adm.$('events-past-list').querySelectorAll('button').length === 0 && /Read-only/.test(listText(adm, 'events-past-list')));
  chk('2D-B: Past RPC filter is [Closed, Completed, Cancelled]', JSON.stringify(lastMgmt(adm).params.p_lifecycle_statuses) === JSON.stringify(['Closed', 'Completed', 'Cancelled']));
  stf.$('ev-sub-past-btn').click(); await stf.wait(80);
  chk('2D-B: staff also sees Closed, Completed and Cancelled read-only in Past Events', stf.vis('ev-sub-past') && /Closed Carnival/.test(listText(stf, 'events-past-list')) && /Completed Lunch/.test(listText(stf, 'events-past-list')) && /Cancelled Trip/.test(listText(stf, 'events-past-list')) && !/Draft Workshop/.test(listText(stf, 'events-past-list')) && stf.$('events-past-list').querySelectorAll('button').length === 0);
  chk('2D-B: no lifecycle Publish/Close/Reopen/Cancel actions or terminal-edit buttons in lists', [...adm.$('events-section').querySelectorAll('#events-list button, #events-past-list button')].every(b => b.textContent === 'Edit' || b.textContent === 'Remove'));

  // Navigation all three screens (admin)
  adm.$('ev-sub-new-btn').click(); await adm.wait(20);
  const navNew = adm.vis('ev-sub-new') && !adm.vis('ev-sub-current') && !adm.vis('ev-sub-past');
  adm.$('ev-sub-past-btn').click(); await adm.wait(20);
  const navPast = !adm.vis('ev-sub-new') && !adm.vis('ev-sub-current') && adm.vis('ev-sub-past');
  adm.$('ev-sub-current-btn').click(); await adm.wait(40);
  const navCur = !adm.vis('ev-sub-new') && adm.vis('ev-sub-current') && !adm.vis('ev-sub-past');
  chk('2D-B: navigation between all three screens works cleanly', navNew && navPast && navCur);

  // Admin edit Draft/Open + Draft soft-delete rules
  const draftCard = adm.$('events-list').querySelector(`[data-lifecycle="Draft"]`);
  const openCard = adm.$('events-list').querySelector(`[data-lifecycle="Open"]`);
  chk('2D-B: Draft card offers Edit and Remove; Open card offers Edit but no Remove', !!draftCard.querySelector('button[onclick^="deleteEvent"]') && !!draftCard.querySelector('button[onclick^="editEvent"]') && !!openCard.querySelector('button[onclick^="editEvent"]') && !openCard.querySelector('button[onclick^="deleteEvent"]'));
  adm.w.editEvent(EV1.id); await adm.wait(20);
  chk('2D-B: Edit on Open event opens the form in edit mode (admin)', adm.vis('ev-sub-new') && adm.$('ev-form-title').textContent === 'Edit event' && adm.w.eval('editingEventId') === EV1.id);
  adm.w.resetEventForm();
  adm.$('ev-sub-current-btn').click(); await adm.wait(40);
  const softBefore = adm.callsOf('soft_delete_event').length;
  adm.w.deleteEvent(EV1.id);
  chk('2D-B: non-Draft soft-delete attempt is blocked before modal/RPC', !adm.vis('ev-remove-modal') && adm.callsOf('soft_delete_event').length === softBefore);
  adm.w.deleteEvent(EV_DRAFT.id);
  chk('2D-B: Draft Remove opens the existing confirmation modal', adm.vis('ev-remove-modal'));
  await adm.w.confirmEventRemoval();
  chk('2D-B: confirming Draft removal calls soft_delete_event and refreshes list', adm.callsOf('soft_delete_event').length === softBefore + 1 && adm.callsOf('soft_delete_event').slice(-1)[0].params.p_event_id === EV_DRAFT.id && !adm.vis('ev-remove-modal'));

  // Deleted excluded even from admin if RPC mis-returns is_deleted row
  const savedAdmHandler = adm.handlers.get_events_for_management;
  adm.handlers.get_events_for_management = async () => ({ data: [EV1, EV_DELETED_L, EV_DRAFT], error: null });
  await adm.w.loadEventsAdmin();
  chk('2D-B: deleted rows are excluded from rendered admin list', !/Deleted Draft Secret/.test(listText(adm)) && /Draft Workshop/.test(listText(adm)));

  // 9. Loading, empty and error states
  adm.handlers.get_events_for_management = savedAdmHandler;   // restore baseline for reference
  let finishLoadCur;
  adm.handlers.get_events_for_management = () => new Promise(r => { finishLoadCur = r; });
  const pendingCur = adm.w.loadEventsAdmin();
  await Promise.resolve();
  const loadingShown = /Loading current events/.test(listText(adm)) && adm.$('ev-current-refresh-btn').disabled;
  finishLoadCur({ data: [], error: null });
  await pendingCur;
  chk('2D-B: Current loading state appears during pending RPC and clears after empty response', loadingShown && !adm.$('ev-current-refresh-btn').disabled && /empty-state/.test(adm.$('events-list').innerHTML));
  adm.handlers.get_events_for_management = async () => ({ data: null, error: { message: 'Simulated management outage' } });
  const errRes = await adm.w.loadEventsAdmin();
  chk('2D-B: Current error state is shown with message and returns false', errRes === false && /Simulated management outage/.test(listText(adm)) && !!adm.$('events-list').querySelector('.message.error'));
  let finishLoadPast;
  adm.handlers.get_events_for_management = () => new Promise(r => { finishLoadPast = r; });
  const pendingPast = adm.w.loadPastEvents();
  await Promise.resolve();
  const pastLoading = /Loading past events/.test(listText(adm, 'events-past-list'));
  finishLoadPast({ data: null, error: { message: 'Past read failed' } });
  await pendingPast;
  chk('2D-B: Past loading and error states work', pastLoading && /Past read failed/.test(listText(adm, 'events-past-list')));
  adm.handlers.get_events_for_management = savedAdmHandler;

  // Search parameter forwarded
  adm.set('ev-current-search', 'Tea Dance');
  await adm.w.loadEventsAdmin();
  chk('2D-B: search text is passed as p_search to management RPC', lastMgmt(adm).params.p_search === 'Tea Dance');
  adm.set('ev-current-search', '');
  await adm.w.loadEventsAdmin();

  // 11, 12, 13. Creation validations, Stage 1 impact review, Stage 2C reason + upsert_event_v2 intact
  adm.$('ev-sub-new-btn').click(); await adm.wait(20);
  adm.w.resetEventForm();
  const upsBeforeValid = adm.callsOf('upsert_event_v2').length;
  await adm.w.saveEvent();
  const descRejected = adm.callsOf('upsert_event_v2').length === upsBeforeValid && /Description is required/.test(adm.$('ev-feedback').textContent);
  adm.set('ev-description', 'Validation Test'); adm.set('ev-date', TOM); adm.set('ev-start', '15:00'); adm.set('ev-end', '14:00'); adm.set('ev-venue', 'Hall');
  await adm.w.saveEvent();
  chk('2D-B: existing creation validations (required fields, end > start) still block save', descRejected && adm.callsOf('upsert_event_v2').length === upsBeforeValid && /End time must be after the start time/.test(adm.$('ev-feedback').textContent));

  // Stage 1 impact review using has_registration_history from management RPC
  const IMPACT_ID = 'dededede-dede-dede-dede-dededededede';
  const evImpact = { ...EV1, id: IMPACT_ID, description: 'Registered Impact Tea', has_registration_history: true, max_capacity: 50, registered_count: 3 };
  adm.w.eval('eventsAdminCache = ' + JSON.stringify([evImpact]));
  adm.w.editEvent(IMPACT_ID);
  const NEW_DATE = sgDay(3);
  adm.set('ev-date', NEW_DATE);
  adm.$('ev-date').dispatchEvent(new adm.w.Event('input', { bubbles: true }));
  chk('2D-B: Stage 1 impact-review panel activates via has_registration_history', !adm.$('ev-impact-panel').classList.contains('hidden'));
  const upsBeforeImpact = adm.callsOf('upsert_event_v2').length;
  await adm.w.saveEvent();
  const blockedWithoutAck = adm.callsOf('upsert_event_v2').length === upsBeforeImpact && /impact review/i.test(adm.$('ev-feedback').textContent);
  adm.$('ev-impact-reviewed').checked = true; adm.$('ev-impact-reviewed').dispatchEvent(new adm.w.Event('change'));
  adm.$('ev-impact-confirm').checked = true; adm.$('ev-impact-confirm').dispatchEvent(new adm.w.Event('change'));
  adm.set('ev-change-reason', 'Reschedule requested by organiser');
  adm.w.prompt = () => '';
  await adm.w.saveEvent();
  const impactPayload = (adm.callsOf('upsert_event_v2').slice(-1)[0] || { params: {} }).params;
  chk('2D-B: Stage 1 impact review blocks unacknowledged edits and passes flags/reason via upsert_event_v2', blockedWithoutAck && impactPayload.p_id === IMPACT_ID && impactPayload.p_impact_reviewed === true && impactPayload.p_confirm_impact === true && impactPayload.p_change_reason === 'Reschedule requested by organiser');

  // Stage 2C: terminal UI editing is NOT offered, but saveEvent upsert_event_v2 p_edit_reason handling stays intact
  adm.w.resetEventForm();
  adm.w.eval('eventsAdminCache = ' + JSON.stringify([EV_CLOSED_L]));
  chk('2D-B: terminal events cannot be opened for edit from UI cache', adm.w.editEvent(EV_CLOSED_L.id) === false && adm.w.eval('editingEventId') === null);
  adm.w.eval('eventsAdminCache = ' + JSON.stringify([EV_COMPLETED_L]));
  const termEditBlocked = !adm.w.editEvent(EV_COMPLETED_L.id) && adm.w.eval('editingEventId') === null;
  const closedOrig = { ...EV_CLOSED_L, has_registration_history: false };
  adm.w.eval('editingEventId = ' + JSON.stringify(EV_CLOSED_L.id) + '; editingEventOrig = ' + JSON.stringify(closedOrig));
  adm.set('ev-description', closedOrig.description + ' Revised');
  adm.set('ev-date', closedOrig.event_date); adm.set('ev-start', '14:00'); adm.set('ev-end', '16:00'); adm.set('ev-venue', closedOrig.venue);
  adm.w.prompt = () => '  Correcting historical description  ';
  const upsBeforeTerm = adm.callsOf('upsert_event_v2').length;
  await adm.w.saveEvent();
  const termPayload = (adm.callsOf('upsert_event_v2').slice(-1)[0] || { params: {} }).params;
  chk('2D-B: Stage 2C upsert_event_v2 p_edit_reason prompt and payload remain intact', termEditBlocked && adm.callsOf('upsert_event_v2').length === upsBeforeTerm + 1 && termPayload.p_edit_reason === 'Correcting historical description' && 'p_change_reason' in termPayload && Object.keys(termPayload).length === 15, JSON.stringify(termPayload));
  adm.w.prompt = () => '';
  adm.w.resetEventForm();

  chk('2D-B: zero script errors in dedicated admin/staff runs', adm.logs.length === 0 && stf.logs.length === 0, adm.logs.concat(stf.logs).join(' | '));

  chk('no script errors during the whole run', p.logs.length === 0 && s.logs.length === 0, p.logs.concat(s.logs).join(' | '));

  // =============== NRIC FUNCTION vs the real library ===============
  const lib = req('singapore-nric'); const NRIC = lib.NRIC || lib.default || lib;
  const isValid = p.w.isValidNRIC;   // the real extracted function, loaded from js/events-registration.js
  const libValid = x => { try { return new NRIC(x).isValid; } catch { return false; } };
  let agree = 0, total = 0; for (const pre of 'STFGM') for (let i = 0; i < 800; i++) { const d = String(Math.floor(Math.random() * 1e7)).padStart(7, '0'); for (const l of 'ABCDEFGHIJKLMNOPQRSTUVWXYZ') { total++; if (isValid(pre + d + l) === libValid(pre + d + l)) agree++; } }
  chk(`isValidNRIC agrees with the real library on all ${total} inputs`, agree === total, `${agree}/${total}`);

  console.log(`\n${results.filter(Boolean).length}/${results.length} UI checks passed`);
  process.exit(results.every(Boolean) ? 0 : 1);
})().catch(e => { console.error('HARNESS ERROR', e); process.exit(2); });
