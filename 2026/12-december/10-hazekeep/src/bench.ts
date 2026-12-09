// Timings of the hot paths, on the example home (six rooms, 432 ten-minute steps).

import { runFit, runPlan, dataOf, episodeOf } from "./analyse.js";
import { validateScenario } from "./input.js";
import { kalman } from "./kalman.js";
import { expm } from "./linalg.js";
import { continuous, StepCache } from "./model.js";
import { Exposure } from "./plan.js";
import { EXAMPLE_TRUTH, exampleScenario } from "./synth.js";

function time(label: string, reps: number, fn: () => void): string {
  fn(); // warm the JIT
  const t0 = process.hrtime.bigint();
  for (let i = 0; i < reps; i++) fn();
  const ms = Number(process.hrtime.bigint() - t0) / 1e6 / reps;
  return `${label.padEnd(52)} ${ms < 1 ? (ms * 1000).toFixed(1) + " µs" : ms.toFixed(2) + " ms"}`;
}

export function bench(): string {
  const s = validateScenario(exampleScenario());
  const house = { zones: s.zones, links: s.links };
  const zero = new Float64Array(s.zones.length);
  const { A } = continuous(house, EXAMPLE_TRUTH, zero);
  const data = dataOf(s, 0);
  const lines = [
    time("matrix exponential, 7×7 (Padé 13)", 2000, () => { expm(A); }),
    time("one-step discretisation with Van Loan noise", 1000, () => { new StepCache(house, EXAMPLE_TRUTH, 1 / 6, true).get(zero); }),
    time("Kalman log-likelihood, 432 steps × 2 sensors", 200, () => {
      kalman(house, EXAMPLE_TRUTH, data.dt, data.outdoor, data.sensors, data.cadrAt);
    }),
  ];
  const ex = new Exposure(episodeOf(s), new Array(16).fill(EXAMPLE_TRUTH));
  const day = Float64Array.from(zero, (_, i) => (i === 0 ? 300 : 0));
  lines.push(time("exposure of one plan over 16 posterior draws", 200, () => { ex.value(day, zero); }));
  const t0 = Date.now();
  const fr = runFit(s, { chains: 4, warmup: 1000, draws: 1000, seed: 1 }, 0);
  lines.push(`${"full fit: 4 chains × 2000 iterations + quasi-Newton".padEnd(52)} ${((Date.now() - t0) / 1000).toFixed(2)} s`);
  const t1 = Date.now();
  const pr = runPlan(s, fr.fit.samples, { searchDraws: 16, checkDraws: 40, deadlineMs: 120_000 });
  lines.push(`${"exact purifier plan (branch and bound)".padEnd(52)} ${((Date.now() - t1) / 1000).toFixed(2)} s  (${pr.result.nodes} nodes, ${pr.result.evaluations} evaluations)`);
  return lines.join("\n");
}
