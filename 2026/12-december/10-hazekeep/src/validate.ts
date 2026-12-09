// Self-validation on synthetic homes where the truth is known.
//
// Each home's true parameters are drawn from the prior, so if the inference is right
// the 50 % and 90 % credible intervals must contain the truth about 50 % and 90 % of
// the time (the coverage property behind simulation-based calibration; Talts et al.
// 2018, arXiv:1804.06788). The infiltration factor of the sensor room is also compared
// with the usual single-room regression of Allen et al. (2003).

import type { Zone } from "./input.js";
import { allenRecursive, fitHouse, paramVector, samplePrior, toParams, type Data } from "./inference.js";
import { infiltrationFactors, PARAM_NAMES, type House, type Params } from "./model.js";
import { Rng, quantile } from "./rng.js";
import { smokeEpisode, synthLog } from "./synth.js";

export function randomHouse(rng: Rng): House {
  const n = 3 + rng.int(3);
  const zones: Zone[] = Array.from({ length: n }, (_, i) => ({
    id: `r${i}`, name: `Room ${i + 1}`, volume: 20 + 60 * rng.uniform(), plan: [i * 4, 0, 4, 4] as const,
  }));
  const links = [];
  for (let i = 1; i < n; i++) links.push({ a: rng.int(i), b: i, flow: 30 + 270 * rng.uniform() });
  return { zones, links };
}

export interface ValidationResult {
  readonly homes: number;
  readonly cover50: number[];
  readonly cover90: number[];
  readonly finfErrBayes: number;
  readonly finfErrAllen: number;
  readonly finfCover90: number;
  readonly seconds: number;
}

export function validate(homes: number, seed: number, draws = 600): ValidationResult {
  const t0 = Date.now();
  const rng = new Rng(seed);
  const d = PARAM_NAMES.length;
  const in50 = new Array<number>(d).fill(0), in90 = new Array<number>(d).fill(0);
  let errB = 0, errA = 0, nA = 0, finfIn = 0;
  for (let h = 0; h < homes; h++) {
    const house = randomHouse(rng);
    let truth: Params;
    do { truth = toParams(samplePrior(rng)); } while (truth.a + truth.k > 4); // keep dynamics resolvable at 10-minute steps
    const dt = 1 / 6, T = 288;
    const outdoor = smokeEpisode(T, dt, 30 + 170 * rng.uniform(), rng, 12, 40);
    const n = house.zones.length;
    const pz = rng.int(n);
    const on = Float64Array.from({ length: n }, (_, i) => (i === pz ? 150 + 200 * rng.uniform() : 0));
    const off = new Float64Array(n);
    const cadrAt = (t: number): Float64Array => (t >= T / 2 ? on : off);
    const sensorZones = n > 3 && rng.uniform() < 0.5 ? [0, n - 1] : [0];
    const log = synthLog(house, truth, dt, outdoor, sensorZones, cadrAt, rng);
    const data: Data = { house, dt, outdoor, sensors: sensorZones.map((z, i) => ({ zone: z, pm25: log.sensors[i]! })), cadrAt, tFit: T };
    const fit = fitHouse(data, { chains: 4, warmup: draws, draws, seed: seed + h });
    const tv = paramVector(truth);
    for (let i = 0; i < d; i++) {
      const xs = fit.samples.map((s) => paramVector(s)[i]!);
      if (tv[i]! >= quantile(xs, 0.25) && tv[i]! <= quantile(xs, 0.75)) in50[i]!++;
      if (tv[i]! >= quantile(xs, 0.05) && tv[i]! <= quantile(xs, 0.95)) in90[i]!++;
    }
    const zero = new Float64Array(n);
    const fTrue = infiltrationFactors(house, truth, zero)[0]!;
    const fs = fit.samples.filter((_, k) => k % 10 === 0).map((s) => infiltrationFactors(house, s, zero)[0]!);
    errB += Math.abs(quantile(fs, 0.5) - fTrue);
    if (fTrue >= quantile(fs, 0.05) && fTrue <= quantile(fs, 0.95)) finfIn++;
    const allen = allenRecursive(log.sensors[0]!, outdoor, T / 2);
    if (Number.isFinite(allen)) { errA += Math.abs(allen - fTrue); nA++; }
  }
  return {
    homes,
    cover50: in50.map((c) => c / homes),
    cover90: in90.map((c) => c / homes),
    finfErrBayes: errB / homes,
    finfErrAllen: nA ? errA / nA : NaN,
    finfCover90: finfIn / homes,
    seconds: (Date.now() - t0) / 1000,
  };
}
