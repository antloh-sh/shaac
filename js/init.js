// ─────────────────────────────────────────────
//  MONTH INPUT COMPATIBILITY (Firefox desktop has no <input type="month">)
// ─────────────────────────────────────────────
function supportsMonthInput() {
    const probe = document.createElement('input');
    probe.setAttribute('type', 'month');
    return probe.type === 'month';   // unsupported browsers fall back to 'text'
}

// Replaces an unsupported month input with Month + Year dropdowns.
// The original <input> stays in the DOM (type=hidden) holding "YYYY-MM",
// so all existing code reading .value keeps working unchanged.
function buildMonthSelects(input) {
    const names = ['January','February','March','April','May','June',
                   'July','August','September','October','November','December'];
    const wrap = document.createElement('div');
    wrap.style.cssText = 'display:flex;gap:6px;';

    const monthSel = document.createElement('select');
    monthSel.style.cssText = 'flex:1;min-width:0;padding-left:10px;padding-right:6px;';
    monthSel.innerHTML = '<option value="">Month</option>' +
        names.map((n, i) => `<option value="${String(i + 1).padStart(2, '0')}">${n}</option>`).join('');

    const yearSel = document.createElement('select');
    yearSel.style.cssText = 'flex:1;min-width:0;padding-left:10px;padding-right:6px;';
    const thisYear = new Date().getFullYear();
    let yearOpts = '<option value="">Year</option>';
    for (let y = thisYear + 1; y >= thisYear - 6; y--) yearOpts += `<option value="${y}">${y}</option>`;
    yearSel.innerHTML = yearOpts;

    const sync = () => {
        input.value = (monthSel.value && yearSel.value) ? `${yearSel.value}-${monthSel.value}` : '';
        input.dispatchEvent(new Event('change'));
    };
    monthSel.addEventListener('change', sync);
    yearSel.addEventListener('change', sync);

    input.type = 'hidden';
    input.parentNode.insertBefore(wrap, input);
    wrap.appendChild(monthSel);
    wrap.appendChild(yearSel);
    input._monthSel = monthSel;
    input._yearSel  = yearSel;
}

// Sets a month value on either a native or a fallback (select-based) field.
function setMonthValue(input, val) {
    input.value = val;
    if (input._monthSel && input._yearSel) {
        const [y, m] = (val || '-').split('-');
        input._yearSel.value  = y || '';
        input._monthSel.value = m || '';
    }
}

// Wires start/end pairs: builds fallbacks if needed and keeps end >= start.
function initMonthInputs() {
    const nativeOk = supportsMonthInput();
    [['start-month', 'end-month'], ['attendance-start-month', 'attendance-end-month']]
        .forEach(([startId, endId]) => {
            const startEl = document.getElementById(startId);
            const endEl   = document.getElementById(endId);
            if (!startEl || !endEl) return;
            if (!nativeOk) { buildMonthSelects(startEl); buildMonthSelects(endEl); }
            startEl.addEventListener('change', () => {
                endEl.min = startEl.value || '';
                if (startEl.value && endEl.value && endEl.value < startEl.value) {
                    setMonthValue(endEl, startEl.value);
                }
            });
        });
}

// ─────────────────────────────────────────────
//  INIT
// ─────────────────────────────────────────────

// Reusable: shows the main app and loads role-based tabs.
// Called after normal login AND after first-time password setup.
async function loadSyncMetadata() {
    try {
        const { data, error } = await supabaseClient.rpc('get_sync_metadata');
        if (error) throw error;
        const fmt = (dateStr) => {
            if (!dateStr) return 'Not yet synced';
            const d = new Date(dateStr);
            return d.toLocaleDateString('en-SG', { day: 'numeric', month: 'long', year: 'numeric' });
        };
        const members    = data?.find(r => r.key === 'members');
        const activities = data?.find(r => r.key === 'activities');
        document.getElementById('sync-members-date').innerText   = fmt(members?.last_sync);
        document.getElementById('sync-activities-date').innerText = fmt(activities?.last_sync);
    } catch (err) {
        console.error("Failed to load sync metadata:", err.message);
        document.getElementById('sync-members-date').innerText   = 'Unavailable';
        document.getElementById('sync-activities-date').innerText = 'Unavailable';
    }
}

async function proceedToMainApp(userId) {
    document.getElementById('login-section').classList.add('hidden');
    document.getElementById('reset-section').classList.add('hidden');
    // Hide the set-password panel (shown for invite / recovery flows) and wipe the typed password
    document.getElementById('password-update-section').classList.add('hidden');
    document.getElementById('new-password').value = '';
    document.getElementById('title').classList.add('hidden');
    document.getElementById('main-app').classList.remove('hidden');
    switchTab('search-section');
    loadSyncMetadata(); // non-blocking - runs in background

    try {
        const { data: profile, error: profileError } = await supabaseClient
            .from('profiles').select('role').eq('id', userId).single();

        if (profileError) {
            console.error("Could not load user profile:", profileError.message);
        } else {
            currentUserRole = profile?.role || null;
            // Staff and admins can register people for events
            if (currentUserRole === 'admin' || currentUserRole === 'staff') {
                document.getElementById('register-tab-btn').classList.remove('hidden');
                document.getElementById('events-tab-btn').classList.remove('hidden');
            }
            // Admin-only tabs
            if (currentUserRole === 'admin') {
                document.getElementById('activity-tab-btn').classList.remove('hidden');
                document.getElementById('admin-tab-btn').classList.remove('hidden');
                document.getElementById('etl-tab-btn').classList.remove('hidden');
                await loadReports();
                await loadActivityNames();
            }
        }
        if (typeof applyEventsRoleAccess === 'function') applyEventsRoleAccess();
    } catch (err) {
        console.error("Error during post-login initialization:", err);
        showMsg("Some features may not have loaded correctly. Try refreshing the page.", "error");
    }
}

window.onload = async () => {
    initMonthInputs();
    initEventUI();
    resetIdleTimer(); // from auth-config.js

    // FIX #9: handle token expiry and forced sign-out
    supabaseClient.auth.onAuthStateChange((event) => {
        if (event === "PASSWORD_RECOVERY") {
            isRecovering = true;
            showView('password-update-section');
        }
        // Redirect to login if session is lost while app is open
        if (event === "SIGNED_OUT") {
            document.getElementById('main-app').classList.add('hidden');
            document.getElementById('title').classList.remove('hidden');
            showView('login-section');
        }
    });

    let session = null;
    try {
        const { data, error } = await supabaseClient.auth.getSession();
        if (error) throw error;
        session = data.session;
    } catch (err) {
        console.error("Failed to resolve session:", err);
        showView('login-section');
        return; // never proceed to DB calls without a resolved session
    }

    setTimeout(async () => {
        if (isRecovering) return;

        if (session?.user?.id) {
            // Check has_set_password BEFORE showing any app content.
            // Covers both the PASSWORD_RECOVERY flow and the invite-link
            // (SIGNED_IN) flow, which Supabase does not flag as recovery.
            const { data: profile, error: profileError } = await supabaseClient
                .from('profiles')
                .select('has_set_password')
                .eq('id', session.user.id)
                .single();

            if (profileError) {
                console.error("Could not verify password setup status:", profileError.message);
                showMsg("Could not verify account status. Please contact your admin.", "error");
                showView('login-section');
                return;
            }

            // Fail-closed: anything other than an explicit true (false, NULL, missing)
            // sends the user to set a password before any app content loads.
            if (profile?.has_set_password !== true) {
                // Block all app content until a real password is set
                isRecovering = true;
                showView('password-update-section');
                return;
            }

            await proceedToMainApp(session.user.id);
        } else {
            showView('login-section');
        }
    }, 150);
};
