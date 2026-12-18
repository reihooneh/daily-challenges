// Bayesian inference from the scheme's alert log.
//  1. Acceptance: logistic regression on distance and night time, sampled
//     exactly by Polya-Gamma data augmentation (Polson, Scott & Windle 2013).
//  2. Arrival times: log-normal regression on route distance where volunteers
//     stood down by the ambulance are right-censored; the censored log times
//     are imputed from truncated normals inside the Gibbs sweep (Chib 1992,
//     "Bayes inference in the Tobit censored regression model").
//  3. Ambulance response: log-normal per zone with a Normal-Inverse-Gamma
//     prior set by empirical Bayes from all zones (partial pooling).
// Convergence: split R-hat and bulk ESS (Vehtari et al. 2021).

import { Rng, quantile, mean, logistic } from './rng.js';
import { rpg1 } from './polyagamma.js';
import { drawGaussianCanonical } from './linalg.js';

export const isNight = (hour) => hour < 7 || hour >= 22;
export const MIN_ROUTE_M = 50;

export const PRIORS = Object.freeze({
  betaSd: [2.5, 2.5, 2.5],
  alphaMean: [6, 1],
  alphaSd: [3, 1],
  sigma2Shape: 2,
  sigma2Rate: 0.1,
});

export function acceptanceData(alerts) {
  const X = [], y = [];
  for (const a of alerts) {
    const night = isNight(a.hour) ? 1 : 0;
    for (const v of a.vols) { X.push([1, v.straightM / 1000, night]); y.push(v.accepted ? 1 : 0); }
  }
  return { X, y };
}

export function arrivalData(alerts) {
  const X = [], y = [], cens = [];
  for (const a of alerts) {
    for (const v of a.vols) {
      if (!v.accepted) continue;
      X.push([1, Math.log(Math.max(v.routeM, MIN_ROUTE_M) / 1000)]);
      if (v.censored) { y.push(Math.log(a.ambulanceS)); cens.push(true); } else { y.push(Math.log(v.arrivalS)); cens.push(false); }
    }
  }
  return { X, y, cens };
}

// Polya-Gamma Gibbs for logistic regression with prior beta ~ N(0, diag(sd^2)).
export function gibbsLogistic(X, y, { iters = 1500, warmup = 500, seed = 1, chain = 0, priorSd = PRIORS.betaSd } = {}) {
  const rng = new Rng(seed, 101, chain);
  const k = priorSd.length, n = X.length;
  let beta = priorSd.map(() => 0.5 * rng.normal());
  const draws = [];
  const kappa = y.map((v) => v - 0.5);
  for (let it = 0; it < iters; it++) {
    const Q = Array.from({ length: k }, (_, i) => Array.from({ length: k }, (_, j) => (i === j ? 1 / (priorSd[i] * priorSd[i]) : 0)));
    const b = new Array(k).fill(0);
    for (let r = 0; r < n; r++) {
      const x = X[r];
      let eta = 0; for (let j = 0; j < k; j++) eta += x[j] * beta[j];
      const w = rpg1(eta, rng);
      for (let i = 0; i < k; i++) {
        b[i] += x[i] * kappa[r];
        const wx = w * x[i];
        for (let j = 0; j <= i; j++) Q[i][j] += wx * x[j];
      }
    }
    for (let i = 0; i < k; i++) for (let j = i + 1; j < k; j++) Q[i][j] = Q[j][i];
    beta = drawGaussianCanonical(Q, b, rng);
    if (it >= warmup) draws.push(beta.slice());
  }
  return draws;
}

// Gibbs for censored log-normal regression: y = X alpha + sigma e, with some
// y only known to exceed a bound. Prior alpha ~ N(m0, diag(sd^2)),
// sigma^2 ~ InvGamma(a0, b0).
export function gibbsCensored(X, y, cens, { iters = 1500, warmup = 500, seed = 1, chain = 0, priors = PRIORS } = {}) {
  const rng = new Rng(seed, 202, chain);
  const k = priors.alphaMean.length, n = X.length;
  let alpha = priors.alphaMean.map((m, i) => m + 0.3 * priors.alphaSd[i] * rng.normal());
  let sigma2 = 0.2 + 0.2 * rng.uniform();
  const z = y.slice();
  const draws = [];
  for (let it = 0; it < iters; it++) {
    const sd = Math.sqrt(sigma2);
    for (let r = 0; r < n; r++) {
      if (!cens[r]) continue;
      let m = 0; for (let j = 0; j < k; j++) m += X[r][j] * alpha[j];
      z[r] = m + sd * rng.truncNormalBelow((y[r] - m) / sd);
    }
    const Q = Array.from({ length: k }, (_, i) => Array.from({ length: k }, (_, j) => (i === j ? 1 / (priors.alphaSd[i] ** 2) : 0)));
    const b = priors.alphaMean.map((m, i) => m / (priors.alphaSd[i] ** 2));
    for (let r = 0; r < n; r++) {
      const x = X[r];
      for (let i = 0; i < k; i++) {
        b[i] += x[i] * z[r] / sigma2;
        for (let j = 0; j < k; j++) Q[i][j] += x[i] * x[j] / sigma2;
      }
    }
    alpha = drawGaussianCanonical(Q, b, rng);
    let ssr = 0;
    for (let r = 0; r < n; r++) {
      let m = 0; for (let j = 0; j < k; j++) m += X[r][j] * alpha[j];
      ssr += (z[r] - m) ** 2;
    }
    sigma2 = 1 / rng.gamma(priors.sigma2Shape + n / 2, 1 / (priors.sigma2Rate + ssr / 2));
    if (it >= warmup) draws.push([...alpha, Math.sqrt(sigma2)]);
  }
  return draws;
}

// Ambulance log response times by zone, NIG prior from empirical Bayes.
export function ambulancePosterior(alerts, nZones) {
  const byZone = Array.from({ length: nZones }, () => []);
  for (const a of alerts) byZone[a.zone].push(Math.log(a.ambulanceS));
  const withData = byZone.filter((v) => v.length > 0);
  let m0 = Math.log(600), s2 = 0.12;
  if (withData.length > 0) {
    m0 = mean(withData.map(mean));
    let ss = 0, df = 0;
    for (const v of withData) { const m = mean(v); for (const x of v) ss += (x - m) ** 2; df += v.length - 1; }
    if (df > 0) s2 = Math.max(0.01, ss / df);
  }
  const k0 = 1, a0 = 3, b0 = s2 * (a0 - 1);
  return byZone.map((v) => {
    const n = v.length, xbar = n ? mean(v) : m0;
    let ss = 0; for (const x of v) ss += (x - xbar) ** 2;
    const kn = k0 + n, mn = (k0 * m0 + n * xbar) / kn, an = a0 + n / 2;
    const bn = b0 + ss / 2 + (k0 * n * (xbar - m0) ** 2) / (2 * kn);
    return { n, mn, kn, an, bn };
  });
}

export function drawAmbulance(post, rng) {
  const s2 = 1 / rng.gamma(post.an, 1 / post.bn);
  return [post.mn + Math.sqrt(s2 / post.kn) * rng.normal(), Math.sqrt(s2)];
}

// Split R-hat (Gelman et al. BDA3 ch. 11) over equal-length chains.
export function splitRhat(chains) {
  const halves = [];
  for (const c of chains) {
    const h = Math.floor(c.length / 2);
    halves.push(c.slice(0, h), c.slice(c.length - h));
  }
  const m = halves.length, n = halves[0].length;
  if (n < 2) return NaN;
  const means = halves.map(mean), grand = mean(means);
  const B = (n / (m - 1)) * means.reduce((s, x) => s + (x - grand) ** 2, 0);
  const W = mean(halves.map((h, i) => h.reduce((s, x) => s + (x - means[i]) ** 2, 0) / (n - 1)));
  if (W === 0) return 1;
  const varPlus = ((n - 1) / n) * W + B / n;
  return Math.sqrt(varPlus / W);
}

// Effective sample size with Geyer's initial monotone sequence on the
// chain-averaged autocorrelation.
export function effectiveSize(chains) {
  const m = chains.length, n = chains[0].length;
  const means = chains.map(mean);
  const vars = chains.map((c, i) => c.reduce((s, x) => s + (x - means[i]) ** 2, 0) / n);
  const W = mean(vars);
  if (W === 0) return m * n;
  const grand = mean(means);
  const B = m > 1 ? (n / (m - 1)) * means.reduce((s, x) => s + (x - grand) ** 2, 0) : 0;
  const varPlus = ((n - 1) / n) * W + B / n;
  const rho = (lag) => {
    let acc = 0;
    for (let c = 0; c < m; c++) {
      let s = 0; const ch = chains[c], mu = means[c];
      for (let t = 0; t + lag < n; t++) s += (ch[t] - mu) * (ch[t + lag] - mu);
      acc += s / n;
    }
    return 1 - (W - acc / m) / varPlus;
  };
  let tau = -1, prevPair = Infinity;
  for (let t = 0; t + 1 < n; t += 2) {
    let pair = rho(t) + rho(t + 1);
    if (pair < 0) break;
    if (pair > prevPair) pair = prevPair;
    tau += 2 * pair; prevPair = pair;
  }
  return Math.min(m * n * Math.log10(m * n), (m * n) / Math.max(tau, 1e-9));
}

export function summarise(chains) {
  const all = chains.flat().slice().sort((a, b) => a - b);
  return { mean: mean(all), q05: quantile(all, 0.05), q50: quantile(all, 0.5), q95: quantile(all, 0.95), rhat: splitRhat(chains), ess: effectiveSize(chains) };
}

// Naive baseline that most evaluations use: OLS of log time on log distance
// using only volunteers who arrived, ignoring those stood down.
export function naiveArrival(alerts) {
  const { X, y, cens } = arrivalData(alerts);
  let sx = 0, sy = 0, sxx = 0, sxy = 0, n = 0;
  for (let r = 0; r < X.length; r++) {
    if (cens[r]) continue;
    const x = X[r][1]; sx += x; sy += y[r]; sxx += x * x; sxy += x * y[r]; n++;
  }
  if (n < 3) return null;
  const a1 = (n * sxy - sx * sy) / (n * sxx - sx * sx), a0 = (sy - a1 * sx) / n;
  let ss = 0;
  for (let r = 0; r < X.length; r++) if (!cens[r]) ss += (y[r] - a0 - a1 * X[r][1]) ** 2;
  return [a0, a1, Math.sqrt(ss / Math.max(1, n - 2))];
}

export const PARAM_NAMES = ['accept: intercept', 'accept: per km', 'accept: night', 'travel: log s at 1 km', 'travel: distance power', 'travel: spread'];

// Full fit: several chains of both samplers plus ambulance posteriors.
export function fitPosterior(scenario, alerts, { chains = 4, iters = 1500, warmup = 500, seed = 1, keep = 400 } = {}) {
  const acc = acceptanceData(alerts), arr = arrivalData(alerts);
  if (acc.X.length < 5) throw new Error('need at least 5 alerted volunteers in the log to learn acceptance');
  if (arr.X.length < 5) throw new Error('need at least 5 accepted volunteers in the log to learn travel times');
  const betaChains = [], alphaChains = [];
  for (let c = 0; c < chains; c++) {
    betaChains.push(gibbsLogistic(acc.X, acc.y, { iters, warmup, seed, chain: c }));
    alphaChains.push(gibbsCensored(arr.X, arr.y, arr.cens, { iters, warmup, seed, chain: c }));
  }
  const summary = [];
  for (let j = 0; j < 3; j++) summary.push(summarise(betaChains.map((ch) => ch.map((d) => d[j]))));
  for (let j = 0; j < 3; j++) summary.push(summarise(alphaChains.map((ch) => ch.map((d) => d[j]))));
  const amb = ambulancePosterior(alerts, scenario.zones.length);
  const flatB = betaChains.flat(), flatA = alphaChains.flat();
  const step = Math.max(1, Math.floor(flatB.length / keep));
  const rng = new Rng(seed, 303);
  const draws = [];
  for (let i = 0; i < flatB.length && draws.length < keep; i += step) {
    draws.push({ beta: flatB[i], alpha: [flatA[i][0], flatA[i][1]], sigma: flatA[i][2], amb: amb.map((p) => drawAmbulance(p, rng)) });
  }
  return {
    draws, summary, amb,
    counts: {
      alerts: alerts.length,
      alerted: acc.X.length,
      accepted: arr.X.length,
      stoodDown: arr.cens.filter(Boolean).length,
    },
    naive: naiveArrival(alerts),
  };
}

// Posterior predictive checks: replicate the log's acceptances, stand-downs
// and arrival times under each draw and report two-sided tail probabilities.
export function posteriorPredictive(alerts, draws, seed = 1) {
  const rng = new Rng(seed, 404);
  const obs = { accepted: 0, stoodDown: 0, meanLog: 0 };
  let nArr = 0;
  for (const a of alerts) for (const v of a.vols) {
    if (v.accepted) obs.accepted++;
    if (v.censored) obs.stoodDown++;
    if (v.accepted && !v.censored) { obs.meanLog += Math.log(v.arrivalS); nArr++; }
  }
  obs.meanLog = nArr ? obs.meanLog / nArr : NaN;
  const reps = { accepted: [], stoodDown: [], meanLog: [] };
  for (const d of draws) {
    let acc = 0, sd = 0, sl = 0, na = 0;
    for (const a of alerts) {
      const night = isNight(a.hour) ? 1 : 0;
      for (const v of a.vols) {
        const p = logistic(d.beta[0] + d.beta[1] * v.straightM / 1000 + d.beta[2] * night);
        if (rng.uniform() >= p) continue;
        acc++;
        const lt = d.alpha[0] + d.alpha[1] * Math.log(Math.max(v.routeM, MIN_ROUTE_M) / 1000) + d.sigma * rng.normal();
        if (lt > Math.log(a.ambulanceS)) sd++; else { sl += lt; na++; }
      }
    }
    reps.accepted.push(acc); reps.stoodDown.push(sd); reps.meanLog.push(na ? sl / na : NaN);
  }
  const pval = (arr, o) => {
    const v = arr.filter(Number.isFinite);
    if (!v.length || !Number.isFinite(o)) return NaN;
    const lo = v.filter((x) => x <= o).length / v.length, hi = v.filter((x) => x >= o).length / v.length;
    return Math.min(1, 2 * Math.min(lo, hi));
  };
  return {
    observed: obs,
    p: { accepted: pval(reps.accepted, obs.accepted), stoodDown: pval(reps.stoodDown, obs.stoodDown), meanLog: pval(reps.meanLog, obs.meanLog) },
  };
}
