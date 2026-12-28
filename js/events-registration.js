    // ─────────────────────────────────────────────
    //  EVENTS & REGISTRATION
    // ─────────────────────────────────────────────
    // Edit this list to change the "Suitable for" checkboxes on the Events form.
    const EVENT_SUITABLE_FOR = ['Robust seniors', 'Frail seniors', 'Wheelchair Users'];
    const UNLIMITED_CAPACITY = 999;                        // must match the database (999 = unlimited)
    const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

    let currentUserRole    = null;
    let nricWasAutofilled  = false;   // true only while the NRIC came from a resident search result
    let editingRegId       = null;
    let editingEventId     = null;
    let editingEventOrig   = null;    // Stage 1: snapshot of event when opened for editing
    let impactReviewSignatures = { review: null, confirm: null };  // protected values acknowledged by each checkbox
    let regSelectedEventId = null;
    let regEventsCache     = [];
    let regListCache       = [];
    let residentResults    = [];     // results currently shown in the pop-up
    let householdCache     = {};     // householdid -> array of members, or an error string
    let pendingHousehold   = [];     // extra household members ticked in the pop-up, to register together
    let regActiveSubTab    = 'reg-sub-new';
    let regBoundaryOriginal = null;  // boundary flag of the person put into the form (true / false / null = unknown)
    let regBoundaryState    = null;  // ...which becomes unknown (null) if the postal code is edited
    let regPostalAtFill     = '';
    let eventsAdminCache   = [];
    let eventsPastCache    = [];
    let eventsActiveSubTab = 'ev-sub-current';
    let evCurrentRequestSeq = 0;
    let evPastRequestSeq    = 0;
    let pendingRemoveEventId = null;
    let removeEventInProgress = false;
    let evRemoveLastFocus  = null;
    let newRegistrationInProgress = false;
    let cancelRegistrationInProgress = false;
    let cancellationButtonStates = null;
    let promotionInProgress = false;
    let promotionButtonStates = null;

    // NRIC / FIN check: format + checksum only (does not prove the person exists).
    // Ported from samliew/singapore-nric. S/T/F/G read the check table from the start;
    // M-series FINs read theirs from the other end (index = 10 - index).
    function isValidNRIC(nric) {
        const s = String(nric || '').trim().toUpperCase();
        if (!/^[STFGM]\d{7}[A-Z]$/.test(s)) return false;
        const prefix = s[0], digits = s.slice(1, 8), check = s[8];
        const weights = [2, 7, 6, 5, 4, 3, 2];
        let sum = 0;
        for (let i = 0; i < 7; i++) sum += Number(digits[i]) * weights[i];
        const offset = { S: 0, T: 4, F: 0, G: 4, M: 3 }[prefix];
        const tables = { S: 'JZIHGFEDCBA', T: 'JZIHGFEDCBA', F: 'XWUTRQPNMLK', G: 'XWUTRQPNMLK', M: 'KLJNPQRTUWX' };
        let idx = (sum + offset) % 11;
        if (prefix === 'M') idx = 10 - idx;
        return tables[prefix][idx] === check;
    }

    // ---- helpers ----
    function todaySG() { return new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Singapore' }); }
    function fmtEventDate(iso) {
        if (!iso) return '';
        const [y, m, d] = String(iso).split('-').map(Number);
        return new Date(Date.UTC(y, m - 1, d)).toLocaleDateString('en-SG', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' });
    }
    function fmtTime(t) { return t ? String(t).slice(0, 5) : ''; }
    function isPastEvent(ev) { return !!ev && ev.event_date < todaySG(); }
    function eventLabel(ev) { return `${fmtEventDate(ev.event_date)}, ${fmtTime(ev.start_time)} - ${ev.description}`; }
    function capacityText(ev) {
        return ev.max_capacity >= UNLIMITED_CAPACITY
            ? `${ev.registered_count} registered (unlimited)`
            : `${ev.registered_count} / ${ev.max_capacity} registered`;
    }
    function ageText(dob) { return dob ? `${calcAge(dob)} yrs` : 'age unknown'; }

    // Singapore-time helpers for the registration closing time (stored as a UTC timestamp)
    function fmtSGT(iso) {
        if (!iso) return '';
        const d = new Date(iso);
        if (isNaN(d.getTime())) return '';
        return d.toLocaleString('en-SG', { timeZone: 'Asia/Singapore', day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false });
    }
    function isoToSgtInput(iso) {                      // UTC timestamp -> value for <input type="datetime-local">, in SGT
        if (!iso) return '';
        const d = new Date(iso);
        if (isNaN(d.getTime())) return '';
        return d.toLocaleString('sv-SE', { timeZone: 'Asia/Singapore', hour12: false }).replace(' ', 'T').slice(0, 16);
    }
    function sgtInputToIso(local) {                    // "YYYY-MM-DDTHH:mm" typed as SGT -> UTC timestamp (null = empty, undefined = invalid)
        if (!local) return null;
        const d = new Date(local + '+08:00');
        return isNaN(d.getTime()) ? undefined : d.toISOString();
    }
    function regClosedAlready(ev) {
        return !!(ev && ev.registration_closes_at && new Date(ev.registration_closes_at).getTime() < Date.now());
    }

    function membershipChip(status) {
        const s = status || 'Not on record';
        const cls = { joined: 'chip-joined', pending: 'chip-pending', terminated: 'chip-terminated', withdrawn: 'chip-terminated' }[s.toLowerCase()] || 'chip-none';
        return `<span class="chip ${cls}">${sanitise(s)}</span>`;
    }
    function statusChip(status) {
        const cls = { Registered: 'chip-registered', Waitlisted: 'chip-waitlisted', Cancelled: 'chip-cancelled' }[status] || 'chip-none';
        return `<span class="chip ${cls}">${sanitise(status)}</span>`;
    }
    function boundaryChip(text) { return `<span class="chip chip-boundary">${sanitise(text || '⚠️ Outside Service Boundary')}</span>`; }
    function eventTypeChip(ev) {
        return ev.in_boundary_only ? '<span class="chip chip-boundary">📍 In-boundary only</span>' : '<span class="chip chip-none">🌐 Open to all</span>';
    }
    function closingLine(ev) {
        if (!ev.registration_closes_at) return '⏰ No closing date';
        return `${regClosedAlready(ev) ? '⏰ Registration closed on' : '⏰ Registration closes'} ${fmtSGT(ev.registration_closes_at)} SGT`;
    }
    function setSelectValue(sel, value) {
        const v = value || '';
        if (v && ![...sel.options].some(o => o.value === v)) {
            const opt = document.createElement('option'); opt.value = v; opt.textContent = v; sel.appendChild(opt);
        }
        sel.value = v;
    }
    function notifyInline(elId, text, type) {
        const el = document.getElementById(elId);
        el.textContent = text;
        el.className = `message ${type}`;
        if (el.scrollIntoView) el.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    }
    // Messages appear under whichever Registration sub-tab is open
    function regNotify(text, type) {
        showMsg(text, type);
        notifyInline(regActiveSubTab === 'reg-sub-list' ? 'reg-list-feedback' : 'reg-feedback', text, type);
    }
    function evNotify(text, type) {
        showMsg(text, type);
        notifyInline('ev-feedback', text, type);
        const listFbId = eventsActiveSubTab === 'ev-sub-past' ? 'ev-past-feedback' : 'ev-current-feedback';
        const listFb = document.getElementById(listFbId);
        if (listFb) {
            listFb.textContent = text;
            listFb.className = text ? `message ${type}` : 'message hidden';
        }
    }
    function friendlyError(msg) {
        if (msg === 'EVENT_ENDED')         return 'this event has already taken place';
        if (msg === 'EVENT_NOT_FOUND')     return 'this event is no longer available';
        if (msg === 'REGISTRATION_CLOSED') return 'registration for this event has closed';
        if (msg === 'CAPACITY_REDUCTION_BELOW_REGISTERED') return 'new capacity cannot be lower than current registered count';
        if (msg === 'REASON_REQUIRED')     return 'a reason is required for this change';
        if (msg === 'EVENT_FULL')          return 'event is already at full capacity';
        if (msg === 'NOT_FIRST_WAITLISTED') return 'only the first waitlisted member in FIFO order can be promoted';
        return msg || 'something went wrong';
    }

    // CSV cell: quote when needed, and defuse spreadsheet formulas (=, @, or +/- that is not a phone number)
    function csvCell(v) {
        let s = v === null || v === undefined ? '' : String(v);
        if (/^[=@\t\r]/.test(s) || (/^[+-]/.test(s) && !/^[+-]?[\d\s()-]+$/.test(s))) s = "'" + s;
        return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
    }
    function downloadCSV(filename, headers, rows) {
        const body = [headers.map(csvCell).join(','), ...rows.map(r => r.map(csvCell).join(','))].join('\n');
        const blob = new Blob(['\uFEFF' + body], { type: 'text/csv;charset=utf-8;' });
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        a.href = url; a.download = filename;
        document.body.appendChild(a); a.click(); document.body.removeChild(a);
        URL.revokeObjectURL(url);
    }

    function initEventUI() {
        renderSuitableCheckboxes([]);
        const nric = document.getElementById('reg-nric');
        if (nric) nric.addEventListener('input', () => {
            nricWasAutofilled = false;              // typed by hand: validate the checksum on submit
            pendingHousehold = [];                  // the ticked household members belonged to the person picked from the pop-up
            regBoundaryOriginal = null; regBoundaryState = null;
            updateNricHint(); renderMultiSummary(); updateBoundaryWarning();
        });
        const dob = document.getElementById('reg-dob');
        if (dob) { dob.addEventListener('input', updateRegAge); dob.addEventListener('change', updateRegAge); }
        const postal = document.getElementById('reg-postal');
        if (postal) postal.addEventListener('input', () => {
            // the boundary flag belongs to the postal code on record; a different postal code makes it unknown
            regBoundaryState = (postal.value.trim() === regPostalAtFill) ? regBoundaryOriginal : null;
            updateBoundaryWarning();
        });
        const name = document.getElementById('reg-fullname');
        if (name) name.addEventListener('input', () => { renderMultiSummary(); updateBoundaryWarning(); });
        const search = document.getElementById('reg-search-input');
        if (search) search.addEventListener('keyup', e => { if (e.key === 'Enter') searchResidentsForEvent(); });
        document.addEventListener('keydown', e => {
            const modal = document.getElementById('resident-search-modal');
            if (e.key === 'Escape' && modal && !modal.classList.contains('hidden')) closeResidentModal();
        });

        // Stage 1: live impact-review updates when editing an event
        ['ev-description', 'ev-date', 'ev-start', 'ev-end', 'ev-venue', 'ev-closes', 'ev-capacity'].forEach(id => {
            const el = document.getElementById(id);
            if (el) {
                el.addEventListener('input', refreshEventImpactReview);
                el.addEventListener('change', refreshEventImpactReview);
            }
        });
        const evUnlim = document.getElementById('ev-unlimited');
        if (evUnlim) evUnlim.addEventListener('change', refreshEventImpactReview);
        const impactReviewedCb = document.getElementById('ev-impact-reviewed');
        if (impactReviewedCb) impactReviewedCb.addEventListener('change', () => {
            impactReviewSignatures.review = impactReviewedCb.checked ? impactReviewKeys(getProposedEventValues()).reviewKey : null;
        });
        const impactConfirmCb = document.getElementById('ev-impact-confirm');
        if (impactConfirmCb) impactConfirmCb.addEventListener('change', () => {
            impactReviewSignatures.confirm = impactConfirmCb.checked ? impactReviewKeys(getProposedEventValues()).confirmKey : null;
        });

        // Event removal confirmation modal: Escape cancels (never confirms) and Tab stays inside the dialog
        document.addEventListener('keydown', e => {
            const modal = document.getElementById('ev-remove-modal');
            if (!modal || modal.classList.contains('hidden') || e.key !== 'Escape') return;
            e.preventDefault();
            closeEventRemovalModal();
        });
        const evRemoveModal = document.getElementById('ev-remove-modal');
        if (evRemoveModal) evRemoveModal.addEventListener('keydown', e => {
            if (e.key !== 'Tab') return;
            const buttons = [...evRemoveModal.querySelectorAll('button')].filter(b => !b.disabled);
            if (!buttons.length) { e.preventDefault(); evRemoveModal.focus(); return; }
            const first = buttons[0], last = buttons[buttons.length - 1];
            if (e.shiftKey && (document.activeElement === first || document.activeElement === evRemoveModal)) {
                e.preventDefault(); last.focus();
            } else if (!e.shiftKey && (document.activeElement === last || document.activeElement === evRemoveModal)) {
                e.preventDefault(); first.focus();
            }
        });
    }

    // ───────── Registration tab: sub-tabs ─────────
    function switchRegSubTab(id) {
        regActiveSubTab = id;
        ['reg-sub-new', 'reg-sub-list'].forEach(x => document.getElementById(x).classList.toggle('hidden', x !== id));
        [['reg-sub-new', 'reg-sub-new-btn'], ['reg-sub-list', 'reg-sub-list-btn']].forEach(([tab, btnId]) => {
            const b = document.getElementById(btnId);
            b.style.background = tab === id ? '#8b5cf6' : '#e2e8f0';
            b.style.color      = tab === id ? 'white'   : '#475569';
        });
    }

    // ───────── Registration tab: New Registration ─────────
    function updateNricHint() {
        const show = !editingRegId && !nricWasAutofilled && document.getElementById('reg-nric').value.trim() !== '';
        document.getElementById('reg-nric-hint').classList.toggle('hidden', !show);
    }
    function updateRegAge() {
        const dob = document.getElementById('reg-dob').value;
        document.getElementById('reg-age').value = dob ? String(calcAge(dob)) : '';
    }
    // Yellow warning on events limited to people inside the service boundary (never blocks registering)
    function updateBoundaryWarning() {
        const ev = regEventsCache.find(e => e.id === regSelectedEventId);
        const hasPerson = document.getElementById('reg-nric').value.trim() !== '' || document.getElementById('reg-fullname').value.trim() !== '';
        const show = !!ev && ev.in_boundary_only && hasPerson && regBoundaryState !== true;
        document.getElementById('reg-boundary-warning').classList.toggle('hidden', !show);
    }

    // 4D: independent generations for event choices and registrations.
    let regEventsRequestSeq = 0;
    let regListRequestSeq = 0;
    let regListLoadedEventId = null;
    const regListsByEvent = new Map();

    function regListFeedback(text, type) {
        const el = document.getElementById('reg-list-feedback');
        el.textContent = text;
        el.className = text ? `message ${type}` : 'message hidden';
    }
    function showSelectedRegistrationState() {
        const id = regSelectedEventId;
        const saved = id && regListsByEvent.get(id);
        regListLoadedEventId = saved ? id : null;
        regListCache = saved ? saved.slice() : [];
        if (id && regEventsCache.some(e => e.id === id)) {
            renderRegistrations();
            if (!saved) {
                document.getElementById('reg-list').innerHTML = '';
                document.getElementById('reg-summary').textContent = 'Registrations not loaded.';
                document.getElementById('reg-export-btn').classList.add('hidden');
            }
        } else {
            document.getElementById('reg-list').innerHTML = '';
            document.getElementById('reg-summary').textContent = '';
            document.getElementById('reg-export-btn').classList.add('hidden');
        }
    }
    async function loadRegistrationEvents() {
        const request = ++regEventsRequestSeq;
        ++regListRequestSeq; // Preserve 4D invalidation of reads from an older event/filter snapshot.
        const select = document.getElementById('reg-event-select');
        const includePast = document.getElementById('reg-include-past').checked;
        const isCurrent = () => request === regEventsRequestSeq &&
            includePast === document.getElementById('reg-include-past').checked;

        regListFeedback('Loading events...', 'warn');
        try {
            const { data, error } = await supabaseClient.rpc('get_active_events', { include_past: includePast });
            if (!isCurrent()) return null;
            if (error) throw error;
            if (!Array.isArray(data)) throw new Error('Unexpected event list response.');

            regEventsCache = data;
            const previous = regSelectedEventId;
            const selectedEventMissing = !!previous && !data.some(e => e.id === previous);
            select.innerHTML = data.length
                ? '<option value="" disabled>-- Choose an event --</option>' +
                  data.map(ev => '<option value="' + sanitise(ev.id) + '">' + sanitise(eventLabel(ev)) + '</option>').join('')
                : '<option value="" disabled selected>-- No events available --</option>';

            if (previous && !selectedEventMissing) {
                select.value = previous;
            } else {
                regSelectedEventId = null;
                ++regListRequestSeq;
                select.selectedIndex = 0;
                showSelectedRegistrationState();
                if (selectedEventMissing) regListFeedback('The previously selected event is no longer available.', 'warn');
                else regListFeedback('', '');
            }

            renderRegEventPanel();
            if (!isCurrent()) return null;
            if (selectedEventMissing) return false;

            if (regSelectedEventId) {
                if (!regEventsCache.some(e => e.id === regSelectedEventId)) return false;
                const listResult = await loadRegistrations();
                return isCurrent() ? listResult : null;
            }

            // No event is selected, so no registration-list request is required.
            return isCurrent() ? true : null;
        } catch (err) {
            if (!isCurrent()) return null;
            regListFeedback('Could not refresh events: ' + ((err && err.message) || 'unexpected error') + '. Existing information may be outdated.', 'error');
            return false;
        }
    }

    function onRegEventChange() {
        if (newRegistrationInProgress) {
            document.getElementById('reg-event-select').value = regSelectedEventId || '';
            return;
        }
        const id = document.getElementById('reg-event-select').value || null;
        if (id !== regSelectedEventId) {
            regSelectedEventId = id;
            resetRegistrationForm();
            closeResidentModal();
            document.getElementById('reg-search-results').innerHTML = '';
            document.getElementById('reg-search-input').value = '';
            ++regListRequestSeq;
            showSelectedRegistrationState();
            regListFeedback('', '');
        }
        switchRegSubTab('reg-sub-new');
        renderRegEventPanel();
        if (regSelectedEventId) loadRegistrations();
    }

    function renderRegEventPanel() {
        const info = document.getElementById('reg-event-info');
        const entry = document.getElementById('reg-entry-box');
        const listWrap = document.getElementById('reg-list-wrap');
        const listEmpty = document.getElementById('reg-list-empty');
        const ev = regEventsCache.find(e => e.id === regSelectedEventId);
        if (!ev) {
            info.classList.add('hidden'); entry.classList.add('hidden');
            listWrap.classList.add('hidden'); listEmpty.classList.remove('hidden');
            return;
        }
        const past = isPastEvent(ev);
        const suitable = (ev.suitable_for || []).map(s => `<span class="chip chip-none">${sanitise(s)}</span>`).join('');
        info.innerHTML =
            `<div style="font-weight:700;">${sanitise(ev.description)}</div>` +
            `<div class="sub">${sanitise(fmtEventDate(ev.event_date))} · ${sanitise(fmtTime(ev.start_time))}-${sanitise(fmtTime(ev.end_time))} · ${sanitise(ev.venue)}</div>` +
            `<div class="sub">${sanitise(capacityText(ev))}${ev.waitlisted_count > 0 ? ' · ' + sanitise(String(ev.waitlisted_count)) + ' waitlisted' : ''}</div>` +
            `<div class="sub">${sanitise(closingLine(ev))}</div>` +
            `<div style="margin-top:6px;">${eventTypeChip(ev)}${suitable}</div>` +
            (ev.note ? `<div class="sub">📝 ${sanitise(ev.note)}</div>` : '') +
            (past ? '<div class="sub" style="color:#b45309;font-weight:600;margin-top:6px;">This event has taken place - registrations are view / export only.</div>' : '');
        info.classList.remove('hidden');
        entry.classList.toggle('hidden', past);
        document.getElementById('reg-list-eventline').innerHTML =
            `<strong>${sanitise(ev.description)}</strong> <span class="sub">· ${sanitise(fmtEventDate(ev.event_date))}</span>`;
        listWrap.classList.remove('hidden'); listEmpty.classList.add('hidden');
        updateBoundaryWarning();
    }

    // ───────── Resident search pop-up ─────────
    function openResidentModal() { document.getElementById('resident-search-modal').classList.remove('hidden'); }
    function closeResidentModal() {
        const m = document.getElementById('resident-search-modal');
        if (!m) return;
        m.classList.add('hidden');
        document.getElementById('resident-modal-list').innerHTML = '';
        residentResults = [];
    }

    async function searchResidentsForEvent() {
        const box = document.getElementById('reg-search-results');
        const term = document.getElementById('reg-search-input').value.trim();
        box.innerHTML = '';
        if (term.length < 2) { box.innerHTML = '<p class="sub">Enter at least 2 characters.</p>'; return; }
        box.innerHTML = '<p class="sub">Searching...</p>';
        const { data, error } = await supabaseClient.rpc('search_residents_for_event', { search_term: term });
        box.innerHTML = '';
        if (error) { regNotify(error.message, 'error'); return; }
        residentResults = data || [];
        if (residentResults.length === 0) {
            box.innerHTML = '<p class="sub">No residents found. You can type the details in manually below.</p>';
            return;
        }
        renderResidentModal();
        openResidentModal();
        loadHouseholdsForModal();
    }

    function renderResidentModal() {
        document.getElementById('resident-modal-list').innerHTML = residentResults.map((r, i) => `
            <div class="reg-card resident-card" id="rc-${i}">
                <div onclick="selectResident(${i})" style="cursor:pointer;">
                    <div style="display:flex;justify-content:space-between;gap:8px;">
                        <strong>${sanitise(r.fullnamenative)}</strong>
                        <span>${r.membershipstatus ? membershipChip(r.membershipstatus) : ''}${r.is_in_boundary === false ? boundaryChip() : ''}</span>
                    </div>
                    <div class="sub">${sanitise(r.nric)} · ${sanitise(ageText(r.dateofbirth))} · ${sanitise(r.mobilephone || r.homephone || 'no phone')}</div>
                    <div class="sub">${sanitise(r.fulladdress || '')}</div>
                </div>
                <div class="hh-box hidden" id="hh-${i}" onclick="event.stopPropagation()"></div>
                <div class="reg-actions"><button style="background:#8b5cf6;" onclick="selectResident(${i})">Select</button></div>
            </div>`).join('');
    }

    // Look up everyone who shares a household ID with each result and show them with tick boxes
    async function loadHouseholdsForModal() {
        const snapshot = residentResults;
        await Promise.all(snapshot.map(async r => {
            const hid = r.householdid;
            if (!hid || householdCache[hid] !== undefined) return;
            try {
                const { data, error } = await supabaseClient.rpc('get_household_members_for_registration', { p_householdid: hid });
                householdCache[hid] = error ? String(error.message || 'Could not load the household') : (data || []);
            } catch (e) { householdCache[hid] = 'Could not load the household'; }
        }));
        if (snapshot !== residentResults) return;               // the pop-up was closed or replaced meanwhile
        snapshot.forEach((r, i) => renderHouseholdBox(i));
    }

    function registeredStatusFor(nric) {
        const reg = regListCache.find(x => x.nric === nric && x.status !== 'Cancelled');
        return reg ? reg.status : null;
    }

    function renderHouseholdBox(i) {
        const r = residentResults[i];
        const box = document.getElementById('hh-' + i);
        if (!r || !box || !r.householdid) return;
        const cached = householdCache[r.householdid];
        if (typeof cached === 'string') {                       // an error, e.g. a household that is too large to list
            box.innerHTML = `<div class="sub">${sanitise(cached)}</div>`; box.classList.remove('hidden'); return;
        }
        const others = (cached || []).filter(m => m.nric !== r.nric);
        if (others.length === 0) { box.classList.add('hidden'); return; }
        box.innerHTML = `<div class="sub" style="font-weight:600;margin-bottom:4px;">🏠 Household members - tick to register together with ${sanitise(r.fullnamenative)}</div>` +
            others.map(m => {
                const already = registeredStatusFor(m.nric);
                const noDob = !m.dateofbirth;
                const disabled = already || noDob;
                return `<label class="hh-row${disabled ? ' hh-disabled' : ''}">
                    <input type="checkbox" class="hh-cb" value="${sanitise(m.nric)}" ${disabled ? 'disabled' : ''}>
                    <span><strong>${sanitise(m.fullnamenative)}</strong>
                        <span class="sub">${sanitise(m.nric)} · ${sanitise(ageText(m.dateofbirth))}</span>
                        ${m.is_in_boundary === false ? boundaryChip() : ''}
                        ${already ? statusChip(already) : ''}
                        ${noDob && !already ? '<span class="sub"> · no date of birth - register separately</span>' : ''}</span>
                </label>`;
            }).join('');
        box.classList.remove('hidden');
    }

    function selectResident(i) {
        const r = residentResults[i];
        if (!r) return;
        const ticked = [...document.querySelectorAll(`#hh-${i} .hh-cb:checked`)].map(cb => cb.value);
        const extras = (Array.isArray(householdCache[r.householdid]) ? householdCache[r.householdid] : [])
            .filter(m => ticked.includes(m.nric) && m.nric !== r.nric);
        closeResidentModal();
        populateRegistrationForm(r);
        pendingHousehold = extras;
        renderMultiSummary();
    }

    function renderMultiSummary() {
        const el = document.getElementById('reg-multi-summary');
        if (!el) return;
        if (!pendingHousehold.length) { el.innerHTML = ''; el.classList.add('hidden'); return; }
        const primary = document.getElementById('reg-fullname').value.trim() || 'this person';
        el.innerHTML = `Registering ${pendingHousehold.length + 1} members: <strong>${sanitise(primary)}</strong> (primary), ` +
            pendingHousehold.map(m => sanitise(m.fullnamenative)).join(', ') + '. ' +
            '<button class="secondary-btn" style="width:auto;padding:4px 10px;margin:0 0 0 6px;font-size:0.8rem;" onclick="clearHouseholdSelection()">Clear extras</button>';
        el.classList.remove('hidden');
    }
    function clearHouseholdSelection() { pendingHousehold = []; renderMultiSummary(); }

    function populateRegistrationForm(r) {
        setEditMode(null);
        pendingHousehold = [];
        document.getElementById('reg-nric').value     = r.nric || '';
        document.getElementById('reg-fullname').value = r.fullnamenative || '';
        document.getElementById('reg-dob').value      = r.dateofbirth || '';              // may be empty: staff then type it in
        setSelectValue(document.getElementById('reg-gender'), r.gender || '');
        document.getElementById('reg-contact').value  = r.mobilephone || r.homephone || '';
        document.getElementById('reg-postal').value   = r.postalcode || '';
        document.getElementById('reg-dietary').value  = 'Regular';
        document.getElementById('reg-comments').value = '';
        updateRegAge();
        nricWasAutofilled = true;                       // trusted: it came from the database
        updateNricHint();
        regBoundaryOriginal = (r.is_in_boundary === true || r.is_in_boundary === false) ? r.is_in_boundary : null;
        regBoundaryState    = regBoundaryOriginal;
        regPostalAtFill     = (r.postalcode || '').trim();
        const chips = (r.membershipstatus ? membershipChip(r.membershipstatus) : '') + (r.is_in_boundary === false ? boundaryChip() : '');
        const line = document.getElementById('reg-membership-line');
        line.innerHTML = chips;
        line.classList.toggle('hidden', !chips);
        hideDuplicatePanel();
        document.getElementById('reg-feedback').classList.add('hidden');
        renderMultiSummary();
        updateBoundaryWarning();
        const box = document.getElementById('reg-form-box');
        if (box.scrollIntoView) box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    }

    function setEditMode(id) {
        editingRegId = id;
        const banner = document.getElementById('reg-edit-banner');
        const nric = document.getElementById('reg-nric');
        if (id) {
            const reg = regListCache.find(r => r.id === id);
            banner.innerHTML = `Editing the registration for <strong>${sanitise(reg ? reg.fullname : '')}</strong> ` +
                `<button class="secondary-btn" style="width:auto;padding:6px 12px;margin:6px 0 0;" onclick="resetRegistrationForm()">Cancel edit</button>`;
            banner.classList.remove('hidden');
            nric.readOnly = true;
            document.getElementById('reg-submit-btn').textContent = 'Save changes';
            document.getElementById('reg-form-title').textContent = 'Edit registration';
        } else {
            banner.classList.add('hidden');
            nric.readOnly = false;
            document.getElementById('reg-submit-btn').textContent = 'Register';
            document.getElementById('reg-form-title').textContent = 'Registration details';
        }
        updateNricHint();
    }

    function resetRegistrationForm() {
        ['reg-nric', 'reg-fullname', 'reg-dob', 'reg-age', 'reg-contact', 'reg-postal', 'reg-comments']
            .forEach(id => { document.getElementById(id).value = ''; });
        document.getElementById('reg-gender').value = '';
        document.getElementById('reg-dietary').value = 'Regular';
        nricWasAutofilled = false;
        pendingHousehold = [];
        regBoundaryOriginal = null; regBoundaryState = null; regPostalAtFill = '';
        setEditMode(null);
        const line = document.getElementById('reg-membership-line');
        line.innerHTML = ''; line.classList.add('hidden');
        hideDuplicatePanel();
        renderMultiSummary();
        updateBoundaryWarning();
        document.getElementById('reg-feedback').classList.add('hidden');
    }

    function hideDuplicatePanel() {
        const p = document.getElementById('reg-duplicate-panel');
        p.innerHTML = ''; p.classList.add('hidden');
    }
    function showDuplicatePanel(regId, status, name) {
        const p = document.getElementById('reg-duplicate-panel');
        const safeName = sanitise(name || 'This person');
        let html = `<div style="font-weight:700;">${safeName} is already ${sanitise(status || 'registered')} for this event.</div>`;
        if (UUID_RE.test(regId || '')) {
            html += `<div class="reg-actions">
                <button style="background:#475569;" onclick="highlightRegistration('${regId}')">View</button>
                <button style="background:#8b5cf6;" onclick="startEditRegistration('${regId}')">Update details</button>
                <button style="background:#dc2626;" onclick="promptCancelRegistration('${regId}')">Cancel registration</button>
            </div>`;
        }
        p.innerHTML = html;
        p.classList.remove('hidden');
        applyCancellationButtonLock();
        if (p.scrollIntoView) p.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    }

    // Snapshot each control's original disabled state; never enable a control that was disabled before submission.
    function lockNewRegistrationControls() {
        const controls = [...document.querySelectorAll('#reg-entry-box input, #reg-entry-box select, #reg-entry-box textarea, #reg-entry-box button'),
            ...document.querySelectorAll('#reg-event-select, #reg-include-past, #reg-sub-new-btn, #reg-sub-list-btn, #resident-search-modal input, #resident-search-modal button')];
        const original = new Map();
        controls.forEach(control => {
            if (original.has(control)) return;
            original.set(control, control.disabled);
            control.disabled = true;
        });
        return () => original.forEach((wasDisabled, control) => { control.disabled = wasDisabled; });
    }
    async function submitRegistration() {
        if (newRegistrationInProgress) return;
        const ev = regEventsCache.find(e => e.id === regSelectedEventId);
        if (!ev) return regNotify('Please choose an event first.', 'error');
        if (isPastEvent(ev)) return regNotify('This event has already taken place.', 'error');

        const nricField = document.getElementById('reg-nric');
        const nric      = nricField.value.trim().toUpperCase();
        const fullname  = document.getElementById('reg-fullname').value.trim();
        const dob       = document.getElementById('reg-dob').value;

        if (!editingRegId) {
            if (!nric) return regNotify('NRIC is required.', 'error');
            if (!nricWasAutofilled && !isValidNRIC(nric)) {
                return regNotify('Invalid NRIC checksum. Please verify the number.', 'error');
            }
        }
        if (!fullname) return regNotify('Full name is required.', 'error');
        if (!dob)      return regNotify('Date of birth is required.', 'error');
        nricField.value = nric;

        const dietary  = document.getElementById('reg-dietary').value;
        const comments = document.getElementById('reg-comments').value.trim() || null;
        const gender   = document.getElementById('reg-gender').value || null;
        const contact  = document.getElementById('reg-contact').value.trim() || null;
        const postal   = document.getElementById('reg-postal').value.trim() || null;
        const btn = document.getElementById('reg-submit-btn');

        if (editingRegId) {
            btn.disabled = true; btn.textContent = 'Saving...';
            try {
                const { error } = await supabaseClient.rpc('update_event_registration', {
                    p_reg_id: editingRegId, p_fullname: fullname, p_dateofbirth: dob, p_gender: gender,
                    p_contactnumber: contact, p_postalcode: postal, p_dietaryrequirement: dietary, p_comments: comments });
                if (error) throw error;
                resetRegistrationForm();
                switchRegSubTab('reg-sub-list');
                let refreshResult = null;
                try {
                    refreshResult = await loadRegistrationEvents();
                } catch (refreshError) {
                    // The update is already committed; a refresh failure must not be reported as an update failure.
                    console.error('Registration updated, but refresh failed:', refreshError);
                    refreshResult = false;
                }
                if (refreshResult !== true) {
                    regNotify('Registration updated, but the displayed list may be stale. Please refresh the registrations.', 'warn');
                } else {
                    regNotify('Registration updated.', 'success');
                }
            } catch (err) {
                console.error('Update failed:', err);
                regNotify(err.message || 'Something went wrong. Please try again.', 'error');
            } finally { btn.disabled = false; btn.textContent = editingRegId ? 'Save changes' : 'Register'; }
            return;
        }

        const members = [{ nric, fullname, dob, gender, contact, postal }];
        pendingHousehold.forEach(m => members.push({
            nric: m.nric, fullname: m.fullnamenative, dob: m.dateofbirth, gender: m.gender || null,
            contact: m.mobilephone || m.homephone || null, postal: m.postalcode || null }));
        const many = members.length > 1;

        if (regClosedAlready(ev)) {
            return regNotify(`Registration for this event closed on ${fmtSGT(ev.registration_closes_at)} SGT.`, 'error');
        }
        if (many && ev.max_capacity < UNLIMITED_CAPACITY && ev.registered_count + members.length > ev.max_capacity) {
            if (!window.confirm(`Adding ${members.length} more registration(s) will exceed the event capacity (${ev.registered_count}/${ev.max_capacity}). Some will be added to the waitlist. Continue?`)) return;
        }

        newRegistrationInProgress = true;
        const restoreControls = lockNewRegistrationControls();
        btn.textContent = 'Saving...';
        const callFor = m => supabaseClient.rpc('register_for_event', {
            p_event_id: ev.id, p_nric: m.nric, p_fullname: m.fullname, p_dateofbirth: m.dob, p_gender: m.gender,
            p_contactnumber: m.contact, p_postalcode: m.postal, p_dietaryrequirement: dietary, p_comments: comments });
        const errorText = error => {
            const code = error && error.message;
            if (code === 'REGISTRATION_CLOSED') return 'Registration for this event has closed.';
            if (code === 'EVENT_ENDED') return 'This event has already taken place.';
            if (code === 'EVENT_NOT_FOUND') return 'This event is no longer available. Please refresh the list.';
            return friendlyError(code || 'Unexpected registration error. Please check the registration list before trying again.');
        };
        const outcome = async m => {
            try {
                const response = await callFor(m);
                if (!response || typeof response !== 'object') throw new Error('Unexpected registration response. Please check the registration list before trying again.');
                if (response.error) return { kind: response.error.message === 'DUPLICATE_REGISTRATION' ? 'duplicate' : 'failed',
                    message: errorText(response.error), error: response.error };
                const status = response.data && response.data.status;
                if (status !== 'Registered' && status !== 'Waitlisted') return { kind: 'failed', message: 'Unexpected registration response. Please check the registration list before trying again.' };
                return { kind: status };
            } catch (err) {
                return { kind: 'failed', message: (err && err.message) || 'Unexpected registration error. Please check the registration list before trying again.' };
            }
        };

        // 4D integration: invalidate older requests and update the same per-event cache used by list loading.
        // A late pre-submit response must never overwrite the freshly committed registration result.
        const refresh = async () => {
            const eventRequest = ++regEventsRequestSeq;
            const listRequest = ++regListRequestSeq;
            const includePast = document.getElementById('reg-include-past').checked;
            const eventResult = await supabaseClient.rpc('get_active_events', { include_past: includePast });
            if (!eventResult || eventResult.error || !Array.isArray(eventResult.data)) throw new Error('Could not refresh events.');
            const listResult = await supabaseClient.rpc('get_event_registrations', { p_event_id: ev.id });
            if (!listResult || listResult.error || !Array.isArray(listResult.data)) throw new Error('Could not refresh registrations.');
            if (eventRequest !== regEventsRequestSeq || listRequest !== regListRequestSeq ||
                includePast !== document.getElementById('reg-include-past').checked ||
                regSelectedEventId !== ev.id) {
                throw new Error('The selected event or event filter changed during refresh.');
            }

            regEventsCache = eventResult.data;
            const select = document.getElementById('reg-event-select');
            select.innerHTML = '<option value="" disabled>-- Choose an event --</option>' +
                regEventsCache.map(e => `<option value="${sanitise(e.id)}">${sanitise(eventLabel(e))}</option>`).join('');
            if (!regEventsCache.some(e => e.id === ev.id)) {
                regSelectedEventId = null;
                select.selectedIndex = 0;
                ++regListRequestSeq;
                regListLoadedEventId = null;
                regListCache = [];
                regListsByEvent.delete(ev.id);
                showSelectedRegistrationState();
                renderRegEventPanel();
                throw new Error('The event is no longer available in the refreshed event list.');
            }

            select.value = ev.id;
            regListsByEvent.set(ev.id, listResult.data.slice());
            regListLoadedEventId = ev.id;
            regListCache = listResult.data.slice();
            renderRegEventPanel();
            showSelectedRegistrationState();
            regListFeedback('', '');
        };

        try {
            hideDuplicatePanel();
            document.getElementById('reg-feedback').classList.add('hidden');
            document.getElementById('reg-list-feedback').classList.add('hidden');
            const registered = [], waitlisted = [], skipped = [], failed = [];
            let duplicate = null;
            for (const m of members) {
                if (!m.dob) { failed.push(`${m.fullname} (no date of birth)`); continue; }
                const result = await outcome(m);
                if (result.kind === 'Registered') registered.push(m.fullname);
                else if (result.kind === 'Waitlisted') waitlisted.push(m.fullname);
                else if (result.kind === 'duplicate') {
                    skipped.push(m.fullname);
                    if (!many) duplicate = result.error;
                } else failed.push(`${m.fullname} (${result.message})`);
            }
            const successCount = registered.length + waitlisted.length;
            const parts = [];
            if (registered.length) parts.push(`Registered: ${registered.join(', ')}.`);
            if (waitlisted.length) parts.push(`Added to the waitlist: ${waitlisted.join(', ')}.`);
            if (skipped.length) parts.push(`Skipped (already registered): ${skipped.join(', ')}.`);
            if (failed.length) parts.push(`Could not register: ${failed.join('; ')}.`);
            if (!many && duplicate) showDuplicatePanel(duplicate.details, duplicate.hint, fullname);
            if (successCount) {
                const partial = skipped.length > 0 || failed.length > 0;
                const message = many ? `${partial ? 'Partial success. ' : ''}${parts.join(' ')}` :
                    (registered.length ? `${fullname} registered.` : `${fullname} added to the waitlist.`);
                resetRegistrationForm();
                document.getElementById('reg-search-results').innerHTML = '';
                switchRegSubTab('reg-sub-list');
                try {
                    await refresh();
                    regNotify(message, partial ? 'warn' : 'success');
                } catch (refreshError) {
                    console.error('Registration display refresh failed:', refreshError);
                    regNotify(`${message} Registration was saved, but the displayed event counts and registration list could not be refreshed. Refresh the list manually.`, 'warn');
                }
            } else {
                regNotify(parts.join(' ') || 'No registrations were completed.', 'error');
            }
        } catch (err) {
            console.error('Registration submission failed:', err);
            regNotify(`Submission interrupted: ${(err && err.message) || 'unexpected error'}. Check the registration list before trying again.`, 'error');
        } finally {
            restoreControls();
            newRegistrationInProgress = false;
            btn.textContent = editingRegId ? 'Save changes' : 'Register';
        }
    }

    // ───────── Registration tab: Registrations (list) ─────────
    async function loadRegistrations() {
        const eventId = regSelectedEventId;
        const request = ++regListRequestSeq;

        if (!eventId) {
            showSelectedRegistrationState();
            return true;
        }
        if (!regEventsCache.some(e => e.id === eventId)) {
            showSelectedRegistrationState();
            return false;
        }

        const isCurrent = () => request === regListRequestSeq &&
            eventId === regSelectedEventId &&
            regEventsCache.some(e => e.id === eventId);
        const hasSaved = regListsByEvent.has(eventId);
        regListFeedback(
            hasSaved
                ? 'Refreshing registrations. Previously loaded data may be outdated.'
                : 'Loading registrations...',
            'warn'
        );
        if (!hasSaved) showSelectedRegistrationState();

        try {
            const { data, error } = await supabaseClient.rpc('get_event_registrations', { p_event_id: eventId });
            if (!isCurrent()) return null;
            if (error) throw error;
            if (!Array.isArray(data)) throw new Error('Unexpected registration list response.');

            regListsByEvent.set(eventId, data.slice());
            showSelectedRegistrationState();
            regListFeedback('', '');
            return true;
        } catch (err) {
            if (!isCurrent()) return null;
            showSelectedRegistrationState();
            regListFeedback(
                'Could not load registrations: ' + ((err && err.message) || 'unexpected error') + '. ' +
                (hasSaved ? 'Showing previously loaded data, which may be outdated.' : 'No registration data is available; this is not an empty result.'),
                'error'
            );
            return false;
        }
    }

    function renderRegistrations() {
        if (regListLoadedEventId !== regSelectedEventId) return;
        const ev = regEventsCache.find(e => e.id === regSelectedEventId);
        const readOnly = isPastEvent(ev);
        const count = s => regListCache.filter(r => r.status === s).length;
        const cap = ev && ev.max_capacity < UNLIMITED_CAPACITY ? ` / ${ev.max_capacity}` : '';
        document.getElementById('reg-summary').textContent =
            regListCache.length === 0 ? 'No registrations yet.'
            : `Registered ${count('Registered')}${cap} · Waitlisted ${count('Waitlisted')} · Cancelled ${count('Cancelled')}`;
        document.getElementById('reg-export-btn').classList.toggle('hidden', regListCache.length === 0);
        document.getElementById('reg-list').innerHTML = regListCache.map(r => {
            const cancelled = r.status === 'Cancelled';
            const actions = (readOnly || !UUID_RE.test(r.id)) ? '' : `<div class="reg-actions">
                ${cancelled ? '' : `<button style="background:#8b5cf6;" onclick="startEditRegistration('${r.id}')">Edit</button>
                <button style="background:#dc2626;" onclick="promptCancelRegistration('${r.id}')">Cancel</button>`}
                ${r.status === 'Waitlisted' && currentUserRole === 'admin' ? `<button style="background:#16a34a;" onclick="promoteRegistration('${r.id}')">Promote</button>` : ''}
            </div>`;
            const strictOutside = ev && ev.in_boundary_only && r.outside_boundary;
            return `<div class="reg-card" id="reg-row-${sanitise(r.id)}">
                <div style="display:flex;justify-content:space-between;gap:8px;">
                    <div><strong>${r.householdid ? `<span title="Household ${sanitise(r.householdid)}">🏠 </span>` : ''}${sanitise(r.fullname)}</strong>
                        <div class="sub">${sanitise(r.nric)} · ${sanitise(String(calcAge(r.dateofbirth)))} yrs${r.gender ? ' · ' + sanitise(r.gender) : ''}</div></div>
                    <div style="text-align:right;">${statusChip(r.status)}${r.waitlist_position ? `<div class="sub">#${sanitise(String(r.waitlist_position))} in queue</div>` : ''}</div>
                </div>
                <div style="margin-top:6px;">${membershipChip(r.membershipstatus)}${r.outside_boundary ? boundaryChip() : ''}${strictOutside ? boundaryChip('⚠️ Outside boundary (event is in-boundary only)') : ''}</div>
                <div class="sub">${r.contactnumber ? '📞 ' + sanitise(r.contactnumber) + ' · ' : ''}🍽 ${sanitise(r.dietaryrequirement)}${r.postalcode ? ' · ' + sanitise(r.postalcode) : ''}</div>
                ${r.comments ? `<div class="sub">💬 ${sanitise(r.comments)}</div>` : ''}
                ${cancelled && r.cancellation_reason ? `<div class="sub">Reason: ${sanitise(r.cancellation_reason)}</div>` : ''}
                ${actions}
            </div>`;
        }).join('');
        applyCancellationButtonLock();
        applyPromotionButtonLock();
    }

    async function startEditRegistration(id) {
        let reg = regListCache.find(r => r.id === id);
        if (!reg) { await loadRegistrations(); reg = regListCache.find(r => r.id === id); }
        if (!reg) return regNotify('Could not find that registration. Please refresh.', 'error');
        switchRegSubTab('reg-sub-new');                                 // the form lives on the New Registration tab
        document.getElementById('reg-nric').value     = reg.nric || '';
        document.getElementById('reg-fullname').value = reg.fullname || '';
        document.getElementById('reg-dob').value      = reg.dateofbirth || '';
        setSelectValue(document.getElementById('reg-gender'), reg.gender || '');
        document.getElementById('reg-contact').value  = reg.contactnumber || '';
        document.getElementById('reg-postal').value   = reg.postalcode || '';
        setSelectValue(document.getElementById('reg-dietary'), reg.dietaryrequirement || 'Regular');
        document.getElementById('reg-comments').value = reg.comments || '';
        updateRegAge();
        nricWasAutofilled = false;
        pendingHousehold = [];
        setEditMode(id);
        regBoundaryOriginal = reg.outside_boundary ? false : true;
        regBoundaryState    = regBoundaryOriginal;
        regPostalAtFill     = (reg.postalcode || '').trim();
        const line = document.getElementById('reg-membership-line');
        line.innerHTML = membershipChip(reg.membershipstatus) + (reg.outside_boundary ? boundaryChip() : '');
        line.classList.remove('hidden');
        hideDuplicatePanel();
        renderMultiSummary();
        updateBoundaryWarning();
        document.getElementById('reg-feedback').classList.add('hidden');
        const box = document.getElementById('reg-form-box');
        if (box.scrollIntoView) box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    }

    function highlightRegistration(id) {
        switchRegSubTab('reg-sub-list');                                // the row is on the Registrations tab
        const el = document.getElementById('reg-row-' + id);
        if (!el) return;
        el.classList.add('highlight');
        if (el.scrollIntoView) el.scrollIntoView({ block: 'center', behavior: 'smooth' });
        setTimeout(() => el.classList.remove('highlight'), 3000);
    }

    function applyCancellationButtonLock() {
        if (!cancelRegistrationInProgress || !cancellationButtonStates) return;
        const buttons = [...document.querySelectorAll('button[onclick]')].filter(button =>
            (button.getAttribute('onclick') || '').includes('promptCancelRegistration(')
        );
        buttons.forEach(button => {
            if (!cancellationButtonStates.has(button)) {
                cancellationButtonStates.set(button, button.disabled);
            }
            button.disabled = true;
        });
    }

    function lockCancellationControls() {
        cancellationButtonStates = new Map();
        applyCancellationButtonLock();
        return () => {
            const states = cancellationButtonStates;
            try {
                if (states) states.forEach((wasDisabled, button) => {
                    button.disabled = wasDisabled;
                });
            } finally {
                cancellationButtonStates = null;
            }
        };
    }

    async function promptCancelRegistration(id) {
        if (cancelRegistrationInProgress) return;

        cancelRegistrationInProgress = true;
        let restoreButtons = () => {};
        let cancellationConfirmed = false;

        try {
            restoreButtons = lockCancellationControls();
            const reason = window.prompt('Reason for cancellation (required):');
            if (reason === null) return;

            const trimmedReason = String(reason).trim();
            if (!trimmedReason) {
                regNotify('A cancellation reason is required.', 'error');
                return;
            }

            const result = await supabaseClient.rpc('cancel_event_registration', {
                p_reg_id: id,
                p_reason: trimmedReason
            });

            if (!result || typeof result !== 'object' ||
                !Object.prototype.hasOwnProperty.call(result, 'data') ||
                !Object.prototype.hasOwnProperty.call(result, 'error')) {
                throw new Error('Unexpected response from the cancellation service.');
            }
            if (result.error !== null) {
                if (!result.error || typeof result.error !== 'object' ||
                    typeof result.error.message !== 'string' || !result.error.message.trim()) {
                    throw new Error('Unexpected response from the cancellation service.');
                }
                regNotify(result.error.message, 'error');
                return;
            }
            if (result.data !== null) {
                throw new Error('Unexpected response from the cancellation service.');
            }

            cancellationConfirmed = true;
            if (editingRegId === id) resetRegistrationForm();
            hideDuplicatePanel();

            let refreshResult;
            try {
                refreshResult = await loadRegistrationEvents();
            } catch (refreshError) {
                console.error('Cancellation refresh failed:', refreshError);
                refreshResult = false;
            }

            if (refreshResult === true) {
                regNotify('Registration cancelled.', 'success');
            } else if (refreshResult === false) {
                regNotify('Registration cancelled successfully. However, the displayed list may be outdated because the refresh failed.', 'warn');
            } else {
                regNotify('Registration cancelled successfully. The list refresh was superseded by another request, so the displayed list may be outdated.', 'warn');
            }
        } catch (err) {
            console.error('Cancellation failed:', err);
            if (cancellationConfirmed) {
                regNotify('Registration cancelled successfully. The displayed list may be outdated because the refresh could not be completed.', 'warn');
            } else {
                regNotify((err && err.message) || 'Could not complete the cancellation. Please check the registration list.', 'error');
            }
        } finally {
            try {
                restoreButtons();
            } finally {
                cancelRegistrationInProgress = false;
            }
        }
    }

    function applyPromotionButtonLock() {
        if (!promotionInProgress || !promotionButtonStates) return;
        const buttons = [...document.querySelectorAll('button[onclick]')].filter(button =>
            (button.getAttribute('onclick') || '').includes('promoteRegistration(')
        );
        buttons.forEach(button => {
            if (!promotionButtonStates.has(button)) {
                promotionButtonStates.set(button, button.disabled);
            }
            button.disabled = true;
        });
    }

    function lockPromotionControls() {
        promotionButtonStates = new Map();
        applyPromotionButtonLock();
        return () => {
            const states = promotionButtonStates;
            try {
                if (states) states.forEach((wasDisabled, button) => {
                    button.disabled = wasDisabled;
                });
            } finally {
                promotionButtonStates = null;
            }
        };
    }

    async function promoteRegistration(id) {
        if (promotionInProgress) return;

        promotionInProgress = true;
        let restoreButtons = () => {};
        let promotionConfirmed = false;

        try {
            restoreButtons = lockPromotionControls();
            if (!window.confirm('Promote this person from the waitlist to Registered?')) return;

            const result = await supabaseClient.rpc('promote_waitlisted_member', { p_reg_id: id });
            if (!result || typeof result !== 'object' ||
                !Object.prototype.hasOwnProperty.call(result, 'data') ||
                !Object.prototype.hasOwnProperty.call(result, 'error')) {
                throw new Error('Unexpected response from the promotion service.');
            }
            if (result.error !== null) {
                if (!result.error || typeof result.error !== 'object' ||
                    typeof result.error.message !== 'string' || !result.error.message.trim()) {
                    throw new Error('Unexpected response from the promotion service.');
                }
                regNotify(result.error.message, 'error');
                return;
            }
            if (!result.data || typeof result.data !== 'object' || Array.isArray(result.data) ||
                result.data.status !== 'Registered' || result.data.over_capacity !== false) {
                throw new Error('Unexpected promotion response. The registration was not confirmed as Registered within capacity.');
            }

            promotionConfirmed = true;
            regNotify('Promoted to Registered.', 'success');

            let refreshResult;
            try {
                refreshResult = await loadRegistrationEvents();
            } catch (refreshError) {
                console.error('Promotion refresh failed:', refreshError);
                refreshResult = false;
            }

            if (refreshResult === false) {
                regNotify('Promotion was successful, but the displayed list may be outdated because the refresh failed.', 'warn');
            } else if (refreshResult === null || refreshResult === undefined) {
                regNotify('Promotion was successful. The list refresh was superseded by another request, so the displayed list may be outdated.', 'warn');
            }
        } catch (err) {
            console.error('Promotion failed:', err);
            if (promotionConfirmed) {
                regNotify('Promotion was successful, but the displayed list may be outdated because the refresh could not be completed.', 'warn');
            } else {
                regNotify((err && err.message) || 'Could not complete the promotion. Please check the registration list.', 'error');
            }
        } finally {
            try {
                restoreButtons();
            } finally {
                promotionInProgress = false;
            }
        }
    }

    async function exportEventRegistrationsCSV() {
        if (!regSelectedEventId) return;
        const { data, error } = await supabaseClient.rpc('export_event_registrations', { p_event_id: regSelectedEventId });
        if (error) return showMsg(error.message, 'error');
        if (!data || data.length === 0) return showMsg('Nothing to export yet.', 'error');
        const headers = ['Event', 'Event date', 'Registration closes (SGT)', 'NRIC', 'Name', 'Age on event date', 'Gender', 'Contact number',
                         'Postal code', 'Dietary requirement', 'Comments', 'Status', 'Cancellation reason', 'Outside service boundary',
                         'Membership status', 'Household ID', 'Registered at'];
        const rows = data.map(r => [r.event_description, r.event_date, r.registration_closes_sgt, r.nric, r.fullname, r.age_on_event_date,
            r.gender, r.contactnumber, r.postalcode, r.dietaryrequirement, r.comments, r.status, r.cancellation_reason,
            r.outside_boundary ? 'Yes' : 'No', r.membership_status, r.household_id, r.registered_at]);
        const safe = String(data[0].event_description || 'event').replace(/[^a-zA-Z0-9\s-]/g, '').trim().replace(/\s+/g, '_');
        downloadCSV(`Registrations_${safe}_${data[0].event_date}.csv`, headers, rows);
    }

    // ───────── Events tab (admin) ─────────
    function renderSuitableCheckboxes(selected) {
        const box = document.getElementById('ev-suitable-box');
        if (!box) return;
        const options = [...EVENT_SUITABLE_FOR, ...selected.filter(s => !EVENT_SUITABLE_FOR.includes(s))];
        box.innerHTML = options.map(o =>
            `<label style="display:flex;align-items:center;gap:8px;margin:4px 0;text-transform:none;letter-spacing:0;font-size:0.95rem;font-weight:400;color:#1c1c1c;">` +
            `<input type="checkbox" class="ev-suitable-cb" value="${sanitise(o)}" style="width:auto;margin:0;"${selected.includes(o) ? ' checked' : ''}> ${sanitise(o)}</label>`).join('');
    }
    function toggleCapacityInput() {
        document.getElementById('ev-capacity').classList.toggle('hidden', document.getElementById('ev-unlimited').checked);
    }
    function resetImpactReviewState() {
        impactReviewSignatures = { review: null, confirm: null };
        const reviewCb = document.getElementById('ev-impact-reviewed');
        if (reviewCb) reviewCb.checked = false;
        const confirmCb = document.getElementById('ev-impact-confirm');
        if (confirmCb) confirmCb.checked = false;
        const reasonEl = document.getElementById('ev-change-reason');
        if (reasonEl) reasonEl.value = '';
        const panel = document.getElementById('ev-impact-panel');
        if (panel) panel.classList.add('hidden');
    }

    function resetEventForm() {
        ['ev-description', 'ev-date', 'ev-start', 'ev-end', 'ev-venue', 'ev-note', 'ev-capacity', 'ev-closes']
            .forEach(id => { const el = document.getElementById(id); if (el) el.value = ''; });
        document.getElementById('ev-unlimited').checked = true;
        document.getElementById('ev-boundary-all').checked = true;
        resetImpactReviewState();
        toggleCapacityInput();
        renderSuitableCheckboxes([]);
        editingEventId = null;
        editingEventOrig = null;
        document.getElementById('ev-form-title').textContent = 'New event';
        document.getElementById('ev-save-btn').textContent = 'Save event';
        document.getElementById('ev-cancel-edit-btn').classList.add('hidden');
        document.getElementById('ev-feedback').classList.add('hidden');
    }

    function getProposedEventValues() {
        const description = document.getElementById('ev-description').value.trim();
        const date  = document.getElementById('ev-date').value;
        const start = document.getElementById('ev-start').value;
        const end   = document.getElementById('ev-end').value;
        const venue = document.getElementById('ev-venue').value.trim();
        let capacity = UNLIMITED_CAPACITY;
        if (!document.getElementById('ev-unlimited').checked) {
            capacity = parseInt(document.getElementById('ev-capacity').value, 10);
        }
        const closesIso = sgtInputToIso(document.getElementById('ev-closes').value);
        const note = document.getElementById('ev-note').value.trim() || null;
        const inBoundaryOnly = document.getElementById('ev-boundary-in').checked;
        return { description, date, start, end, venue, capacity, closesIso, note, inBoundaryOnly };
    }

    // datetime-local inputs carry minute precision; ignore sub-minute differences from the stored timestamp
    function closesMinuteKey(iso) { return iso ? new Date(iso).toISOString().slice(0, 16) : null; }

    function impactReviewApplies() {
        return !!(editingEventId && editingEventOrig && (editingEventOrig.registration_started_at != null || editingEventOrig.has_registration_history === true));
    }

    function impactReviewKeys(prop) {
        const start = fmtTime(prop.start), end = fmtTime(prop.end);
        const closesKey = prop.closesIso === undefined
            ? 'invalid:' + document.getElementById('ev-closes').value
            : closesMinuteKey(prop.closesIso);
        return {
            reviewKey: JSON.stringify([prop.date, start, end, closesKey]),
            confirmKey: JSON.stringify([prop.date, start, end, prop.venue])
        };
    }

    function computeProtectedChanges(orig, prop) {
        if (!orig) return { hasProtected: false, changes: [] };
        const origStart = fmtTime(orig.start_time);
        const origEnd   = fmtTime(orig.end_time);
        const dateTimeChanged = orig.event_date !== prop.date || origStart !== fmtTime(prop.start) || origEnd !== fmtTime(prop.end);
        const venueChanged = (orig.venue || '') !== (prop.venue || '');
        const origCloses = orig.registration_closes_at ? new Date(orig.registration_closes_at).toISOString() : null;
        const propCloses = prop.closesIso === undefined ? undefined : (prop.closesIso ? new Date(prop.closesIso).toISOString() : null);
        const closesChanged = propCloses !== undefined && closesMinuteKey(origCloses) !== closesMinuteKey(propCloses);
        const changes = [];
        if (dateTimeChanged) {
            changes.push({
                field: 'Date / Time',
                oldText: `${fmtEventDate(orig.event_date)} ${origStart}-${origEnd}`,
                newText: `${fmtEventDate(prop.date)} ${fmtTime(prop.start)}-${fmtTime(prop.end)}`
            });
        }
        if (venueChanged) {
            changes.push({
                field: 'Venue',
                oldText: orig.venue || '(none)',
                newText: prop.venue || '(none)'
            });
        }
        if (closesChanged) {
            changes.push({
                field: 'Registration closing time',
                oldText: origCloses ? `${fmtSGT(origCloses)} SGT` : 'No closing date',
                newText: propCloses ? `${fmtSGT(propCloses)} SGT` : 'No closing date'
            });
        }
        const requiresReview = dateTimeChanged || closesChanged;
        const requiresConfirm = dateTimeChanged || venueChanged;
        return {
            hasProtected: requiresReview || requiresConfirm,
            changes,
            dateTimeChanged, venueChanged, closesChanged,
            requiresReview,
            requiresConfirm,
            requiresReason: requiresConfirm
        };    }

    function refreshEventImpactReview(event) {
        const panel = document.getElementById('ev-impact-panel');
        const summary = document.getElementById('ev-impact-summary');
        if (!panel || !summary) return;
        const reviewCb = document.getElementById('ev-impact-reviewed');
        const confirmCb = document.getElementById('ev-impact-confirm');
        const changedId = event && event.target && event.target.id;

        // Any edit to a field invalidates the acknowledgements that cover that field.
        if (['ev-date', 'ev-start', 'ev-end', 'ev-closes'].includes(changedId)) {
            if (reviewCb) reviewCb.checked = false;
            impactReviewSignatures.review = null;
        }
        if (['ev-date', 'ev-start', 'ev-end', 'ev-venue'].includes(changedId)) {
            if (confirmCb) confirmCb.checked = false;
            impactReviewSignatures.confirm = null;
        }

        const prop = getProposedEventValues();
        const keys = impactReviewKeys(prop);
        if (reviewCb && !reviewCb.checked) impactReviewSignatures.review = null;
        if (confirmCb && !confirmCb.checked) impactReviewSignatures.confirm = null;
        // Also catch programmatic value changes made without an input/change event.
        if (reviewCb && reviewCb.checked && impactReviewSignatures.review && impactReviewSignatures.review !== keys.reviewKey) {
            reviewCb.checked = false;
            impactReviewSignatures.review = null;
        }
        if (confirmCb && confirmCb.checked && impactReviewSignatures.confirm && impactReviewSignatures.confirm !== keys.confirmKey) {
            confirmCb.checked = false;
            impactReviewSignatures.confirm = null;
        }

        if (!impactReviewApplies()) {
            resetImpactReviewState();
            return;
        }
        const review = computeProtectedChanges(editingEventOrig, prop);
        if (!review.hasProtected) {
            resetImpactReviewState();
            return;
        }

        const orig = editingEventOrig;
        const currentClosing = orig.registration_closes_at ? `${fmtSGT(orig.registration_closes_at)} SGT` : 'No closing date';
        const capChanged = Number.isInteger(prop.capacity) && prop.capacity !== orig.max_capacity;
        const lines = [
            `<div><strong>Event:</strong> ${sanitise(orig.description)}</div>`,
            `<div><strong>Current details:</strong> ${sanitise(fmtEventDate(orig.event_date))} ${sanitise(fmtTime(orig.start_time))}-${sanitise(fmtTime(orig.end_time))} · ${sanitise(orig.venue)} · ${sanitise(currentClosing)}</div>`,
            `<div><strong>Current counts:</strong> ${sanitise(String(orig.registered_count ?? 0))} Registered · ${sanitise(String(orig.waitlisted_count ?? 0))} Waitlisted</div>`,
            '<div style="font-weight:600;margin-top:6px;">Proposed changes:</div>'
        ];
        review.changes.forEach(c => {
            lines.push(`<div><strong>${sanitise(c.field)}:</strong> ${sanitise(c.oldText)} → <strong>${sanitise(c.newText)}</strong></div>`);
        });
        if (capChanged) {
            const oldCap = orig.max_capacity >= UNLIMITED_CAPACITY ? 'Unlimited' : String(orig.max_capacity);
            const newCap = prop.capacity >= UNLIMITED_CAPACITY ? 'Unlimited' : String(prop.capacity);
            lines.push(`<div><strong>Capacity:</strong> ${sanitise(oldCap)} → <strong>${sanitise(newCap)}</strong></div>`);
        }
        summary.innerHTML = lines.join('');

        const reviewWrap = document.getElementById('ev-impact-review-wrap');
        if (reviewWrap) reviewWrap.classList.toggle('hidden', !review.requiresReview);
        const confirmWrap = document.getElementById('ev-impact-confirm-wrap');
        if (confirmWrap) confirmWrap.classList.toggle('hidden', !review.requiresConfirm);
        const reasonWrap = document.getElementById('ev-change-reason-wrap');
        if (reasonWrap) reasonWrap.classList.toggle('hidden', !review.requiresReason);
        if (!review.requiresReview && reviewCb) { reviewCb.checked = false; impactReviewSignatures.review = null; }
        if (!review.requiresConfirm && confirmCb) { confirmCb.checked = false; impactReviewSignatures.confirm = null; }
        panel.classList.remove('hidden');
    }

    async function saveEvent() {
        if (currentUserRole !== 'admin') return evNotify('Only administrators can create or edit events.', 'error');
        const prop = getProposedEventValues();
        const { description, date, start, end, venue, closesIso, note, inBoundaryOnly } = prop;
        let capacity = prop.capacity;
        if (!description) return evNotify('Description is required.', 'error');
        if (!date)  return evNotify('Date is required.', 'error');
        if (!start || !end) return evNotify('Start and end times are required.', 'error');
        if (end <= start)   return evNotify('End time must be after the start time.', 'error');
        if (!venue) return evNotify('Venue is required.', 'error');
        if (!document.getElementById('ev-unlimited').checked) {
            capacity = parseInt(document.getElementById('ev-capacity').value, 10);
            if (!Number.isInteger(capacity) || capacity < 1 || capacity >= UNLIMITED_CAPACITY) {
                return evNotify('Capacity must be a whole number from 1 to 998 (or tick Unlimited).', 'error');
            }
        } else {
            capacity = UNLIMITED_CAPACITY;
        }
        // Stage 1: Frontend capacity reduction check against current Registered count
        if (editingEventId && editingEventOrig && capacity < UNLIMITED_CAPACITY) {
            const regCount = Number(editingEventOrig.registered_count || 0);
            if (capacity < regCount) {
                return evNotify(
                    `Cannot reduce capacity to ${capacity}: there are currently ${regCount} Registered attendees (minimum permitted capacity: ${regCount}). Existing registrations are not cancelled.`,
                    'error'
                );
            }
        }
        // The closing time is typed in Singapore time and stored as a UTC timestamp
        if (closesIso === undefined) return evNotify('The registration closing time is not valid.', 'error');

        let impactReviewed = false, confirmImpact = false, changeReason = null;
        if (impactReviewApplies()) {
            refreshEventImpactReview();
            const review = computeProtectedChanges(editingEventOrig, { ...prop, capacity });
            if (review.hasProtected) {
                const reviewCb = document.getElementById('ev-impact-reviewed');
                const confirmCb = document.getElementById('ev-impact-confirm');
                const reason = (document.getElementById('ev-change-reason').value || '').trim();
                if (review.requiresReview && (!reviewCb || !reviewCb.checked)) {
                    return evNotify('Please acknowledge the impact review before saving these changes.', 'error');
                }
                if (review.requiresConfirm && (!confirmCb || !confirmCb.checked)) {
                    return evNotify('Please explicitly confirm the date/time or venue changes before saving.', 'error');
                }
                if (review.requiresReason && !reason) {
                    return evNotify('An administrator reason is required when changing date/time or venue after registration has started.', 'error');
                }
                impactReviewed = review.requiresReview && !!(reviewCb && reviewCb.checked);
                confirmImpact = review.requiresConfirm && !!(confirmCb && confirmCb.checked);
                changeReason = review.requiresReason ? reason : null;
            }
        }

        const suitable = [...document.querySelectorAll('.ev-suitable-cb')].filter(cb => cb.checked).map(cb => cb.value);

        // get_active_events() deliberately retains its existing return contract
        // and does not expose lifecycle_status. Ask for the separate terminal
        // edit reason on actual edits; the database requires it only when the
        // locked, current row is Closed, Completed or Cancelled.
        let editReason = null;
        if (editingEventId && editingEventOrig) {
            const normaliseTime = value => {
                const parts = String(value || '').split(':');
                if (parts.length < 2) return String(value || '');
                return (Number(parts[0]) * 3600) + (Number(parts[1]) * 60) + Number(parts[2] || 0);
            };
            const normaliseText = value => String(value || '');
            const normaliseTimestamp = value => {
                if (value === null || value === undefined || value === '') return null;
                const parsed = Date.parse(value);
                return Number.isNaN(parsed) ? String(value) : parsed;
            };
            const originalSuitable = editingEventOrig.suitable_for || [];
            const hasContentChange =
                description !== editingEventOrig.description ||
                date !== editingEventOrig.event_date ||
                normaliseTime(start) !== normaliseTime(editingEventOrig.start_time) ||
                normaliseTime(end) !== normaliseTime(editingEventOrig.end_time) ||
                venue !== editingEventOrig.venue ||
                JSON.stringify(suitable) !== JSON.stringify(originalSuitable) ||
                normaliseText(note) !== normaliseText(editingEventOrig.note) ||
                Number(capacity) !== Number(editingEventOrig.max_capacity) ||
                !!inBoundaryOnly !== !!editingEventOrig.in_boundary_only ||
                normaliseTimestamp(closesIso) !== normaliseTimestamp(editingEventOrig.registration_closes_at);

            if (hasContentChange) {
                const enteredReason = window.prompt(
                    'Terminal-event edit reason: enter a reason if this event is Closed, Completed or Cancelled. For other events, you may leave this blank.',
                    ''
                );
                if (enteredReason === null) return;
                editReason = enteredReason.trim() || null;
            }
        }

        const btn = document.getElementById('ev-save-btn');
        btn.disabled = true;
        try {
            const payload = {
                p_id: editingEventId, p_description: description, p_event_date: date, p_start_time: start, p_end_time: end,
                p_venue: venue, p_suitable_for: suitable.length ? suitable : null,
                p_note: note, p_max_capacity: capacity,
                p_in_boundary_only: inBoundaryOnly,
                p_registration_closes_at: closesIso,
                p_impact_reviewed: impactReviewed,
                p_confirm_impact: confirmImpact,
                p_change_reason: changeReason,
                p_edit_reason: editReason
            };
            const { error } = await supabaseClient.rpc('upsert_event_v2', payload);
            if (error) throw error;
            const wasEdit = !!editingEventId;
            resetEventForm();
            evNotify(wasEdit ? 'Event updated.' : 'Event created.', 'success');
            await loadEventsAdmin();
        } catch (err) {
            console.error('Save event failed:', err);
            evNotify(friendlyError(err.message) || 'Could not save the event.', 'error');
        } finally { btn.disabled = false; }
    }

    // ───────── Events Management: three screens (Stage 2D-B) ─────────
    function isEventAdmin() { return currentUserRole === 'admin'; }

    function showEventsSubTabUI(id) {
        ['ev-sub-new', 'ev-sub-current', 'ev-sub-past'].forEach(panelId => {
            const panel = document.getElementById(panelId);
            if (panel) panel.classList.toggle('hidden', panelId !== id);
        });
        [['ev-sub-new', 'ev-sub-new-btn'], ['ev-sub-current', 'ev-sub-current-btn'], ['ev-sub-past', 'ev-sub-past-btn']].forEach(([panelId, btnId]) => {
            const btn = document.getElementById(btnId);
            if (!btn) return;
            const active = panelId === id;
            btn.classList.toggle('active', active);
            btn.setAttribute('aria-selected', active ? 'true' : 'false');
        });
    }

    function applyEventsRoleAccess() {
        const admin = isEventAdmin();
        const newBtn = document.getElementById('ev-sub-new-btn');
        const newPanel = document.getElementById('ev-sub-new');
        const filterWrap = document.getElementById('ev-current-status-filter-wrap');
        const subtitle = document.getElementById('ev-current-subtitle');
        if (newBtn) newBtn.classList.toggle('hidden', !admin);
        if (filterWrap) filterWrap.classList.toggle('hidden', !admin);
        if (subtitle) subtitle.textContent = admin
            ? 'Draft and Open events. Administrators can edit Draft or Open events and remove Draft events.'
            : 'Open events only.';
        if (!admin) {
            const sel = document.getElementById('ev-current-status-filter');
            if (sel) sel.value = 'Open';
            if (editingEventId || editingEventOrig) resetEventForm();
            if (eventsActiveSubTab === 'ev-sub-new' || (newPanel && !newPanel.classList.contains('hidden'))) {
                eventsActiveSubTab = 'ev-sub-current';
                showEventsSubTabUI('ev-sub-current');
            }
        }
    }

    function openEventsManagement() {
        applyEventsRoleAccess();
        if (!['ev-sub-current', 'ev-sub-past', 'ev-sub-new'].includes(eventsActiveSubTab) || (eventsActiveSubTab === 'ev-sub-new' && !isEventAdmin())) {
            eventsActiveSubTab = 'ev-sub-current';
        }
        showEventsSubTabUI(eventsActiveSubTab);
        if (eventsActiveSubTab === 'ev-sub-past') return loadPastEvents();
        return loadEventsAdmin();
    }

    function switchEventsSubTab(id) {
        if (!['ev-sub-new', 'ev-sub-current', 'ev-sub-past'].includes(id)) return false;
        if (id === 'ev-sub-new' && !isEventAdmin()) {
            // Staff can never open or use the creation screen, even via direct calls or DOM edits.
            eventsActiveSubTab = 'ev-sub-current';
            showEventsSubTabUI('ev-sub-current');
            resetEventForm();
            evNotify('New Event Creation is available to administrators only.', 'warn');
            loadEventsAdmin();
            return false;
        }
        eventsActiveSubTab = id;
        showEventsSubTabUI(id);
        if (id === 'ev-sub-current') loadEventsAdmin();
        else if (id === 'ev-sub-past') loadPastEvents();
        return true;
    }

    function lifecycleChip(status) {
        const label = status || 'Unknown';
        const cls = { Draft: 'chip-draft', Open: 'chip-open', Closed: 'chip-closed', Completed: 'chip-completed', Cancelled: 'chip-cancelled' }[label] || 'chip-none';
        return `<span class="chip ${cls}">${sanitise(label)}</span>`;
    }

    function currentStatusFilterValue() {
        if (!isEventAdmin()) return 'Open';
        const sel = document.getElementById('ev-current-status-filter');
        return sel ? sel.value : 'all';
    }

    // Defence in depth on top of the RPC's role/status/is_deleted enforcement.
    function isEventVisibleInCurrentList(ev, filterValue) {
        if (!ev || ev.is_deleted) return false;
        if (!isEventAdmin()) return ev.lifecycle_status === 'Open';
        if (ev.lifecycle_status !== 'Draft' && ev.lifecycle_status !== 'Open') return false;
        if (filterValue === 'Draft') return ev.lifecycle_status === 'Draft';
        if (filterValue === 'Open') return ev.lifecycle_status === 'Open';
        return true;
    }

    function isEventVisibleInPastList(ev) {
        return !!ev && !ev.is_deleted && ['Closed', 'Completed', 'Cancelled'].includes(ev.lifecycle_status);
    }

    function renderManagementEventCards(rows, screen) {
        return rows.map(ev => {
            const chips = (ev.suitable_for || []).map(s => `<span class="chip chip-none">${sanitise(s)}</span>`).join('');
            const closes = ev.registration_closes_at ? `⏰ Closes ${fmtSGT(ev.registration_closes_at)} SGT` : '⏰ No closing date';
            let actions = '';
            if (screen === 'current' && isEventAdmin() && UUID_RE.test(ev.id)) {
                const canEdit = !ev.lifecycle_status || ev.lifecycle_status === 'Draft' || ev.lifecycle_status === 'Open';
                const editBtn = canEdit ? `<button type="button" style="background:#8b5cf6;" onclick="editEvent('${ev.id}')">Edit</button>` : '';
                // Database guard only permits soft-deleting Draft events (Stage 2D-B scope).
                const removeBtn = ev.lifecycle_status === 'Draft'
                    ? `<button type="button" style="background:#dc2626;" onclick="deleteEvent('${ev.id}')">Remove</button>` : '';
                if (editBtn || removeBtn) actions = `<div class="reg-actions">${editBtn}${removeBtn}</div>`;
            }
            const readonlyNote = screen === 'past'
                ? `<div class="ev-readonly-note">Read-only historical record${ev.has_registration_history ? ' · Registration history retained' : ''}</div>` : '';
            return `<div class="reg-card ev-card" data-lifecycle="${sanitise(ev.lifecycle_status || '')}">
                <div class="ev-card-head"><span class="ev-card-title">${sanitise(ev.description)}</span>${lifecycleChip(ev.lifecycle_status)}</div>
                <div class="sub">${sanitise(fmtEventDate(ev.event_date))} · ${sanitise(fmtTime(ev.start_time))}-${sanitise(fmtTime(ev.end_time))} · ${sanitise(ev.venue)}</div>
                <div class="sub">${sanitise(capacityText(ev))}${Number(ev.waitlisted_count) > 0 ? ' · ' + sanitise(String(ev.waitlisted_count)) + ' waitlisted' : ''}</div>
                <div class="sub">${sanitise(closes)}</div>
                <div style="margin-top:6px;">${eventTypeChip(ev)}${chips}</div>
                ${ev.note ? `<div class="sub">📝 ${sanitise(ev.note)}</div>` : ''}
                ${readonlyNote}
                ${actions ? `<div class="ev-card-actions">${actions}</div>` : ''}
            </div>`;
        }).join('');
    }

    function setEvListFeedback(elId, text, type) {
        const el = document.getElementById(elId);
        if (!el) return;
        el.textContent = text || '';
        el.className = text ? `message ${type}` : 'message hidden';
    }

    async function loadEventsAdmin() {
        const listEl = document.getElementById('events-list');
        const refreshBtn = document.getElementById('ev-current-refresh-btn');
        const filterValue = currentStatusFilterValue();
        const searchEl = document.getElementById('ev-current-search');
        const term = searchEl ? searchEl.value.trim() : '';
        const statuses = !isEventAdmin()
            ? ['Open']
            : (filterValue === 'Draft' ? ['Draft'] : (filterValue === 'Open' ? ['Open'] : ['Draft', 'Open']));
        const request = ++evCurrentRequestSeq;
        if (refreshBtn) refreshBtn.disabled = true;
        setEvListFeedback('ev-current-feedback', 'Loading current events...', 'warn');
        listEl.innerHTML = '<div class="empty-state">Loading current events…</div>';

        try {
            const { data, error } = await supabaseClient.rpc('get_events_for_management', {
                p_lifecycle_statuses: statuses, p_search: term || null, p_limit: 100, p_offset: 0
            });
            if (request !== evCurrentRequestSeq) return null;
            if (error) throw error;
            if (!Array.isArray(data)) throw new Error('Unexpected event list response.');
            eventsAdminCache = data.filter(ev => isEventVisibleInCurrentList(ev, filterValue));
            listEl.innerHTML = eventsAdminCache.length
                ? renderManagementEventCards(eventsAdminCache, 'current')
                : `<div class="empty-state">${term || filterValue !== 'all' ? 'No current events match your search or filter.' : (isEventAdmin() ? 'No Draft or Open events yet.' : 'No Open events right now.')}</div>`;
            setEvListFeedback('ev-current-feedback', '', '');
            return true;
        } catch (err) {
            if (request !== evCurrentRequestSeq) return null;
            eventsAdminCache = [];
            const msg = 'Could not load current events: ' + ((err && err.message) || 'unexpected error') + '.';
            listEl.innerHTML = `<div class="message error">${sanitise(msg)}</div>`;
            setEvListFeedback('ev-current-feedback', msg, 'error');
            return false;
        } finally {
            if (request === evCurrentRequestSeq && refreshBtn) refreshBtn.disabled = false;
        }
    }

    async function loadPastEvents() {
        const listEl = document.getElementById('events-past-list');
        const refreshBtn = document.getElementById('ev-past-refresh-btn');
        const searchEl = document.getElementById('ev-past-search');
        const term = searchEl ? searchEl.value.trim() : '';
        const statuses = ['Closed', 'Completed', 'Cancelled'];
        const request = ++evPastRequestSeq;
        if (refreshBtn) refreshBtn.disabled = true;
        setEvListFeedback('ev-past-feedback', 'Loading past events...', 'warn');
        listEl.innerHTML = '<div class="empty-state">Loading past events…</div>';

        try {
            const { data, error } = await supabaseClient.rpc('get_events_for_management', {
                p_lifecycle_statuses: statuses, p_search: term || null, p_limit: 100, p_offset: 0
            });
            if (request !== evPastRequestSeq) return null;
            if (error) throw error;
            if (!Array.isArray(data)) throw new Error('Unexpected event list response.');
            eventsPastCache = data.filter(isEventVisibleInPastList);
            listEl.innerHTML = eventsPastCache.length
                ? renderManagementEventCards(eventsPastCache, 'past')
                : `<div class="empty-state">${term ? 'No past events match your search.' : 'No Closed, Completed or Cancelled events yet.'}</div>`;
            setEvListFeedback('ev-past-feedback', '', '');
            return true;
        } catch (err) {
            if (request !== evPastRequestSeq) return null;
            eventsPastCache = [];
            const msg = 'Could not load past events: ' + ((err && err.message) || 'unexpected error') + '.';
            listEl.innerHTML = `<div class="message error">${sanitise(msg)}</div>`;
            setEvListFeedback('ev-past-feedback', msg, 'error');
            return false;
        } finally {
            if (request === evPastRequestSeq && refreshBtn) refreshBtn.disabled = false;
        }
    }

    function editEvent(id) {
        if (!isEventAdmin()) {
            evNotify('Only administrators can edit events.', 'error');
            return false;
        }
        const ev = eventsAdminCache.find(e => e.id === id);
        if (!ev) return false;
        if (ev.lifecycle_status && ev.lifecycle_status !== 'Draft' && ev.lifecycle_status !== 'Open') {
            evNotify('Only Draft and Open events can be edited from Current Events.', 'error');
            return false;
        }
        editingEventId = id;
        editingEventOrig = Object.assign({}, ev);
        document.getElementById('ev-description').value = ev.description || '';
        document.getElementById('ev-date').value  = ev.event_date || '';
        document.getElementById('ev-start').value = fmtTime(ev.start_time);
        document.getElementById('ev-end').value   = fmtTime(ev.end_time);
        document.getElementById('ev-venue').value = ev.venue || '';
        document.getElementById('ev-note').value  = ev.note || '';
        const unlimited = ev.max_capacity >= UNLIMITED_CAPACITY;
        document.getElementById('ev-unlimited').checked = unlimited;
        document.getElementById('ev-capacity').value = unlimited ? '' : String(ev.max_capacity);
        toggleCapacityInput();
        document.getElementById(ev.in_boundary_only ? 'ev-boundary-in' : 'ev-boundary-all').checked = true;
        document.getElementById('ev-closes').value = isoToSgtInput(ev.registration_closes_at);
        resetImpactReviewState();
        renderSuitableCheckboxes(ev.suitable_for || []);
        eventsActiveSubTab = 'ev-sub-new';
        showEventsSubTabUI('ev-sub-new');
        refreshEventImpactReview();
        document.getElementById('ev-form-title').textContent = 'Edit event';
        document.getElementById('ev-save-btn').textContent = 'Save changes';
        document.getElementById('ev-cancel-edit-btn').classList.remove('hidden');
        document.getElementById('ev-feedback').classList.add('hidden');
        const title = document.getElementById('ev-form-title');
        if (title.scrollIntoView) title.scrollIntoView({ block: 'start', behavior: 'smooth' });
        return true;
    }

    function setEventRemovalError(message) {
        const errEl = document.getElementById('ev-remove-error');
        if (!errEl) return;
        errEl.textContent = message || '';
        errEl.classList.toggle('hidden', !message);
    }

    function focusEventsList() {
        const listEl = document.getElementById(eventsActiveSubTab === 'ev-sub-past' ? 'events-past-list' : 'events-list');
        if (listEl && typeof listEl.focus === 'function') listEl.focus();
    }

    function hideEventRemovalModal(restoreFocus = true) {
        const modal = document.getElementById('ev-remove-modal');
        if (modal) {
            modal.classList.add('hidden');
            modal.removeAttribute('aria-busy');
        }
        pendingRemoveEventId = null;
        removeEventInProgress = false;
        setEventRemovalError('');
        const confirmBtn = document.getElementById('ev-remove-confirm-btn');
        if (confirmBtn) { confirmBtn.disabled = false; confirmBtn.textContent = 'Confirm removal'; }
        const cancelBtn = document.getElementById('ev-remove-cancel-btn');
        if (cancelBtn) cancelBtn.disabled = false;
        const lastFocus = evRemoveLastFocus;
        evRemoveLastFocus = null;
        if (restoreFocus) {
            if (lastFocus && document.contains(lastFocus) && lastFocus.focus) {
                try { lastFocus.focus(); }
                catch (_) { focusEventsList(); } // triggering control may have been re-rendered
            } else {
                focusEventsList();
            }
        }
    }

    function closeEventRemovalModal() {
        if (removeEventInProgress) return;      // cannot cancel a removal already sent to the database
        hideEventRemovalModal(true);
    }

    function deleteEvent(id) {
        const modal = document.getElementById('ev-remove-modal');
        if (!modal || removeEventInProgress) return;
        if (!isEventAdmin()) {
            evNotify('Only administrators can remove events.', 'error');
            return;
        }
        const ev = id ? eventsAdminCache.find(e => e.id === id) : null;
        if (ev && ev.lifecycle_status && ev.lifecycle_status !== 'Draft') {
            evNotify('Only Draft events can be removed.', 'error');
            return;
        }
        if (!ev || !UUID_RE.test(ev.id)) {
            evNotify('This event could not be found. Please refresh the event list and try again.', 'error');
            return;
        }
        const details = document.getElementById('ev-remove-details');
        if (details) {
            details.innerHTML =
                `<div><strong>Description:</strong> ${sanitise(ev.description || '')}</div>` +
                `<div><strong>Event date:</strong> ${sanitise(fmtEventDate(ev.event_date))}</div>` +
                `<div><strong>Start / end time:</strong> ${sanitise(fmtTime(ev.start_time))} – ${sanitise(fmtTime(ev.end_time))}</div>` +
                `<div><strong>Venue:</strong> ${sanitise(ev.venue || '')}</div>` +
                `<div style="margin-top:6px;"><strong>Current Registered count:</strong> ${sanitise(String(ev.registered_count ?? 0))}</div>` +
                `<div><strong>Current Waitlisted count:</strong> ${sanitise(String(ev.waitlisted_count ?? 0))}</div>`;
        }
        pendingRemoveEventId = ev.id;
        evRemoveLastFocus = document.activeElement;
        setEventRemovalError('');
        const confirmBtn = document.getElementById('ev-remove-confirm-btn');
        if (confirmBtn) { confirmBtn.disabled = false; confirmBtn.textContent = 'Confirm removal'; }
        const cancelBtn = document.getElementById('ev-remove-cancel-btn');
        if (cancelBtn) cancelBtn.disabled = false;
        modal.classList.remove('hidden');
        if (cancelBtn) cancelBtn.focus();       // default / safe action
    }

    async function confirmEventRemoval() {
        if (removeEventInProgress) return;      // duplicate-click guard
        const modal = document.getElementById('ev-remove-modal');
        if (!modal || modal.classList.contains('hidden')) return;
        const id = pendingRemoveEventId;
        const ev = id ? eventsAdminCache.find(e => e.id === id) : null;
        if (!isEventAdmin() || (ev && ev.lifecycle_status && ev.lifecycle_status !== 'Draft') || !id || !ev || !UUID_RE.test(id)) {
            hideEventRemovalModal(true);
            evNotify('This event is no longer in the current event list. No removal request was sent.', 'error');
            return;
        }

        removeEventInProgress = true;
        const confirmBtn = document.getElementById('ev-remove-confirm-btn');
        const cancelBtn = document.getElementById('ev-remove-cancel-btn');
        if (confirmBtn) { confirmBtn.disabled = true; confirmBtn.textContent = 'Removing...'; }
        if (cancelBtn) cancelBtn.disabled = true;
        modal.setAttribute('aria-busy', 'true');
        setEventRemovalError('');
        if (modal.focus) modal.focus();

        try {
            const { error } = await supabaseClient.rpc('soft_delete_event', { p_event_id: id });
            if (error) throw error;
            hideEventRemovalModal(false);
            if (editingEventId === id) resetEventForm();
            evNotify('Event removed.', 'success');
            await loadEventsAdmin();
            focusEventsList(); // return keyboard focus to the refreshed event list
        } catch (err) {
            console.error('Remove event failed:', err);
            const msg = friendlyError(err && err.message) || 'Could not remove the event.';
            setEventRemovalError(msg);
            evNotify(msg, 'error');
            // Restore buttons while leaving the modal open; no success message or list removal.
            removeEventInProgress = false;
            modal.removeAttribute('aria-busy');
            if (confirmBtn) { confirmBtn.disabled = false; confirmBtn.textContent = 'Confirm removal'; }
            if (cancelBtn) cancelBtn.disabled = false;
            if (cancelBtn && cancelBtn.focus) cancelBtn.focus();
        }
    }
