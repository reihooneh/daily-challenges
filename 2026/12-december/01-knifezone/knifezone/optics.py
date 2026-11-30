"""Conic mirror geometry and what an ideal mirror reads on a Foucault tester.

Every length here is in millimetres. A concave conic of vertex radius ``R`` and
conic constant ``K`` (sphere 0, paraboloid -1) has sag

    z(h) = h^2 / (R * (1 + sqrt(1 - (1 + K) h^2 / R^2)))

and the normal to the surface at height ``h`` meets the axis a distance

    c(h) = z(h) + sqrt(R^2 - (1 + K) h^2) - R

behind the vertex centre of curvature. With a moving-source tester (light
source travelling with the knife) the rays retrace the normals, so a zone nulls
exactly when the knife sits at ``c(h)``. With a fixed source the paraxial
reading doubles (Texereau, *How to Make a Telescope*, ch. 4).
"""

from __future__ import annotations

import math

import numpy as np
from numpy.typing import NDArray

FloatArray = NDArray[np.float64]

SOURCE_FACTOR = {"moving": 1.0, "fixed": 2.0}


def _check_conic(radius: float, conic: float, h: FloatArray) -> None:
    if not (radius > 0 and math.isfinite(radius)):
        raise ValueError("radius of curvature must be a positive finite number")
    if not math.isfinite(conic):
        raise ValueError("conic constant must be finite")
    if np.any((1.0 + conic) * h * h >= radius * radius):
        raise ValueError("zone lies beyond where this conic surface exists")


def sag(h: FloatArray | float, radius: float, conic: float) -> FloatArray:
    """Surface height z(h) of a concave conic measured from its vertex."""
    hh = np.asarray(h, dtype=np.float64)
    _check_conic(radius, conic, hh)
    root = np.sqrt(1.0 - (1.0 + conic) * hh * hh / (radius * radius))
    return hh * hh / (radius * (1.0 + root))


def slope(h: FloatArray | float, radius: float, conic: float) -> FloatArray:
    """dz/dh of the conic: h / sqrt(R^2 - (1 + K) h^2)."""
    hh = np.asarray(h, dtype=np.float64)
    _check_conic(radius, conic, hh)
    return hh / np.sqrt(radius * radius - (1.0 + conic) * hh * hh)


def normal_intercept(h: FloatArray | float, radius: float, conic: float) -> FloatArray:
    """Where the zone's normal crosses the axis, relative to the vertex centre of curvature."""
    hh = np.asarray(h, dtype=np.float64)
    _check_conic(radius, conic, hh)
    return sag(hh, radius, conic) + np.sqrt(radius * radius - (1.0 + conic) * hh * hh) - radius


def ideal_readings(h: FloatArray, radius: float, conic: float, source: str) -> FloatArray:
    """Knife readings a perfect conic would give at zone radii ``h`` (moving or fixed source)."""
    if source not in SOURCE_FACTOR:
        raise ValueError("source must be 'moving' or 'fixed'")
    return SOURCE_FACTOR[source] * normal_intercept(h, radius, conic)


def zone_radius(inner: float, outer: float) -> float:
    """Effective radius of an annular mask zone: the rms radius, which splits its area in half.

    sqrt((a^2 + b^2) / 2) is the radius whose circle divides the annulus into two
    equal areas, the usual choice for Couder-mask reductions.
    """
    if not (0.0 <= inner < outer):
        raise ValueError("zone edges must satisfy 0 <= inner < outer")
    return math.sqrt((inner * inner + outer * outer) / 2.0)


def airy_radius_arcsec(diameter_mm: float, wavelength_nm: float) -> float:
    """Angular radius of the first dark ring, 1.22 lambda / D, in arc seconds."""
    return math.degrees(1.2196698912665045 * wavelength_nm * 1e-6 / diameter_mm) * 3600.0
