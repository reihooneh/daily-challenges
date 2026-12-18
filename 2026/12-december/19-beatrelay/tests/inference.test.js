import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Rng, logistic, mean } from '../src/rng.js';
import { gibbsLogistic, gibbsCensored, splitRhat, effectiveSize, ambulancePosterior, PRIORS, fitPosterior, posteriorPredictive } from '../src/inference.js';
import { buildTown, simulateAlerts, TRUTH } from '../src/synth.js';

test('Polya-Gamma Gibbs matches the exact posterior mean found by quadrature', () => {
  // Intercept-only logistic model, prior N(0, 2.5^2): the posterior is 1-D,
  // so its mean can be computed on a fine grid.
  const y = [...new Array(17).fill(1), ...new Array(43).fill(0)];
  const X = y.map(() => [1]);
  let num = 0, den = 0;
  for (let b = -6; b <= 6; b += 1e-4) {
    let lp = -0.5 * (b / 2.5) ** 2;
    for (const v of y) lp += v ? Math.log(logistic(b)) : Math.log(1 - logistic(b));
    const w = Math.exp(lp + 40);
    num += b * w; den += w;
  }
  const exact = num / den;
  const draws = [0, 1, 2, 3].flatMap((c) => gibbsLogistic(X, y, { iters: 3000, warmup: 500, chain: c, priorSd: [2.5] }));
  const est = mean(draws.map((d) => d[0]));
  assert.ok(Math.abs(est - exact) < 0.02, `${est} vs ${exact}`);
});

test('censored Gibbs equals least squares without censoring and recovers the truth with heavy censoring', () => {
  const r = new Rng(21);
  const X = [], y = [], ycens = [], cens = [];
  const a0 = 5.8, a1 = 0.75, s = 0.35;
  for (let i = 0; i < 3000; i++) {
    const lx = Math.log(0.1 + 1.9 * r.uniform());
    const t = a0 + a1 * lx + s * r.normal();
    X.push([1, lx]); y.push(t);
    const c = Math.log(260 + 300 * r.uniform());
    if (t > c) { ycens.push(c); cens.push(true); } else { ycens.push(t); cens.push(false); }
  }
  // OLS closed form
  const n = X.length;
  const sx = X.reduce((q, x) => q + x[1], 0), sy = y.reduce((q, v) => q + v, 0);
  const sxx = X.reduce((q, x) => q + x[1] ** 2, 0), sxy = X.reduce((q, x, i) => q + x[1] * y[i], 0);
  const b1 = (n * sxy - sx * sy) / (n * sxx - sx * sx), b0 = (sy - b1 * sx) / n;
  const full = gibbsCensored(X, y, y.map(() => false), { iters: 1200, warmup: 300 });
  assert.ok(Math.abs(mean(full.map((d) => d[0])) - b0) < 0.003);
  assert.ok(Math.abs(mean(full.map((d) => d[1])) - b1) < 0.005);

  const frac = cens.filter(Boolean).length / n;
  assert.ok(frac > 0.3, `censoring fraction ${frac}`);
  const post = gibbsCensored(X, ycens, cens, { iters: 1500, warmup: 400 });
  const m = [0, 1, 2].map((j) => mean(post.map((d) => d[j])));
  assert.ok(Math.abs(m[0] - a0) < 0.03 && Math.abs(m[1] - a1) < 0.04 && Math.abs(m[2] - s) < 0.02, `censored fit ${m}`);
  // Dropping the censored rows is biased: it makes everyone look faster.
  const obs = ycens.map((v, i) => (cens[i] ? null : v));
  const keep = obs.map((v, i) => i).filter((i) => obs[i] !== null);
  const naive = gibbsCensored(keep.map((i) => X[i]), keep.map((i) => ycens[i]), keep.map(() => false), { iters: 800, warmup: 200 });
  assert.ok(mean(naive.map((d) => d[0])) < a0 - 0.05, 'naive intercept should be biased low');
});

test('R-hat is near 1 and ESS near n for independent draws; R-hat flags disagreeing chains', () => {
  const r = new Rng(4);
  const chains = [0, 1, 2, 3].map(() => Array.from({ length: 1000 }, () => r.normal()));
  assert.ok(Math.abs(splitRhat(chains) - 1) < 0.01);
  const ess = effectiveSize(chains);
  assert.ok(ess > 2500 && ess <= 4000 * Math.log10(4000), `ess ${ess}`);
  const bad = chains.map((c, i) => c.map((x) => x + i));
  assert.ok(splitRhat(bad) > 1.5);
  // AR(1) with phi = 0.9 has ESS about n (1 - phi) / (1 + phi)
  const ar = [0, 1, 2, 3].map(() => { let x = 0; return Array.from({ length: 4000 }, () => (x = 0.9 * x + r.normal())); });
  const essAr = effectiveSize(ar), expected = 16000 * 0.1 / 1.9;
  assert.ok(essAr > 0.6 * expected && essAr < 1.5 * expected, `AR ess ${essAr} vs ${expected}`);
});

test('ambulance posterior is the Normal-Inverse-Gamma closed form and pools empty zones', () => {
  const alerts = [{ zone: 0, ambulanceS: 400 }, { zone: 0, ambulanceS: 600 }, { zone: 1, ambulanceS: 900 }, { zone: 1, ambulanceS: 700 }];
  const post = ambulancePosterior(alerts, 3);
  const z0 = [Math.log(400), Math.log(600)], xbar = mean(z0);
  const m0 = mean([xbar, mean([Math.log(900), Math.log(700)])]);
  assert.ok(Math.abs(post[0].mn - (m0 + 2 * xbar) / 3) < 1e-12);
  assert.equal(post[0].an, 3 + 1);
  assert.equal(post[2].n, 0);
  assert.ok(Math.abs(post[2].mn - m0) < 1e-12);
});

test('full fit on a synthetic log: converged chains, truth inside the 90 % intervals, sane PPC', () => {
  const { scenario, net } = buildTown(7);
  const alerts = simulateAlerts(scenario, net, 12, 31);
  const fit = fitPosterior(scenario, alerts, { seed: 3, chains: 3, iters: 900, warmup: 300, keep: 120 });
  const truth = [...TRUTH.beta, ...TRUTH.alpha, TRUTH.sigma];
  let inside = 0;
  fit.summary.forEach((s, j) => {
    assert.ok(s.rhat < 1.02, `rhat ${j}`);
    const widen = 0.5 * (s.q95 - s.q05);
    assert.ok(truth[j] > s.q05 - widen && truth[j] < s.q95 + widen, `param ${j}`);
    if (truth[j] >= s.q05 && truth[j] <= s.q95) inside++;
  });
  assert.ok(inside >= 4);
  assert.equal(fit.draws.length, 120);
  const ppc = posteriorPredictive(alerts, fit.draws, 2);
  for (const p of Object.values(ppc.p)) assert.ok(p > 0.01);
  assert.ok(PRIORS.betaSd.length === 3);
});
