    // ───────── Residents import (Members tab, admin) ─────────
    function parseDobToISO(v) {
        const s = String(v || '').trim();
        let y, m, d, match;
        if ((match = s.match(/^(\d{1,2})-([A-Za-z]{3})-(\d{4})$/))) {
            const idx = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'].indexOf(match[2].toLowerCase());
            if (idx < 0) return '';
            d = +match[1]; m = idx + 1; y = +match[3];
        } else if ((match = s.match(/^(\d{4})-(\d{2})-(\d{2})$/))) {
            y = +match[1]; m = +match[2]; d = +match[3];
        } else { return ''; }
        const dt = new Date(Date.UTC(y, m - 1, d));
        if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== m - 1 || dt.getUTCDate() !== d) return '';
        return `${y}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
    }

    // Only the NRIC and a name are compulsory per row. Everything else is optional; an unreadable date of birth is sent blank.
    function parseResidentsCSV(file) {
        return new Promise((resolve, reject) => {
            Papa.parse(file, {
                header: true, skipEmptyLines: true,
                transformHeader: h => String(h).replace(/^\uFEFF/, '').trim(),
                complete(results) {
                    const found = (results.meta && results.meta.fields) ? results.meta.fields : [];
                    const missing = ['NRIC', 'MembershipStatus'].filter(c => !found.includes(c));   // the status decides who comes from the CSV
                    // The English name is in FullName. NativeName (native-script name) is usually blank, so it is only a fallback.
                    if (!found.includes('FullName') && !found.includes('NativeName')) missing.push('FullName');
                    if (missing.length) {
                        reject(new Error(`This CSV is missing required columns: ${missing.join(', ')}. Found: [${found.join(', ') || 'none'}]. Is this the correct file?`));
                        return;
                    }
                    // One entry per NRIC; the last row wins (the database applies the same rule).
                    const people = new Map();
                    let validRows = 0, skippedNoId = 0;
                    results.data.forEach(r => {
                        const g = k => (r[k] !== undefined && r[k] !== null) ? String(r[k]).trim() : '';
                        const nric = g('NRIC').toUpperCase();
                        const name = g('FullName') || g('NativeName');
                        if (!nric || !name) { skippedNoId++; return; }
                        validRows++;
                        people.set(nric, {
                            membershipstatus: g('MembershipStatus'), nric, fullnamenative: name, dateofbirth: parseDobToISO(g('DOB')),
                            gender: g('Gender'), homephone: g('HomePhone'), mobilephone: g('MobilePhone'),
                            postalcode: g('PersonAddressPostalCode'), blockno: g('PersonAddressBlockNo'),
                            storeyunit: g('PersonAddressStoreyUnit'), streetname: g('PersonAddressStreetName'),
                            resideswithinserviceboundary: g('ResidesWithinServiceBoundary')      // Yes / No / blank
                        });
                    });
                    const rows = [...people.values()];
                    const st = r => r.membershipstatus.toLowerCase();
                    const kept = rows.filter(r => ['pending', 'withdrawn', 'terminated'].includes(st(r)));
                    const joined = rows.filter(r => st(r) === 'joined').length;
                    resolve({
                        rows, totalRows: results.data.length, merged: validRows - rows.length, skippedNoId,
                        kept: kept.length, joined, other: rows.length - kept.length - joined,
                        noDob: kept.filter(r => !r.dateofbirth).length,
                        outside: kept.filter(r => /^(no|n|false)$/i.test(r.resideswithinserviceboundary)).length
                    });
                },
                error: reject
            });
        });
    }

    function showImportResult(text, type) {
        const el = document.getElementById('residents-import-result');
        el.textContent = text;
        el.className = `message ${type}`;
        el.style.whiteSpace = 'pre-line';
        el.style.textAlign = 'left';
    }

    async function runResidentsImport() {
        const file = document.getElementById('csvResidents').files[0];
        if (!file) return showMsg('Please select the residents CSV first.', 'error');
        const btn = document.getElementById('residentsImportBtn');
        btn.disabled = true;
        try {
            const p = await parseResidentsCSV(file);
            if (p.rows.length === 0) throw new Error('No usable rows found (each row needs an NRIC and a name). Nothing was changed.');
            let current = null;
            try {
                const { count } = await supabaseClient.from('residents').select('*', { count: 'exact', head: true });
                if (typeof count === 'number') current = count;
            } catch (e) { /* the count is only for the confirmation text */ }
            const msg = '⚠️ Importing the Residents CSV will wipe the existing residents table and replace it with the contents of the new file. ' +
                        'Registration records for past events are unaffected. Continue?' +
                        `\n\nCurrent residents: ${current === null ? 'unknown' : current}` +
                        `\nRows in file: ${p.totalRows}` +
                        (p.merged ? `\nRepeated rows merged (same NRIC): ${p.merged}` : '') +
                        (p.skippedNoId ? `\nSkipped (missing NRIC or name): ${p.skippedNoId}` : '') +
                        `\n\nFrom the CSV: ${p.kept} people (Pending / Withdrawn / Terminated)` +
                        (p.outside ? `\n   of whom marked outside the service boundary: ${p.outside}` : '') +
                        (p.noDob ? `\n   without a date of birth: ${p.noDob}` : '') +
                        `\nJoined people in the CSV: ${p.joined} - not used; Joined members come from the member records instead` +
                        (p.other ? `\nOther status (skipped): ${p.other}` : '');
            if (!window.confirm(msg)) { showMsg('Import cancelled. Nothing was changed.', 'success'); return; }
            const { data, error } = await supabaseClient.rpc('import_residents', { import_data: p.rows });
            if (error) throw error;
            showMsg('Residents list replaced.', 'success');
            showImportResult(typeof data === 'string' ? data : 'Residents list replaced.', 'success');
            document.getElementById('csvResidents').value = '';
            updateDropLabel('csvResidents', 'residentsFileDisplay');
        } catch (err) {
            console.error('Residents import failed:', err);
            showMsg(err.message || 'Import failed. Nothing was changed.', 'error');
            showImportResult(err.message || 'Import failed. Nothing was changed.', 'error');
        } finally { btn.disabled = false; }
    }
