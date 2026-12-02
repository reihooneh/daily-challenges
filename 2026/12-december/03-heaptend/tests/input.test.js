import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { buildModel, parseModelText, parseLog, readSafeFile, loadModel, InputError } from '../src/input.js';
import { main, parseArgs } from '../src/cli.js';

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'heaptend-'));
const here = new URL('../examples/', import.meta.url).pathname;

test('defaults fill in and the example loads', () => {
  const m = buildModel({});
  assert.equal(m.pile.baseWidth, 3);
  assert.equal(m.probes[0].name, 'core');
  const ex = loadModel(here + 'windrow.json');
  assert.equal(ex.probes.length, 3);
});

test('unknown keys, prototype tricks and wrong types are refused', () => {
  assert.throws(() => buildModel({ pile: { baseWidth: 3, colour: 'red' } }), /unknown key/);
  assert.throws(() => parseModelText('{"__proto__": {"polluted": 1}}'), /unknown key/);
  assert.equal({}.polluted, undefined);
  assert.throws(() => parseModelText('{"pile": {"__proto__": {"x": 1}}}'), /unknown key/);
  assert.throws(() => buildModel({ pile: { height: '1.5' } }), /must be a number/);
  assert.throws(() => buildModel({ pile: { height: 1e308 } }), /outside/);
  assert.throws(() => buildModel([]), InputError);
  assert.throws(() => parseModelText('{"pile": '), /not valid JSON/);
  assert.throws(() => buildModel({ site: { ambientMean: NaN } }), /must be a number/);
});

test('physical consistency checks', () => {
  assert.throws(() => buildModel({ pile: { baseWidth: 2, topWidth: 3 } }), /topWidth/);
  assert.throws(() => buildModel({ pile: { cell: 0.03, baseWidth: 12, height: 5 } }), /grid too fine/);
  assert.throws(() => buildModel({ kinetics: { tMin: 30, tOpt: 25 } }), /tMin < tOpt/);
  assert.throws(() => buildModel({ prior: { kmax: [0.5, 0.1] } }), /low < high/);
  assert.throws(() => buildModel({ prior: { kmax: [0.1] } }), /\[low, high\]/);
});

test('probe names are checked and bounded', () => {
  assert.throws(() => buildModel({ probes: { 'bad name;rm': { x: 0, y: 1 } } }), /bad probe name/);
  assert.throws(() => buildModel({ probes: { TURN: { x: 0, y: 1 } } }), /bad probe name/);
  assert.throws(() => buildModel({ probes: {} }), /need 1 to/);
  const many = {};
  for (let i = 0; i < 17; i++) many[`p${i}`] = { x: 0, y: 0.5 };
  assert.throws(() => buildModel({ probes: many }), /need 1 to 16/);
  assert.throws(() => buildModel({ probes: { a: { x: 0, y: 0.5, z: 1 } } }), /unknown key/);
});

test('log parser: header, turns, comments, and every kind of bad row', () => {
  const m = buildModel({});
  const log = parseLog('time_h,probe,temp_c\n# note\n2,core,30.5\n\n1,core,25\n3,TURN\n', m);
  assert.deepEqual(log.readings.map((r) => r.t), [1, 2]);
  assert.deepEqual(log.turns, [3]);
  assert.throws(() => parseLog('1,attic,30', m), /unknown probe/);
  assert.throws(() => parseLog('x,core,30', m), /bad time/);
  assert.throws(() => parseLog('-1,core,30', m), /bad time/);
  assert.throws(() => parseLog('1,core,', m), /bad temperature/);
  assert.throws(() => parseLog('1,core,500', m), /bad temperature/);
  assert.throws(() => parseLog('1,core', m), /missing temperature/);
  assert.throws(() => parseLog('1,core,30,extra', m), /expected/);
  assert.throws(() => parseLog('1e9,core,30', m), /bad time/);
  assert.throws(() => parseLog('=cmd(),core,30', m), /bad time/);
});

test('files: symlinks, directories, oversize and invalid UTF-8 are refused', () => {
  const real = path.join(tmp, 'real.json');
  fs.writeFileSync(real, '{}');
  const link = path.join(tmp, 'link.json');
  fs.symlinkSync(real, link);
  assert.throws(() => readSafeFile(link, 1000), /symbolic link/);
  assert.throws(() => readSafeFile(tmp, 1000), /not a regular file/);
  assert.throws(() => readSafeFile(real, 1), /larger than/);
  assert.throws(() => readSafeFile('bad\0path', 1000), /invalid file path/);
  assert.throws(() => readSafeFile(path.join(tmp, 'missing'), 1000), /cannot open/);
  const bin = path.join(tmp, 'bin.csv');
  fs.writeFileSync(bin, Buffer.from([0xff, 0xfe, 0x00]));
  assert.throws(() => readSafeFile(bin, 1000));
});

test('CLI flags are typed and ranged', () => {
  assert.throws(() => parseArgs(['--particles', '5']), /unknown option/);
  assert.throws(() => parseArgs(['--days', '0']), /between/);
  assert.throws(() => parseArgs(['--days', 'abc']), /between/);
  assert.throws(() => parseArgs(['--members', '2.5']), /whole number/);
  assert.throws(() => parseArgs(['--days']), /needs a value/);
  assert.throws(() => parseArgs(['--turn-days', Array(60).fill(1).join(',')]), /at most 50/);
  assert.deepEqual(parseArgs(['--turn-days', '5,2']).flags['turn-days'], [2, 5]);
  assert.throws(() => main(['explode', 'x']), /unknown command/);
  assert.throws(() => main(['fit', here + 'windrow.json']), /needs/);
  assert.equal(main([]).code, 2);
});

test('synth refuses to overwrite an existing file', () => {
  const out = path.join(tmp, 'log.csv');
  const r = main(['synth', here + 'windrow.json', '--days', '2', '--out', out]);
  assert.match(r.out, /wrote/);
  assert.throws(() => main(['synth', here + 'windrow.json', '--days', '2', '--out', out]), /already exists/);
});

test('end to end: simulate and fit through the CLI', () => {
  const sim = main(['simulate', here + 'windrow.json', '--days', '3', '--snap', '2']);
  assert.match(sim.out, /Day 2.0: core/);
  assert.match(sim.out, /ground/);
  const fit = main(['fit', here + 'windrow.json', here + 'windrow-log.csv', '--samples', '40']);
  assert.match(fit.out, /kmax/);
  assert.match(fit.out, /importance sampling/);
});
