// The pipeline that ties the modules together: scenario → posterior → plan → numbers
// the report shows. Each stage returns plain data so the CLI, report and tests share it.

import type { Scenario } from "./input.js";
import {
  allenRecursive, fitHouse, holdoutCoverage, infiltrationPosterior, thin,
  type Data, type Fit, type McmcOptions,
} from "./inference.js";
import type { House, Params } from "./model.js";
import {
  branchAndBound, cadrVectors, cleanRoomCadr, expandUnits, Exposure, ruleOfThumb, summarisePaired, usage,
  type EpisodeSpec, type Placement, type PlanResult, type Unit,
} from "./plan.js";
import { quantile } from "./rng.js";

export function houseOf(s: Scenario): House {
  return { zones: s.zones, links: s.links };
}

export function dataOf(s: Scenario, holdout: number): Data {
  const n = s.zones.length;
  const T = s.outdoor.length;
  // One shared vector object per distinct purifier setting, so caches hit by reference.
  const interned = new Map<string, Float64Array>();
  const perStep: Float64Array[] = [];
  for (let t = 0; t < T; t++) {
    const v = new Float64Array(n);
    for (const r of s.purifierRuns) if (t >= r.fromStep && t < r.toStep) v[r.zone]! += r.cadr;
    const key = Array.from(v).join(",");
    let shared = interned.get(key);
    if (!shared) { shared = v; interned.set(key, v); }
    perStep.push(shared);
  }
  const cadrAt = (t: number): Float64Array => perStep[Math.min(Math.max(t, 0), T - 1)]!;
  const tFit = Math.max(2, Math.min(T, Math.round(T * (1 - holdout))));
  return { house: houseOf(s), dt: s.stepMin / 60, outdoor: s.outdoor, sensors: s.sensors, cadrAt, tFit };
}

export interface FitReport {
  readonly fit: Fit;
  readonly holdout: { n: number; cover50: number; cover90: number; mae: number } | null;
  readonly finf: { median: number; lo: number; hi: number }[];
  readonly allen: { zone: number; finf: number }[];
  readonly seconds: number;
}

export function runFit(s: Scenario, opts: McmcOptions, holdout: number): FitReport {
  const t0 = Date.now();
  const data = dataOf(s, holdout);
  const fit = fitHouse(data, opts);
  const ho = holdout > 0 && data.tFit < s.outdoor.length ? holdoutCoverage(data, fit.samples, opts.seed + 11) : null;
  const finf = infiltrationPosterior(data.house, thin(fit.samples, 400));
  // The baseline only makes sense while no purifier ran, so stop it at the first run.
  const firstRun = s.purifierRuns.length ? Math.min(...s.purifierRuns.map((r) => r.fromStep)) : data.tFit;
  const allen = s.sensors.map((x) => ({ zone: x.zone, finf: allenRecursive(x.pm25, s.outdoor, Math.min(firstRun, data.tFit)) }));
  return { fit, holdout: ho, finf, allen, seconds: (Date.now() - t0) / 1000 };
}

export function episodeOf(s: Scenario): EpisodeSpec {
  return {
    house: houseOf(s), zones: s.zones, occupancy: s.occupancy, dt: s.stepMin / 60,
    outdoor: s.designOutdoor, startHour: s.designStartHour, nightFrom: s.nightFrom, nightTo: s.nightTo,
  };
}

export interface Band {
  readonly lo: Float64Array;
  readonly mid: Float64Array;
  readonly hi: Float64Array;
}

export interface PlanReport {
  readonly units: Unit[];
  readonly result: PlanResult;
  readonly rule: Placement[];
  readonly heldOut: { none: number[]; plan: number[]; rule: number[] };
  readonly vsNone: ReturnType<typeof summarisePaired>;
  readonly vsRule: ReturnType<typeof summarisePaired>;
  readonly usage: ReturnType<typeof usage>;
  readonly ruleUsage: ReturnType<typeof usage>;
  readonly cleanRooms: { zone: number; cadr: number }[];
  /** Per-room 5/50/95 % bands over the design episode: with no purifiers, and with the plan. */
  readonly bandsNone: Band[];
  readonly bandsPlan: Band[];
  /** Hours each room spends in each AQI category under the plan (posterior median path). */
  readonly seconds: number;
}

export interface PlanOptions {
  readonly searchDraws: number;
  readonly checkDraws: number;
  readonly deadlineMs: number;
}

function bands(ex: Exposure, day: ArrayLike<number>, night: ArrayLike<number>): Band[] {
  const T = ex.spec.outdoor.length, n = ex.spec.zones.length;
  const trajs = ex.draws.map((_, k) => ex.trajectory(k, day, night));
  const out: Band[] = [];
  for (let z = 0; z < n; z++) {
    const lo = new Float64Array(T), mid = new Float64Array(T), hi = new Float64Array(T);
    for (let t = 0; t < T; t++) {
      const xs = trajs.map((tr) => tr[t]![z]!);
      lo[t] = quantile(xs, 0.05); mid[t] = quantile(xs, 0.5); hi[t] = quantile(xs, 0.95);
    }
    out.push({ lo, mid, hi });
  }
  return out;
}

export function runPlan(s: Scenario, samples: readonly Params[], opts: PlanOptions): PlanReport {
  const t0 = Date.now();
  const spec = episodeOf(s);
  const n = s.zones.length;
  // Search on one set of posterior draws, judge on a different set, so the
  // reported gain is not flattered by the optimiser fitting its own sample.
  const all = thin(samples, opts.searchDraws + opts.checkDraws);
  const searchSet = all.filter((_, i) => i % 2 === 0).slice(0, opts.searchDraws);
  const checkSet = all.filter((_, i) => i % 2 === 1).slice(0, opts.checkDraws);
  const exSearch = new Exposure(spec, searchSet);
  const units = expandUnits(s.catalogue);
  const result = branchAndBound(exSearch, units, s.limits, { deadlineMs: opts.deadlineMs });
  const rule = ruleOfThumb(exSearch, units, s.limits);
  const exCheck = new Exposure(spec, checkSet.length ? checkSet : searchSet);
  const zero = new Float64Array(n);
  const pv = cadrVectors(n, units, result.placed);
  const rv = cadrVectors(n, units, rule);
  const heldOut = {
    none: exCheck.perDraw(zero, zero),
    plan: exCheck.perDraw(pv.day, pv.night),
    rule: exCheck.perDraw(rv.day, rv.night),
  };
  const occupied = Array.from({ length: n }, (_, z) => z).filter((z) => exCheck.sleptIn[z] || exCheck.dayUsed[z]);
  const cleanRooms = occupied.map((z) => ({ zone: z, cadr: cleanRoomCadr(exCheck, z, s.target, s.confidence) }));
  return {
    units, result, rule, heldOut,
    vsNone: summarisePaired(heldOut.none, heldOut.plan),
    vsRule: summarisePaired(heldOut.rule, heldOut.plan),
    usage: usage(n, units, result.placed),
    ruleUsage: usage(n, units, rule),
    cleanRooms,
    bandsNone: bands(exCheck, zero, zero),
    bandsPlan: bands(exCheck, pv.day, pv.night),
    seconds: (Date.now() - t0) / 1000,
  };
}
