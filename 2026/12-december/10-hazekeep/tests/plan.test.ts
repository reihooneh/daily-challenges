// The optimiser against exhaustive search, the clean-room sizing against a closed form.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  branchAndBound, bruteForce, cleanRoomCadr, combineDba, expandUnits, Exposure, feasible, ruleOfThumb, usage, type EpisodeSpec,
} from "../src/plan.js";
import type { Model, Occupancy, Zone } from "../src/input.js";
import type { Params } from "../src/model.js";
import { Rng } from "../src/rng.js";

const P: Params = { P: 0.8, a: 0.5, k: 0.2, m: 1, eta: 0.85, sigma: 1, q: 0 };

test("sound levels add as energy", () => {
  assert.ok(Math.abs(combineDba([40, 40]) - 43.0103) < 1e-3);
  assert.equal(combineDba([]), -Infinity);
  assert.ok(Math.abs(combineDba([50, 30]) - 50.0432) < 1e-3);
});

function smallSpec(rng: Rng, nz: number): EpisodeSpec {
  const zones: Zone[] = Array.from({ length: nz }, (_, i) => ({ id: `z${i}`, name: `Z${i}`, volume: 20 + 50 * rng.uniform(), plan: [i, 0, 1, 1] as const }));
  const links = [];
  for (let i = 1; i < nz; i++) links.push({ a: i - 1, b: i, flow: 40 + 200 * rng.uniform() });
  const occupancy: Occupancy[] = [
    { zone: 0, fromH: 22, toH: 7, people: 2 },
    { zone: nz - 1, fromH: 8, toH: 18, people: 1 + rng.int(3) },
  ];
  const outdoor = Float64Array.from({ length: 72 }, (_, t) => 30 + 150 * Math.sin(t / 20) ** 2);
  return { house: { zones, links }, zones, occupancy, dt: 0.5, outdoor, startHour: 0, nightFrom: 22, nightTo: 7 };
}

test("branch and bound finds exactly the brute-force optimum on random small homes", () => {
  const rng = new Rng(31);
  for (let k = 0; k < 12; k++) {
    const spec = smallSpec(rng, 2 + rng.int(2));
    const draws: Params[] = [P, { ...P, a: 0.3 + rng.uniform(), k: 0.1 + 0.2 * rng.uniform() }];
    const cat: Model[] = [
      { name: "small", price: 100, count: 1 + rng.int(2), speeds: [{ cadr: 100, dba: 30, watts: 10 }, { cadr: 200, dba: 45, watts: 30 }] },
      { name: "big", price: 250, count: 1, speeds: [{ cadr: 300, dba: 38, watts: 30 }, { cadr: 550, dba: 52, watts: 70 }] },
    ];
    const lim = { budget: 150 + 300 * rng.uniform(), nightDba: 32 + 10 * rng.uniform(), dayDba: 50, watts: 40 + 80 * rng.uniform() };
    const units = expandUnits(cat);
    const bb = branchAndBound(new Exposure(spec, draws), units, lim);
    const bf = bruteForce(new Exposure(spec, draws), units, lim);
    assert.ok(bb.proven);
    assert.ok(Math.abs(bb.value - bf.value) < 1e-9 * Math.max(1, bf.value), `case ${k}: bb ${bb.value} bf ${bf.value}`);
    const ex = new Exposure(spec, draws);
    assert.ok(feasible(usage(spec.zones.length, units, bb.placed), lim, ex.sleptIn, ex.dayUsed));
    const rule = ruleOfThumb(ex, units, lim);
    assert.ok(feasible(usage(spec.zones.length, units, rule), lim, ex.sleptIn, ex.dayUsed));
  }
});

test("clean-room CADR matches the single-room closed form at constant smoke", () => {
  const V = 40, cout = 200, target = 15;
  const zones: Zone[] = [{ id: "r", name: "r", volume: V, plan: [0, 0, 1, 1] }];
  const spec: EpisodeSpec = {
    house: { zones, links: [] }, zones, occupancy: [{ zone: 0, fromH: 0, toH: 24, people: 1 }], dt: 1,
    outdoor: new Float64Array(48).fill(cout), startHour: 0, nightFrom: 22, nightTo: 7,
  };
  const ex = new Exposure(spec, [P]);
  const got = cleanRoomCadr(ex, 0, target, 0.9);
  // steady state P·a·Cout/(a + k + η·CADR/V) = target
  const want = (V * ((P.P * P.a * cout) / target - P.a - P.k)) / P.eta;
  assert.ok(Math.abs(got - want) < 1, `${got} vs ${want}`);
  assert.equal(cleanRoomCadr(ex, 0, 500, 0.9), 0);
});

test("exposure is the occupancy-weighted mean concentration", () => {
  const zones: Zone[] = [{ id: "r", name: "r", volume: 40, plan: [0, 0, 1, 1] }];
  const spec: EpisodeSpec = {
    house: { zones, links: [] }, zones, occupancy: [{ zone: 0, fromH: 0, toH: 24, people: 3 }], dt: 1,
    outdoor: new Float64Array(10).fill(100), startHour: 0, nightFrom: 22, nightTo: 7,
  };
  const v = new Exposure(spec, [P]).value([0], [0]);
  assert.ok(Math.abs(v - (100 * P.P * P.a) / (P.a + P.k)) < 1e-9);
});
