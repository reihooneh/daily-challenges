// Validation on synthetic schemes where the truth is known.
// Part A: do the 90 % posterior intervals cover the true parameters about
//         90 % of the time, and how biased is the usual censoring-blind fit?
// Part B: at the town's alert budget, how many arrests survive under the
//         plan Beatrelay makes from the log, against the common fixed-radius
//         rules (at their own, higher burden), the best single rule within
//         the budget, and the oracle plan made from the true parameters?

import { buildTown, simulateAlerts, truthDraw, TRUTH } from './synth.js';
import { fitPosterior } from './inference.js';
import { makeContext, scoreZone, policyGrid, NEVER_FETCH } from './outcome.js';
import { lagrangianPlan, scorePlan } from './optimise.js';

export function inferenceCoverage({ reps = 20, months = 10, seed = 1000, chains = 2, iters = 700, warmup = 200 } = {}) {
  const { scenario, net } = buildTown(7);
  const truth = [...TRUTH.beta, ...TRUTH.alpha, TRUTH.sigma];
  const hits = new Array(6).fill(0), width = new Array(6).fill(0), err = new Array(6).fill(0);
  const naiveErr = [0, 0, 0];
  let maxRhat = 0;
  for (let r = 0; r < reps; r++) {
    const alerts = simulateAlerts(scenario, net, months, seed + r);
    const fit = fitPosterior(scenario, alerts, { chains, iters, warmup, seed: seed + r, keep: 100 });
    fit.summary.forEach((s, j) => {
      if (s.q05 <= truth[j] && truth[j] <= s.q95) hits[j]++;
      width[j] += s.q95 - s.q05;
      err[j] += s.q50 - truth[j];
      maxRhat = Math.max(maxRhat, s.rhat);
    });
    if (fit.naive) for (let j = 0; j < 3; j++) naiveErr[j] += fit.naive[j] - truth[3 + j];
  }
  return {
    reps,
    coverage: hits.map((h) => h / reps),
    meanWidth: width.map((w) => w / reps),
    bias: err.map((e) => e / reps),
    naiveBias: naiveErr.map((e) => e / reps),
    maxRhat,
  };
}

export function decisionStudy({ months = 18, seed = 77, sims = 600, evalSims = 3000, baselineRadius = 1000 } = {}) {
  const { scenario, net } = buildTown(7);
  const Z = scenario.zones.length;
  const alerts = simulateAlerts(scenario, net, months, seed);
  const fit = fitPosterior(scenario, alerts, { seed, chains: 2, iters: 900, warmup: 300, keep: 300 });
  const grid = policyGrid();
  const ctx = makeContext(scenario, net, Math.max(...grid.map((p) => p.r)));
  const truth = [truthDraw(Z)];
  const w = scenario.zones.map((z) => z.arrestsPerMonth);
  const V = scenario.zones.reduce((a, z) => a + z.volunteers, 0);
  const baseline = scenario.zones.map(() => ({ r: baselineRadius, D: NEVER_FETCH }));
  const none = scenario.zones.map(() => ({ r: 0, D: NEVER_FETCH }));
  const evalSeed = seed + 999;
  const baseScore = scorePlan(ctx, truth, baseline, evalSims, evalSeed);
  const B = scenario.settings.budget;

  const planFrom = (draws, s) => {
    const table = scenario.zones.map((_, z) => scoreZone(ctx, draws, z, grid, sims, s));
    const p = lagrangianPlan(table, w, V, B);
    return p.choice.map((c) => grid[c]);
  };
  // The best single rule used everywhere, chosen with the truth at the same
  // budget: isolates the value of tailoring rules zone by zone.
  const truthTable = scenario.zones.map((_, z) => scoreZone(ctx, truth, z, grid, sims, seed + 4));
  let bestUniform = null, bestVal = -Infinity;
  grid.forEach((pol, p) => {
    let v = 0, b = 0;
    for (let z = 0; z < Z; z++) { v += w[z] * truthTable[z][p].surv; b += w[z] * truthTable[z][p].alerted / V; }
    if (b <= B && v > bestVal) { bestVal = v; bestUniform = pol; }
  });
  const fetchBaseline = scenario.zones.map(() => ({ r: baselineRadius, D: 300 }));
  const oracle = planFrom(truth, seed + 1);
  const learned = planFrom(fit.draws, seed + 2);
  let naivePlan = null;
  if (fit.naive) {
    const naiveDraws = fit.draws.map((d) => ({ ...d, alpha: [fit.naive[0], fit.naive[1]], sigma: fit.naive[2] }));
    naivePlan = planFrom(naiveDraws, seed + 3);
  }
  const score = (pl) => scorePlan(ctx, truth, pl, evalSims, evalSeed);
  return {
    budget: B,
    none: score(none),
    baseline: baseScore,
    fetchBaseline: score(fetchBaseline),
    uniformLabel: bestUniform,
    uniform: score(scenario.zones.map(() => bestUniform)),
    learned: score(learned),
    oracle: score(oracle),
    naive: naivePlan ? score(naivePlan) : null,
  };
}
