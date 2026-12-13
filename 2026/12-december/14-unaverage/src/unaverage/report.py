"""Terminal tables and charts, and a self-contained Neo-Brutalist HTML report.

The HTML has no scripts at all, inlines its two fonts (Space Grotesk and Space Mono,
SIL Open Font Licence) as data URIs, and carries a Content-Security-Policy that
allows nothing but its own hashed stylesheet and those fonts.  Every piece of text
that came from the case file is HTML-escaped.
"""

from __future__ import annotations

import base64
import hashlib
import html
import math
from importlib import resources

import numpy as np

from .analysis import Analysis, money
from .rules import Audit

BAR_WIDTH = 46


# ------------------------------------------------------------------ terminal
def table(headers: list[str], rows: list[list[str]], right: set[int] | None = None) -> str:
    right = right or set()
    widths = [max(len(h), *(len(r[i]) for r in rows)) if rows else len(h)
              for i, h in enumerate(headers)]

    def fmt(cells: list[str]) -> str:
        return "  ".join(c.rjust(w) if i in right else c.ljust(w)
                         for i, (c, w) in enumerate(zip(cells, widths, strict=False))).rstrip()
    line = "  ".join("-" * w for w in widths)
    return "\n".join([fmt(headers), line] + [fmt(r) for r in rows])


def ribbon_chart(a: Analysis) -> str:
    """One line per fortnight: the band of incomes the evidence allows (░), what was
    declared (|), what averaging assumed (x) and the posterior median (o)."""
    case = a.case
    top = max(float(np.max(a.ribbon[:, 1])), float(np.max(a.averaged)), 1.0)
    if case.declared is not None:
        top = max(top, max(case.declared))
    out = [f"fortnight      0{'':{BAR_WIDTH - 9}}{money(top):>9}   allowed range",
           "               " + "-" * BAR_WIDTH]

    def col(v: float) -> int:
        return max(0, min(BAR_WIDTH - 1, round(v / top * (BAR_WIDTH - 1))))

    for f in range(case.fortnights):
        cells = [" "] * BAR_WIDTH
        lo, hi = a.ribbon[f]
        for c in range(col(lo), col(hi) + 1):
            cells[c] = "░"
        cells[col(a.averaged[f])] = "x"
        if case.declared is not None:
            cells[col(case.declared[f] + case.other_income[f])] = "|"
        if a.posterior is not None:
            c = col(a.posterior.incomes_q[f, 1])
            cells[c] = "@" if cells[c] == "|" else "o"
        start, _ = case.fortnight_days(f)
        out.append(f"{start.isoformat()}  {''.join(cells)}  {money(lo)}-{money(hi)}")
    out.append("░ allowed by the evidence   | declared   x averaging   o posterior median"
               "   @ posterior median at the declared figure")
    return "\n".join(out)


def histogram(values: np.ndarray, marks: dict[str, float], bins: int = 18, width: int = 40) -> str:
    v = values.ravel()
    lo = min(float(v.min()), *[m for m in marks.values() if math.isfinite(m)])
    hi = max(float(v.max()), *[m for m in marks.values() if math.isfinite(m)])
    if hi - lo < 1e-9:
        hi = lo + 1.0
    counts, edges = np.histogram(v, bins=bins, range=(lo, hi))
    peak = max(int(counts.max()), 1)
    lines = []
    for i, cnt in enumerate(counts):
        a, b = edges[i], edges[i + 1]
        tags = [k for k, m in marks.items() if a <= m < b or (i == bins - 1 and m == b)]
        bar = "█" * round(cnt / peak * width)
        lines.append(f"{money(a):>12} {bar:<{width}} {'<- ' + ', '.join(tags) if tags else ''}")
    return "\n".join(lines)


def audit_text(au: Audit) -> str:
    rows = [[money(b["from"]), money(b["to"]), f"{abs(b['taper']):.0%}", f"{b['withholding']:.1%}",
             f"{b['combined']:.1%}"] for b in au.bands]
    txt = table(["from", "to", "benefit taper", "withholding", "combined"], rows, {0, 1, 2, 3, 4})
    txt = f"Payment stops at {money(au.cutoff)} a fortnight.\n\n" + txt
    if au.warnings:
        txt += "\n\nWarnings:\n" + "\n".join(f"  ! {w}" for w in au.warnings)
    return txt


# ------------------------------------------------------------------ HTML
def _font(name: str) -> str:
    data = resources.files("unaverage").joinpath("fonts", name).read_bytes()
    return base64.b64encode(data).decode("ascii")


def _svg_ribbon(a: Analysis) -> str:
    case = a.case
    F = case.fortnights
    W, H, L, R, T, B = 760, 300, 64, 16, 16, 40
    top = max(float(np.max(a.ribbon[:, 1])), float(np.max(a.averaged)), 1.0)
    if case.declared is not None:
        top = max(top, max(case.declared))
    top *= 1.05

    def X(f: float) -> float:
        return L + (W - L - R) * (f + 0.5) / F

    def Yp(v: float) -> float:
        return T + (H - T - B) * (1 - v / top)

    bw = (W - L - R) / F * 0.62
    parts = [f'<svg viewBox="0 0 {W} {H}" role="img" aria-labelledby="rib-t" class="chart">',
             '<title id="rib-t">Income each fortnight: the range the evidence allows, what was '
             'declared and what averaging assumed</title>']
    for k in range(5):
        v = top * k / 4
        y = Yp(v)
        parts.append(f'<line x1="{L}" x2="{W - R}" y1="{y:.1f}" y2="{y:.1f}" stroke="#000" '
                     f'stroke-width="{2 if k == 0 else 0.6}" stroke-dasharray="{"" if k == 0 else "3 4"}"/>')
        parts.append(f'<text x="{L - 6}" y="{y + 4:.1f}" text-anchor="end" class="tick">'
                     f'${v:,.0f}</text>')
    for f in range(F):
        lo, hi = a.ribbon[f]
        y1, y2 = Yp(hi), Yp(lo)
        parts.append(f'<rect x="{X(f) - bw / 2:.1f}" y="{y1:.1f}" width="{bw:.1f}" '
                     f'height="{max(y2 - y1, 1.5):.1f}" fill="#4ecdc4" stroke="#000" stroke-width="1.5"/>')
        if f % max(1, F // 6) == 0:
            d0, _ = case.fortnight_days(f)
            parts.append(f'<text x="{X(f):.1f}" y="{H - B + 18}" text-anchor="middle" class="tick">'
                         f'{d0.strftime("%d %b %y")}</text>')
    pts = " ".join(f"{X(f):.1f},{Yp(v):.1f}" for f, v in enumerate(a.averaged))
    parts.append(f'<polyline points="{pts}" fill="none" stroke="#ff4d4d" stroke-width="3" '
                 'stroke-dasharray="7 5"/>')
    if case.declared is not None:
        for f, v in enumerate(case.declared):
            vv = v + case.other_income[f]
            parts.append(f'<rect x="{X(f) - 4:.1f}" y="{Yp(vv) - 4:.1f}" width="8" height="8" '
                         'fill="#ffde59" stroke="#000" stroke-width="2"/>')
    if a.posterior is not None:
        pts = " ".join(f"{X(f):.1f},{Yp(v):.1f}" for f, v in enumerate(a.posterior.incomes_q[:, 1]))
        parts.append(f'<polyline points="{pts}" fill="none" stroke="#000" stroke-width="2"/>')
    parts.append("</svg>")
    return "".join(parts)


def _svg_hist(a: Analysis) -> str:
    if a.posterior is None:
        return ""
    v = a.posterior.debts.ravel()
    marks = {"lowest possible": a.bounds.low.debt, "highest possible": a.bounds.high.debt,
             "averaging": a.averaged_debt}
    lo = min(float(v.min()), *marks.values())
    hi = max(float(v.max()), *marks.values())
    if hi - lo < 1:
        hi = lo + 1
    pad = 0.04 * (hi - lo)
    lo, hi = lo - pad, hi + pad
    counts, edges = np.histogram(v, bins=40, range=(lo, hi))
    W, H, L, R, T, B = 760, 230, 16, 16, 34, 40
    peak = max(int(counts.max()), 1)

    def X(x: float) -> float:
        return L + (W - L - R) * (x - lo) / (hi - lo)

    parts = [f'<svg viewBox="0 0 {W} {H}" role="img" aria-labelledby="hist-t" class="chart">',
             '<title id="hist-t">Posterior distribution of the debt with the exact limits and '
             'the averaging figure marked</title>']
    parts.append(f'<rect x="{X(a.bounds.low.debt):.1f}" y="{T}" '
                 f'width="{max(X(a.bounds.high.debt) - X(a.bounds.low.debt), 1):.1f}" '
                 f'height="{H - T - B}" fill="#fff3b0"/>')
    for i, c in enumerate(counts):
        h = (H - T - B) * c / peak
        parts.append(f'<rect x="{X(edges[i]):.1f}" y="{H - B - h:.1f}" '
                     f'width="{max(X(edges[i + 1]) - X(edges[i]) - 1, 0.5):.1f}" height="{h:.1f}" '
                     'fill="#000"/>')
    parts.append(f'<line x1="{L}" x2="{W - R}" y1="{H - B}" y2="{H - B}" stroke="#000" stroke-width="3"/>')
    colours = {"lowest possible": "#4ecdc4", "highest possible": "#4ecdc4", "averaging": "#ff4d4d"}
    for k, (name, m) in enumerate(marks.items()):
        x = X(m)
        parts.append(f'<line x1="{x:.1f}" x2="{x:.1f}" y1="{T - 6}" y2="{H - B}" stroke="{colours[name]}" '
                     'stroke-width="4"/>')
        parts.append(f'<text x="{x:.1f}" y="{T - 10}" text-anchor="middle" class="lab">{k + 1}</text>')
    zero = X(0.0)
    if L <= zero <= W - R:
        parts.append(f'<text x="{zero:.1f}" y="{H - B + 20}" text-anchor="middle" class="tick">$0</text>')
    parts.append(f'<text x="{L}" y="{H - 6}" class="tick">{html.escape(money(lo))}</text>')
    parts.append(f'<text x="{W - R}" y="{H - 6}" text-anchor="end" class="tick">'
                 f'{html.escape(money(hi))}</text>')
    parts.append("</svg>")
    sw = {"lowest possible": "t", "highest possible": "t", "averaging": "r"}
    parts.append('<ul class="legend">' + "".join(
        f'<li><span class="sw {sw[name]}"></span>{k + 1}. {html.escape(name)}: '
        f'{html.escape(money(m))}</li>' for k, (name, m) in enumerate(marks.items())) + "</ul>")
    return "".join(parts)


CSS = """
@font-face{font-family:"SG";src:url(data:font/woff2;base64,%(sg4)s) format("woff2");font-weight:400}
@font-face{font-family:"SG";src:url(data:font/woff2;base64,%(sg7)s) format("woff2");font-weight:700}
@font-face{font-family:"SM";src:url(data:font/woff2;base64,%(sm4)s) format("woff2");font-weight:400}
@font-face{font-family:"SM";src:url(data:font/woff2;base64,%(sm7)s) format("woff2");font-weight:700}
:root{--ink:#000;--paper:#fffdf5;--sun:#ffde59;--coral:#ff4d4d;--teal:#4ecdc4;--lime:#a3e635;--lilac:#c4b5fd}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%%}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.5 "SG",system-ui,sans-serif}
main{max-width:1100px;margin:0 auto;padding:24px 16px 64px}
h1{font-size:clamp(2rem,6vw,3.6rem);line-height:1;margin:0 0 8px;letter-spacing:-.03em}
h2{font-size:1.5rem;margin:0 0 12px}
.tag{display:inline-block;background:var(--lime);border:3px solid var(--ink);padding:2px 10px;
 font:700 .8rem "SM",monospace;text-transform:uppercase;box-shadow:3px 3px 0 var(--ink)}
.card{background:#fff;border:3px solid var(--ink);box-shadow:6px 6px 0 var(--ink);padding:18px;
 margin:0 0 24px;min-width:0}
.verdict{background:var(--sun)}
.verdict.impossible{background:var(--coral)}
.verdict.supported{background:var(--lime)}
.verdict h2{font-size:clamp(1.4rem,4vw,2.2rem);line-height:1.1}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:18px;margin:0 0 24px}
.stat{background:#fff;border:3px solid var(--ink);box-shadow:5px 5px 0 var(--ink);padding:14px;min-width:0}
.stat b{display:block;font:700 clamp(1.3rem,3.6vw,1.9rem) "SM",monospace;overflow-wrap:anywhere}
.stat span{font-size:.85rem}
.stat.c1{background:var(--teal)}.stat.c2{background:var(--lilac)}.stat.c3{background:var(--sun)}
.chart{width:100%%;height:auto;display:block;background:#fff}
.tick{font:15px "SM",monospace;fill:#000}
.lab{font:700 16px "SM",monospace;fill:#000}
.legend{display:flex;flex-wrap:wrap;gap:10px 18px;margin:12px 0 0;padding:0;list-style:none;font-size:.9rem}
.sw{display:inline-block;width:14px;height:14px;border:2px solid #000;margin-right:6px;vertical-align:-2px}
.sw.t{background:var(--teal)}.sw.y{background:var(--sun)}.sw.r{background:var(--coral)}.sw.k{background:#000}
.scroll{overflow-x:auto;-webkit-overflow-scrolling:touch}
table{border-collapse:collapse;width:100%%;font:14px "SM",monospace}
th,td{border:2px solid var(--ink);padding:6px 8px;text-align:left;vertical-align:top}
th{background:var(--sun)}
td.n{text-align:right;white-space:nowrap}
.note{font-size:.9rem}
footer{font:12px "SM",monospace;margin-top:32px}
"""


def html_report(a: Analysis) -> str:
    case = a.case
    css = CSS % {"sg4": _font("space-grotesk-latin-400-normal.woff2"),
                 "sg7": _font("space-grotesk-latin-700-normal.woff2"),
                 "sm4": _font("space-mono-latin-400-normal.woff2"),
                 "sm7": _font("space-mono-latin-700-normal.woff2")}
    digest = base64.b64encode(hashlib.sha256(css.encode()).digest()).decode()
    csp = (f"default-src 'none'; style-src 'sha256-{digest}'; font-src data:; img-src data:; "
           "base-uri 'none'; form-action 'none'")
    e = html.escape
    v = a.verdict
    b = a.bounds
    p = a.posterior
    stats = [("c3", money(case.raised_debt) if case.raised_debt is not None else "none",
              "debt raised"),
             ("", money(a.averaged_debt), "what income averaging gives"),
             ("c1", money(b.low.debt),
              "smallest debt any matching history gives (below zero: they were underpaid)"),
             ("c1", money(b.high.debt), "largest debt any matching history gives")]
    if p is not None:
        stats.append(("c2", f"{money(p.q50)}", f"posterior median ({e(p.prior)} prior)"))
        stats.append(("c2", f"{money(p.q05)} to {money(p.q95)}", "90% credible interval"))
        if p.p_raised is not None:
            stats.append(("c3", f"{100 * p.p_raised:.1f}%", "chance the debt is at least the raised amount"))
    stat_html = "".join(f'<div class="stat {c}"><b>{e(val)}</b><span>{e(lab)}</span></div>'
                        for c, val, lab in stats)
    lev_rows = "".join(f"<tr><td>{e(lab)}</td><td class='n'>{val:+.3f}</td></tr>"
                       for lab, val in b.high.leverage[:8])
    lev = (f"<div class='scroll'><table><tr><th>evidence the largest debt leans on</th>"
           f"<th>$ debt per $ of evidence</th></tr>{lev_rows}</table></div>") if lev_rows else \
        "<p>The largest debt does not lean on any single document at the margin.</p>"
    band_rows = "".join(
        f"<tr><td class='n'>{e(money(x['from']))}</td><td class='n'>{e(money(x['to']))}</td>"
        f"<td class='n'>{abs(x['taper']):.0%}</td><td class='n'>{x['withholding']:.1%}</td>"
        f"<td class='n'>{x['combined']:.1%}</td></tr>" for x in a.audit.bands)
    warns = "".join(f"<li>{e(w)}</li>" for w in a.audit.warnings)
    gap_note = ""
    if b.low.debt - b.low.proven > 0.01 or b.high.proven - b.high.debt > 0.01:
        gap_note = (f"<p class='note'>The search stopped at its time limit: the true extremes are "
                    f"proven to lie within {e(money(b.low.proven))} to {e(money(b.low.debt))} and "
                    f"{e(money(b.high.debt))} to {e(money(b.high.proven))}.</p>")
    diag = "" if p is None else (
        f"<p class='note'>{p.debts.shape[0]} chains x "
        f"{p.debts.shape[1]} draws in {p.dims} free dimensions; split R-hat {p.rhat:.3f}, "
        f"effective sample size {p.ess:.0f}.</p>")
    body = f"""<main>
<p class="tag">Unaverage · welfare debt evidence check</p>
<h1>{e(case.name)}</h1>
<p>{case.fortnights} fortnights from {case.start.isoformat()} · income attributed by
<b>{e(case.mode)}</b> rule · {len(case.employers)} employer(s)</p>
<section class="card verdict {e(v.code)}"><h2>{e(v.headline)}</h2><p>{e(v.detail)}</p>{gap_note}</section>
<section class="grid">{stat_html}</section>
<section class="card"><h2>Fortnight by fortnight</h2>{_svg_ribbon(a)}
<ul class="legend"><li><span class="sw t"></span>income the evidence allows</li>
<li><span class="sw y"></span>declared</li><li><span class="sw r"></span>averaging</li>
<li><span class="sw k"></span>posterior median</li></ul></section>
<section class="card"><h2>How likely is each debt?</h2>{_svg_hist(a)}{diag}
<p class="note">The shaded strip is every debt the documents allow. The bars are a Monte
Carlo estimate of how plausible each one is, given a prior about how casual pay arrives and
the person's own fortnightly reports.</p></section>
<section class="card"><h2>Which evidence matters</h2>{lev}</section>
<section class="card"><h2>The rules</h2><p>Payment stops at {e(money(a.audit.cutoff))} a fortnight.</p>
<div class="scroll"><table>
<tr><th>from</th><th>to</th><th>taper</th><th>withholding</th><th>combined</th></tr>
{band_rows}</table></div>{f"<ul>{warns}</ul>" if warns else ""}</section>
<footer>Generated by Unaverage. Not legal advice: an evidence analysis to take to an advocate,
a legal service or a review tribunal.</footer>
</main>"""
    return (f'<!doctype html><html lang="en"><head><meta charset="utf-8">'
            f'<meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<meta http-equiv="Content-Security-Policy" content="{csp}">'
            f'<meta name="referrer" content="no-referrer">'
            f'<title>Unaverage · {e(case.name)}</title><style>{css}</style></head>'
            f'<body>{body}</body></html>')
