// Input layer: safe file reading, a strict schema for the pile description, and the
// probe-log CSV parser. Everything is bounded; unknown keys are errors, not ignored.
import fs from 'node:fs';

export const LIMITS = Object.freeze({
  configBytes: 256 * 1024,
  logBytes: 8 * 1024 * 1024,
  logRows: 200000,
  maxHours: 24 * 180,
  maxCells: 4000,
  maxProbes: 16,
  maxTurns: 200,
  pathLength: 4096,
});

export class InputError extends Error {}

/** Reads a regular file (never a symlink, device or directory) under a size cap. */
export function readSafeFile(path, maxBytes) {
  if (typeof path !== 'string' || path.length === 0 || path.length > LIMITS.pathLength || path.includes('\0')) {
    throw new InputError('invalid file path');
  }
  let st;
  try { st = fs.lstatSync(path); } catch { throw new InputError(`cannot open ${JSON.stringify(path)}`); }
  if (st.isSymbolicLink()) throw new InputError(`${JSON.stringify(path)} is a symbolic link; give the real file`);
  if (!st.isFile()) throw new InputError(`${JSON.stringify(path)} is not a regular file`);
  if (st.size > maxBytes) throw new InputError(`${JSON.stringify(path)} is larger than ${maxBytes} bytes`);
  const buf = fs.readFileSync(path);
  if (buf.length > maxBytes) throw new InputError('file grew while reading');
  const text = new TextDecoder('utf-8', { fatal: true }).decode(buf);
  return text;
}

// [default, min, max]; a default of null means "required".
const SPEC = {
  pile: { baseWidth: [3.0, 0.5, 12], topWidth: [1.0, 0, 12], height: [1.6, 0.3, 5], cell: [0.1, 0.03, 0.5] },
  material: {
    bulkDensity: [550, 150, 1200], moisture: [0.55, 0.2, 0.8], volatileSolids: [0.75, 0.2, 0.98],
    airPorosity: [0.35, 0.05, 0.8], conductivity: [0.6, 0.05, 5],
  },
  site: {
    ambientMean: [22, -20, 50], ambientSwing: [6, 0, 25], ground: [18, -10, 40], surfaceH: [8, 0.5, 200],
    surfaceMassH: [0.01, 1e-5, 1], groundR: [0.5, 0, 10], startHour: [8, 0, 23],
  },
  start: { temperature: [20, -10, 60] },
  kinetics: {
    tMin: [5, -10, 40], tOpt: [58, 20, 80], tMax: [71.6, 40, 95], kO2: [0.02, 0.001, 0.2],
    vigorSd: [0.25, 0, 1.5], vigorTauHours: [48, 1, 1000], turnLoss: [0.35, 0, 0.9],
  },
  kill: { tRef: [55, 30, 90], dRefHours: [4, 0.001, 1000], z: [5, 1, 40], targetLog: [6, 0.1, 50] },
  rules: {
    hotTemp: [55, 30, 90], hotHours: [72, 1, 1000], needPeriods: [3, 1, 50],
    epaDays: [15, 1, 100], epaTurns: [5, 0, 100], massGoal: [0.99, 0.5, 1], confidence: [0.9, 0.5, 0.999],
  },
  truth: { kmax: [0.15, 0.005, 3], vent: [15, 0.5, 500], dOx: [3e-4, 1e-7, 1e-2], degradable: [0.45, 0.05, 0.95] },
  fit: { samples: [200, 20, 3000], obsSd: [1.0, 0.05, 10], nu: [4, 1, 100], seed: [7, 0, 2 ** 31 - 1], starts: [16, 2, 200] },
};

export const PARAM_NAMES = ['kmax', 'vent', 'dOx', 'degradable'];
export const LOG_PARAMS = new Set(['kmax', 'vent', 'dOx']);
const PRIOR_DEFAULT = { kmax: [0.04, 0.8], vent: [5, 150], dOx: [1e-5, 1e-3], degradable: [0.2, 0.7] };

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v) && Object.getPrototypeOf(v) === Object.prototype;
}

function checkKeys(obj, allowed, where) {
  for (const key of Object.keys(obj)) {
    if (!Object.prototype.hasOwnProperty.call(allowed, key)) throw new InputError(`unknown key "${key.slice(0, 40)}" in ${where}`);
  }
}

function num(v, lo, hi, where) {
  if (typeof v !== 'number' || !Number.isFinite(v)) throw new InputError(`${where} must be a number`);
  if (v < lo || v > hi) throw new InputError(`${where} = ${v} is outside [${lo}, ${hi}]`);
  return v;
}

function section(raw, name) {
  const spec = SPEC[name];
  const src = raw[name] === undefined ? {} : raw[name];
  if (!isPlainObject(src)) throw new InputError(`"${name}" must be an object`);
  checkKeys(src, spec, `"${name}"`);
  const out = {};
  for (const [key, [def, lo, hi]] of Object.entries(spec)) {
    out[key] = src[key] === undefined ? def : num(src[key], lo, hi, `${name}.${key}`);
  }
  return out;
}

const NAME_RE = /^[A-Za-z][A-Za-z0-9_-]{0,31}$/;

/** Validates a parsed JSON pile description and fills in defaults. */
export function buildModel(raw) {
  if (!isPlainObject(raw)) throw new InputError('the pile description must be a JSON object');
  const top = { ...SPEC, name: 1, probes: 1, prior: 1, turns: 1 };
  checkKeys(raw, top, 'the top level');
  const model = {};
  for (const name of Object.keys(SPEC)) model[name] = section(raw, name);
  model.name = raw.name === undefined ? 'windrow' : String(raw.name).slice(0, 60).replace(/[^\w .,()-]/g, '');
  const p = model.pile;
  if (p.topWidth > p.baseWidth) throw new InputError('pile.topWidth cannot exceed pile.baseWidth');
  if (Math.round(p.baseWidth / p.cell) * Math.round(p.height / p.cell) > LIMITS.maxCells) {
    throw new InputError(`grid too fine: more than ${LIMITS.maxCells} cells; use a larger pile.cell`);
  }
  const k = model.kinetics;
  if (!(k.tMin < k.tOpt && k.tOpt < k.tMax)) throw new InputError('kinetics needs tMin < tOpt < tMax');
  // probes
  const probes = raw.probes === undefined ? { core: { x: 0, y: 0.6 } } : raw.probes;
  if (!isPlainObject(probes)) throw new InputError('"probes" must be an object of {x, y} positions');
  const names = Object.keys(probes);
  if (names.length === 0 || names.length > LIMITS.maxProbes) throw new InputError(`need 1 to ${LIMITS.maxProbes} probes`);
  model.probes = [];
  for (const nm of names) {
    if (!NAME_RE.test(nm) || nm.toUpperCase() === 'TURN') throw new InputError(`bad probe name "${nm.slice(0, 40)}"`);
    const pr = probes[nm];
    if (!isPlainObject(pr)) throw new InputError(`probe ${nm} must be {x, y}`);
    checkKeys(pr, { x: 1, y: 1 }, `probe ${nm}`);
    model.probes.push({ name: nm, x: num(pr.x, -6, 6, `${nm}.x`), y: num(pr.y, 0, 5, `${nm}.y`) });
  }
  // prior ranges
  const prior = raw.prior === undefined ? {} : raw.prior;
  if (!isPlainObject(prior)) throw new InputError('"prior" must be an object');
  checkKeys(prior, PRIOR_DEFAULT, '"prior"');
  model.prior = {};
  for (const nm of PARAM_NAMES) {
    const r = prior[nm] === undefined ? PRIOR_DEFAULT[nm] : prior[nm];
    if (!Array.isArray(r) || r.length !== 2) throw new InputError(`prior.${nm} must be [low, high]`);
    const [, lo, hi] = SPEC.truth[nm];
    const a = num(r[0], lo, hi, `prior.${nm}[0]`), b = num(r[1], lo, hi, `prior.${nm}[1]`);
    if (!(a < b)) throw new InputError(`prior.${nm} needs low < high`);
    model.prior[nm] = [a, b];
  }
  // planned/known turns (hours since building)
  const turns = raw.turns === undefined ? [] : raw.turns;
  if (!Array.isArray(turns) || turns.length > LIMITS.maxTurns) throw new InputError(`"turns" must be a list of at most ${LIMITS.maxTurns} hours`);
  model.turns = turns.map((t, i) => num(t, 0, LIMITS.maxHours, `turns[${i}]`)).sort((x, y) => x - y);
  return model;
}

export function parseModelText(text) {
  let raw;
  try { raw = JSON.parse(text); } catch (e) { throw new InputError(`pile description is not valid JSON: ${e.message.slice(0, 120)}`); }
  return buildModel(raw);
}

export function loadModel(path) {
  return parseModelText(readSafeFile(path, LIMITS.configBytes));
}

/**
 * Parses a probe log: lines of `time_h,probe,temp_c`, or `time_h,TURN` for a turn.
 * Returns { readings: [{t, probe, temp}], turns: [t] } sorted by time.
 */
export function parseLog(text, model) {
  const probeIndex = new Map(model.probes.map((p, i) => [p.name, i]));
  const readings = [], turns = [];
  const lines = text.split(/\r?\n/);
  if (lines.length > LIMITS.logRows + 2) throw new InputError(`probe log has more than ${LIMITS.logRows} rows`);
  let header = true;
  for (let ln = 0; ln < lines.length; ln++) {
    const line = lines[ln].trim();
    if (line === '' || line.startsWith('#')) continue;
    const cells = line.split(',').map((s) => s.trim());
    if (header) {
      header = false;
      if (/^time/i.test(cells[0])) continue; // optional header row
    }
    const where = `log line ${ln + 1}`;
    if (cells.length < 2 || cells.length > 3) throw new InputError(`${where}: expected time_h,probe,temp_c`);
    const t = Number(cells[0]);
    if (cells[0] === '' || !Number.isFinite(t) || t < 0 || t > LIMITS.maxHours) throw new InputError(`${where}: bad time "${cells[0].slice(0, 20)}"`);
    if (cells[1].toUpperCase() === 'TURN') { turns.push(t); continue; }
    if (!probeIndex.has(cells[1])) throw new InputError(`${where}: unknown probe "${cells[1].slice(0, 32)}"`);
    if (cells.length !== 3) throw new InputError(`${where}: missing temperature`);
    const temp = Number(cells[2]);
    if (cells[2] === '' || !Number.isFinite(temp) || temp < -40 || temp > 110) throw new InputError(`${where}: bad temperature "${cells[2].slice(0, 20)}"`);
    readings.push({ t, probe: probeIndex.get(cells[1]), temp });
  }
  if (turns.length > LIMITS.maxTurns) throw new InputError('too many turns in the log');
  readings.sort((a, b) => a.t - b.t);
  turns.sort((a, b) => a - b);
  return { readings, turns };
}

export function loadLog(path, model) {
  return parseLog(readSafeFile(path, LIMITS.logBytes), model);
}
