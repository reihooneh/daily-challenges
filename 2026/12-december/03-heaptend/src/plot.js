// Terminal output: Braille line charts with stippled uncertainty bands, shaded
// cross-sections of the windrow, and aligned tables. Pure text; colour is optional.

const BRAILLE = 0x2800;
const DOT = [[0x01, 0x08], [0x02, 0x10], [0x04, 0x20], [0x40, 0x80]]; // [row][col]

class Canvas {
  constructor(cols, rows) {
    this.cols = cols; this.rows = rows;
    this.w = cols * 2; this.h = rows * 4;
    this.bits = new Uint8Array(cols * rows);
  }
  set(px, py) {
    if (px < 0 || py < 0 || px >= this.w || py >= this.h) return;
    const c = px >> 1, r = py >> 2;
    this.bits[r * this.cols + c] |= DOT[py & 3][px & 1];
  }
  line(x0, y0, x1, y1) {
    x0 = Math.round(x0); y0 = Math.round(y0); x1 = Math.round(x1); y1 = Math.round(y1);
    const dx = Math.abs(x1 - x0), dy = -Math.abs(y1 - y0);
    const sx = x0 < x1 ? 1 : -1, sy = y0 < y1 ? 1 : -1;
    let err = dx + dy;
    for (let guard = 0; guard < 10000; guard++) {
      this.set(x0, y0);
      if (x0 === x1 && y0 === y1) break;
      const e2 = 2 * err;
      if (e2 >= dy) { err += dy; x0 += sx; }
      if (e2 <= dx) { err += dx; y0 += sy; }
    }
  }
  row(r) {
    let s = '';
    for (let c = 0; c < this.cols; c++) s += String.fromCharCode(BRAILLE + this.bits[r * this.cols + c]);
    return s;
  }
}

/**
 * Line chart. series: [{ x: number[], y: number[] }] drawn as lines;
 * bands: [{ x, lo, hi }] stippled; points: [{ x, y }] single dots;
 * hLines: y values drawn dashed; marks: x positions labelled with markChar under the axis.
 */
export function brailleChart(o) {
  const cols = o.width ?? 64, rows = o.height ?? 12;
  const cv = new Canvas(cols, rows);
  const xs = [], ys = [];
  for (const s of o.series ?? []) { xs.push(...s.x); ys.push(...s.y); }
  for (const b of o.bands ?? []) { xs.push(...b.x); ys.push(...b.lo, ...b.hi); }
  for (const p of o.points ?? []) { xs.push(p.x); ys.push(p.y); }
  const finite = (a) => a.filter(Number.isFinite);
  const fx = finite(xs), fy = finite(ys);
  const xMin = o.xMin ?? Math.min(...fx), xMax = o.xMax ?? Math.max(...fx);
  const yMin = o.yMin ?? Math.floor(Math.min(...fy, ...(o.hLines ?? [])) / 5) * 5;
  let yMax = o.yMax ?? Math.ceil(Math.max(...fy, ...(o.hLines ?? [])) / 5) * 5;
  if (!(yMax > yMin)) { yMax = yMin + 1; }
  const X = (x) => ((x - xMin) / (xMax - xMin || 1)) * (cv.w - 1);
  const Y = (y) => (1 - (y - yMin) / (yMax - yMin)) * (cv.h - 1);
  for (const b of o.bands ?? []) {
    for (let i = 0; i < b.x.length; i++) {
      const px = Math.round(X(b.x[i]));
      if (px % 2) continue;
      const top = Math.round(Y(b.hi[i])), bot = Math.round(Y(b.lo[i]));
      for (let py = top; py <= bot; py++) if (py % 2 === 0) cv.set(px, py);
    }
  }
  for (const yv of o.hLines ?? []) { const py = Math.round(Y(yv)); for (let px = 0; px < cv.w; px += 3) cv.set(px, py); }
  for (const s of o.series ?? []) {
    for (let i = 1; i < s.x.length; i++) {
      if (!Number.isFinite(s.y[i - 1]) || !Number.isFinite(s.y[i])) continue;
      cv.line(X(s.x[i - 1]), Y(s.y[i - 1]), X(s.x[i]), Y(s.y[i]));
    }
  }
  for (const p of o.points ?? []) { const px = Math.round(X(p.x)), py = Math.round(Y(p.y)); cv.set(px, py); }
  const lines = [];
  if (o.title) lines.push(o.title);
  for (let r = 0; r < rows; r++) {
    const yv = yMax - ((r * 4 + 1.5) / (cv.h - 1)) * (yMax - yMin);
    const label = r === 0 || r === rows - 1 || r === Math.floor(rows / 2) ? yv.toFixed(0).padStart(5) : '     ';
    lines.push(`${label} ┤${cv.row(r)}`);
  }
  let axis = '      └' + '─'.repeat(cols);
  if (o.marks && o.marks.length) {
    const chars = axis.split('');
    for (const m of o.marks) {
      const c = 7 + Math.min(cols - 1, Math.max(0, Math.floor(X(m) / 2)));
      chars[c] = o.markChar ?? '▲';
    }
    axis = chars.join('');
  }
  lines.push(axis);
  const ticks = o.xTicks ?? 5;
  const tickLine = new Array(cols + 8).fill(' ');
  for (let i = 0; i <= ticks; i++) {
    const xv = xMin + ((xMax - xMin) * i) / ticks;
    const label = (o.xFormat ? o.xFormat(xv) : xv.toFixed(0));
    const c = Math.min(cols + 8 - label.length, 7 + Math.round((i / ticks) * (cols - 1)) - Math.floor(label.length / 2));
    for (let k = 0; k < label.length; k++) tickLine[Math.max(0, c) + k] = label[k];
  }
  lines.push(tickLine.join('').trimEnd() + (o.xLabel ? `  ${o.xLabel}` : ''));
  return lines.join('\n');
}

const RAMP = ' .:-=+*#%@';

/** Shaded cross-section of the windrow (two characters per cell, apex up). */
export function crossSection(grid, values, o = {}) {
  const lo = o.lo ?? 20, hi = o.hi ?? 75;
  const colour = !!o.color;
  const lines = [];
  for (let j = grid.ny - 1; j >= 0; j--) {
    let s = '';
    for (let i = 0; i < grid.nx; i++) {
      const k = grid.compact[j * grid.nx + i];
      if (k < 0) { s += '  '; continue; }
      const f = Math.max(0, Math.min(1, (values[k] - lo) / (hi - lo)));
      if (colour) {
        const code = 16 + 36 * Math.round(f * 5) + 6 * Math.round((1 - Math.abs(2 * f - 1)) * 3) + Math.round((1 - f) * 5);
        s += `\x1b[48;5;${code}m  \x1b[0m`;
      } else {
        const ch = RAMP[Math.min(RAMP.length - 1, Math.floor(f * RAMP.length))];
        s += ch + ch;
      }
    }
    lines.push('  ' + s.replace(/\s+$/, ''));
  }
  lines.push('  ' + '▔'.repeat(grid.nx * 2) + '  ground');
  if (!colour) {
    const step = (hi - lo) / RAMP.length;
    const legend = RAMP.split('').map((ch, i) => `${ch === ' ' ? '␣' : ch}${Math.round(lo + i * step)}`).join(' ');
    lines.push(`  key (${o.unit ?? '°C'} and up): ${legend}`);
  }
  return lines.join('\n');
}

/** Aligned text table; numbers right-aligned. */
export function table(headers, rows) {
  const all = [headers, ...rows].map((r) => r.map((c) => String(c)));
  const widths = headers.map((_, j) => Math.max(...all.map((r) => [...(r[j] ?? '')].length)));
  const isNum = (s) => /^[-+]?[\d.,%]+[a-z%°C/ ]*$/i.test(s) && /\d/.test(s);
  const fmt = (r) => r.map((c, j) => (isNum(c) ? c.padStart(widths[j]) : c.padEnd(widths[j]))).join('  ').trimEnd();
  return [fmt(all[0]), widths.map((w) => '─'.repeat(w)).join('  '), ...all.slice(1).map(fmt)].join('\n');
}

/** Horizontal bar of fraction f in [0,1]. */
export function bar(f, width = 20) {
  const n = Math.max(0, Math.min(width * 8, Math.round(f * width * 8)));
  const full = Math.floor(n / 8), part = n % 8;
  return '█'.repeat(full) + (part ? '▏▎▍▌▋▊▉'[part - 1] : '') + ' '.repeat(width - full - (part ? 1 : 0));
}

export function sig(x, d = 3) {
  if (!Number.isFinite(x)) return String(x);
  if (x !== 0 && (Math.abs(x) < 1e-3 || Math.abs(x) >= 1e5)) return x.toExponential(d - 1);
  return Number(x.toPrecision(d)).toString();
}
