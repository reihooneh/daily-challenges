"""Synthetic test sheets from a mirror whose true shape is known.

Used for the closed-loop checks in the test suite and for trying the tool
without a tester. The readings are computed from the *exact* normal-intercept
geometry of the defective surface (no linearisation), so the reduction's
approximations are tested honestly.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

import numpy as np

from .optics import SOURCE_FACTOR, FloatArray, sag, slope
from .readings import Sheet, StrokeSpec


@dataclass(frozen=True)
class Defects:
    true_conic: float = -1.0
    turned_edge_nm: float = 0.0  # positive: the edge rolls off (low)
    zone_nm: float = 0.0  # a raised (positive) or sunken ring
    zone_at: float = 0.6
    zone_width: float = 0.08
    extra_rho: tuple[float, ...] = ()  # any further height change, sampled (e.g. glass removed by polishing)
    extra_nm: tuple[float, ...] = ()

    def error_nm(self, rho: FloatArray) -> FloatArray:
        edge = np.clip((rho - 0.85) / 0.15, 0.0, None) ** 2
        ring = np.exp(-(((rho - self.zone_at) / self.zone_width) ** 2))
        out = -self.turned_edge_nm * edge + self.zone_nm * ring
        if self.extra_rho:
            out = out + np.interp(rho, self.extra_rho, self.extra_nm)
        return out


def true_surface(sheet: Sheet, defects: Defects) -> Callable[[FloatArray], FloatArray]:
    """Height in mm of the simulated glass at radius h (mm)."""

    def z(h: FloatArray) -> FloatArray:
        return sag(h, sheet.roc, defects.true_conic) + defects.error_nm(h / sheet.radius) * 1e-6

    return z


def exact_readings(sheet: Sheet, defects: Defects, h: FloatArray) -> FloatArray:
    """Knife positions where each zone nulls, from the exact normals of the defective surface."""
    z = true_surface(sheet, defects)
    step = 1e-4 * sheet.radius
    zp = slope(h, sheet.roc, defects.true_conic) + (
        defects.error_nm((h + step) / sheet.radius) - defects.error_nm((h - step) / sheet.radius)
    ) * 1e-6 / (2 * step)
    return SOURCE_FACTOR[sheet.source] * (z(h) + h / zp - sheet.roc)


def simulate_sheet(
    diameter: float,
    roc: float,
    defects: Defects,
    zones: int = 6,
    sets: int = 8,
    noise_mm: float = 0.02,
    source: str = "moving",
    obstruction: float = 0.0,
    seed: int = 1,
    strokes: list[StrokeSpec] | None = None,
) -> Sheet:
    """Build a sheet with Couder zones of equal area and noisy readings with a random micrometer zero."""
    if not 3 <= zones <= 40 or not 1 <= sets <= 200:
        raise ValueError("zones must be 3..40 and sets 1..200")
    if not 0.0 <= noise_mm <= 5.0:
        raise ValueError("noise must be between 0 and 5 mm")
    radius = diameter / 2.0
    inner = max(obstruction * radius, 0.0)
    edges_sq = np.linspace(inner**2, radius**2, zones + 1)  # equal-area zones
    edges = [round(float(e), 2) for e in np.sqrt(edges_sq)]
    sheet = Sheet(
        diameter=diameter, roc=roc, conic=-1.0, source=source, obstruction=obstruction, edges=edges, strokes=strokes or []
    )
    rng = np.random.default_rng(seed)
    clean = exact_readings(sheet, defects, sheet.zone_radii)
    zero = float(rng.uniform(-2.0, 2.0))
    sheet.sets = (
        [list(clean + zero + rng.normal(0.0, noise_mm, size=clean.shape)) for _ in range(sets)]
        if noise_mm > 0
        else [list(clean + zero) for _ in range(sets)]
    )
    sheet.noise = noise_mm
    return sheet
