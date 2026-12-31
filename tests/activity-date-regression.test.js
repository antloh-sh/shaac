'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const test = require('node:test');
const vm = require('node:vm');

const SOURCE_FILE = path.join(__dirname, '..', 'js', 'activities-etl.js');
const ORIGINAL_PARSER_FIXTURE = path.join(__dirname, 'fixtures', 'original-format-to-iso-date.js');
const originalParserSource = fs.readFileSync(ORIGINAL_PARSER_FIXTURE, 'utf8');

function extractParser(source) {
    const match = source.match(/^function formatToISODate\(str\) \{[\s\S]*?^\}/m);
    assert.ok(match, 'formatToISODate() must exist in the application source');
    return vm.runInNewContext(`(${match[0]})`);
}

const source = fs.readFileSync(SOURCE_FILE);
const correctedParser = extractParser(source.toString('utf8'));
const serialCases = [
    ['18263', '1949-12-31'],
    ['18264', '1950-01-01'],
    ['18322', '1950-02-28'],
    ['18323', '1950-03-01'],
    ['17592', '1948-02-29']
];
const acceptedCases = [
    ['DD ordinary', '01-Jan-1950', '1950-01-01'],
    ['DD leap', '29-Feb-1948', '1948-02-29'],
    ['DD year-end', '31-Dec-2026', '2026-12-31'],
    ['DD lowercase', '01-jan-1950', '1950-01-01'],
    ['ISO ordinary', '1950-01-01', '1950-01-01'],
    ['ISO leap', '1948-02-29', '1948-02-29'],
    ['numeric serial number', 18264, '1950-01-01'],
    ['lower Excel serial', 1, '1900-01-01'],
    ['upper Excel serial', 2958465, '9999-12-31']
];
const rejectedCases = [
    ['DD impossible day', '31-Feb-1950'],
    ['DD invalid leap', '29-Feb-1950'],
    ['DD trailing characters', '24-Dec-1949junk'],
    ['DD invalid month', '24-Foo-1949'],
    ['DD whitespace', ' 24-Dec-1949'],
    ['DD trailing whitespace', '24-Dec-1949 '],
    ['ISO impossible day', '1950-02-29'],
    ['ISO invalid month', '1950-13-01'],
    ['ISO trailing characters', '1949-12-24junk'],
    ['ambiguous slash', '01/02/1950'],
    ['US-style slash', '12/24/1949'],
    ['day-first slash', '24/12/1949'],
    ['timestamp timezone', '1949-12-24T00:00:00+08:00'],
    ['timestamp no timezone', '1949-12-24T00:00:00'],
    ['null', null],
    ['undefined', undefined],
    ['empty', ''],
    ['whitespace-only', '   '],
    ['non-numeric text', 'not-a-date'],
    ['negative numeric serial', '-18264'],
    ['fractional numeric serial', '18264.5'],
    ['negative number serial', -1],
    ['fractional number serial', 18264.5],
    ['zero serial', '0'],
    ['fictitious leap serial', '60'],
    ['excess serial', '2958466'],
    ['infinite serial', Infinity],
    ['NaN serial', NaN]
];

if (process.argv.includes('--original-worker')) {
    const originalParser = extractParser(originalParserSource);
    const input = '18264';
    const expected = process.env.TZ === 'Asia/Singapore' ? '1949-12-31' : '1950-01-01';
    const actual = originalParser(input);
    if (actual !== expected) {
        process.stderr.write(
            `Original parser negative control failed in ${process.env.TZ}: ` +
            `input "${input}", expected ${expected}, got ${actual}\n`
        );
        process.exit(1);
    }
    process.stdout.write(
        `PASS original parser negative control: TZ=${process.env.TZ} ` +
        `input="${input}" actual=${actual} expected=${expected}\n`
    );
    process.exit(0);
}

if (process.argv.includes('--worker')) {
    const failures = [];
    for (const [input, expected] of serialCases) {
        const actual = correctedParser(input);
        if (actual !== expected) failures.push(`serial ${input}: expected ${expected}, got ${actual}`);
    }
    for (const [label, input, expected] of acceptedCases) {
        const actual = correctedParser(input);
        if (actual !== expected) failures.push(`${label}: expected ${expected}, got ${actual}`);
    }
    for (const [label, input] of rejectedCases) {
        const actual = correctedParser(input);
        if (actual !== null) failures.push(`${label}: expected null, got ${actual}`);
    }
    if (failures.length) {
        process.stderr.write(failures.join('\n') + '\n');
        process.exit(1);
    }
    process.stdout.write(`PASS ${process.env.TZ}: ${serialCases.length} serial, ${acceptedCases.length} accepted, ${rejectedCases.length} rejected\n`);
    process.exit(0);
}

test('source and payload compatibility', () => {
    const text = source.toString('utf8');
    assert.match(text, /const isoDate = formatToISODate\(row\.ActivityDateDisplay\)/);
    assert.match(text, /activitydatedisplay:\s+isoDate/);
    assert.match(text, /if \(!isoDate\) \{ skippedBadDate\+\+; continue; \}/);
    assert.match(text, /supabaseClient\.rpc\('import_and_merge_activity', \{ import_data: batch \}\)/);

    const payload = { activitydatedisplay: correctedParser(18264) };
    assert.deepEqual(payload, { activitydatedisplay: '1950-01-01' });
});

for (const timezone of ['Asia/Singapore', 'UTC', 'America/New_York']) {
    test(`actual parser in separate ${timezone} process`, () => {
        const result = spawnSync(process.execPath, [__filename, '--worker'], {
            cwd: path.join(__dirname, '..'),
            encoding: 'utf8',
            env: { ...process.env, TZ: timezone }
        });
        assert.equal(result.status, 0, `worker failed:\n${result.stderr || result.stdout}`);
        assert.match(result.stdout, new RegExp(`PASS ${timezone}:`));
        process.stdout.write(result.stdout);
    });

    test(`original parser negative control in separate ${timezone} process`, () => {
        const result = spawnSync(process.execPath, [__filename, '--original-worker'], {
            cwd: path.join(__dirname, '..'),
            encoding: 'utf8',
            env: { ...process.env, TZ: timezone }
        });
        assert.equal(result.status, 0, `negative control failed:\n${result.stderr || result.stdout}`);
        const expected = timezone === 'Asia/Singapore' ? '1949-12-31' : '1950-01-01';
        assert.match(
            result.stdout,
            new RegExp(`PASS original parser negative control: TZ=${timezone} input="18264" actual=${expected} expected=${expected}`)
        );
        process.stdout.write(result.stdout);
    });
}

