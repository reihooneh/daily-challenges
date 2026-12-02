// Makes a realistic probe log from known "true" parameters, so the fit can be tested
// against an answer it did not see (and so you can try the tool without a real pile).
import { Rng } from './rng.js';
import { Pile } from './pile.js';
import { advancePile } from './fit.js';

/**
 * @returns {{ csv: string, pile: Pile, readings: Array, turns: number[] }}
 */
export function synthesise(model, { days = 28, every = 2, seed = 11, outlierRate = 0.01 } = {}) {
  const rng = new Rng(seed);
  const pile = new Pile(model, model.truth);
  const cells = model.probes.map((pr) => {
    const k = pile.grid.nearest(pr.x, pr.y);
    if (k < 0) throw new Error(`probe ${pr.name} is outside the pile`);
    return k;
  });
  const turns = model.turns.length ? model.turns.filter((t) => t < days * 24) : [24 * 7, 24 * 14, 24 * 21].filter((t) => t < days * 24);
  const readings = [];
  const lines = ['time_h,probe,temp_c'];
  const hours = Math.round(days * 24);
  const sd = model.fit.obsSd;
  for (let h = 0; h < hours; h++) {
    if (turns.includes(h)) lines.push(`${h},TURN`);
    advancePile(pile, turns, 1, rng);
    if ((h + 1) % every === 0) {
      model.probes.forEach((pr, j) => {
        let temp = pile.T[cells[j]] + sd * rng.normal();
        if (rng.next() < outlierRate) temp += (rng.next() < 0.5 ? -1 : 1) * (8 + 10 * rng.next()); // probe glitch
        temp = Math.round(temp * 10) / 10;
        readings.push({ t: h + 1, probe: j, temp });
        lines.push(`${h + 1},${pr.name},${temp.toFixed(1)}`);
      });
    }
  }
  return { csv: lines.join('\n') + '\n', pile, readings, turns };
}
