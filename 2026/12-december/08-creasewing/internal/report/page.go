package report

// pageTmpl is the report. No scripts, no external requests: the CSP
// forbids both, so the file is safe to open from anywhere.
const pageTmpl = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
<title>{{.Name}} · Creasewing</title>
<style>
:root{--paper:#f6f1e7;--card:#fffdf8;--ink:#1f2a3a;--muted:#5d6878;--rule:#e3dccd;--accent:#2952a3;--accent2:#c0572b;--soft:#cdd9f0;--warn:#b23a2a;--ok:#2f7d4f}
@media (prefers-color-scheme:dark){:root{--paper:#14181f;--card:#1b212b;--ink:#e8e4da;--muted:#9aa4b2;--rule:#2b3341;--accent:#7ea6f2;--accent2:#f0965f;--soft:#2a3a5c;--warn:#f08070;--ok:#6cc596}}
*{box-sizing:border-box}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.55 "Iowan Old Style","Palatino Linotype",Georgia,serif;
 background-image:linear-gradient(var(--rule) 1px,transparent 1px),linear-gradient(90deg,var(--rule) 1px,transparent 1px);background-size:28px 28px;background-attachment:fixed}
header{padding:40px 16px 8px;max-width:1040px;margin:auto}
h1{font-size:clamp(28px,5vw,46px);margin:0;letter-spacing:-.5px}
h1 small{display:block;font:600 13px/1.4 system-ui,sans-serif;letter-spacing:2px;text-transform:uppercase;color:var(--accent2);margin-bottom:6px}
.lede{color:var(--muted);max-width:66ch}
main{max-width:1040px;margin:auto;padding:0 16px 48px;display:grid;gap:18px;grid-template-columns:repeat(auto-fit,minmax(min(100%,460px),1fr))}
section{background:var(--card);border:1px solid var(--rule);border-radius:10px;padding:18px 18px 12px;box-shadow:0 1px 0 var(--rule),3px 4px 0 -1px var(--rule)}
section.wide{grid-column:1/-1}
h2{font-size:19px;margin:0 0 4px}
p.cap{margin:0 0 10px;color:var(--muted);font-size:14px}
.tiles{display:grid;gap:10px;grid-template-columns:repeat(auto-fit,minmax(140px,1fr))}
.tile{border-left:3px solid var(--accent);padding:4px 10px}
.tile b{display:block;font:700 22px/1.2 system-ui,sans-serif}
.tile span{font:12px system-ui,sans-serif;color:var(--muted);text-transform:uppercase;letter-spacing:1px}
svg{width:100%;height:auto;display:block;font-family:system-ui,sans-serif}
.grid{stroke:var(--rule);stroke-width:1}.axis{stroke:var(--muted);stroke-width:1.2}
.tick{fill:var(--muted);font-size:12px}.lab{fill:var(--ink);font-size:12px}
.pan{fill:var(--accent);stroke:var(--card);stroke-width:.6}.elev{stroke:var(--accent2);stroke-width:1.2}
.cg{stroke:var(--accent2);stroke-width:2;stroke-dasharray:6 4}.np{stroke:var(--ok);stroke-width:2}
.cg-t{fill:var(--accent2)}.np-t{fill:var(--ok)}
.s1{fill:none;stroke:var(--accent);stroke-width:2.2}.s2{fill:none;stroke:var(--accent2);stroke-width:2;stroke-dasharray:5 3}
.thick{stroke-width:3}.d1{fill:var(--accent)}.ref{fill:none;stroke:var(--muted);stroke-width:1.5;stroke-dasharray:3 3}
.fan{fill:none;stroke:var(--accent);stroke-opacity:.16;stroke-width:1.2}
.bar{fill:var(--accent);fill-opacity:.8}.ci{fill:var(--accent2);fill-opacity:.15}.med{stroke:var(--accent2);stroke-width:2}
.unstable{fill:var(--warn);fill-opacity:.08}.root{stroke:var(--accent2);stroke-width:2.4;fill:none}
table{width:100%;border-collapse:collapse;font:14px system-ui,sans-serif}
td,th{padding:5px 6px;border-bottom:1px solid var(--rule);text-align:right}td:first-child,th:first-child{text-align:left}
.legend{font:13px system-ui,sans-serif;color:var(--muted)}.legend i{display:inline-block;width:18px;height:3px;vertical-align:middle;margin:0 4px 0 10px}
.note{border-left:3px solid var(--warn);padding:4px 10px;margin:6px 0;font-size:14px}
footer{text-align:center;color:var(--muted);font:13px system-ui,sans-serif;padding:0 16px 32px}
.scroll{overflow-x:auto}
</style>
</head>
<body>
<header>
<h1><small>Creasewing flight report</small>{{.Name}}</h1>
<p class="lede">A vortex lattice of {{len .R.Panels}} panels gives the aerodynamics; a longitudinal flight model flies {{.In.Batch.N}} imperfect hand throws.</p>
</header>
<main>
<section class="wide">
<div class="tiles">
<div class="tile"><span>mass</span><b>{{.Mass}}</b></div>
<div class="tile"><span>static margin</span><b>{{.SM}}</b></div>
{{with .In.Trim}}<div class="tile"><span>best glide</span><b>{{f1 .LD}} : 1</b></div>
<div class="tile"><span>glide speed</span><b>{{f1 .V}} m/s</b></div>{{end}}
<div class="tile"><span>median throw</span><b>{{.Median}}</b></div>
<div class="tile"><span>95% CI of median</span><b>{{.CI}}</b></div>
<div class="tile"><span>p10 / p90</span><b>{{.P}}</b></div>
<div class="tile"><span>throws that stall</span><b>{{.Stall}}</b></div>
</div>
{{range .In.Notes}}<p class="note">{{.}}</p>{{end}}
</section>
<section class="wide"><h2>Side view of the throws</h2><p class="cap">The bold line is your nominal throw; the faint ones are throws with human-sized errors in speed, angle, attitude, spin and wind.</p><div class="scroll">{{.Fan}}</div></section>
<section><h2>Planform and lattice</h2><p class="cap">The neutral point must sit behind the centre of gravity for the plane to be stable.</p>{{.Planform}}</section>
<section><h2>Where along the span the lift is</h2><p class="cap">Dots: the lattice. Dashed: an elliptical load with the same lift, the minimum-drag shape. Span efficiency e = {{f2 .R.SpanEff}}.</p>{{.Span}}</section>
<section><h2>Landing distances</h2><p class="cap">Shaded band: the 95% bootstrap interval of the median (orange line).</p>{{.Hist}}</section>
<section><h2>Lift and glide ratio</h2><p class="cap legend"><i style="background:var(--accent)"></i>L/D <i style="background:var(--accent2)"></i>CL, with Polhamus vortex lift and a stall blend.</p>{{.Polar}}</section>
<section><h2>Dynamic modes</h2><p class="cap">Eigenvalues of the glide linearised about trim. Anything in the shaded half grows.</p>{{.SPlane}}
<div class="scroll"><table><tr><th>mode</th><th>period</th><th>damping ζ</th><th>halves in</th></tr>
{{range .In.Modes}}<tr><td>{{.Name}}</td><td>{{if .Period}}{{f1 .Period}} s{{else}}–{{end}}</td><td>{{f2 .Zeta}}</td><td>{{f1 .HalfTime}} s</td></tr>{{end}}
</table></div></section>
<section><h2>Stability derivatives</h2><p class="cap">Per radian, on the main wing's area and mean chord.</p>
<div class="scroll"><table>
<tr><th>quantity</th><th>value</th></tr>
<tr><td>lift slope CLα</td><td>{{f2 .R.CLa}}</td></tr>
<tr><td>pitch stiffness Cmα</td><td>{{f2 .R.Cma}}</td></tr>
<tr><td>elevator lift CLδ</td><td>{{f2 .R.CLd}}</td></tr>
<tr><td>elevator power Cmδ</td><td>{{f2 .R.Cmd}}</td></tr>
<tr><td>pitch damping Cmq</td><td>{{f2 .R.Cmq}}</td></tr>
<tr><td>vortex-lift constant Kv</td><td>{{f2 .M.Kv}}</td></tr>
<tr><td>aspect ratio</td><td>{{f2 .R.AR}}</td></tr>
{{with .In.Trim}}<tr><td>trim angle of attack</td><td>{{deg .Alpha}}</td></tr><tr><td>glide angle</td><td>{{deg .Gamma}}</td></tr>{{end}}
</table></div></section>
</main>
<footer>Made with Creasewing · a model, not a wind tunnel: treat the numbers as a guide for your next fold.</footer>
</body>
</html>
`
