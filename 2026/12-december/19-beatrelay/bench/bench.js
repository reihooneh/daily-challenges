// Timings for each stage on the synthetic town (396 nodes, 662 streets,
// 14 AEDs, 6 zones, 18 months of alerts).
import { performance } from 'node:perf_hooks';
import { Rng } from '../src/rng.js';
import { rpg1 } from '../src/polyagamma.js';
import { buildTown, simulateAlerts } from '../src/synth.js';
import { fitPosterior } from '../src/inference.js';
import { makeContext, scoreZone, policyGrid } from '../src/outcome.js';
import { lagrangianPlan, bruteForcePlan } from '../src/optimise.js';
import { runAnalysis } from '../src/cli.js';

function time(label, fn, reps = 1) {
  const t0 = performance.now();
  let out;
  for (let i = 0; i < reps; i++) out = fn();
  const ms = (performance.now() - t0) / reps;
  console.log(`${label.padEnd(48)} ${ms.toFixed(ms < 10 ? 2 : 0).padStart(9)} ms`);
  return out;
}

const { scenario, net } = buildTown(7);
const alerts = simulateAlerts(scenario, net, 18, 7);
const vols = alerts.reduce((a, x) => a + x.vols.length, 0);
console.log(`town: ${scenario.n} nodes, ${scenario.edges.length} streets; log: ${alerts.length} alerts, ${vols} volunteer rows\n`);

time('Dijkstra from every node (396 runs)', () => { for (let s = 0; s < net.n; s++) net.dijkstra(s); });
const r = new Rng(1);
time('100,000 Polya-Gamma draws', () => { for (let i = 0; i < 1e5; i++) rpg1(1.5, r); });
const fit = time('posterior: 4 chains x 1,500 sweeps', () => fitPosterior(scenario, alerts, { seed: 1 }));
const grid = policyGrid();
const ctx = makeContext(scenario, net, 2000);
const table = time(`score ${grid.length} policies x 6 zones x 600 arrests`, () => scenario.zones.map((_, z) => scoreZone(ctx, fit.draws, z, grid, 600, 1)));
const w = scenario.zones.map((z) => z.arrestsPerMonth);
time('Lagrangian plan (6 zones x 36 policies)', () => lagrangianPlan(table, w, 125, 2), 50);
const small = table.slice(0, 4).map((rows) => rows.filter((_, i) => i % 3 === 0));
time('brute force, 4 zones x 12 policies (20,736 plans)', () => bruteForcePlan(small, w.slice(0, 4), 125, 1.5));
time('Lagrangian on the same 4 x 12', () => lagrangianPlan(small, w.slice(0, 4), 125, 1.5), 50);
time('full analysis (fit, plan, recruit, map)', () => runAnalysis(scenario, net, alerts, { seed: 1 }));
