// Inference: robust Levenberg-Marquardt (Student-t via IRLS) from Latin-hypercube starts,
// a Laplace approximation with an autocorrelation-corrected likelihood, and importance
// sampling to turn it into honest posterior draws, each carrying its own simulated pile.
import { Rng } from './rng.js';
import { Pile, Grid } from './pile.js';
import { PARAM_NAMES, LOG_PARAMS } from './input.js';
import { cholesky, cholSolve, spdInverse, logDetChol } from './linalg.js';
import { lgamma, weightedQuantiles } from './stats.js';

// ---- generic pieces -------------------------------------------------------------------

/** Student-t negative log-likelihood (without constants) of residuals r. */
export function tObjective(r, sigma, nu) {
  let s = 0;
  const c = nu * sigma * sigma;
  for (const v of r) s += Math.log1p((v * v) / c);
  return ((nu + 1) / 2) * s;
}

/**
 * Levenberg-Marquardt for robust (Student-t) least squares, by iteratively reweighted
 * least squares (Lange, Little & Taylor 1989). resid(theta) -> Float64Array of
 * observed minus predicted. theta is kept inside [lower, upper].
 */
export function levenbergMarquardt(resid, theta0, o) {
  const { sigma, nu, lower, upper } = o;
  const maxIter = o.maxIter ?? 25, h = o.h ?? 1e-3, tol = o.tol ?? 1e-7;
  const d = theta0.length;
  const clamp = (th) => th.map((v, j) => Math.min(upper[j], Math.max(lower[j], v)));
  let theta = clamp(theta0);
  let r = resid(theta);
  let f = tObjective(r, sigma, nu);
  let lambda = 1e-2, evals = 1, iters = 0;
  let J = null;
  const jacobian = (th, r0) => {
    const cols = [];
    for (let j = 0; j < d; j++) {
      const t2 = th.slice();
      const step = t2[j] + h > upper[j] ? -h : h;
      t2[j] += step;
      const r2 = resid(t2); evals++;
      cols.push(Float64Array.from(r2, (v, i) => (v - r0[i]) / step));
    }
    return cols; // cols[j][i] = d r_i / d theta_j
  };
  for (; iters < maxIter; iters++) {
    if (o.deadline && Date.now() > o.deadline) throw new Error('time limit reached while fitting');
    J = jacobian(theta, r);
    const w = Float64Array.from(r, (v) => (nu + 1) / (nu + (v * v) / (sigma * sigma)));
    const A = Array.from({ length: d }, () => new Array(d).fill(0));
    const g = new Array(d).fill(0);
    for (let i = 0; i < r.length; i++) {
      for (let a = 0; a < d; a++) {
        const wa = w[i] * J[a][i];
        g[a] += wa * r[i];
        for (let b = 0; b <= a; b++) A[a][b] += wa * J[b][i];
      }
    }
    for (let a = 0; a < d; a++) for (let b = 0; b < a; b++) A[b][a] = A[a][b];
    let improved = false;
    for (let tries = 0; tries < 8 && !improved; tries++) {
      const M = A.map((row, a) => row.map((v, b) => v + (a === b ? lambda * (A[a][a] + 1e-9) : 0)));
      const L = cholesky(M);
      if (!L) { lambda *= 4; continue; }
      const step = cholSolve(L, g.map((v) => -v));
      const cand = clamp(theta.map((v, j) => v + step[j]));
      const rc = resid(cand); evals++;
      const fc = tObjective(rc, sigma, nu);
      if (fc < f) {
        const rel = (f - fc) / (1 + Math.abs(f));
        theta = cand; r = rc; f = fc; lambda = Math.max(1e-7, lambda / 3); improved = true;
        if (rel < tol) { iters++; return { theta, r, J: jacobian(theta, r), f, iters, evals, converged: true }; }
      } else lambda *= 4;
    }
    if (!improved) return { theta, r, J: jacobian(theta, r), f, iters, evals, converged: true }; // at a (local) minimum
  }
  return { theta, r, J: jacobian(theta, r), f, iters, evals, converged: false };
}

/** log density of a multivariate Student-t with location mu, Cholesky factor L of scale. */
function mvtLogPdf(x, mu, L, df) {
  const d = x.length;
  const diff = x.map((v, i) => v - mu[i]);
  const z = new Array(d);
  for (let i = 0; i < d; i++) { let s = diff[i]; for (let k = 0; k < i; k++) s -= L[i][k] * z[k]; z[i] = s / L[i][i]; }
  const q = z.reduce((s, v) => s + v * v, 0);
  return lgamma((df + d) / 2) - lgamma(df / 2) - (d / 2) * Math.log(df * Math.PI) - 0.5 * logDetChol(L)
    - ((df + d) / 2) * Math.log1p(q / df);
}

/**
 * Importance sampling from a multivariate-t proposal centred on the Laplace approximation,
 * with truncated weights (Ionides 2008: cap at mean weight * sqrt(m)).
 * logTarget(theta) -> { lp, extra }. Returns draws, normalised weights and the ESS.
 */
export function importanceSample(logTarget, mean, cov, m, rng, o = {}) {
  const df = o.df ?? 5, inflate = o.inflate ?? 1.3;
  const d = mean.length;
  const L = cholesky(cov.map((r) => r.map((v) => v * inflate * inflate)));
  if (!L) throw new Error('proposal covariance is not positive definite');
  const thetas = [], lw = new Float64Array(m), extras = [];
  for (let s = 0; s < m; s++) {
    if (o.deadline && Date.now() > o.deadline) throw new Error('time limit reached while sampling');
    const z = Array.from({ length: d }, () => rng.normal());
    let chi = 0; for (let k = 0; k < df; k++) { const g = rng.normal(); chi += g * g; }
    const sc = Math.sqrt(df / chi);
    const th = mean.map((mu, i) => { let v = 0; for (let k = 0; k <= i; k++) v += L[i][k] * z[k]; return mu + v * sc; });
    const { lp, extra } = logTarget(th);
    thetas.push(th); extras.push(extra);
    lw[s] = lp - mvtLogPdf(th, mean, L, df);
  }
  let mx = -Infinity; for (const v of lw) if (v > mx) mx = v;
  const w = Float64Array.from(lw, (v) => (Number.isFinite(v) ? Math.exp(v - mx) : 0));
  let sum = w.reduce((a, b) => a + b, 0);
  if (!(sum > 0)) throw new Error('every importance sample had zero posterior weight');
  const cap = (sum / m) * Math.sqrt(m);
  for (let i = 0; i < m; i++) if (w[i] > cap) w[i] = cap;
  sum = w.reduce((a, b) => a + b, 0);
  for (let i = 0; i < m; i++) w[i] /= sum;
  const essv = 1 / w.reduce((a, b) => a + b * b, 0);
  return { thetas, weights: w, extras, ess: essv };
}

/** Latin hypercube sample of n points in the box [lower, upper]. */
export function latinHypercube(n, lower, upper, rng) {
  const d = lower.length;
  const perms = Array.from({ length: d }, () => rng.shuffle(Array.from({ length: n }, (_, i) => i)));
  return Array.from({ length: n }, (_, i) => lower.map((lo, j) => lo + ((perms[j][i] + rng.next()) / n) * (upper[j] - lo)));
}

// ---- windrow-specific -----------------------------------------------------------------

const logit = (p) => Math.log(p / (1 - p));
const expit = (x) => 1 / (1 + Math.exp(-x));

export function toTheta(params) {
  return PARAM_NAMES.map((nm) => (LOG_PARAMS.has(nm) ? Math.log(params[nm]) : logit(params[nm])));
}

export function fromTheta(theta) {
  const out = {};
  PARAM_NAMES.forEach((nm, j) => { out[nm] = LOG_PARAMS.has(nm) ? Math.exp(theta[j]) : expit(theta[j]); });
  return out;
}

/** Applies turns that fall in [t, t+dt) and advances one step. */
export function advancePile(p, turns, dtH, rng) {
  const t0 = p.t;
  for (const tt of turns) if (tt >= t0 - 1e-9 && tt < t0 + dtH - 1e-9) p.turn(rng);
  p.step(dtH, rng && rng.vigour !== false ? rng : null);
}

export function mergeTurns(a, b) {
  const all = [...a, ...b].sort((x, y) => x - y);
  const out = [];
  for (const t of all) if (!out.length || t - out[out.length - 1] > 0.5) out.push(t);
  return out;
}

/**
 * Deterministic replay of the history for one parameter set: vigour fixed at 1, so the
 * fit explains the log with the four physical parameters alone. Turns still shuffle
 * parcels (with the given seed) so each replay carries a parcel history.
 */
export function replay(model, grid, params, turns, steps, dtH, probeCells, seed) {
  const pile = new Pile(model, params, grid);
  const shuffler = new Rng(seed);
  shuffler.vigour = false;
  const np = probeCells.length;
  const pred = new Float64Array(steps * np);
  for (let k = 0; k < steps; k++) {
    advancePile(pile, turns, dtH, shuffler);
    for (let j = 0; j < np; j++) pred[k * np + j] = pile.T[probeCells[j]];
  }
  return { pile, pred };
}

function lag1(resByProbe) {
  let num = 0, den = 0;
  for (const seq of resByProbe) {
    for (let i = 0; i < seq.length; i++) { den += seq[i] * seq[i]; if (i > 0) num += seq[i] * seq[i - 1]; }
  }
  return den > 0 ? num / den : 0;
}

function mad(r) {
  const a = Float64Array.from(r).sort();
  const med = a[a.length >> 1];
  const dev = Float64Array.from(a, (v) => Math.abs(v - med)).sort();
  return dev[dev.length >> 1];
}

/**
 * Fits the four pile parameters to a probe log and returns weighted posterior draws.
 */
export function fitPile(model, log, opts = {}) {
  const dtH = opts.dtH ?? 1;
  const rng = new Rng(opts.seed ?? model.fit.seed);
  const grid = new Grid(model.pile);
  const probeCells = model.probes.map((pr) => {
    const k = grid.nearest(pr.x, pr.y);
    if (k < 0) throw new Error(`probe ${pr.name} at (${pr.x}, ${pr.y}) is outside the pile`);
    return k;
  });
  if (log.readings.length < 6) throw new Error('need at least 6 probe readings to fit the pile');
  const turns = mergeTurns(model.turns.filter((t) => t <= log.readings[log.readings.length - 1].t), log.turns);
  const lastT = Math.max(log.readings[log.readings.length - 1].t, turns.length ? turns[turns.length - 1] + dtH : 0, dtH);
  const steps = Math.ceil(lastT / dtH - 1e-9);
  const samples = opts.samples ?? model.fit.samples;
  const starts = opts.starts ?? model.fit.starts;
  const work = (samples + starts + 120) * steps * grid.n;
  const budget = opts.maxWork ?? 3e9;
  if (work > budget) throw new Error(`fit would need about ${work.toExponential(2)} cell-updates (limit ${budget.toExponential(1)}); use fewer samples or a coarser pile.cell`);
  const np = probeCells.length;
  const obsIdx = Int32Array.from(log.readings, (r) => Math.min(steps - 1, Math.max(0, Math.round(r.t / dtH) - 1)) * np + r.probe);
  const obs = Float64Array.from(log.readings, (r) => r.temp);
  const { obsSd, nu } = model.fit;
  const lower = PARAM_NAMES.map((nm) => toTheta({ ...defaults(), [nm]: model.prior[nm][0] })[PARAM_NAMES.indexOf(nm)]);
  const upper = PARAM_NAMES.map((nm) => toTheta({ ...defaults(), [nm]: model.prior[nm][1] })[PARAM_NAMES.indexOf(nm)]);
  const seedFor = (i) => (model.fit.seed * 7919 + i * 104729) >>> 0;
  let simCount = 0;
  const run = (theta, i = 0) => { simCount++; return replay(model, grid, fromTheta(theta), turns, steps, dtH, probeCells, seedFor(i)); };
  const residOf = (pred) => Float64Array.from(obs, (o, i) => o - pred[obsIdx[i]]);
  const resid = (theta) => residOf(run(theta).pred);
  // 1. multi-start: Latin hypercube over the prior box, LM from the best few
  const cands = latinHypercube(starts, lower, upper, rng).map((th) => ({ th, f: tObjective(resid(th), obsSd, nu) }));
  cands.sort((a, b) => a.f - b.f);
  let best = null, lmIters = 0;
  for (const c of cands.slice(0, opts.lmStarts ?? 2)) {
    const res = levenbergMarquardt(resid, c.th, { sigma: obsSd, nu, lower, upper, deadline: opts.deadline });
    lmIters += res.iters;
    if (!best || res.f < best.f) best = res;
  }
  // 2. residual diagnostics: scale and lag-1 autocorrelation (per probe, in time order)
  const r = best.r;
  const sigmaHat = Math.max(obsSd, 1.4826 * mad(r));
  const perProbe = model.probes.map(() => []);
  log.readings.forEach((rd, i) => perProbe[rd.probe].push(r[i]));
  const rho = Math.max(0, Math.min(0.97, lag1(perProbe)));
  const kappa = Math.max(0.02, (1 - rho) / (1 + rho));
  // 3. Laplace: expected Fisher information of the t likelihood, scaled by kappa, plus a
  //    weak Gaussian stand-in for the uniform prior box so the matrix is always invertible
  const d = PARAM_NAMES.length;
  const info = (kappa * (nu + 1)) / ((nu + 3) * sigmaHat * sigmaHat);
  const H = Array.from({ length: d }, (_, a) => Array.from({ length: d }, (_, b) => {
    let s = 0; for (let i = 0; i < r.length; i++) s += best.J[a][i] * best.J[b][i];
    return info * s + (a === b ? 12 / (upper[a] - lower[a]) ** 2 : 0);
  }));
  const cov = spdInverse(H);
  // 4. importance sampling against the tempered posterior
  let idx = 0;
  const logTarget = (th) => {
    for (let j = 0; j < d; j++) if (th[j] < lower[j] || th[j] > upper[j]) return { lp: -Infinity, extra: null };
    const sim = run(th, ++idx);
    const ll = -kappa * tObjective(residOf(sim.pred), sigmaHat, nu);
    const j = PARAM_NAMES.indexOf('degradable');
    const p = expit(th[j]);
    return { lp: ll + Math.log(p * (1 - p)), extra: sim };
  };
  const is = importanceSample(logTarget, best.theta, cov, samples, rng, { deadline: opts.deadline });
  const draws = is.thetas.map((th, i) => ({ params: fromTheta(th), weight: is.weights[i], sim: is.extras[i] }))
    .filter((dr) => dr.weight > 0);
  // bands of the model temperature at each probe
  const bands = model.probes.map(() => ({ q05: new Float64Array(steps), q50: new Float64Array(steps), q95: new Float64Array(steps) }));
  const wts = Float64Array.from(draws, (dr) => dr.weight);
  const vals = new Float64Array(draws.length);
  for (let k = 0; k < steps; k++) for (let j = 0; j < np; j++) {
    for (let s = 0; s < draws.length; s++) vals[s] = draws[s].sim.pred[k * np + j];
    const [a, b, c] = weightedQuantiles(vals, wts, [0.05, 0.5, 0.95]);
    bands[j].q05[k] = a; bands[j].q50[k] = b; bands[j].q95[k] = c;
  }
  // The replays hold microbial vigour at 1, so the fitted kmax is really kmax times the
  // average vigour over the record. That average of an Ornstein-Uhlenbeck process over a
  // window T has log-variance s^2 (2 tau / T) [1 - (tau / T)(1 - e^(-T/tau))]; convolving the
  // kmax draws with it turns "the rate that explains this log" into "the pile's typical rate".
  const { vigorSd: vs, vigorTauHours: tau } = model.kinetics;
  const T = steps * dtH;
  const vigourVar = vs * vs * ((2 * tau) / T) * (1 - (tau / T) * (1 - Math.exp(-T / tau)));
  const typicalK = Float64Array.from(draws, (dr) => dr.params.kmax * Math.exp(-Math.sqrt(vigourVar) * rng.normal()));
  const summary = {};
  for (const nm of PARAM_NAMES) {
    const v = nm === 'kmax' ? typicalK : Float64Array.from(draws, (dr) => dr.params[nm]);
    const [q05, q50, q95] = weightedQuantiles(v, wts, [0.05, 0.5, 0.95]);
    summary[nm] = { q05, q50, q95, best: fromTheta(best.theta)[nm] };
  }
  return {
    params: summary, best: fromTheta(best.theta), draws, drawn: samples, ess: is.ess,
    sigmaHat, rho, kappa, cov, vigourSdLog: Math.sqrt(vigourVar), objective: best.f, lmIters, sims: simCount,
    bands, steps, dtH, grid, probeCells, turns, tEnd: steps * dtH, rng,
    rmse: Math.sqrt(r.reduce((s, v) => s + v * v, 0) / r.length),
  };
}

function defaults() { return { kmax: 0.1, vent: 10, dOx: 1e-4, degradable: 0.5 }; }

/** m equally weighted posterior piles (clones), drawn by systematic resampling. */
export function posteriorPiles(fit, m, rng) {
  const w = Float64Array.from(fit.draws, (d) => d.weight);
  const out = [];
  const u0 = rng.next() / m;
  let cum = w[0], i = 0;
  for (let k = 0; k < m; k++) {
    const u = u0 + k / m;
    while (u > cum && i < w.length - 1) { i++; cum += w[i]; }
    out.push(fit.draws[i].sim.pile.clone());
  }
  return out;
}
