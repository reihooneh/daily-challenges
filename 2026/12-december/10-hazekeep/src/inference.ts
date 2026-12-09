// Bayesian calibration of a home from its sensor log.
//
// Seven unknowns (penetration, air exchange, deposition, interzonal mixing,
// purifier derating, sensor noise, process noise) are sampled from their posterior
// with the Adaptive Metropolis algorithm (Haario, Saksman & Tamminen 2001,
// Bernoulli 7:223), its proposal scale tuned towards 23 % acceptance during warm-up
// (Andrieu & Thoms 2008, Stat. Comput. 18:343, Algorithm 4) and frozen afterwards so
// the kept draws come from a genuine Markov chain. Convergence is judged with split
// R̂ and the multi-chain effective sample size of Gelman et al. (BDA3, §11.4–11.5).

import { kalman, type SensorSeries } from "./kalman.js";
import { PARAM_NAMES, StepCache, infiltrationFactors, type House, type Params } from "./model.js";
import { cholesky, zeros, type Mat } from "./linalg.js";
import { bfgs, laplaceCovariance } from "./optim.js";
import { Rng, logit, mean, quantile, sigmoid, variance } from "./rng.js";

export const D = PARAM_NAMES.length;

// ---- priors -----------------------------------------------------------------
// P ~ Beta(6, 1.5): reviews put PM2.5 penetration at 0.6–1 (Chen & Zhao 2011, Atmos. Env. 45:275).
// a ~ LogNormal(ln 0.5, 0.7): US homes' median air exchange ≈ 0.5 /h (Murray & Burmaster 1995, Risk Anal. 15:459).
// k ~ LogNormal(ln 0.2, 0.5): PM2.5 deposition ≈ 0.1–0.4 /h (Riley et al. 2002; Lai & Nazaroff 2000).
// m ~ LogNormal(0, 0.7): the user's guess of air swapped between rooms is rough.
// η ~ Beta(8, 2): purifiers in real rooms deliver somewhat less than the rated CADR.
// σ ~ LogNormal(ln 1.5, 0.7) µg/m³ and q ~ LogNormal(0, 1) µg/m³/√h.

function logBetaPdf(x: number, a: number, b: number): number {
  return (a - 1) * Math.log(x) + (b - 1) * Math.log1p(-x) - logBetaFn(a, b);
}

function logBetaFn(a: number, b: number): number {
  return lgamma(a) + lgamma(b) - lgamma(a + b);
}

/** Lanczos approximation to ln Γ(x) (Numerical Recipes, 3rd ed., §6.1). */
export function lgamma(x: number): number {
  const g = [57.1562356658629235, -59.5979603554754912, 14.1360979747417471, -0.491913816097620199,
    0.339946499848118887e-4, 0.465236289270485756e-4, -0.983744753048795646e-4, 0.158088703224912494e-3,
    -0.210264441724104883e-3, 0.217439618115212643e-3, -0.164318106536763890e-3, 0.844182239838527433e-4,
    -0.261908384015814087e-4, 0.368991826595316234e-5];
  let y = x;
  const tmp = x + 5.24218750000000000;
  const t2 = (x + 0.5) * Math.log(tmp) - tmp;
  let ser = 0.999999999999997092;
  for (const c of g) ser += c / ++y;
  return t2 + Math.log(2.5066282746310005 * ser / x);
}

function logNormalPdfLog(z: number, mu: number, s: number): number {
  // density of log(X) when X ~ LogNormal(mu, s): just the normal density on z = log x
  return -0.5 * ((z - mu) / s) ** 2 - Math.log(s) - 0.5 * Math.log(2 * Math.PI);
}

interface PriorSpec {
  readonly kind: "beta" | "lognormal";
  readonly p1: number;
  readonly p2: number;
}

export const PRIORS: readonly PriorSpec[] = [
  { kind: "beta", p1: 6, p2: 1.5 },
  { kind: "lognormal", p1: Math.log(0.5), p2: 0.7 },
  { kind: "lognormal", p1: Math.log(0.2), p2: 0.5 },
  { kind: "lognormal", p1: 0, p2: 0.7 },
  { kind: "beta", p1: 8, p2: 2 },
  { kind: "lognormal", p1: Math.log(1.5), p2: 0.7 },
  { kind: "lognormal", p1: 0, p2: 1 },
];

// Sampling coordinates. The log only pins down the infiltration factor P·a/(a+k) and
// the total loss rate a+k well; P and the split between a and k slide along a ridge.
// In raw (logit P, log a, log k) that ridge is curved, which random-walk samplers
// cross very slowly. With w = a/(a+k) and λ = a+k the identified factor is P·w, so
// in (log P, log w, log λ) the ridge is a straight line that an adaptive Gaussian
// proposal follows easily.
//   z = [log P, log w, log λ, log m, logit η, log σ, log q],  with log P < 0, log w < 0.

/** Sampling vector z → physical parameters. */
export function toParams(z: ArrayLike<number>): Params {
  const P = Math.exp(z[0]!), w = Math.exp(z[1]!), lam = Math.exp(z[2]!);
  return { P, a: w * lam, k: (1 - w) * lam, m: Math.exp(z[3]!), eta: sigmoid(z[4]!), sigma: Math.exp(z[5]!), q: Math.exp(z[6]!) };
}

export function fromParams(p: Params): Float64Array {
  const lam = p.a + p.k;
  return Float64Array.from([Math.log(p.P), Math.log(p.a / lam), Math.log(lam), Math.log(p.m), logit(p.eta), Math.log(p.sigma), Math.log(p.q)]);
}

export function paramVector(p: Params): number[] {
  return [p.P, p.a, p.k, p.m, p.eta, p.sigma, p.q];
}

/**
 * Log prior density in the sampling coordinates, Jacobians included:
 *   P = e^{z0}:            + log P
 *   (log w, log λ) → (a,k): |∂(a,k)/∂(log w, log λ)| = a·λ, and the log-normal
 *                           densities in a and k bring 1/(a·k), so the net is + log λ − log k
 *   η = sigmoid(z4):       + log η + log(1 − η)
 */
export function logPrior(z: ArrayLike<number>): number {
  for (let i = 0; i < D; i++) if (!Number.isFinite(z[i]!) || Math.abs(z[i]!) > 30) return -Infinity;
  if (z[0]! >= 0 || z[1]! >= 0) return -Infinity;
  const p = toParams(z);
  if (!(p.k > 0) || !(p.eta > 0 && p.eta < 1)) return -Infinity;
  const pr = PRIORS;
  const lam = p.a + p.k;
  let lp = logBetaPdf(p.P, pr[0]!.p1, pr[0]!.p2) + Math.log(p.P);
  lp += logNormalPdfLog(Math.log(p.a), pr[1]!.p1, pr[1]!.p2) + logNormalPdfLog(Math.log(p.k), pr[2]!.p1, pr[2]!.p2) + Math.log(lam) - Math.log(p.k);
  lp += logNormalPdfLog(z[3]!, pr[3]!.p1, pr[3]!.p2);
  lp += logBetaPdf(p.eta, pr[4]!.p1, pr[4]!.p2) + Math.log(p.eta) + Math.log1p(-p.eta);
  lp += logNormalPdfLog(z[5]!, pr[5]!.p1, pr[5]!.p2) + logNormalPdfLog(z[6]!, pr[6]!.p1, pr[6]!.p2);
  return lp;
}

/** Gamma(α,1) sampler (Marsaglia & Tsang 2000) for Beta prior draws. */
function gammaDraw(rng: Rng, alpha: number): number {
  if (alpha < 1) return gammaDraw(rng, alpha + 1) * rng.uniform() ** (1 / alpha);
  const d = alpha - 1 / 3, c = 1 / Math.sqrt(9 * d);
  for (;;) {
    let x: number, v: number;
    do { x = rng.normal(); v = 1 + c * x; } while (v <= 0);
    v = v * v * v;
    const u = rng.uniform();
    if (Math.log(u) < 0.5 * x * x + d - d * v + d * Math.log(v)) return d * v;
  }
}

export function samplePrior(rng: Rng): Float64Array {
  const beta = (pr: PriorSpec): number => {
    const g1 = gammaDraw(rng, pr.p1), g2 = gammaDraw(rng, pr.p2);
    return Math.min(1 - 1e-9, Math.max(1e-9, g1 / (g1 + g2)));
  };
  const ln = (pr: PriorSpec): number => Math.exp(pr.p1 + pr.p2 * rng.normal());
  const P = PRIORS;
  return fromParams({ P: beta(P[0]!), a: ln(P[1]!), k: ln(P[2]!), m: ln(P[3]!), eta: beta(P[4]!), sigma: ln(P[5]!), q: ln(P[6]!) });
}

// ---- the posterior ----------------------------------------------------------

export interface Data {
  readonly house: House;
  readonly dt: number;
  readonly outdoor: Float64Array;
  readonly sensors: readonly SensorSeries[];
  readonly cadrAt: (t: number) => ArrayLike<number>;
  /** Fit on steps < tFit; later steps are held out for checking. */
  readonly tFit: number;
}

export function logPosterior(z: ArrayLike<number>, data: Data): number {
  const lp = logPrior(z);
  if (!Number.isFinite(lp)) return -Infinity;
  const p = toParams(z);
  try {
    const cache = new StepCache(data.house, p, data.dt, true);
    const r = kalman(data.house, p, data.dt, data.outdoor, data.sensors, data.cadrAt, { updateUntil: data.tFit }, cache);
    return lp + r.loglik;
  } catch {
    return -Infinity;
  }
}

export interface McmcOptions {
  readonly chains: number;
  readonly warmup: number;
  readonly draws: number;
  readonly seed: number;
  readonly deadlineMs?: number;
  /** Starting proposal covariance (d×d, row-major), e.g. from a Laplace approximation. */
  readonly initCov?: Float64Array;
}

export interface McmcResult {
  /** draws[chain][iteration] = unconstrained vector */
  readonly draws: Float64Array[][];
  readonly acceptance: number[];
  readonly rhat: number[];
  readonly ess: number[];
  readonly evaluations: number;
  readonly truncated: boolean;
}

/** Adaptive Metropolis on any log density (exported for tests on known targets). */
export function adaptiveMetropolis(
  logp: (z: Float64Array) => number, inits: Float64Array[], opts: McmcOptions,
): McmcResult {
  const d = inits[0]!.length;
  const rng = new Rng(opts.seed);
  const draws: Float64Array[][] = [];
  const acceptance: number[] = [];
  let evaluations = 0;
  let truncated = false;
  const t0 = Date.now();
  const sd = (2.38 * 2.38) / d;

  for (let c = 0; c < opts.chains; c++) {
    let x = Float64Array.from(inits[c % inits.length]!);
    let lx = logp(x); evaluations++;
    // running mean and covariance of the warm-up history (Welford)
    const mu = Float64Array.from(x);
    const cov = new Float64Array(d * d);
    if (opts.initCov) cov.set(opts.initCov);
    else for (let i = 0; i < d; i++) cov[i * d + i] = 0.01;
    let logScale = 0;
    // The starting covariance counts as this many pseudo-draws of history.
    let nHist = opts.initCov ? 50 : 1;
    let L: Mat | null = null;
    const kept: Float64Array[] = [];
    let acc = 0;
    const total = opts.warmup + opts.draws;
    for (let it = 0; it < total; it++) {
      if (opts.deadlineMs !== undefined && Date.now() - t0 > opts.deadlineMs) { truncated = true; break; }
      const warm = it < opts.warmup;
      if (warm || L === null) {
        if (it % 25 === 0 || L === null) {
          const S = zeros(d, d);
          const f = Math.exp(logScale) * sd;
          for (let i = 0; i < d * d; i++) S.d[i] = f * cov[i]!;
          for (let i = 0; i < d; i++) S.d[i * d + i]! += f * 1e-6;
          L = cholesky(S) ?? L;
          if (L === null) {
            L = zeros(d, d);
            for (let i = 0; i < d; i++) L.d[i * d + i] = 0.1;
          }
        }
      }
      const e = new Float64Array(d);
      for (let i = 0; i < d; i++) e[i] = rng.normal();
      const y = new Float64Array(d);
      for (let i = 0; i < d; i++) {
        let s = x[i]!;
        for (let j = 0; j <= i; j++) s += L.d[i * d + j]! * e[j]!;
        y[i] = s;
      }
      const ly = logp(y); evaluations++;
      const logA = ly - lx;
      const accepted = Number.isFinite(ly) && Math.log(rng.uniform()) < logA;
      if (accepted) { x = y; lx = ly; }
      if (warm) {
        const alpha = Number.isFinite(logA) ? Math.min(1, Math.exp(logA)) : 0;
        logScale += (alpha - 0.234) / Math.sqrt(it + 1);
        nHist++;
        const w = 1 / nHist;
        const delta = new Float64Array(d);
        for (let i = 0; i < d; i++) { delta[i] = x[i]! - mu[i]!; mu[i]! += w * delta[i]!; }
        for (let i = 0; i < d; i++) {
          for (let j = 0; j < d; j++) {
            cov[i * d + j] = (1 - w) * cov[i * d + j]! + w * (1 - w) * delta[i]! * delta[j]!;
          }
        }
        if (it === opts.warmup - 1) L = null; // rebuild once with the final warm-up covariance
      } else {
        if (accepted) acc++;
        kept.push(Float64Array.from(x));
      }
    }
    draws.push(kept);
    acceptance.push(kept.length ? acc / kept.length : 0);
  }
  const usable = draws.every((ch) => ch.length >= 8);
  const rhat: number[] = [];
  const ess: number[] = [];
  for (let i = 0; i < d; i++) {
    if (!usable) { rhat.push(NaN); ess.push(NaN); continue; }
    const chains = draws.map((ch) => Float64Array.from(ch, (v) => v[i]!));
    rhat.push(splitRhat(chains));
    ess.push(effectiveSampleSize(chains));
  }
  return { draws, acceptance, rhat, ess, evaluations, truncated };
}

/** Split R̂ (BDA3 §11.4): each chain is halved, then between/within variances are compared. */
export function splitRhat(chains: readonly Float64Array[]): number {
  const halves: Float64Array[] = [];
  for (const c of chains) {
    const h = Math.floor(c.length / 2);
    halves.push(c.subarray(0, h), c.subarray(c.length - h));
  }
  const n = halves[0]!.length;
  const means = halves.map((h) => mean(h));
  const W = mean(halves.map((h) => variance(h)));
  const B = n * variance(means);
  const varPlus = ((n - 1) / n) * W + B / n;
  if (W === 0) return varPlus === 0 ? 1 : Infinity;
  return Math.sqrt(varPlus / W);
}

/** Multi-chain ESS with Geyer's initial monotone sequence (BDA3 §11.5). */
export function effectiveSampleSize(chains: readonly Float64Array[]): number {
  const M = chains.length;
  const N = Math.min(...chains.map((c) => c.length));
  const means = chains.map((c) => mean(c.subarray(0, N)));
  const vars = chains.map((c) => variance(c.subarray(0, N)));
  const W = mean(vars);
  const B = M > 1 ? N * variance(means) : 0;
  const varPlus = ((N - 1) / N) * W + B / N;
  if (!(varPlus > 0)) return M * N;
  const rho = (lag: number): number => {
    let s = 0;
    for (let c = 0; c < M; c++) {
      const x = chains[c]!, m = means[c]!;
      let acc = 0;
      for (let t = 0; t + lag < N; t++) acc += (x[t]! - m) * (x[t + lag]! - m);
      s += acc / N;
    }
    return 1 - (W - s / M) / varPlus;
  };
  let tau = -1;
  let prev = Infinity;
  for (let k = 0; 2 * k + 1 < N; k++) {
    let pk = rho(2 * k) + rho(2 * k + 1);
    if (pk < 0) break;
    if (pk > prev) pk = prev; // monotone
    prev = pk;
    tau += 2 * pk;
  }
  return (M * N) / Math.max(tau, 1 / Math.log10(Math.max(10, M * N)));
}

// ---- fitting a scenario -------------------------------------------------------

export interface Fit {
  readonly mcmc: McmcResult;
  /** Pooled kept draws as physical parameters. */
  readonly samples: Params[];
  readonly summary: { name: string; median: number; lo: number; hi: number; contraction: number }[];
  readonly mapZ: Float64Array;
  /** Did the quasi-Newton runs from different starts agree on one mode? */
  readonly modesAgree: boolean;
  readonly laplaceOk: boolean;
}

export function fitHouse(data: Data, opts: McmcOptions): Fit {
  const rng = new Rng(opts.seed ^ 0x5bd1e995);
  const negLogP = (z: Float64Array): number => -logPosterior(z, data);
  // 1. Many prior draws; quasi-Newton from the three best finds the posterior mode.
  const pool: { z: Float64Array; lp: number }[] = [];
  for (let i = 0; i < 48; i++) {
    const z = samplePrior(rng);
    pool.push({ z, lp: logPosterior(z, data) });
  }
  pool.sort((x, y) => y.lp - x.lp);
  const runs = pool.slice(0, 3).filter((p) => Number.isFinite(p.lp)).map((p) => bfgs(negLogP, p.z, 120));
  if (runs.length === 0) throw new Error("the log has no finite likelihood anywhere in the prior: check the readings");
  runs.sort((x, y) => x.fx - y.fx);
  const mode = runs[0]!.x;
  const modesAgree = runs.every((r) => r.fx - runs[0]!.fx < 2);
  // 2. Laplace covariance shapes the first proposal and spreads the chain starts.
  const lap = laplaceCovariance(negLogP, mode);
  const Lc = cholesky(lap.cov);
  const inits: Float64Array[] = [];
  for (let c = 0; c < opts.chains; c++) {
    const e = Array.from({ length: D }, () => 1.5 * rng.normal());
    const z = Float64Array.from(mode);
    if (Lc) for (let i = 0; i < D; i++) for (let j = 0; j <= i; j++) z[i]! += Lc.d[i * D + j]! * e[j]!;
    inits.push(Number.isFinite(logPosterior(z, data)) ? z : Float64Array.from(mode));
  }
  // 3. Adaptive Metropolis from there.
  const mcmc = adaptiveMetropolis((z) => logPosterior(z, data), inits, { ...opts, initCov: lap.cov.d });
  const flat = mcmc.draws.flat();
  if (flat.length === 0) throw new Error("the sampler ran out of time before keeping any draws");
  const samples = flat.map((z) => toParams(z));
  const prior = priorMoments(4000, opts.seed + 7);
  const summary = PARAM_NAMES.map((name, i) => {
    const xs = samples.map((s) => paramVector(s)[i]!);
    return {
      name,
      median: quantile(xs, 0.5),
      lo: quantile(xs, 0.05),
      hi: quantile(xs, 0.95),
      contraction: 1 - variance(xs) / prior.variance[i]!,
    };
  });
  return { mcmc, samples, summary, mapZ: mode, modesAgree, laplaceOk: lap.ok };
}

/** Prior means and variances on the natural scale, by Monte Carlo (for posterior contraction). */
export function priorMoments(n: number, seed: number): { mean: number[]; variance: number[] } {
  const rng = new Rng(seed);
  const cols: number[][] = PARAM_NAMES.map(() => []);
  for (let i = 0; i < n; i++) {
    const v = paramVector(toParams(samplePrior(rng)));
    v.forEach((x, k) => cols[k]!.push(x));
  }
  return { mean: cols.map((c) => mean(c)), variance: cols.map((c) => variance(c)) };
}

/** Thin pooled draws to n evenly spaced ones (deterministic). */
export function thin<T>(xs: readonly T[], n: number): T[] {
  if (xs.length <= n) return xs.slice();
  const out: T[] = [];
  for (let i = 0; i < n; i++) out.push(xs[Math.floor(((i + 0.5) * xs.length) / n)]!);
  return out;
}

/** Posterior distribution of each room's infiltration factor with no purifiers running. */
export function infiltrationPosterior(house: House, samples: readonly Params[]): { median: number; lo: number; hi: number }[] {
  const n = house.zones.length;
  const zero = new Float64Array(n);
  const cols: number[][] = Array.from({ length: n }, () => []);
  for (const p of samples) infiltrationFactors(house, p, zero).forEach((f, i) => cols[i]!.push(f));
  return cols.map((c) => ({ median: quantile(c, 0.5), lo: quantile(c, 0.05), hi: quantile(c, 0.95) }));
}

/**
 * Held-out check: filter through the fitted part, then forecast the rest without
 * looking, and count how often the held-out readings land inside the 50 % and 90 %
 * predictive intervals (a well-calibrated model gets about 50 % and 90 %).
 */
export function holdoutCoverage(data: Data, samples: readonly Params[], seed: number): { n: number; cover50: number; cover90: number; mae: number } {
  const rng = new Rng(seed);
  const T = data.outdoor.length;
  const draws = thin(samples, 60);
  const sims: number[][][] = data.sensors.map(() => Array.from({ length: T }, () => [] as number[]));
  const medians: number[][][] = data.sensors.map(() => Array.from({ length: T }, () => [] as number[]));
  for (const p of draws) {
    const r = kalman(data.house, p, data.dt, data.outdoor, data.sensors, data.cadrAt, { updateUntil: data.tFit, record: true });
    for (let s = 0; s < data.sensors.length; s++) {
      for (let t = data.tFit; t < T; t++) {
        const m = r.predMean[s]![t]!, v = r.predVar[s]![t]!;
        for (let k = 0; k < 5; k++) sims[s]![t]!.push(m + Math.sqrt(v) * rng.normal());
        medians[s]![t]!.push(m);
      }
    }
  }
  let n = 0, c50 = 0, c90 = 0, ae = 0;
  for (let s = 0; s < data.sensors.length; s++) {
    for (let t = data.tFit; t < T; t++) {
      const y = data.sensors[s]!.pm25[t]!;
      if (!Number.isFinite(y)) continue;
      const xs = sims[s]![t]!;
      n++;
      if (y >= quantile(xs, 0.25) && y <= quantile(xs, 0.75)) c50++;
      if (y >= quantile(xs, 0.05) && y <= quantile(xs, 0.95)) c90++;
      ae += Math.abs(y - quantile(medians[s]![t]!, 0.5));
    }
  }
  return { n, cover50: n ? c50 / n : NaN, cover90: n ? c90 / n : NaN, mae: n ? ae / n : NaN };
}

/**
 * The common baseline: the recursive indoor/outdoor regression of Allen et al. (2003,
 * Environ. Sci. Technol. 37:3484): C_in,t = a1·C_out,t + a2·C_in,t−1, F_inf = a1/(1 − a2).
 * It needs one sensor and assumes the room is a single well-mixed box with no purifier.
 */
export function allenRecursive(indoor: Float64Array, outdoor: Float64Array, tEnd = indoor.length): number {
  let sxx = 0, sxy = 0, syy = 0, sxz = 0, syz = 0;
  for (let t = 1; t < tEnd; t++) {
    const z = indoor[t]!, x = outdoor[t]!, y = indoor[t - 1]!;
    if (!Number.isFinite(z) || !Number.isFinite(x) || !Number.isFinite(y)) continue;
    sxx += x * x; sxy += x * y; syy += y * y; sxz += x * z; syz += y * z;
  }
  const det = sxx * syy - sxy * sxy;
  if (Math.abs(det) < 1e-12) return NaN;
  const a1 = (sxz * syy - syz * sxy) / det;
  const a2 = (syz * sxx - sxz * sxy) / det;
  return a2 < 1 ? a1 / (1 - a2) : NaN;
}
