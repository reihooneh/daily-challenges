import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Rng } from '../src/rng.js';
import { Network, floydWarshall } from '../src/network.js';
import { parseScenario } from '../src/validate.js';
import { survivalProb, evaluatePolicy, makeContext, makeWorld, NEVER_FETCH, policyGrid, scoreZone } from '../src/outcome.js';
import { lagrangianPlan, bruteForcePlan } from '../src/optimise.js';
import { buildTown, truthDraw } from '../src/synth.js';

const SETTINGS = { collapseToCallS: 120, bystanderCprProb: 0, dispatcherCprS: 60, aedRetrievalS: 60, ambulanceDefibS: 60, budget: 2 };

test('Valenzuela survival model reproduces its published form', () => {
  // logit = 0.260 - 0.106 CPR - 0.139 Defib (minutes)
  assert.ok(Math.abs(survivalProb(0, 0) - 1 / (1 + Math.exp(-0.26))) < 1e-15);
  assert.ok(Math.abs(survivalProb(5, 10) - 1 / (1 + Math.exp(1.66))) < 1e-12);
  assert.ok(survivalProb(4, 8) > survivalProb(5, 8) && survivalProb(4, 8) > survivalProb(4, 9));
});

test('Dijkstra agrees with Floyd-Warshall on random graphs', () => {
  for (let seed = 0; seed < 8; seed++) {
    const r = new Rng(seed);
    const n = 8 + r.int(25);
    const nodes = Array.from({ length: n }, () => [r.uniform() * 1000, r.uniform() * 1000, 'Z']);
    const edges = [];
    for (let i = 1; i < n; i++) edges.push([i, r.int(i)]);
    for (let k = 0; k < n; k++) { const a = r.int(n), b = r.int(n); if (a !== b) edges.push([a, b]); }
    const sc = parseScenario({ zones: { Z: { volunteers: 1, arrestsPerMonth: 1 } }, nodes, edges: edges.map(([a, b]) => [a, b, Math.hypot(nodes[a][0] - nodes[b][0], nodes[a][1] - nodes[b][1]) * (1 + r.uniform())]) });
    const net = new Network(sc);
    const F = floydWarshall(net);
    for (let s = 0; s < n; s++) {
      const d = net.dijkstra(s);
      for (let t = 0; t < n; t++) assert.ok(Math.abs(d[t] - F[s][t]) < 1e-9);
    }
    assert.equal(net.components(), 1);
  }
});

test('policy scoring matches the closed form for a Poisson field of volunteers', () => {
  // Volunteers form a Poisson process of density lam in the plane, each
  // accepts with probability p, travels at a constant pace c s/m and the
  // ambulance always takes T. The nearest acceptor distance D has
  // P(D > d) = exp(-p lam pi d^2), so expected survival is a 1-D integral.
  const lam = 30e-6, p = 0.25, c = 0.33, T = 540, r = 900;
  const f = (x) => survivalProb((120 + x) / 60, (120 + T + 60) / 60);
  let exact = Math.exp(-p * lam * Math.PI * r * r) * f(T);
  const h = 0.05;
  for (let d = h / 2; d < r; d += h) exact += f(Math.min(c * d, T)) * 2 * p * lam * Math.PI * d * Math.exp(-p * lam * Math.PI * d * d) * h;
  const rng = new Rng(17);
  const N = 40000;
  let s = 0, s2 = 0;
  for (let i = 0; i < N; i++) {
    const k = rng.poisson(lam * Math.PI * r * r);
    const vols = { straight: [], acc: [], tDirect: [], tAed: [], extra: [], tag: [] };
    for (let j = 0; j < k; j++) {
      const d = r * Math.sqrt(rng.uniform());
      vols.straight.push(d); vols.acc.push(rng.uniform() < p); vols.tDirect.push(c * d);
      vols.tAed.push(Infinity); vols.extra.push(Infinity); vols.tag.push(-1);
    }
    const e = evaluatePolicy({ ambS: T, bystander: false, vols }, { r, D: NEVER_FETCH }, SETTINGS);
    s += e.surv; s2 += e.surv * e.surv;
  }
  const m = s / N, se = Math.sqrt((s2 / N - m * m) / N);
  assert.ok(Math.abs(m - exact) < 4 * se, `${m} vs ${exact} (se ${se})`);
});

test('worlds alert exactly the expected number of volunteers at a fixed spot', () => {
  const { scenario, net } = buildTown(7);
  const ctx = makeContext(scenario, net, 700);
  const draw = truthDraw(6);
  const u = 200;
  let expected = 0;
  for (let y = 0; y < scenario.zones.length; y++) {
    const nodes = net.nodesByZone[y];
    const inside = nodes.filter((v) => net.straight(u, v) <= 700).length;
    expected += scenario.zones[y].volunteers * inside / nodes.length;
  }
  let s = 0; const n = 4000;
  for (let i = 0; i < n; i++) s += evaluatePolicy(makeWorld(ctx, net.zoneOf[u], i, 5, draw, { node: u }), { r: 700, D: NEVER_FETCH }, scenario.settings).alerted;
  assert.ok(Math.abs(s / n - expected) < 4 * Math.sqrt(expected / n), `${s / n} vs ${expected}`);
});

test('property: on the same world, a wider radius never lowers survival without AED fetching', () => {
  const { scenario, net } = buildTown(7);
  const ctx = makeContext(scenario, net, 2000);
  const draw = truthDraw(6);
  for (let i = 0; i < 300; i++) {
    const w = makeWorld(ctx, i % 6, i, 9, draw);
    let prev = -1, prevAl = -1;
    for (const r of [0, 300, 600, 1000, 1500, 2000]) {
      const e = evaluatePolicy(w, { r, D: NEVER_FETCH }, scenario.settings);
      assert.ok(e.surv >= prev - 1e-15 && e.alerted >= prevAl);
      prev = e.surv; prevAl = e.alerted;
    }
    assert.equal(evaluatePolicy(w, { r: 0, D: 1e9 }, scenario.settings).alerted, 0);
  }
});

test('Lagrangian plan is feasible, within its certificate, and matches brute force', () => {
  for (let seed = 0; seed < 60; seed++) {
    const r = new Rng(100 + seed);
    const Z = 2 + r.int(3), P = 2 + r.int(5);
    const table = Array.from({ length: Z }, () => {
      const rows = [{ surv: 0.1, alerted: 0 }];
      for (let p = 1; p < P; p++) rows.push({ surv: 0.1 + 0.15 * r.uniform(), alerted: 40 * r.uniform() });
      return rows;
    });
    const w = Array.from({ length: Z }, () => 0.5 + 3 * r.uniform());
    const V = 20 + 100 * r.uniform(), B = 3 * r.uniform();
    const lag = lagrangianPlan(table, w, V, B), bf = bruteForcePlan(table, w, V, B);
    assert.ok(lag.burden <= B + 1e-9, 'feasible');
    assert.ok(lag.value <= bf.value + 1e-12, 'cannot beat the optimum');
    assert.ok(lag.bound >= bf.value - 1e-9, 'dual bound is an upper bound');
    assert.ok(bf.value - lag.value <= lag.gap + 1e-9, 'certificate holds');
  }
});

test('the plan on a real grid of policies prefers no worse than doing nothing', () => {
  const { scenario, net } = buildTown(7);
  const grid = policyGrid([0, 600, 1200], [NEVER_FETCH, 300]);
  const ctx = makeContext(scenario, net, 1200);
  const table = scenario.zones.map((_, z) => scoreZone(ctx, [truthDraw(6)], z, grid, 120, 3));
  const w = scenario.zones.map((z) => z.arrestsPerMonth), V = 125;
  const plan = lagrangianPlan(table, w, V, 1.5);
  const none = table.reduce((s, rows, z) => s + w[z] * rows[0].surv, 0);
  assert.ok(plan.value >= none);
  const bf = bruteForcePlan(table, w, V, 1.5);
  assert.ok(bf.value - plan.value <= plan.gap + 1e-9);
});
