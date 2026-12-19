function handleKeyPress(event) { if (event.key === "Enter") handleSearch(); }

// ─────────────────────────────────────────────
//  MEMBER SEARCH
// ─────────────────────────────────────────────
async function handleSearch() {
    const term = document.getElementById('search-input').value.trim();
    const resultsDiv = document.getElementById('search-results');
    if (term.length < 2) return;
    resultsDiv.innerHTML = "<p>Searching...</p>";
    const { data, error } = await supabaseClient.rpc('search_members_generic', { search_term: term });
    if (error) { resultsDiv.innerHTML = `<div class="message error">${sanitise(error.message)}</div>`; return; }
    if (!data || data.length === 0) { resultsDiv.innerHTML = `<div class="empty-state"><p>🚫 No results found</p></div>`; return; }
    resultsDiv.innerHTML = data.map(member => `
        <div class="result-item">
            <div class="member-header">
                <div>
                    <div class="member-name">${sanitise(member.fullnamenative)}${member.toaddressas ? ` (${sanitise(member.toaddressas)})` : ''}</div>
                    ${member.currentmembershipstatus === 'Terminated' ? `<span style="color:#ef4444;font-weight:600;font-size:0.9rem;">Terminated</span>` : ''}
                    ${member.household_count > 0 ? `<div style="margin-top:4px;"><span style="background:#eef2ff;color:#6366f1;padding:3px 10px;border-radius:12px;font-size:0.8rem;font-weight:600;">🏠 ${member.household_count} household member${member.household_count === 1 ? '' : 's'}</span></div>` : ''}
                </div>
                <div style="display:flex; gap:8px; flex-direction:column;">
                    <button class="nok-btn" onclick="fetchNOK('${sanitise(member.registrationdocumentnumber)}')">NOK</button>
                    ${member.household_count > 0 ? `<button class="nok-btn" style="background:#6366f1;" onclick="fetchHousehold('${sanitise(member.registrationdocumentnumber)}')">Household</button>` : ''}
                    <button class="nok-btn" style="background:#0ea5e9;" onclick="fetchMemberActivities('${sanitise(member.registrationdocumentnumber)}')">Activities</button>
                </div>
            </div>
            <div class="member-details">
                <strong>Gender:</strong> ${sanitise(member.gender) || 'Not Specified'}<br>
                <strong>DOB:</strong> ${sanitise(member.dateofbirth) || 'N/A'}<br>
                <strong>NRIC:</strong> ${sanitise(member.registrationdocumentnumber)}<br>
                <strong>Tel:</strong> ${sanitise(member.phone) || 'N/A'}
            </div>
            <div class="result-address">
                <strong>Address:</strong><br>${sanitise(member.fulladdress) || 'N/A'}
                <div style="margin-top:8px;"><strong>In Service Boundary:</strong> ${member.resideswithinserviceboundarystr ? '<span style="color:#16a34a;">Yes</span>' : '<span style="color:#ef4444;">No</span>'}</div>
            </div>
            <div id="nok-list-${sanitise(member.registrationdocumentnumber)}" class="nok-container hidden"></div>
            <div id="household-list-${sanitise(member.registrationdocumentnumber)}" class="nok-container hidden" style="border-color:#6366f1;"></div>
            <div id="activities-list-${sanitise(member.registrationdocumentnumber)}" class="nok-container hidden" style="border-color:#0ea5e9;"></div>
        </div>`).join('');
}

async function fetchNOK(regNo) {
    const container = document.getElementById(`nok-list-${regNo}`);
    if (!container.classList.contains('hidden')) { container.classList.add('hidden'); return; }
    container.classList.remove('hidden');
    container.innerHTML = "Loading NOK...";
    const { data, error } = await supabaseClient.rpc('get_member_nok', { reg_no: regNo });
    // FIX #9 surface NOK fetch errors rather than silently showing nothing
    if (error) { container.innerHTML = `<p style="color:#ef4444;">Error: ${sanitise(error.message)}</p>`; return; }
    if (!data || data.length === 0) { container.innerHTML = "<p>No NOK found.</p>"; return; }
    container.innerHTML = `<div style="font-weight:bold;color:#3b82f6;">Family Contacts:</div>` +
        data.map(nok => `
            <div style="font-size:1rem;padding:8px 0;border-bottom:1px solid #eee;">
                <strong>${sanitise(nok.familymembername)}</strong> (${sanitise(nok.relationshiptofollowiltcmasterlist) || 'N/A'})<br>
                Mobile: ${sanitise(nok.mobilephone) || 'N/A'}
            </div>`).join('');
}

function calcAge(dobStr) {
    if (!dobStr) return 'N/A';
    const dob = new Date(dobStr);
    if (isNaN(dob.getTime())) return 'N/A';
    const today = new Date();
    let age = today.getFullYear() - dob.getFullYear();
    const hasNotHadBirthdayYet = (today.getMonth() < dob.getMonth()) ||
        (today.getMonth() === dob.getMonth() && today.getDate() < dob.getDate());
    if (hasNotHadBirthdayYet) age--;
    return age;
}

async function fetchMemberActivities(regNo) {
    const container = document.getElementById(`activities-list-${regNo}`);
    if (!container.classList.contains('hidden')) { container.classList.add('hidden'); return; }
    container.classList.remove('hidden');
    container.innerHTML = "Loading activities...";
    const { data, error } = await supabaseClient.rpc('get_member_activities', { reg_no: regNo });
    if (error) { container.innerHTML = `<p style="color:#ef4444;">Error: ${sanitise(error.message)}</p>`; return; }
    if (!data || data.length === 0) { container.innerHTML = "<p>No activities found.</p>"; return; }
    container.innerHTML = `<div style="font-weight:bold;color:#0ea5e9;">🏃 Activities (${data.length}):</div>` +
        data.map(a => `
            <div style="font-size:1rem;padding:8px 0;border-bottom:1px solid #eee;">
                ${sanitise(a.activitydatedisplay)} &nbsp;·&nbsp; ${sanitise(a.activitydisplay)}
            </div>`).join('');
}

async function fetchHousehold(regNo) {
    const container = document.getElementById(`household-list-${regNo}`);
    if (!container.classList.contains('hidden')) { container.classList.add('hidden'); return; }
    container.classList.remove('hidden');
    container.innerHTML = "Loading household members...";
    const { data, error } = await supabaseClient.rpc('get_household_members', { reg_no: regNo });
    if (error) { container.innerHTML = `<p style="color:#ef4444;">Error: ${sanitise(error.message)}</p>`; return; }
    if (!data || data.length === 0) { container.innerHTML = "<p>No other household members found.</p>"; return; }
    container.innerHTML = `<div style="font-weight:bold;color:#6366f1;">🏠 Household Members:</div>` +
        data.map(h => `
            <div style="font-size:1rem;padding:8px 0;border-bottom:1px solid #eee;">
                <strong>${sanitise(h.fullnamenative)}</strong>
                ${h.currentmembershipstatus === 'Terminated' ? `<span style="color:#ef4444;font-weight:600;font-size:0.8rem;"> (Terminated)</span>` : ''}<br>
                Gender: ${sanitise(h.gender) || 'N/A'} &nbsp;·&nbsp; Age: ${calcAge(h.dateofbirth)} &nbsp;·&nbsp; DOB: ${sanitise(h.dateofbirth) || 'N/A'}<br>
                Tel: ${sanitise(h.phone) || 'N/A'}
            </div>`).join('');
}
