"""Image-quality layer: what the measured wavefront does to a star.

For a rotationally symmetric pupil with wavefront error W(rho) (in waves) the
scalar Fraunhofer field in the focal plane is a Hankel transform

    U(v) = integral_eps^1 exp(i 2 pi W(rho)) J0(v rho) rho d rho

with ``v`` the optical coordinate (v = 3.8317 is the first dark ring of the
Airy pattern). The Strehl ratio is |U(0)|^2 divided by the same quantity for
a perfect pupil, maximised over defocus because the eyepiece can always be
refocused (Born & Wolf, *Principles of Optics*, 9.1 and 9.4).

Bessel functions come from the rational approximations of Abramowitz &
Stegun 9.4.1-9.4.6 (absolute error below 1e-7), so no SciPy is needed.
"""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np

from .optics import FloatArray

PUPIL_POINTS = 401
AIRY_ZERO = 3.8317059702075125


def _poly(coeffs: tuple[float, ...], x: FloatArray) -> FloatArray:
    out = np.zeros_like(x)
    for c in reversed(coeffs):
        out = out * x + c
    return out


_J0_SMALL = (1.0, -2.2499997, 1.2656208, -0.3163866, 0.0444479, -0.0039444, 0.0002100)
_J0_F = (0.79788456, -0.00000077, -0.00552740, -0.00009512, 0.00137237, -0.00072805, 0.00014476)
_J0_T = (-0.78539816, -0.04166397, -0.00003954, 0.00262573, -0.00054125, -0.00029333, 0.00013558)
_J1_SMALL = (0.5, -0.56249985, 0.21093573, -0.03954289, 0.00443319, -0.00031761, 0.00001109)
_J1_F = (0.79788456, 0.00000156, 0.01659667, 0.00017105, -0.00249511, 0.00113653, -0.00020033)
_J1_T = (-2.35619449, 0.12499612, 0.00005650, -0.00637879, 0.00074348, 0.00079824, -0.00029166)


def bessel_j0(x: FloatArray | float) -> FloatArray:
    xa = np.abs(np.asarray(x, dtype=np.float64))
    out = np.empty_like(xa)
    small = xa <= 3.0
    t = (xa[small] / 3.0) ** 2
    out[small] = _poly(_J0_SMALL, t)
    big = ~small
    u = 3.0 / xa[big]
    out[big] = _poly(_J0_F, u) * np.cos(xa[big] + _poly(_J0_T, u)) / np.sqrt(xa[big])
    return out


def bessel_j1(x: FloatArray | float) -> FloatArray:
    xs = np.asarray(x, dtype=np.float64)
    xa = np.abs(xs)
    out = np.empty_like(xa)
    small = xa <= 3.0
    t = (xa[small] / 3.0) ** 2
    out[small] = xa[small] * _poly(_J1_SMALL, t)
    big = ~small
    u = 3.0 / xa[big]
    out[big] = _poly(_J1_F, u) * np.cos(xa[big] + _poly(_J1_T, u)) / np.sqrt(xa[big])
    return np.sign(xs) * out


def simpson_weights(n: int, a: float, b: float) -> FloatArray:
    if n < 3 or n % 2 == 0:
        raise ValueError("Simpson's rule needs an odd number of points, at least 3")
    w = np.ones(n)
    w[1:-1:2] = 4.0
    w[2:-1:2] = 2.0
    return w * (b - a) / (3.0 * (n - 1))


@dataclass(frozen=True)
class Pupil:
    rho: FloatArray
    weights: FloatArray  # Simpson weights times rho
    wave: FloatArray  # wavefront error in waves on rho
    obstruction: float

    @property
    def perfect_peak(self) -> float:
        return (1.0 - self.obstruction**2) / 2.0


def make_pupil(rho: FloatArray, wave: FloatArray, obstruction: float = 0.0) -> Pupil:
    """Resample a wavefront onto a Simpson grid spanning only the clear annulus."""
    if not 0.0 <= obstruction < 0.95:
        raise ValueError("obstruction must be between 0 and 0.95")
    if not np.all(np.isfinite(wave)):
        raise ValueError("wavefront contains non-finite values")
    grid = np.linspace(obstruction, 1.0, PUPIL_POINTS)
    w = np.interp(grid, rho, wave)
    return Pupil(grid, simpson_weights(PUPIL_POINTS, obstruction, 1.0) * grid, w, obstruction)


def field(pupil: Pupil, v: FloatArray, defocus: float = 0.0) -> FloatArray:
    phase = np.exp(2j * np.pi * (pupil.wave + defocus * pupil.rho**2))
    kernel = bessel_j0(np.outer(v, pupil.rho))
    return kernel @ (pupil.weights * phase)


def strehl(pupil: Pupil, defocus: float = 0.0) -> float:
    u0 = np.sum(pupil.weights * np.exp(2j * np.pi * (pupil.wave + defocus * pupil.rho**2)))
    return float(abs(u0) ** 2 / pupil.perfect_peak**2)


def best_focus(pupil: Pupil, span: float = 1.0) -> tuple[float, float]:
    """Defocus (waves of rho^2) that maximises the Strehl ratio: coarse scan, then golden section."""
    grid = np.linspace(-span, span, 81)
    vals = [strehl(pupil, a) for a in grid]
    i = int(np.argmax(vals))
    lo = grid[max(i - 1, 0)]
    hi = grid[min(i + 1, len(grid) - 1)]
    g = (math.sqrt(5.0) - 1.0) / 2.0
    c = hi - g * (hi - lo)
    d = lo + g * (hi - lo)
    fc, fd = strehl(pupil, c), strehl(pupil, d)
    while hi - lo > 1e-7:
        if fc > fd:
            hi, d, fd = d, c, fc
            c = hi - g * (hi - lo)
            fc = strehl(pupil, c)
        else:
            lo, c, fc = c, d, fd
            d = lo + g * (hi - lo)
            fd = strehl(pupil, d)
    a = (lo + hi) / 2.0
    return a, strehl(pupil, a)


def marechal(rms_waves: float) -> float:
    """Extended Marechal approximation S ~ exp(-(2 pi sigma)^2) (Mahajan 1983)."""
    return math.exp(-((2.0 * math.pi * rms_waves) ** 2))


@dataclass
class StarImage:
    v: FloatArray
    intensity: FloatArray  # normalised so a perfect pupil peaks at 1
    encircled: FloatArray  # fraction of all light inside radius v
    strehl: float
    defocus: float


def star_image(pupil: Pupil, v_max: float = 30.0, points: int = 1201, defocus: float | None = None) -> StarImage:
    """Radial point-spread function and encircled energy at best (or given) focus."""
    if defocus is None:
        defocus, s = best_focus(pupil)
    else:
        s = strehl(pupil, defocus)
    v = np.linspace(0.0, v_max, points)
    u = field(pupil, v, defocus)
    intensity = np.abs(u) ** 2 / pupil.perfect_peak**2
    integrand = intensity * v * pupil.perfect_peak  # Parseval: total energy = perfect_peak
    ee = np.zeros_like(v)
    ee[1:] = np.cumsum(0.5 * (integrand[1:] + integrand[:-1]) * np.diff(v))
    return StarImage(v=v, intensity=intensity, encircled=ee, strehl=s, defocus=defocus)
