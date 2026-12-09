// Output: terminal tables and AQI strips, and a self-contained HTML page in the
// Swiss (International Typographic) style — strict grid, one red accent, flush-left
// sans-serif type, numbered sections. No external fonts, images or scripts; a strict
// Content-Security-Policy pins the one inline style and script by SHA-256 hash.

import { createHash } from "node:crypto";
import type { FitReport, PlanReport } from "./analyse.js";
import type { Scenario } from "./input.js";
import { PARAM_NAMES } from "./model.js";
import { M3H_PER_CFM, type Placement, type Unit } from "./plan.js";
import { mean } from "./rng.js";
import { aqi, AQI_NAMES, WHO_24H } from "./sensor.js";

// ---- terminal --------------------------------------------------------------

export function table(headers: readonly string[], rows: readonly (readonly string[])[], right: readonly boolean[] = []): string {
  const w = headers.map((h, i) => Math.max(h.length, ...rows.map((r) => (r[i] ?? "").length)));
  const line = (cells: readonly string[]): string =>
    cells.map((c, i) => (right[i] ? c.padStart(w[i]!) : c.padEnd(w[i]!))).join("  ").trimEnd();
  return [line(headers), w.map((x) => "─".repeat(x)).join("  "), ...rows.map(line)].join("\n");
}

export function f(x: number, digits = 1): string {
  if (!Number.isFinite(x)) return x === Infinity ? "∞" : "–";
  return x.toFixed(digits);
}

const STRIP = [".", "-", "=", "▒", "▓", "█"];

/** One character per hour, shaded by AQI category of that hour's mean. */
export function aqiStrip(series: ArrayLike<number>, dt: number): string {
  const per = Math.max(1, Math.round(1 / dt));
  let out = "";
  for (let t = 0; t < series.length; t += per) {
    let s = 0, c = 0;
    for (let k = t; k < Math.min(series.length, t + per); k++) { s += series[k]!; c++; }
    const cat = aqi(s / c).category;
    out += cat < 0 ? " " : STRIP[cat]!;
  }
  return out;
}

export function stripLegend(): string {
  return AQI_NAMES.map((n, i) => `${STRIP[i]} ${n}`).join("   ");
}

export function describePlacement(s: Scenario, units: readonly Unit[], p: Placement): string {
  const u = units[p.unit]!;
  const d = u.speeds[p.day]!;
  const night = p.night < 0 ? "off at night" : `night speed ${p.night + 1} (${f(u.speeds[p.night]!.cadr, 0)} m³/h, ${f(u.speeds[p.night]!.dba, 0)} dBA)`;
  return `${u.name} → ${s.zones[p.zone]!.name}: day speed ${p.day + 1} (${f(d.cadr, 0)} m³/h, ${f(d.dba, 0)} dBA), ${night}`;
}

function sameFinf(fr: FitReport): boolean {
  const m0 = fr.finf[0]?.median ?? NaN;
  return fr.finf.every((x) => Math.abs(x.median - m0) < 5e-4);
}

export function fitText(s: Scenario, fr: FitReport): string {
  const m = fr.fit.mcmc;
  const out: string[] = [];
  const nice: Record<string, string> = {
    P: "penetration P", a: "air exchange a (/h)", k: "deposition k (/h)", m: "mixing multiplier m",
    eta: "purifier derating η", sigma: "sensor noise σ (µg/m³)", q: "unmodelled sources q",
  };
  out.push(table(
    ["parameter", "median", "90% interval", "learned", "R̂", "ESS"],
    fr.fit.summary.map((r, i) => [
      nice[r.name] ?? r.name, f(r.median, 3), `${f(r.lo, 3)} – ${f(r.hi, 3)}`,
      `${f(100 * Math.max(0, r.contraction), 0)} %`, f(m.rhat[i]!, 3), f(m.ess[i]!, 0),
    ]),
    [false, true, true, true, true, true],
  ));
  out.push("");
  out.push(`"learned" is posterior contraction, 1 − var(posterior)/var(prior): near 0 % means the log says little about it.`);
  const flags: string[] = [];
  if (m.rhat.some((r) => !(r < 1.05))) flags.push("some R̂ ≥ 1.05: the chains have not agreed yet; run longer (--draws)");
  if (!fr.fit.modesAgree) flags.push("quasi-Newton runs from different starts found different modes: the posterior may be multi-peaked");
  if (m.truncated) flags.push("the sampler hit its time limit");
  if (fr.fit.summary[4]!.contraction < 0.2) flags.push("purifier derating is barely learned: log a period with a purifier on and off to pin it down");
  for (const x of flags) out.push(`! ${x}`);
  out.push("");
  out.push("Steady-state infiltration factor F_inf (share of outdoor PM2.5 that ends up inside, no purifiers):");
  if (sameFinf(fr)) {
    out.push(`  every room ${f(fr.finf[0]!.median, 3)} (90 %: ${f(fr.finf[0]!.lo, 3)} – ${f(fr.finf[0]!.hi, 3)}); one envelope, so rooms only differ once purifiers run`);
  } else {
    out.push(table(["room", "median", "90% interval"], s.zones.map((z, i) => [z.name, f(fr.finf[i]!.median, 3), `${f(fr.finf[i]!.lo, 3)} – ${f(fr.finf[i]!.hi, 3)}`]), [false, true, true]));
  }
  if (fr.allen.length) {
    out.push("");
    out.push("Baseline (Allen et al. 2003 recursive indoor/outdoor regression, one room at a time): " +
      fr.allen.map((a) => `${s.zones[a.zone]!.name} ${f(a.finf, 3)}`).join(", "));
  }
  if (fr.holdout) {
    const h = fr.holdout;
    out.push("");
    out.push(`Held-out check on the last part of the log (${h.n} readings never used for fitting): ` +
      `${f(100 * h.cover50, 0)} % inside the 50 % band, ${f(100 * h.cover90, 0)} % inside the 90 % band, ` +
      `median-forecast error ${f(h.mae, 2)} µg/m³.`);
  }
  out.push(`Sampling: ${m.draws.length} chains, ${m.evaluations} likelihood evaluations, acceptance ${m.acceptance.map((a) => f(100 * a, 0) + "%").join("/")}, ${f(fr.seconds, 1)} s.`);
  void PARAM_NAMES;
  return out.join("\n");
}

export function planText(s: Scenario, pr: PlanReport): string {
  const out: string[] = [];
  const none = mean(pr.heldOut.none), plan = mean(pr.heldOut.plan), rule = mean(pr.heldOut.rule);
  out.push(`Design episode: ${f(s.designOutdoor.length * s.stepMin / 60, 0)} h, outdoor mean ${f(mean(s.designOutdoor), 1)} µg/m³, peak ${f(Math.max(...s.designOutdoor), 0)} µg/m³.`);
  out.push("");
  out.push(pr.result.placed.length ? "Best plan" + (pr.result.proven ? " (proven optimal for the search sample)" : " (best found before the time limit; not proven)") + ":" : "Best plan: buy nothing (nothing fits the limits).");
  for (const p of pr.result.placed) out.push("  • " + describePlacement(s, pr.units, p));
  out.push(`  cost ${f(pr.usage.price, 0)} of ${f(s.limits.budget, 0)}, peak power ${f(pr.usage.watts, 0)} W`);
  out.push("");
  out.push(table(
    ["what the household breathes", "mean PM2.5", "vs nothing"],
    [
      ["no purifiers", `${f(none)} µg/m³`, ""],
      ["usual advice (EPA guide)", `${f(rule)} µg/m³`, `−${f(100 * (1 - rule / none), 0)} %`],
      ["Hazekeep plan", `${f(plan)} µg/m³`, `−${f(100 * (1 - plan / none), 0)} %`],
    ],
    [false, true, true],
  ));
  out.push("");
  out.push(`Plan beats usual advice by ${f(pr.vsRule.meanDiff, 2)} µg/m³ (90 % over the posterior: ${f(pr.vsRule.lo, 2)} to ${f(pr.vsRule.hi, 2)}), ` +
    `better in ${f(100 * pr.vsRule.pBetter, 0)} % of held-out posterior draws.`);
  out.push(`Search: ${pr.result.nodes} nodes, ${pr.result.evaluations} exposure evaluations, ${f(pr.seconds, 1)} s.`);
  return out.join("\n");
}

export function stripsText(s: Scenario, pr: PlanReport): string {
  const out: string[] = [];
  const dt = s.stepMin / 60;
  const w = Math.max(...s.zones.map((z) => z.name.length));
  out.push(`Hourly AQI-equivalent, each character one hour (posterior median), starting ${f(s.designStartHour, 0)}:00`);
  out.push(`${"outdoor".padEnd(w)}  ${aqiStrip(s.designOutdoor, dt)}`);
  for (let z = 0; z < s.zones.length; z++) {
    out.push(`${s.zones[z]!.name.padEnd(w)}  ${aqiStrip(pr.bandsNone[z]!.mid, dt)}  nothing`);
    out.push(`${"".padEnd(w)}  ${aqiStrip(pr.bandsPlan[z]!.mid, dt)}  plan`);
  }
  out.push(stripLegend());
  return out.join("\n");
}

export function cleanRoomText(s: Scenario, pr: PlanReport): string {
  const rows = pr.cleanRooms.map((c) => {
    const z = s.zones[c.zone]!;
    const cadr = c.cadr;
    return [z.name, f(z.volume, 0), Number.isFinite(cadr) ? f(cadr, 0) : "not reachable",
      Number.isFinite(cadr) ? f(cadr / M3H_PER_CFM, 0) : "–", Number.isFinite(cadr) ? f(cadr / z.volume, 1) : "–"];
  });
  return [
    `Clean-air room: the always-on CADR each room needs so its worst 24-hour mean stays at or below ${f(s.target, 0)} µg/m³ with ${f(100 * s.confidence, 0)} % confidence (doors as logged):`,
    table(["room", "m³", "CADR m³/h", "CADR cfm", "per m³"], rows, [false, true, true, true, true]),
  ].join("\n");
}

// ---- HTML ------------------------------------------------------------------

export function escapeHtml(x: string): string {
  return x.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

function sha256b64(x: string): string {
  return createHash("sha256").update(x, "utf8").digest("base64");
}

const AQI_COLORS = ["#00e400", "#ffff00", "#ff7e00", "#ff0000", "#8f3f97", "#7e0023"];

function hourly(xs: ArrayLike<number>, dt: number): number[] {
  const per = Math.max(1, Math.round(1 / dt));
  const out: number[] = [];
  for (let t = 0; t < xs.length; t += per) {
    let s = 0, c = 0;
    for (let k = t; k < Math.min(xs.length, t + per); k++) { s += xs[k]!; c++; }
    out.push(Math.round((s / c) * 10) / 10);
  }
  return out;
}

function timelineSvg(title: string, outdoor: number[], none: { lo: number[]; mid: number[]; hi: number[] }, plan: { lo: number[]; mid: number[]; hi: number[] }): string {
  const W = 640, H = 170, L = 40, R = 8, T = 10, B = 22;
  const n = outdoor.length;
  const ymax = Math.max(20, ...none.hi, ...plan.hi) * 1.08;
  const x = (i: number): number => L + ((W - L - R) * i) / Math.max(1, n - 1);
  const y = (v: number): number => T + (H - T - B) * (1 - Math.min(v, ymax) / ymax);
  const path = (vs: number[]): string => vs.map((v, i) => `${i ? "L" : "M"}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join("");
  const area = (lo: number[], hi: number[]): string => path(hi) + lo.map((v, i) => [i, v] as const).reverse().map(([i, v]) => `L${x(i).toFixed(1)},${y(v).toFixed(1)}`).join("") + "Z";
  const ticks: string[] = [];
  for (let h = 0; h < n; h += 24) ticks.push(`<line x1="${x(h)}" x2="${x(h)}" y1="${T}" y2="${H - B}" class="grid"/><text x="${x(h) + 3}" y="${H - 6}" class="tick">day ${h / 24 + 1}</text>`);
  const step = ymax > 120 ? 50 : ymax > 50 ? 20 : 10;
  for (let v = 0; v <= ymax; v += step) ticks.push(`<text x="${L - 4}" y="${y(v) + 3}" class="tick" text-anchor="end">${v}</text>`);
  return `<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="${escapeHtml(title)}: PM2.5 over the episode">
${ticks.join("")}
<line x1="${L}" x2="${W - R}" y1="${y(WHO_24H)}" y2="${y(WHO_24H)}" class="who"/>
<path d="${path(outdoor)}" class="out"/>
<path d="${area(none.lo, none.hi)}" class="bandn"/><path d="${path(none.mid)}" class="linen"/>
<path d="${area(plan.lo, plan.hi)}" class="bandp"/><path d="${path(plan.mid)}" class="linep"/>
</svg>`;
}

export function htmlReport(s: Scenario, fr: FitReport, pr: PlanReport): string {
  const dt = s.stepMin / 60;
  const none = mean(pr.heldOut.none), plan = mean(pr.heldOut.plan), rule = mean(pr.heldOut.rule);
  const outdoorH = hourly(s.designOutdoor, dt);
  const data = {
    zones: s.zones.map((z) => ({ name: z.name, plan: z.plan })),
    none: pr.bandsNone.map((b) => hourly(b.mid, dt)),
    plan: pr.bandsPlan.map((b) => hourly(b.mid, dt)),
    outdoor: outdoorH,
    start: s.designStartHour,
    units: pr.result.placed.map((p) => ({ zone: p.zone, label: pr.units[p.unit]!.name })),
    colors: AQI_COLORS,
  };
  // JSON inside <script type="application/json"> must not be able to close the tag.
  const json = JSON.stringify(data).replace(/</g, "\\u003c").replace(/>/g, "\\u003e").replace(/&/g, "\\u0026");

  const xs = s.zones.map((z) => [z.plan[0], z.plan[0] + z.plan[2]]).flat();
  const ys = s.zones.map((z) => [z.plan[1], z.plan[1] + z.plan[3]]).flat();
  const minX = Math.min(...xs), maxX = Math.max(...xs), minY = Math.min(...ys), maxY = Math.max(...ys);
  const sc = 600 / Math.max(maxX - minX, maxY - minY, 1);
  const rooms = s.zones.map((z, i) => {
    const rx = (z.plan[0] - minX) * sc, ry = (z.plan[1] - minY) * sc, rw = z.plan[2] * sc, rh = z.plan[3] * sc;
    const here = pr.result.placed.filter((p) => p.zone === i).length;
    return `<g><rect id="room${i}" x="${rx.toFixed(1)}" y="${ry.toFixed(1)}" width="${rw.toFixed(1)}" height="${rh.toFixed(1)}" class="room"/>` +
      `<text id="name${i}" x="${(rx + 8).toFixed(1)}" y="${(ry + 20).toFixed(1)}" class="rname">${escapeHtml(z.name)}</text>` +
      `<text id="val${i}" x="${(rx + 8).toFixed(1)}" y="${(ry + 42).toFixed(1)}" class="rval"></text>` +
      (here ? `<text x="${(rx + 8).toFixed(1)}" y="${(ry + rh - 10).toFixed(1)}" class="runit" data-plan="1">${"■".repeat(here)} purifier${here > 1 ? "s" : ""}</text>` : "") + `</g>`;
  }).join("");
  const svgH = ((maxY - minY) * sc + 2).toFixed(0), svgW = ((maxX - minX) * sc + 2).toFixed(0);

  const style = `
:root{--ink:#111;--paper:#fff;--red:#e30613;--grey:#8a8a8a;--rule:#111;--soft:#f2f2f2}
@media (prefers-color-scheme:dark){:root{--ink:#f2f2f2;--paper:#111;--rule:#f2f2f2;--soft:#1e1e1e;--grey:#9a9a9a}}
*{box-sizing:border-box}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.45 "Helvetica Neue",Helvetica,Arial,"Nimbus Sans",sans-serif}
main{max-width:1100px;margin:0 auto;padding:32px 16px 64px;display:grid;grid-template-columns:repeat(12,minmax(0,1fr));column-gap:24px}
header{grid-column:1/-1;border-top:8px solid var(--red);padding-top:16px}
h1{font-size:clamp(40px,9vw,96px);line-height:.95;letter-spacing:-.03em;margin:0 0 12px;font-weight:700}
.lede{font-size:clamp(18px,2.4vw,24px);max-width:46ch;margin:0 0 24px}
section{grid-column:1/-1;display:grid;grid-template-columns:repeat(12,minmax(0,1fr));column-gap:24px;border-top:2px solid var(--rule);padding:20px 0 28px}
section>h2{grid-column:1/4;font-size:18px;margin:0;font-weight:700}
section>h2 b{display:block;color:var(--red);font-size:44px;line-height:1}
section>.body{grid-column:4/-1;min-width:0}
.kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:0;border-left:2px solid var(--rule)}
.kpi{padding:0 16px 8px;border-right:2px solid var(--rule)}
.kpi b{display:block;font-size:clamp(28px,4vw,44px);letter-spacing:-.02em}
.kpi span{font-size:13px;letter-spacing:.02em}
.kpi.red b{color:var(--red)}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums;font-size:14px}
th,td{text-align:left;padding:6px 8px 6px 0;border-bottom:1px solid var(--grey);vertical-align:top}
th{font-size:12px;letter-spacing:.04em}
th:not(:first-child){text-align:right}th:nth-child(2):not(.n){text-align:left}
td.n{text-align:right}
.scroll{overflow-x:auto}
svg{width:100%;height:auto;display:block}
.room{fill:#ddd;stroke:var(--ink);stroke-width:2}
${AQI_COLORS.map((c, i) => `.c${i}{background:${c}}`).join("")}
.rname{font-size:15px;font-weight:700;fill:#111}
.rval{font-size:22px;fill:#111}
.runit{font-size:13px;fill:#111;paint-order:stroke;stroke:#fff;stroke-width:3px}
.grid{stroke:var(--grey);stroke-width:.5}
.tick{font-size:10px;fill:var(--ink)}
.who{stroke:var(--red);stroke-dasharray:4 3;stroke-width:1}
.out{fill:none;stroke:var(--grey);stroke-width:1}
.bandn{fill:var(--ink);opacity:.12}.linen{fill:none;stroke:var(--ink);stroke-width:1.5}
.bandp{fill:var(--red);opacity:.2}.linep{fill:none;stroke:var(--red);stroke-width:2}
.controls{display:flex;flex-wrap:wrap;gap:12px 24px;align-items:center;margin:12px 0}
input[type=range]{width:min(100%,420px);accent-color:var(--red)}
button{font:inherit;border:2px solid var(--ink);background:var(--paper);color:var(--ink);padding:4px 12px;cursor:pointer}
button[aria-pressed=true]{background:var(--ink);color:var(--paper)}
.legend{display:flex;flex-wrap:wrap;gap:6px 14px;font-size:12px}
.legend i{display:inline-block;width:12px;height:12px;margin-right:4px;vertical-align:-1px;border:1px solid #111}
.rooms{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:16px 24px}
.rooms h3{font-size:14px;margin:0 0 4px}
.note{font-size:13px;color:var(--grey);max-width:70ch}
@media (max-width:760px){section>h2,section>.body{grid-column:1/-1}section>h2{margin-bottom:12px}section>h2 b{display:inline;margin-right:8px;font-size:28px}}
`;
  const script = `
(function(){
var d=JSON.parse(document.getElementById('hk-data').textContent);
var slider=document.getElementById('hour'),label=document.getElementById('hourlabel');
var mode='plan',bN=document.getElementById('mnone'),bP=document.getElementById('mplan');
var cuts=[9.0,35.4,55.4,125.4,225.4];
function cat(v){for(var i=0;i<cuts.length;i++){if(v<=cuts[i])return i;}return 5;}
function draw(){
 var h=+slider.value,series=mode==='plan'?d.plan:d.none;
 var hod=(d.start+h)%24, day=Math.floor((d.start+h)/24)+1;
 label.textContent='Day '+day+', '+(hod<10?'0':'')+Math.floor(hod)+':00 · outdoor '+d.outdoor[h].toFixed(0)+' µg/m³';
 for(var z=0;z<d.zones.length;z++){
  var v=series[z][h];
  var c=cat(v),ink=c>=4?'#fff':'#111';
  document.getElementById('room'+z).style.fill=d.colors[c];
  var t=document.getElementById('val'+z);t.textContent=v.toFixed(1)+' µg/m³';t.style.fill=ink;
  document.getElementById('name'+z).style.fill=ink;
 }
 var marks=document.querySelectorAll('[data-plan]');
 for(var k=0;k<marks.length;k++){marks[k].style.display=mode==='plan'?'':'none';}
 bN.setAttribute('aria-pressed',mode==='none');bP.setAttribute('aria-pressed',mode==='plan');
}
slider.max=String(d.outdoor.length-1);
slider.addEventListener('input',draw);
bN.addEventListener('click',function(){mode='none';draw();});
bP.addEventListener('click',function(){mode='plan';draw();});
var worst=0;for(var i=1;i<d.outdoor.length;i++){if(d.outdoor[i]>d.outdoor[worst])worst=i;}
slider.value=String(worst);draw();
})();
`;
  const csp = `default-src 'none'; style-src 'sha256-${sha256b64(style)}'; script-src 'sha256-${sha256b64(script)}'; base-uri 'none'; form-action 'none'`;

  const fitRows = fr.fit.summary.map((r, i) => `<tr><td>${escapeHtml(r.name)}</td><td class="n">${f(r.median, 3)}</td><td class="n">${f(r.lo, 3)} – ${f(r.hi, 3)}</td><td class="n">${f(100 * Math.max(0, r.contraction), 0)} %</td><td class="n">${f(fr.fit.mcmc.rhat[i]!, 3)}</td><td class="n">${f(fr.fit.mcmc.ess[i]!, 0)}</td></tr>`).join("");
  const planRows = pr.result.placed.map((p) => {
    const u = pr.units[p.unit]!;
    const sd = u.speeds[p.day]!;
    const sn = p.night >= 0 ? u.speeds[p.night]! : null;
    return `<tr><td>${escapeHtml(u.name)}</td><td>${escapeHtml(s.zones[p.zone]!.name)}</td><td class="n">${p.day + 1} · ${f(sd.cadr, 0)} m³/h · ${f(sd.dba, 0)} dBA</td><td class="n">${sn ? `${p.night + 1} · ${f(sn.cadr, 0)} m³/h · ${f(sn.dba, 0)} dBA` : "off"}</td></tr>`;
  }).join("");
  const ruleRows = pr.rule.map((p) => `<tr><td>${escapeHtml(pr.units[p.unit]!.name)}</td><td>${escapeHtml(s.zones[p.zone]!.name)}</td><td class="n">${p.day + 1}</td><td class="n">${p.night < 0 ? "off" : p.night + 1}</td></tr>`).join("");
  const cleanRows = pr.cleanRooms.map((c) => `<tr><td>${escapeHtml(s.zones[c.zone]!.name)}</td><td class="n">${Number.isFinite(c.cadr) ? f(c.cadr, 0) : "not reachable"}</td><td class="n">${Number.isFinite(c.cadr) ? f(c.cadr / M3H_PER_CFM, 0) : "–"}</td></tr>`).join("");
  const finfSame = sameFinf(fr);
  const finfRows = finfSame ? `<tr><td>Every room (one envelope, so the same everywhere until purifiers run)</td><td class="n">${f(fr.finf[0]!.median, 3)}</td><td class="n">${f(fr.finf[0]!.lo, 3)} – ${f(fr.finf[0]!.hi, 3)}</td></tr>` : s.zones.map((z, i) => `<tr><td>${escapeHtml(z.name)}</td><td class="n">${f(fr.finf[i]!.median, 3)}</td><td class="n">${f(fr.finf[i]!.lo, 3)} – ${f(fr.finf[i]!.hi, 3)}</td></tr>`).join("");
  const charts = s.zones.map((z, i) => {
    const b = (x: { lo: Float64Array; mid: Float64Array; hi: Float64Array }): { lo: number[]; mid: number[]; hi: number[] } => ({ lo: hourly(x.lo, dt), mid: hourly(x.mid, dt), hi: hourly(x.hi, dt) });
    return `<div><h3>${escapeHtml(z.name)}</h3>${timelineSvg(z.name, outdoorH, b(pr.bandsNone[i]!), b(pr.bandsPlan[i]!))}</div>`;
  }).join("");
  const ho = fr.holdout;

  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="${csp}">
<meta name="referrer" content="no-referrer">
<title>Hazekeep — ${escapeHtml(s.name)}</title>
<style>${style}</style></head>
<body><main>
<header><h1>Hazekeep</h1>
<p class="lede">${escapeHtml(s.name)}. Where the smoke goes in this home, and where the purifiers should go.</p>
<div class="kpis">
<div class="kpi"><b>${f(none)}</b><span>µg/m³ breathed, no purifiers</span></div>
<div class="kpi"><b>${f(rule)}</b><span>µg/m³, usual advice</span></div>
<div class="kpi red"><b>${f(plan)}</b><span>µg/m³ with this plan</span></div>
<div class="kpi red"><b>−${f(100 * (1 - plan / none), 0)} %</b><span>smoke breathed</span></div>
</div></header>

<section><h2><b>01</b>The home, hour by hour</h2><div class="body">
<div class="controls"><input id="hour" type="range" min="0" value="0" aria-label="Hour of the smoke episode"><span id="hourlabel"></span>
<button id="mnone" type="button" aria-pressed="false">No purifiers</button><button id="mplan" type="button" aria-pressed="true">With the plan</button></div>
<svg viewBox="-1 -1 ${svgW} ${svgH}" role="img" aria-label="Floor plan coloured by PM2.5">${rooms}</svg>
<div class="legend">${AQI_NAMES.map((n, i) => `<span><i class="c${i}"></i>${escapeHtml(n)}</span>`).join("")}</div>
<p class="note">Room colour is the AQI-equivalent category of the posterior-median PM2.5 in that hour (US EPA 2024 breakpoints).</p>
</div></section>

<section><h2><b>02</b>The plan</h2><div class="body scroll">
<table><thead><tr><th>Unit</th><th>Room</th><th>Day</th><th>Night</th></tr></thead><tbody>${planRows || `<tr><td colspan="4">Buy nothing: nothing fits the limits.</td></tr>`}</tbody></table>
<p>Cost ${f(pr.usage.price, 0)} of ${f(s.limits.budget, 0)} · peak ${f(pr.usage.watts, 0)} W · ${pr.result.proven ? "proven optimal for the search sample" : "best found within the time limit"}.
Judged on ${pr.heldOut.plan.length} posterior draws the search never saw, it beats the usual advice by ${f(pr.vsRule.meanDiff, 2)} µg/m³ (90 %: ${f(pr.vsRule.lo, 2)} to ${f(pr.vsRule.hi, 2)}) in ${f(100 * pr.vsRule.pBetter, 0)} % of them.</p>
<h3>Usual advice, for comparison</h3>
<table><thead><tr><th>Unit</th><th>Room</th><th>Day speed</th><th>Night speed</th></tr></thead><tbody>${ruleRows}</tbody></table>
</div></section>

<section><h2><b>03</b>Every room over the episode</h2><div class="body">
<p class="note">Black: no purifiers. Red: the plan. Bands are 90 % posterior intervals; grey line is outdoors; dashed red is the WHO 24-hour guideline (15 µg/m³).</p>
<div class="rooms">${charts}</div>
</div></section>

<section><h2><b>04</b>A clean-air room</h2><div class="body scroll">
<p>Always-on CADR each room needs so its worst 24-hour mean stays at or below ${f(s.target, 0)} µg/m³ with ${f(100 * s.confidence, 0)} % confidence.</p>
<table><thead><tr><th>Room</th><th>m³/h</th><th>cfm</th></tr></thead><tbody>${cleanRows}</tbody></table>
</div></section>

<section><h2><b>05</b>What the log taught us</h2><div class="body scroll">
<table><thead><tr><th>Parameter</th><th>Median</th><th>90 % interval</th><th>Learned</th><th>R̂</th><th>ESS</th></tr></thead><tbody>${fitRows}</tbody></table>
<h3>Infiltration factor, no purifiers</h3>
<table><thead><tr><th>Room</th><th>Median</th><th>90 % interval</th></tr></thead><tbody>${finfRows}</tbody></table>
${ho ? `<p>Held-out check: ${ho.n} readings the fit never saw; ${f(100 * ho.cover50, 0)} % fell inside the 50 % forecast band and ${f(100 * ho.cover90, 0)} % inside the 90 % band.</p>` : ""}
<p class="note">Model: multi-zone mass balance (Nazaroff 2004), exact matrix-exponential steps, Kalman-filter likelihood, adaptive Metropolis. Not medical advice; masks, leaving the area and official warnings come first.</p>
</div></section>
</main>
<script type="application/json" id="hk-data">${json}</script>
<script>${script}</script>
</body></html>
`;
}
