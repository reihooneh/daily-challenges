// Planning: project the posterior piles forward under a turning schedule, and search
// for the schedule that pasteurises the whole mass with the fewest turns.
// The search is a beam search stratified by number of turns, with common random numbers
// (every branch replays the same weather of microbial vigour), checked against brute force.
import { Rng } from './rng.js';
import { advancePile, posteriorPiles } from './fit.js';
import { massOutcome, summariseOutcomes, recordRules } from './assess.js';
import { weightedQuantiles } from './stats.js';

/** Posterior members ready to project: piles plus their own random streams. */
export function makeEnsemble(fit, m, seed) {
  const rng = new Rng(seed);
  const piles = posteriorPiles(fit, m, rng);
  const rngs = piles.map((_, i) => new Rng((seed * 31 + i * 977) >>> 0));
  return { piles, rngs, t: fit.tEnd };
}

function cloneEnsemble(e) {
  return { piles: e.piles.map((p) => p.clone()), rngs: e.rngs.map((r) => r.clone()), t: e.t };
}

/** Advances every member to time tTo (hours), turning at the times listed. Records probe series if asked. */
function advanceEnsemble(e, tTo, turnTimes, record) {
  const steps = Math.round(tTo - e.t);
  for (let s = 0; s < steps; s++) {
    for (let i = 0; i < e.piles.length; i++) {
      const p = e.piles[i];
      advancePile(p, turnTimes, 1, e.rngs[i]);
      if (record) record(i, p);
    }
    e.t += 1;
  }
}

/** First pile-time at or after t whose clock hour is `hour`. */
export function nextClockHour(site, t, hour) {
  const clock = (site.startHour + t) % 24;
  let dt = (hour - clock + 24) % 24;
  if (dt < 1e-9 && t !== Math.floor(t)) dt = 24;
  return Math.ceil(t + dt - 1e-9);
}

/** Candidate turn times: one per day at the turning hour, inside (now, now + horizon). */
export function decisionTimes(model, now, horizonH, hour) {
  const out = [];
  for (let t = nextClockHour(model.site, now + 1, hour); t < now + horizonH; t += 24) out.push(t);
  return out;
}

function evaluate(e) {
  return summariseOutcomes(e.piles.map((p) => massOutcome(p)));
}

/**
 * Projects a fixed schedule; returns outcome summary, the probe bands (hourly) and the
 * record-rule pass rates (using the logged history of the record probe plus the forecast).
 */
export function projectSchedule(model, fit, ensemble, turnTimes, horizonH, history = []) {
  const e = cloneEnsemble(ensemble);
  const np = fit.probeCells.length;
  const hours = Math.round(horizonH);
  const series = Array.from({ length: e.piles.length }, () => new Float64Array(hours * np));
  const t0 = e.t;
  advanceEnsemble(e, t0 + hours, turnTimes, (i, p) => {
    const k = Math.round(p.t - t0) - 1;
    for (let j = 0; j < np; j++) series[i][k * np + j] = p.T[fit.probeCells[j]];
  });
  const w = new Float64Array(e.piles.length).fill(1);
  const bands = model.probes.map(() => ({ q05: new Float64Array(hours), q50: new Float64Array(hours), q95: new Float64Array(hours) }));
  const vals = new Float64Array(e.piles.length);
  for (let k = 0; k < hours; k++) for (let j = 0; j < np; j++) {
    for (let i = 0; i < vals.length; i++) vals[i] = series[i][k * np + j];
    const [a, b, c] = weightedQuantiles(vals, w, [0.05, 0.5, 0.95]);
    bands[j].q05[k] = a; bands[j].q50[k] = b; bands[j].q95[k] = c;
  }
  // record rules on probe 0 (the probe an operator writes down)
  let asPass = 0, epaPass = 0;
  const allTurns = [...fit.turns, ...turnTimes].sort((a, b) => a - b);
  for (let i = 0; i < e.piles.length; i++) {
    const s = history.slice();
    for (let k = 0; k < hours; k++) s.push({ t: t0 + k + 1, temp: series[i][k * np] });
    const rr = recordRules(s, allTurns, model.rules);
    if (rr.asPass) asPass++;
    if (rr.epaPass) epaPass++;
  }
  // when does the core (probe 0) median fall below 45 C for good? a sign the active phase is over
  let lastHot = -1;
  for (let k = 0; k < hours; k++) if (bands[0].q50[k] >= 45) lastHot = k;
  const coolDay = lastHot === hours - 1 ? null : (lastHot + 1) / 24;
  return {
    outcome: evaluate(e), bands, t0, hours, piles: e.piles,
    pAsRecord: asPass / e.piles.length, pEpaRecord: epaPass / e.piles.length, coolDay,
  };
}

function scoreOf(o) { return o.pSuccess + o.killedMean; }

/**
 * Stratified beam search over daily turn decisions.
 * opts: { horizonDays, hour, minGapDays, maxTurns, width, deadline }
 */
export function beamPlan(model, fit, ensemble, opts) {
  const horizonH = opts.horizonDays * 24;
  const times = decisionTimes(model, ensemble.t, horizonH, opts.hour);
  const lastHist = fit.turns.length ? fit.turns[fit.turns.length - 1] : -Infinity;
  const gapH = opts.minGapDays * 24;
  const start = cloneEnsemble(ensemble);
  advanceEnsemble(start, times.length ? times[0] : ensemble.t + horizonH, [], null);
  let beam = [{ e: start, turns: [], last: lastHist }];
  let expanded = 0;
  for (let di = 0; di < times.length; di++) {
    if (opts.deadline && Date.now() > opts.deadline) throw new Error('time limit reached while planning');
    const td = times[di];
    const tNext = di + 1 < times.length ? times[di + 1] : ensemble.t + horizonH;
    const children = [];
    for (const node of beam) {
      if (node.turns.length < opts.maxTurns && td - node.last >= gapH - 1e-9) {
        const e = cloneEnsemble(node.e);
        advanceEnsemble(e, tNext, [td], null);
        children.push({ e, turns: [...node.turns, td], last: td });
      }
      advanceEnsemble(node.e, tNext, [], null); // the no-turn child reuses the parent
      children.push(node);
      expanded += 2;
    }
    for (const c of children) { c.o = evaluate(c.e); }
    const byCount = new Map();
    for (const c of children) {
      const k = c.turns.length;
      if (!byCount.has(k)) byCount.set(k, []);
      byCount.get(k).push(c);
    }
    beam = [];
    for (const list of byCount.values()) {
      list.sort((a, b) => scoreOf(b.o) - scoreOf(a.o) || lastOf(a) - lastOf(b));
      beam.push(...list.slice(0, opts.width));
    }
  }
  for (const node of beam) if (!node.o) node.o = evaluate(node.e);
  return { ...choose(beam, model.rules.confidence), expanded, decisionCount: times.length };
}

function lastOf(n) { return n.turns.length ? n.turns[n.turns.length - 1] : 0; }

/** Frontier (best schedule per number of turns) and the recommended schedule. */
function choose(nodes, confidence) {
  const frontier = new Map();
  for (const n of nodes) {
    const k = n.turns.length;
    const cur = frontier.get(k);
    if (!cur || n.o.pSuccess > cur.o.pSuccess || (n.o.pSuccess === cur.o.pSuccess && n.o.killedMean > cur.o.killedMean)) frontier.set(k, n);
  }
  const rows = [...frontier.entries()].sort((a, b) => a[0] - b[0]).map(([k, n]) => ({ count: k, turns: n.turns, outcome: n.o }));
  let pick = rows.find((r) => r.outcome.pSuccess >= confidence);
  if (!pick) pick = rows.reduce((b, r) => (r.outcome.pSuccess > b.outcome.pSuccess ? r : b), rows[0]);
  return { frontier: rows, pick, metConfidence: pick.outcome.pSuccess >= confidence };
}

/** Exhaustive search over every schedule (exponential; for checking the beam on small cases). */
export function brutePlan(model, fit, ensemble, opts) {
  const horizonH = opts.horizonDays * 24;
  const times = decisionTimes(model, ensemble.t, horizonH, opts.hour);
  if (times.length > 16) throw new Error('brute force is limited to 16 decision days');
  const lastHist = fit.turns.length ? fit.turns[fit.turns.length - 1] : -Infinity;
  const nodes = [];
  for (let mask = 0; mask < 1 << times.length; mask++) {
    const turns = times.filter((_, i) => mask & (1 << i));
    if (turns.length > opts.maxTurns) continue;
    let ok = true, last = lastHist;
    for (const t of turns) { if (t - last < opts.minGapDays * 24 - 1e-9) ok = false; last = t; }
    if (!ok) continue;
    const e = cloneEnsemble(ensemble);
    advanceEnsemble(e, ensemble.t + horizonH, turns, null);
    nodes.push({ turns, o: evaluate(e) });
  }
  return { ...choose(nodes, model.rules.confidence), evaluated: nodes.length };
}
