// Synthetic homes and smoke episodes with a known truth: used for the example,
// the self-validation (can the method recover what we planted?) and the benchmark.

import { cholesky, matVec } from "./linalg.js";
import { StepCache, type House, type Params } from "./model.js";
import { Rng } from "./rng.js";
import { epaCorrect } from "./sensor.js";

export const EXAMPLE_TRUTH: Params = { P: 0.84, a: 0.42, k: 0.19, m: 1.25, eta: 0.82, sigma: 1.1, q: 1.6 };

export interface SynthLog {
  readonly outdoor: Float64Array;
  readonly indoor: Float64Array[]; // every room, true concentration
  readonly sensors: Float64Array[]; // readings in sensor rooms (with noise and gaps)
}

/** A smoke episode: clean background, a plume that arrives, pulses with the day, and clears. */
export function smokeEpisode(steps: number, dt: number, peak: number, rng: Rng, arriveH = 20, clearH = 60): Float64Array {
  const out = new Float64Array(steps);
  let ar = 0;
  for (let t = 0; t < steps; t++) {
    const h = t * dt;
    const rise = 1 / (1 + Math.exp(-(h - arriveH) / 2.5));
    const fall = 1 / (1 + Math.exp((h - clearH) / 4));
    const diurnal = 1 + 0.35 * Math.sin((2 * Math.PI * (h - 3)) / 24); // inversions push smoke down at night
    ar = 0.97 * ar + 0.25 * rng.normal();
    out[t] = Math.max(1, 6 + peak * rise * fall * diurnal * Math.exp(0.08 * ar) + 1.5 * rng.normal());
  }
  return out;
}

/** Simulate the truth (with process noise) and noisy sensor readings. */
export function synthLog(
  house: House, p: Params, dt: number, outdoor: Float64Array, sensorZones: readonly number[],
  cadrAt: (t: number) => ArrayLike<number>, rng: Rng, missing = 0.02, rho = 0.1,
): SynthLog {
  const n = house.zones.length;
  const cache = new StepCache(house, p, dt, true);
  const T = outdoor.length;
  let x = cache.steady(cadrAt(0), outdoor[0]!);
  const indoor: Float64Array[] = [x];
  for (let t = 0; t + 1 < T; t++) {
    const d = cache.get(cadrAt(t));
    const u = 0.5 * (outdoor[t]! + outdoor[t + 1]!);
    const nx = matVec(d.Phi, x);
    const L = cholesky({ r: n, c: n, d: d.Qd.d.map((v, i) => v + (i % (n + 1) === 0 ? 1e-12 : 0)) });
    const e = Float64Array.from({ length: n }, () => rng.normal());
    for (let i = 0; i < n; i++) {
      let w = 0;
      if (L) for (let j = 0; j <= i; j++) w += L.d[i * n + j]! * e[j]!;
      nx[i] = Math.max(0, nx[i]! + d.Gam[i]! * u + w);
    }
    x = nx;
    indoor.push(x);
  }
  const sensors = sensorZones.map((z) => {
    const s = new Float64Array(T);
    for (let t = 0; t < T; t++) {
      const c = indoor[t]![z]!;
      const sd = Math.sqrt(p.sigma * p.sigma + (rho * c) ** 2);
      s[t] = rng.uniform() < missing ? NaN : Math.max(0, c + sd * rng.normal());
    }
    return s;
  });
  return { outdoor, indoor, sensors };
}

/** Invert the EPA correction by bisection to make realistic raw sensor values. */
export function rawFromTrue(pm: number, rh: number): number {
  let lo = 0, hi = 3000;
  for (let i = 0; i < 60; i++) {
    const mid = 0.5 * (lo + hi);
    if (epaCorrect(mid, rh) < pm) lo = mid; else hi = mid;
  }
  return 0.5 * (lo + hi);
}

/** The worked example: a single-storey house with six rooms. Returns scenario JSON. */
export function exampleScenario(seed = 2026): unknown {
  const rng = new Rng(seed);
  const stepMin = 10;
  const dt = stepMin / 60;
  const zones = [
    { id: "living", name: "Living room", volume_m3: 72, plan: [0, 0, 6, 5] },
    { id: "kitchen", name: "Kitchen", volume_m3: 36, plan: [6, 0, 4, 5] },
    { id: "hall", name: "Hall", volume_m3: 22, plan: [0, 5, 10, 1.5] },
    { id: "main", name: "Main bedroom", volume_m3: 38, plan: [0, 6.5, 4, 4] },
    { id: "kids", name: "Kids' room", volume_m3: 28, plan: [4, 6.5, 3, 4] },
    { id: "study", name: "Study", volume_m3: 25, plan: [7, 6.5, 3, 4] },
  ];
  const links = [
    { a: "living", b: "kitchen", flow_m3h: 280 },
    { a: "living", b: "hall", flow_m3h: 160 },
    { a: "hall", b: "main", flow_m3h: 70 },
    { a: "hall", b: "kids", flow_m3h: 90 },
    { a: "hall", b: "study", flow_m3h: 60 },
    { a: "kitchen", b: "hall", flow_m3h: 50 },
  ];
  const occupancy = [
    { zone: "main", from_h: 22, to_h: 7, people: 2 },
    { zone: "kids", from_h: 20, to_h: 7, people: 1 },
    { zone: "study", from_h: 9, to_h: 17, people: 1 },
    { zone: "living", from_h: 7, to_h: 9, people: 3 },
    { zone: "living", from_h: 17, to_h: 20, people: 3 },
    { zone: "living", from_h: 20, to_h: 22, people: 2 },
    { zone: "kitchen", from_h: 17, to_h: 18, people: 1 },
    { zone: "living", from_h: 9, to_h: 17, people: 1 },
  ];
  const house: House = {
    zones: zones.map((z) => ({ id: z.id, name: z.name, volume: z.volume_m3, plan: z.plan as [number, number, number, number] })),
    links: links.map((l) => ({ a: zones.findIndex((z) => z.id === l.a), b: zones.findIndex((z) => z.id === l.b), flow: l.flow_m3h })),
  };
  const T = 3 * 144;
  const outdoor = smokeEpisode(T, dt, 95, rng, 18, 58);
  // a 200 m³/h purifier ran in the living room on the evening of day 2 and all of day 3
  const runFrom = 2 * 144 - 30, runTo = T;
  const cadrAt = (t: number): number[] => zones.map((_, z) => (z === 0 && t >= runFrom && t < runTo ? 200 : 0));
  const sensorZones = [0, 3];
  const log = synthLog(house, EXAMPLE_TRUTH, dt, outdoor, sensorZones, cadrAt, rng);
  const r1 = (x: number): number | null => (Number.isFinite(x) ? Math.round(x * 10) / 10 : null);
  const outdoorRaw = Array.from(outdoor, (pm, t) => {
    const rh = Math.round(55 + 20 * Math.sin((2 * Math.PI * (t * dt - 6)) / 24));
    const pa = rawFromTrue(pm, rh);
    let a = pa * (1 + 0.03 * rng.normal()), b = pa * (1 + 0.03 * rng.normal());
    if (t % 97 === 41) b = a * 3 + 20; // a failing channel now and then
    a = Math.max(0, a); b = Math.max(0, b);
    return { a: Math.round(a * 10) / 10, b: Math.round(b * 10) / 10, rh };
  });
  const designRng = new Rng(seed + 1);
  const design = smokeEpisode(T, dt, 190, designRng, 10, 62);
  return {
    name: "Example house, three-day smoke event",
    step_min: stepMin,
    zones, links, occupancy,
    night: { from_h: 22, to_h: 7 },
    log: {
      start_hour: 0,
      outdoor_raw: outdoorRaw,
      sensors: sensorZones.map((z, i) => ({ zone: zones[z]!.id, pm25: Array.from(log.sensors[i]!, r1) })),
      purifiers: [{ zone: "living", cadr_m3h: 200, from_step: runFrom, to_step: runTo }],
    },
    design: { start_hour: 0, outdoor: Array.from(design, (x) => Math.round(x * 10) / 10) },
    catalogue: [
      { name: "Compact HEPA purifier", price: 160, count: 2, speeds: [
        { cadr_m3h: 80, dba: 26, watts: 8 }, { cadr_m3h: 160, dba: 38, watts: 18 }, { cadr_m3h: 240, dba: 49, watts: 36 }] },
      { name: "Large HEPA purifier", price: 380, count: 1, speeds: [
        { cadr_m3h: 160, dba: 31, watts: 14 }, { cadr_m3h: 340, dba: 43, watts: 34 }, { cadr_m3h: 520, dba: 55, watts: 68 }] },
      { name: "DIY box-fan filter cube", price: 95, count: 2, speeds: [
        { cadr_m3h: 420, dba: 47, watts: 45 }, { cadr_m3h: 760, dba: 58, watts: 85 }] },
    ],
    limits: { budget: 520, night_dba: 40, day_dba: 55, watts: 220 },
    target_pm25: 15,
    confidence: 0.9,
  };
}
