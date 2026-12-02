import test from 'node:test';
import assert from 'node:assert/strict';
import { levenbergMarquardt, importanceSample, latinHypercube, tObjective, fitPile, replay, toTheta, fromTheta } from '../src/fit.js';
import { lgamma, logStudentT, wilson, weightedQuantiles } from '../src/stats.js';
import { cholesky, spdInverse } from '../src/linalg.js';
import { Rng, systematicResample } from '../src/rng.js';
import { loadModel, parseLog, buildModel } from '../src/input.js';
import { synthesise } from '../src/synth.js';
import { Grid } from '../src/pile.js';

const here = new URL('../examples/', import.meta.url).pathname;

test('lgamma matches known values', () => {
  assert.ok(Math.abs(lgamma(1)) < 1e-12);
  assert.ok(Math.abs(lgamma(0.5) - Math.log(Math.sqrt(Math.PI))) < 1e-12);
  assert.ok(Math.abs(lgamma(10) - Math.log(362880)) < 1e-10);
});

test('Student-t density integrates to one', () => {
  let s = 0;
  for (let x = -400; x <= 400; x += 0.01) s += Math.exp(logStudentT(x, 1.5, 4)) * 0.01;
  assert.ok(Math.abs(s - 1) < 1e-3, `integral ${s}`);
});

test('LM reproduces the normal-equations answer on a linear problem', () => {
  const rng = new Rng(2);
  const xs = Array.from({ length: 50 }, (_, i) => i / 10);
  const ys = xs.map((x) => 1.5 + 0.7 * x - 0.05 * x * x + 0.1 * rng.normal());
  const resid = (th) => Float64Array.from(xs, (x, i) => ys[i] - (th[0] + th[1] * x + th[2] * x * x));
  const res = levenbergMarquardt(resid, [0, 0, 0], { sigma: 0.1, nu: 1e7, lower: [-10, -10, -10], upper: [10, 10, 10], h: 1e-6 });
  // normal equations
  const X = xs.map((x) => [1, x, x * x]);
  const XtX = [0, 1, 2].map((a) => [0, 1, 2].map((b) => X.reduce((s, r) => s + r[a] * r[b], 0)));
  const Xty = [0, 1, 2].map((a) => X.reduce((s, r, i) => s + r[a] * ys[i], 0));
  const inv = spdInverse(XtX);
  const beta = inv.map((row) => row.reduce((s, v, j) => s + v * Xty[j], 0));
  beta.forEach((b, j) => assert.ok(Math.abs(res.theta[j] - b) < 1e-4, `coef ${j}: ${res.theta[j]} vs ${b}`));
});

test('the Student-t fit shrugs off a wild reading that drags least squares', () => {
  const xs = Array.from({ length: 30 }, (_, i) => i);
  const ys = xs.map((x) => 2 + 0.5 * x);
  ys[20] += 40;
  const resid = (th) => Float64Array.from(xs, (x, i) => ys[i] - (th[0] + th[1] * x));
  const o = { sigma: 1, lower: [-50, -5], upper: [50, 5], h: 1e-6 };
  const robust = levenbergMarquardt(resid, [0, 0], { ...o, nu: 4 });
  const gauss = levenbergMarquardt(resid, [0, 0], { ...o, nu: 1e7 });
  assert.ok(Math.abs(robust.theta[1] - 0.5) < 0.02);
  assert.ok(Math.abs(gauss.theta[1] - 0.5) > Math.abs(robust.theta[1] - 0.5) * 3);
});

test('importance sampling recovers an exact Gaussian posterior from an offset proposal', () => {
  const mu = [1, -2], S = [[0.5, 0.3], [0.3, 0.8]];
  const P = spdInverse(S);
  const logTarget = (th) => {
    const d = [th[0] - mu[0], th[1] - mu[1]];
    return { lp: -0.5 * (d[0] * (P[0][0] * d[0] + P[0][1] * d[1]) + d[1] * (P[1][0] * d[0] + P[1][1] * d[1])), extra: null };
  };
  const is = importanceSample(logTarget, [1.3, -1.6], [[0.6, 0.2], [0.2, 1.0]], 20000, new Rng(4));
  const w = is.weights;
  const mean = [0, 1].map((j) => is.thetas.reduce((s, th, i) => s + w[i] * th[j], 0));
  const sd = [0, 1].map((j) => Math.sqrt(is.thetas.reduce((s, th, i) => s + w[i] * (th[j] - mean[j]) ** 2, 0)));
  assert.ok(Math.abs(mean[0] - 1) < 0.03 && Math.abs(mean[1] + 2) < 0.03, `mean ${mean}`);
  assert.ok(Math.abs(sd[0] - Math.sqrt(0.5)) < 0.04 && Math.abs(sd[1] - Math.sqrt(0.8)) < 0.05, `sd ${sd}`);
  assert.ok(is.ess > 5000);
});

test('Latin hypercube puts exactly one point in each stratum of each axis', () => {
  const pts = latinHypercube(10, [0, -1], [1, 1], new Rng(9));
  for (let j = 0; j < 2; j++) {
    const lo = [0, -1][j], hi = [1, 1][j];
    const strata = new Set(pts.map((p) => Math.floor(((p[j] - lo) / (hi - lo)) * 10)));
    assert.equal(strata.size, 10);
  }
});

test('systematic resampling keeps counts within one of N times the weight', () => {
  const w = [0.1, 0.45, 0.05, 0.4];
  const idx = systematicResample(w, new Rng(3), 1000);
  const counts = [0, 0, 0, 0];
  for (const i of idx) counts[i]++;
  counts.forEach((c, i) => assert.ok(Math.abs(c - 1000 * w[i]) <= 1));
});

test('Wilson interval, weighted quantiles and Cholesky behave', () => {
  const [a, b] = wilson(9, 10);
  assert.ok(a > 0.6 && a < 0.9 && b > 0.95 && b <= 1);
  assert.deepEqual(weightedQuantiles([3, 1, 2], [1, 1, 1], [0.5]), [2]);
  assert.equal(cholesky([[1, 2], [2, 1]]), null);
  const back = toTheta(fromTheta([Math.log(0.2), Math.log(12), Math.log(3e-4), 0.3]));
  assert.ok(Math.abs(back[3] - 0.3) < 1e-12);
});

test('LM finds the same rate as a fine grid search when only kmax is free', () => {
  const model = loadModel(here + 'windrow.json');
  const s = synthesise(model, { days: 5, every: 6, seed: 3, outlierRate: 0 });
  const log = parseLog(s.csv, model);
  const t = model.truth;
  model.prior = { kmax: [0.04, 0.8], vent: [t.vent, t.vent * 1.0001], dOx: [t.dOx, t.dOx * 1.0001], degradable: [t.degradable, t.degradable + 1e-5] };
  const fit = fitPile(model, log, { samples: 30, starts: 6 });
  const grid = new Grid(model.pile);
  let bestF = Infinity, bestK = 0;
  for (let i = 0; i <= 200; i++) {
    const k = Math.exp(Math.log(0.04) + (i / 200) * Math.log(0.8 / 0.04));
    const { pred } = replay(model, grid, { ...t, kmax: k }, fit.turns, fit.steps, 1, fit.probeCells, 1);
    const r = Float64Array.from(log.readings, (rd) => rd.temp - pred[(Math.round(rd.t) - 1) * fit.probeCells.length + rd.probe]);
    const f = tObjective(r, model.fit.obsSd, model.fit.nu);
    if (f < bestF) { bestF = f; bestK = k; }
  }
  assert.ok(fit.objective <= bestF + 1e-6, `LM ${fit.objective} vs grid ${bestF}`);
  assert.ok(Math.abs(Math.log(fit.best.kmax / bestK)) < 0.02, `LM kmax ${fit.best.kmax} vs grid ${bestK}`);
});

test('fit on a synthetic pile (model correctly specified) covers the true parameters', () => {
  const model = loadModel(here + 'windrow.json');
  model.kinetics.vigorSd = 0; // no unmodelled wander: the case where 90% should mean 90%
  const log = parseLog(synthesise(model, { days: 7, every: 6, seed: 21 }).csv, model);
  const fit = fitPile(model, log, { samples: 120 });
  let covered = 0;
  for (const [k, v] of Object.entries(fit.params)) if (model.truth[k] >= v.q05 && model.truth[k] <= v.q95) covered++;
  assert.ok(covered >= 3, `only ${covered} of 4 parameters inside their 90% intervals`);
  assert.ok(fit.rmse < 3.5);
  assert.ok(fit.ess > 10);
});

test('fit refuses too little data and probes outside the pile', () => {
  const model = buildModel({ probes: { core: { x: 0, y: 0.6 } } });
  assert.throws(() => fitPile(model, { readings: [{ t: 1, probe: 0, temp: 30 }], turns: [] }), /at least 6/);
  const bad = buildModel({ probes: { far: { x: 5, y: 0.2 } } });
  const rd = Array.from({ length: 8 }, (_, i) => ({ t: i + 1, probe: 0, temp: 30 }));
  assert.throws(() => fitPile(bad, { readings: rd, turns: [] }), /outside the pile/);
});
