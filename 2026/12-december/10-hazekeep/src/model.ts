// The physics: a multi-zone mass balance for fine particles (PM2.5).
//
// For room i with volume V_i (m³), outdoor concentration C_out (µg/m³):
//
//   V_i dC_i/dt = P·a·V_i·C_out              smoke carried in by leaks, filtered by the envelope
//               − (a + k)·V_i·C_i             air leaving, particles settling on surfaces
//               − η·CADR_i·C_i                purifiers (clean air delivery rate, derated by η)
//               + Σ_j Q_ij·m·(C_j − C_i)      air swapped with neighbouring rooms
//
// (Nazaroff 2004, "Indoor particle dynamics", Indoor Air 14:175; the single-zone
// form is the standard infiltration model of Riley et al. 2002, Atmos. Env. 36:57.)
// That is dC/dt = A·C + B·C_out with A Metzler (non-negative off the diagonal).
// Over each time step the inputs are held fixed, so the step is solved exactly by a
// matrix exponential (Van Loan 1978) — no time-stepping error at all.

import { add, block, eye, expm, matVec, mul, scale, solve, symmetrize, transpose, zeros, type Mat } from "./linalg.js";
import type { Link, Zone } from "./input.js";

export interface Params {
  /** Penetration factor: fraction of outdoor particles that survive the trip through cracks. */
  readonly P: number;
  /** Air changes per hour with the outdoors. */
  readonly a: number;
  /** Deposition rate onto surfaces, per hour. */
  readonly k: number;
  /** Multiplier on the interzonal air exchange the user estimated. */
  readonly m: number;
  /** Fraction of the rated CADR a purifier really delivers in place. */
  readonly eta: number;
  /** Sensor noise floor, µg/m³. */
  readonly sigma: number;
  /** Process noise (unmodelled sources such as cooking), µg/m³ per √h. */
  readonly q: number;
}

export const PARAM_NAMES = ["P", "a", "k", "m", "eta", "sigma", "q"] as const;

export interface House {
  readonly zones: readonly Zone[];
  readonly links: readonly Link[];
}

/** Continuous-time system matrices for given parameters and per-room rated CADR (m³/h). */
export function continuous(h: House, p: Params, cadr: ArrayLike<number>): { A: Mat; B: Mat } {
  const n = h.zones.length;
  const A = zeros(n, n);
  const B = zeros(n, 1);
  for (let i = 0; i < n; i++) {
    const V = h.zones[i]!.volume;
    A.d[i * n + i] = -(p.a + p.k) - (p.eta * (cadr[i] ?? 0)) / V;
    B.d[i] = p.P * p.a;
  }
  for (const l of h.links) {
    const q = l.flow * p.m;
    const Va = h.zones[l.a]!.volume, Vb = h.zones[l.b]!.volume;
    A.d[l.a * n + l.a]! -= q / Va;
    A.d[l.a * n + l.b]! += q / Va;
    A.d[l.b * n + l.b]! -= q / Vb;
    A.d[l.b * n + l.a]! += q / Vb;
  }
  return { A, B };
}

export interface Discrete {
  readonly Phi: Mat;
  readonly Gam: Float64Array;
  readonly Qd: Mat; // process-noise covariance over one step
}

/**
 * Exact discretisation over dt hours. Φ = e^{AΔ}, Γ = ∫₀^Δ e^{As} ds·B, and
 * Q_d = ∫₀^Δ e^{As} q²I e^{Aᵀs} ds by Van Loan's block-matrix trick:
 * expm([[−A, Qc],[0, Aᵀ]]Δ) = [[·, F12],[0, F22]] gives Φ = F22ᵀ and Q_d = Φ·F12.
 */
export function discretise(A: Mat, B: Mat, q: number, dt: number): Discrete {
  const n = A.r;
  const M = zeros(n + 1, n + 1);
  for (let i = 0; i < n; i++) {
    for (let j = 0; j < n; j++) M.d[i * (n + 1) + j] = A.d[i * n + j]! * dt;
    M.d[i * (n + 1) + n] = B.d[i]! * dt;
  }
  const E = expm(M);
  const Phi = block(E, 0, 0, n, n);
  const Gam = new Float64Array(n);
  for (let i = 0; i < n; i++) Gam[i] = E.d[i * (n + 1) + n]!;
  let Qd = zeros(n, n);
  if (q > 0) {
    const N = zeros(2 * n, 2 * n);
    for (let i = 0; i < n; i++) {
      for (let j = 0; j < n; j++) {
        N.d[i * 2 * n + j] = -A.d[i * n + j]! * dt;
        N.d[(n + i) * 2 * n + n + j] = A.d[j * n + i]! * dt;
      }
      N.d[i * 2 * n + n + i] = q * q * dt;
    }
    const F = expm(N);
    const F12 = block(F, 0, n, n, n);
    const PhiVL = transpose(block(F, n, n, n, n));
    Qd = mul(PhiVL, F12);
    symmetrize(Qd);
  }
  return { Phi, Gam, Qd };
}

/** Steady-state fraction of outdoor PM2.5 found in each room (the infiltration factor F_inf). */
export function infiltrationFactors(h: House, p: Params, cadr: ArrayLike<number>): Float64Array {
  const { A, B } = continuous(h, p, cadr);
  const x = solve(scale(A, -1), B);
  return Float64Array.from(x.d);
}

/** Per-room CADR key so identical purifier settings share one discretisation. */
export function cadrKey(cadr: ArrayLike<number>): string {
  return Array.from(cadr, (v) => v.toFixed(3)).join(",");
}

/** Caches discretisations for one parameter set across purifier configurations. */
export class StepCache {
  private readonly map = new Map<string, Discrete>();
  private readonly byRef = new WeakMap<object, Discrete>();
  private readonly steadyByRef = new WeakMap<object, Float64Array>();
  constructor(
    private readonly h: House,
    private readonly p: Params,
    private readonly dt: number,
    private readonly withNoise: boolean,
  ) {}

  get(cadr: ArrayLike<number>): Discrete {
    // Fast path: the same vector object as before (callers reuse them on purpose).
    const hit = this.byRef.get(cadr as object);
    if (hit) return hit;
    const key = cadrKey(cadr);
    let d = this.map.get(key);
    if (!d) {
      if (this.map.size > 50_000) this.map.clear(); // bound memory on very long searches
      const { A, B } = continuous(this.h, this.p, cadr);
      d = discretise(A, B, this.withNoise ? this.p.q : 0, this.dt);
      this.map.set(key, d);
    }
    this.byRef.set(cadr as object, d);
    return d;
  }

  /** Steady-state concentrations for a constant outdoor level. */
  steady(cadr: ArrayLike<number>, cOut: number): Float64Array {
    let f = this.steadyByRef.get(cadr as object);
    if (!f) {
      f = infiltrationFactors(this.h, this.p, cadr);
      this.steadyByRef.set(cadr as object, f);
    }
    return f.map((v) => v * cOut);
  }
}

/**
 * Mean trajectory of every room, starting at steady state with the first outdoor value.
 * cadrAt(t) gives the rated CADR in each room during step t → t+1.
 * Within a step the outdoor input is the average of its two ends.
 */
export function simulate(
  h: House, p: Params, dt: number, outdoor: Float64Array,
  cadrAt: (t: number) => ArrayLike<number>, cache?: StepCache,
): Float64Array[] {
  const c = cache ?? new StepCache(h, p, dt, false);
  const T = outdoor.length;
  const out: Float64Array[] = new Array(T);
  let x = c.steady(cadrAt(0), outdoor[0]!);
  out[0] = x;
  for (let t = 0; t + 1 < T; t++) {
    const d = c.get(cadrAt(t));
    const u = 0.5 * (outdoor[t]! + outdoor[t + 1]!);
    const nx = matVec(d.Phi, x);
    for (let i = 0; i < nx.length; i++) nx[i]! += d.Gam[i]! * u;
    x = nx;
    out[t + 1] = x;
  }
  return out;
}

/** Reference solution for tests: classic RK4 with many substeps (deliberately independent of expm). */
export function simulateRK4(
  h: House, p: Params, dt: number, outdoor: Float64Array, cadr: ArrayLike<number>, substeps = 200,
): Float64Array[] {
  const { A, B } = continuous(h, p, cadr);
  const n = A.r;
  const f = (x: Float64Array, u: number): Float64Array => {
    const y = matVec(A, x);
    for (let i = 0; i < n; i++) y[i]! += B.d[i]! * u;
    return y;
  };
  const x0 = solve(scale(A, -1), scale(B, outdoor[0]!));
  let x = Float64Array.from(x0.d);
  const out = [x];
  const hstep = dt / substeps;
  for (let t = 0; t + 1 < outdoor.length; t++) {
    const u = 0.5 * (outdoor[t]! + outdoor[t + 1]!);
    for (let s = 0; s < substeps; s++) {
      const k1 = f(x, u);
      const k2 = f(x.map((v, i) => v + 0.5 * hstep * k1[i]!), u);
      const k3 = f(x.map((v, i) => v + 0.5 * hstep * k2[i]!), u);
      const k4 = f(x.map((v, i) => v + hstep * k3[i]!), u);
      x = x.map((v, i) => v + (hstep / 6) * (k1[i]! + 2 * k2[i]! + 2 * k3[i]! + k4[i]!));
    }
    out.push(x);
  }
  return out;
}

/** Numerical check of Van Loan's Q_d by composite Simpson quadrature (tests only). */
export function processNoiseQuadrature(A: Mat, q: number, dt: number, panels = 200): Mat {
  const n = A.r;
  let acc = zeros(n, n);
  const hq = dt / panels;
  for (let s = 0; s <= panels; s++) {
    const w = s === 0 || s === panels ? 1 : s % 2 === 1 ? 4 : 2;
    const E = expm(scale(A, s * hq));
    acc = add(acc, mul(E, transpose(E)), (w * q * q * hq) / 3);
  }
  return acc;
}

export { eye };
