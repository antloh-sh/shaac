const { JSDOM, VirtualConsole } = require('/tmp/t/node_modules/jsdom');
const fs = require('fs');
const PAGE = process.env.PAGE || '/mnt/user-data/outputs/index.html';
const html = fs.readFileSync(PAGE, 'utf8');
const papaSrc = fs.readFileSync('/tmp/t/node_modules/papaparse/papaparse.min.js', 'utf8');
const path = require('path');
const pageDir = path.dirname(PAGE);
// Load local scripts in their original order; keep excluding remote CDN scripts and auth-config.js.
const localScripts = [];
html.replace(/<script[^>]*\ssrc=["']([^"']+)["'][^>]*><\/script>/g, (m, src) => {
  if (/^(https?:)?\/\//.test(src)) return m;            // remote CDN scripts stay excluded
  const clean = src.split(/[?#]/)[0];                     // strip query string / fragment
  if (clean === 'auth-config.js') return m;               // auth stubbed in beforeParse
  const abs = path.resolve(pageDir, clean);
  try { localScripts.push(fs.readFileSync(abs, 'utf8')); }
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
const EV1   = ev('11111111-1111-1111-1111-111111111111', { description: 'Tea Dance', max_capacity: 2, registered_count: 1, waitlisted_count: 1, suitable_for: ['Robust seniors'] });
const EV_BND = ev('44444444-4444-4444-4444-444444444444', { description: 'Boundary Event', in_boundary_only: true, registration_closes_at: FUTURE });
const EV_CLOSED = ev('55555555-5555-5555-5555-555555555555', { description: 'Closed Event', registration_closes_at: PAST });
const EV_UNL = ev('66666666-6666-6666-6666-666666666666', { description: 'Open Day' });
const EV_PAST = ev('22222222-2222-2222-2222-222222222222', { description: 'Old Outing', event_date: YDAY, registered_count: 5 });
const EV_XSS = ev('33333333-3333-3333-3333-333333333333', { description: '<img src=x onerror=alert(1)>', venue: '<b>bold</b>' });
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
    get_event_registrations: async () => ({ data: [R1, R2, R3], error: null }),
    search_residents_for_event: async () => ({ data: [PRIMARY], error: null }),
    get_household_members_for_registration: async () => ({ data: [PRIMARY, M_WIFE, M_SON, M_NODOB, M_ALREADY], error: null }),
    register_for_event: async () => ({ data: { id: 'new', status: 'Registered', outside_boundary: false, membershipstatus: 'Joined' }, error: null }),
  });
  const vc = new VirtualConsole(); vc.on('jsdomError', e => logs.push(String(e.message).slice(0, 140)));
  const dom = new JSDOM(pageHtml, { runScripts: 'dangerously', url: 'https://antloh-sh.github.io/shaac/', pretendToBeVisual: true, virtualConsole: vc,
    beforeParse(w) { w.supabaseClient = supabaseClient; w.resetIdleTimer = () => {}; w.signOut = async () => {};
      w.confirm = t => { confirms.push(t); return w.__confirmAnswer !== false; }; w.prompt = () => ''; w.URL.createObjectURL = b => { w.__blob = b; return 'blob:x'; }; w.URL.revokeObjectURL = () => {};
      w.HTMLAnchorElement.prototype.click = function () { downloads.push({ name: this.download }); }; w.eval(papaSrc); localScripts.forEach(s => w.eval(s)); } });
  const w = dom.window; await wait(700);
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
  chk('staff sees only Search + Registration', s.vis('register-tab-btn') && !['events', 'activity', 'admin', 'etl'].some(x => s.vis(x + '-tab-btn')));

  // =============== SUB-TABS ===============
  await p.pick(EV1);
  chk('Registration opens on "New Registration" by default', p.vis('reg-sub-new') && !p.vis('reg-sub-list') && p.sub() === 'reg-sub-new');
  chk('New Registration holds: event picker, past-events box, event info, search, form', p.vis('reg-sub-new') && ['reg-event-select', 'reg-include-past', 'reg-event-info', 'reg-search-input', 'reg-form-box'].every(id => p.$('reg-sub-new').contains(p.$(id))));
  chk('Registrations tab holds: summary, export, list (not the form)', p.$('reg-sub-list').contains(p.$('reg-summary')) && p.$('reg-sub-list').contains(p.$('reg-export-btn')) && p.$('reg-sub-list').contains(p.$('reg-list')) && !p.$('reg-sub-list').contains(p.$('reg-form-box')));
  p.$('reg-sub-list-btn').click();
  chk('switching shows the list with the event name and the 3 registrations', p.vis('reg-sub-list') && !p.vis('reg-sub-new') && /Tea Dance/.test(p.$('reg-list-eventline').textContent) && p.$('reg-list').querySelectorAll('.reg-card').length === 3);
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
  chk('summary toast lists registered / waitlisted / skipped names; no membership status', p.last().text === 'Registered: TAN AH KOW. Added to the waitlist: LIM MEI LING. Skipped (already registered): TAN JUNIOR.' && p.last().type === 'success', p.last().text);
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
  chk('saving an edit calls update_event_registration, then shows the Registrations tab', (p.callsOf('update_event_registration')[0] || { params: {} }).params.p_reg_id === R2.id && p.sub() === 'reg-sub-list' && /updated/.test(p.$('reg-list-feedback').textContent));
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
  chk('resident INSIDE: no banner