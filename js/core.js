// ─────────────────────────────────────────────
//  STATE
// ─────────────────────────────────────────────
let isRecovering = false;

// ─────────────────────────────────────────────
//  UI HELPERS
// ─────────────────────────────────────────────

// XSS defence: escape all database values before injecting into innerHTML
function sanitise(str) {
    if (str === null || str === undefined) return '';
    return String(str)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#x27;');
}

function showMsg(text, type) {
    const el = document.getElementById('msg');
    el.innerText = text;
    el.className = `message ${type}`;
    el.classList.remove('hidden');
    setTimeout(() => el.classList.add('hidden'), 5000);
}

function showView(sectionId) {
    ['login-section','reset-section','password-update-section',
     'search-section','activity-section','etl-section','activities-etl-section','register-section','events-section']
        .forEach(id => { const el = document.getElementById(id); if (el) el.classList.add('hidden'); });
    document.getElementById(sectionId).classList.remove('hidden');
}

function switchTab(viewId) {
    ['search-section','activity-section','etl-section','activities-etl-section','register-section','events-section']
        .forEach(id => { const el = document.getElementById(id); if (el) el.classList.add('hidden'); });
    document.getElementById(viewId).classList.remove('hidden');

    document.querySelectorAll('.tab-nav button').forEach(b => b.classList.remove('active'));
    const btnMap = {
        'search-section':         'search-tab-btn',
        'activity-section':       'activity-tab-btn',
        'etl-section':            'admin-tab-btn',
        'activities-etl-section': 'etl-tab-btn',
        'register-section':       'register-tab-btn',
        'events-section':         'events-tab-btn'
    };
    document.getElementById(btnMap[viewId]).classList.add('active');

    // refresh live data whenever these tabs are opened
    if (viewId === 'register-section') loadRegistrationEvents();
    if (viewId === 'events-section') {
        if (typeof openEventsManagement === 'function') openEventsManagement();
        else loadEventsAdmin();
    }
}

function switchReportsSubTab(subTabId) {
    ['sub-reports','sub-attendance','sub-inactive'].forEach(id => {
        document.getElementById(id).classList.add('hidden');
    });
    document.getElementById(subTabId).classList.remove('hidden');

    const btns = {
        'sub-reports':    'sub-reports-btn',
        'sub-attendance': 'sub-attendance-btn',
        'sub-inactive':   'sub-inactive-btn'
    };
    Object.entries(btns).forEach(([tab, btnId]) => {
        const btn = document.getElementById(btnId);
        if (tab === subTabId) {
            btn.style.background = tab === 'sub-inactive' ? '#6366f1' : '#f59e0b';
            btn.style.color = 'white';
        } else {
            btn.style.background = '#e2e8f0';
            btn.style.color = '#475569';
        }
    });

    // Init inactive tab on open
    if (subTabId === 'sub-inactive') {
        const today = new Date();
        const fyStart = today.getMonth() >= 3
            ? new Date(today.getFullYear(), 3, 1)
            : new Date(today.getFullYear() - 1, 3, 1);
        document.getElementById('fy-label').innerText =
            `📅 Current FY: ${fyStart.toLocaleDateString('en-SG', { day:'numeric', month:'long', year:'numeric' })} onwards`;
        toggleInactiveMode();
    }
}

function updateDropLabel(inputId, labelId) {
    const f = document.getElementById(inputId).files[0];
    const fallbacks = {
        membershipFileDisplay: 'Tap to select AACMemberDetails CSV',
        familyFileDisplay:     'Tap to select FamilyMembersListing CSV',
        residentsFileDisplay:  'Tap to select DataListing-AACMembership CSV'
    };
    document.getElementById(labelId).innerText = f ? f.name : (fallbacks[labelId] || 'Tap to select a file');
    document.getElementById(inputId).closest('.drop-zone').classList.toggle('selected', !!f);
}

let passwordVisibilityTimer = null;
function togglePasswordVisibility(inputId) {
    const input = document.getElementById(inputId);
    const icon  = input.nextElementSibling;
    const isShowing = input.type === 'password';
    input.type  = isShowing ? 'text' : 'password';
    icon.innerText = isShowing ? '🔒' : '👁️';

    // Auto-revert to hidden after 5 seconds for security
    if (passwordVisibilityTimer) clearTimeout(passwordVisibilityTimer);
    if (isShowing) {
        passwordVisibilityTimer = setTimeout(() => {
            input.type = 'password';
            icon.innerText = '👁️';
        }, 5000);
    }
}
