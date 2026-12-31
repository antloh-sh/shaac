const assert = require('assert');
const fs = require('fs');
const vm = require('vm');
const path = require('path');

const repoRoot = path.resolve(__dirname, '..');

function parseCsv(file) {
    const lines = String(file).replace(/^\uFEFF/, '').split(/\r?\n/).filter(line => line.trim() !== '');
    if (lines.length === 0) return { fields: [], data: [] };
    const fields = lines.shift().split(',').map(v => v.trim());
    const data = lines.map(line => {
        const values = line.split(',').map(v => v.trim());
        const row = {};
        fields.forEach((field, i) => { row[field] = values[i] ?? ''; });
        return row;
    });
    return { fields, data };
}

function makeContext() {
    const calls = [];
    const messages = [];
    const Papa = {
        parse(file, options) {
            const parsed = parseCsv(file);
            options.complete({
                data: parsed.data,
                errors: [],
                meta: { fields: parsed.fields }
            });
        }
    };
    const context = {
        Papa,
        console,
        showMsg(text, type) { messages.push({ text, type }); },
        supabaseClient: {
            rpc: async (name, params) => {
                calls.push({ name, params });
                return { error: null };
            }
        },
        document: {
            getElementById(id) {
                if (id === 'csvMembership') return { files: [null] };
                if (id === 'csvFamily') return { files: [null] };
                if (id === 'importBtn') return { disabled: false };
                return null;
            }
        },
        confirm: () => true,
        loadSyncMetadata: () => {},
        setTimeout,
        clearTimeout
    };
    vm.createContext(context);
    vm.runInContext(fs.readFileSync(path.join(repoRoot, 'js/residents-import.js'), 'utf8'), context, { filename: 'js/residents-import.js' });
    vm.runInContext(fs.readFileSync(path.join(repoRoot, 'js/members-sync.js'), 'utf8'), context, { filename: 'js/members-sync.js' });
    return { context, calls, messages };
}

async function testTransformation() {
    const { context } = makeContext();
    const csv = [
        'RegistrationDocumentNumber,FullNameNative,ToAddressAs,DateOfBirth,Gender,Phone,ResidesWithinServiceBoundaryStr,FullAddress,CurrentMembershipStatus',
        'RD001,NAME ONE,NAME ONE,01-Oct-1942,Female,91234567,Yes,1 TEST ROAD,Joined',
        'RD002,NAME TWO,NAME TWO,24-Dec-1949,Male,92234567,Yes,2 TEST ROAD,Joined',
        'RD003,NAME THREE,NAME THREE,01-Jan-1957,Female,93234567,Yes,3 TEST ROAD,Pending',
        'RD004,NAME FOUR,NAME FOUR,10-Jan-1959,Male,94234567,No,4 TEST ROAD,Joined',
        'RD005,NAME FIVE,NAME FIVE,05-Jun-1959,Female,95234567,Yes,5 TEST ROAD,Joined',
        'RD006,NAME SIX,NAME SIX,1942-10-01,Male,96234567,Yes,6 TEST ROAD,Joined',
        'RD007,BLANK,BLANK,,Female,97234567,Yes,7 TEST ROAD,Joined',
        'RD008,BAD FEB,BAD FEB,31-Feb-1950,Male,98234567,Yes,8 TEST ROAD,Joined',
        'RD009,BAD LEAP,BAD LEAP,29-Feb-2023,Female,99234567,Yes,9 TEST ROAD,Joined'
    ].join('\n');

    const result = await vm.runInContext(
        `parseAndTransform(${JSON.stringify(csv)}, etlConfig.membership)`,
        context
    );

    const expected = [
        '1942-10-01',
        '1949-12-24',
        '1957-01-01',
        '1959-01-10',
        '1959-06-05',
        '1942-10-01'
    ];

    assert.deepStrictEqual(Array.from(result.rows, r => r.dateofbirth), expected);
    assert.strictEqual(result.skipped.badDOB, 3);
    assert.strictEqual(result.rows[0].registrationdocumentnumber, 'RD001');
    assert.strictEqual(result.rows[0].fullnamenative, 'NAME ONE');
    assert.strictEqual(result.rows[0].gender, 'Female');
    assert.strictEqual(result.rows[0].phone, '91234567');
    assert.strictEqual(result.rows[0].resideswithinserviceboundarystr, 'true');
    assert.strictEqual(result.rows[0].fulladdress, '1 TEST ROAD');
    assert.strictEqual(result.rows[0].currentmembershipstatus, 'Joined');

    for (let i = 0; i < expected.length; i++) {
        assert.strictEqual(result.rows[i].dateofbirth, expected[i]);
    }
    console.log(`PASS  membership parse/transform: ${result.rows.length} valid rows, ${result.skipped.badDOB} bad DOB rows`);
}

async function testRpcPayload() {
    const { context, calls } = makeContext();
    const csv = [
        'RegistrationDocumentNumber,FullNameNative,ToAddressAs,DateOfBirth,Gender,Phone,ResidesWithinServiceBoundaryStr,FullAddress,CurrentMembershipStatus',
        'RD001,NAME ONE,NAME ONE,24-Dec-1949,Male,91234567,Yes,1 TEST ROAD,Joined'
    ].join('\n');

    context.document = {
        getElementById(id) {
            if (id === 'csvMembership') return { files: [csv] };
            if (id === 'csvFamily') return { files: [null] };
            if (id === 'importBtn') return { disabled: false };
            return null;
        }
    };

    await vm.runInContext('runRPCImportBoth()', context);
    const rpcCall = calls.find(call => call.name === 'import_and_merge_members');
    assert(rpcCall, 'import_and_merge_members RPC was not called');
    assert.strictEqual(rpcCall.params.import_data.length, 1);
    assert.strictEqual(rpcCall.params.import_data[0].dateofbirth, '1949-12-24');
    assert.strictEqual(rpcCall.params.import_data[0].registrationdocumentnumber, 'RD001');
    assert.strictEqual(rpcCall.params.import_data[0].phone, '91234567');
    console.log(`PASS  membership RPC payload: dateofbirth=${rpcCall.params.import_data[0].dateofbirth}`);
}

(async () => {
    await testTransformation();
    await testRpcPayload();
})().catch(error => {
    console.error(error.stack || error);
    process.exit(1);
});
