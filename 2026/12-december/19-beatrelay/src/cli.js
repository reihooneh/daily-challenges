#!/usr/bin/env node
// Beatrelay command line. Every subcommand reads a town scenario (JSON) and
// the scheme's alert log (CSV) except `simulate` and `validate`.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { readInputFile, safeJsonParse, parseScenario, parseAlertLog, checkOutputPath, InputError } from './validate.js';
import { Network } from './network.js';
import { fitPosterior, posteriorPredictive, PARAM_NAMES } from './inference.js';
import { makeContext, scoreZone, policyGrid, policyLabel, nodeCoverage, NEVER_FETCH } from './outcome.js';
import { lagrangianPlan, scorePlan, comparePlans, recruitmentValue } from './optimise.js';
import { makeTown, buildTown, simulateAlerts, alertsToCsv } from './synth.js';
import { inferenceCoverage, decisionStudy } from './study.js';
import { table, bar, textMap, htmlReport, fx } from './report.js';

const USAGE = `Beatrelay: tune a volunteer CPR-responder scheme from its own alert log

usage: beatrelay <command> [town.json alerts.csv] [options]

commands
  check     validate the town and the log, and summarise them
  fit       learn acceptance, travel and ambulance times (Bayesian, censoring-aware)
  plan      choose each zone's alert radius and AED-fetch rule under a burden budget
  compare   score one town-wide rule against the plan and against no volunteers
  recruit   where 10 more volunteers would save the most lives
  map       text map of where the scheme helps and where nobody arrives first
  report    write the full analysis as a self-contained web page (--out file.html)
  simulate  write a synthetic town and alert log (--out folder)
  validate  synthetic study: interval coverage and plan quality against the truth

options
  --budget B     alerts per volunteer per month (default: the town's setting)
  --sims N       simulated arrests per zone and policy (default 600, 50 to 20000)
  --seed N       random seed (default 1)
  --radius M     compare: alert radius in metres (default 1000)
  --detour M     compare: fetch an AED if the detour is at most M metres; -1 never, "always"
  --months N     simulate: months of history (default 18)
  --out PATH     report: output file; simulate: output folder
  --quick        validate: a smaller study
`;

const FLAGS = {
  budget: { lo: 0, hi: 1000 }, sims: { lo: 50, hi: 20000, int: true }, seed: { lo: 0, hi: 2 ** 31 - 1, int: true },
  radius: { lo: 0, hi: 5000 }, detour: { lo: -1, hi: 1e9 }, months: { lo: 1, hi: 120, int: true }, out: { str: true }, quick: { bool: true },
};

export function parseArgs(argv) {
  const pos = [], opt = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) { pos.push(a); continue; }
    const key = a.slice(2);
    const spec = FLAGS[key];
    if (!spec) throw new InputError(`unknown option ${a.slice(0, 30)}`);
    if (spec.bool) { opt[key] = true; continue; }
    const v = argv[++i];
    if (v === undefined) throw new InputError(`${a} needs a value`);
    if (spec.str) { opt[key] = v; continue; }
    if (key === 'detour' && v === 'always') { opt.detour = 1e9; continue; }
    if (!/^-?[0-9.]{1,20}$/.test(v) || Number.isNaN(Number(v))) throw new InputError(`${a} must be a number`);
    const n = Number(v);
    if (n < spec.lo || n > spec.hi || (spec.int && !Number.isInteger(n))) throw new InputError(`${a} must be ${spec.int ? 'a whole number ' : ''}between ${spec.lo} and ${spec.hi}`);
    opt[key] = n;
  }
  return { pos, opt };
}

export function loadInputs(townPath, logPath) {
  const scenario = parseScenario(safeJsonParse(readInputFile(townPath)));
  const alerts = parseAlertLog(readInputFile(logPath), scenario);
  return { scenario, alerts, net: new Network(scenario) };
}

// The whole pipeline, shared by plan, report and the benchmark.
export function runAnalysis(scenario, net, alerts, { budget = scenario.settings.budget, sims = 600, seed = 1, baseline = { r: 1000, D: NEVER_FETCH }, full = true } = {}) {
  const fit = fitPosterior(scenario, alerts, { seed });
  const ppc = posteriorPredictive(alerts, fit.draws, seed);
  const grid = policyGrid();
  const ctx = makeContext(scenario, net, Math.max(baseline.r, ...grid.map((p) => p.r)));
  const tableZ = scenario.zones.map((_, z) => scoreZone(ctx, fit.draws, z, grid, sims, seed));
  const w = scenario.zones.map((z) => z.arrestsPerMonth);
  const W = w.reduce((a, b) => a + b, 0) || 1;
  const V = scenario.zones.reduce((a, z) => a + z.volunteers, 0);
  const plan = lagrangianPlan(tableZ, w, V, budget);
  const planPolicies = plan.choice.map((c) => grid[c]);
  const basePolicies = scenario.zones.map(() => baseline);
  const nonePolicies = scenario.zones.map(() => ({ r: 0, D: NEVER_FETCH }));
  const fresh = seed + 7919;
  const out = {
    scenario, fit, ppc, grid, table: tableZ, plan, planPolicies,
    labels: grid.map(policyLabel), paramNames: PARAM_NAMES,
    baselineLabel: policyLabel(baseline),
    planScore: scorePlan(ctx, fit.draws, planPolicies, sims, fresh),
    baseline: scorePlan(ctx, fit.draws, basePolicies, sims, fresh),
    none: scorePlan(ctx, fit.draws, nonePolicies, sims, fresh),
    planGain: comparePlans(ctx, fit.draws, planPolicies, basePolicies, sims, fresh + 1),
  };
  const maxB = Math.max(budget * 2, out.baseline.burden * 1.2, 1);
  out.frontier = Array.from({ length: 25 }, (_, k) => (maxB * k) / 24).map((B) => {
    const p = lagrangianPlan(tableZ, w, V, B);
    return { budget: B, burden: p.burden, per100: (100 * p.value) / W, gap100: (100 * p.gap) / W };
  });
  if (full) {
    out.recruit = recruitmentValue(ctx, fit.draws, planPolicies, 10, Math.max(50, Math.floor(sims / 2)), fresh + 2);
    out.coverage = nodeCoverage(ctx, fit.draws, planPolicies, 24, fresh + 3);
  }
  return out;
}

function cmdCheck(scenario, alerts, net) {
  const vols = alerts.reduce((a, x) => a + x.vols.length, 0);
  const acc = alerts.reduce((a, x) => a + x.vols.filter((v) => v.accepted).length, 0);
  const sd = alerts.reduce((a, x) => a + x.vols.filter((v) => v.censored).length, 0);
  const comps = net.components();
  const lines = [`Town: ${scenario.name}`, `  ${scenario.n} street nodes, ${scenario.edges.length} street segments, ${comps} connected piece(s), ${scenario.aeds.length} AEDs`];
  if (comps > 1) lines.push('  warning: the street network is in several pieces; volunteers cannot reach across them');
  lines.push(`  ${scenario.zones.reduce((a, z) => a + z.volunteers, 0)} volunteers, ${scenario.zones.reduce((a, z) => a + z.arrestsPerMonth, 0).toFixed(1)} arrests a month`);
  lines.push(`Log: ${alerts.length} alerts, ${vols} volunteers alerted, ${acc} accepted (${fx((100 * acc) / Math.max(vols, 1), 1)} %), ${sd} stood down by the ambulance (${fx((100 * sd) / Math.max(acc, 1), 1)} % of acceptances)`);
  const rows = scenario.zones.map((z, i) => {
    const za = alerts.filter((a) => a.zone === i);
    const med = za.map((a) => a.ambulanceS).sort((a, b) => a - b)[Math.floor(za.length / 2)];
    return [z.name, z.volunteers, z.arrestsPerMonth, za.length, za.length ? (med / 60).toFixed(1) : 'n/a'];
  });
  lines.push('', table(['zone', 'volunteers', 'arrests/month', 'alerts in log', 'median ambulance min'], rows, ['l']));
  if (sd > 0) lines.push('', `Note: ${sd} arrival times are censored. Dropping them (as a plain average does) makes volunteers look faster than they are.`);
  return lines.join('\n');
}

function cmdFit(scenario, alerts, seed) {
  const fit = fitPosterior(scenario, alerts, { seed });
  const ppc = posteriorPredictive(alerts, fit.draws, seed);
  const rows = fit.summary.map((s, i) => [PARAM_NAMES[i], fx(s.q50, 3), fx(s.q05, 3), fx(s.q95, 3), fx(s.rhat, 3), fx(s.ess, 0)]);
  const lines = ['Posterior (4 chains, Polya-Gamma and censored-data Gibbs)', table(['parameter', 'median', '5 %', '95 %', 'R-hat', 'ESS'], rows, ['l'])];
  const b = fit.summary.map((s) => s.q50);
  const pAt = (km, night) => 1 / (1 + Math.exp(-(b[0] + b[1] * km + b[2] * night)));
  lines.push('', 'What it means', `  chance a volunteer accepts at 500 m: ${fx(100 * pAt(0.5, 0), 0)} % by day, ${fx(100 * pAt(0.5, 1), 0)} % at night; at 1.5 km: ${fx(100 * pAt(1.5, 0), 0)} % by day`);
  lines.push(`  typical time to cover 1 km of streets: ${(Math.exp(b[3]) / 60).toFixed(1)} min (spread factor x${Math.exp(b[5]).toFixed(2)})`);
  if (fit.naive) lines.push(`  ignoring the ${fit.counts.stoodDown} stood-down volunteers would say ${(Math.exp(fit.naive[0]) / 60).toFixed(1)} min: ${(100 * (1 - Math.exp(fit.naive[0] - b[3]))).toFixed(0)} % too fast`);
  const amb = fit.amb.map((p, z) => [scenario.zones[z].name, p.n, (Math.exp(p.mn) / 60).toFixed(1), Math.sqrt(p.bn / (p.an - 1)).toFixed(2)]);
  lines.push('', 'Ambulance response (log-normal, pooled across zones)', table(['zone', 'alerts', 'median min', 'log sd'], amb, ['l']));
  lines.push('', `Posterior predictive p-values: acceptances ${fx(ppc.p.accepted)}, stand-downs ${fx(ppc.p.stoodDown)}, mean log arrival ${fx(ppc.p.meanLog)}`);
  const worst = Math.max(...fit.summary.map((s) => s.rhat));
  lines.push(worst < 1.01 ? 'Chains agree (every R-hat below 1.01).' : `warning: R-hat up to ${worst.toFixed(3)}; run longer before trusting the plan`);
  return lines.join('\n');
}

function planText(an) {
  const sc = an.scenario, W = sc.zones.reduce((a, z) => a + z.arrestsPerMonth, 0) || 1;
  const rows = sc.zones.map((z, i) => {
    const r = an.table[i][an.plan.choice[i]];
    return [z.name, an.labels[an.plan.choice[i]], `${(100 * r.surv).toFixed(1)} %`, r.alerted.toFixed(1), `${(100 * r.volunteerFirst).toFixed(0)} %`, `${(100 * r.aedFirst).toFixed(0)} %`];
  });
  const lines = [`Plan for at most ${sc.settings.budget.toFixed(2)} alerts per volunteer per month`, table(['zone', 'rule', 'survival', 'alerted/arrest', 'volunteer first', 'AED first'], rows, ['l', 'l'])];
  lines.push('', `Lagrangian certificate: the best possible plan is at most ${((100 * an.plan.gap) / W).toFixed(3)} survivors per 100 arrests better (price of an alert: ${fx(an.plan.lambda, 4)}).`);
  const s = (x) => `${x.per100.toFixed(2)} +- ${x.se100.toFixed(2)} per 100 arrests, ${x.burden.toFixed(2)} alerts/volunteer/month`;
  lines.push('', 'Re-scored on fresh simulated arrests', `  no volunteers:        ${s(an.none)}`, `  current rule (${an.baselineLabel}): ${s(an.baseline)}`, `  this plan:            ${s(an.planScore)}`);
  lines.push(`  plan minus current rule (paired): ${an.planGain.diff100 >= 0 ? '+' : ''}${an.planGain.diff100.toFixed(2)} +- ${an.planGain.se100.toFixed(2)} survivors per 100 arrests`);
  const maxS = Math.max(...an.frontier.map((f) => f.per100));
  lines.push('', 'Survival against burden', ...an.frontier.filter((_, k) => k % 3 === 0).map((f) => `  ${f.burden.toFixed(2).padStart(5)} alerts  ${f.per100.toFixed(2).padStart(6)}  ${bar(f.per100 - an.none.per100 + 0.01, maxS - an.none.per100 + 0.01, 30)}`));
  return lines.join('\n');
}

function recruitText(an) {
  const max = Math.max(...an.recruit.map((r) => r.survivorsPerYear));
  const rows = [...an.recruit].sort((a, b) => b.survivorsPerYear - a.survivorsPerYear)
    .map((r) => [r.zone, r.survivorsPerYear.toFixed(2), r.se.toFixed(2), bar(r.survivorsPerYear, max, 20)]);
  return ['Extra survivors a year from 10 more volunteers (under the plan)', table(['zone', 'per year', '+-', ''], rows, ['l', 'r', 'r', 'l'])].join('\n');
}

function mapText(an) {
  const sc = an.scenario;
  const gain = an.coverage.map((c) => c.surv - c.survNone), first = an.coverage.map((c) => c.volunteerFirst);
  return [
    'Survival gained from the scheme (darker = more), A = AED',
    textMap(sc, gain), '',
    'Chance a volunteer arrives before the ambulance (darker = more)',
    textMap(sc, first, { lo: 0, hi: 1 }),
    '', `scale: " .:-=+*#%@" from least to most; mean volunteer-first chance ${(100 * first.reduce((a, b) => a + b, 0) / first.length).toFixed(0)} %`,
  ].join('\n');
}

function cmdCompare(scenario, alerts, net, opt) {
  const seed = opt.seed ?? 1, sims = opt.sims ?? 600;
  const rule = { r: opt.radius ?? 1000, D: opt.detour ?? NEVER_FETCH };
  const an = runAnalysis(scenario, net, alerts, { seed, sims, baseline: rule, full: false, budget: opt.budget ?? scenario.settings.budget });
  return [`Rule "${policyLabel(rule)}" everywhere: ${an.baseline.per100.toFixed(2)} +- ${an.baseline.se100.toFixed(2)} survivors per 100 arrests, ${an.baseline.burden.toFixed(2)} alerts/volunteer/month`,
    `No volunteers: ${an.none.per100.toFixed(2)} per 100`,
    `Beatrelay plan at ${(opt.budget ?? scenario.settings.budget).toFixed(2)} alerts: ${an.planScore.per100.toFixed(2)} per 100, ${an.planScore.burden.toFixed(2)} alerts`,
    `Plan minus rule (paired): ${an.planGain.diff100.toFixed(2)} +- ${an.planGain.se100.toFixed(2)}`].join('\n');
}

function cmdSimulate(opt) {
  const dir = opt.out ?? 'examples';
  let st;
  try { st = fs.statSync(dir); } catch { throw new InputError(`folder ${dir} does not exist`); }
  if (!st.isDirectory()) throw new InputError(`${dir} is not a folder`);
  const seed = opt.seed ?? 7;
  const raw = makeTown(seed);
  const { scenario, net } = buildTown(seed);
  const alerts = simulateAlerts(scenario, net, opt.months ?? 18, seed);
  const townPath = checkOutputPath(path.join(dir, 'town.json')), logPath = checkOutputPath(path.join(dir, 'alerts.csv'));
  fs.writeFileSync(townPath, JSON.stringify(raw) + '\n');
  fs.writeFileSync(logPath, alertsToCsv(alerts, scenario));
  return `wrote ${townPath} and ${logPath} (${alerts.length} alerts over ${opt.months ?? 18} months)`;
}

function cmdValidate(opt) {
  const quick = !!opt.quick;
  const t0 = Date.now();
  const cov = inferenceCoverage(quick ? { reps: 6, months: 8 } : { reps: 24, months: 10 });
  const lines = [`Part A: ${cov.reps} synthetic logs, 90 % intervals`, table(['parameter', 'coverage', 'mean width', 'bias'],
    PARAM_NAMES.map((n, j) => [n, `${(100 * cov.coverage[j]).toFixed(0)} %`, cov.meanWidth[j].toFixed(3), cov.bias[j].toFixed(4)]), ['l'])];
  lines.push(`  censoring-blind fit bias: log s at 1 km ${cov.naiveBias[0].toFixed(3)}, distance power ${cov.naiveBias[1].toFixed(3)}, spread ${cov.naiveBias[2].toFixed(3)}; worst R-hat ${cov.maxRhat.toFixed(3)}`);
  const d = decisionStudy(quick ? { sims: 250, evalSims: 800 } : {});
  const s = (x) => `${x.per100.toFixed(2)} +- ${x.se100.toFixed(2)}   ${x.burden.toFixed(2)}`;
  lines.push('', `Part B: plans scored with the true parameters; budget ${d.budget.toFixed(2)} alerts/volunteer/month (fixed rules shown at their own burden)`,
    '  plan                          survivors/100      alerts',
    `  no volunteers                 ${s(d.none)}`,
    `  alert everyone within 1 km    ${s(d.baseline)}`,
    `  1 km, fetch AED if <= 300 m   ${s(d.fetchBaseline)}`,
    `  best single rule (${policyLabel(d.uniformLabel)})`,
    `                                ${s(d.uniform)}`,
    `  plan from censoring-blind fit ${d.naive ? s(d.naive) : 'n/a'}`,
    `  Beatrelay plan (from the log) ${s(d.learned)}`,
    `  oracle plan (true parameters) ${s(d.oracle)}`);
  lines.push('', `done in ${((Date.now() - t0) / 1000).toFixed(1)} s`);
  return lines.join('\n');
}

export function main(argv) {
  const [cmd, ...rest] = argv;
  if (!cmd || cmd === '--help' || cmd === '-h' || cmd === 'help') return { code: 0, out: USAGE };
  const { pos, opt } = parseArgs(rest);
  if (cmd === 'simulate') return { code: 0, out: cmdSimulate(opt) };
  if (cmd === 'validate') return { code: 0, out: cmdValidate(opt) };
  const known = ['check', 'fit', 'plan', 'compare', 'recruit', 'map', 'report'];
  if (!known.includes(cmd)) throw new InputError(`unknown command "${cmd.slice(0, 30)}"`);
  if (pos.length !== 2) throw new InputError(`${cmd} needs a town.json and an alerts.csv`);
  const { scenario: sc0, alerts, net } = loadInputs(pos[0], pos[1]);
  const scenario = opt.budget !== undefined ? Object.freeze({ ...sc0, settings: Object.freeze({ ...sc0.settings, budget: opt.budget }) }) : sc0;
  const seed = opt.seed ?? 1, sims = opt.sims ?? 600;
  if (cmd === 'check') return { code: 0, out: cmdCheck(scenario, alerts, net) };
  if (cmd === 'fit') return { code: 0, out: cmdFit(scenario, alerts, seed) };
  if (cmd === 'compare') return { code: 0, out: cmdCompare(scenario, alerts, net, opt) };
  const full = cmd !== 'plan';
  const an = runAnalysis(scenario, net, alerts, { seed, sims, full });
  if (cmd === 'plan') return { code: 0, out: planText(an) };
  if (cmd === 'recruit') return { code: 0, out: recruitText(an) };
  if (cmd === 'map') return { code: 0, out: mapText(an) };
  const outPath = checkOutputPath(opt.out ?? 'beatrelay-report.html');
  fs.writeFileSync(outPath, htmlReport(an));
  return { code: 0, out: `${planText(an)}\n\n${recruitText(an)}\n\nwrote ${outPath}` };
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  try {
    const { code, out } = main(process.argv.slice(2));
    process.stdout.write(out + '\n');
    process.exitCode = code;
  } catch (e) {
    if (e instanceof InputError) { process.stderr.write(`beatrelay: ${e.message}\n`); process.exitCode = 2; } else {
      process.stderr.write(`beatrelay: ${e.message}\n`); process.exitCode = 1;
    }
  }
}
