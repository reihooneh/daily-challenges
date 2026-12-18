// Choosing each zone's alert radius and AED-fetch rule.
//
// maximise   sum_z w_z S_z(pi_z)                 (survivors per month)
// subject to sum_z w_z A_z(pi_z) / V <= B        (alerts per volunteer per month)
//
// This is a multiple-choice knapsack. Lagrangian relaxation (Everett 1963;
// Fisher 1981, "The Lagrangian relaxation method for solving integer
// programming problems") prices an alert at lambda, which splits the problem
// into one tiny choice per zone. The dual function g(lambda) bounds the best
// plan from above, so every plan comes with a certificate of how far from
// optimal it can be. A greedy repair spends any budget the dual plan leaves.

import { makeWorld, evaluatePolicy, mean64, var64 } from './outcome.js';

function pickAt(lambda, table, w, V) {
  return table.map((rows, z) => {
    let best = 0, bestVal = -Infinity;
    for (let p = 0; p < rows.length; p++) {
      const val = w[z] * (rows[p].surv - (lambda * rows[p].alerted) / V);
      // Ties go to fewer alerts so lambda -> infinity is the quietest plan.
      if (val > bestVal + 1e-15 || (Math.abs(val - bestVal) <= 1e-15 && rows[p].alerted < rows[best].alerted)) { best = p; bestVal = val; }
    }
    return best;
  });
}

export function planValue(choice, table, w, V) {
  let value = 0, burden = 0;
  choice.forEach((p, z) => { value += w[z] * table[z][p].surv; burden += (w[z] * table[z][p].alerted) / (V || 1); });
  return { value, burden };
}

function dual(lambda, table, w, V, B) {
  const ch = pickAt(lambda, table, w, V);
  const { value, burden } = planValue(ch, table, w, V);
  return { g: value - lambda * (burden - B), choice: ch, value, burden };
}

// table[z][p] = { surv, alerted } for zone z under policy p.
export function lagrangianPlan(table, w, V, B, { iters = 80 } = {}) {
  if (!(V > 0)) {
    const quiet = table.map((rows) => rows.reduce((bi, r, i) => (r.alerted < rows[bi].alerted ? i : bi), 0));
    const pv = planValue(quiet, table, w, 1);
    return { choice: quiet, ...pv, bound: pv.value, gap: 0, lambda: Infinity };
  }
  let ub = Infinity;
  const d0 = dual(0, table, w, V, B);
  ub = Math.min(ub, d0.g);
  if (d0.burden <= B + 1e-12) {
    return { choice: d0.choice, value: d0.value, burden: d0.burden, bound: d0.value, gap: 0, lambda: 0 };
  }
  let lo = 0, hi = 1;
  for (let k = 0; k < 200; k++) {
    const d = dual(hi, table, w, V, B);
    ub = Math.min(ub, d.g);
    if (d.burden <= B + 1e-12) break;
    lo = hi; hi *= 2;
  }
  let feas = dual(hi, table, w, V, B);
  for (let k = 0; k < iters; k++) {
    const mid = 0.5 * (lo + hi);
    const d = dual(mid, table, w, V, B);
    ub = Math.min(ub, d.g);
    if (d.burden <= B + 1e-12) { hi = mid; feas = d; } else lo = mid;
  }
  ub = Math.min(ub, dual(lo, table, w, V, B).g, dual(hi, table, w, V, B).g);
  // Greedy repair: best value per unit of burden that still fits.
  const choice = feas.choice.slice();
  let { value, burden } = planValue(choice, table, w, V);
  for (;;) {
    let bestZ = -1, bestP = -1, bestRatio = 0, bestDv = 0;
    for (let z = 0; z < table.length; z++) {
      const cur = table[z][choice[z]];
      for (let p = 0; p < table[z].length; p++) {
        const dv = w[z] * (table[z][p].surv - cur.surv);
        const db = (w[z] * (table[z][p].alerted - cur.alerted)) / V;
        if (dv <= 1e-15 || burden + db > B + 1e-12) continue;
        const ratio = db <= 0 ? Infinity : dv / db;
        if (ratio > bestRatio || (ratio === bestRatio && dv > bestDv)) { bestRatio = ratio; bestZ = z; bestP = p; bestDv = dv; }
      }
    }
    if (bestZ < 0) break;
    choice[bestZ] = bestP;
    ({ value, burden } = planValue(choice, table, w, V));
  }
  const bound = Math.max(ub, value);
  return { choice, value, burden, bound, gap: bound - value, lambda: hi };
}

// Exhaustive search over every combination: only for checking.
export function bruteForcePlan(table, w, V, B) {
  const Z = table.length, idx = new Array(Z).fill(0);
  let best = null;
  for (;;) {
    const pv = planValue(idx, table, w, V);
    if (pv.burden <= B + 1e-12 && (!best || pv.value > best.value)) best = { choice: idx.slice(), ...pv };
    let z = 0;
    while (z < Z && ++idx[z] === table[z].length) { idx[z] = 0; z++; }
    if (z === Z) break;
  }
  return best;
}

// The burden-survival frontier: plans for a ladder of budgets.
export function frontier(table, w, V, budgets) {
  return budgets.map((B) => { const p = lagrangianPlan(table, w, V, B); return { budget: B, value: p.value, burden: p.burden, gap: p.gap }; });
}

// Score a whole plan (one policy per zone) on fresh worlds, weighted by
// arrests. Returns survivors per 100 arrests with a standard error.
export function scorePlan(ctx, draws, policies, n, seed) {
  const { scenario } = ctx;
  const w = scenario.zones.map((z) => z.arrestsPerMonth);
  const W = w.reduce((a, b) => a + b, 0) || 1;
  let m = 0, v = 0, alerts = 0, volFirst = 0, aedFirst = 0;
  const perZone = [];
  for (let z = 0; z < scenario.zones.length; z++) {
    const s = new Float64Array(n);
    let al = 0, vf = 0, af = 0;
    for (let i = 0; i < n; i++) {
      const world = makeWorld(ctx, z, i, seed, draws[i % draws.length]);
      const e = evaluatePolicy(world, policies[z], scenario.settings);
      s[i] = e.surv; al += e.alerted; vf += e.volunteerFirst; af += e.aedFirst;
    }
    const mz = mean64(s);
    perZone.push({ surv: mz, alerted: al / n, volunteerFirst: vf / n, aedFirst: af / n });
    m += (w[z] / W) * mz; v += (w[z] / W) ** 2 * var64(s) / n;
    alerts += w[z] * al / n; volFirst += (w[z] / W) * vf / n; aedFirst += (w[z] / W) * af / n;
  }
  const V = scenario.zones.reduce((a, z) => a + z.volunteers, 0);
  return { per100: 100 * m, se100: 100 * Math.sqrt(v), burden: V > 0 ? alerts / V : 0, volunteerFirst: volFirst, aedFirst, perZone };
}

// Paired difference between two plans on the same worlds.
export function comparePlans(ctx, draws, plansA, plansB, n, seed) {
  const { scenario } = ctx;
  const w = scenario.zones.map((z) => z.arrestsPerMonth);
  const W = w.reduce((a, b) => a + b, 0) || 1;
  let m = 0, v = 0;
  for (let z = 0; z < scenario.zones.length; z++) {
    const d = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      const world = makeWorld(ctx, z, i, seed, draws[i % draws.length]);
      d[i] = evaluatePolicy(world, plansA[z], scenario.settings).surv - evaluatePolicy(world, plansB[z], scenario.settings).surv;
    }
    m += (w[z] / W) * mean64(d); v += (w[z] / W) ** 2 * var64(d) / n;
  }
  return { diff100: 100 * m, se100: 100 * Math.sqrt(v) };
}

// Value of recruiting K more volunteers in each zone under a fixed plan:
// extra survivors per month, with a paired standard error, and the change
// in alerts per volunteer.
export function recruitmentValue(ctx, draws, policies, K, n, seed) {
  const { scenario } = ctx;
  const Z = scenario.zones.length;
  const w = scenario.zones.map((z) => z.arrestsPerMonth);
  const V = scenario.zones.reduce((a, z) => a + z.volunteers, 0);
  const gain = new Float64Array(Z), gainVar = new Float64Array(Z), extraAlerts = new Float64Array(Z);
  let baseAlerts = 0;
  for (let z = 0; z < Z; z++) {
    const diffs = Array.from({ length: Z }, () => new Float64Array(n));
    let al = 0;
    const addAl = new Float64Array(Z);
    for (let i = 0; i < n; i++) {
      const world = makeWorld(ctx, z, i, seed, draws[i % draws.length], { extraPerZone: K });
      const base = evaluatePolicy(world, policies[z], scenario.settings);
      al += base.alerted;
      for (let y = 0; y < Z; y++) {
        const e = evaluatePolicy(world, policies[z], scenario.settings, y);
        diffs[y][i] = e.surv - base.surv;
        addAl[y] += e.alerted - base.alerted;
      }
    }
    baseAlerts += w[z] * al / n;
    for (let y = 0; y < Z; y++) {
      gain[y] += w[z] * mean64(diffs[y]);
      gainVar[y] += w[z] * w[z] * var64(diffs[y]) / n;
      extraAlerts[y] += w[z] * addAl[y] / n;
    }
  }
  const baseBurden = V > 0 ? baseAlerts / V : 0;
  return scenario.zones.map((zn, y) => ({
    zone: zn.name,
    survivorsPerYear: 12 * gain[y],
    se: 12 * Math.sqrt(gainVar[y]),
    burdenAfter: (baseAlerts + extraAlerts[y]) / (V + K),
    burdenBefore: baseBurden,
  }));
}
