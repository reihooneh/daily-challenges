// Reading and checking a home description. Everything from outside is treated as
// hostile: bounded file size, regular files only, no prototype keys, every number
// range-checked, every reference to a room resolved before any maths runs.

import * as fs from "node:fs";
import { correctReading, type RawReading } from "./sensor.js";

export class InputError extends Error {
  override readonly name = "InputError";
}

export const LIMITS = {
  fileBytes: 8 * 1024 * 1024,
  zones: 12,
  steps: 20_000,
  sensors: 12,
  models: 10,
  unitsTotal: 8,
  speeds: 5,
  occupancy: 100,
  purifierRuns: 200,
  nameLength: 80,
} as const;

export interface Zone {
  readonly id: string;
  readonly name: string;
  readonly volume: number; // m³
  readonly plan: readonly [number, number, number, number]; // x, y, w, h in metres, for drawing
}

export interface Link {
  readonly a: number;
  readonly b: number;
  readonly flow: number; // m³/h exchanged each way
}

export interface Occupancy {
  readonly zone: number;
  readonly fromH: number;
  readonly toH: number;
  readonly people: number;
}

export interface PurifierRun {
  readonly zone: number;
  readonly cadr: number; // m³/h
  readonly fromStep: number;
  readonly toStep: number; // exclusive
}

export interface Sensor {
  readonly zone: number;
  readonly pm25: Float64Array; // NaN = missing
}

export interface Speed {
  readonly cadr: number;
  readonly dba: number;
  readonly watts: number;
}

export interface Model {
  readonly name: string;
  readonly price: number;
  readonly count: number;
  readonly speeds: readonly Speed[];
}

export interface Limits {
  readonly budget: number;
  readonly nightDba: number;
  readonly dayDba: number;
  readonly watts: number;
}

export interface Scenario {
  readonly name: string;
  readonly stepMin: number;
  readonly zones: readonly Zone[];
  readonly links: readonly Link[];
  readonly occupancy: readonly Occupancy[];
  readonly nightFrom: number;
  readonly nightTo: number;
  readonly logStartHour: number;
  readonly outdoor: Float64Array;
  readonly sensors: readonly Sensor[];
  readonly purifierRuns: readonly PurifierRun[];
  readonly designStartHour: number;
  readonly designOutdoor: Float64Array;
  readonly catalogue: readonly Model[];
  readonly limits: Limits;
  readonly target: number;
  readonly confidence: number;
  readonly qaDropped: number;
}

const FORBIDDEN_KEYS = new Set(["__proto__", "constructor", "prototype"]);

/** Read a regular file without following symlinks, capped in size. */
export function readInputFile(path: string, maxBytes: number = LIMITS.fileBytes): string {
  if (typeof path !== "string" || path.length === 0 || path.length > 4096 || path.includes("\0")) {
    throw new InputError("bad file path");
  }
  let fd: number;
  try {
    fd = fs.openSync(path, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW ?? 0));
  } catch (e) {
    throw new InputError(`cannot open ${JSON.stringify(path)}: ${(e as NodeJS.ErrnoException).code ?? "error"}`);
  }
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile()) throw new InputError("input must be a regular file");
    if (st.size > maxBytes) throw new InputError(`input is ${st.size} bytes; the limit is ${maxBytes}`);
    const buf = Buffer.alloc(st.size);
    let off = 0;
    while (off < st.size) {
      const n = fs.readSync(fd, buf, off, st.size - off, off);
      if (n <= 0) break;
      off += n;
    }
    return buf.subarray(0, off).toString("utf8");
  } finally {
    fs.closeSync(fd);
  }
}

/** Write a report as a regular file, refusing to follow a symlink planted at the path. */
export function writeOutputFile(path: string, text: string): void {
  if (typeof path !== "string" || path.length === 0 || path.length > 4096 || path.includes("\0")) {
    throw new InputError("bad output path");
  }
  if (Buffer.byteLength(text) > 32 * 1024 * 1024) throw new InputError("report too large");
  const flags = fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_TRUNC | (fs.constants.O_NOFOLLOW ?? 0);
  let fd: number;
  try {
    fd = fs.openSync(path, flags, 0o644);
  } catch (e) {
    throw new InputError(`cannot write ${JSON.stringify(path)}: ${(e as NodeJS.ErrnoException).code ?? "error"}`);
  }
  try {
    if (!fs.fstatSync(fd).isFile()) throw new InputError("output must be a regular file");
    fs.writeSync(fd, text);
  } finally {
    fs.closeSync(fd);
  }
}

export function parseJson(text: string): unknown {
  if (text.length > LIMITS.fileBytes) throw new InputError("input too large");
  try {
    return JSON.parse(text, (key, value: unknown) => {
      if (FORBIDDEN_KEYS.has(key)) throw new InputError(`forbidden key ${JSON.stringify(key)}`);
      return value;
    });
  } catch (e) {
    if (e instanceof InputError) throw e;
    throw new InputError(`not valid JSON: ${(e as Error).message.slice(0, 120)}`);
  }
}

// ---- small typed accessors -------------------------------------------------

type Obj = Record<string, unknown>;

function isObj(v: unknown): v is Obj {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function obj(v: unknown, where: string): Obj {
  if (!isObj(v)) throw new InputError(`${where} must be an object`);
  return v;
}

function arr(v: unknown, where: string, max: number, min = 0): unknown[] {
  if (!Array.isArray(v)) throw new InputError(`${where} must be a list`);
  if (v.length > max) throw new InputError(`${where} has ${v.length} entries; the limit is ${max}`);
  if (v.length < min) throw new InputError(`${where} needs at least ${min} entr${min === 1 ? "y" : "ies"}`);
  return v;
}

function num(v: unknown, where: string, lo: number, hi: number): number {
  if (typeof v !== "number" || !Number.isFinite(v)) throw new InputError(`${where} must be a number`);
  if (v < lo || v > hi) throw new InputError(`${where} = ${v} is outside ${lo}..${hi}`);
  return v;
}

function int(v: unknown, where: string, lo: number, hi: number): number {
  const n = num(v, where, lo, hi);
  if (!Number.isInteger(n)) throw new InputError(`${where} must be a whole number`);
  return n;
}

function str(v: unknown, where: string, max: number = LIMITS.nameLength): string {
  if (typeof v !== "string") throw new InputError(`${where} must be text`);
  if (v.length === 0 || v.length > max) throw new InputError(`${where} must be 1..${max} characters`);
  // eslint-disable-next-line no-control-regex
  if (/[\u0000-\u001f\u007f]/.test(v)) throw new InputError(`${where} contains control characters`);
  return v;
}

function opt<T>(o: Obj, key: string, fallback: T, read: (v: unknown) => T): T {
  return o[key] === undefined ? fallback : read(o[key]);
}

function series(v: unknown, where: string): Float64Array {
  const a = arr(v, where, LIMITS.steps, 2);
  const out = new Float64Array(a.length);
  a.forEach((x, i) => {
    out[i] = x === null ? NaN : num(x, `${where}[${i}]`, 0, 5000);
  });
  return out;
}

function rawSeries(v: unknown, where: string): { values: Float64Array; dropped: number } {
  const a = arr(v, where, LIMITS.steps, 2);
  const out = new Float64Array(a.length);
  let dropped = 0;
  a.forEach((x, i) => {
    if (x === null) { out[i] = NaN; return; }
    const o = obj(x, `${where}[${i}]`);
    const r: RawReading = {
      a: num(o["a"], `${where}[${i}].a`, 0, 5000),
      b: o["b"] === undefined || o["b"] === null ? NaN : num(o["b"], `${where}[${i}].b`, 0, 5000),
      rh: num(o["rh"], `${where}[${i}].rh`, 0, 100),
    };
    const c = correctReading(r);
    if (c.verdict !== "ok") dropped++;
    out[i] = c.pm25;
  });
  return { values: out, dropped };
}

/** Validate a parsed scenario and resolve every room reference to an index. */
export function validateScenario(raw: unknown): Scenario {
  const root = obj(raw, "scenario");
  const name = opt(root, "name", "My home", (v) => str(v, "name"));
  const stepMin = int(root["step_min"], "step_min", 1, 120);

  const zonesRaw = arr(root["zones"], "zones", LIMITS.zones, 1);
  const index = new Map<string, number>();
  const zones: Zone[] = zonesRaw.map((z, i) => {
    const o = obj(z, `zones[${i}]`);
    const id = str(o["id"], `zones[${i}].id`, 32);
    if (!/^[A-Za-z0-9_-]+$/.test(id)) throw new InputError(`zones[${i}].id may only use letters, digits, _ and -`);
    if (index.has(id)) throw new InputError(`room id ${JSON.stringify(id)} appears twice`);
    index.set(id, i);
    const planRaw = o["plan"] === undefined ? [i * 4, 0, 4, 4] : arr(o["plan"], `zones[${i}].plan`, 4, 4);
    const plan = planRaw.map((p, k) => num(p, `zones[${i}].plan[${k}]`, -1000, 1000)) as [number, number, number, number];
    if (plan[2] <= 0 || plan[3] <= 0) throw new InputError(`zones[${i}].plan width and height must be positive`);
    return {
      id,
      name: opt(o, "name", id, (v) => str(v, `zones[${i}].name`)),
      volume: num(o["volume_m3"], `zones[${i}].volume_m3`, 1, 5000),
      plan,
    };
  });
  const zoneRef = (v: unknown, where: string): number => {
    const id = str(v, where, 32);
    const k = index.get(id);
    if (k === undefined) throw new InputError(`${where} names unknown room ${JSON.stringify(id)}`);
    return k;
  };

  const links: Link[] = opt(root, "links", [] as unknown[], (v) => arr(v, "links", 66)).map((l, i) => {
    const o = obj(l, `links[${i}]`);
    const a = zoneRef(o["a"], `links[${i}].a`);
    const b = zoneRef(o["b"], `links[${i}].b`);
    if (a === b) throw new InputError(`links[${i}] joins a room to itself`);
    return { a, b, flow: num(o["flow_m3h"], `links[${i}].flow_m3h`, 0, 20000) };
  });
  const seen = new Set<string>();
  for (const l of links) {
    const key = l.a < l.b ? `${l.a}-${l.b}` : `${l.b}-${l.a}`;
    if (seen.has(key)) throw new InputError("two links join the same pair of rooms");
    seen.add(key);
  }

  const occupancy: Occupancy[] = arr(root["occupancy"], "occupancy", LIMITS.occupancy, 1).map((x, i) => {
    const o = obj(x, `occupancy[${i}]`);
    return {
      zone: zoneRef(o["zone"], `occupancy[${i}].zone`),
      fromH: num(o["from_h"], `occupancy[${i}].from_h`, 0, 24),
      toH: num(o["to_h"], `occupancy[${i}].to_h`, 0, 24),
      people: num(o["people"], `occupancy[${i}].people`, 0, 50),
    };
  });
  if (!occupancy.some((o) => o.people > 0 && o.fromH !== o.toH)) throw new InputError("occupancy has nobody at home");

  const night = opt(root, "night", {} as Obj, (v) => obj(v, "night"));
  const nightFrom = opt(night, "from_h", 22, (v) => num(v, "night.from_h", 0, 24));
  const nightTo = opt(night, "to_h", 7, (v) => num(v, "night.to_h", 0, 24));

  const log = obj(root["log"], "log");
  const logStartHour = opt(log, "start_hour", 0, (v) => num(v, "log.start_hour", 0, 24));
  let qaDropped = 0;
  let outdoor: Float64Array;
  if (log["outdoor_raw"] !== undefined) {
    const r = rawSeries(log["outdoor_raw"], "log.outdoor_raw");
    outdoor = r.values;
    qaDropped += r.dropped;
  } else {
    outdoor = series(log["outdoor"], "log.outdoor");
  }
  const T = outdoor.length;
  const sensorIds = new Set<number>();
  const sensors: Sensor[] = arr(log["sensors"], "log.sensors", LIMITS.sensors, 1).map((s, i) => {
    const o = obj(s, `log.sensors[${i}]`);
    const zone = zoneRef(o["zone"], `log.sensors[${i}].zone`);
    if (sensorIds.has(zone)) throw new InputError(`two sensors in room ${zones[zone]!.id}`);
    sensorIds.add(zone);
    let pm25: Float64Array;
    if (o["raw"] !== undefined) {
      const r = rawSeries(o["raw"], `log.sensors[${i}].raw`);
      pm25 = r.values;
      qaDropped += r.dropped;
    } else {
      pm25 = series(o["pm25"], `log.sensors[${i}].pm25`);
    }
    if (pm25.length !== T) throw new InputError(`log.sensors[${i}] has ${pm25.length} readings but outdoor has ${T}`);
    return { zone, pm25 };
  });
  // Outdoor gaps are filled by carrying the last good reading forward: the model needs an input at every step.
  let last = NaN;
  for (let t = 0; t < T; t++) {
    if (Number.isFinite(outdoor[t]!)) last = outdoor[t]!;
    else outdoor[t] = last;
  }
  const firstGood = outdoor.findIndex((x) => Number.isFinite(x));
  if (firstGood < 0) throw new InputError("log.outdoor has no usable readings");
  for (let t = 0; t < firstGood; t++) outdoor[t] = outdoor[firstGood]!;
  const usable = sensors.reduce((n, s) => n + s.pm25.reduce((m, x) => m + (Number.isFinite(x) ? 1 : 0), 0), 0);
  if (usable < 10) throw new InputError("indoor sensors have fewer than 10 usable readings");

  const purifierRuns: PurifierRun[] = opt(log, "purifiers", [] as unknown[], (v) => arr(v, "log.purifiers", LIMITS.purifierRuns)).map((p, i) => {
    const o = obj(p, `log.purifiers[${i}]`);
    const fromStep = opt(o, "from_step", 0, (v) => int(v, `log.purifiers[${i}].from_step`, 0, T));
    const toStep = opt(o, "to_step", T, (v) => int(v, `log.purifiers[${i}].to_step`, 0, T));
    if (toStep < fromStep) throw new InputError(`log.purifiers[${i}] ends before it starts`);
    return { zone: zoneRef(o["zone"], `log.purifiers[${i}].zone`), cadr: num(o["cadr_m3h"], `log.purifiers[${i}].cadr_m3h`, 0, 5000), fromStep, toStep };
  });

  const design = opt(root, "design", {} as Obj, (v) => obj(v, "design"));
  const designOutdoor = design["outdoor"] === undefined ? new Float64Array(outdoor) : series(design["outdoor"], "design.outdoor");
  for (let t = 0; t < designOutdoor.length; t++) {
    if (!Number.isFinite(designOutdoor[t]!)) throw new InputError("design.outdoor may not have gaps");
  }
  const designStartHour = opt(design, "start_hour", logStartHour, (v) => num(v, "design.start_hour", 0, 24));

  let unitsTotal = 0;
  const catalogue: Model[] = opt(root, "catalogue", [] as unknown[], (v) => arr(v, "catalogue", LIMITS.models)).map((m, i) => {
    const o = obj(m, `catalogue[${i}]`);
    const count = int(o["count"] ?? 1, `catalogue[${i}].count`, 0, LIMITS.unitsTotal);
    unitsTotal += count;
    const speeds = arr(o["speeds"], `catalogue[${i}].speeds`, LIMITS.speeds, 1).map((s, k) => {
      const so = obj(s, `catalogue[${i}].speeds[${k}]`);
      return {
        cadr: num(so["cadr_m3h"], `catalogue[${i}].speeds[${k}].cadr_m3h`, 1, 5000),
        dba: num(so["dba"], `catalogue[${i}].speeds[${k}].dba`, 0, 120),
        watts: num(so["watts"], `catalogue[${i}].speeds[${k}].watts`, 0, 3000),
      };
    });
    return { name: str(o["name"], `catalogue[${i}].name`), price: num(o["price"], `catalogue[${i}].price`, 0, 1e6), count, speeds };
  });
  if (unitsTotal > LIMITS.unitsTotal) throw new InputError(`catalogue offers ${unitsTotal} units; the limit is ${LIMITS.unitsTotal}`);

  const lim = opt(root, "limits", {} as Obj, (v) => obj(v, "limits"));
  const limits: Limits = {
    budget: opt(lim, "budget", Infinity, (v) => num(v, "limits.budget", 0, 1e7)),
    nightDba: opt(lim, "night_dba", 40, (v) => num(v, "limits.night_dba", 0, 120)),
    dayDba: opt(lim, "day_dba", 55, (v) => num(v, "limits.day_dba", 0, 120)),
    watts: opt(lim, "watts", Infinity, (v) => num(v, "limits.watts", 0, 1e5)),
  };

  return {
    name, stepMin, zones, links, occupancy, nightFrom, nightTo,
    logStartHour, outdoor, sensors, purifierRuns,
    designStartHour, designOutdoor, catalogue, limits,
    target: opt(root, "target_pm25", 15, (v) => num(v, "target_pm25", 0.5, 500)),
    confidence: opt(root, "confidence", 0.9, (v) => num(v, "confidence", 0.5, 0.99)),
    qaDropped,
  };
}

export function loadScenario(path: string): Scenario {
  return validateScenario(parseJson(readInputFile(path)));
}

/** True when hour-of-day h lies in the daily window [from, to), which may wrap past midnight. */
export function inWindow(h: number, from: number, to: number): boolean {
  const x = ((h % 24) + 24) % 24;
  if (from === to) return false;
  return from < to ? x >= from && x < to : x >= from || x < to;
}

/** People in each room at hour-of-day h. */
export function peopleAt(s: Pick<Scenario, "zones" | "occupancy">, h: number): Float64Array {
  const out = new Float64Array(s.zones.length);
  for (const o of s.occupancy) if (inWindow(h, o.fromH, o.toH)) out[o.zone]! += o.people;
  return out;
}
