// What happens after one cardiac arrest: who is alerted, who accepts, who
// fetches a defibrillator, when CPR and the first shock start, and the
// chance of survival to hospital discharge from Valenzuela et al. (1997),
// "Estimating effectiveness of cardiac arrest interventions: a logistic
// regression survival model", Circulation 96:3308-3313:
//   P(survive) = 1 / (1 + exp(-(0.260 - 0.106 * CPR_min - 0.139 * Defib_min)))
// with both times in minutes from collapse.
//
// A "world" is one random arrest with every random number fixed (place,
// hour, ambulance time, volunteers present, their accept/decline coin and
// travel noise). Every policy is scored on the same worlds: common random
// numbers, so differences between policies have far less noise than the
// policies' own estimates (Glasserman 2004, sec. 4.2).

import { Rng, logistic } from './rng.js';
import { isNight, MIN_ROUTE_M } from './inference.js';
import { aedOpen } from './validate.js';

export const VALENZUELA = Object.freeze({ b0: 0.260, bCpr: 0.106, bDefib: 0.139 });

export function survivalProb(cprMin, defibMin) {
  return logistic(VALENZUELA.b0 - VALENZUELA.bCpr * cprMin - VALENZUELA.bDefib * defibMin);
}

// Arrests are commoner by day; weights from the usual diurnal shape (a
// morning peak, a night trough), normalised below.
const HOUR_WEIGHT = [0.5, 0.45, 0.4, 0.4, 0.45, 0.6, 0.9, 1.2, 1.4, 1.4, 1.35, 1.3, 1.3, 1.25, 1.2, 1.2, 1.2, 1.2, 1.15, 1.1, 1.0, 0.9, 0.75, 0.6];
const HOUR_CUM = (() => {
  const c = []; let s = 0;
  for (const w of HOUR_WEIGHT) { s += w; c.push(s); }
  return c.map((v) => v / s);
})();
export function drawHour(rng) {
  const u = rng.uniform();
  for (let h = 0; h < 24; h++) if (u <= HOUR_CUM[h]) return h;
  return 23;
}

export const NEVER_FETCH = -1;

// Shared context: scenario, network, distances from every AED, the largest
// radius any policy will use and the zone bounding boxes for pruning.
export function makeContext(scenario, net, rMax) {
  const aedDist = scenario.aeds.map((a) => net.distFrom(a.node));
  const boxes = net.nodesByZone.map((nodes) => {
    let x0 = Infinity, x1 = -Infinity, y0 = Infinity, y1 = -Infinity;
    for (const v of nodes) { x0 = Math.min(x0, net.xs[v]); x1 = Math.max(x1, net.xs[v]); y0 = Math.min(y0, net.ys[v]); y1 = Math.max(y1, net.ys[v]); }
    return { x0, x1, y0, y1 };
  });
  return { scenario, net, aedDist, rMax, boxes };
}

function boxDistance(b, x, y) {
  const dx = Math.max(b.x0 - x, 0, x - b.x1), dy = Math.max(b.y0 - y, 0, y - b.y1);
  return Math.hypot(dx, dy);
}

// Build one world. `draw` is one posterior draw of every parameter.
// extraPerZone > 0 adds a separately-seeded pool of would-be recruits in
// each zone, tagged with their zone, so recruitment can be scored with the
// same worlds (coupling by superposition of Poisson processes).
export function makeWorld(ctx, zone, index, seed, draw, { node = null, hour = null, extraPerZone = 0 } = {}) {
  const { scenario, net, aedDist, rMax, boxes } = ctx;
  const rng = new Rng(seed, 7001, zone, index);
  const nodes = net.nodesByZone[zone];
  const u = node ?? nodes[rng.int(nodes.length)];
  const h = hour ?? drawHour(rng);
  const night = isNight(h) ? 1 : 0;
  const [mu, sd] = draw.amb[zone];
  const ambS = Math.min(7200, Math.exp(mu + sd * rng.normal()));
  const bystander = rng.uniform() < scenario.settings.bystanderCprProb;
  const du = net.distFrom(u);
  const open = scenario.aeds.map((a) => aedOpen(a, h));
  const ux = net.xs[u], uy = net.ys[u];
  const vols = { straight: [], route: [], p: [], acc: [], tDirect: [], tAed: [], extra: [], tag: [] };
  const addFrom = (y, count, vrng, tag) => {
    const zn = net.nodesByZone[y];
    for (let k = 0; k < count; k++) {
      const v = zn[vrng.int(zn.length)];
      const ua = vrng.uniform(), eps = vrng.normal();
      const s = Math.hypot(net.xs[v] - ux, net.ys[v] - uy);
      if (s > rMax) continue;
      const d = du[v];
      if (!Number.isFinite(d)) continue;
      const p = logistic(draw.beta[0] + draw.beta[1] * s / 1000 + draw.beta[2] * night);
      const tD = Math.exp(draw.alpha[0] + draw.alpha[1] * Math.log(Math.max(d, MIN_ROUTE_M) / 1000) + draw.sigma * eps);
      let best = Infinity;
      for (let a = 0; a < aedDist.length; a++) {
        if (!open[a]) continue;
        const via = aedDist[a][v] + aedDist[a][u];
        if (via < best) best = via;
      }
      let tA = Infinity, extra = Infinity;
      if (Number.isFinite(best)) {
        tA = Math.exp(draw.alpha[0] + draw.alpha[1] * Math.log(Math.max(best, MIN_ROUTE_M) / 1000) + draw.sigma * eps) + scenario.settings.aedRetrievalS;
        extra = best - d;
      }
      vols.straight.push(s); vols.route.push(d); vols.p.push(p); vols.acc.push(ua < p); vols.tDirect.push(tD);
      vols.tAed.push(tA); vols.extra.push(extra); vols.tag.push(tag);
    }
  };
  for (let y = 0; y < scenario.zones.length; y++) {
    if (boxDistance(boxes[y], ux, uy) > rMax) continue;
    const vr = new Rng(seed, 7002, zone, index, y);
    addFrom(y, vr.poisson(scenario.zones[y].volunteers), vr, -1);
    if (extraPerZone > 0) {
      const er = new Rng(seed, 7003, zone, index, y);
      addFrom(y, er.poisson(extraPerZone), er, y);
    }
  }
  return { zone, node: u, hour: h, ambS, bystander, vols };
}

// Score one policy on one world. includeTag: which recruit pool counts
// (-1 means only the real volunteers).
export function evaluatePolicy(world, policy, settings, includeTag = -2) {
  const { r, D } = policy;
  const v = world.vols;
  const n = r > 0 ? v.straight.length : 0;
  let firstAny = Infinity, firstAed = Infinity, alerted = 0, accepted = 0, fetchers = 0;
  for (let i = 0; i < n; i++) {
    if (v.tag[i] !== -1 && v.tag[i] !== includeTag) continue;
    if (v.straight[i] > r) continue;
    alerted++;
    if (!v.acc[i]) continue;
    accepted++;
    if (D !== NEVER_FETCH && v.extra[i] <= D && Number.isFinite(v.tAed[i])) {
      fetchers++;
      if (v.tAed[i] < firstAed) firstAed = v.tAed[i];
      if (v.tAed[i] < firstAny) firstAny = v.tAed[i];
    } else if (v.tDirect[i] < firstAny) firstAny = v.tDirect[i];
  }
  const c0 = settings.collapseToCallS;
  let cpr = Math.min(world.ambS, firstAny);
  if (world.bystander) cpr = Math.min(cpr, settings.dispatcherCprS);
  const defib = Math.min(world.ambS + settings.ambulanceDefibS, firstAed);
  return {
    surv: survivalProb((c0 + cpr) / 60, (c0 + defib) / 60),
    alerted, accepted, fetchers,
    volunteerFirst: firstAny < world.ambS ? 1 : 0,
    aedFirst: firstAed < world.ambS + settings.ambulanceDefibS ? 1 : 0,
  };
}

export function policyLabel(p) {
  if (p.r === 0) return 'no alerts';
  const f = p.D === NEVER_FETCH ? 'no AED fetch' : p.D >= 1e8 ? 'always fetch' : `fetch if detour <= ${p.D} m`;
  return `${p.r} m, ${f}`;
}

export const DEFAULT_RADII = [0, 400, 600, 800, 1000, 1300, 1600, 2000];
export const DEFAULT_DETOURS = [NEVER_FETCH, 150, 300, 600, 1e9];

export function policyGrid(radii = DEFAULT_RADII, detours = DEFAULT_DETOURS) {
  const out = [];
  for (const r of radii) {
    if (r === 0) { out.push({ r: 0, D: NEVER_FETCH }); continue; }
    for (const D of detours) out.push({ r, D });
  }
  return out;
}

// Score every policy for one zone on n worlds drawn across the posterior.
// Returns per-policy means plus the per-world survival vectors (for paired
// standard errors).
export function scoreZone(ctx, draws, zone, policies, n, seed) {
  const P = policies.length;
  const surv = policies.map(() => new Float64Array(n));
  const alerted = new Float64Array(P), volFirst = new Float64Array(P), aedFirst = new Float64Array(P), accepted = new Float64Array(P);
  for (let i = 0; i < n; i++) {
    const draw = draws[i % draws.length];
    const w = makeWorld(ctx, zone, i, seed, draw);
    for (let p = 0; p < P; p++) {
      const e = evaluatePolicy(w, policies[p], ctx.scenario.settings);
      surv[p][i] = e.surv; alerted[p] += e.alerted; volFirst[p] += e.volunteerFirst; aedFirst[p] += e.aedFirst; accepted[p] += e.accepted;
    }
  }
  return policies.map((pol, p) => ({
    policy: pol,
    surv: mean64(surv[p]),
    se: Math.sqrt(var64(surv[p]) / n),
    alerted: alerted[p] / n,
    accepted: accepted[p] / n,
    volunteerFirst: volFirst[p] / n,
    aedFirst: aedFirst[p] / n,
    samples: surv[p],
  }));
}

export function mean64(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i]; return s / a.length; }
export function var64(a) {
  const m = mean64(a); let s = 0;
  for (let i = 0; i < a.length; i++) s += (a[i] - m) ** 2;
  return a.length > 1 ? s / (a.length - 1) : 0;
}

// Per-node picture under a plan: chance a volunteer beats the ambulance,
// chance a defibrillator arrives first, and survival with and without the
// scheme. Each node uses its own zone's policy.
export function nodeCoverage(ctx, draws, policies, perNode, seed) {
  const { net, scenario } = ctx;
  const out = [];
  for (let u = 0; u < net.n; u++) {
    const z = net.zoneOf[u];
    let vf = 0, af = 0, s = 0, s0 = 0;
    for (let i = 0; i < perNode; i++) {
      const w = makeWorld(ctx, z, 500000 + u * perNode + i, seed, draws[i % draws.length], { node: u });
      const e = evaluatePolicy(w, policies[z], scenario.settings);
      const e0 = evaluatePolicy(w, { r: 0, D: NEVER_FETCH }, scenario.settings);
      vf += e.volunteerFirst; af += e.aedFirst; s += e.surv; s0 += e0.surv;
    }
    out.push({ node: u, volunteerFirst: vf / perNode, aedFirst: af / perNode, surv: s / perNode, survNone: s0 / perNode });
  }
  return out;
}
