"""Benchmark: timings for every stage, plus accuracy against reference answers."""

from __future__ import annotations

import time
from collections.abc import Callable

import numpy as np

from .diffraction import bessel_j0, bessel_j1, best_focus, make_pupil, marechal, star_image
from .figuring import DEFAULT_STROKES, Planner, brute_force_nnls, nnls
from .optics import sag
from .reduce import fit_conic, reduce_readings, remove_piston_focus
from .simulate import Defects, simulate_sheet
from .uncertainty import monte_carlo


def _time(fn: Callable[[], object], repeat: int) -> float:
    start = time.perf_counter()
    for _ in range(repeat):
        fn()
    return (time.perf_counter() - start) / repeat * 1000.0


def run_bench(samples: int = 200) -> str:
    lines = ["Accuracy against reference answers", ""]
    # 1. closed loop: simulate a known mirror, reduce it, compare with the truth
    defects = Defects(true_conic=-0.85, turned_edge_nm=50.0, zone_nm=30.0, zone_width=0.15)
    lines.append("  reduction vs true surface (exact ray geometry, no noise):")
    for zones in (6, 10, 20, 40):
        sheet = simulate_sheet(250, 2500, defects, zones=zones, sets=1, noise_mm=0.0)
        red = reduce_readings(sheet)
        r = red.rho * sheet.radius
        truth = (sag(r, sheet.roc, defects.true_conic) - sag(r, sheet.roc, -1.0)) * 1e6 + defects.error_nm(red.rho)
        truth, _ = remove_piston_focus(red.rho, truth, 0.0)
        err = float(np.max(np.abs(red.surface_nm - truth)))
        lines.append(
            f"    {zones:>2} zones: worst height error {err:6.2f} nm (λ/{550 / max(err, 1e-9) / 2:.0f} on the wavefront)"
        )
    fit = fit_conic(simulate_sheet(250, 2500, Defects(true_conic=-0.85), zones=10, sets=1, noise_mm=0.0))
    lines.append(f"  conic fit on a pure K = -0.85 mirror: {fit.conic:+.6f}")
    # 2. diffraction against closed forms
    perfect = star_image(make_pupil(np.linspace(0, 1, 401), np.zeros(401)), defocus=0.0)
    for v in (3.8317059702, 7.0155866698):
        exact = 1.0 - float(bessel_j0(np.array([v]))[0] ** 2 + bessel_j1(np.array([v]))[0] ** 2)
        got = float(np.interp(v, perfect.v, perfect.encircled))
        lines.append(f"  encircled energy of a perfect pupil at v={v:.3f}: {got:.5f} (closed form {exact:.5f})")
    rho = np.linspace(0, 1, 401)
    for amp in (0.05, 0.1, 0.2):
        wave = amp * (6 * rho**4 - 6 * rho**2 + 1)  # Zernike primary spherical, rms = amp / sqrt(5)
        _, s = best_focus(make_pupil(rho, wave))
        lines.append(f"  Strehl, primary spherical rms {amp / 5**0.5:.4f} λ: {s:.4f} (Maréchal {marechal(amp / 5**0.5):.4f})")
    # 3. NNLS against exhaustive search
    rng = np.random.default_rng(3)
    a = np.abs(rng.normal(size=(30, 3)))
    b = a @ np.array([0.7, 0.0, 1.3]) + rng.normal(0, 0.05, 30)
    x = nnls(a, b)
    bx, bv = brute_force_nnls(a, b, 2.0, 81)
    lines.append(f"  NNLS objective {float(np.sum((a @ x - b) ** 2)):.6f} vs best on an 81^3 grid {bv:.6f}")
    lines += ["", "Timings (this machine)", ""]
    sheet = simulate_sheet(200, 1600, defects, zones=8, sets=10, noise_mm=0.02)
    red = reduce_readings(sheet)
    pupil = make_pupil(red.rho, red.wavefront)
    lines.append(f"  reduce one sheet            {_time(lambda: reduce_readings(sheet), 50):8.2f} ms")
    lines.append(f"  fit conic                   {_time(lambda: fit_conic(sheet), 50):8.2f} ms")
    lines.append(f"  Strehl at best focus        {_time(lambda: best_focus(pupil), 20):8.2f} ms")
    lines.append(f"  star image (1201 radii)     {_time(lambda: star_image(pupil), 5):8.2f} ms")
    t0 = time.perf_counter()
    planner = Planner(red.rho, 0.0, 100.0, 1600.0, 550.0, list(DEFAULT_STROKES), 20.0)
    lines.append(f"  9 stroke footprints         {(time.perf_counter() - t0) * 1000:8.2f} ms")
    lines.append(f"  NNLS plan (+ quality)       {_time(lambda: planner.plan(red.surface_nm), 10):8.2f} ms")
    lines.append(f"  brute force, 3 strokes      {_time(lambda: brute_force_nnls(a, b, 2.0, 41), 1):8.2f} ms (41^3 grid)")
    t0 = time.perf_counter()
    monte_carlo(sheet, samples=samples, seed=1)
    lines.append(f"  bootstrap, {samples} resamples    {(time.perf_counter() - t0) * 1000:8.1f} ms")
    del bx, x
    return "\n".join(lines)
