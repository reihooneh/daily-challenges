// Linear Kalman filter over the room model: the exact likelihood of a sensor log.
//
// State x_t = PM2.5 in every room. x_{t+1} = Φ x_t + Γ ū_t + w_t, w_t ~ N(0, Q_d)
// Sensor in room z: y_t = x_{t,z} + v_t, v_t ~ N(0, σ² + (ρ·x̂_{t,z})²)
// The prediction-error decomposition (Harvey 1989, §3.4) gives log p(y | θ) as a
// sum of one-step innovation terms. Sensors are processed one at a time, which is
// exact for independent sensor noise (Durbin & Koopman 2012, §6.4) and makes
// missing readings trivial: they are skipped.

import type { House, Params } from "./model.js";
import { StepCache } from "./model.js";

export interface SensorSeries {
  readonly zone: number;
  readonly pm25: Float64Array;
}

/** Relative sensor noise after correction (about 10 %, in line with Barkjohn et al. 2021). */
export const RHO = 0.1;

export interface FilterOptions {
  /** Readings at or after this step are not used to update (forecast mode). */
  readonly updateUntil?: number;
  /** Record predictive means and variances at sensor steps. */
  readonly record?: boolean;
  /** Relative noise; 0 makes the model exactly linear-Gaussian. */
  readonly rho?: number;
  /** Prior state mean/covariance at t = 0; defaults to a broad prior around steady state. */
  readonly x0?: Float64Array;
  readonly P0?: Float64Array;
}

export interface FilterResult {
  readonly loglik: number;
  readonly nObs: number;
  /** For each sensor: predictive mean and variance at every step (only if record). */
  readonly predMean: Float64Array[];
  readonly predVar: Float64Array[];
  /** Filtered mean of every room at every step (only if record). */
  readonly filtered: Float64Array[];
}

const LOG2PI = Math.log(2 * Math.PI);

export function kalman(
  h: House, p: Params, dt: number, outdoor: Float64Array, sensors: readonly SensorSeries[],
  cadrAt: (t: number) => ArrayLike<number>, opts: FilterOptions = {}, cache?: StepCache,
): FilterResult {
  const n = h.zones.length;
  const T = outdoor.length;
  const rho = opts.rho ?? RHO;
  const updateUntil = opts.updateUntil ?? T;
  const record = opts.record ?? false;
  const c = cache ?? new StepCache(h, p, dt, true);

  let x: Float64Array;
  let P: Float64Array;
  if (opts.x0 && opts.P0) {
    x = Float64Array.from(opts.x0);
    P = Float64Array.from(opts.P0);
  } else {
    x = c.steady(cadrAt(0), outdoor[0]!);
    P = new Float64Array(n * n);
    for (let i = 0; i < n; i++) P[i * n + i] = (0.5 * x[i]! + 5) ** 2;
  }

  const predMean = record ? sensors.map(() => new Float64Array(T).fill(NaN)) : [];
  const predVar = record ? sensors.map(() => new Float64Array(T).fill(NaN)) : [];
  const filtered: Float64Array[] = [];
  let loglik = 0;
  let nObs = 0;
  const K = new Float64Array(n);
  const tmp = new Float64Array(n * n);

  for (let t = 0; t < T; t++) {
    // --- measurement update, one sensor at a time
    for (let s = 0; s < sensors.length; s++) {
      const z = sensors[s]!.zone;
      const mu = x[z]!;
      const R = p.sigma * p.sigma + (rho * Math.max(mu, 0)) ** 2;
      const S = P[z * n + z]! + R;
      if (record) { predMean[s]![t] = mu; predVar[s]![t] = S; }
      const y = sensors[s]!.pm25[t]!;
      if (t >= updateUntil || !Number.isFinite(y)) continue;
      const v = y - mu;
      loglik += -0.5 * (LOG2PI + Math.log(S) + (v * v) / S);
      nObs++;
      for (let i = 0; i < n; i++) K[i] = P[i * n + z]! / S;
      for (let i = 0; i < n; i++) x[i]! += K[i]! * v;
      // P ← P − K Kᵀ S keeps P symmetric (K S is just P's column z).
      for (let i = 0; i < n; i++) {
        const ki = K[i]! * S;
        for (let j = 0; j < n; j++) P[i * n + j]! -= ki * K[j]!;
      }
      for (let i = 0; i < n; i++) if (P[i * n + i]! < 1e-12) P[i * n + i] = 1e-12;
    }
    if (record) filtered.push(Float64Array.from(x));
    if (t + 1 >= T) break;

    // --- time update
    const d = c.get(cadrAt(t));
    const u = 0.5 * (outdoor[t]! + outdoor[t + 1]!);
    const nx = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      let s = d.Gam[i]! * u;
      for (let j = 0; j < n; j++) s += d.Phi.d[i * n + j]! * x[j]!;
      nx[i] = s;
    }
    x = nx;
    // tmp = Φ P
    tmp.fill(0);
    for (let i = 0; i < n; i++) {
      for (let k = 0; k < n; k++) {
        const f = d.Phi.d[i * n + k]!;
        if (f === 0) continue;
        for (let j = 0; j < n; j++) tmp[i * n + j]! += f * P[k * n + j]!;
      }
    }
    // P = tmp Φᵀ + Q_d
    const nP = new Float64Array(n * n);
    for (let i = 0; i < n; i++) {
      for (let j = i; j < n; j++) {
        let s = d.Qd.d[i * n + j]!;
        for (let k = 0; k < n; k++) s += tmp[i * n + k]! * d.Phi.d[j * n + k]!;
        nP[i * n + j] = s;
        nP[j * n + i] = s;
      }
    }
    P = nP;
  }
  return { loglik: Number.isFinite(loglik) ? loglik : -Infinity, nObs, predMean, predVar, filtered };
}
