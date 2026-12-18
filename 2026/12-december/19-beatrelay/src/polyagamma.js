// Polya-Gamma PG(1, z) draws by Devroye's alternating-series method, as
// described in Polson, Scott & Windle (2013), "Bayesian inference for
// logistic models using Polya-Gamma latent variables", JASA 108:1339-1349,
// and Windle's BayesLogit implementation. PG(1, z) = J*(1, z/2) / 4.

import { logNormCdf } from './rng.js';

const TRUNC = 0.64;
const TRUNC_RECIP = 1 / TRUNC;

// The n-th coefficient of the alternating series for the J* density.
function coef(n, x) {
  const K = (n + 0.5) * Math.PI;
  if (x > TRUNC) return K * Math.exp(-0.5 * K * K * x);
  if (x <= 0) return 0;
  const e = -1.5 * (Math.log(0.5 * Math.PI) + Math.log(x)) + Math.log(K) - 2 * (n + 0.5) * (n + 0.5) / x;
  return Math.exp(e);
}

// Probability of proposing from the exponential piece (right of TRUNC).
function massTexpon(z) {
  const t = TRUNC;
  const fz = 0.125 * Math.PI * Math.PI + 0.5 * z * z;
  const b = Math.sqrt(1 / t) * (t * z - 1);
  const a = -Math.sqrt(1 / t) * (t * z + 1);
  const x0 = Math.log(fz) + fz * t;
  const xb = x0 - z + logNormCdf(b);
  const xa = x0 + z + logNormCdf(a);
  const qdivp = (4 / Math.PI) * (Math.exp(xb) + Math.exp(xa));
  return 1 / (1 + qdivp);
}

// Inverse-Gaussian(1/z, 1) truncated to (0, TRUNC).
function rtigauss(z, rng) {
  const t = TRUNC;
  let x = t + 1;
  if (TRUNC_RECIP > z) {
    let alpha = 0;
    while (rng.uniform() > alpha) {
      let e1 = rng.exponential(), e2 = rng.exponential();
      while (e1 * e1 > 2 * e2 / t) { e1 = rng.exponential(); e2 = rng.exponential(); }
      x = 1 + e1 * t;
      x = t / (x * x);
      alpha = Math.exp(-0.5 * z * z * x);
    }
  } else {
    const mu = 1 / z;
    while (x > t) {
      let y = rng.normal(); y *= y;
      const halfMu = 0.5 * mu, muY = mu * y;
      x = mu + halfMu * muY - halfMu * Math.sqrt(4 * muY + muY * muY);
      if (rng.uniform() > mu / (mu + x)) x = mu * mu / x;
    }
  }
  return x;
}

export function rpg1(zIn, rng) {
  if (!Number.isFinite(zIn)) throw new RangeError('PG tilt must be finite');
  const z = Math.abs(zIn) * 0.5;
  const fz = 0.125 * Math.PI * Math.PI + 0.5 * z * z;
  for (let guard = 0; guard < 10000; guard++) {
    let x;
    if (rng.uniform() < massTexpon(z)) x = TRUNC + rng.exponential() / fz;
    else x = rtigauss(z, rng);
    let s = coef(0, x);
    const y = rng.uniform() * s;
    for (let n = 1; n < 200; n++) {
      if (n % 2 === 1) {
        s -= coef(n, x);
        if (y <= s) return 0.25 * x;
      } else {
        s += coef(n, x);
        if (y > s) break;
      }
    }
  }
  throw new Error('Polya-Gamma sampler failed to accept');
}

// Closed-form moments, used by the tests: E = tanh(z/2)/(2z),
// Var = (sinh z - z) / (4 z^3 cosh^2(z/2)); both -> 1/4 and 1/24 at z = 0.
export function pgMean(z) {
  z = Math.abs(z);
  if (z < 1e-6) return 0.25;
  return Math.tanh(z / 2) / (2 * z);
}

export function pgVar(z) {
  z = Math.abs(z);
  if (z < 1e-3) return 1 / 24;
  const c = Math.cosh(z / 2);
  return (Math.sinh(z) - z) / (4 * z * z * z * c * c);
}
