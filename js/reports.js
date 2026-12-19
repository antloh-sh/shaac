//  ACTIVITY REPORTS
    // ─────────────────────────────────────────────
    async function loadReports() {
        const select = document.getElementById('report-select');
        try {
            const response = await fetch('reports.json');
            if (!response.ok) throw new Error(`HTTP ${response.status} loading reports.json`);
            const data = await response.json();
            const reports = data.reports || data;
            if (!Array.isArray(reports) || reports.length === 0) throw new Error("Invalid reports.json format");
            
            select.innerHTML = '<option value="" disabled selected>-- Choose a report --</option>';
            reports.forEach(r => {
                const opt = document.createElement('option');
                opt.value = r.id;
                opt.innerText = r.name;
                select.appendChild(opt);
            });
            document.getElementById('data-coverage').innerText = 'Select a report and date range';
        } catch (err) {
            console.error("Failed to load reports:", err.message);
            select.innerHTML = '<option value="" disabled selected>-- Failed to load --</option>';
            document.getElementById('data-coverage').innerText = 'Error loading report definitions';
        }
    }

    async function runReport() {
        const btn = document.getElementById('run-btn');
        const exportBtn = document.getElementById('export-btn');
        const reportId = document.getElementById('report-select').value;
        const startM = document.getElementById('start-month').value;
        const endM = document.getElementById('end-month').value;
        const resultBox = document.getElementById('result-box');
        const resultContainer = document.getElementById('result-container');

        if (!reportId) return showMsg("Please select a report.", "error");
        if (!startM || !endM) return showMsg("Please select a date range.", "error");
        if (startM > endM) return showMsg("Start month cannot be after end month.", "error");

        const start_date = `${startM}-01`;
        const endParts = endM.split('-');
        const lastDay = new Date(endParts[0], endParts[1], 0).getDate();
        const end_date = `${endM}-${lastDay}`;

        btn.innerText = "Running...";
        btn.disabled = true;
        exportBtn.classList.add('hidden');
        lastReportData = null;
        resultContainer.classList.remove('hidden');
        resultBox.innerHTML = "Processing...";

        try {
            const { data, error } = await supabaseClient.rpc('get_activity_report', {
                report_id: reportId, start_date, end_date
            });
            if (error) throw error;

            if (!data || data.length === 0) {
                resultBox.innerHTML = "<p style='text-align:center'>No records found.</p>";
                document.getElementById('data-coverage').innerText = 'No data for this period';
            } else {
                let html = `<table><thead><tr>`;
                const headers = Object.keys(data[0]);
                headers.forEach(h => {
                    html += `<th>${sanitise(h.replace(/_/g, ' ').replace(/\b\w/g, c => c.toUpperCase()))}</th>`;
                });
                html += `</tr></thead><tbody>`;
                data.forEach(row => {
                    html += `<tr>`;
                    headers.forEach(h => {
                        html += `<td>${sanitise(row[h] ?? '')}</td>`;
                    });
                    html += `</tr>`;
                });
                html += `</tbody></table>`;
                resultBox.innerHTML = html;
                lastReportData = data;
                lastReportLabel = `${reportId}_${startM}_to_${endM}`;
                exportBtn.classList.remove('hidden');
                
                const reportName = document.getElementById('report-select').options[document.getElementById('report-select').selectedIndex].text;
                document.getElementById('data-coverage').innerText = `Showing: ${reportName} (${startM} to ${endM})`;
            }
        } catch (err) {
            console.error("Report failed:", err);
            showMsg(sanitise(err.message) || "An unexpected error occurred.", "error");
            resultBox.innerHTML = "Error loading data.";
            document.getElementById('data-coverage').innerText = 'Error loading data';
        } finally {
            btn.innerText = "Execute Query";
            btn.disabled = false;
        }
    }

    function exportReportToCSV() {
        if (!lastReportData || lastReportData.length === 0) return;
        const escape = (val) => {
            const str = val === null || val === undefined ? '' : String(val);
            return /[",\n\r]/.test(str) ? `"${str.replace(/"/g, '""')}"` : str;
        };
        const headers = Object.keys(lastReportData[0]);
        const display = headers.map(h => h.replace(/_/g, ' ').replace(/\b\w/g, c => c.toUpperCase()));
        const rows = [display.join(','), ...lastReportData.map(row =>
            headers.map(h => escape(row[h])).join(',')
        )];
        const blob = new Blob([rows.join('\n')], { type: 'text/csv;charset=utf-8;' });
        const url = URL.createObjectURL(blob);
        const safe = lastReportLabel.replace(/[^a-zA-Z0-9\s_-]/g, '').trim().replace(/\s+/g, '_');
        const link = document.createElement('a');
        link.href = url; link.download = `Report_${safe}.csv`;
        document.body.appendChild(link); link.click();
        document.body.removeChild(link); URL.revokeObjectURL(url);
    }

    // ─────────────────────────────────────────────
    //  ATTENDANCE REPORT
    // ─────────────────────────────────────────────
    let lastAttendanceData = null;
    let lastAttendanceLabel = '';

    async function loadActivityNames() {
        const select = document.getElementById('attendance-activity-select');
        if (!select) return;
        try {
            const { data, error } = await supabaseClient.rpc('get_activity_names');
            if (error) throw error;
            select.innerHTML = '<option value="" disabled selected>-- Choose an activity --</option>';
            (data || []).forEach(row => {
                const opt = document.createElement('option');
                opt.value = row.activitydisplay;
                opt.innerText = row.activitydisplay;
                select.appendChild(opt);
            });
        } catch (err) {
            console.error("Failed to load activity names:", err.message);
            select.innerHTML = '<option value="" disabled selected>-- Failed to load --</option>';
        }
    }

    async function runAttendanceReport() {
        const btn          = document.getElementById('attendance-run-btn');
        const exportBtn    = document.getElementById('attendance-export-btn');
        const activityName = document.getElementById('attendance-activity-select').value;
        const startM       = document.getElementById('attendance-start-month').value;
        const endM         = document.getElementById('attendance-end-month').value;
        const inBoundary   = document.getElementById('attendance-boundary-toggle').checked;
        const resultBox    = document.getElementById('attendance-result-box');
        const resultContainer = document.getElementById('attendance-result-container');

        if (!activityName) return showMsg("Please select an activity.", "error");
        if (!startM || !endM) return showMsg("Please select a date range.", "error");
        if (startM > endM) return showMsg("Start month cannot be after end month.", "error");

        const start_date = `${startM}-01`;
        const endParts   = endM.split('-');
        const lastDay    = new Date(endParts[0], endParts[1], 0).getDate();
        const end_date   = `${endM}-${lastDay}`;

        btn.innerText = "Running...";
        btn.disabled  = true;
        exportBtn.classList.add('hidden');
        lastAttendanceData = null;
        resultContainer.classList.remove('hidden');
        resultBox.innerHTML = "Processing...";

        try {
            const { data, error } = await supabaseClient.rpc('get_activity_attendance_report', {
                activity_name: activityName, start_date, end_date, in_boundary_only: inBoundary
            });
            if (error) throw error;

            if (!data || data.length === 0) {
                resultBox.innerHTML = "<p style='text-align:center'>No records found.</p>";
            } else {
                let html = `<table><thead><tr><th>Name</th><th>NRIC</th><th>Phone</th><th style="text-align:center;">Sessions</th></tr></thead><tbody>`;
                data.forEach(row => {
                    const badge = row.is_terminated ? ` <span style="color:#ef4444;font-size:0.75rem;font-weight:600;">(Terminated)</span>` : '';
                    html += `<tr>
                        <td>${sanitise(row.fullnamenative)}${badge}</td>
                        <td>${sanitise(row.registrationdocumentnumber)}</td>
                        <td>${sanitise(row.phone) || 'N/A'}</td>
                        <td style="text-align:center;">${row.attendance_count}</td>
                    </tr>`;
                });
                html += `</tbody></table>`;
                resultBox.innerHTML = html;
                lastAttendanceData  = data;
                lastAttendanceLabel = `${activityName}_${startM}_to_${endM}${inBoundary ? '_InBoundary' : ''}`;
                exportBtn.classList.remove('hidden');
            }
        } catch (err) {
            console.error("Attendance report failed:", err);
            showMsg(sanitise(err.message) || "An unexpected error occurred.", "error");
            resultBox.innerHTML = "Error loading data.";
        } finally {
            btn.innerText = "Run Attendance Report";
            btn.disabled  = false;
        }
    }

    function exportAttendanceCSV() {
        if (!lastAttendanceData || lastAttendanceData.length === 0) return;
        const escape = (val) => {
            const str = val === null || val === undefined ? '' : String(val);
            return /[",\n\r]/.test(str) ? `"${str.replace(/"/g, '""')}"` : str;
        };
        const headers = ['fullnamenative','registrationdocumentnumber','phone','attendance_count','is_terminated'];
        const display = ['Name','NRIC','Phone','Sessions','Terminated'];
        const rows = [display.join(','), ...lastAttendanceData.map(row =>
            headers.map(h => escape(h === 'is_terminated' ? (row[h] ? 'Yes' : 'No') : row[h])).join(',')
        )];
        const blob = new Blob([rows.join('\n')], { type: 'text/csv;charset=utf-8;' });
        const url  = URL.createObjectURL(blob);
        const safe = lastAttendanceLabel.replace(/[^a-zA-Z0-9\s_-]/g,'').trim().replace(/\s+/g,'_');
        const link = document.createElement('a');
        link.href = url; link.download = `Attendance_${safe}.csv`;
        document.body.appendChild(link); link.click();
        document.body.removeChild(link); URL.revokeObjectURL(url);
    }

    // ─────────────────────────────────────────────
    //  INACTIVE MEMBERS REPORT
    // ─────────────────────────────────────────────
    let lastInactiveData  = null;
    let lastInactiveLabel = '';

    function getFYCutoffDate() {
        const today = new Date();
        const fyYear = today.getMonth() >= 3 ? today.getFullYear() : today.getFullYear() - 1;
        return `${fyYear}-04-01`;
    }

    function toggleInactiveMode() {
        const mode = document.getElementById('inactive-mode-select').value;
        const monthsRow = document.getElementById('inactive-months-row');
        if (mode === 'months') {
            monthsRow.style.display = 'flex';
            monthsRow.classList.remove('hidden');
        } else {
            monthsRow.style.display = 'none';
        }
    }

    async function runInactiveReport() {
        const mode = document.getElementById('inactive-mode-select').value;
        if (mode === 'fy') {
            await _runInactive(null, getFYCutoffDate());
        } else {
            const months = parseInt(document.getElementById('inactive-months-input').value);
            if (!months || months < 1) return showMsg("Please enter a number of months (minimum 1).", "error");
            await _runInactive(months, null);
        }
    }

    async function _runInactive(months, cutoff) {
        const btn         = document.getElementById('inactive-run-btn');
        const exportBtn   = document.getElementById('inactive-export-btn');
        const inBoundary  = document.getElementById('inactive-boundary-toggle').checked;
        const resultBox   = document.getElementById('inactive-result-box');
        const resultContainer = document.getElementById('inactive-result-container');

        btn.innerText = "Running...";
        btn.disabled  = true;
        exportBtn.classList.add('hidden');
        lastInactiveData = null;
        resultContainer.classList.remove('hidden');
        resultBox.innerHTML = "Processing...";

        const params = { in_boundary_only: inBoundary };
        if (cutoff) {
            params.cutoff_date = cutoff;
            lastInactiveLabel  = `Inactive_since_FY_${cutoff}${inBoundary ? '_InBoundary' : ''}`;
        } else {
            params.inactive_months = months;
            lastInactiveLabel      = `Inactive_${months}months${inBoundary ? '_InBoundary' : ''}`;
        }

        try {
            const { data, error } = await supabaseClient.rpc('get_inactive_members', params);
            if (error) throw error;

            if (!data || data.length === 0) {
                resultBox.innerHTML = "<p style='text-align:center'>No inactive members found.</p>";
            } else {
                let html = `<div style="font-size:0.85rem;color:#64748b;margin-bottom:8px;">${data.length} member${data.length === 1 ? '' : 's'} found</div>`;
                html += `<table><thead><tr><th>Name</th><th>NRIC</th><th>Phone</th><th style="text-align:center;">Last Activity</th><th style="text-align:center;">Total Sessions</th></tr></thead><tbody>`;
                data.forEach(row => {
                    html += `<tr>
                        <td>${sanitise(row.fullnamenative)}</td>
                        <td>${sanitise(row.registrationdocumentnumber)}</td>
                        <td>${sanitise(row.phone) || 'N/A'}</td>
                        <td style="text-align:center;">${row.last_activity_date ? sanitise(row.last_activity_date) : '<span style="color:#ef4444;">Never</span>'}</td>
                        <td style="text-align:center;">${row.total_sessions}</td>
                    </tr>`;
                });
                html += `</tbody></table>`;
                resultBox.innerHTML = html;
                lastInactiveData = data;
                exportBtn.classList.remove('hidden');
            }
        } catch (err) {
            console.error("Inactive report failed:", err);
            showMsg(sanitise(err.message) || "An unexpected error occurred.", "error");
            resultBox.innerHTML = "Error loading data.";
        } finally {
            btn.innerText = "Run Inactive Report";
            btn.disabled  = false;
        }
    }

    function exportInactiveCSV() {
        if (!lastInactiveData || lastInactiveData.length === 0) return;
        const escape = (val) => {
            const str = val === null || val === undefined ? '' : String(val);
            return /[",\n\r]/.test(str) ? `"${str.replace(/"/g, '""')}"` : str;
        };
        const headers = ['fullnamenative','registrationdocumentnumber','phone','last_activity_date','total_sessions'];
        const display = ['Name','NRIC','Phone','Last Activity Date','Total Sessions'];
        const rows = [display.join(','), ...lastInactiveData.map(row =>
            headers.map(h => escape(row[h] ?? (h === 'last_activity_date' ? 'Never' : ''))).join(',')
        )];
        const blob = new Blob([rows.join('\n')], { type: 'text/csv;charset=utf-8;' });
        const url  = URL.createObjectURL(blob);
        const safe = lastInactiveLabel.replace(/[^a-zA-Z0-9\s_-]/g,'').trim().replace(/\s+/g,'_');
        const link = document.createElement('a');
        link.href = url; link.download = `${safe}.csv`;
        document.body.appendChild(link); link.click();
        document.body.removeChild(link); URL.revokeObjectURL(url);
    }