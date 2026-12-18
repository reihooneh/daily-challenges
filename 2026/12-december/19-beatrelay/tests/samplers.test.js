import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Rng, logNormCdf, normCdf, normPdf, logistic, quantile } from '../src/rng.js';
import { rpg1, pgMean, pgVar } from '../src/polyagamma.js';
import { cholesky, inverseSpd, drawGaussianCanonical } from '../src/linalg.js';

test('same seed gives the same stream, different seeds differ', () => {
  const a = new Rng(1, 2, 3), b = new Rng(1, 2, 3), c = new Rng(1, 2, 4);
  const xa = Array.from({ length: 5 }, () => a.uniform());
  assert.deepEqual(xa, Array.from({ length: 5 }, () => b.uniform()));
  assert.notDeepEqual(xa, Array.from({ length: 5 }, () => c.uniform()));
  for (const u of xa) assert.ok(u > 0 && u < 1);
});

test('normal CDF matches published values', () => {
  // Abramowitz & Stegun table 26.1
  assert.ok(Math.abs(normCdf(0) - 0.5) < 1e-7);
  assert.ok(Math.abs(normCdf(1.96) - 0.9750021) < 2e-7);
  assert.ok(Math.abs(normCdf(-1) - 0.1586553) < 2e-7);
  // deep tail stays finite in log space: log Phi(-30) ~ -454.32
  assert.ok(Math.abs(logNormCdf(-30) - -454.3212) < 1e-3);
  assert.ok(Math.abs(logistic(0) - 0.5) < 1e-15 && logistic(-800) >= 0 && logistic(800) <= 1);
});

test('truncated normal mean equals the inverse Mills ratio', () => {
  const r = new Rng(9);
  for (const a of [-1, 0.3, 1.5, 4]) {
    let s = 0; const n = 60000;
    for (let i = 0; i < n; i++) { const z = r.truncNormalBelow(a); assert.ok(z > a); s += z; }
    const exact = normPdf(a) / (1 - normCdf(a));
    assert.ok(Math.abs(s / n - exact) < 0.02, `a=${a}: ${s / n} vs ${exact}`);
  }
});

test('gamma and Poisson samplers have the right means', () => {
  const r = new Rng(3);
  for (const k of [0.4, 2, 9]) {
    let s = 0; const n = 40000;
    for (let i = 0; i < n; i++) s += r.gamma(k, 2);
    assert.ok(Math.abs(s / n - 2 * k) < 0.06 * Math.max(1, k), `gamma ${k}`);
  }
  for (const m of [0.5, 7, 120]) {
    let s = 0; const n = 30000;
    for (let i = 0; i < n; i++) s += r.poisson(m);
    assert.ok(Math.abs(s / n - m) < 0.05 * Math.max(1, Math.sqrt(m)), `poisson ${m}`);
  }
});

test('Polya-Gamma draws match the closed-form mean and variance', () => {
  const r = new Rng(11);
  for (const z of [0, 0.7, 2.5, 6, -4]) {
    let s = 0, s2 = 0; const n = 80000;
    for (let i = 0; i < n; i++) { const x = rpg1(z, r); assert.ok(x > 0); s += x; s2 += x * x; }
    const m = s / n, v = s2 / n - m * m;
    assert.ok(Math.abs(m - pgMean(z)) < 4 * Math.sqrt(pgVar(z) / n), `mean at z=${z}`);
    assert.ok(Math.abs(v - pgVar(z)) / pgVar(z) < 0.05, `variance at z=${z}`);
  }
  assert.throws(() => rpg1(NaN, r), RangeError);
});

test('Cholesky inverse and canonical Gaussian draws', () => {
  const A = [[4, 1, 0.5], [1, 3, 0.2], [0.5, 0.2, 2]];
  const inv = inverseSpd(A);
  for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) {
    let s = 0; for (let k = 0; k < 3; k++) s += A[i][k] * inv[k][j];
    assert.ok(Math.abs(s - (i === j ? 1 : 0)) < 1e-12);
  }
  assert.throws(() => cholesky([[1, 2], [2, 1]]), RangeError);
  const r = new Rng(5), b = [1, -2, 0.5], m = [0, 0, 0];
  const n = 40000;
  for (let i = 0; i < n; i++) drawGaussianCanonical(A, b, r).forEach((x, k) => { m[k] += x / n; });
  const exact = inv.map((row) => row.reduce((s, x, k) => s + x * b[k], 0));
  m.forEach((x, k) => assert.ok(Math.abs(x - exact[k]) < 0.02));
});

test('quantile interpolates', () => {
  assert.equal(quantile([1, 2, 3, 4], 0.5), 2.5);
  assert.ok(Number.isNaN(quantile([], 0.5)));
});
