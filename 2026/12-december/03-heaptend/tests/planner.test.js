import test from 'node:test';
import assert from 'node:assert/strict';
import { loadModel, parseLog } from '../src/input.js';
import { synthesise } from '../src/synth.js';
import { fitPile } from '../src/fit.js';
import { makeEnsemble, beamPlan, brutePlan, decisionTimes, projectSchedule } from '../src/planner.js';
import { recordRules, massOutcome } from '../src/assess.js';
import { Pile } from '../src/pile.js';

const here = new URL('../examples/', import.meta.url).pathname;

function small() {
  const model = loadModel(here + 'windrow.json');
  model.pile.cell = 0.25;
  model.probes = [{ name: 'core', x: 0, y: 0.6 }];
  const log = parseLog(synthesise(model, { days: 5, every: 6, seed: 4 }).csv, model);
  const fit = fitPile(model, log, { samples: 40, starts: 6 });
  return { model, fit };
}

test('beam search with a wide beam finds the brute-force frontier exactly', () => {
  const { model, fit } = small();
  const ens = makeEnsemble(fit, 4, 9);
  const opts = { horizonDays: 7, hour: 8, minGapDays: 1, maxTurns: 3, width: 64 };
  const beam = beamPlan(model, fit, ens, opts);
  const brute = brutePlan(model, fit, ens, opts);
  assert.equal(beam.frontier.length, brute.frontier.length);
  for (let i = 0; i < brute.frontier.length; i++) {
    assert.equal(beam.frontier[i].outcome.pSuccess, brute.frontier[i].outcome.pSuccess);
    assert.ok(Math.abs(beam.frontier[i].outcome.killedMean - brute.frontier[i].outcome.killedMean) < 1e-12);
  }
  // a narrow beam is never better than the exhaustive optimum
  const narrow = beamPlan(model, fit, ens, { ...opts, width: 1 });
  narrow.frontier.forEach((r) => {
    const b = brute.frontier.find((x) => x.count === r.count);
    assert.ok(r.outcome.pSuccess <= b.outcome.pSuccess + 1e-12);
    assert.ok(r.outcome.killedMean <= b.outcome.killedMean + 1e-12);
  });
});

test('projecting a schedule is repeatable (common random numbers) and leaves the ensemble untouched', () => {
  const { model, fit } = small();
  const ens = makeEnsemble(fit, 3, 2);
  const before = ens.piles[0].T.slice();
  const a = projectSchedule(model, fit, ens, [fit.tEnd + 24], 72);
  const b = projectSchedule(model, fit, ens, [fit.tEnd + 24], 72);
  assert.deepEqual(Array.from(a.bands[0].q50), Array.from(b.bands[0].q50));
  assert.deepEqual(Array.from(ens.piles[0].T), Array.from(before));
});

test('decision times fall on the turning hour', () => {
  const model = loadModel(here + 'windrow.json');
  const t = decisionTimes(model, 100, 24 * 5, 8);
  assert.ok(t.length >= 4 && t.length <= 5);
  for (const x of t) assert.equal((model.site.startHour + x) % 24, 8);
});

test('record rules: AS-style turns and EPA days on a hand-made series', () => {
  const rules = { hotTemp: 55, hotHours: 72, needPeriods: 3, epaDays: 15, epaTurns: 5 };
  const series = [];
  for (let t = 0; t <= 24 * 20; t += 4) series.push({ t, temp: t < 24 ? 40 : 60 });
  const turns = [24 * 5, 24 * 8, 24 * 11, 24 * 13, 24 * 16];
  const r = recordRules(series, turns, rules);
  assert.equal(r.qualifyingTurns, 4); // the day-13 turn came only 2 days after the one before
  assert.ok(r.longestHotDays >= 19 - 1e-9);
  assert.equal(r.epaPass, true);
  // a break longer than the allowed gap splits the run
  const gappy = series.filter((s) => s.t < 24 * 6 || s.t > 24 * 7);
  assert.ok(recordRules(gappy, turns, rules).longestHotDays < 15);
});

test('mass outcome counts parcels', () => {
  const model = loadModel(here + 'windrow.json');
  const p = new Pile(model, model.truth);
  p.lr.fill(0); p.lr[0] = 100;
  const o = massOutcome(p);
  assert.ok(Math.abs(o.fracKilled - 1 / p.lr.length) < 1e-12);
  assert.equal(o.success, false);
});
