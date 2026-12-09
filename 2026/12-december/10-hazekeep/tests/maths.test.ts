// Linear algebra and physics against closed forms and independent methods.
import { test } from "node:test";
import assert from "node:assert/strict";
import { add, cholesky, expm, eye, fromRows, matVec, mul, norm1, scale, solve, zeros } from "../src/linalg.js";
import { continuous, discretise, infiltrationFactors, processNoiseQuadrature, simulate, simulateRK4, type House, type Params } from "../src/model.js";
import { Rng } from "../src/rng.js";
import { randomHouse } from "../src/validate.js";

const close = (a: number, b: number, tol: number, msg = ""): void => {
  assert.ok(Math.abs(a - b) <= tol * Math.max(1, Math.abs(b)), `${msg} ${a} vs ${b}`);
};

test("expm of a diagonal matrix is the exponential of its entries", () => {
  const E = expm(fromRows([[1, 0, 0], [0, -2, 0], [0, 0, 30]]));
  close(E.d[0]!, Math.E, 1e-14);
  close(E.d[4]!, Math.exp(-2), 1e-14);
  close(E.d[8]!, Math.exp(30), 1e-12);
});

test("expm of a rotation generator gives cos and sin (closed form)", () => {
  for (const th of [0.1, 1, 3, 10, 50]) {
    const E = expm(fromRows([[0, -th], [th, 0]]));
    close(E.d[0]!, Math.cos(th), 1e-11, `cos ${th}`);
    close(E.d[2]!, Math.sin(th), 1e-11, `sin ${th}`);
  }
});

test("expm of a nilpotent matrix is its finite Taylor series", () => {
  const E = expm(fromRows([[0, 2, 3], [0, 0, 4], [0, 0, 0]]));
  // I + N + N²/2, N² = [[0,0,8],[0,0,0],[0,0,0]]
  assert.deepEqual(Array.from(E.d).map((v) => Math.round(v * 1e12) / 1e12), [1, 2, 7, 0, 1, 4, 0, 0, 1]);
});

test("property: expm(A)·expm(−A) = I for random matrices", () => {
  const rng = new Rng(3);
  for (let k = 0; k < 50; k++) {
    const n = 1 + rng.int(7);
    const A = zeros(n, n);
    for (let i = 0; i < n * n; i++) A.d[i] = 3 * rng.normal();
    const P = mul(expm(A), expm(scale(A, -1)));
    const err = norm1(add(P, eye(n), -1));
    assert.ok(err < 1e-8 * Math.max(1, norm1(expm(A))), `err ${err}`);
  }
});

test("LU solve and Cholesky on random systems", () => {
  const rng = new Rng(5);
  for (let k = 0; k < 30; k++) {
    const n = 1 + rng.int(9);
    const A = zeros(n, n);
    for (let i = 0; i < n * n; i++) A.d[i] = rng.normal();
    for (let i = 0; i < n; i++) A.d[i * n + i]! += n;
    const x = zeros(n, 1);
    for (let i = 0; i < n; i++) x.d[i] = rng.normal();
    const b = mul(A, x);
    const y = solve(A, b);
    for (let i = 0; i < n; i++) close(y.d[i]!, x.d[i]!, 1e-10);
    const S = mul(A, fromRows(Array.from({ length: n }, (_, i) => Array.from({ length: n }, (_, j) => A.d[j * n + i]!))));
    const L = cholesky(S);
    assert.ok(L);
  }
  assert.equal(cholesky(fromRows([[1, 2], [2, 1]])), null);
});

const one = (V: number): House => ({ zones: [{ id: "r", name: "r", volume: V, plan: [0, 0, 1, 1] }], links: [] });
const P0: Params = { P: 0.8, a: 0.5, k: 0.2, m: 1, eta: 0.9, sigma: 1, q: 0 };

test("single room: infiltration factor equals P·a/(a + k + η·CADR/V)", () => {
  for (const cadr of [0, 50, 300]) {
    const f = infiltrationFactors(one(40), P0, [cadr])[0]!;
    close(f, (0.8 * 0.5) / (0.5 + 0.2 + (0.9 * cadr) / 40), 1e-13);
  }
});

test("single room: exact step response to a jump in outdoor PM2.5", () => {
  const V = 40, cadr = 100, dt = 1 / 6;
  const lam = P0.a + P0.k + (P0.eta * cadr) / V;
  const T = 60;
  const out = new Float64Array(T).fill(100);
  out[0] = 0; // starts clean; from step 1 on, a constant 100 (the step average at t=0 is 50)
  const traj = simulate(one(V), P0, dt, out, () => [cadr]);
  let c = 0;
  for (let t = 1; t < T; t++) {
    const u = t === 1 ? 50 : 100;
    const css = (P0.P * P0.a * u) / lam;
    c = css + (c - css) * Math.exp(-lam * dt);
    close(traj[t]![0]!, c, 1e-12, `t=${t}`);
  }
});

test("multi-room exact steps agree with fine RK4 on random homes", () => {
  const rng = new Rng(11);
  for (let k = 0; k < 10; k++) {
    const h = randomHouse(rng);
    const n = h.zones.length;
    const cadr = Float64Array.from({ length: n }, () => (rng.uniform() < 0.4 ? 300 * rng.uniform() : 0));
    const p: Params = { ...P0, a: 0.2 + rng.uniform(), k: 0.1 + 0.3 * rng.uniform(), m: 0.5 + rng.uniform() };
    const outdoor = Float64Array.from({ length: 30 }, (_, t) => 20 + 80 * Math.sin(t / 5) ** 2);
    const exact = simulate(h, p, 1 / 6, outdoor, () => cadr);
    const rk = simulateRK4(h, p, 1 / 6, outdoor, cadr, 100);
    for (let t = 0; t < outdoor.length; t++) for (let i = 0; i < n; i++) close(exact[t]![i]!, rk[t]![i]!, 1e-9);
  }
});

test("Van Loan process-noise covariance matches Simpson quadrature", () => {
  const rng = new Rng(13);
  const h = randomHouse(rng);
  const p: Params = { ...P0, q: 1.7 };
  const cadr = new Float64Array(h.zones.length).fill(0);
  cadr[0] = 200;
  const { A, B } = continuous(h, p, cadr);
  const d = discretise(A, B, p.q, 0.5);
  const Q = processNoiseQuadrature(A, p.q, 0.5, 400);
  for (let i = 0; i < Q.d.length; i++) close(d.Qd.d[i]!, Q.d[i]!, 1e-8);
  // and Γ is ∫ e^{As} ds · B = A⁻¹(Φ − I)B
  const G = solve(A, mul(add(d.Phi, eye(A.r), -1), B));
  for (let i = 0; i < A.r; i++) close(d.Gam[i]!, G.d[i]!, 1e-10);
});

test("property: more CADR in any room never raises any room's concentration (monotone system)", () => {
  const rng = new Rng(17);
  for (let k = 0; k < 40; k++) {
    const h = randomHouse(rng);
    const n = h.zones.length;
    const base = Float64Array.from({ length: n }, () => 200 * rng.uniform());
    const more = Float64Array.from(base);
    more[rng.int(n)]! += 50 + 300 * rng.uniform();
    const outdoor = Float64Array.from({ length: 50 }, () => 5 + 200 * rng.uniform());
    const a = simulate(h, P0, 1 / 6, outdoor, () => base);
    const b = simulate(h, P0, 1 / 6, outdoor, () => more);
    for (let t = 0; t < 50; t++) for (let i = 0; i < n; i++) assert.ok(b[t]![i]! <= a[t]![i]! + 1e-9);
  }
});

test("matVec sanity", () => {
  assert.deepEqual(Array.from(matVec(fromRows([[1, 2], [3, 4]]), [1, 1])), [3, 7]);
});
