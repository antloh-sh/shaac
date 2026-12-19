// ─────────────────────────────────────────────
//  ACTIVITY ETL – TRANSFORM & SYNC
// ─────────────────────────────────────────────
function updateEtlLabel(input, displayId) {
    const display = document.getElementById(displayId);
    if (input.files.length > 0) {
        display.innerText = input.files[0].name;
        display.classList.add('has-file');
    }
}

// FIX #1: explicit file extension validation
function validateFileExt(file, expectedExts) {
    const ext = file.name.split('.').pop().toLowerCase();
    if (!expectedExts.includes(ext)) {
        throw new Error(`"${file.name}" is not a valid file. Expected: .${expectedExts.join(' or .')}`);
    }
}

// FIX #2: date parsing — returns null on failure instead of original string
function formatToISODate(str) {
    if (!str) return null;
    // Handle DD-Mon-YYYY format
    const match = str.match(/^(\d{1,2})-(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)-(\d{4})/i);
    if (match) {
        const months = { jan:"01", feb:"02", mar:"03", apr:"04", may:"05", jun:"06", jul:"07", aug:"08", sep:"09", oct:"10", nov:"11", dec:"12" };
        return `${match[3]}-${months[match[2].toLowerCase()]}-${match[1].padStart(2,"0")}`;
    }
    // Handle Excel serial numbers (numeric strings)
    if (/^\d+$/.test(String(str).trim())) {
        const excelEpoch = new Date(1899, 11, 30);
        const d = new Date(excelEpoch.getTime() + Number(str) * 86400000);
        if (!isNaN(d)) return d.toISOString().split('T')[0];
    }
    // Handle YYYY-MM-DD or other JS-parseable formats
    const d = new Date(str);
    if (!isNaN(d)) return d.toISOString().split('T')[0];
    return null; // unparseable
}

// FIX #4: sanitise age to integer or null
function sanitiseAge(val) {
    if (val === null || val === undefined || String(val).trim() === '') return '';
    const n = parseInt(String(val).trim(), 10);
    return isNaN(n) ? '' : n;
}

async function parseExcel(file) {
    const data = await file.arrayBuffer();
    const wb = XLSX.read(data);
    return XLSX.utils.sheet_to_json(wb.Sheets[wb.SheetNames[0]], { range: 0 });
}

async function parseCPR(file) {
    const data = await file.arrayBuffer();
    const wb = XLSX.read(data);
    const sheet = wb.Sheets[wb.SheetNames[0]];
    const rows = XLSX.utils.sheet_to_json(sheet, { header: 1 });
    const headerIndex = rows.findIndex(row => Array.isArray(row) && row.includes("UIN / NRIC"));
    if (headerIndex === -1) throw new Error('CPR file: could not find "UIN / NRIC" column. Is this the correct file?');
    return XLSX.utils.sheet_to_json(sheet, { range: headerIndex });
}

function parseCSVFile(file) {
    return new Promise((resolve, reject) => {
        Papa.parse(file, {
            header: true, skipEmptyLines: true,
            complete(results) {
                // FIX #7: surface PapaParse row-level errors for attendance CSV
                if (results.errors && results.errors.length > 0) {
                    console.warn("Attendance CSV parse warnings:", results.errors);
                }
                resolve({ data: results.data, errors: results.errors || [] });
            },
            error: reject
        });
    });
}

function showEtlStatus(text, isError = false) {
    const el = document.getElementById('etl-status');
    el.innerText = text;
    el.style.background = isError ? '#fee2e2' : '#dcfce7';
    el.style.color      = isError ? '#ef4444' : '#16a34a';
    el.style.fontWeight = 'bold';
    el.classList.remove('hidden');
}

// FIX #6: batch upsert to avoid hitting Supabase 10MB body limit
const ETL_BATCH_SIZE = 500;
async function upsertInBatches(rows) {
    let totalUpserted = 0;
    for (let i = 0; i < rows.length; i += ETL_BATCH_SIZE) {
        const batch = rows.slice(i, i + ETL_BATCH_SIZE);
        const batchNum = Math.floor(i / ETL_BATCH_SIZE) + 1;
        const totalBatches = Math.ceil(rows.length / ETL_BATCH_SIZE);
        document.getElementById('etlSyncBtn').innerText = `Uploading batch ${batchNum}/${totalBatches}...`;
        const { error } = await supabaseClient.rpc('import_and_merge_activity', { import_data: batch });
        if (error) throw new Error(`Batch ${batchNum} failed: ${error.message}`);
        totalUpserted += batch.length;
    }
    return totalUpserted;
}

async function runActivityETL() {
    const masterFile     = document.getElementById('etlMaster').files[0];
    const cprFile        = document.getElementById('etlCpr').files[0];
    const attendanceFile = document.getElementById('etlAttendance').files[0];

    if (!masterFile || !cprFile || !attendanceFile) {
        showEtlStatus("Please select all 3 files.", true);
        return;
    }

    // FIX #1: validate file extensions before doing any work
    try {
        validateFileExt(masterFile,     ['xlsx']);
        validateFileExt(cprFile,        ['xlsx']);
        validateFileExt(attendanceFile, ['csv']);
    } catch (e) {
        showEtlStatus(e.message, true);
        return;
    }

    const btn = document.getElementById('etlSyncBtn');
    btn.disabled  = true;
    btn.innerText = "Parsing files...";
    document.getElementById('etl-status').classList.add('hidden');

    try {
        // 1. Parse all three sources
        const masterData            = await parseExcel(masterFile);
        const cprData               = await parseCPR(cprFile);
        const { data: attendanceData, errors: csvErrors } = await parseCSVFile(attendanceFile);

        // 2. FIX #5: validate required columns exist in Activity Master
        const masterCols = masterData.length > 0 ? Object.keys(masterData[0]) : [];
        const hasActivityCol = masterCols.includes('Activity') || masterCols.includes('ActivityDisplay');
        const hasGUI = masterCols.includes('GUI');
        const hasAAP = masterCols.includes('AAP');
        if (!hasActivityCol || !hasGUI || !hasAAP) {
            throw new Error(
                `Activity Master is missing required columns. Found: [${masterCols.join(', ')}]. ` +
                `Expected: Activity (or ActivityDisplay), GUI, AAP. Is this the correct file?`
            );
        }

        // FIX #5: validate required columns exist in Attendance CSV
        const attendanceCols = attendanceData.length > 0 ? Object.keys(attendanceData[0]) : [];
        const requiredAttendanceCols = ['ActivityDisplay','ActivityDateDisplay','Attendance','RegistrationDocumentNumber'];
        const missingCols = requiredAttendanceCols.filter(c => !attendanceCols.includes(c));
        if (missingCols.length > 0) {
            throw new Error(`Attendance CSV is missing columns: ${missingCols.join(', ')}. Is this the correct file?`);
        }

        // 3. Build Activity Master lookup
        const masterMap = new Map();
        masterData.forEach(r => {
            const act = (r.Activity || r.ActivityDisplay || "").trim();
            if (act) {
                masterMap.set(act, {
                    gui: String(r.GUI || '').trim().toLowerCase().startsWith('yes'),
                    aap: String(r.AAP || '').trim().toLowerCase().startsWith('yes')
                });
            }
        });

        // 4. Build CPR lookup
        const cprMap = new Map();
        cprData.forEach(r => {
            const nric = String(r["UIN / NRIC"] || "").trim().toUpperCase();
            if (nric) cprMap.set(nric, r["CFS (1-9)"] || "");
        });

        // 5. Transform and validate each row
        let skippedNoAttendance = 0, skippedNoAAP = 0, skippedBadDate = 0, skippedNoNRIC = 0;
        const rows = [];

        for (const row of attendanceData) {
            if (String(row.Attendance) !== "1") { skippedNoAttendance++; continue; }

            const act = (row.ActivityDisplay || "").split('\n')[0].trim();
            const master = masterMap.get(act);
            if (!master || !master.aap) { skippedNoAAP++; continue; }

            // FIX #3: skip rows with missing NRIC
            const nric = (row.RegistrationDocumentNumber || "").trim().toUpperCase();
            if (!nric) { skippedNoNRIC++; continue; }

            // FIX #2: skip rows with unparseable dates
            const isoDate = formatToISODate(row.ActivityDateDisplay);
            if (!isoDate) { skippedBadDate++; continue; }

            rows.push({
                activitydatedisplay:        isoDate,
                activitydisplay:            act,
                fullname:                   row.FullName   || "",
                age:                        sanitiseAge(row.Age), // FIX #4
                postalcode1:                row.PostalCode || "",
                gender:                     row.Gender     || "",
                registrationdocumentnumber: nric,
                gui:                        master.gui,
                cfs:                        cprMap.get(nric) || ""
            });
        }

        if (rows.length === 0) {
            let reason = "No valid rows found after filtering.";
            if (skippedNoAAP > 0)   reason += ` ${skippedNoAAP} rows skipped (AAP filter).`;
            if (skippedBadDate > 0) reason += ` ${skippedBadDate} rows skipped (bad date).`;
            if (skippedNoNRIC > 0)  reason += ` ${skippedNoNRIC} rows skipped (missing NRIC).`;
            showEtlStatus(reason, true);
            return;
        }

        // 6. FIX #6: batch upsert
        btn.innerText = "Uploading...";
        const totalUpserted = await upsertInBatches(rows);

        // Build summary including skipped row counts
        let summary = `✓ ${totalUpserted} rows upserted successfully.`;
        const skipped = [];
        if (skippedNoAttendance > 0) skipped.push(`${skippedNoAttendance} absent`);
        if (skippedNoAAP > 0)        skipped.push(`${skippedNoAAP} non-AAP`);
        if (skippedNoNRIC > 0)       skipped.push(`${skippedNoNRIC} missing NRIC`);
        if (skippedBadDate > 0)      skipped.push(`${skippedBadDate} bad date`);
        if (csvErrors.length > 0)    skipped.push(`${csvErrors.length} CSV parse warnings`);
        if (skipped.length > 0)      summary += ` Skipped: ${skipped.join(', ')}.`;
        showEtlStatus(summary);
        loadSyncMetadata();

    } catch (err) {
        console.error(err);
        showEtlStatus(err.message, true);
    } finally {
        btn.disabled  = false;
        btn.innerText = "Transform & Sync";
    }
}
