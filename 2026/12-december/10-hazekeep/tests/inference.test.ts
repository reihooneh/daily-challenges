// Statistics: the Kalman likelihood against a brute-force Gaussian, the sampler on
// known targets, convergence diagnostics on known chains, and recovery of a planted truth.
import { test } from "node:test";
import assert from "node:assert/strict";
import { kalman } from "../src/kalman.js";
import { cholesky, zeros } from "../src/linalg.js";
import { StepCache, type House, type Params } from "../src/model.js";
import { Rng, mean, quantile, variance } from "../src/rng.js";
import {
  adaptiveMetropolis, allenRecursive, effectiveSampleSize, lgamma, logPrior, paramVector, priorMoments, splitRhat, samplePrior, toParams, fromParams,
} from "../src/inference.js";
import { dataOf, runFit } from "../src/analyse.js";
import { validateScenario } from "../src/input.js";
import { EXAMPLE_TRUTH, exampleScenario } from "../src/synth.js";

const house: House = {
  zones: [
    { id: "a", name: "a", volume: 30, plan: [0, 0, 1, 1] },
    { id: "b", name: "b", volume: 50, plan: [1, 0, 1, 1] },
  ],
  links: [{ a: 0, b: 1, flow: 80 }],
};
const p: Params = { P: 0.8, a: 0.6, k: 0.2, m: 1, eta: 0.9, sigma: 1.3, q: 2 };

test("Kalman log-likelihood equals the brute-force joint Gaussian density (with a gap)", () => {
  const T = 12, dt = 0.25, n = 2;
  const outdoor = Float64Array.from({ length: T }, (_, t) => 30 + 10 * t);
  const y = Float64Array.from({ length: T }, (_, t) => 10 + 3 * t + (t % 3));
  y[5] = NaN;
  const cadr = [100, 0];
  const cache = new StepCache(house, p, dt, true);
  const x0 = Float64Array.from([20, 25]);
  const P0 = Float64Array.from([9, 2, 2, 16]);
  const kf = kalman(house, p, dt, outdoor, [{ zone: 0, pm25: y }], () => cadr, { rho: 0, x0, P0 });

  // Brute force: stack every state's mean and covariance, then the observed entries' joint density.
  const d = cache.get(cadr);
  const means: Float64Array[] = [x0];
  const covs: Float64Array[][] = [[P0]]; // covs[t][s] = Cov(x_t, x_s), s ≤ t
  for (let t = 1; t < T; t++) {
    const u = 0.5 * (outdoor[t - 1]! + outdoor[t]!);
    const prev = means[t - 1]!;
    means.push(Float64Array.from({ length: n }, (_, i) => d.Gam[i]! * u + d.Phi.d[i * n]! * prev[0]! + d.Phi.d[i * n + 1]! * prev[1]!));
    const row: Float64Array[] = [];
    for (let s = 0; s < t; s++) {
      const C = covs[t - 1]![s]!; // Cov(x_{t-1}, x_s)
      row.push(mulPhi(d.Phi.d, C, n));
    }
    // Var(x_t) = Φ Var(x_{t-1}) Φᵀ + Q
    const V = mulPhi(d.Phi.d, covs[t - 1]![t - 1]!, n);
    const Vt = new Float64Array(n * n);
    for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) {
      let s = d.Qd.d[i * n + j]!;
      for (let k = 0; k < n; k++) s += V[i * n + k]! * d.Phi.d[j * n + k]!;
      Vt[i * n + j] = s;
    }
    row.push(Vt);
    covs.push(row);
  }
  const obs = Array.from({ length: T }, (_, t) => t).filter((t) => Number.isFinite(y[t]!));
  const m = obs.length;
  const S = zeros(m, m);
  for (let i = 0; i < m; i++) for (let j = 0; j < m; j++) {
    const ti = obs[i]!, tj = obs[j]!;
    const c = ti >= tj ? covs[ti]![tj]![0]! : covs[tj]![ti]![0]!;
    S.d[i * m + j] = c + (i === j ? p.sigma * p.sigma : 0);
  }
  const L = cholesky(S)!;
  const r = obs.map((t) => y[t]! - means[t]![0]!);
  const z = new Float64Array(m);
  let logdet = 0;
  for (let i = 0; i < m; i++) {
    let s = r[i]!;
    for (let k = 0; k < i; k++) s -= L.d[i * m + k]! * z[k]!;
    z[i] = s / L.d[i * m + i]!;
    logdet += 2 * Math.log(L.d[i * m + i]!);
  }
  const brute = -0.5 * (m * Math.log(2 * Math.PI) + logdet + z.reduce((a, v) => a + v * v, 0));
  assert.equal(kf.nObs, m);
  assert.ok(Math.abs(kf.loglik - brute) < 1e-8, `${kf.loglik} vs ${brute}`);
});

/** Φ·C for 2×2 row-major blocks. */
function mulPhi(Phi: Float64Array, C: Float64Array, n: number): Float64Array {
  const out = new Float64Array(n * n);
  for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) {
    let s = 0;
    for (let k = 0; k < n; k++) s += Phi[i * n + k]! * C[k * n + j]!;
    out[i * n + j] = s;
  }
  return out;
}

test("adaptive Metropolis recovers a correlated Gaussian's mean and covariance", () => {
  const rho = 0.9;
  const logp = (z: Float64Array): number => {
    const x = z[0]! - 1, y = z[1]! + 2;
    return -(x * x - 2 * rho * x * y + y * y) / (2 * (1 - rho * rho));
  };
  const r = adaptiveMetropolis(logp, [Float64Array.from([5, 5]), Float64Array.from([-5, -5])], { chains: 4, warmup: 3000, draws: 6000, seed: 4 });
  const xs = r.draws.flat().map((z) => z[0]!), ys = r.draws.flat().map((z) => z[1]!);
  assert.ok(Math.abs(mean(xs) - 1) < 0.1, `mean x ${mean(xs)}`);
  assert.ok(Math.abs(mean(ys) + 2) < 0.1, `mean y ${mean(ys)}`);
  assert.ok(Math.abs(variance(xs) - 1) < 0.15, `var ${variance(xs)}`);
  const cov = mean(xs.map((x, i) => (x - mean(xs)) * (ys[i]! - mean(ys))));
  assert.ok(Math.abs(cov - rho) < 0.15, `cov ${cov}`);
  for (const rh of r.rhat) assert.ok(rh < 1.02);
});

test("ESS of AR(1) chains matches theory N(1−φ)/(1+φ)", () => {
  const rng = new Rng(9);
  const phi = 0.8, N = 20000, M = 4;
  const chains = Array.from({ length: M }, () => {
    const c = new Float64Array(N);
    let x = 0;
    for (let t = 0; t < N; t++) { x = phi * x + Math.sqrt(1 - phi * phi) * rng.normal(); c[t] = x; }
    return c;
  });
  const ess = effectiveSampleSize(chains);
  const theory = (M * N * (1 - phi)) / (1 + phi);
  assert.ok(Math.abs(ess / theory - 1) < 0.15, `ess ${ess} theory ${theory}`);
});

test("split R̂ is ≈1 for agreeing chains and large for disagreeing ones", () => {
  const rng = new Rng(10);
  const iid = Array.from({ length: 4 }, () => Float64Array.from({ length: 2000 }, () => rng.normal()));
  assert.ok(splitRhat(iid) < 1.01);
  const shifted = iid.map((c, i) => c.map((v) => v + 3 * i));
  assert.ok(splitRhat(shifted) > 2);
});

test("ln Γ matches known values", () => {
  assert.ok(Math.abs(lgamma(1)) < 1e-13);
  assert.ok(Math.abs(lgamma(5) - Math.log(24)) < 1e-12);
  assert.ok(Math.abs(lgamma(0.5) - 0.5 * Math.log(Math.PI)) < 1e-12);
});

test("prior density and prior sampler agree (sampling the prior by MCMC gives the same moments)", () => {
  const rng = new Rng(21);
  const inits = Array.from({ length: 4 }, () => samplePrior(rng));
  const r = adaptiveMetropolis((z) => logPrior(z), inits, { chains: 4, warmup: 4000, draws: 15000, seed: 22 });
  const mc = r.draws.flat().map((z) => paramVector(toParams(z)));
  const direct = priorMoments(40000, 23);
  // compare medians on a log scale (robust to heavy right tails)
  for (let i = 0; i < 7; i++) {
    const mcMed = quantile(mc.map((v) => v[i]!), 0.5);
    const dr = new Rng(24 + i);
    const ds: number[] = [];
    for (let k = 0; k < 40000; k++) ds.push(paramVector(toParams(samplePrior(dr)))[i]!);
    const dMed = quantile(ds, 0.5);
    assert.ok(Math.abs(Math.log(mcMed / dMed)) < 0.08, `param ${i}: ${mcMed} vs ${dMed}`);
  }
  assert.ok(direct.mean.every(Number.isFinite));
});

test("parameter transform round-trips", () => {
  const z = fromParams(EXAMPLE_TRUTH);
  const back = toParams(z);
  for (const [i, v] of paramVector(EXAMPLE_TRUTH).entries()) assert.ok(Math.abs(paramVector(back)[i]! - v) < 1e-12);
  assert.equal(logPrior(Float64Array.from([0.1, -1, 0, 0, 0, 0, 0])), -Infinity); // P > 1 is impossible
});

test("Allen recursive regression recovers its coefficients from noise-free data", () => {
  const T = 300;
  const out = Float64Array.from({ length: T }, (_, t) => 50 + 40 * Math.sin(t / 7) + 10 * Math.cos(t / 3));
  const inn = new Float64Array(T);
  inn[0] = 20;
  for (let t = 1; t < T; t++) inn[t] = 0.12 * out[t]! + 0.8 * inn[t - 1]!;
  assert.ok(Math.abs(allenRecursive(inn, out) - 0.12 / 0.2) < 1e-9);
});

test("the full fit recovers the example's planted truth inside its 90 % intervals, and forecasts are calibrated", () => {
  const s = validateScenario(exampleScenario());
  const fr = runFit(s, { chains: 4, warmup: 1000, draws: 1000, seed: 3 }, 0.2);
  const tv = paramVector(EXAMPLE_TRUTH);
  fr.fit.summary.forEach((row, i) => {
    assert.ok(tv[i]! >= row.lo && tv[i]! <= row.hi, `${row.name}: ${tv[i]} not in ${row.lo}..${row.hi}`);
  });
  assert.ok(fr.holdout && fr.holdout.cover90 > 0.8 && fr.holdout.cover90 < 0.98, `coverage ${fr.holdout?.cover90}`);
  for (const r of fr.fit.mcmc.rhat) assert.ok(r < 1.1, `rhat ${r}`);
  assert.ok(dataOf(s, 0).tFit === s.outdoor.length);
});
