// Seedable random numbers and the special functions the samplers need.
// xoshiro128** (Blackman & Vigna 2018) seeded through splitmix32, so every
// stream is reproducible and independent streams come from a tuple of ints.

export class Rng {
  constructor(...seeds) {
    let h = 0x9e3779b9;
    for (const s of seeds) h = mix32(h ^ (Math.trunc(Number(s)) >>> 0));
    this.s = new Uint32Array(4);
    for (let i = 0; i < 4; i++) { h = mix32(h + 0x6d2b79f5); this.s[i] = h; }
    if ((this.s[0] | this.s[1] | this.s[2] | this.s[3]) === 0) this.s[0] = 1;
    this.spare = null;
  }

  nextU32() {
    const s = this.s;
    const r = Math.imul(rotl(Math.imul(s[1], 5), 7), 9) >>> 0;
    const t = s[1] << 9;
    s[2] ^= s[0]; s[3] ^= s[1]; s[1] ^= s[2]; s[0] ^= s[3];
    s[2] ^= t; s[3] = rotl(s[3], 11);
    return r;
  }

  // Uniform on the open interval (0, 1): never returns 0 so logs are safe.
  uniform() { return (this.nextU32() + 0.5) / 4294967296; }

  int(n) { return Math.min(n - 1, Math.floor(this.uniform() * n)); }

  normal() {
    if (this.spare !== null) { const v = this.spare; this.spare = null; return v; }
    let u, v, q;
    do { u = 2 * this.uniform() - 1; v = 2 * this.uniform() - 1; q = u * u + v * v; } while (q >= 1 || q === 0);
    const f = Math.sqrt(-2 * Math.log(q) / q);
    this.spare = v * f;
    return u * f;
  }

  exponential(rate = 1) { return -Math.log(this.uniform()) / rate; }

  // Marsaglia & Tsang (2000) for shape >= 1, boosted for shape < 1.
  gamma(shape, scale = 1) {
    if (!(shape > 0)) throw new RangeError('gamma shape must be positive');
    if (shape < 1) return this.gamma(shape + 1, scale) * Math.pow(this.uniform(), 1 / shape);
    const d = shape - 1 / 3, c = 1 / Math.sqrt(9 * d);
    for (;;) {
      let x, v;
      do { x = this.normal(); v = 1 + c * x; } while (v <= 0);
      v = v * v * v;
      const u = this.uniform();
      if (u < 1 - 0.0331 * x * x * x * x) return d * v * scale;
      if (Math.log(u) < 0.5 * x * x + d * (1 - v + Math.log(v))) return d * v * scale;
    }
  }

  // Knuth for small means, normal approximation with continuity for large.
  poisson(mean) {
    if (!(mean >= 0)) throw new RangeError('poisson mean must be >= 0');
    if (mean === 0) return 0;
    if (mean < 40) {
      const L = Math.exp(-mean); let k = 0, p = 1;
      do { k++; p *= this.uniform(); } while (p > L);
      return k - 1;
    }
    // Transformed rejection would be exact; for counts this large the
    // rounded normal is within the noise of every use in this tool.
    return Math.max(0, Math.round(mean + Math.sqrt(mean) * this.normal()));
  }

  // Standard normal truncated to (a, +inf). Robert (1995): plain rejection
  // when a <= 0.45, otherwise an exponential proposal with the optimal rate.
  truncNormalBelow(a) {
    if (a <= 0.45) {
      for (;;) { const z = this.normal(); if (z > a) return z; }
    }
    const lam = (a + Math.sqrt(a * a + 4)) / 2;
    for (;;) {
      const z = a + this.exponential(lam);
      if (Math.log(this.uniform()) <= -0.5 * (z - lam) * (z - lam)) return z;
    }
  }
}

function rotl(x, k) { return ((x << k) | (x >>> (32 - k))) >>> 0; }
function mix32(z) {
  z = (z + 0x9e3779b9) >>> 0;
  z = Math.imul(z ^ (z >>> 16), 0x85ebca6b) >>> 0;
  z = Math.imul(z ^ (z >>> 13), 0xc2b2ae35) >>> 0;
  return (z ^ (z >>> 16)) >>> 0;
}

// log(erfc(x)) for x >= 0 from the Numerical Recipes Chebyshev fit
// (fractional error < 1.2e-7), kept in log space so deep tails never underflow.
function logErfcPos(x) {
  const t = 1 / (1 + 0.5 * x);
  const poly = -x * x - 1.26551223 + t * (1.00002368 + t * (0.37409196 + t * (0.09678418 +
    t * (-0.18628806 + t * (0.27886807 + t * (-1.13520398 + t * (1.48851587 +
    t * (-0.82215223 + t * 0.17087277))))))));
  return Math.log(t) + poly;
}

// log Phi(x), the log of the standard normal CDF.
export function logNormCdf(x) {
  const z = -x / Math.SQRT2;
  if (z >= 0) return Math.log(0.5) + logErfcPos(z);
  return Math.log1p(-0.5 * Math.exp(logErfcPos(-z)));
}

export function normCdf(x) { return Math.exp(logNormCdf(x)); }

export function normPdf(x) { return Math.exp(-0.5 * x * x) / Math.sqrt(2 * Math.PI); }

export function logistic(x) {
  if (x >= 0) { const e = Math.exp(-x); return 1 / (1 + e); }
  const e = Math.exp(x); return e / (1 + e);
}

export function quantile(sorted, q) {
  if (sorted.length === 0) return NaN;
  const pos = (sorted.length - 1) * q, lo = Math.floor(pos), hi = Math.ceil(pos);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - lo);
}

export function mean(a) { let s = 0; for (const v of a) s += v; return a.length ? s / a.length : NaN; }

export function variance(a) {
  const m = mean(a); let s = 0;
  for (const v of a) s += (v - m) * (v - m);
  return a.length > 1 ? s / (a.length - 1) : 0;
}
