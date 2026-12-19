    //  ACTIVITY REPORTS
    // ─────────────────────────────────────────────
    async function loadReports() {
        const select = document.getElementById('report-select');
        try {
            const response = await fetch('reports.json');
            if (!response.ok) throw new Error(`HTTP ${response.status} loading reports.json`);
            const data = await response.json();
            const reports = data.reports || data;
            if (!Array.isArray(reports) || reports.length === 0) throw new Error("reports.json is empty or malformed");

            reports.forEach(report => {
                const opt = document.createElement('option');
                opt.value     = report.id;
                opt.innerText = report.name;
                select.appendChild(opt);
            });
            select.disabled = false;
        } catch (err) {
            console.error("Failed to load reports.json:", err);
            showMsg(`Could not load report list: ${err.message}`, "error");
            select.disabled = true;
            const runBtn = document.getElementById('run-btn');
            if (runBtn) runBtn.disabled = true;
        }
    }

    async function runReport() {
        const btn       = document.getElementById('run-btn');
        const reportRPC = document.getElementById('report-select').value;
        const startM    = document.getElementById('start-month').value;
        const endM      = document.getElementById('end-month').value;
        const resultBox = document.getElementById('result-box');
        const resultContainer = document.getElementById('result-container');

        if (!reportRPC || !startM || !endM) {
            showMsg("Please select a report and date range", "error");
            return;
        }

        if (startM > endM) {
            showMsg("Start month cannot be after end month", "error");
            return;
        }

        const start_date = `${startM}-01`;
        const endParts   = endM.split('-');
        const lastDay    = new Date(endParts[0], endParts[1], 0).getDate();
        const end_date   = `${endM}-${lastDay}`;

        btn.innerText    = "Calculating...";
        btn.disabled     = true;
        resultContainer.classList.remove('hidden');
        resultBox.innerHTML = "Processing...";
        document.getElementById('data-coverage').innerText = `${startM} → ${endM}`;

        // Remove any existing export button and header
        const existingExportBtn = document.getElementById('export-csv-btn');
        if (existingExportBtn) existingExportBtn.remove();
        const existingHeader = document.getElementById('results-header');
        if (existingHeader) existingHeader.remove();

        const { data: { session } } = await supabaseClient.auth.getSession();
        if (!session) {
            showMsg("Your session has expired. Please log in again.", "error");
            resultBox.innerHTML = "Session expired.";
            btn.innerText = "Execute Query";
            btn.disabled  = false;
            return;
        }

        try {
            const { data, error } = await supabaseClient.rpc(reportRPC, { start_date, end_date });
            if (error) throw error;

            // Create results header with export button
            const headerDiv = document.createElement('div');
            headerDiv.id = 'results-header';
            headerDiv.style.cssText = 'display: flex; justify-content: space-between; align-items: center; margin: 16px 0 12px 0; padding: 12px 16px; background: #f8fafc; border-radius: 8px; border: 1px solid #e2e8f0;';
            
            const rowCountSpan = document.createElement('span');
            rowCountSpan.style.cssText = 'font-weight: 600; color: #475569;';
            
            const exportBtn = document.createElement('button');
            exportBtn.id = 'export-csv-btn';
            exportBtn.innerText = '📥 Download CSV';
            exportBtn.style.cssText = 'background: #3b82f6; color: white; border: none; border-radius: 6px; padding: 8px 20px; font-weight: 600; cursor: pointer; font-size: 0.9rem; transition: opacity 0.2s;';
            exportBtn.onmouseover = () => exportBtn.style.opacity = '0.85';
            exportBtn.onmouseout = () => exportBtn.style.opacity = '1';
            exportBtn.onclick = exportReportToCSV;
            
            headerDiv.appendChild(rowCountSpan);
            headerDiv.appendChild(exportBtn);
            
            // Insert header before result box
            resultContainer.insertBefore(headerDiv, resultBox);

            if (Array.isArray(data)) {
                if (data.length === 0) {
                    resultBox.innerHTML = "<p style='text-align:center'>No records found.</p>";
                    rowCountSpan.innerText = '📊 0 rows';
                    exportBtn.disabled = true;
                    exportBtn.style.opacity = '0.5';
                    exportBtn.title = 'No data to export';
                } else {
                    rowCountSpan.innerText = `📊 ${data.length.toLocaleString()} rows`;
                    
                    // Store the original column names for CSV export
                    const originalHeaders = Object.keys(data[0]);
                    // Store them on the result box for the export function to access
                    resultBox.dataset.headers = JSON.stringify(originalHeaders);
                    
                    // Display with formatted headers (spaces, uppercase for readability)
                    const displayHeaders = originalHeaders.map(h => h.replace(/_/g,' ').toUpperCase());
                    let html = `<table><thead><tr>${displayHeaders.map(h => `<th>${sanitise(h)}</th>`).join('')}</tr></thead><tbody>`;
                    data.forEach(row => {
                        html += `<tr>${originalHeaders.map(h => `<td>${sanitise(row[h]) ?? '-'}</td>`).join('')}</tr>`;
                    });
                    html += `</tbody></table>`;
                    resultBox.innerHTML = html;
                    
                    // Enable export button
                    exportBtn.disabled = false;
                    exportBtn.style.opacity = '1';
                }
            } else {
                // Handle single-number reports (non-array results)
                resultBox.innerHTML = `<span class="big-number">${data ?? 0}</span>`;
                rowCountSpan.innerText = '📊 Result';
                exportBtn.disabled = false;
                exportBtn.style.opacity = '1';
                
                // For single numbers, handle export differently
                exportBtn.onclick = () => {
                    const val = data ?? 0;
                    const csvContent = '\uFEFFResult\n' + val;
                    const blob = new Blob([csvContent], { type: 'text/csv;charset=utf-8;' });
                    const link = document.createElement('a');
                    const url = URL.createObjectURL(blob);
                    link.href = url;
                    link.download = `${reportRPC}_${startM}_to_${endM}.csv`;
                    document.body.appendChild(link);
                    link.click();
                    document.body.removeChild(link);
                    URL.revokeObjectURL(url);
                    showMsg('✅ CSV exported successfully', 'success');
                };
            }
        } catch (err) {
            console.error("Report RPC failed:", err);

            const isPermissionError =
                err?.code === '42501' ||
                err?.code === 'PGRST301' ||
                /permission denied|JWT|not authorized/i.test(err?.message || '');

            if (isPermissionError) {
                showMsg("You don't have permission to run this report, or your session expired. Please refresh and log in again.", "error");
                resultBox.innerHTML = "Access denied.";
            } else {
                showMsg(err.message || "An unexpected error occurred while running this report.", "error");
                resultBox.innerHTML = "Error loading data.";
            }
        } finally {
            btn.innerText = "Execute Query";
            btn.disabled  = false;
        }
    }

    // ─────────────────────────────────────────────
    //  EXPORT REPORT TO CSV
    // ─────────────────────────────────────────────
    function exportReportToCSV() {
        const resultBox = document.getElementById('result-box');
        const reportSelect = document.getElementById('report-select');
        const startM = document.getElementById('start-month').value;
        const endM = document.getElementById('end-month').value;
        const exportBtn = document.getElementById('export-csv-btn');
        
        // Check if there's data to export
        const table = resultBox.querySelector('table');
        if (!table) {
            showMsg("No data to export. Please run a report first.", "error");
            return;
        }
        
        // Get the original column names stored during report generation
        let originalHeaders = [];
        try {
            originalHeaders = JSON.parse(resultBox.dataset.headers || '[]');
        } catch (e) {
            // Fallback: try to extract from thead
            const thead = table.querySelector('thead');
            if (thead) {
                const headerCells = thead.querySelectorAll('th');
                headerCells.forEach(th => {
                    // Convert display header back to original format (lowercase, underscores)
                    const displayHeader = th.innerText.trim();
                    originalHeaders.push(displayHeader.toLowerCase().replace(/ /g, '_'));
                });
            }
        }
        
        // If no original headers found, use display headers
        if (originalHeaders.length === 0) {
            const thead = table.querySelector('thead');
            if (thead) {
                const headerCells = thead.querySelectorAll('th');
                headerCells.forEach(th => {
                    originalHeaders.push(th.innerText.trim());
                });
            }
        }
        
        // Get report name for filename
        const reportName = reportSelect.options[reportSelect.selectedIndex]?.text || 'report';
        const filename = `${reportName.replace(/\s+/g, '_')}_${startM}_to_${endM}.csv`;
        
        // Show processing state
        const originalText = exportBtn.innerText;
        exportBtn.disabled = true;
        exportBtn.innerText = "⏳ Generating...";
        
        // Use setTimeout to allow UI to update before heavy processing
        setTimeout(() => {
            try {
                // Extract data from table
                const rows = [];
                
                // Get data from tbody
                const tbody = table.querySelector('tbody');
                if (tbody) {
                    const dataRows = tbody.querySelectorAll('tr');
                    dataRows.forEach(tr => {
                        const rowData = [];
                        const cells = tr.querySelectorAll('td');
                        cells.forEach(td => rowData.push(td.innerText.trim()));
                        rows.push(rowData);
                    });
                }
                
                // Build CSV content
                let csvContent = '';
                
                // Add BOM for UTF-8 (helps Excel)
                csvContent += '\uFEFF';
                
                // Add headers - use original column names (lowercase, underscores)
                if (originalHeaders.length > 0) {
                    csvContent += originalHeaders.map(h => `"${h.replace(/"/g, '""')}"`).join(',') + '\n';
                }
                
                // Add data rows
                rows.forEach(row => {
                    csvContent += row.map(cell => `"${cell.replace(/"/g, '""')}"`).join(',') + '\n';
                });
                
                // Create download
                const blob = new Blob([csvContent], { type: 'text/csv;charset=utf-8;' });
                const link = document.createElement('a');
                const url = URL.createObjectURL(blob);
                link.href = url;
                link.download = filename;
                document.body.appendChild(link);
                link.click();
                document.body.removeChild(link);
                URL.revokeObjectURL(url);
                
                showMsg(`✅ CSV exported: ${filename} (${rows.length.toLocaleString()} rows)`, "success");
            } catch (error) {
                console.error("Export failed:", error);
                showMsg(`Export failed: ${error.message}`, "error");
            } finally {
                exportBtn.disabled = false;
                exportBtn.innerText = originalText;
            }
        }, 100);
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

