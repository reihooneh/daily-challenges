"""Output layer: terminal charts and tables, and a four-panel SVG test card."""

from __future__ import annotations

import math
import os
import stat
from html import escape

import numpy as np

from .diffraction import StarImage
from .figuring import Plan
from .optics import FloatArray, ideal_readings
from .readings import Sheet
from .reduce import Reduction
from .uncertainty import Spread

MAX_OUTPUT = 2 * 1024 * 1024
BLOCKS = " ▁▂▃▄▅▆▇█"


def cross_section(rho: FloatArray, wave: FloatArray, obstruction: float, width: int = 61, height: int = 11) -> str:
    """The wavefront error drawn across the whole diameter: glass above the line is high, below is low."""
    xs = np.linspace(-1.0, 1.0, width)
    vals = np.interp(np.abs(xs), rho, wave)
    hidden = np.abs(xs) < obstruction
    top = max(float(np.max(np.abs(vals))), 1e-6)
    half = height // 2
    rows = []
    for row in range(half, -half - 1, -1):
        level = row / half * top
        chars = []
        for v, hid in zip(vals, hidden, strict=True):
            if hid:
                chars.append("·" if row == 0 else " ")
            elif row == 0:
                chars.append("─")
            elif (row > 0 and v >= level - top / (2 * half)) or (row < 0 and v <= level + top / (2 * half)):
                chars.append("█")
            else:
                chars.append(" ")
        label = f"{level:+.3f} λ │" if row in (half, 0, -half) else "         │"
        rows.append(label + "".join(chars))
    rows.append("         └" + "edge".ljust(width // 2 - 2) + "centre" + "edge".rjust(width - width // 2 - 4))
    return "\n".join(rows)


def zone_table(sheet: Sheet, red: Reduction, ideal: FloatArray) -> str:
    lines = [" zone   radius   reading ± SE        ideal     Δ (mm)      glass     TA/Airy"]
    shifted = ideal + float(np.mean(red.zone_mean - ideal))
    for i, (h, m, se, ide, s, ta) in enumerate(
        zip(
            red.zone_rho * sheet.radius,
            red.zone_mean,
            red.zone_se,
            shifted,
            np.interp(red.zone_rho, red.rho, red.surface_nm),
            red.ta_airy,
            strict=True,
        ),
        start=1,
    ):
        d = m - ide
        flag = "  ← outside Airy disc" if abs(ta) > 1.0 else ""
        lines.append(f" {i:>4} {h:>7.1f}mm {m:>8.3f} ± {se:<6.3f} {ide:>9.3f} {d:>+9.3f} {s:>+9.1f} nm {ta:>+8.2f}{flag}")
    return "\n".join(lines)


def bar(value: float, top: float, width: int = 30) -> str:
    if top <= 0:
        return ""
    cells = max(0.0, value / top * width)
    full = int(cells)
    frac = int((cells - full) * 8)
    return "█" * full + (BLOCKS[frac] if frac else "")


def histogram(values: FloatArray, lo: float = 0.0, hi: float = 1.0, bins: int = 40) -> str:
    counts, _ = np.histogram(np.clip(values, lo, hi), bins=bins, range=(lo, hi))
    top = max(int(counts.max()), 1)
    return "".join(BLOCKS[round(c / top * 8)] for c in counts)


def plan_table(plan: Plan) -> str:
    top = float(plan.minutes.max()) if plan.minutes.size else 0.0
    lines = []
    for name, t, tip in zip(plan.names, plan.minutes, plan.tipping, strict=True):
        if t < 0.05:
            continue
        warn = f"  (tool tips off the edge {tip:.0%} of each stroke)" if tip > 0 else ""
        lines.append(f"  {name:<10} {t:>6.1f} min  {bar(t, top)}{warn}")
    if not lines:
        lines.append("  no stroke helps: the figure is already as good as these strokes can make it")
    return "\n".join(lines)


def spread_text(spread: Spread) -> str:
    out = [
        f"  {spread.samples} resamples ({spread.method}){' — stopped early at the time budget' if spread.truncated else ''}",
        f"  RMS wavefront   {spread.rms.median:.4f} λ   90% interval {spread.rms.low:.4f} – {spread.rms.high:.4f}",
        f"  Strehl ratio    {spread.strehl.median:.3f}     90% interval {spread.strehl.low:.3f} – {spread.strehl.high:.3f}",
        f"  conic constant  {spread.conic.median:+.3f}    90% interval {spread.conic.low:+.3f} – {spread.conic.high:+.3f}",
        f"  P(Strehl ≥ 0.8) {spread.pass_probability:.0%}",
        f"  Strehl 0 ┤{histogram(spread.raw_strehl)}├ 1",
    ]
    if spread.after is not None and spread.after_pass is not None:
        out.append(
            f"  after the plan  {spread.after.median:.3f}     90% interval {spread.after.low:.3f} – {spread.after.high:.3f}"
            f"   P(≥ 0.8) {spread.after_pass:.0%}"
        )
    return "\n".join(out)


# ----------------------------------------------------------------------------- SVG test card


def _polyline(xs: FloatArray, ys: FloatArray, colour: str, width: float = 2.0, dash: str = "") -> str:
    pts = " ".join(f"{x:.1f},{y:.1f}" for x, y in zip(xs, ys, strict=True))
    d = f' stroke-dasharray="{dash}"' if dash else ""
    return f'<polyline points="{pts}" fill="none" stroke="{colour}" stroke-width="{width}"{d}/>'


class _Panel:
    def __init__(
        self,
        x: float,
        y: float,
        w: float,
        h: float,
        title: str,
        xr: tuple[float, float],
        yr: tuple[float, float],
        right_pad: float = 20.0,
    ):
        self.x, self.y, self.w, self.h = x, y, w, h
        self.right_pad = right_pad
        self.xr = xr
        lo, hi = yr
        if hi - lo < 1e-12:
            lo, hi = lo - 1, hi + 1
        self.yr = (lo, hi)
        self.parts = [
            f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="10" fill="#fbf8f1" stroke="#d8cfbd"/>',
            f'<text x="{x + 16}" y="{y + 26}" class="t">{escape(title)}</text>',
        ]

    def px(self, v: FloatArray) -> FloatArray:
        return self.x + 50 + (np.asarray(v) - self.xr[0]) / (self.xr[1] - self.xr[0]) * (self.w - 50 - self.right_pad)

    def py(self, v: FloatArray) -> FloatArray:
        return self.y + self.h - 34 - (np.asarray(v) - self.yr[0]) / (self.yr[1] - self.yr[0]) * (self.h - 100)

    def axes(self, xlabel: str, ylabel: str) -> None:
        x0, x1 = self.px(np.array(self.xr))
        y0, y1 = self.py(np.array(self.yr))
        self.parts.append(f'<line x1="{x0:.1f}" y1="{y0:.1f}" x2="{x1:.1f}" y2="{y0:.1f}" stroke="#8a7f6c"/>')
        self.parts.append(f'<line x1="{x0:.1f}" y1="{y0:.1f}" x2="{x0:.1f}" y2="{y1:.1f}" stroke="#8a7f6c"/>')
        self.parts.append(
            f'<text x="{(x0 + x1) / 2:.1f}" y="{y0 + 26:.1f}" class="a" text-anchor="middle">{escape(xlabel)}</text>'
        )
        self.parts.append(f'<text x="{x0 - 6:.1f}" y="{y1 + 4:.1f}" class="a" text-anchor="end">{self.yr[1]:.3g}</text>')
        self.parts.append(f'<text x="{x0 - 6:.1f}" y="{y0:.1f}" class="a" text-anchor="end">{self.yr[0]:.3g}</text>')
        self.parts.append(f'<text x="{x0 + 6:.1f}" y="{y1 - 8:.1f}" class="a">{escape(ylabel)}</text>')


def test_card(sheet: Sheet, red: Reduction, ideal: FloatArray, star: StarImage, plan: Plan | None) -> str:
    """A 2 x 2 SVG summary: figure, readings, star image and (if planned) the figuring plan."""
    w, h = 1000, 720
    parts: list[str] = []
    # 1. wavefront across the diameter
    xs = np.concatenate([-red.rho[::-1], red.rho[1:]])
    ws = np.concatenate([red.wavefront[::-1], red.wavefront[1:]])
    top = max(float(np.max(np.abs(ws))), 0.05)
    p = _Panel(20, 20, 470, 330, f"Wavefront error   RMS {red.rms:.3f} λ   P-V {red.pv:.3f} λ", (-1, 1), (-top, top))
    p.axes("position across the mirror (edge to edge)", "waves")
    p.parts.append(_polyline(p.px(np.array([-1, 1])), p.py(np.array([0, 0])), "#b9ae99", 1, "4 4"))
    p.parts.append(_polyline(p.px(xs), p.py(ws), "#a4442b", 2.5))
    parts += p.parts
    # 2. readings against the ideal
    zr = red.zone_rho
    shifted = ideal + float(np.mean(red.zone_mean - ideal))
    lo = float(min(np.min(red.zone_mean - red.zone_se), np.min(shifted)))
    hi = float(max(np.max(red.zone_mean + red.zone_se), np.max(shifted)))
    pad = 0.08 * (hi - lo + 1e-9)
    p = _Panel(510, 20, 470, 330, "Knife readings vs ideal (best offset)", (0, 1), (lo - pad, hi + pad))
    p.axes("zone radius / mirror radius", "mm")
    fine = np.linspace(0.0, 1.0, 101)
    offset = float(np.mean(red.zone_mean - ideal))
    ideal_curve = ideal_readings(fine * sheet.radius, sheet.roc, sheet.conic, sheet.source) + offset
    p.parts.append(_polyline(p.px(fine), p.py(ideal_curve), "#2f6f8f", 2, "6 4"))
    for x, m, s in zip(zr, red.zone_mean, red.zone_se, strict=True):
        cx, cy = float(p.px(x)), float(p.py(m))
        y0, y1 = float(p.py(m - s)), float(p.py(m + s))
        p.parts.append(f'<line x1="{cx:.1f}" y1="{y0:.1f}" x2="{cx:.1f}" y2="{y1:.1f}" stroke="#a4442b"/>')
        p.parts.append(f'<circle cx="{cx:.1f}" cy="{cy:.1f}" r="4.5" fill="#a4442b"/>')
    parts += p.parts
    # 3. star image
    v = star.v
    logi = np.log10(np.maximum(star.intensity, 1e-5))
    p = _Panel(
        20, 370, 470, 330, f"Star image   Strehl {star.strehl:.3f}   (dashed: encircled energy)", (0, float(v[-1])), (-5, 0)
    )
    p.axes("radius (v; first dark ring at 3.83)", "log10 intensity")
    p.parts.append(_polyline(p.px(v), p.py(logi), "#2f6f8f", 2))
    p.parts.append(_polyline(p.px(v), p.py(star.encircled * 5 - 5), "#a4442b", 2, "6 4"))
    parts += p.parts
    # 4. plan
    if plan is not None:
        after = 2 * plan.after_nm / sheet.wavelength
        before = red.wavefront
        topb = max(float(np.max(np.abs(np.concatenate([before, after])))), 0.05)
        p = _Panel(
            510,
            370,
            470,
            330,
            f"Plan: {plan.total:.0f} min   Strehl {plan.strehl_before:.2f} → {plan.strehl_after:.2f}",
            (0, 1),
            (-topb, topb),
            right_pad=150.0,
        )
        p.axes("radius / mirror radius", "waves (grey before, red after)")
        p.parts.append(_polyline(p.px(red.rho), p.py(before), "#b9ae99", 2))
        p.parts.append(_polyline(p.px(red.rho), p.py(after), "#a4442b", 2.5))
        y = 370 + 80
        for name, t in zip(plan.names, plan.minutes, strict=True):
            if t >= 0.05:
                p.parts.append(f'<text x="{980 - 16}" y="{y}" class="a" text-anchor="end">{escape(name)}  {t:.1f} min</text>')
                y += 18
        parts += p.parts
    else:
        parts.append('<text x="745" y="535" class="a" text-anchor="middle">run with --plan to add a figuring plan</text>')
    style = "<style>.t{font:600 15px Georgia,serif;fill:#3b3326}.a{font:12px ui-monospace,Menlo,monospace;fill:#5d5444}</style>"
    title = escape(f"Knifezone test card — {sheet.diameter:g} mm f/{sheet.focal_ratio:.1f}")
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="100%" role="img" aria-label="{title}">'
        f"<title>{title}</title>{style}"
        f'<rect width="{w}" height="{h}" fill="#f3eee3"/>' + "".join(parts) + "</svg>\n"
    )


def write_output(path: str, text: str, suffixes: tuple[str, ...] = (".svg", ".txt")) -> None:
    """Write a report without following symlinks or clobbering anything that is not a regular file."""
    if not path.lower().endswith(suffixes):
        raise ValueError(f"output file must end in one of {', '.join(suffixes)}")
    data = text.encode("utf-8")
    if len(data) > MAX_OUTPUT:
        raise ValueError("output is unexpectedly large")
    parent = os.path.dirname(os.path.abspath(path))
    if not os.path.isdir(parent):
        raise ValueError("the output folder does not exist")
    try:
        info = os.lstat(path)
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("refusing to overwrite something that is not a regular file")
    except FileNotFoundError:
        pass
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags, 0o644)
    try:
        os.write(fd, data)
    finally:
        os.close(fd)


def fmt_float(value: float) -> str:
    return "n/a" if not math.isfinite(value) else f"{value:.4g}"
