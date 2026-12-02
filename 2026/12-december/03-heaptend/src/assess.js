// Compliance layer: the rules an operator records from one probe, and what the whole
// mass actually experienced (parcel by parcel), each as a probability over the posterior.
import { wilson } from './stats.js';

const MAX_GAP_H = 6; // readings further apart than this break a "continuous" hot run

/**
 * Probe-record rules on a temperature series [{t, temp}] (sorted) and the turn times.
 * AS 4454-style: count turns that were preceded by >= hotHours continuously at >= hotTemp.
 * US EPA 40 CFR 503 PFRP (windrows): >= epaDays at >= hotTemp with >= epaTurns turns in that time.
 */
export function recordRules(series, turns, rules) {
  // continuous hot runs as [start, end] intervals
  const runs = [];
  let start = null, last = null;
  for (const { t, temp } of series) {
    const hot = temp >= rules.hotTemp;
    if (hot && start !== null && t - last <= MAX_GAP_H) { last = t; continue; }
    if (start !== null) runs.push([start, last]);
    start = hot ? t : null; last = hot ? t : null;
  }
  if (start !== null) runs.push([start, last]);
  // a turn "qualifies" if, just before it, the probe had been hot for hotHours without a
  // break, counting only time since the previous turn
  let qualifyingTurns = 0, prevTurn = -Infinity;
  for (const tt of turns) {
    for (const [a, b] of runs) {
      if (b >= tt - MAX_GAP_H && a <= tt && tt - Math.max(a, prevTurn) >= rules.hotHours - 1e-9) { qualifyingTurns++; break; }
    }
    prevTurn = tt;
  }
  let epaPass = false, longestHotDays = 0;
  for (const [a, b] of runs) {
    const days = (b - a) / 24;
    longestHotDays = Math.max(longestHotDays, days);
    const inside = turns.filter((tt) => tt >= a && tt <= b).length;
    if (days >= rules.epaDays - 1e-9 && inside >= rules.epaTurns) epaPass = true;
  }
  return {
    qualifyingTurns, asPass: qualifyingTurns >= rules.needPeriods,
    longestHotDays, epaPass, hotRuns: runs,
  };
}

/** Whole-mass outcome for one simulated pile. */
export function massOutcome(pile) {
  const { rules, kill } = pile.model;
  const n = pile.lr.length;
  let killed = 0, hotOnce = 0, periods = 0;
  for (let p = 0; p < n; p++) {
    if (pile.lr[p] >= kill.targetLog) killed++;
    if (pile.everQual[p]) hotOnce++;
    if (pile.periods[p] >= rules.needPeriods) periods++;
  }
  const fracKilled = killed / n;
  return {
    fracKilled, fracHotOnce: hotOnce / n, fracPeriods: periods / n,
    success: fracKilled >= rules.massGoal,
  };
}

/** Summarises outcomes across posterior members. */
export function summariseOutcomes(outcomes) {
  const m = outcomes.length;
  const succ = outcomes.filter((o) => o.success).length;
  const mean = (key) => outcomes.reduce((s, o) => s + o[key], 0) / m;
  const sorted = (key) => outcomes.map((o) => o[key]).sort((a, b) => a - b);
  const q = (arr, p) => arr[Math.min(arr.length - 1, Math.max(0, Math.round(p * (arr.length - 1))))];
  const k = sorted('fracKilled');
  return {
    members: m,
    pSuccess: succ / m,
    pInterval: wilson(succ, m),
    killedMean: mean('fracKilled'), killed05: q(k, 0.05), killed95: q(k, 0.95),
    hotOnceMean: mean('fracHotOnce'), periodsMean: mean('fracPeriods'),
  };
}

/** Histogram of parcel log reductions (bins: <1, 1-2, ..., >= cap). */
export function lrHistogram(piles, cap = 12) {
  const bins = new Float64Array(cap + 1);
  let total = 0;
  for (const p of piles) for (const v of p.lr) { bins[Math.min(cap, Math.max(0, Math.floor(v)))]++; total++; }
  return Array.from(bins, (b) => b / total);
}
