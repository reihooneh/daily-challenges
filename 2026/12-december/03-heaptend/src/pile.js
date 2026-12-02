// The windrow model: a 2D cross-section of the pile on a square grid, carrying
// temperature, degradable organic matter and pore oxygen, plus "parcels" of material
// that get shuffled at every turn so we can follow what each bit of compost lived through.
import {
  ctmi, monod, logKillRate, heatCapacity,
  HEAT_PER_KG_VS, O2_MOL_PER_KG_VS, GAS_MOL_PER_M3, AIR_O2,
} from './kinetics.js';

const SEC_PER_H = 3600;

/** The cross-section geometry: which grid cells are compost, and the 1D lines through them. */
export class Grid {
  constructor(pile) {
    const { baseWidth: W, topWidth: Wt, height: H, cell: dx } = pile;
    this.dx = dx;
    this.nx = Math.max(1, Math.round(W / dx));
    this.ny = Math.max(1, Math.round(H / dx));
    const halfWidth = (y) => W / 2 - ((W - Wt) / 2) * (y / H);
    const compact = new Int32Array(this.nx * this.ny).fill(-1);
    const xs = [], ys = [];
    for (let j = 0; j < this.ny; j++) {
      const y = (j + 0.5) * dx;
      for (let i = 0; i < this.nx; i++) {
        const x = -W / 2 + (i + 0.5) * dx;
        if (Math.abs(x) <= halfWidth(y) + 1e-12 && y < H) {
          compact[j * this.nx + i] = xs.length;
          xs.push(x); ys.push(y);
        }
      }
    }
    this.n = xs.length;
    if (this.n < 4) throw new Error('pile is too small for the grid cell size (fewer than 4 cells)');
    this.compact = compact;
    this.x = Float64Array.from(xs);
    this.y = Float64Array.from(ys);
    // Rows (x-sweeps) and columns (y-sweeps) are contiguous runs of cells for a trapezoid.
    this.rows = [];
    for (let j = 0; j < this.ny; j++) {
      const line = [];
      for (let i = 0; i < this.nx; i++) { const k = compact[j * this.nx + i]; if (k >= 0) line.push(k); }
      if (line.length) this.rows.push(Int32Array.from(line));
    }
    this.cols = [];
    for (let i = 0; i < this.nx; i++) {
      const line = [];
      for (let j = 0; j < this.ny; j++) { const k = compact[j * this.nx + i]; if (k >= 0) line.push(k); }
      if (line.length) this.cols.push(Int32Array.from(line));
    }
    const maxLen = Math.max(this.nx, this.ny);
    this.cp = new Float64Array(maxLen);
    this.dp = new Float64Array(maxLen);
  }

  /** Index of the compost cell nearest to (x, y), or -1 if the point is outside the pile. */
  nearest(x, y) {
    const i = Math.floor((x + (this.nx * this.dx) / 2) / this.dx);
    const j = Math.floor(y / this.dx);
    if (i < 0 || j < 0 || i >= this.nx || j >= this.ny) return -1;
    const k = this.compact[j * this.nx + i];
    if (k >= 0) return k;
    let best = -1, bd = Infinity;
    for (let c = 0; c < this.n; c++) {
      const d = (this.x[c] - x) ** 2 + (this.y[c] - y) ** 2;
      if (d < bd) { bd = d; best = c; }
    }
    return bd <= (1.5 * this.dx) ** 2 ? best : -1;
  }
}

/**
 * Implicit (backward Euler) solve of one 1D line with the Thomas algorithm.
 * Interior faces conduct with coefficient a; the two end faces exchange with fixed
 * values vStart/vEnd through coefficients bStart/bEnd (Robin condition); sinkHalf is an
 * optional linear sink on the diagonal (used for oxygen consumption).
 */
export function solveLine(u, line, a, bStart, vStart, bEnd, vEnd, sink, cp, dp) {
  const n = line.length;
  if (n === 1) {
    const k = line[0];
    const diag = 1 + bStart + bEnd + (sink ? 0.5 * sink[k] : 0);
    u[k] = (u[k] + bStart * vStart + bEnd * vEnd) / diag;
    return;
  }
  for (let i = 0; i < n; i++) {
    const k = line[i];
    let diag = 1 + a * ((i > 0 ? 1 : 0) + (i < n - 1 ? 1 : 0));
    let rhs = u[k];
    if (i === 0) { diag += bStart; rhs += bStart * vStart; }
    if (i === n - 1) { diag += bEnd; rhs += bEnd * vEnd; }
    if (sink) diag += 0.5 * sink[k];
    const lower = i > 0 ? -a : 0;
    const denom = diag - lower * (i > 0 ? cp[i - 1] : 0);
    cp[i] = (i < n - 1 ? -a : 0) / denom;
    dp[i] = (rhs - lower * (i > 0 ? dp[i - 1] : 0)) / denom;
  }
  u[line[n - 1]] = dp[n - 1];
  for (let i = n - 2; i >= 0; i--) u[line[i]] = dp[i] - cp[i] * u[line[i + 1]];
}

/** Daily-cycle air temperature (peak at 15:00 local). */
export function ambientAt(site, tHours) {
  const clock = (site.startHour + tHours) % 24;
  return site.ambientMean + site.ambientSwing * Math.sin((2 * Math.PI * (clock - 9)) / 24);
}

/**
 * One simulated windrow. `params` are the uncertain quantities the filter learns:
 *   kmax (1/day), vent (W/m^3/K, convective and evaporative cooling), dOx (m^2/s),
 *   degradable (fraction of volatile solids).
 */
export class Pile {
  constructor(model, params, grid = new Grid(model.pile)) {
    this.model = model;
    this.grid = grid;
    this.params = { ...params };
    const m = model.material;
    const n = grid.n;
    this.cv = heatCapacity(m.bulkDensity, m.moisture);
    const s0 = m.bulkDensity * (1 - m.moisture) * m.volatileSolids * params.degradable;
    this.T = new Float64Array(n).fill(model.start.temperature);
    this.S = new Float64Array(n).fill(s0);
    this.c = new Float64Array(n).fill(AIR_O2);
    this.sink = new Float64Array(n);
    this.logVigor = 0;
    this.t = 0; // hours since the pile was built
    this.turns = [];
    // parcels: parcelOf[cell] = parcel id; per-parcel histories
    this.parcelOf = new Int32Array(n);
    for (let k = 0; k < n; k++) this.parcelOf[k] = k;
    this.lr = new Float64Array(n);        // accumulated log10 kill
    this.hotRun = new Float64Array(n);    // current consecutive hours >= hot threshold
    this.qualNow = new Uint8Array(n);     // reached the hot-hours run in this period
    this.periods = new Uint8Array(n);     // periods that ended in a turn and qualified
    this.everQual = new Uint8Array(n);
  }

  clone() {
    const p = Object.create(Pile.prototype);
    p.model = this.model; p.grid = this.grid; p.params = { ...this.params }; p.cv = this.cv;
    p.T = this.T.slice(); p.S = this.S.slice(); p.c = this.c.slice(); p.sink = new Float64Array(this.grid.n);
    p.logVigor = this.logVigor; p.t = this.t; p.turns = this.turns.slice();
    p.parcelOf = this.parcelOf.slice(); p.lr = this.lr.slice(); p.hotRun = this.hotRun.slice();
    p.qualNow = this.qualNow.slice(); p.periods = this.periods.slice(); p.everQual = this.everQual.slice();
    return p;
  }

  /** Advance by dtH hours. `rng` (optional) drives the random wander of microbial vigour. */
  step(dtH, rng = null) {
    const { model, grid, params } = this;
    const { kinetics: kin, site, rules } = model;
    const dt = dtH * SEC_PER_H;
    const n = grid.n;
    if (rng && kin.vigorSd > 0) {
      const phi = Math.exp(-dtH / kin.vigorTauHours);
      this.logVigor = this.logVigor * phi + kin.vigorSd * Math.sqrt(1 - phi * phi) * rng.normal();
    }
    const kPerSec = (params.kmax / 86400) * Math.exp(this.logVigor);
    const airFrac = model.material.airPorosity;
    const { T, S, c, sink } = this;
    // 1. Reaction: first-order decay of degradable solids, exact for frozen T and O2.
    for (let k = 0; k < n; k++) {
      const g = ctmi(T[k], kin.tMin, kin.tOpt, kin.tMax);
      const f = monod(c[k], kin.kO2);
      const kr = kPerSec * g * f;
      const s1 = S[k] * Math.exp(-kr * dt);
      T[k] += (HEAT_PER_KG_VS * (S[k] - s1)) / this.cv;
      sink[k] = (dt * O2_MOL_PER_KG_VS * kPerSec * g * S[k]) / ((kin.kO2 + Math.max(c[k], 0)) * airFrac * GAS_MOL_PER_M3);
      S[k] = s1;
    }
    // 2. Heat: ventilation cooling (lumped, implicit), then conduction by locally
    //    one-dimensional implicit sweeps (x then y, alternating order).
    const dx = grid.dx;
    const tAir = ambientAt(site, this.t + dtH / 2);
    const beta = (dt * params.vent) / this.cv;
    for (let q = 0; q < n; q++) T[q] = (T[q] + beta * tAir) / (1 + beta);
    const k = model.material.conductivity;
    const a = (dt * k) / (this.cv * dx * dx);
    const uAir = 1 / (1 / site.surfaceH + dx / (2 * k));
    const uGround = 1 / (dx / (2 * k) + site.groundR);
    const bAir = (dt * uAir) / (this.cv * dx);
    const bGround = (dt * uGround) / (this.cv * dx);
    const flip = Math.round(this.t / dtH) % 2 === 1;
    const sweepX = (u, aa, bA, vA) => { for (const L of grid.rows) solveLine(u, L, aa, bA, vA, bA, vA, null, grid.cp, grid.dp); };
    const sweepY = (u, aa, bG, vG, bA, vA, snk) => { for (const L of grid.cols) solveLine(u, L, aa, bG, vG, bA, vA, snk, grid.cp, grid.dp); };
    if (flip) { sweepY(T, a, bGround, site.ground, bAir, tAir, null); sweepX(T, a, bAir, tAir); }
    else { sweepX(T, a, bAir, tAir); sweepY(T, a, bGround, site.ground, bAir, tAir, null); }
    // 3. Oxygen: same sweeps, fresh air at the surface, sealed at the ground, consumption
    //    treated implicitly (half in each sweep) because it is far faster than an hour.
    const D = params.dOx;
    const ao = (dt * D) / (dx * dx);
    const bo = (dt / dx) / (1 / site.surfaceMassH + dx / (2 * D));
    for (const L of grid.rows) solveLine(c, L, ao, bo, AIR_O2, bo, AIR_O2, sink, grid.cp, grid.dp);
    for (const L of grid.cols) solveLine(c, L, ao, 0, 0, bo, AIR_O2, sink, grid.cp, grid.dp);
    // 4. Pathogen kill and hot-run bookkeeping for every parcel.
    const kill = model.kill;
    for (let q = 0; q < n; q++) {
      const p = this.parcelOf[q];
      this.lr[p] += dtH * logKillRate(T[q], kill);
      if (T[q] >= rules.hotTemp) {
        this.hotRun[p] += dtH;
        if (this.hotRun[p] >= rules.hotHours - 1e-9) { this.qualNow[p] = 1; this.everQual[p] = 1; }
      } else this.hotRun[p] = 0;
    }
    this.t += dtH;
  }

  /** Turn the windrow: mix everything, lose some heat to the air, refill pores with air. */
  turn(rng) {
    const n = this.grid.n;
    let tm = 0, sm = 0;
    for (let k = 0; k < n; k++) { tm += this.T[k]; sm += this.S[k]; }
    tm /= n; sm /= n;
    const air = ambientAt(this.model.site, this.t);
    const tAfter = tm - this.model.kinetics.turnLoss * (tm - air);
    this.T.fill(tAfter); this.S.fill(sm); this.c.fill(AIR_O2);
    for (let p = 0; p < n; p++) {
      if (this.qualNow[p]) this.periods[p] = Math.min(255, this.periods[p] + 1);
      this.qualNow[p] = 0; this.hotRun[p] = 0;
    }
    rng.shuffle(this.parcelOf);
    this.turns.push(this.t);
  }

  /** Mass-weighted mean temperature (all cells have equal mass). */
  meanTemp() { let s = 0; for (const v of this.T) s += v; return s / this.T.length; }

  /** Fraction of degradable matter left. */
  remaining() {
    const m = this.model.material;
    const s0 = m.bulkDensity * (1 - m.moisture) * m.volatileSolids * this.params.degradable;
    let s = 0; for (const v of this.S) s += v;
    return s0 > 0 ? s / (s0 * this.S.length) : 0;
  }
}
