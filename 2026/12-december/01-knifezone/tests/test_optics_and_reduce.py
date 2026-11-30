import itertools
import math

import numpy as np
import pytest

from knifezone.optics import ideal_readings, normal_intercept, sag, zone_radius
from knifezone.readings import Sheet
from knifezone.reduce import fit_conic, observed_profile, reduce_readings, remove_piston_focus
from knifezone.simulate import Defects, simulate_sheet


def truth_profile(sheet: Sheet, defects: Defects, rho: np.ndarray) -> np.ndarray:
    r = rho * sheet.radius
    t = (sag(r, sheet.roc, defects.true_conic) - sag(r, sheet.roc, sheet.conic)) * 1e6 + defects.error_nm(rho)
    out, _ = remove_piston_focus(rho, t, sheet.obstruction)
    return out


def test_sphere_nulls_everywhere_and_parabola_matches_textbook():
    h = np.linspace(1, 100, 50)
    assert np.allclose(normal_intercept(h, 1600, 0.0), 0.0, atol=1e-12)
    assert np.allclose(normal_intercept(h, 1600, -1.0), h * h / (2 * 1600), rtol=1e-12)
    assert np.allclose(ideal_readings(h, 1600, -1.0, "fixed"), h * h / 1600, rtol=1e-12)


def test_sag_against_direct_formula_for_ellipse():
    h = np.linspace(0, 120, 7)
    r, k = 2000.0, -0.5
    # z solves (1+K) z^2 - 2 R z + h^2 = 0 (smaller root)
    direct = (r - np.sqrt(r * r - (1 + k) * h * h)) / (1 + k)
    assert np.allclose(sag(h, r, k), direct, rtol=1e-12)


def test_zone_radius_splits_area_in_half():
    a, b = 30.0, 50.0
    m = zone_radius(a, b)
    assert math.isclose(m * m - a * a, b * b - m * m)
    with pytest.raises(ValueError):
        zone_radius(5, 5)


def test_conic_outside_its_domain_is_rejected():
    with pytest.raises(ValueError):
        sag(np.array([200.0]), 300.0, 2.0)


@pytest.mark.parametrize(("zones", "limit_nm"), [(6, 10.0), (12, 4.0), (24, 1.5)])
def test_closed_loop_reduction_recovers_true_surface(zones, limit_nm):
    d = Defects(true_conic=-0.8, turned_edge_nm=60, zone_nm=30, zone_width=0.15)
    sheet = simulate_sheet(250, 2000, d, zones=zones, sets=1, noise_mm=0.0)
    red = reduce_readings(sheet)
    assert np.max(np.abs(red.surface_nm - truth_profile(sheet, d, red.rho))) < limit_nm


def test_error_shrinks_as_zones_are_added():
    d = Defects(true_conic=-0.6)
    errs = []
    for zones in (5, 10, 20, 40):
        sheet = simulate_sheet(200, 1600, d, zones=zones, sets=1, noise_mm=0.0)
        red = reduce_readings(sheet)
        errs.append(np.max(np.abs(red.surface_nm - truth_profile(sheet, d, red.rho))))
    assert all(b < a for a, b in itertools.pairwise(errs))


def test_micrometer_zero_does_not_change_the_figure():
    sheet = simulate_sheet(200, 1600, Defects(true_conic=-0.7), zones=8, sets=3, noise_mm=0.01)
    a = reduce_readings(sheet)
    shifted = Sheet(**{**sheet.__dict__, "sets": [[v + 3.21 for v in row] for row in sheet.sets]})
    b = reduce_readings(shifted)
    assert np.allclose(a.surface_nm, b.surface_nm, atol=1e-9)


def test_fixed_and_moving_source_agree():
    d = Defects(true_conic=-0.75, turned_edge_nm=30)
    m = reduce_readings(simulate_sheet(200, 1600, d, zones=8, sets=1, noise_mm=0.0, source="moving"))
    f = reduce_readings(simulate_sheet(200, 1600, d, zones=8, sets=1, noise_mm=0.0, source="fixed"))
    assert np.max(np.abs(m.surface_nm - f.surface_nm)) < 0.5


def test_perfect_paraboloid_reads_perfect():
    sheet = simulate_sheet(300, 2400, Defects(), zones=10, sets=1, noise_mm=0.0)
    red = reduce_readings(sheet)
    assert red.rms < 1e-6 and np.all(np.abs(red.ta_airy) < 1e-3)


def test_conic_fit_is_exact_without_noise():
    for k in (-1.3, -1.0, -0.5, 0.0):
        sheet = simulate_sheet(200, 1500, Defects(true_conic=k), zones=8, sets=1, noise_mm=0.0)
        assert abs(fit_conic(sheet).conic - k) < 1e-6


def test_conic_standard_error_is_honest():
    """About 95% of noisy fits should land within two standard errors of the truth."""
    hits = 0
    trials = 60
    for seed in range(trials):
        sheet = simulate_sheet(200, 1600, Defects(true_conic=-0.9), zones=7, sets=5, noise_mm=0.03, seed=seed)
        fit = fit_conic(sheet)
        hits += abs(fit.conic + 0.9) <= 2 * fit.se
    assert hits / trials >= 0.85


def test_observed_profile_is_linear_and_kills_focus():
    rho = np.linspace(0, 1, 401)
    zr = np.sqrt(np.linspace(0.05, 0.95, 7))
    a = np.exp(-(((rho - 0.5) / 0.2) ** 2)) * 30
    b = 10 * rho**4
    lhs = observed_profile(rho, a + 2 * b, zr, 0.0)
    rhs = observed_profile(rho, a, zr, 0.0) + 2 * observed_profile(rho, b, zr, 0.0)
    assert np.allclose(lhs, rhs, atol=1e-9)
    assert np.max(np.abs(observed_profile(rho, 50 * rho**2 + 7, zr, 0.0))) < 1e-6
