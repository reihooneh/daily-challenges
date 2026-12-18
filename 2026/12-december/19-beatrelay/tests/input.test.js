import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { Rng } from '../src/rng.js';
import { parseCsv, parseAlertLog, parseScenario, safeJsonParse, readInputFile, checkOutputPath, InputError, aedOpen } from '../src/validate.js';
import { parseArgs, main } from '../src/cli.js';
import { escapeHtml, htmlReport } from '../src/report.js';
import { makeTown, buildTown, simulateAlerts, alertsToCsv } from '../src/synth.js';

const tiny = () => ({
  zones: { A: { volunteers: 5, arrestsPerMonth: 1 } },
  nodes: [[0, 0, 'A'], [100, 0, 'A'], [100, 100, 'A']],
  edges: [[0, 1], [1, 2]],
  aeds: [{ node: 1, hours: [8, 18] }],
});
const HEADER = 'alert_id,zone,hour,ambulance_s,straight_m,route_m,accepted,arrival_s,censored\n';

test('CSV parser handles quotes, CRLF and a BOM', () => {
  assert.deepEqual(parseCsv('\ufeffa,b\r\n"x,y","he said ""hi"""\r\n'), [['a', 'b'], ['x,y', 'he said "hi"']]);
  assert.throws(() => parseCsv('a,"b'), InputError);
  assert.throws(() => parseCsv('a,b"c"'), InputError);
  assert.throws(() => parseCsv('x'.repeat(100)), InputError);
});

test('fuzz: random bytes never crash the log parser with anything but InputError', () => {
  const sc = parseScenario(tiny());
  const r = new Rng(77);
  const alphabet = 'A0,1.-"\n\r e=+@\u0000\ufeffabcdzone_';
  for (let k = 0; k < 3000; k++) {
    const len = r.int(200);
    let s = k % 3 === 0 ? HEADER : '';
    for (let i = 0; i < len; i++) s += alphabet[r.int(alphabet.length)];
    try { parseAlertLog(s, sc); } catch (e) { assert.ok(e instanceof InputError, `${e.name}: ${e.message}`); }
  }
});

test('alert log rows are checked for consistency', () => {
  const sc = parseScenario(tiny());
  const ok = HEADER + 'a1,A,3,600,100,120,1,300,0\na1,A,3,600,200,250,1,,1\na2,A,9,500,,,,,\n';
  const al = parseAlertLog(ok, sc);
  assert.equal(al.length, 2);
  assert.equal(al[0].vols[1].censored, true);
  const bad = [
    'a1,A,24,600,100,120,1,300,0',     // hour out of range
    'a1,B,3,600,100,120,1,300,0',      // unknown zone
    'a1,A,3,600,100,90,1,300,0',       // route shorter than straight line
    'a1,A,3,600,100,120,1,700,0',      // arrival after ambulance must be censored
    'a1,A,3,600,100,120,0,300,',       // decliner cannot arrive
    'a1,A,3,600,100,120,1,,0',         // accepted with no outcome
    '=cmd(),A,3,600,100,120,1,300,0',  // spreadsheet formula in id
    'a1,A,3,NaN,100,120,1,300,0',
    'a1,A,3,1e999,100,120,1,300,0',
    'a1,A,3,600,100,120,1,300',        // short row
  ];
  for (const row of bad) assert.throws(() => parseAlertLog(HEADER + row + '\n', sc), InputError, row);
  assert.throws(() => parseAlertLog(HEADER + 'a1,A,3,600,100,120,1,300,0\na1,A,4,600,100,120,1,300,0\n', sc), InputError);
  assert.throws(() => parseAlertLog('alert_id,zone\n', sc), InputError);
});

test('scenario validation rejects hostile and broken input', () => {
  assert.throws(() => safeJsonParse('{"__proto__": {"x": 1}}'), InputError);
  assert.throws(() => safeJsonParse('{"a": {"constructor": 1}}'), InputError);
  assert.throws(() => safeJsonParse('{nope'), InputError);
  const cases = [
    (t) => { t.zones = { '<script>': { volunteers: 1, arrestsPerMonth: 1 } }; t.nodes.forEach((n) => { n[2] = '<script>'; }); },
    (t) => { t.nodes[0][0] = 1e12; },
    (t) => { t.nodes[0][0] = 'x'; },
    (t) => { t.edges.push([0, 0]); },
    (t) => { t.edges.push([0, 9]); },
    (t) => { t.edges.push([0, 2, 1]); },              // shorter than straight line
    (t) => { t.aeds[0].hours = [25, 3]; },
    (t) => { t.zones.A.volunteers = -1; },
    (t) => { t.zones.B = { volunteers: 1, arrestsPerMonth: 1 }; }, // zone with no nodes
    (t) => { t.nodes = 'lots'; },
    (t) => { t.settings = { bystanderCprProb: 2 }; },
  ];
  for (const mutate of cases) {
    const t = tiny(); mutate(t);
    assert.throws(() => parseScenario(t), InputError, mutate.toString());
  }
  assert.throws(() => parseScenario(null), InputError);
  assert.throws(() => parseScenario([]), InputError);
});

test('AED opening hours, including overnight', () => {
  assert.equal(aedOpen({ open: 0, close: 24 }, 3), true);
  assert.equal(aedOpen({ open: 8, close: 18 }, 7), false);
  assert.equal(aedOpen({ open: 8, close: 18 }, 8), true);
  assert.equal(aedOpen({ open: 22, close: 6 }, 2), true);
  assert.equal(aedOpen({ open: 22, close: 6 }, 12), false);
});

test('file reads refuse directories, devices, oversize files and bad paths', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'beatrelay-'));
  assert.throws(() => readInputFile(dir), InputError);
  assert.throws(() => readInputFile('/dev/zero'), InputError);
  assert.throws(() => readInputFile('bad\0path'), InputError);
  assert.throws(() => readInputFile(path.join(dir, 'missing.json')), InputError);
  const big = path.join(dir, 'big.csv');
  fs.writeFileSync(big, 'x'.repeat(2048));
  assert.throws(() => readInputFile(big, 1024), InputError);
  assert.equal(readInputFile(big, 4096).length, 2048);
  assert.throws(() => checkOutputPath(dir), InputError);
  assert.throws(() => checkOutputPath(path.join(dir, 'no', 'such', 'x.html')), InputError);
  fs.rmSync(dir, { recursive: true });
});

test('command-line options are bounded', () => {
  assert.throws(() => parseArgs(['--sims', '1e9']), InputError);
  assert.throws(() => parseArgs(['--sims', '10']), InputError);
  assert.throws(() => parseArgs(['--budget', 'abc']), InputError);
  assert.throws(() => parseArgs(['--evil', '1']), InputError);
  assert.throws(() => parseArgs(['--seed']), InputError);
  assert.deepEqual(parseArgs(['a', '--detour', 'always']).opt, { detour: 1e9 });
  assert.throws(() => main(['frobnicate', 'a', 'b']), InputError);
  assert.equal(main(['--help']).code, 0);
});

test('end to end: simulate, check, and a strict-CSP report with no external requests', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'beatrelay-'));
  const raw = makeTown(7);
  raw.name = 'Town <img src=x onerror=alert(1)>';
  fs.writeFileSync(path.join(dir, 'town.json'), JSON.stringify(raw));
  const { scenario, net } = buildTown(7);
  fs.writeFileSync(path.join(dir, 'alerts.csv'), alertsToCsv(simulateAlerts(scenario, net, 8, 3), scenario));
  const chk = main(['check', path.join(dir, 'town.json'), path.join(dir, 'alerts.csv')]);
  assert.match(chk.out, /alerts/);
  const out = path.join(dir, 'r.html');
  main(['report', path.join(dir, 'town.json'), path.join(dir, 'alerts.csv'), '--sims', '60', '--out', out]);
  const html = fs.readFileSync(out, 'utf8');
  assert.match(html, /Content-Security-Policy" content="default-src 'none'; style-src 'sha256-/);
  assert.doesNotMatch(html, /<img/);
  assert.doesNotMatch(html, /https?:\/\//);
  assert.doesNotMatch(html, /\sstyle="/);
  assert.equal(escapeHtml(`<a href="x">'&`), '&lt;a href=&quot;x&quot;&gt;&#39;&amp;');
  assert.equal(typeof htmlReport, 'function');
  fs.rmSync(dir, { recursive: true });
});
