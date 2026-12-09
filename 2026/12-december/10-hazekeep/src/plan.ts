// Deciding where the purifiers go and how fast they run.
//
// The objective is the occupancy-weighted PM2.5 the household breathes over a design
// smoke episode, averaged over posterior draws of the house (a sample-average
// approximation of the posterior expected exposure; Kleywegt, Shapiro &
// Homem-de-Mello 2002, SIAM J. Optim. 12:479). Each unit can be left in the box or
// put in a room with a day speed and a night speed (or off at night). Constraints:
// budget, total watts, and the combined noise of the units in each occupied room
// (night limit in rooms slept in, day limit elsewhere).
//
// Exact search is depth-first branch and bound. The bound rests on monotonicity:
// A is a Metzler matrix and B ≥ 0, so the room concentrations form a cooperative
// (monotone) system — more CADR anywhere can only lower every room's concentration
// (Smith 1995, "Monotone Dynamical Systems", Ch. 3). Giving every room ALL of the
// unplaced units' CADR at once therefore under-estimates any completion's exposure.

import { simulate, StepCache, type House, type Params } from "./model.js";
import { inWindow, peopleAt, type Limits, type Model, type Occupancy, type Zone } from "./input.js";
import { mean, quantile } from "./rng.js";

export interface Unit {
  readonly model: number;
  readonly name: string;
  readonly price: number;
  readonly speeds: Model["speeds"];
}

/** A placed unit: room, day speed index, night speed index (−1 = off at night). */
export interface Placement {
  readonly unit: number;
  readonly zone: number;
  readonly day: number;
  readonly night: number;
}

export interface EpisodeSpec {
  readonly house: House;
  readonly zones: readonly Zone[];
  readonly occupancy: readonly Occupancy[];
  readonly dt: number;
  readonly outdoor: Float64Array;
  readonly startHour: number;
  readonly nightFrom: number;
  readonly nightTo: number;
}

/** Combine sound levels from several sources in one room (incoherent energy sum). */
export function combineDba(levels: readonly number[]): number {
  if (levels.length === 0) return -Infinity;
  return 10 * Math.log10(levels.reduce((s, l) => s + 10 ** (l / 10), 0));
}

export class Exposure {
  readonly people: Float64Array[];
  readonly night: boolean[];
  readonly totalPeople: number;
  readonly sleptIn: boolean[];
  readonly dayUsed: boolean[];
  private readonly caches: StepCache[];
  evaluations = 0;

  constructor(readonly spec: EpisodeSpec, readonly draws: readonly Params[]) {
    const T = spec.outdoor.length;
    this.people = [];
    this.night = [];
    let tot = 0;
    const n = spec.zones.length;
    this.sleptIn = new Array<boolean>(n).fill(false);
    this.dayUsed = new Array<boolean>(n).fill(false);
    for (let t = 0; t < T; t++) {
      const h = spec.startHour + t * spec.dt;
      const p = peopleAt(spec, h);
      const isNight = inWindow(h, spec.nightFrom, spec.nightTo);
      this.people.push(p);
      this.night.push(isNight);
      p.forEach((v, z) => {
        tot += v;
        if (v > 0) { if (isNight) this.sleptIn[z] = true; else this.dayUsed[z] = true; }
      });
    }
    this.totalPeople = tot;
    this.caches = draws.map((p) => new StepCache(spec.house, p, spec.dt, false));
  }

  /** Trajectories for one draw under given day/night per-room CADR. */
  trajectory(drawIndex: number, day: ArrayLike<number>, night: ArrayLike<number>): Float64Array[] {
    const s = this.spec;
    day = Float64Array.from(day);
    night = Float64Array.from(night);
    return simulate(s.house, this.draws[drawIndex]!, s.dt, s.outdoor, (t) => (this.night[t] ? night : day), this.caches[drawIndex]);
  }

  /** Occupancy-weighted mean PM2.5 (µg/m³) for each draw. Allocation-free inner loop. */
  perDraw(day: ArrayLike<number>, night: ArrayLike<number>): number[] {
    this.evaluations++;
    const out: number[] = [];
    const n = this.spec.zones.length;
    const T = this.spec.outdoor.length;
    const u = this.spec.outdoor;
    // Fresh vector objects per call would defeat the by-reference cache; copy into stable ones.
    const dv = Float64Array.from(day), nv = Float64Array.from(night);
    let x = new Float64Array(n), y = new Float64Array(n);
    for (let k = 0; k < this.draws.length; k++) {
      const c = this.caches[k]!;
      const dD = c.get(dv), dN = c.get(nv);
      x.set(c.steady(this.night[0] ? nv : dv, u[0]!));
      let s = 0;
      for (let t = 0; t < T; t++) {
        const p = this.people[t]!;
        for (let z = 0; z < n; z++) s += p[z]! * x[z]!;
        if (t + 1 >= T) break;
        const d = this.night[t] ? dN : dD;
        const ut = 0.5 * (u[t]! + u[t + 1]!);
        const Ph = d.Phi.d, G = d.Gam;
        for (let i = 0; i < n; i++) {
          let acc = G[i]! * ut;
          const o = i * n;
          for (let j = 0; j < n; j++) acc += Ph[o + j]! * x[j]!;
          y[i] = acc;
        }
        const tmp = x; x = y; y = tmp;
      }
      out.push(this.totalPeople > 0 ? s / this.totalPeople : 0);
    }
    return out;
  }

  value(day: ArrayLike<number>, night: ArrayLike<number>): number {
    return mean(this.perDraw(day, night));
  }
}

export function expandUnits(catalogue: readonly Model[]): Unit[] {
  const units: Unit[] = [];
  catalogue.forEach((m, i) => {
    for (let c = 0; c < m.count; c++) units.push({ model: i, name: m.name, price: m.price, speeds: m.speeds });
  });
  // Largest units first: they matter most, so good incumbents appear early.
  const best = (u: Unit): number => Math.max(...u.speeds.map((s) => s.cadr));
  return units.sort((x, y) => best(y) - best(x) || x.model - y.model);
}

export function cadrVectors(n: number, units: readonly Unit[], placed: readonly Placement[]): { day: Float64Array; night: Float64Array } {
  const day = new Float64Array(n), night = new Float64Array(n);
  for (const p of placed) {
    const u = units[p.unit]!;
    day[p.zone]! += u.speeds[p.day]!.cadr;
    if (p.night >= 0) night[p.zone]! += u.speeds[p.night]!.cadr;
  }
  return { day, night };
}

export interface Usage {
  readonly price: number;
  readonly watts: number;
  readonly dayDba: number[];
  readonly nightDba: number[];
}

export function usage(n: number, units: readonly Unit[], placed: readonly Placement[]): Usage {
  let price = 0, wDay = 0, wNight = 0;
  const dayL: number[][] = Array.from({ length: n }, () => []);
  const nightL: number[][] = Array.from({ length: n }, () => []);
  for (const p of placed) {
    const u = units[p.unit]!;
    price += u.price;
    const sd = u.speeds[p.day]!;
    wDay += sd.watts;
    dayL[p.zone]!.push(sd.dba);
    if (p.night >= 0) {
      const sn = u.speeds[p.night]!;
      wNight += sn.watts;
      nightL[p.zone]!.push(sn.dba);
    }
  }
  return { price, watts: Math.max(wDay, wNight), dayDba: dayL.map(combineDba), nightDba: nightL.map(combineDba) };
}

export function feasible(u: Usage, lim: Limits, sleptIn: readonly boolean[], _dayUsed: readonly boolean[]): boolean {
  if (u.price > lim.budget + 1e-9 || u.watts > lim.watts + 1e-9) return false;
  // Night limit in rooms someone sleeps in; the general limit everywhere, any time
  // (sound carries through open doors, so an empty hall is not a free place for a loud unit).
  for (let z = 0; z < u.dayDba.length; z++) {
    if (sleptIn[z] && u.nightDba[z]! > lim.nightDba + 1e-9) return false;
    if (Math.max(u.dayDba[z]!, u.nightDba[z]!) > lim.dayDba + 1e-9) return false;
  }
  return true;
}

/** Every way to place one unit (skip is represented by null and tried last). */
function optionsFor(u: Unit, nZones: number, unitIndex: number): (Placement | null)[] {
  const out: (Placement | null)[] = [];
  for (let z = 0; z < nZones; z++) {
    for (let d = u.speeds.length - 1; d >= 0; d--) {
      for (let nt = u.speeds.length - 1; nt >= -1; nt--) out.push({ unit: unitIndex, zone: z, day: d, night: nt });
    }
  }
  out.push(null);
  return out;
}

export interface PlanResult {
  readonly placed: Placement[];
  readonly value: number;
  readonly proven: boolean;
  readonly nodes: number;
  readonly evaluations: number;
}

export interface SearchOptions {
  readonly deadlineMs?: number;
}

/** Greedy: place units one by one, each in its best feasible spot. */
export function greedyPlan(ex: Exposure, units: readonly Unit[], lim: Limits): PlanResult {
  const n = ex.spec.zones.length;
  const placed: Placement[] = [];
  let cur = valueOf(ex, units, placed);
  for (let i = 0; i < units.length; i++) {
    let best: Placement | null = null, bestV = cur;
    for (const opt of optionsFor(units[i]!, n, i)) {
      if (!opt) continue;
      const trial = [...placed, opt];
      if (!feasible(usage(n, units, trial), lim, ex.sleptIn, ex.dayUsed)) continue;
      const v = valueOf(ex, units, trial);
      if (v < bestV - 1e-12) { bestV = v; best = opt; }
    }
    if (best) { placed.push(best); cur = bestV; }
  }
  return { placed, value: cur, proven: false, nodes: 0, evaluations: ex.evaluations };
}

function valueOf(ex: Exposure, units: readonly Unit[], placed: readonly Placement[]): number {
  const { day, night } = cadrVectors(ex.spec.zones.length, units, placed);
  return ex.value(day, night);
}

/**
 * Exact branch and bound in two layers.
 *  1. Rooms: each unit goes in a room or stays in the box. A partial assignment is
 *     pruned if it cannot be made feasible even at the quietest settings, or if the
 *     monotone bound (placed units flat out, every unplaced unit's CADR in every room)
 *     cannot beat the best plan so far.
 *  2. Speeds: for a full room assignment, only *maximal* feasible speed settings are
 *     evaluated — ones where no single unit could go one step faster (day or night)
 *     and stay within the limits. By monotonicity a non-maximal setting is never better.
 * Falls back to the best plan found if the deadline passes (reported as not proven).
 */
export function branchAndBound(ex: Exposure, units: readonly Unit[], lim: Limits, opts: SearchOptions = {}): PlanResult {
  const n = ex.spec.zones.length;
  const t0 = Date.now();
  const incumbent = greedyPlan(ex, units, lim);
  let best = incumbent.placed.slice();
  let bestV = incumbent.value;
  let nodes = 0;
  let timedOut = false;
  const top = units.map((u) => u.speeds.length - 1);
  const maxCadr = units.map((u) => Math.max(...u.speeds.map((s) => s.cadr)));
  const remaining = new Float64Array(units.length + 1);
  for (let i = units.length - 1; i >= 0; i--) remaining[i] = remaining[i + 1]! + maxCadr[i]!;
  const room: number[] = new Array<number>(units.length).fill(n); // n = in the box
  const late = (): boolean => {
    if (opts.deadlineMs !== undefined && Date.now() - t0 > opts.deadlineMs) timedOut = true;
    return timedOut;
  };
  const ok = (placed: readonly Placement[]): boolean => feasible(usage(n, units, placed), lim, ex.sleptIn, ex.dayUsed);

  const speeds = (assigned: readonly number[]): void => {
    // Upper bound for this assignment: everything flat out, limits ignored.
    const flat = assigned.map((u) => ({ unit: u, zone: room[u]!, day: top[u]!, night: top[u]! }));
    const fv = cadrVectors(n, units, flat);
    if (ex.value(fv.day, fv.night) >= bestV - 1e-12) return;
    const cur: Placement[] = [];
    const recS = (k: number): void => {
      if (late()) return;
      if (k === assigned.length) {
        // maximality: no single unit can step up and stay feasible
        for (let j = 0; j < cur.length; j++) {
          const p = cur[j]!;
          if (p.day < top[p.unit]! && ok(cur.map((q, i) => (i === j ? { ...q, day: q.day + 1 } : q)))) return;
          if (p.night < top[p.unit]! && ok(cur.map((q, i) => (i === j ? { ...q, night: q.night + 1 } : q)))) return;
        }
        nodes++;
        const { day, night } = cadrVectors(n, units, cur);
        const v = ex.value(day, night);
        if (v < bestV - 1e-12) { bestV = v; best = cur.slice(); }
        return;
      }
      const u = assigned[k]!;
      for (let d = top[u]!; d >= 0; d--) {
        for (let nt = top[u]!; nt >= -1; nt--) {
          cur.push({ unit: u, zone: room[u]!, day: d, night: nt });
          // the rest at their quietest: if even that fails, this branch is dead
          const rest = assigned.slice(k + 1).map((w) => ({ unit: w, zone: room[w]!, day: 0, night: -1 }));
          if (ok([...cur, ...rest])) recS(k + 1);
          cur.pop();
        }
      }
    };
    recS(0);
  };

  const recR = (i: number): void => {
    if (late()) return;
    nodes++;
    const assigned = room.slice(0, i).map((z, u) => (z < n ? u : -1)).filter((u) => u >= 0);
    const quiet = assigned.map((u) => ({ unit: u, zone: room[u]!, day: 0, night: -1 }));
    if (!ok(quiet)) return;
    if (i === units.length) { speeds(assigned); return; }
    const flat = assigned.map((u) => ({ unit: u, zone: room[u]!, day: top[u]!, night: top[u]! }));
    const fv = cadrVectors(n, units, flat);
    const R = remaining[i]!;
    if (ex.value(fv.day.map((v) => v + R), fv.night.map((v) => v + R)) >= bestV - 1e-12) return;
    // Identical units are interchangeable: rooms in non-decreasing order (the box last).
    const from = i > 0 && units[i - 1]!.model === units[i]!.model ? room[i - 1]! : 0;
    for (let z = from; z <= n; z++) {
      room[i] = z;
      recR(i + 1);
    }
    room[i] = n;
  };
  recR(0);
  return { placed: best, value: bestV, proven: !timedOut, nodes, evaluations: ex.evaluations };
}

/** Exhaustive enumeration (tests and small checks only). */
export function bruteForce(ex: Exposure, units: readonly Unit[], lim: Limits): PlanResult {
  const n = ex.spec.zones.length;
  const options = units.map((u, i) => optionsFor(u, n, i));
  let best: Placement[] = [], bestV = Infinity, nodes = 0;
  const rec = (i: number, placed: Placement[]): void => {
    if (i === units.length) {
      nodes++;
      if (!feasible(usage(n, units, placed), lim, ex.sleptIn, ex.dayUsed)) return;
      const v = valueOf(ex, units, placed);
      if (v < bestV - 1e-12) { bestV = v; best = placed.slice(); }
      return;
    }
    for (const o of options[i]!) rec(i + 1, o ? [...placed, o] : placed);
  };
  rec(0, []);
  return { placed: best, value: bestV, proven: true, nodes, evaluations: ex.evaluations };
}

/**
 * What people are usually told (US EPA "Guide to Air Cleaners in the Home", 2018):
 * put a purifier where you spend the most time, run it as high as you can stand.
 * Units are bought in catalogue order while the budget lasts; each goes to the most
 * person-hours room without one, at the fastest speed the noise limits allow.
 */
export function ruleOfThumb(ex: Exposure, units: readonly Unit[], lim: Limits): Placement[] {
  const n = ex.spec.zones.length;
  const hours = new Float64Array(n);
  for (const p of ex.people) p.forEach((v, z) => (hours[z]! += v));
  const order = Array.from({ length: n }, (_, z) => z).sort((x, y) => hours[y]! - hours[x]!);
  const placed: Placement[] = [];
  const byCatalogue = units.map((u, i) => ({ u, i })).sort((x, y) => x.u.model - y.u.model);
  let r = 0;
  for (const { u, i } of byCatalogue) {
    if (r >= order.length || hours[order[r]!]! <= 0) break;
    const z = order[r]!;
    let chosen: Placement | null = null;
    for (let d = u.speeds.length - 1; d >= 0 && !chosen; d--) {
      for (let nt = u.speeds.length - 1; nt >= -1 && !chosen; nt--) {
        const trial = [...placed, { unit: i, zone: z, day: d, night: nt }];
        if (feasible(usage(n, units, trial), lim, ex.sleptIn, ex.dayUsed)) chosen = trial[trial.length - 1]!;
      }
    }
    if (chosen) { placed.push(chosen); r++; }
  }
  return placed;
}

export interface Comparison {
  readonly none: number[];
  readonly plan: number[];
  readonly rule: number[];
}

/** Paired summary of exposure across held-out posterior draws. */
export function summarisePaired(a: readonly number[], b: readonly number[]): { meanDiff: number; lo: number; hi: number; pBetter: number } {
  const d = a.map((x, i) => x - b[i]!);
  return { meanDiff: mean(d), lo: quantile(d, 0.05), hi: quantile(d, 0.95), pBetter: d.filter((x) => x > 0).length / d.length };
}

/** Highest rolling-24h mean in room z (or the whole-run mean if shorter than a day). */
export function worst24h(traj: readonly Float64Array[], z: number, dt: number): number {
  const w = Math.max(1, Math.min(traj.length, Math.round(24 / dt)));
  let s = 0;
  for (let t = 0; t < w; t++) s += traj[t]![z]!;
  let best = s / w;
  for (let t = w; t < traj.length; t++) {
    s += traj[t]![z]! - traj[t - w]![z]!;
    best = Math.max(best, s / w);
  }
  return best;
}

/**
 * Clean-air room sizing: the smallest always-on CADR in room z such that, with the
 * stated confidence over the posterior, its worst 24-hour mean stays at or below the
 * target. Monotonicity makes the probability non-decreasing in CADR, so bisection works.
 */
export function cleanRoomCadr(ex: Exposure, z: number, target: number, confidence: number, maxCadr = 20000): number {
  const n = ex.spec.zones.length;
  const ok = (c: number): boolean => {
    const v = new Float64Array(n);
    v[z] = c;
    const worst = ex.draws.map((_, k) => worst24h(ex.trajectory(k, v, v), z, ex.spec.dt));
    return quantile(worst, confidence) <= target;
  };
  if (ok(0)) return 0;
  if (!ok(maxCadr)) return Infinity;
  let lo = 0, hi = maxCadr;
  for (let it = 0; it < 40 && hi - lo > 0.5; it++) {
    const mid = 0.5 * (lo + hi);
    if (ok(mid)) hi = mid; else lo = mid;
  }
  return hi;
}

export const M3H_PER_CFM = 1.69901;
