// Output: aligned terminal tables, a text map of the town, and a single
// self-contained web page in a Claymorphism style with a live budget slider.
// The page has no external requests: system fonts, inline SVG, and a strict
// Content-Security-Policy that allows only its own hashed style and script.

import crypto from 'node:crypto';

export function table(headers, rows, align = []) {
  const cells = [headers, ...rows].map((r) => r.map((c) => String(c)));
  const widths = headers.map((_, j) => Math.max(...cells.map((r) => (r[j] ?? '').length)));
  const fmt = (r) => r.map((c, j) => (align[j] === 'l' ? c.padEnd(widths[j]) : c.padStart(widths[j]))).join('  ');
  return [fmt(cells[0]), widths.map((w) => '-'.repeat(w)).join('  '), ...cells.slice(1).map(fmt)].join('\n');
}

export function bar(v, max, width = 24) {
  if (!(max > 0) || !(v > 0)) return '';
  const units = Math.max(0, Math.min(width * 8, Math.round((v / max) * width * 8)));
  const blocks = ['', '\u258f', '\u258e', '\u258d', '\u258c', '\u258b', '\u258a', '\u2589'];
  return '\u2588'.repeat(Math.floor(units / 8)) + blocks[units % 8];
}

const SHADES = ' .:-=+*#%@';

// A text map: each node is drawn as a shade of its value; AEDs as 'A'.
export function textMap(scenario, values, { width = 60, lo = null, hi = null } = {}) {
  const { xs, ys, n } = scenario;
  let x0 = Infinity, x1 = -Infinity, y0 = Infinity, y1 = -Infinity;
  for (let i = 0; i < n; i++) { x0 = Math.min(x0, xs[i]); x1 = Math.max(x1, xs[i]); y0 = Math.min(y0, ys[i]); y1 = Math.max(y1, ys[i]); }
  const W = Math.max(8, Math.min(width, 120));
  const H = Math.max(4, Math.round(((y1 - y0) / Math.max(x1 - x0, 1)) * W * 0.5));
  const sum = Array.from({ length: H }, () => new Float64Array(W)), cnt = Array.from({ length: H }, () => new Int32Array(W));
  let vlo = lo ?? Math.min(...values), vhi = hi ?? Math.max(...values);
  if (!(vhi > vlo)) vhi = vlo + 1e-9;
  const cell = (i) => {
    const c = Math.min(W - 1, Math.round(((xs[i] - x0) / Math.max(x1 - x0, 1)) * (W - 1)));
    const r = Math.min(H - 1, Math.round(((y1 - ys[i]) / Math.max(y1 - y0, 1)) * (H - 1)));
    return [r, c];
  };
  for (let i = 0; i < n; i++) { const [r, c] = cell(i); sum[r][c] += values[i]; cnt[r][c]++; }
  const grid = sum.map((row, r) => Array.from(row, (s, c) => {
    if (!cnt[r][c]) return ' ';
    const t = (s / cnt[r][c] - vlo) / (vhi - vlo);
    return SHADES[Math.max(1, Math.min(SHADES.length - 1, Math.round(t * (SHADES.length - 1))))];
  }));
  for (const a of scenario.aeds) { const [r, c] = cell(a.node); grid[r][c] = 'A'; }
  return grid.map((row) => '  |' + row.join('') + '|').join('\n');
}

export const pct = (x, d = 1) => `${(100 * x).toFixed(d)} %`;
export const fx = (x, d = 2) => (Number.isFinite(x) ? x.toFixed(d) : 'n/a');

export function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

const CSS = `
:root{--bg:#f3ece6;--card:#fbf6f1;--ink:#3a2e39;--soft:#6c5a6a;--pink:#f29bb2;--peach:#f7c59f;--mint:#9fdcc4;--sky:#9cc7f0;--lav:#c7b7f0;--warn:#e86a6a;
--sh:12px 12px 28px rgba(150,120,110,.28),-10px -10px 24px rgba(255,255,255,.9),inset 3px 3px 6px rgba(255,255,255,.7),inset -4px -4px 8px rgba(160,130,120,.16)}
@media (prefers-color-scheme:dark){:root{--bg:#2a2330;--card:#352c3c;--ink:#f6ecf2;--soft:#cdbcd0;--sh:10px 10px 24px rgba(0,0,0,.45),-8px -8px 20px rgba(90,75,100,.35),inset 3px 3px 6px rgba(255,255,255,.06),inset -4px -4px 8px rgba(0,0,0,.25)}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.55 ui-rounded,"SF Pro Rounded","Arial Rounded MT Bold",system-ui,-apple-system,"Segoe UI",sans-serif}
main{max-width:1120px;margin:0 auto;padding:28px 16px 64px}
h1{font-size:clamp(30px,6vw,52px);line-height:1.05;margin:0 0 6px;letter-spacing:-.02em}
h2{font-size:21px;margin:0 0 12px}
p{margin:0 0 10px}.soft{color:var(--soft)}
.clay{background:var(--card);border-radius:32px;box-shadow:var(--sh);padding:22px;min-width:0}
.hero{display:grid;gap:18px;margin-bottom:22px}
.blob{justify-self:start;display:inline-flex;align-items:center;gap:10px;padding:6px 14px;border-radius:999px;background:var(--pink);color:#3a2e39;font-weight:700;font-size:14px}
.kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:16px}
.kpi{border-radius:26px;padding:16px;box-shadow:var(--sh);color:#3a2e39}
.kpi b{display:block;font-size:28px;line-height:1.1}.kpi span{font-size:13px}
.k1{background:var(--peach)}.k2{background:var(--mint)}.k3{background:var(--sky)}.k4{background:var(--lav)}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,460px),1fr));gap:22px}
.wide{grid-column:1/-1}
svg{width:100%;height:auto;display:block}
.tw{overflow-x:auto;border-radius:18px}
table{border-collapse:separate;border-spacing:0 6px;width:100%;font-size:14px}
th{text-align:left;font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:var(--soft);padding:0 10px}
td{background:var(--bg);padding:8px 10px;white-space:nowrap}
td:first-child{border-radius:14px 0 0 14px}td:last-child{border-radius:0 14px 14px 0}
.num{text-align:right;font-variant-numeric:tabular-nums}
input[type=range]{-webkit-appearance:none;appearance:none;width:100%;height:22px;border-radius:999px;background:var(--bg);box-shadow:inset 4px 4px 8px rgba(160,130,120,.25),inset -4px -4px 8px rgba(255,255,255,.7);margin:6px 0 14px}
input[type=range]::-webkit-slider-thumb{-webkit-appearance:none;width:34px;height:34px;border-radius:50%;background:var(--pink);border:4px solid #3a2e39;cursor:pointer}
input[type=range]::-moz-range-thumb{width:28px;height:28px;border-radius:50%;background:var(--pink);border:4px solid #3a2e39;cursor:pointer}
input[type=range]:focus-visible{outline:3px solid #5b3f8c;outline-offset:3px}
.pill{display:inline-block;padding:2px 10px;border-radius:999px;background:var(--mint);color:#3a2e39;font-size:12px;font-weight:700}
.pill.w{background:var(--peach)}
.legend{display:flex;flex-wrap:wrap;gap:12px;font-size:13px;color:var(--soft);margin-top:10px}
.sw{display:inline-block;width:14px;height:14px;border-radius:5px;vertical-align:-2px;margin-right:4px}
.s0{background:#efe3dc}.s1{background:#f7c59f}.s2{background:#f29bb2}.s3{background:#b46aa8}.s4{background:#5b3f8c}
.note{font-size:13px;color:var(--soft)}
footer{margin-top:26px;font-size:13px;color:var(--soft)}
`;

function colourFor(t) {
  const stops = ['#efe3dc', '#f7c59f', '#f29bb2', '#b46aa8', '#5b3f8c'];
  return stops[Math.max(0, Math.min(stops.length - 1, Math.floor(t * stops.length)))];
}

function mapSvg(scenario, coverage) {
  const { xs, ys, n, edges } = scenario;
  let x0 = Infinity, x1 = -Infinity, y0 = Infinity, y1 = -Infinity;
  for (let i = 0; i < n; i++) { x0 = Math.min(x0, xs[i]); x1 = Math.max(x1, xs[i]); y0 = Math.min(y0, ys[i]); y1 = Math.max(y1, ys[i]); }
  const pad = 60, W = x1 - x0 + 2 * pad, H = y1 - y0 + 2 * pad;
  const X = (x) => (x - x0 + pad).toFixed(1), Y = (y) => (y1 - y + pad).toFixed(1);
  const gains = coverage.map((c) => c.surv - c.survNone);
  const gmax = Math.max(1e-9, ...gains);
  const parts = [`<svg viewBox="0 0 ${W.toFixed(0)} ${H.toFixed(0)}" role="img" aria-label="Town map coloured by survival gain from the volunteer scheme">`];
  parts.push(`<rect x="0" y="0" width="${W.toFixed(0)}" height="${H.toFixed(0)}" rx="40" fill="#fffaf6" opacity=".55"/>`);
  parts.push('<g stroke="#cdb8b0" stroke-width="9" stroke-linecap="round" opacity=".7">');
  for (const [a, b] of edges) parts.push(`<line x1="${X(xs[a])}" y1="${Y(ys[a])}" x2="${X(xs[b])}" y2="${Y(ys[b])}"/>`);
  parts.push('</g><g>');
  for (let i = 0; i < n; i++) parts.push(`<circle cx="${X(xs[i])}" cy="${Y(ys[i])}" r="30" fill="${colourFor(gains[i] / gmax)}"><title>${escapeHtml(scenario.zones[scenario.zoneOf[i]].name)}: volunteer first ${(100 * coverage[i].volunteerFirst).toFixed(0)} %, survival ${(100 * coverage[i].surv).toFixed(1)} %</title></circle>`);
  parts.push('</g><g>');
  for (const a of scenario.aeds) {
    const cx = Number(X(xs[a.node])), cy = Number(Y(ys[a.node]));
    const always = (a.open === 0 && (a.close === 24 || a.close === 0));
    parts.push(`<rect x="${cx - 34}" y="${cy - 34}" width="68" height="68" rx="20" fill="${always ? '#9fdcc4' : '#9cc7f0'}" stroke="#3a2e39" stroke-width="5"/>`);
    parts.push(`<path d="M ${cx + 6} ${cy - 24} L ${cx - 14} ${cy + 4} L ${cx} ${cy + 4} L ${cx - 6} ${cy + 24} L ${cx + 14} ${cy - 4} L ${cx} ${cy - 4} Z" fill="#3a2e39"><title>AED ${always ? 'open 24/7' : `open ${a.open}:00 to ${a.close}:00`}</title></path>`);
  }
  parts.push('</g></svg>');
  return parts.join('');
}

function recruitSvg(rec) {
  const W = 520, rowH = 44, H = rec.length * rowH + 20;
  const max = Math.max(1e-9, ...rec.map((r) => r.survivorsPerYear + r.se));
  const out = [`<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="Extra survivors per year from ten more volunteers in each zone">`];
  rec.forEach((r, i) => {
    const y = 10 + i * rowH, w = Math.max(0, (r.survivorsPerYear / max) * 300);
    const e0 = Math.max(0, ((r.survivorsPerYear - r.se) / max) * 300), e1 = ((r.survivorsPerYear + r.se) / max) * 300;
    out.push(`<text x="0" y="${y + 24}" font-size="15" fill="currentColor">${escapeHtml(r.zone)}</text>`);
    out.push(`<rect x="110" y="${y + 6}" width="${w.toFixed(1)}" height="26" rx="13" fill="#f29bb2"/>`);
    out.push(`<line x1="${(110 + e0).toFixed(1)}" x2="${(110 + e1).toFixed(1)}" y1="${y + 19}" y2="${y + 19}" stroke="#3a2e39" stroke-width="3" stroke-linecap="round"/>`);
    out.push(`<text x="${(120 + e1).toFixed(1)}" y="${y + 24}" font-size="14" fill="currentColor">${r.survivorsPerYear.toFixed(2)}</text>`);
  });
  out.push('</svg>');
  return out.join('');
}

const PAGE_JS = `
(function(){
"use strict";
var data=JSON.parse(document.getElementById("beatrelay-data").textContent);
var T=data.table,w=data.weights,V=data.volunteers,W=w.reduce(function(a,b){return a+b},0)||1;
function val(ch){var v=0,b=0;for(var z=0;z<T.length;z++){v+=w[z]*T[z][ch[z]][0];b+=w[z]*T[z][ch[z]][1]/V;}return [v,b];}
function pick(l){return T.map(function(rows,z){var best=0,bv=-1e300;for(var p=0;p<rows.length;p++){var x=w[z]*(rows[p][0]-l*rows[p][1]/V);if(x>bv+1e-15||(Math.abs(x-bv)<=1e-15&&rows[p][1]<rows[best][1])){best=p;bv=x;}}return best;});}
function plan(B){if(!(V>0))return pick(1e12);var c=pick(0);if(val(c)[1]<=B)return c;var lo=0,hi=1,k;for(k=0;k<200&&val(pick(hi))[1]>B;k++){lo=hi;hi*=2;}
var f=pick(hi);for(k=0;k<70;k++){var m=(lo+hi)/2,cm=pick(m);if(val(cm)[1]<=B){hi=m;f=cm;}else lo=m;}
for(;;){var cur=val(f),bz=-1,bp=-1,br=0;for(var z=0;z<T.length;z++)for(var p=0;p<T[z].length;p++){var dv=w[z]*(T[z][p][0]-T[z][f[z]][0]),db=w[z]*(T[z][p][1]-T[z][f[z]][1])/V;if(dv<=1e-15||cur[1]+db>B+1e-12)continue;var r=db<=0?1e300:dv/db;if(r>br){br=r;bz=z;bp=p;}}if(bz<0)break;f[bz]=bp;}return f;}
var slider=document.getElementById("budget"),out=document.getElementById("budget-out"),body=document.getElementById("plan-body"),res=document.getElementById("plan-result"),dot=document.getElementById("frontier-dot");
function draw(){var B=Number(slider.value);var ch=plan(B),v=val(ch);out.textContent=B.toFixed(1);
res.textContent=(100*v[0]/W).toFixed(1)+" survivors per 100 arrests, "+v[1].toFixed(2)+" alerts per volunteer a month";
while(body.firstChild)body.removeChild(body.firstChild);
ch.forEach(function(p,z){var tr=document.createElement("tr");[data.zones[z],data.labels[p],(100*T[z][p][0]).toFixed(1)+" %",T[z][p][1].toFixed(1)].forEach(function(t,i){var td=document.createElement("td");td.textContent=t;if(i>1)td.className="num";tr.appendChild(td);});body.appendChild(tr);});
var fx=data.fx,fy=data.fy;dot.setAttribute("cx",fx(v[1]));dot.setAttribute("cy",fy(100*v[0]/W));}
data.fx=function(b){return (60+Math.min(1,b/data.maxBurden)*440).toFixed(1)};data.fy=function(s){return (250-(s-data.yLo)/(data.yHi-data.yLo)*220).toFixed(1)};
slider.addEventListener("input",draw);draw();
})();
`;

function frontierSvg(front, maxBurden, yLo, yHi) {
  const fx = (b) => 60 + Math.min(1, b / maxBurden) * 440, fy = (s) => 250 - ((s - yLo) / (yHi - yLo)) * 220;
  const pts = front.map((f) => `${fx(f.burden).toFixed(1)},${fy(f.per100).toFixed(1)}`).join(' ');
  const out = ['<svg viewBox="0 0 520 290" role="img" aria-label="Survivors per 100 arrests against alerts per volunteer per month">'];
  for (let k = 0; k <= 4; k++) {
    const s = yLo + ((yHi - yLo) * k) / 4, y = fy(s);
    out.push(`<line x1="60" x2="500" y1="${y.toFixed(1)}" y2="${y.toFixed(1)}" stroke="currentColor" opacity=".12"/><text x="52" y="${(y + 4).toFixed(1)}" font-size="12" text-anchor="end" fill="currentColor">${s.toFixed(1)}</text>`);
    const b = (maxBurden * k) / 4;
    out.push(`<text x="${fx(b).toFixed(1)}" y="272" font-size="12" text-anchor="middle" fill="currentColor">${b.toFixed(1)}</text>`);
  }
  out.push(`<text x="280" y="289" font-size="12" text-anchor="middle" fill="currentColor">alerts per volunteer per month</text>`);
  out.push(`<polyline points="${pts}" fill="none" stroke="#d9667f" stroke-width="5" stroke-linejoin="round" stroke-linecap="round"/>`);
  out.push('<circle id="frontier-dot" cx="60" cy="250" r="11" fill="#9fdcc4" stroke="#3a2e39" stroke-width="4"/>');
  out.push('</svg>');
  return out.join('');
}

// Build the page from a finished analysis (see cli.js runAnalysis).
export function htmlReport(an) {
  const sc = an.scenario;
  const per100 = (x) => x.toFixed(1);
  const rows = (cells, firstNum = 2) => cells.map((r) => `<tr>${r.map((c, i) => `<td${i >= firstNum ? ' class="num"' : ''}>${escapeHtml(c)}</td>`).join('')}</tr>`).join('');
  const W = sc.zones.reduce((a, z) => a + z.arrestsPerMonth, 0) || 1;
  const maxBurden = Math.max(...an.frontier.map((f) => f.burden), sc.settings.budget, 0.5) * 1.05;
  const ys = an.frontier.map((f) => f.per100);
  const yLo = Math.floor(Math.min(...ys, an.none.per100) - 1), yHi = Math.ceil(Math.max(...ys) + 1);
  const data = {
    zones: sc.zones.map((z) => z.name),
    labels: an.labels,
    weights: sc.zones.map((z) => z.arrestsPerMonth),
    volunteers: sc.zones.reduce((a, z) => a + z.volunteers, 0),
    table: an.table.map((rowsZ) => rowsZ.map((r) => [Number(r.surv.toFixed(5)), Number(r.alerted.toFixed(3))])),
    maxBurden, yLo, yHi,
  };
  const json = JSON.stringify(data).replace(/</g, '\\u003c').replace(/>/g, '\\u003e').replace(/&/g, '\\u0026');
  const hash = (s) => `'sha256-${crypto.createHash('sha256').update(s, 'utf8').digest('base64')}'`;
  const csp = `default-src 'none'; style-src ${hash(CSS)}; script-src ${hash(PAGE_JS)}; img-src 'none'; base-uri 'none'; form-action 'none'`;
  const paramRows = an.fit.summary.map((s, i) => [an.paramNames[i], fx(s.q50, 3), `${fx(s.q05, 3)} to ${fx(s.q95, 3)}`, fx(s.rhat, 3), fx(s.ess, 0)]);
  const planRows = sc.zones.map((z, i) => [z.name, an.labels[an.plan.choice[i]], `${(100 * an.table[i][an.plan.choice[i]].surv).toFixed(1)} %`, an.table[i][an.plan.choice[i]].alerted.toFixed(1)]);
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="${csp}">
<meta name="referrer" content="no-referrer">
<title>Beatrelay: ${escapeHtml(sc.name)}</title>
<style>${CSS}</style>
</head>
<body>
<main>
<section class="hero clay">
<span class="blob">Beatrelay &middot; volunteer responder plan</span>
<h1>${escapeHtml(sc.name)}</h1>
<p class="soft">Learned from ${an.fit.counts.alerts} alerts, ${an.fit.counts.alerted} volunteer notifications and ${an.fit.counts.accepted} acceptances (${an.fit.counts.stoodDown} stood down by the ambulance). Plan for at most ${sc.settings.budget.toFixed(1)} alerts per volunteer a month.</p>
<div class="kpis">
<div class="kpi k1"><b>${per100(an.none.per100)}</b><span>survivors per 100 arrests with no volunteers</span></div>
<div class="kpi k2"><b>${per100(an.baseline.per100)}</b><span>with the current rule (${escapeHtml(an.baselineLabel)}); ${an.baseline.burden.toFixed(2)} alerts each a month</span></div>
<div class="kpi k3"><b>${per100(an.planScore.per100)}</b><span>with this plan; ${an.planScore.burden.toFixed(2)} alerts each a month</span></div>
<div class="kpi k4"><b>${an.planGain.diff100 >= 0 ? '+' : ''}${an.planGain.diff100.toFixed(2)}</b><span>per 100 arrests vs current rule (&plusmn;${an.planGain.se100.toFixed(2)})</span></div>
</div>
</section>
<div class="grid">
<section class="clay wide">
<h2>Where the scheme saves lives</h2>
${mapSvg(sc, an.coverage)}
<div class="legend"><span><i class="sw s0"></i>little gain</span><span><i class="sw s2"></i>some</span><span><i class="sw s4"></i>most gain in survival</span><span><span class="pill">&#9889;</span> AED, green 24/7, blue limited hours</span></div>
</section>
<section class="clay">
<h2>Try a different budget</h2>
<p class="soft">Alerts per volunteer per month: <b id="budget-out">${sc.settings.budget.toFixed(1)}</b></p>
<input id="budget" type="range" min="0" max="${maxBurden.toFixed(1)}" step="0.1" value="${Math.min(sc.settings.budget, maxBurden).toFixed(1)}" aria-label="alert budget per volunteer per month">
<p id="plan-result"></p>
<div class="tw"><table><thead><tr><th>Zone</th><th>Rule</th><th>Survival</th><th>Alerted</th></tr></thead><tbody id="plan-body"></tbody></table></div>
</section>
<section class="clay">
<h2>Survival against volunteer burden</h2>
${frontierSvg(an.frontier, maxBurden, yLo, yHi)}
<p class="note">Each point is the best plan the Lagrangian finds for that budget; the largest gap to its upper bound is ${Math.max(...an.frontier.map((f) => f.gap100)).toFixed(3)} survivors per 100 arrests.</p>
</section>
<section class="clay">
<h2>The plan at ${sc.settings.budget.toFixed(1)} alerts</h2>
<div class="tw"><table><thead><tr><th>Zone</th><th>Rule</th><th>Survival</th><th>Alerted</th></tr></thead><tbody>${rows(planRows)}</tbody></table></div>
<p class="note">Optimality gap at most ${(100 * an.plan.gap / W).toFixed(3)} survivors per 100 arrests (dual bound). Re-scored on fresh simulations: ${an.planScore.per100.toFixed(2)} &plusmn; ${an.planScore.se100.toFixed(2)}.</p>
</section>
<section class="clay">
<h2>Where to recruit next</h2>
${recruitSvg(an.recruit)}
<p class="note">Extra survivors a year from 10 more volunteers in each zone, under the plan, with a paired standard error.</p>
</section>
<section class="clay wide">
<h2>What the log says about the volunteers</h2>
<div class="tw"><table><thead><tr><th>Parameter</th><th>Median</th><th>90 % interval</th><th>R-hat</th><th>ESS</th></tr></thead><tbody>${rows(paramRows, 1)}</tbody></table></div>
<p class="note">Posterior predictive p-values: acceptances ${fx(an.ppc.p.accepted)}, stand-downs ${fx(an.ppc.p.stoodDown)}, mean log arrival ${fx(an.ppc.p.meanLog)} (values near 0 would mean the model misfits). Ignoring stood-down volunteers would put a 1 km trip at ${an.fit.naive ? Math.exp(an.fit.naive[0]).toFixed(0) : 'n/a'} s instead of ${Math.exp(an.fit.summary[3].q50).toFixed(0)} s.</p>
</section>
</div>
<footer>Beatrelay is a planning aid built on a published survival model and the scheme's own log. It is not a dispatch system and does not replace clinical or ambulance-service judgement.</footer>
</main>
<script type="application/json" id="beatrelay-data">${json}</script>
<script>${PAGE_JS}</script>
</body>
</html>
`;
}
