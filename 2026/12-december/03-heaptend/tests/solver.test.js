import test from 'node:test';
import assert from 'node:assert/strict';
import { buildModel } from '../src/input.js';
import { Pile, Grid, solveLine } from '../src/pile.js';
import { ctmi, logKillRate, HEAT_PER_KG_VS, AIR_O2 } from '../src/kinetics.js';
import { Rng } from '../src/rng.js';

test('Thomas line solve matches dense Gaussian elimination', () => {
  const rng = new Rng(5);
  for (let trial = 0; trial < 20; trial++) {
    const n = 1 + rng.int(12);
    const a = rng.next() * 5, bS = rng.next() * 3, bE = rng.next() * 3, vS = rng.next() * 50, vE = rng.next() * 50;
    const sink = Float64Array.from({ length: n }, () => rng.next() * 4);
    const u = Float64Array.from({ length: n }, () => rng.next() * 70);
    const line = Int32Array.from({ length: n }, (_, i) => i);
    // dense system
    const A = Array.from({ length: n }, () => new Array(n + 1).fill(0));
    for (let i = 0; i < n; i++) {
      let diag = 1 + 0.5 * sink[i];
      if (n === 1) diag += bS + bE;
      else {
        diag += a * ((i > 0) + (i < n - 1));
        if (i === 0) diag += bS;
        if (i === n - 1) diag += bE;
        if (i > 0) A[i][i - 1] = -a;
        if (i < n - 1) A[i][i + 1] = -a;
      }
      A[i][i] = diag;
      A[i][n] = u[i] + (i === 0 ? bS * vS : 0) + (i === n - 1 ? bE * vE : 0);
    }
    for (let c = 0; c < n; c++) {
      for (let r = c + 1; r < n; r++) { const f = A[r][c] / A[c][c]; for (let k = c; k <= n; k++) A[r][k] -= f * A[c][k]; }
    }
    const x = new Array(n);
    for (let r = n - 1; r >= 0; r--) { let s = A[r][n]; for (let k = r + 1; k < n; k++) s -= A[r][k] * x[k]; x[r] = s / A[r][r]; }
    solveLine(u, line, a, bS, vS, bE, vE, sink, new Float64Array(n), new Float64Array(n));
    for (let i = 0; i < n; i++) assert.ok(Math.abs(u[i] - x[i]) < 1e-9, `trial ${trial} i ${i}`);
  }
});

/** A rectangular "pile" with every face held at 0 C and no biology: pure heat conduction. */
function rectangleModel(cell, dtH) {
  const m = buildModel({
    pile: { baseWidth: 1.2, topWidth: 1.2, height: 0.8, cell },
    site: { ambientMean: 0, ambientSwing: 0, ground: 0, surfaceH: 200, groundR: 0 },
    start: { temperature: 0 },
    kinetics: { vigorSd: 0 },
  });
  m.site.surfaceH = 1e12; // Dirichlet at the faces
  return { m, dtH };
}

function exactDecay(cell, dtH, hours) {
  const { m } = rectangleModel(cell, dtH);
  const p = new Pile(m, { kmax: 0.005, vent: 1e-9, dOx: 1e-4, degradable: 0.05 });
  p.S.fill(0);
  const g = p.grid, Lx = 1.2, Ly = 0.8;
  for (let k = 0; k < g.n; k++) p.T[k] = 50 * Math.sin((Math.PI * (g.x[k] + Lx / 2)) / Lx) * Math.sin((Math.PI * g.y[k]) / Ly);
  for (let s = 0; s < hours / dtH; s++) p.step(dtH, null);
  const kappa = m.material.conductivity / p.cv;
  const decay = Math.exp(-kappa * Math.PI * Math.PI * (1 / (Lx * Lx) + 1 / (Ly * Ly)) * hours * 3600);
  let err = 0, ref = 0;
  for (let k = 0; k < g.n; k++) {
    const e = 50 * decay * Math.sin((Math.PI * (g.x[k] + Lx / 2)) / Lx) * Math.sin((Math.PI * g.y[k]) / Ly);
    err = Math.max(err, Math.abs(p.T[k] - e)); ref = Math.max(ref, Math.abs(e));
  }
  return err / ref;
}

test('LOD heat solver matches the exact decaying eigenmode on a rectangle', () => {
  const coarse = exactDecay(0.1, 2, 48);
  const fine = exactDecay(0.05, 0.5, 48);
  assert.ok(coarse < 0.06, `coarse relative error ${coarse}`);
  assert.ok(fine < coarse / 2, `refining should cut the error: ${fine} vs ${coarse}`);
});

test('energy is conserved when the pile is sealed: heat released equals heat stored', () => {
  const m = buildModel({ kinetics: { vigorSd: 0 } });
  m.site.surfaceH = 0; m.site.groundR = 1e15;
  const p = new Pile(m, { kmax: 0.3, vent: 1e-12, dOx: 1e-4, degradable: 0.4 });
  const energy = () => {
    let e = 0;
    for (let k = 0; k < p.T.length; k++) e += p.T[k] * p.cv + HEAT_PER_KG_VS * p.S[k];
    return e;
  };
  const e0 = energy();
  for (let h = 0; h < 72; h++) p.step(1, null);
  assert.ok(Math.abs(energy() - e0) / e0 < 1e-6, 'energy drift');
  assert.ok(p.remaining() < 1, 'something was eaten');
});

test('oxygen stays between zero and fresh air, and the core runs short', () => {
  const m = buildModel({});
  const p = new Pile(m, { kmax: 0.4, vent: 10, dOx: 2e-5, degradable: 0.6 });
  for (let h = 0; h < 96; h++) p.step(1, null);
  let lo = Infinity, hi = -Infinity;
  for (const v of p.c) { lo = Math.min(lo, v); hi = Math.max(hi, v); }
  assert.ok(lo >= -1e-12 && hi <= AIR_O2 + 1e-12);
  assert.ok(p.c[p.grid.nearest(0, 0.4)] < 0.05, 'deep core should be oxygen-limited');
});

test('turning mixes temperature and food evenly, refills air and keeps parcels a permutation', () => {
  const m = buildModel({});
  const p = new Pile(m, m.truth);
  for (let h = 0; h < 48; h++) p.step(1, null);
  const meanBefore = p.meanTemp();
  p.turn(new Rng(1));
  const air = 22 + 6 * Math.sin((2 * Math.PI * (8 + 48 - 9)) / 24);
  assert.ok(Math.abs(p.T[0] - (meanBefore - m.kinetics.turnLoss * (meanBefore - air))) < 1e-9);
  assert.ok(p.c.every((v) => v === AIR_O2));
  const seen = new Set(p.parcelOf);
  assert.equal(seen.size, p.grid.n);
});

test('CTMI is 1 at the optimum, 0 outside, and continuous', () => {
  assert.equal(ctmi(58, 5, 58, 71.6), 1);
  assert.equal(ctmi(4, 5, 58, 71.6), 0);
  assert.equal(ctmi(72, 5, 58, 71.6), 0);
  for (let T = 5.5; T < 71; T += 0.5) {
    assert.ok(Math.abs(ctmi(T, 5, 58, 71.6) - ctmi(T + 0.01, 5, 58, 71.6)) < 0.01);
  }
});

test('thermal death rate: tenfold per z degrees', () => {
  const kill = { tRef: 55, dRefHours: 4, z: 5 };
  assert.ok(Math.abs(logKillRate(55, kill) - 0.25) < 1e-12);
  assert.ok(Math.abs(logKillRate(60, kill) / logKillRate(55, kill) - 10) < 1e-9);
});

test('grid geometry: rows and columns are contiguous and cover every cell once', () => {
  const g = new Grid({ baseWidth: 3, topWidth: 0.6, height: 1.5, cell: 0.1 });
  const countRows = g.rows.reduce((s, r) => s + r.length, 0);
  const countCols = g.cols.reduce((s, c) => s + c.length, 0);
  assert.equal(countRows, g.n);
  assert.equal(countCols, g.n);
  assert.equal(g.nearest(10, 10), -1);
  assert.ok(g.nearest(0, 0.5) >= 0);
});
