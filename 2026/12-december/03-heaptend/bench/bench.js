// Benchmark and calibration report: solver accuracy against an exact solution, speed,
// coverage of the 90% intervals on synthetic piles, and the beam search against brute force.
// Run: node bench/bench.js [--quick]
import { loadModel, parseLog, buildModel } from '../src/input.js';
import { Pile } from '../src/pile.js';
import { synthesise } from '../src/synth.js';
import { fitPile } from '../src/fit.js';
import { makeEnsemble, beamPlan, brutePlan } from '../src/planner.js';
import { table } from '../src/plot.js';

const quick = process.argv.includes('--quick');
const example = new URL('../examples/windrow.json', import.meta.url).pathname;
const ms = (t0) => Date.now() - t0;

// 1. conduction against the exact eigenmode decay on a rectangle with 0 C faces
function eigenError(cell, dtH, hours) {
  const m = buildModel({
    pile: { baseWidth: 1.2, topWidth: 1.2, height: 0.8, cell },
    site: { ambientMean: 0, ambientSwing: 0, ground: 0, groundR: 0 }, start: { temperature: 0 }, kinetics: { vigorSd: 0 },
  });
  m.site.surfaceH = 1e12;
  const p = new Pile(m, { kmax: 0.005, vent: 1e-9, dOx: 1e-4, degradable: 0.05 });
  p.S.fill(0);
  const g = p.grid;
  const mode = (k) => Math.sin((Math.PI * (g.x[k] + 0.6)) / 1.2) * Math.sin((Math.PI * g.y[k]) / 0.8);
  for (let k = 0; k < g.n; k++) p.T[k] = 50 * mode(k);
  const t0 = Date.now();
  for (let s = 0; s < hours / dtH; s++) p.step(dtH, null);
  const elapsed = ms(t0);
  const decay = Math.exp(-(m.material.conductivity / p.cv) * Math.PI ** 2 * (1 / 1.44 + 1 / 0.64) * hours * 3600);
  let err = 0;
  for (let k = 0; k < g.n; k++) err = Math.max(err, Math.abs(p.T[k] - 50 * decay * mode(k)));
  return { err: err / (50 * decay), elapsed, cells: g.n };
}

const out = ['# Heaptend benchmark', ''];
out.push('## 1. Heat solver vs the exact solution (48 h of conduction, rectangle, 0 °C faces)', '');
const rows1 = [];
for (const [cell, dt] of [[0.2, 4], [0.1, 2], [0.05, 1], [0.05, 0.25]]) {
  const r = eigenError(cell, dt, 48);
  rows1.push([`${cell * 100} cm`, `${dt} h`, r.cells, `${(100 * r.err).toFixed(2)}%`, `${r.elapsed} ms`]);
}
out.push('```', table(['cell', 'step', 'cells', 'max error', 'time'], rows1), '```', '');

// 2. raw speed
const model = loadModel(example);
{
  const p = new Pile(model, model.truth);
  const t0 = Date.now();
  for (let h = 0; h < 24 * 30; h++) p.step(1, null);
  const t = ms(t0);
  out.push('## 2. Speed', '');
  out.push(`One 30-day replay of the example pile (${p.grid.n} cells, 1 h steps): ${t} ms → ${((p.grid.n * 720) / (t / 1000) / 1e6).toFixed(1)} million cell-updates per second.`, '');
}

// 3. calibration of the 90% intervals
out.push('## 3. Do the 90% intervals hold the truth?', '');
const seeds = quick ? [1, 2, 3] : [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
const rows3 = [];
for (const [label, vs] of [['model exactly right (no vigour wander)', 0], ['real piles wander (vigour sd 0.25, unmodelled in the fit)', 0.25]]) {
  let hit = 0, total = 0, time = 0, essSum = 0;
  const per = { kmax: 0, vent: 0, dOx: 0, degradable: 0 };
  for (const seed of seeds) {
    const m = loadModel(example);
    m.kinetics.vigorSd = vs;
    const log = parseLog(synthesise(m, { days: 7, every: 6, seed }).csv, m);
    const t0 = Date.now();
    const fit = fitPile(m, log, { samples: 200 });
    time += ms(t0); essSum += fit.ess;
    for (const [k, v] of Object.entries(fit.params)) {
      total++;
      if (m.truth[k] >= v.q05 && m.truth[k] <= v.q95) { hit++; per[k]++; }
    }
  }
  rows3.push([label, `${hit}/${total} (${((100 * hit) / total).toFixed(0)}%)`,
    Object.entries(per).map(([k, v]) => `${k} ${v}/${seeds.length}`).join(', '), `${(time / seeds.length / 1000).toFixed(1)} s`, (essSum / seeds.length).toFixed(0)]);
}
out.push('```', table(['synthetic piles', 'inside 90% interval', 'by parameter', 'fit time', 'mean ESS'], rows3), '```', '');

// 4. planner vs brute force
out.push('## 4. Beam search vs exhaustive search', '');
{
  const m = loadModel(example);
  m.pile.cell = 0.2;
  const log = parseLog(synthesise(m, { days: 6, every: 6, seed: 5 }).csv, m);
  const fit = fitPile(m, log, { samples: 60 });
  const ens = makeEnsemble(fit, 6, 3);
  const opts = { horizonDays: 9, hour: 8, minGapDays: 1, maxTurns: 4 };
  let t0 = Date.now();
  const brute = brutePlan(m, fit, ens, opts);
  const tb = ms(t0);
  const rows4 = [['brute force', brute.evaluated + ' schedules', `${tb} ms`, brute.frontier.map((r) => (100 * r.outcome.pSuccess).toFixed(0)).join(' / '), '-']];
  for (const width of [1, 2, 4]) {
    t0 = Date.now();
    const b = beamPlan(m, fit, ens, { ...opts, width });
    const t = ms(t0);
    const gap = Math.max(...brute.frontier.map((r, i) => r.outcome.killedMean - (b.frontier[i]?.outcome.killedMean ?? 0)));
    rows4.push([`beam, width ${width}`, b.expanded + ' branches', `${t} ms`, b.frontier.map((r) => (100 * r.outcome.pSuccess).toFixed(0)).join(' / '), `${(100 * gap).toFixed(2)} pts`]);
  }
  out.push(`${opts.horizonDays} days, turns at most ${opts.maxTurns}, ${ens.piles.length} posterior piles, ${fit.grid.n}-cell grid.`, '');
  out.push('```', table(['method', 'work', 'time', 'P(success) % for 0/1/2/3/4 turns', 'worst shortfall in mass treated'], rows4), '```', '');
}

// 5. the example end to end
{
  const m = loadModel(example);
  const log = parseLog(synthesise(m, { days: 7, every: 6, seed: 11 }).csv, m);
  let t0 = Date.now();
  const fit = fitPile(m, log);
  const tf = ms(t0);
  const ens = makeEnsemble(fit, 12, 10);
  t0 = Date.now();
  const res = beamPlan(m, fit, ens, { horizonDays: 21, hour: 8, minGapDays: 2, maxTurns: 5, width: 2 });
  const tp = ms(t0);
  out.push('## 5. The example, end to end', '');
  out.push(`fit: ${fit.sims} replays in ${tf} ms; plan: ${res.expanded} branches over ${res.decisionCount} days in ${tp} ms (Node ${process.version}).`, '');
}

process.stdout.write(out.join('\n') + '\n');
