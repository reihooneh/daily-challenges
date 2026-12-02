#!/usr/bin/env node
// Command-line front end. Every flag is declared with a type and range; anything else is refused.
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';
import { loadModel, loadLog, InputError, LIMITS, PARAM_NAMES } from './input.js';
import { Pile } from './pile.js';
import { Rng } from './rng.js';
import { fitPile, advancePile } from './fit.js';
import { synthesise } from './synth.js';
import { recordRules, massOutcome, summariseOutcomes, lrHistogram } from './assess.js';
import { makeEnsemble, projectSchedule, beamPlan } from './planner.js';
import { brailleChart, crossSection, table, bar, sig } from './plot.js';

const USAGE = `heaptend - read a compost windrow from its probe log and plan the turns

usage:
  heaptend synth    <pile.json> [--days 18] [--every 6] [--seed 11] [--out log.csv]
  heaptend simulate <pile.json> [--days 30] [--snap 2,6,12]
  heaptend fit      <pile.json> <log.csv> [--samples 200]
  heaptend assess   <pile.json> <log.csv> [--members 60]
  heaptend forecast <pile.json> <log.csv> [--days 14] [--turn-days 2,6] [--members 40]
  heaptend plan     <pile.json> <log.csv> [--days 21] [--members 12] [--width 2]
                    [--max-turns 5] [--min-gap 2] [--hour 8]
common: [--seed N] [--color] [--timeout seconds]

The log is CSV: time_h,probe,temp_c  (hours since the pile was built), and
time_h,TURN for each turn. See examples/ and README.md.`;

const FLAGS = {
  days: ['num', 1, 120], every: ['int', 1, 48], seed: ['int', 0, 2 ** 31 - 1], out: ['str'],
  snap: ['list', 0, 120], samples: ['int', 20, 3000], members: ['int', 2, 400],
  'turn-days': ['list', 0, 120], width: ['int', 1, 50], 'max-turns': ['int', 0, 20],
  'min-gap': ['num', 0.5, 30], hour: ['int', 0, 23], color: ['bool'], timeout: ['num', 1, 3600],
};

export function parseArgs(argv) {
  const pos = [], flags = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) { pos.push(a); continue; }
    const name = a.slice(2);
    const spec = FLAGS[name];
    if (!spec) throw new InputError(`unknown option --${name.slice(0, 30)}`);
    if (spec[0] === 'bool') { flags[name] = true; continue; }
    const v = argv[++i];
    if (v === undefined) throw new InputError(`--${name} needs a value`);
    if (spec[0] === 'str') { flags[name] = v; continue; }
    const parseOne = (s) => {
      const x = Number(s);
      if (s.trim() === '' || !Number.isFinite(x) || x < spec[1] || x > spec[2]) throw new InputError(`--${name} must be between ${spec[1]} and ${spec[2]}`);
      if (spec[0] === 'int' && !Number.isInteger(x)) throw new InputError(`--${name} must be a whole number`);
      return x;
    };
    if (spec[0] === 'list') {
      const parts = v.split(',');
      if (parts.length > 50) throw new InputError(`--${name} takes at most 50 values`);
      flags[name] = parts.map(parseOne).sort((x, y) => x - y);
    } else flags[name] = parseOne(v);
  }
  return { pos, flags };
}

const day = (h) => (h / 24).toFixed(1);
const pct = (f) => {
  if (f > 0.995 && f < 1) return `${(Math.floor(f * 1000) / 10).toFixed(1)}%`;
  return `${(100 * f).toFixed(f > 0 && f < 0.01 ? 1 : 0)}%`;
};
const PARAM_TEXT = {
  kmax: ['microbial rate at its best temperature', '/day'],
  vent: ['cooling by air moving through the pile', 'W/m³/K'],
  dOx: ['oxygen diffusivity', 'm²/s'],
  degradable: ['share of organic matter that breaks down', ''],
};

function writeOut(path, text) {
  if (path.length > LIMITS.pathLength || path.includes('\0')) throw new InputError('invalid output path');
  try { fs.writeFileSync(path, text, { flag: 'wx', mode: 0o644 }); } catch (e) {
    if (e.code === 'EEXIST') throw new InputError(`${JSON.stringify(path)} already exists; not overwriting`);
    throw new InputError(`cannot write ${JSON.stringify(path)}`);
  }
}

function header(cmd, model) { return `Heaptend · ${cmd} · ${model.name}\n`; }

function probeChart(model, fit, j, log, extra = {}) {
  const b = fit.bands[j];
  const xs = Array.from(b.q50, (_, k) => ((k + 1) * fit.dtH) / 24);
  const pts = log.readings.filter((r) => r.probe === j).map((r) => ({ x: r.t / 24, y: r.temp }));
  return brailleChart({
    title: `  ${model.probes[j].name} probe: readings (dots), model median (line) and 90% band (stipple)`,
    series: [{ x: xs, y: Array.from(b.q50) }], bands: [{ x: xs, lo: Array.from(b.q05), hi: Array.from(b.q95) }],
    points: pts, hLines: [model.rules.hotTemp], marks: fit.turns.map((t) => t / 24), markChar: '▲',
    xLabel: 'day (▲ turn)', width: 66, height: 11, ...extra,
  });
}

function meanField(piles) {
  const n = piles[0].T.length, out = new Float64Array(n);
  for (const p of piles) for (let k = 0; k < n; k++) out[k] += p.T[k] / piles.length;
  return out;
}

function cmdSynth(model, f) {
  const s = synthesise(model, { days: f.days ?? 18, every: f.every ?? 6, seed: f.seed ?? 11 });
  if (f.out) { writeOut(f.out, s.csv); return `wrote ${s.readings.length} readings and ${s.turns.length} turns to ${f.out}\n`; }
  return s.csv;
}

function cmdSimulate(model, f) {
  const days = f.days ?? 30;
  const snaps = new Set((f.snap ?? [2, 6, 12]).map((d) => Math.round(d * 24)));
  const pile = new Pile(model, model.truth);
  const rng = new Rng(f.seed ?? 3);
  const cells = model.probes.map((p) => pile.grid.nearest(p.x, p.y));
  const series = model.probes.map(() => []);
  const out = [header('simulate', model)];
  out.push(`  Known parameters: ${PARAM_NAMES.map((n) => `${n} ${sig(model.truth[n])}`).join(', ')}`);
  out.push(`  ${pile.grid.n} cells of ${model.pile.cell * 100} cm; turns at day ${model.turns.map(day).join(', ') || '(none)'}\n`);
  for (let h = 0; h < days * 24; h++) {
    advancePile(pile, model.turns, 1, rng);
    cells.forEach((c, j) => series[j].push(pile.T[c]));
    if (snaps.has(h + 1)) {
      out.push(`  Day ${day(h + 1)}: core ${pile.T[cells[0]].toFixed(1)} °C, mean ${pile.meanTemp().toFixed(1)} °C, ${pct(pile.remaining())} of the food left`);
      out.push(crossSection(pile.grid, pile.T, { color: f.color }));
      out.push('');
    }
  }
  const xs = series[0].map((_, k) => (k + 1) / 24);
  out.push(brailleChart({
    title: `  Every probe over ${days} days (lines), 55 °C dashed`,
    series: series.map((y) => ({ x: xs, y })), hLines: [model.rules.hotTemp],
    marks: model.turns.map((t) => t / 24), xLabel: 'day (▲ turn)', width: 66, height: 12,
  }));
  const o = massOutcome(pile);
  out.push(`\n  Whole mass: ${pct(o.fracKilled)} reached a ${model.kill.targetLog}-log kill, ${pct(o.fracHotOnce)} spent ${model.rules.hotHours} h straight at ≥${model.rules.hotTemp} °C at least once.`);
  return out.join('\n') + '\n';
}

function fitAndReport(model, log, f, deadline) {
  const t0 = Date.now();
  const fit = fitPile(model, log, { samples: f.samples, seed: f.seed, deadline });
  return { fit, secs: (Date.now() - t0) / 1000 };
}

function cmdFit(model, log, f, deadline) {
  const { fit, secs } = fitAndReport(model, log, f, deadline);
  const out = [header('fit', model)];
  out.push(`  ${log.readings.length} readings from ${model.probes.length} probes over ${day(fit.tEnd)} days; turns at day ${fit.turns.map(day).join(', ') || '(none)'}`);
  out.push(`  ${fit.grid.n} cells of ${model.pile.cell * 100} cm; ${fit.sims} replays of the pile in ${secs.toFixed(1)} s\n`);
  out.push(table(['parameter', 'meaning', 'best fit', '5%', 'median', '95%', 'unit'],
    PARAM_NAMES.map((n) => [n, PARAM_TEXT[n][0], sig(fit.params[n].best), sig(fit.params[n].q05), sig(fit.params[n].q50), sig(fit.params[n].q95), PARAM_TEXT[n][1]])));
  out.push('');
  out.push(`  Residuals: RMS ${fit.rmse.toFixed(2)} °C, robust scale ${fit.sigmaHat.toFixed(2)} °C, lag-1 autocorrelation ${fit.rho.toFixed(2)}`);
  out.push(`  → each reading counts as ${fit.kappa.toFixed(2)} of an independent one; importance sampling kept an effective ${fit.ess.toFixed(0)} of ${fit.draws.length} draws`);
  if (fit.ess < 20) out.push('  ⚠ few effective draws: the intervals may be too narrow; try --samples 600');
  out.push('');
  model.probes.forEach((_, j) => { out.push(probeChart(model, fit, j, log)); out.push(''); });
  const piles = fit.draws.slice().sort((a, b) => b.weight - a.weight).slice(0, 30).map((d) => d.sim.pile);
  out.push(`  Now (day ${day(fit.tEnd)}): mean temperature across the cross-section`);
  out.push(crossSection(fit.grid, meanField(piles), { color: f.color }));
  return out.join('\n') + '\n';
}

function cmdAssess(model, log, f, deadline) {
  const { fit } = fitAndReport(model, log, f, deadline);
  const rec = recordRules(log.readings.filter((r) => r.probe === 0), fit.turns, model.rules);
  const ens = makeEnsemble(fit, f.members ?? 60, (f.seed ?? model.fit.seed) + 1);
  const sum = summariseOutcomes(ens.piles.map(massOutcome));
  const R = model.rules;
  const out = [header('assess', model)];
  out.push(`  What the ${model.probes[0].name} probe record shows (day 0 to ${day(fit.tEnd)}):`);
  out.push(table(['rule', 'needs', 'record has', 'verdict'], [
    ['AS 4454-style', `${R.needPeriods} turns after ${R.hotHours} h ≥${R.hotTemp} °C`, `${rec.qualifyingTurns} qualifying turns`, rec.asPass ? 'PASS' : 'not yet'],
    ['US EPA 503 PFRP', `${R.epaDays} days ≥${R.hotTemp} °C, ${R.epaTurns} turns`, `${rec.longestHotDays.toFixed(1)} days`, rec.epaPass ? 'PASS' : 'not yet'],
  ]));
  out.push('');
  out.push(`  What the whole mass went through (${sum.members} posterior piles, parcels mixed at every turn):`);
  out.push(table(['measure', 'share of mass', ''], [
    [`reached a ${model.kill.targetLog}-log kill`, `${pct(sum.killedMean)} (90%: ${pct(sum.killed05)}–${pct(sum.killed95)})`, bar(sum.killedMean)],
    [`had ${R.hotHours} h straight at ≥${R.hotTemp} °C`, pct(sum.hotOnceMean), bar(sum.hotOnceMean)],
    [`did that before ${R.needPeriods} turns`, pct(sum.periodsMean), bar(sum.periodsMean)],
  ]));
  out.push('');
  out.push(`  Chance at least ${pct(R.massGoal)} of the mass is pasteurised: ${pct(sum.pSuccess)} (90% interval ${pct(sum.pInterval[0])}–${pct(sum.pInterval[1])})`);
  const h = lrHistogram(ens.piles);
  out.push('\n  Log reductions reached, share of all compost:');
  h.forEach((v, i) => { if (v > 0.0005) out.push(`  ${(i === h.length - 1 ? `≥${i}` : `${i}–${i + 1}`).padStart(6)} log  ${bar(v, 30)} ${pct(v)}`); });
  if (rec.asPass && !sum.pSuccess) out.push('\n  ⚠ The probe record passes but the cool outer layer has not: turn again before signing off.');
  return out.join('\n') + '\n';
}

function cmdForecast(model, log, f, deadline) {
  const { fit } = fitAndReport(model, log, f, deadline);
  const horizon = (f.days ?? 14) * 24;
  const turnTimes = (f['turn-days'] ?? []).filter((d) => d * 24 < horizon).map((d) => Math.round(fit.tEnd + d * 24));
  const ens = makeEnsemble(fit, f.members ?? 40, (f.seed ?? model.fit.seed) + 2);
  const history = log.readings.filter((r) => r.probe === 0).map((r) => ({ t: r.t, temp: r.temp }));
  const pr = projectSchedule(model, fit, ens, turnTimes, horizon, history);
  const out = [header('forecast', model)];
  out.push(`  From day ${day(fit.tEnd)} for ${horizon / 24} days; turns at ${turnTimes.length ? turnTimes.map((t) => `day ${day(t)}`).join(', ') : 'none'}; ${ens.piles.length} posterior piles with wandering microbial vigour\n`);
  model.probes.forEach((p, j) => {
    const b = pr.bands[j];
    const xs = Array.from(b.q50, (_, k) => (fit.tEnd + k + 1) / 24);
    out.push(brailleChart({
      title: `  ${p.name}: forecast median and 90% band`, series: [{ x: xs, y: Array.from(b.q50) }],
      bands: [{ x: xs, lo: Array.from(b.q05), hi: Array.from(b.q95) }], hLines: [model.rules.hotTemp],
      marks: turnTimes.map((t) => t / 24), xLabel: 'day (▲ turn)', width: 60, height: 9,
    }));
    out.push('');
  });
  const rows = [];
  for (let d = 1; d <= horizon / 24; d++) {
    const k = d * 24 - 1;
    rows.push([`day ${day(fit.tEnd + d * 24)}`, ...model.probes.map((_, j) => `${pr.bands[j].q50[k].toFixed(0)} (${pr.bands[j].q05[k].toFixed(0)}–${pr.bands[j].q95[k].toFixed(0)})`)]);
  }
  out.push(table(['time', ...model.probes.map((p) => `${p.name} °C`)], rows));
  const o = pr.outcome;
  out.push(`\n  At the end: ${pct(o.killedMean)} of the mass pasteurised on average; chance ≥${pct(model.rules.massGoal)} is ${pct(o.pSuccess)} (90%: ${pct(o.pInterval[0])}–${pct(o.pInterval[1])})`);
  out.push(`  Probe record would pass AS 4454-style rule in ${pct(pr.pAsRecord)} of futures, EPA PFRP in ${pct(pr.pEpaRecord)}`);
  out.push(pr.coolDay === null ? '  Core still above 45 °C at the end of the forecast.' : `  Core median settles below 45 °C after ${pr.coolDay.toFixed(1)} days: the hot phase is ending.`);
  return out.join('\n') + '\n';
}

function cmdPlan(model, log, f, deadline) {
  const { fit } = fitAndReport(model, log, f, deadline);
  const opts = {
    horizonDays: f.days ?? 21, hour: f.hour ?? 8, minGapDays: f['min-gap'] ?? 2,
    maxTurns: f['max-turns'] ?? 5, width: f.width ?? 2, deadline,
  };
  const m = f.members ?? 12;
  const work = m * opts.horizonDays * 24 * fit.grid.n * 2 * opts.width * (opts.maxTurns + 1);
  if (work > 4e9) throw new InputError('planning problem too large: lower --members, --width, --max-turns or --days');
  const ens = makeEnsemble(fit, m, (f.seed ?? model.fit.seed) + 3);
  const t0 = Date.now();
  const res = beamPlan(model, fit, ens, opts);
  const secs = (Date.now() - t0) / 1000;
  const history = log.readings.filter((r) => r.probe === 0).map((r) => ({ t: r.t, temp: r.temp }));
  const pr = projectSchedule(model, fit, ens, res.pick.turns, opts.horizonDays * 24, history);
  const out = [header('plan', model)];
  out.push(`  Now day ${day(fit.tEnd)}. Searched ${res.decisionCount} daily decisions (turn at ${String(opts.hour).padStart(2, '0')}:00 or not), ≥${opts.minGapDays} days apart, at most ${opts.maxTurns} turns,`);
  out.push(`  over ${m} posterior piles with common random numbers: ${res.expanded} branches in ${secs.toFixed(1)} s.\n`);
  out.push('  Best schedule for each number of turns:');
  out.push(table(['turns', 'days to turn', `P(≥${pct(model.rules.massGoal)} pasteurised)`, '90% interval', 'mass pasteurised'],
    res.frontier.map((r) => [r.count, r.turns.map(day).join(', ') || '-', pct(r.outcome.pSuccess), `${pct(r.outcome.pInterval[0])}–${pct(r.outcome.pInterval[1])}`, pct(r.outcome.killedMean)])));
  out.push('');
  out.push(res.metConfidence
    ? `  Recommended: ${res.pick.count} more turn${res.pick.count === 1 ? '' : 's'} (fewest that reach ${pct(model.rules.confidence)} confidence)`
    : `  ⚠ No schedule reaches ${pct(model.rules.confidence)} confidence in ${opts.horizonDays} days; best found is shown`);
  const rows = [];
  for (let d = 0; d < opts.horizonDays; d++) {
    const from = fit.tEnd + d * 24, to = from + 24;
    const turnHere = res.pick.turns.find((t) => t >= from && t < to);
    const k = Math.min(pr.hours - 1, (d + 1) * 24 - 1);
    rows.push([`day ${day(from)}`, turnHere !== undefined ? '▲ TURN' : '', `${pr.bands[0].q50[k].toFixed(0)} (${pr.bands[0].q05[k].toFixed(0)}–${pr.bands[0].q95[k].toFixed(0)})`]);
  }
  out.push(table(['from', 'action', `${model.probes[0].name} °C at day end`], rows));
  out.push('');
  const b = pr.bands[0];
  const xs = Array.from(b.q50, (_, k) => (fit.tEnd + k + 1) / 24);
  out.push(brailleChart({
    title: `  ${model.probes[0].name} under the recommended plan`, series: [{ x: xs, y: Array.from(b.q50) }],
    bands: [{ x: xs, lo: Array.from(b.q05), hi: Array.from(b.q95) }], hLines: [model.rules.hotTemp],
    marks: res.pick.turns.map((t) => t / 24), xLabel: 'day (▲ turn)', width: 60, height: 9,
  }));
  out.push(`\n  Probe record under this plan: AS 4454-style pass in ${pct(pr.pAsRecord)} of futures, EPA PFRP in ${pct(pr.pEpaRecord)}.`);
  return out.join('\n') + '\n';
}

export function main(argv) {
  const [cmd, ...rest] = argv;
  if (!cmd || cmd === '--help' || cmd === '-h' || cmd === 'help') return { code: cmd ? 0 : 2, out: USAGE + '\n' };
  const { pos, flags } = parseArgs(rest);
  const deadline = Date.now() + 1000 * (flags.timeout ?? 300);
  const needLog = ['fit', 'assess', 'forecast', 'plan'].includes(cmd);
  if (!['synth', 'simulate', 'fit', 'assess', 'forecast', 'plan'].includes(cmd)) throw new InputError(`unknown command "${String(cmd).slice(0, 20)}"\n\n${USAGE}`);
  if (pos.length !== (needLog ? 2 : 1)) throw new InputError(`${cmd} needs ${needLog ? '<pile.json> <log.csv>' : '<pile.json>'}`);
  const model = loadModel(pos[0]);
  if (cmd === 'synth') return { code: 0, out: cmdSynth(model, flags) };
  if (cmd === 'simulate') return { code: 0, out: cmdSimulate(model, flags) };
  const log = loadLog(pos[1], model);
  if (log.readings.length === 0) throw new InputError('the probe log has no readings');
  const fn = { fit: cmdFit, assess: cmdAssess, forecast: cmdForecast, plan: cmdPlan }[cmd];
  return { code: 0, out: fn(model, log, flags, deadline) };
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  try {
    const { code, out } = main(process.argv.slice(2));
    process.stdout.write(out);
    process.exitCode = code;
  } catch (e) {
    process.stderr.write(`heaptend: ${e instanceof InputError ? e.message : e.message || String(e)}\n`);
    process.exitCode = 2;
  }
}
