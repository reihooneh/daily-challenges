import math

import numpy as np
import pytest

from knifezone.diffraction import (
    AIRY_ZERO,
    bessel_j0,
    bessel_j1,
    best_focus,
    make_pupil,
    marechal,
    simpson_weights,
    star_image,
    strehl,
)


def series(order: int, x: float) -> float:
    return sum((-1) ** k * (x / 2) ** (2 * k + order) / (math.factorial(k) * math.factorial(k + order)) for k in range(60))


@pytest.mark.parametrize("x", [0.0, 0.3, 1.0, 2.5, 3.0, 3.01, 4.7, 8.0, 12.5, 20.0])
def test_bessel_against_power_series(x):
    assert abs(bessel_j0(np.array([x]))[0] - series(0, x)) < 2e-7
    assert abs(bessel_j1(np.array([x]))[0] - series(1, x)) < 2e-7
    assert abs(bessel_j1(np.array([-x]))[0] + series(1, x)) < 2e-7


def test_simpson_integrates_cubics_exactly():
    w = simpson_weights(11, 0.0, 2.0)
    x = np.linspace(0.0, 2.0, 11)
    assert math.isclose(float(np.sum(w * x**3)), 4.0, rel_tol=1e-12)
    with pytest.raises(ValueError):
        simpson_weights(10, 0, 1)


def test_perfect_pupil_gives_airy_pattern():
    rho = np.linspace(0, 1, 401)
    img = star_image(make_pupil(rho, np.zeros_like(rho)), defocus=0.0)
    assert math.isclose(img.strehl, 1.0, abs_tol=1e-9)
    for v in (1.0, 2.0, 5.0, 9.0):
        airy = (2 * bessel_j1(np.array([v]))[0] / v) ** 2
        assert abs(np.interp(v, img.v, img.intensity) - airy) < 1e-4
    ee = 1 - bessel_j0(np.array([AIRY_ZERO]))[0] ** 2 - bessel_j1(np.array([AIRY_ZERO]))[0] ** 2
    assert abs(np.interp(AIRY_ZERO, img.v, img.encircled) - ee) < 2e-4


def test_obstructed_perfect_pupil_still_peaks_at_one():
    rho = np.linspace(0, 1, 401)
    assert math.isclose(strehl(make_pupil(rho, np.zeros_like(rho), 0.3)), 1.0, abs_tol=1e-9)


def test_pure_defocus_is_refocused_away():
    rho = np.linspace(0, 1, 401)
    a, s = best_focus(make_pupil(rho, 0.3 * rho**2))
    assert abs(a + 0.3) < 1e-5 and s > 0.999999


def test_strehl_tracks_marechal_for_small_aberration():
    rho = np.linspace(0, 1, 401)
    for amp in (0.02, 0.05, 0.08):
        wave = amp * (6 * rho**4 - 6 * rho**2 + 1)
        _, s = best_focus(make_pupil(rho, wave))
        assert abs(s - marechal(amp / math.sqrt(5))) < 0.01


def test_bad_pupil_is_rejected():
    rho = np.linspace(0, 1, 11)
    with pytest.raises(ValueError):
        make_pupil(rho, np.full(11, np.nan))
    with pytest.raises(ValueError):
        make_pupil(rho, np.zeros(11), 0.99)
