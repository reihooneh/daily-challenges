// Small statistics toolkit: robust likelihood, weighted quantiles, intervals.

/** log density of a Student-t residual with scale s and nu degrees of freedom. */
export function logStudentT(r, s, nu) {
  const z = r / s;
  return lgamma((nu + 1) / 2) - lgamma(nu / 2) - 0.5 * Math.log(nu * Math.PI) - Math.log(s)
    - ((nu + 1) / 2) * Math.log1p((z * z) / nu);
}

/** Lanczos approximation to log Gamma (g = 7, n = 9), accurate to ~1e-15 for x > 0. */
export function lgamma(x) {
  const c = [0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
    -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7];
  if (x < 0.5) return Math.log(Math.PI / Math.abs(Math.sin(Math.PI * x))) - lgamma(1 - x);
  x -= 1;
  let a = c[0];
  const t = x + 7.5;
  for (let i = 1; i < 9; i++) a += c[i] / (x + i);
  return 0.5 * Math.log(2 * Math.PI) + (x + 0.5) * Math.log(t) - t + Math.log(a);
}

/** Normalises log-weights in place to weights; returns log of the mean un-normalised weight. */
export function normaliseLogWeights(lw, w) {
  let m = -Infinity;
  for (const v of lw) if (v > m) m = v;
  if (!Number.isFinite(m)) { w.fill(1 / w.length); return -Infinity; }
  let s = 0;
  for (let i = 0; i < lw.length; i++) { w[i] = Math.exp(lw[i] - m); s += w[i]; }
  for (let i = 0; i < w.length; i++) w[i] /= s;
  return m + Math.log(s / lw.length);
}

export function ess(w) { let s = 0; for (const v of w) s += v * v; return 1 / s; }

/** Weighted quantiles of values (probabilities ps in [0,1]). */
export function weightedQuantiles(values, weights, ps) {
  const idx = Array.from(values.keys()).sort((a, b) => values[a] - values[b]);
  let total = 0;
  for (const i of idx) total += weights[i];
  const out = [];
  for (const p of ps) {
    let cum = 0, ans = values[idx[idx.length - 1]];
    for (const i of idx) { cum += weights[i] / total; if (cum >= p - 1e-12) { ans = values[i]; break; } }
    out.push(ans);
  }
  return out;
}

export function weightedMean(values, weights) {
  let s = 0, t = 0;
  for (let i = 0; i < values.length; i++) { s += values[i] * weights[i]; t += weights[i]; }
  return s / t;
}

/** Wilson score interval for a binomial proportion (z = 1.645 gives 90 %). */
export function wilson(successes, n, z = 1.645) {
  if (n === 0) return [0, 1];
  const p = successes / n, z2 = z * z;
  const centre = (p + z2 / (2 * n)) / (1 + z2 / n);
  const half = (z * Math.sqrt((p * (1 - p)) / n + z2 / (4 * n * n))) / (1 + z2 / n);
  return [Math.max(0, centre - half), Math.min(1, centre + half)];
}

export function quantile(sorted, p) {
  if (sorted.length === 0) return NaN;
  const pos = (sorted.length - 1) * p, lo = Math.floor(pos), hi = Math.ceil(pos);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - lo);
}
