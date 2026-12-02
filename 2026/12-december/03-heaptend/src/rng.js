// Seeded random numbers, so every run (and every test) is repeatable.
// sfc32 generator (Chris Doty-Humphrey's "small fast counting" PRNG), seeded via splitmix32.

function splitmix32(seed) {
  let s = seed >>> 0;
  return () => {
    s = (s + 0x9e3779b9) >>> 0;
    let z = s;
    z = Math.imul(z ^ (z >>> 16), 0x85ebca6b) >>> 0;
    z = Math.imul(z ^ (z >>> 13), 0xc2b2ae35) >>> 0;
    return (z ^ (z >>> 16)) >>> 0;
  };
}

export class Rng {
  constructor(seed = 1) {
    const sm = splitmix32(seed);
    this.a = sm(); this.b = sm(); this.c = sm(); this.d = sm();
    this.spare = null;
    for (let i = 0; i < 12; i++) this.u32();
  }

  u32() {
    const t = (((this.a + this.b) >>> 0) + this.d) >>> 0;
    this.d = (this.d + 1) >>> 0;
    this.a = this.b ^ (this.b >>> 9);
    this.b = (this.c + (this.c << 3)) >>> 0;
    this.c = ((this.c << 21) | (this.c >>> 11)) >>> 0;
    this.c = (this.c + t) >>> 0;
    return t;
  }

  /** Uniform in [0, 1). */
  next() { return this.u32() / 4294967296; }

  /** Uniform integer in [0, n). */
  int(n) { return Math.floor(this.next() * n); }

  /** Standard normal (Marsaglia polar method). */
  normal() {
    if (this.spare !== null) { const s = this.spare; this.spare = null; return s; }
    let u, v, s;
    do { u = 2 * this.next() - 1; v = 2 * this.next() - 1; s = u * u + v * v; } while (s >= 1 || s === 0);
    const m = Math.sqrt(-2 * Math.log(s) / s);
    this.spare = v * m;
    return u * m;
  }

  /** In-place Fisher-Yates shuffle. */
  shuffle(arr) {
    for (let i = arr.length - 1; i > 0; i--) {
      const j = this.int(i + 1);
      const t = arr[i]; arr[i] = arr[j]; arr[j] = t;
    }
    return arr;
  }

  /** An identical copy (same future stream): used for common random numbers. */
  clone() {
    const r = Object.create(Rng.prototype);
    r.a = this.a; r.b = this.b; r.c = this.c; r.d = this.d; r.spare = this.spare;
    return r;
  }

  /** A fresh generator derived from this one (for independent streams). */
  fork() { return new Rng(this.u32()); }
}

/**
 * Systematic resampling (Kitagawa 1996): one uniform draw, N evenly spaced pointers.
 * Lower variance than multinomial resampling and O(N).
 * @param {Float64Array|number[]} w normalised weights
 * @returns {Int32Array} parent index for each new particle
 */
export function systematicResample(w, rng, n = w.length) {
  const out = new Int32Array(n);
  const u0 = rng.next() / n;
  let cum = w[0], i = 0;
  for (let k = 0; k < n; k++) {
    const u = u0 + k / n;
    while (u > cum && i < w.length - 1) { i++; cum += w[i]; }
    out[k] = i;
  }
  return out;
}
