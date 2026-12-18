// Input handling: safe file reads, a strict CSV reader for the alert log and
// a schema check for the town scenario. Every limit is explicit, every error
// is an InputError with a message that says which row or field is wrong.

import fs from 'node:fs';
import path from 'node:path';

export class InputError extends Error {
  constructor(msg) { super(msg); this.name = 'InputError'; }
}

export const LIMITS = Object.freeze({
  maxFileBytes: 20 * 1024 * 1024,
  maxNodes: 5000,
  maxEdges: 20000,
  maxZones: 50,
  maxAeds: 1000,
  maxVolunteersPerZone: 100000,
  maxCoord: 1e6,
  maxEdgeM: 1e5,
  maxRows: 200000,
  maxFieldChars: 64,
  maxAlertSeconds: 7200,
  maxStraightM: 20000,
  maxRouteM: 50000,
});

const FORBIDDEN_KEYS = new Set(['__proto__', 'constructor', 'prototype']);
const ZONE_NAME = /^[A-Za-z0-9][A-Za-z0-9 _.-]{0,39}$/;

// Read a regular file (no devices, FIFOs or directories) with a size cap.
// Symlinks are followed only if they resolve to a regular file.
export function readInputFile(p, maxBytes = LIMITS.maxFileBytes) {
  if (typeof p !== 'string' || p.length === 0 || p.length > 4096 || p.includes('\0')) {
    throw new InputError('bad file path');
  }
  const resolved = path.resolve(p);
  let st;
  try { st = fs.statSync(resolved); } catch { throw new InputError(`cannot read ${p}`); }
  if (!st.isFile()) throw new InputError(`${p} is not a regular file`);
  if (st.size > maxBytes) throw new InputError(`${p} is larger than ${maxBytes} bytes`);
  const fd = fs.openSync(resolved, 'r');
  try {
    const buf = Buffer.alloc(Math.min(st.size, maxBytes) + 1);
    const n = fs.readSync(fd, buf, 0, buf.length, 0);
    if (n > maxBytes) throw new InputError(`${p} grew past ${maxBytes} bytes while reading`);
    return buf.subarray(0, n).toString('utf8');
  } finally { fs.closeSync(fd); }
}

// Output paths: must not be a directory, device or symlink; parent must exist.
export function checkOutputPath(p) {
  if (typeof p !== 'string' || p.length === 0 || p.length > 4096 || p.includes('\0')) {
    throw new InputError('bad output path');
  }
  const resolved = path.resolve(p);
  const dir = path.dirname(resolved);
  let dst;
  try { dst = fs.statSync(dir); } catch { throw new InputError(`output folder ${dir} does not exist`); }
  if (!dst.isDirectory()) throw new InputError(`${dir} is not a folder`);
  try {
    const st = fs.lstatSync(resolved);
    if (!st.isFile()) throw new InputError(`${p} exists and is not a regular file`);
  } catch (e) { if (e instanceof InputError) throw e; }
  return resolved;
}

export function safeJsonParse(text) {
  let obj;
  try {
    obj = JSON.parse(text, (k, v) => {
      if (FORBIDDEN_KEYS.has(k)) throw new InputError(`forbidden key "${k}"`);
      return v;
    });
  } catch (e) {
    if (e instanceof InputError) throw e;
    throw new InputError('scenario is not valid JSON');
  }
  return obj;
}

function num(v, name, lo, hi, { integer = false } = {}) {
  if (typeof v !== 'number' || !Number.isFinite(v)) throw new InputError(`${name} must be a finite number`);
  if (v < lo || v > hi) throw new InputError(`${name} must be between ${lo} and ${hi}`);
  if (integer && !Number.isInteger(v)) throw new InputError(`${name} must be a whole number`);
  return v;
}

const DEFAULT_SETTINGS = Object.freeze({
  collapseToCallS: 120,
  bystanderCprProb: 0.4,
  dispatcherCprS: 60,
  aedRetrievalS: 60,
  ambulanceDefibS: 60,
  budget: 2.0,
});

// Validate a town scenario and return a frozen internal form.
export function parseScenario(obj) {
  if (obj === null || typeof obj !== 'object' || Array.isArray(obj)) throw new InputError('scenario must be a JSON object');
  const name = typeof obj.name === 'string' ? obj.name.slice(0, 80) : 'Unnamed town';

  if (!obj.zones || typeof obj.zones !== 'object' || Array.isArray(obj.zones)) throw new InputError('zones must be an object');
  const zoneNames = Object.keys(obj.zones);
  if (zoneNames.length === 0 || zoneNames.length > LIMITS.maxZones) throw new InputError(`need 1 to ${LIMITS.maxZones} zones`);
  const zones = zoneNames.map((zn) => {
    if (!ZONE_NAME.test(zn)) throw new InputError(`zone name "${zn.slice(0, 40)}" must be letters, digits, space, _ . - (max 40)`);
    const z = obj.zones[zn];
    if (!z || typeof z !== 'object') throw new InputError(`zone ${zn} must be an object`);
    return {
      name: zn,
      volunteers: num(z.volunteers, `zones.${zn}.volunteers`, 0, LIMITS.maxVolunteersPerZone),
      arrestsPerMonth: num(z.arrestsPerMonth, `zones.${zn}.arrestsPerMonth`, 0, 10000),
    };
  });
  const zoneIndex = new Map(zones.map((z, i) => [z.name, i]));

  if (!Array.isArray(obj.nodes) || obj.nodes.length < 2 || obj.nodes.length > LIMITS.maxNodes) {
    throw new InputError(`nodes must be an array of 2 to ${LIMITS.maxNodes} [x, y, zone] entries`);
  }
  const n = obj.nodes.length;
  const xs = new Float64Array(n), ys = new Float64Array(n), zoneOf = new Int32Array(n);
  obj.nodes.forEach((nd, i) => {
    if (!Array.isArray(nd) || nd.length !== 3) throw new InputError(`nodes[${i}] must be [x, y, zone]`);
    xs[i] = num(nd[0], `nodes[${i}].x`, -LIMITS.maxCoord, LIMITS.maxCoord);
    ys[i] = num(nd[1], `nodes[${i}].y`, -LIMITS.maxCoord, LIMITS.maxCoord);
    if (typeof nd[2] !== 'string' || !zoneIndex.has(nd[2])) throw new InputError(`nodes[${i}] has unknown zone`);
    zoneOf[i] = zoneIndex.get(nd[2]);
  });
  const perZone = new Int32Array(zones.length);
  for (let i = 0; i < n; i++) perZone[zoneOf[i]]++;
  zones.forEach((z, k) => { if (perZone[k] === 0) throw new InputError(`zone ${z.name} has no nodes`); });

  if (!Array.isArray(obj.edges) || obj.edges.length === 0 || obj.edges.length > LIMITS.maxEdges) {
    throw new InputError(`edges must be an array of 1 to ${LIMITS.maxEdges} [a, b] or [a, b, metres] entries`);
  }
  const edges = obj.edges.map((e, i) => {
    if (!Array.isArray(e) || (e.length !== 2 && e.length !== 3)) throw new InputError(`edges[${i}] must be [a, b] or [a, b, metres]`);
    const a = num(e[0], `edges[${i}][0]`, 0, n - 1, { integer: true });
    const b = num(e[1], `edges[${i}][1]`, 0, n - 1, { integer: true });
    if (a === b) throw new InputError(`edges[${i}] joins a node to itself`);
    const straight = Math.hypot(xs[a] - xs[b], ys[a] - ys[b]);
    const len = e.length === 3 ? num(e[2], `edges[${i}][2]`, 1e-3, LIMITS.maxEdgeM) : Math.max(straight, 1e-3);
    if (len + 1e-6 < straight) throw new InputError(`edges[${i}] is shorter than the straight line between its ends`);
    return [a, b, len];
  });

  const aedsIn = obj.aeds ?? [];
  if (!Array.isArray(aedsIn) || aedsIn.length > LIMITS.maxAeds) throw new InputError(`aeds must be an array of at most ${LIMITS.maxAeds}`);
  const aeds = aedsIn.map((a, i) => {
    if (!a || typeof a !== 'object') throw new InputError(`aeds[${i}] must be an object`);
    const node = num(a.node, `aeds[${i}].node`, 0, n - 1, { integer: true });
    const hours = a.hours ?? [0, 24];
    if (!Array.isArray(hours) || hours.length !== 2) throw new InputError(`aeds[${i}].hours must be [open, close]`);
    const open = num(hours[0], `aeds[${i}].hours[0]`, 0, 24, { integer: true });
    const close = num(hours[1], `aeds[${i}].hours[1]`, 0, 24, { integer: true });
    if (open === close && !(open === 0)) throw new InputError(`aeds[${i}] opens and closes at the same hour`);
    return { node, open, close };
  });

  const s = { ...DEFAULT_SETTINGS };
  if (obj.settings !== undefined) {
    if (!obj.settings || typeof obj.settings !== 'object') throw new InputError('settings must be an object');
    const st = obj.settings;
    if (st.collapseToCallS !== undefined) s.collapseToCallS = num(st.collapseToCallS, 'settings.collapseToCallS', 0, 1800);
    if (st.bystanderCprProb !== undefined) s.bystanderCprProb = num(st.bystanderCprProb, 'settings.bystanderCprProb', 0, 1);
    if (st.dispatcherCprS !== undefined) s.dispatcherCprS = num(st.dispatcherCprS, 'settings.dispatcherCprS', 0, 1800);
    if (st.aedRetrievalS !== undefined) s.aedRetrievalS = num(st.aedRetrievalS, 'settings.aedRetrievalS', 0, 1800);
    if (st.ambulanceDefibS !== undefined) s.ambulanceDefibS = num(st.ambulanceDefibS, 'settings.ambulanceDefibS', 0, 1800);
    if (st.budget !== undefined) s.budget = num(st.budget, 'settings.budget', 0, 1000);
  }

  return Object.freeze({ name, zones, zoneIndex, n, xs, ys, zoneOf, edges, aeds, settings: Object.freeze(s) });
}

// Is an AED open at this hour? [open, close) may wrap past midnight; [0,24]
// and [0,0] both mean always open.
export function aedOpen(aed, hour) {
  const { open, close } = aed;
  if ((open === 0 && close === 24) || (open === 0 && close === 0) || (open === 24 && close === 24)) return true;
  if (open < close) return hour >= open && hour < close;
  return hour >= open || hour < close;
}

// Minimal RFC 4180 CSV: quoted fields, doubled quotes, CRLF or LF.
export function parseCsv(text, maxRows = LIMITS.maxRows) {
  if (typeof text !== 'string') throw new InputError('CSV must be text');
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  const rows = [];
  let row = [], field = '', i = 0, inQ = false;
  const pushField = () => {
    if (field.length > LIMITS.maxFieldChars) throw new InputError(`row ${rows.length + 1}: a field is longer than ${LIMITS.maxFieldChars} characters`);
    row.push(field); field = '';
  };
  const pushRow = () => {
    if (rows.length >= maxRows + 1) throw new InputError(`more than ${maxRows} rows`);
    if (!(row.length === 1 && row[0] === '')) rows.push(row);
    row = [];
  };
  while (i < text.length) {
    const c = text[i];
    if (inQ) {
      if (c === '"') {
        if (text[i + 1] === '"') { field += '"'; i += 2; continue; }
        inQ = false; i++; continue;
      }
      field += c; i++;
      if (field.length > LIMITS.maxFieldChars) throw new InputError(`row ${rows.length + 1}: a field is longer than ${LIMITS.maxFieldChars} characters`);
      continue;
    }
    if (c === '"') { if (field.length) throw new InputError(`row ${rows.length + 1}: stray quote`); inQ = true; i++; continue; }
    if (c === ',') { pushField(); i++; continue; }
    if (c === '\r') { i++; continue; }
    if (c === '\n') { pushField(); pushRow(); i++; continue; }
    field += c; i++;
    if (field.length > LIMITS.maxFieldChars) throw new InputError(`row ${rows.length + 1}: a field is longer than ${LIMITS.maxFieldChars} characters`);
  }
  if (inQ) throw new InputError('unterminated quoted field');
  if (field.length || row.length) { pushField(); pushRow(); }
  return rows;
}

export const LOG_COLUMNS = ['alert_id', 'zone', 'hour', 'ambulance_s', 'straight_m', 'route_m', 'accepted', 'arrival_s', 'censored'];

function parseNum(s, name, r, lo, hi, integer = false) {
  if (!/^[-+0-9.eE]{1,32}$/.test(s) || s.trim() === '' || Number.isNaN(Number(s))) throw new InputError(`row ${r}: ${name} "${s.slice(0, 20)}" is not a number`);
  const v = Number(s);
  if (!Number.isFinite(v) || v < lo || v > hi) throw new InputError(`row ${r}: ${name} must be between ${lo} and ${hi}`);
  if (integer && !Number.isInteger(v)) throw new InputError(`row ${r}: ${name} must be a whole number`);
  return v;
}

// Parse the alert log: one row per volunteer alerted, plus a row with empty
// volunteer fields for an alert that reached nobody. Returns alerts with
// their volunteers grouped.
export function parseAlertLog(text, scenario) {
  const rows = parseCsv(text);
  if (rows.length < 2) throw new InputError('alert log needs a header and at least one row');
  const header = rows[0].map((h) => h.trim().toLowerCase());
  const col = new Map();
  for (const c of LOG_COLUMNS) {
    const k = header.indexOf(c);
    if (k < 0) throw new InputError(`alert log is missing column "${c}"`);
    col.set(c, k);
  }
  const alerts = new Map();
  for (let r = 1; r < rows.length; r++) {
    const row = rows[r], line = r + 1;
    if (row.length !== header.length) throw new InputError(`row ${line}: expected ${header.length} fields, found ${row.length}`);
    const get = (c) => row[col.get(c)].trim();
    const id = get('alert_id');
    if (!/^[A-Za-z0-9_.-]{1,40}$/.test(id)) throw new InputError(`row ${line}: alert_id must be 1-40 letters, digits, _ . -`);
    const zone = get('zone');
    if (!scenario.zoneIndex.has(zone)) throw new InputError(`row ${line}: unknown zone "${zone.slice(0, 40)}"`);
    const hour = parseNum(get('hour'), 'hour', line, 0, 23, true);
    const amb = parseNum(get('ambulance_s'), 'ambulance_s', line, 1, LIMITS.maxAlertSeconds);
    let a = alerts.get(id);
    if (!a) {
      a = { id, zone: scenario.zoneIndex.get(zone), hour, ambulanceS: amb, vols: [] };
      alerts.set(id, a);
    } else if (a.zone !== scenario.zoneIndex.get(zone) || a.hour !== hour || a.ambulanceS !== amb) {
      throw new InputError(`row ${line}: alert ${id} has a different zone, hour or ambulance time than its first row`);
    }
    const straight = get('straight_m');
    if (straight === '') {
      for (const c of ['route_m', 'accepted', 'arrival_s', 'censored']) {
        if (get(c) !== '') throw new InputError(`row ${line}: an alert-only row must leave ${c} empty`);
      }
      continue;
    }
    const v = {
      straightM: parseNum(straight, 'straight_m', line, 0, LIMITS.maxStraightM),
      routeM: parseNum(get('route_m'), 'route_m', line, 0, LIMITS.maxRouteM),
      accepted: parseNum(get('accepted'), 'accepted', line, 0, 1, true) === 1,
      arrivalS: null,
      censored: false,
    };
    if (v.routeM + 1e-6 < v.straightM) throw new InputError(`row ${line}: route_m is shorter than straight_m`);
    const arr = get('arrival_s'), cen = get('censored');
    if (!v.accepted) {
      if (arr !== '' || (cen !== '' && cen !== '0')) throw new InputError(`row ${line}: a volunteer who did not accept cannot arrive or be stood down`);
    } else {
      v.censored = cen === '' ? false : parseNum(cen, 'censored', line, 0, 1, true) === 1;
      if (v.censored) {
        if (arr !== '') throw new InputError(`row ${line}: a stood-down volunteer has no arrival time`);
      } else {
        if (arr === '') throw new InputError(`row ${line}: an accepted volunteer needs arrival_s or censored=1`);
        v.arrivalS = parseNum(arr, 'arrival_s', line, 1, LIMITS.maxAlertSeconds);
        if (v.arrivalS > amb + 1e-9) throw new InputError(`row ${line}: arrival after the ambulance should be logged as censored=1`);
      }
    }
    a.vols.push(v);
  }
  return [...alerts.values()];
}
