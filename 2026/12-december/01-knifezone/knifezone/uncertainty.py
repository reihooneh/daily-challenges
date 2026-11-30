"""Analysis layer: how sure can you be about a mirror read through a knife edge?

Foucault readings scatter by a few hundredths of a millimetre, and that
scatter is magnified into the figure. With three or more reading sets the
sets themselves are resampled (a nonparametric bootstrap, Efron & Tibshirani
1993); with fewer, each zone mean is perturbed by the tester noise stated on
the sheet. Every resample is reduced, focused and judged again, giving
intervals for RMS, Strehl and the conic constant -- and, when a figuring plan
is supplied, for how good the mirror will be *after* the plan.
"""

from __future__ import annotations

import math
import time
from dataclasses import dataclass, field

import numpy as np

from .diffraction import best_focus, make_pupil
from .figuring import Planner
from .optics import FloatArray
from .readings import Sheet
from .reduce import fit_conic, reduce_readings, zone_statistics

MAX_SAMPLES = 5000
DEFAULT_NOISE_MM = 0.02


@dataclass
class Interval:
    low: float
    median: float
    high: float

    @classmethod
    def of(cls, values: FloatArray, level: float = 0.90) -> Interval:
        tail = (1.0 - level) / 2.0 * 100.0
        lo, mid, hi = np.percentile(values, [tail, 50.0, 100.0 - tail])
        return cls(float(lo), float(mid), float(hi))


@dataclass
class Spread:
    method: str
    samples: int
    rms: Interval
    strehl: Interval
    conic: Interval
    pass_probability: float  # chance the Strehl ratio is at least 0.8 (the Marechal "diffraction-limited" line)
    after: Interval | None = None
    after_pass: float | None = None
    truncated: bool = False
    raw_strehl: FloatArray = field(default_factory=lambda: np.zeros(0))


def resample_means(sheet: Sheet, rng: np.random.Generator) -> tuple[FloatArray, FloatArray | None, str]:
    """One resampled set of zone means (and their standard errors when the sets allow it)."""
    table = sheet.table
    if table.shape[0] >= 3:
        rows = rng.integers(0, table.shape[0], size=table.shape[0])
        means, se = zone_statistics(table[rows])
        return means, (se if np.all(se > 0) else None), "bootstrap over reading sets"
    noise = sheet.noise or DEFAULT_NOISE_MM
    means, _ = zone_statistics(table)
    sd = noise / math.sqrt(table.shape[0])
    return means + rng.normal(0.0, sd, size=means.shape), None, f"Gaussian tester noise {noise:g} mm"


def monte_carlo(
    sheet: Sheet,
    samples: int = 400,
    seed: int = 7,
    planner: Planner | None = None,
    minutes: FloatArray | None = None,
    budget_s: float = 30.0,
) -> Spread:
    """Propagate reading scatter through the reduction (and optionally a plan) by resampling."""
    if not 10 <= samples <= MAX_SAMPLES:
        raise ValueError(f"samples must be between 10 and {MAX_SAMPLES}")
    rng = np.random.default_rng(seed)
    rms, strehl, conic, after = [], [], [], []
    method = ""
    start = time.monotonic()
    truncated = False
    for i in range(samples):
        if i >= 10 and time.monotonic() - start > budget_s:
            truncated = True
            break
        means, se, method = resample_means(sheet, rng)
        red = reduce_readings(sheet, means)
        _, s = best_focus(make_pupil(red.rho, red.wavefront, sheet.obstruction))
        rms.append(red.rms)
        strehl.append(s)
        conic.append(fit_conic(sheet, means, se).conic)
        if planner is not None and minutes is not None:
            after.append(planner.plan(red.surface_nm, minutes=minutes).strehl_after)
    s_arr = np.array(strehl)
    spread = Spread(
        method=method,
        samples=len(strehl),
        rms=Interval.of(np.array(rms)),
        strehl=Interval.of(s_arr),
        conic=Interval.of(np.array(conic)),
        pass_probability=float(np.mean(s_arr >= 0.8)),
        truncated=truncated,
        raw_strehl=s_arr,
    )
    if after:
        a_arr = np.array(after)
        spread.after = Interval.of(a_arr)
        spread.after_pass = float(np.mean(a_arr >= 0.8))
    return spread
