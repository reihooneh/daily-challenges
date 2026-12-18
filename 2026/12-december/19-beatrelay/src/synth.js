// Synthetic towns and alert logs with known true parameters, so every
// estimate and every plan can be checked against the truth.

import { Rng } from './rng.js';
import { parseScenario } from './validate.js';
import { Network } from './network.js';
import { makeContext, makeWorld } from './outcome.js';

export const TRUTH = Object.freeze({
  beta: [-0.5, -1.4, -0.9],
  alpha: [Math.log(330), 0.75],
  sigma: 0.35,
  ambMedianS: [560, 480, 540, 620, 720, 900],
  ambSd: 0.3,
});

const ZONES = [
  ['Harbour', 24, 1.6], ['Centre', 40, 2.8], ['Station', 30, 2.0],
  ['Parkside', 16, 1.4], ['Hillcrest', 10, 1.1], ['Outskirts', 5, 0.8],
];

export function truthDraw(nZones, truth = TRUTH) {
  return {
    beta: truth.beta.slice(), alpha: truth.alpha.slice(), sigma: truth.sigma,
    amb: Array.from({ length: nZones }, (_, z) => [Math.log(truth.ambMedianS[z % truth.ambMedianS.length]), truth.ambSd]),
  };
}

// A jittered street grid with some streets missing, split into 3 x 2 zones.
export function makeTown(seed = 7, { cols = 22, rows = 18, spacing = 150, aeds = 14 } = {}) {
  const rng = new Rng(seed, 11);
  const nodes = [];
  for (let r = 0; r < rows; r++) {
    for (let c = 0; c < cols; c++) {
      const zc = Math.min(2, Math.floor((3 * c) / cols)), zr = Math.min(1, Math.floor((2 * r) / rows));
      const x = c * spacing + (rng.uniform() - 0.5) * 30, y = r * spacing + (rng.uniform() - 0.5) * 30;
      nodes.push([Math.round(x * 10) / 10, Math.round(y * 10) / 10, ZONES[zr * 3 + zc][0]]);
    }
  }
  const id = (r, c) => r * cols + c;
  let edges = [];
  for (let r = 0; r < rows; r++) for (let c = 0; c < cols; c++) {
    if (c + 1 < cols) edges.push([id(r, c), id(r, c + 1)]);
    if (r + 1 < rows) edges.push([id(r, c), id(r + 1, c)]);
  }
  // Remove about 12 % of streets, never disconnecting the town.
  const n = nodes.length;
  const connected = (es) => {
    const adj = Array.from({ length: n }, () => []);
    for (const [a, b] of es) { adj[a].push(b); adj[b].push(a); }
    const seen = new Uint8Array(n); const st = [0]; seen[0] = 1; let cnt = 1;
    while (st.length) { const u = st.pop(); for (const v of adj[u]) if (!seen[v]) { seen[v] = 1; cnt++; st.push(v); } }
    return cnt === n;
  };
  const target = Math.floor(edges.length * 0.12);
  for (let k = 0, removed = 0; k < edges.length * 3 && removed < target; k++) {
    const i = rng.int(edges.length);
    const trial = edges.slice(0, i).concat(edges.slice(i + 1));
    if (connected(trial)) { edges = trial; removed++; }
  }
  edges = edges.map(([a, b]) => {
    const s = Math.hypot(nodes[a][0] - nodes[b][0], nodes[a][1] - nodes[b][1]);
    return [a, b, Math.round(s * (1 + 0.1 * rng.uniform()) * 10) / 10];
  });
  const aedList = [];
  const used = new Set();
  while (aedList.length < aeds) {
    const node = rng.int(n);
    if (used.has(node)) continue;
    used.add(node);
    const u = rng.uniform();
    aedList.push({ node, hours: u < 0.4 ? [0, 24] : u < 0.75 ? [8, 18] : [7, 22] });
  }
  const zones = {};
  for (const [name, volunteers, arrestsPerMonth] of ZONES) zones[name] = { volunteers, arrestsPerMonth };
  return { name: 'Synthetic harbour town', zones, nodes, edges, aeds: aedList, settings: { budget: 2.0 } };
}

// Simulate a scheme's history under a fixed historical policy (alert
// everyone within histRadius metres). Returns parsed-form alerts.
export function simulateAlerts(scenario, net, months, seed, { truth = TRUTH, histRadius = 1000 } = {}) {
  const draw = truthDraw(scenario.zones.length, truth);
  const ctx = makeContext(scenario, net, histRadius);
  const rng = new Rng(seed, 21);
  const alerts = [];
  let next = 0;
  scenario.zones.forEach((zone, z) => {
    const count = rng.poisson(zone.arrestsPerMonth * months);
    for (let i = 0; i < count; i++) {
      const w = makeWorld(ctx, z, 100000 + i, seed, draw);
      const ambS = Math.max(1, Math.round(w.ambS));
      const a = { id: `A${String(next++).padStart(5, '0')}`, zone: z, hour: w.hour, ambulanceS: ambS, vols: [] };
      for (let k = 0; k < w.vols.straight.length; k++) {
        if (w.vols.tag[k] !== -1 || w.vols.straight[k] > histRadius) continue;
        const accepted = w.vols.acc[k];
        const t = Math.max(1, Math.round(w.vols.tDirect[k]));
        const censored = accepted && t > ambS;
        a.vols.push({
          straightM: Math.round(w.vols.straight[k]),
          routeM: Math.max(Math.round(w.vols.straight[k]), Math.round(w.vols.route[k])),
          accepted,
          arrivalS: accepted && !censored ? t : null,
          censored,
        });
      }
      alerts.push(a);
    }
  });
  return alerts;
}

export function alertsToCsv(alerts, scenario) {
  const lines = ['alert_id,zone,hour,ambulance_s,straight_m,route_m,accepted,arrival_s,censored'];
  for (const a of alerts) {
    const head = `${a.id},${scenario.zones[a.zone].name},${a.hour},${a.ambulanceS}`;
    if (a.vols.length === 0) { lines.push(`${head},,,,,`); continue; }
    for (const v of a.vols) {
      lines.push(`${head},${v.straightM},${v.routeM},${v.accepted ? 1 : 0},${v.arrivalS ?? ''},${v.accepted ? (v.censored ? 1 : 0) : ''}`);
    }
  }
  return lines.join('\n') + '\n';
}

export function buildTown(seed = 7, opts) {
  const raw = makeTown(seed, opts);
  const scenario = parseScenario(raw);
  return { raw, scenario, net: new Network(scenario) };
}
