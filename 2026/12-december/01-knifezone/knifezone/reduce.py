"""Core engine: turns averaged knife readings into the shape of the glass.

The reduction follows Texereau's zonal method, written out exactly:

1. A zone that nulls ``delta`` mm away from where the target conic would null
   has a slope error ``e'(h) = -delta * z'(h)^2 / h`` (linearised from the
   normal-intercept formula in :mod:`knifezone.optics`).
2. The slope error is interpolated piecewise-linearly between zones (zero at
   the centre, by symmetry) and integrated to a surface profile.
3. The unknown zero of the micrometer only adds a focus term, so piston and
   focus are removed by an area-weighted least-squares fit over the clear
   aperture. What is left is the true figure error; the wavefront error is
   twice it, because light reflects off the surface.

A separate Gauss-Newton fit finds the conic constant the readings actually
describe, with a standard error.
"""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np

from .optics import SOURCE_FACTOR, FloatArray, ideal_readings, normal_intercept, slope
from .readings import Sheet

GRID = 401  # odd, so Simpson's rule applies on the pupil grid


@dataclass
class Reduction:
    rho: FloatArray  # normalised radius, 0..1
    surface_nm: FloatArray  # figure error against the target conic, piston and focus removed
    wavefront: FloatArray  # wavefront error in waves
    zone_rho: FloatArray
    zone_mean: FloatArray  # mm
    zone_se: FloatArray  # mm, standard error of the mean (0 with a single set)
    delta: FloatArray  # mm, reading minus ideal (moving-source equivalent)
    slope_err: FloatArray  # radians of surface slope error at each zone, before focus removal
    rms: float  # waves over the clear aperture
    pv: float  # waves
    ta_airy: FloatArray  # transverse aberration of each zone, in Airy-disc radii
    focus_nm: float  # how much focus (sag at the edge) was removed: tells you the best-fit offset


def zone_statistics(table: FloatArray) -> tuple[FloatArray, FloatArray]:
    """Mean and standard error of each zone's readings across sets."""
    means = table.mean(axis=0)
    if table.shape[0] < 2:
        return means, np.zeros_like(means)
    return means, table.std(axis=0, ddof=1) / math.sqrt(table.shape[0])


def pupil_mask(rho: FloatArray, obstruction: float) -> FloatArray:
    return (rho >= obstruction - 1e-12).astype(np.float64)


def remove_piston_focus(rho: FloatArray, values: FloatArray, obstruction: float) -> tuple[FloatArray, FloatArray]:
    """Area-weighted least-squares removal of a + b*rho^2 over the clear aperture.

    Returns the residual and the fitted coefficients (a, b).
    """
    w = rho * pupil_mask(rho, obstruction)
    basis = np.stack([np.ones_like(rho), rho * rho], axis=1)
    sw = np.sqrt(w)
    coef, *_ = np.linalg.lstsq(basis * sw[:, None], values * sw, rcond=None)
    return values - basis @ coef, coef


def aperture_stats(rho: FloatArray, wave: FloatArray, obstruction: float) -> tuple[float, float]:
    """Area-weighted RMS (about the mean) and peak-to-valley of a wavefront over the clear aperture."""
    mask = pupil_mask(rho, obstruction) > 0
    w = rho[mask]
    v = wave[mask]
    mean = float(np.sum(w * v) / np.sum(w))
    rms = math.sqrt(float(np.sum(w * (v - mean) ** 2) / np.sum(w)))
    return rms, float(v.max() - v.min())


def integrate_slope(r: FloatArray, h: FloatArray, slope_err: FloatArray) -> FloatArray:
    """Integrate a piecewise-linear slope profile (zero at the centre) to a height profile.

    Beyond the outermost zone the slope is extended along the line through the last two
    knots, so a pure focus term (slope proportional to radius) is reproduced exactly.
    """
    knots_h = np.concatenate([[0.0], h])
    knots_s = np.concatenate([[0.0], slope_err])
    edge = float(r[-1])
    if edge > knots_h[-1]:
        grad = (knots_s[-1] - knots_s[-2]) / (knots_h[-1] - knots_h[-2])
        knots_h = np.append(knots_h, edge)
        knots_s = np.append(knots_s, knots_s[-1] + grad * (edge - knots_h[-2]))
    s = np.interp(r, knots_h, knots_s)
    out = np.zeros_like(r)
    out[1:] = np.cumsum(0.5 * (s[1:] + s[:-1]) * np.diff(r))
    return out


def reduce_readings(sheet: Sheet, means: FloatArray | None = None, se: FloatArray | None = None) -> Reduction:
    """Reduce one set of zone means (default: the sheet's averages) to a figure error profile."""
    table = sheet.table
    m, s = zone_statistics(table)
    if means is not None:
        m = np.asarray(means, dtype=np.float64)
        s = np.zeros_like(m) if se is None else np.asarray(se, dtype=np.float64)
    h = sheet.zone_radii
    big_r = sheet.roc
    delta = (m - ideal_readings(h, big_r, sheet.conic, sheet.source)) / SOURCE_FACTOR[sheet.source]
    slope_err = -delta * slope(h, big_r, sheet.conic) ** 2 / h
    rho = np.linspace(0.0, 1.0, GRID)
    r = rho * sheet.radius
    height_mm = integrate_slope(r, h, slope_err)
    surface_nm, coef = remove_piston_focus(rho, height_mm * 1e6, sheet.obstruction)
    wavefront = 2.0 * surface_nm / sheet.wavelength
    rms, pv = aperture_stats(rho, wavefront, sheet.obstruction)
    # transverse aberration: a slope error e' tilts the reflected ray by 2e', landing
    # 2e' * F = e' * R from the axis in the focal plane
    final_slope = np.gradient(surface_nm * 1e-6, r)
    ta_mm = np.interp(h, r, final_slope) * big_r
    airy_mm = 1.2196698912665045 * sheet.wavelength * 1e-6 * (big_r / 2.0) / sheet.diameter
    return Reduction(
        rho=rho,
        surface_nm=surface_nm,
        wavefront=wavefront,
        zone_rho=h / sheet.radius,
        zone_mean=m,
        zone_se=s,
        delta=delta,
        slope_err=slope_err,
        rms=rms,
        pv=pv,
        ta_airy=ta_mm / airy_mm,
        focus_nm=float(coef[1]),
    )


def observed_profile(rho: FloatArray, profile_nm: FloatArray, zone_rho: FloatArray, obstruction: float) -> FloatArray:
    """What a zonal test would report for a height change: sample its slope at the zones, integrate as reduce does.

    The reduction is linear in the zone slopes, so passing a predicted change through this
    operator makes it directly comparable with the difference of two reduced tests.
    """
    grad = np.gradient(profile_nm, rho)
    zone_slope = np.interp(zone_rho, rho, grad)
    height = integrate_slope(rho, zone_rho, zone_slope)
    out, _ = remove_piston_focus(rho, height, obstruction)
    return out


@dataclass
class ConicFit:
    conic: float
    se: float
    offset: float  # mm, the micrometer zero
    chi2_red: float
    iterations: int


def fit_conic(
    sheet: Sheet, means: FloatArray | None = None, se: FloatArray | None = None, start: float | None = None
) -> ConicFit:
    """Gauss-Newton fit of (micrometer offset, conic constant) to the zone readings.

    Model: reading_i = offset + factor * c_K(h_i). Weighted by 1/SE^2 when
    several sets give per-zone scatter, otherwise unweighted with the residual
    variance as the noise estimate.
    """
    h = sheet.zone_radii
    if means is None:
        means, se = zone_statistics(sheet.table)
    m = np.asarray(means, dtype=np.float64)
    factor = SOURCE_FACTOR[sheet.source]
    if se is not None and np.all(np.asarray(se) > 0):
        w = 1.0 / np.asarray(se, dtype=np.float64) ** 2
        weighted = True
    else:
        w = np.ones_like(m)
        weighted = False
    kmax = sheet.roc**2 / float(np.max(h)) ** 2 - 1.0 - 1e-6  # keep (1+K) h^2 < R^2

    def model(k: float) -> FloatArray:
        return factor * normal_intercept(h, sheet.roc, k)

    k = sheet.conic if start is None else start
    k = min(k, kmax)
    offset = float(np.sum(w * (m - model(k))) / np.sum(w))
    it = 0
    for step in range(1, 101):
        it = step
        step_k = 1e-5 * max(1.0, abs(k))
        dk = (model(min(k + step_k, kmax)) - model(k - step_k)) / (min(k + step_k, kmax) - (k - step_k))
        jac = np.stack([np.ones_like(m), dk], axis=1)
        resid = m - (offset + model(k))
        sw = np.sqrt(w)
        delta, *_ = np.linalg.lstsq(jac * sw[:, None], resid * sw, rcond=None)
        offset += float(delta[0])
        k_new = min(k + float(delta[1]), kmax)
        done = abs(k_new - k) < 1e-10 * max(1.0, abs(k)) and abs(delta[0]) < 1e-10
        k = k_new
        if done:
            break
    resid = m - (offset + model(k))
    dof = len(m) - 2
    rss = float(np.sum(w * resid**2))
    chi2_red = rss / dof if dof > 0 else float("nan")
    jac = np.stack([np.ones_like(m), (model(k + 1e-5) - model(k - 1e-5)) / 2e-5], axis=1)
    try:
        cov = np.linalg.inv(jac.T @ (jac * w[:, None]))
    except np.linalg.LinAlgError:
        cov = np.full((2, 2), np.nan)
    scale = chi2_red if not weighted else max(chi2_red, 1.0)
    se_k = math.sqrt(cov[1, 1] * scale) if dof > 0 and math.isfinite(cov[1, 1]) else float("nan")
    return ConicFit(conic=k, se=se_k, offset=offset, chi2_red=chi2_red, iterations=it)
