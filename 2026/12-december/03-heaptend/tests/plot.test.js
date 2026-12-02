import test from 'node:test';
import assert from 'node:assert/strict';
import { brailleChart, crossSection, table, bar, sig } from '../src/plot.js';
import { Grid } from '../src/pile.js';

test('braille chart has the requested size and only braille in the plot area', () => {
  const x = Array.from({ length: 50 }, (_, i) => i);
  const out = brailleChart({ series: [{ x, y: x.map((v) => Math.sin(v / 5) * 10 + 50) }], hLines: [55], width: 30, height: 6, marks: [10] });
  const lines = out.split('\n');
  const plot = lines.slice(0, 6);
  for (const l of plot) {
    const body = l.split('┤')[1];
    assert.equal([...body].length, 30);
    assert.ok([...body].every((c) => c.codePointAt(0) >= 0x2800 && c.codePointAt(0) <= 0x28ff));
  }
  assert.match(lines[6], /▲/);
});

test('braille chart copes with flat and non-finite data', () => {
  const out = brailleChart({ series: [{ x: [0, 1, 2], y: [5, NaN, 5] }], width: 10, height: 3 });
  assert.ok(out.length > 0);
});

test('cross-section draws one row per grid row plus ground and key', () => {
  const g = new Grid({ baseWidth: 2, topWidth: 0.4, height: 1, cell: 0.1 });
  const vals = new Float64Array(g.n).fill(60);
  const out = crossSection(g, vals).split('\n');
  assert.equal(out.length, g.ny + 2);
  assert.match(out[out.length - 1], /key/);
  const coloured = crossSection(g, vals, { color: true });
  assert.ok(coloured.includes('\x1b[48;5;'));
});

test('table aligns columns, bar and sig format', () => {
  const t = table(['a', 'bb'], [['x', '1.5'], ['yy', '10']]).split('\n');
  assert.equal(t[2].length, t[3].length);
  assert.equal([...bar(0.5, 10)].length, 10);
  assert.equal([...bar(1, 4)].join(''), '████');
  assert.equal(sig(0.000123), '1.23e-4');
  assert.equal(sig(12.345), '12.3');
});
