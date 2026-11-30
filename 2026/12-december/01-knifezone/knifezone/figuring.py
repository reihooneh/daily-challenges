"""Optimiser: which polishing strokes, for how many minutes, bring the figure in.

Removal model -- Preston's equation (Preston 1927): glass comes off at a rate
proportional to pressure times relative speed, dz/dt = k p v. A stroke moves a
tool disc back and forth (optionally wandering sideways) while the mirror is
turned, so averaging over the turn gives a removal *footprint* that depends
only on radius. Pressure is the tool's load spread over the area actually in
contact (circle-circle overlap), so overhanging strokes bite harder at the
edge -- the classic reason long strokes turn edges down.

Plan -- with footprints B_j (nm per minute) and the measured error e (nm),
choose minutes t_j >= 0 to minimise the area-weighted

    || e - B t - c0 - c1 rho^2 ||^2 + mu ||t||^2

where piston c0 and focus c1 are free (a slightly different radius of
curvature costs nothing). Piston and focus are projected out exactly and the
bound-constrained problem is solved by the Lawson-Hanson active-set NNLS
algorithm (Lawson & Hanson, *Solving Least Squares Problems*, 1974, ch. 23),
the same dwell-time formulation used in computer-controlled optical surfacing
(Jones 1977, Applied Optics 16(1)).
"""

from __future__ import annotations

import itertools
import math
from dataclasses import dataclass

import numpy as np

from .diffraction import best_focus, make_pupil
from .optics import FloatArray
from .readings import StrokeSpec
from .reduce import aperture_stats, observed_profile, pupil_mask, remove_piston_focus

DEFAULT_STROKES = (
    StrokeSpec("cot", 1.0, 1 / 3, 0.0, 0.0),
    StrokeSpec("short", 1.0, 0.15, 0.0, 0.0),
    StrokeSpec("long", 1.0, 0.5, 0.0, 0.0),
    StrokeSpec("w-stroke", 1.0, 0.4, 0.0, 0.3),
    StrokeSpec("sub@0.00", 0.4, 0.15, 0.0, 0.05),
    StrokeSpec("sub@0.35", 0.4, 0.12, 0.35, 0.05),
    StrokeSpec("sub@0.55", 0.4, 0.12, 0.55, 0.05),
    StrokeSpec("sub@0.75", 0.4, 0.12, 0.75, 0.05),
    StrokeSpec("sub@0.90", 0.4, 0.10, 0.90, 0.04),
)
REFERENCE = DEFAULT_STROKES[0]
MIN_CONTACT = 0.3  # fraction of the tool that must stay on the glass, or it tips
SPIN = 0.5  # relative turning of tool against mirror, radians per stroke period per unit radius


def overlap_area(d: FloatArray, a: float) -> FloatArray:
    """Area shared by a unit disc and a disc of radius ``a`` whose centres are ``d`` apart."""
    d = np.asarray(d, dtype=np.float64)
    out = np.zeros_like(d)
    inside = d <= abs(1.0 - a)
    out[inside] = math.pi * min(a, 1.0) ** 2
    part = (~inside) & (d < 1.0 + a)
    dp = np.maximum(d[part], 1e-12)
    c1 = np.clip((dp * dp + 1.0 - a * a) / (2.0 * dp), -1.0, 1.0)
    c2 = np.clip((dp * dp + a * a - 1.0) / (2.0 * dp * a), -1.0, 1.0)
    tri = 0.5 * np.sqrt(np.clip((-dp + 1 + a) * (dp + 1 - a) * (dp - 1 + a) * (dp + 1 + a), 0.0, None))
    out[part] = np.arccos(c1) + a * a * np.arccos(c2) - tri
    return out


@dataclass
class Footprint:
    spec: StrokeSpec
    removal: FloatArray  # relative removal on the footprint grid (unscaled)
    tipping: float  # fraction of the stroke cycle where the tool would tip off the edge


def footprint(spec: StrokeSpec, rho: FloatArray, n_t: int = 240, n_theta: int = 72) -> Footprint:
    """Azimuthally averaged Preston removal for one stroke, before rate calibration."""
    t = (np.arange(n_t) + 0.5) / n_t
    k = 13.0  # back-and-forth strokes per sideways wander
    cx = spec.length * np.sin(2 * np.pi * k * t)
    cy = spec.offset + spec.sweep * np.sin(2 * np.pi * t)
    vx = 2 * np.pi * k * spec.length * np.cos(2 * np.pi * k * t)
    vy = 2 * np.pi * spec.sweep * np.cos(2 * np.pi * t)
    v_stroke = np.hypot(vx, vy)
    contact = overlap_area(np.hypot(cx, cy), spec.tool)
    full = math.pi * min(spec.tool, 1.0) ** 2
    on = contact >= MIN_CONTACT * full
    pressure = np.where(on, 1.0 / np.maximum(contact, 1e-12), 0.0)
    theta = (np.arange(n_theta) + 0.5) * 2 * np.pi / n_theta
    px = rho[:, None, None] * np.cos(theta)[None, :, None]
    py = rho[:, None, None] * np.sin(theta)[None, :, None]
    dx = px - cx[None, None, :]
    dy = py - cy[None, None, :]
    dist = np.hypot(dx, dy)
    inside = dist < spec.tool
    speed = v_stroke[None, None, :] + SPIN * dist
    rate = np.where(inside, pressure[None, None, :] * speed, 0.0)
    return Footprint(spec, rate.mean(axis=(1, 2)), float(1.0 - on.mean()))


def footprint_matrix(strokes: list[StrokeSpec], rho: FloatArray, rate_nm_min: float) -> tuple[FloatArray, list[float]]:
    """Footprints in nm per minute on ``rho``, scaled so the reference stroke removes ``rate_nm_min`` on average."""
    coarse = np.linspace(0.0, 1.0, 101)
    ref = footprint(REFERENCE, coarse)
    ref_mean = float(np.sum(ref.removal * coarse) / np.sum(coarse))
    cols, tips = [], []
    for spec in strokes:
        fp = ref if spec == REFERENCE else footprint(spec, coarse)
        cols.append(np.interp(rho, coarse, fp.removal) * rate_nm_min / ref_mean)
        tips.append(fp.tipping)
    return np.stack(cols, axis=1), tips


def nnls(a: FloatArray, b: FloatArray, max_iter: int | None = None) -> FloatArray:
    """Lawson-Hanson active-set solver for min ||A x - b|| subject to x >= 0."""
    m, n = a.shape
    if b.shape != (m,):
        raise ValueError("shape mismatch between A and b")
    max_iter = max_iter or 30 * n + 50
    passive = np.zeros(n, dtype=bool)
    x = np.zeros(n)
    tol = 10 * np.finfo(float).eps * float(np.linalg.norm(a, 1)) * max(m, n)
    grad = a.T @ (b - a @ x)
    it = 0
    while (~passive).any() and float(np.max(np.where(passive, -np.inf, grad))) > tol:
        j = int(np.argmax(np.where(passive, -np.inf, grad)))
        passive[j] = True
        while True:
            it += 1
            if it > max_iter:
                raise RuntimeError("NNLS did not converge")
            s = np.zeros(n)
            s[passive], *_ = np.linalg.lstsq(a[:, passive], b, rcond=None)
            if np.all(s[passive] > tol):
                x = s
                break
            bad = passive & (s <= tol)
            alpha = float(np.min(x[bad] / (x[bad] - s[bad])))
            x = x + alpha * (s - x)
            passive &= x > tol
            x[~passive] = 0.0
        grad = a.T @ (b - a @ x)
    return x


def brute_force_nnls(a: FloatArray, b: FloatArray, upper: float, steps: int) -> tuple[FloatArray, float]:
    """Exhaustive grid search over x in [0, upper]^n -- the reference the tests check NNLS against."""
    grid = np.linspace(0.0, upper, steps)
    best, best_x = math.inf, np.zeros(a.shape[1])
    for combo in itertools.product(grid, repeat=a.shape[1]):
        x = np.array(combo)
        val = float(np.sum((a @ x - b) ** 2))
        if val < best:
            best, best_x = val, x
    return best_x, best


@dataclass
class Plan:
    names: list[str]
    minutes: FloatArray
    tipping: list[float]
    after_nm: FloatArray  # predicted figure error after the strokes
    rms_before: float
    rms_after: float
    strehl_before: float
    strehl_after: float
    roc_change_mm: float  # how the radius of curvature shifts (focus the plan lets go)
    removal_nm: FloatArray  # total glass removed at each radius

    @property
    def total(self) -> float:
        return float(self.minutes.sum())


class Planner:
    """Holds the footprints for one mirror so many plans (Pareto sweep, Monte Carlo) reuse them."""

    def __init__(
        self,
        rho: FloatArray,
        obstruction: float,
        radius_mm: float,
        roc_mm: float,
        wavelength: float,
        strokes: list[StrokeSpec],
        rate_nm_min: float,
        centre_weight: float = 0.25,
    ) -> None:
        if not 0.1 <= rate_nm_min <= 1000.0:
            raise ValueError("removal rate must be between 0.1 and 1000 nm per minute")
        if not 0.0 <= centre_weight <= 1.0:
            raise ValueError("centre weight must be between 0 and 1")
        if not strokes:
            raise ValueError("at least one stroke is needed")
        self.rho = rho
        self.obstruction = obstruction
        self.radius = radius_mm
        self.roc = roc_mm
        self.wavelength = wavelength
        self.strokes = strokes
        self.matrix, self.tipping = footprint_matrix(strokes, rho, rate_nm_min)
        # area weighting, with a floor so the plan cannot dig a central hole the area weight would barely see
        w = np.maximum(rho, centre_weight) * pupil_mask(rho, obstruction)
        self.sw = np.sqrt(w)
        free = np.stack([np.ones_like(rho), rho * rho], axis=1) * self.sw[:, None]
        q, _ = np.linalg.qr(free)
        self.q = q
        self.a = self._project(self.matrix * self.sw[:, None])

    def _project(self, m: FloatArray) -> FloatArray:
        return m - self.q @ (self.q.T @ m)

    def _quality(self, surface_nm: FloatArray) -> tuple[float, float]:
        wave = 2.0 * surface_nm / self.wavelength
        rms, _ = aperture_stats(self.rho, wave, self.obstruction)
        _, s = best_focus(make_pupil(self.rho, wave, self.obstruction))
        return rms, s

    def solve_minutes(self, error_nm: FloatArray, mu: float = 0.0) -> FloatArray:
        b = self._project(error_nm * self.sw)
        a = self.a
        if mu > 0:
            scale = float(np.sum(a * a)) / a.shape[1]
            a = np.vstack([a, math.sqrt(mu * scale) * np.eye(a.shape[1])])
            b = np.concatenate([b, np.zeros(a.shape[1])])
        return nnls(a, b)

    def plan(self, error_nm: FloatArray, mu: float = 0.0, minutes: FloatArray | None = None) -> Plan:
        t = self.solve_minutes(error_nm, mu) if minutes is None else np.asarray(minutes, dtype=np.float64)
        removal = self.matrix @ t
        after, coef = remove_piston_focus(self.rho, error_nm - removal, self.obstruction)
        rms_b, s_b = self._quality(error_nm)
        rms_a, s_a = self._quality(after)
        # focus coefficient c1 is the sag change at the edge (nm); sag = h^2 / 2R so dR = -2 R^2 dsag / h^2
        d_roc = -2.0 * self.roc**2 * (-coef[1] * 1e-6) / self.radius**2
        return Plan([s.name for s in self.strokes], t, self.tipping, after, rms_b, rms_a, s_b, s_a, d_roc, removal)

    def pareto(self, error_nm: FloatArray, mus: FloatArray) -> list[Plan]:
        return [self.plan(error_nm, float(mu)) for mu in mus]

    def calibrate(
        self, before_nm: FloatArray, after_nm: FloatArray, minutes: FloatArray, zone_rho: FloatArray
    ) -> tuple[float, float]:
        """Least-squares scale k so that before - after ~ k * (B t) + piston + focus; returns (k, standard error).

        The predicted removal is first passed through the zonal measurement (observed_profile),
        so detail the zones cannot see -- a dip inside the first zone, say -- does not bias k.
        """
        zones = len(zone_rho)
        seen = observed_profile(self.rho, self.matrix @ minutes, zone_rho, self.obstruction)
        pred = self._project(seen * self.sw)
        obs = self._project((before_nm - after_nm) * self.sw)
        denom = float(pred @ pred)
        if denom <= 0:
            raise ValueError("those strokes remove nothing measurable")
        k = float(pred @ obs) / denom
        resid = obs - k * pred
        dof = max(zones - 3, 1)
        # the grid oversamples the zones, so scale the residual variance to the zone count
        sigma2 = float(resid @ resid) / dof
        return k, math.sqrt(sigma2 / denom)
