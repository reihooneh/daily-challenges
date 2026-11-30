import itertools
import math

import numpy as np
import pytest

from knifezone.figuring import DEFAULT_STROKES, Planner, brute_force_nnls, footprint, nnls, overlap_area
from knifezone.readings import StrokeSpec
from knifezone.reduce import reduce_readings
from knifezone.simulate import Defects, simulate_sheet
from knifezone.uncertainty import monte_carlo


def test_overlap_area_against_monte_carlo():
    rng = np.random.default_rng(0)
    pts = rng.uniform(-2.5, 2.5, size=(400_000, 2))
    in_unit = np.hypot(pts[:, 0], pts[:, 1]) < 1
    for d, a in ((0.0, 0.5), (0.7, 0.5), (1.2, 0.6), (0.9, 1.0), (2.0, 0.5)):
        in_tool = np.hypot(pts[:, 0] - d, pts[:, 1]) < a
        mc = float(np.mean(in_unit & in_tool)) * 25.0
        assert abs(overlap_area(np.array([d]), a)[0] - mc) < 0.02


@pytest.mark.parametrize("seed", range(8))
def test_nnls_matches_exhaustive_search(seed):
    rng = np.random.default_rng(seed)
    a = np.abs(rng.normal(size=(25, 3)))
    b = a @ rng.uniform(-0.5, 1.5, size=3) + rng.normal(0, 0.05, 25)
    x = nnls(a, b)
    _, best = brute_force_nnls(a, b, 3.0, 61)
    got = float(np.sum((a @ x - b) ** 2))
    assert np.all(x >= 0)
    assert got <= best + 1e-9


def test_nnls_satisfies_kkt_conditions():
    rng = np.random.default_rng(42)
    a = rng.normal(size=(60, 12))
    b = rng.normal(size=60)
    x = nnls(a, b)
    grad = a.T @ (a @ x - b)
    assert np.all(x >= 0)
    assert np.all(grad[x > 0] == pytest.approx(0, abs=1e-8))
    assert np.all(grad[x == 0] >= -1e-8)


def test_nnls_rejects_shape_mismatch():
    with pytest.raises(ValueError):
        nnls(np.ones((3, 2)), np.ones(4))


def test_footprints_are_physical():
    rho = np.linspace(0, 1, 41)
    for spec in DEFAULT_STROKES:
        fp = footprint(spec, rho, n_t=120, n_theta=36)
        assert np.all(fp.removal >= 0) and fp.removal.max() > 0
    ring = footprint(StrokeSpec("r", 0.3, 0.05, 0.7, 0.0), rho, n_t=120, n_theta=36).removal
    assert ring[np.argmin(np.abs(rho - 0.7))] > 5 * ring[0]


def test_tool_hanging_off_the_edge_is_flagged():
    fp = footprint(StrokeSpec("over", 0.4, 0.8, 1.0, 0.0), np.linspace(0, 1, 21), n_t=120, n_theta=36)
    assert fp.tipping > 0.2


def planner_for(sheet):
    red = reduce_readings(sheet)
    return red, Planner(red.rho, sheet.obstruction, sheet.radius, sheet.roc, sheet.wavelength, list(DEFAULT_STROKES), 20.0)


def test_plan_improves_an_undercorrected_mirror():
    sheet = simulate_sheet(200, 1600, Defects(true_conic=-0.6, turned_edge_nm=30), zones=8, sets=4, noise_mm=0.01)
    red, planner = planner_for(sheet)
    plan = planner.plan(red.surface_nm)
    assert plan.strehl_after > plan.strehl_before + 0.2
    assert np.all(plan.minutes >= 0)
    assert plan.rms_after < plan.rms_before


def test_time_penalty_trades_minutes_for_quality():
    sheet = simulate_sheet(200, 1600, Defects(true_conic=-0.6), zones=8, sets=1, noise_mm=0.0)
    red, planner = planner_for(sheet)
    plans = planner.pareto(red.surface_nm, np.logspace(-5, 0, 6))
    totals = [p.total for p in plans]
    assert all(b <= a + 1e-6 for a, b in itertools.pairwise(totals))
    assert plans[0].strehl_after >= plans[-1].strehl_after


def test_calibration_recovers_the_true_rate():
    base = {"true_conic": -0.7, "turned_edge_nm": 40.0}
    before = simulate_sheet(200, 1600, Defects(**base), zones=10, sets=1, noise_mm=0.0)
    red, planner = planner_for(before)
    t = np.zeros(len(DEFAULT_STROKES))
    t[4], t[5], t[6] = 1.0, 4.0, 2.0
    removal = planner.matrix @ t * 0.6
    after = simulate_sheet(
        200, 1600, Defects(**base, extra_rho=tuple(red.rho), extra_nm=tuple(-removal)), zones=10, sets=1, noise_mm=0.0
    )
    k, se = planner.calibrate(red.surface_nm, reduce_readings(after).surface_nm, t, red.zone_rho)
    assert abs(k - 0.6) < 0.03 and se < 0.05


def test_planner_validates_inputs():
    rho = np.linspace(0, 1, 401)
    with pytest.raises(ValueError):
        Planner(rho, 0, 100, 1600, 550, list(DEFAULT_STROKES), 0.0)
    with pytest.raises(ValueError):
        Planner(rho, 0, 100, 1600, 550, [], 20.0)


def test_bootstrap_interval_brackets_the_nominal_answer():
    sheet = simulate_sheet(200, 1600, Defects(true_conic=-0.8), zones=7, sets=8, noise_mm=0.02, seed=4)
    spread = monte_carlo(sheet, samples=120, seed=1)
    nominal = reduce_readings(sheet).rms
    assert spread.rms.low <= nominal <= spread.rms.high
    assert spread.method.startswith("bootstrap")
    again = monte_carlo(sheet, samples=120, seed=1)
    assert again.strehl.median == spread.strehl.median


def test_single_set_falls_back_to_stated_noise():
    sheet = simulate_sheet(200, 1600, Defects(true_conic=-0.8), zones=7, sets=1, noise_mm=0.02)
    spread = monte_carlo(sheet, samples=50)
    assert "Gaussian" in spread.method
    assert spread.strehl.high - spread.strehl.low > 0


def test_monte_carlo_bounds_and_time_budget():
    sheet = simulate_sheet(200, 1600, Defects(), zones=6, sets=4, noise_mm=0.02)
    with pytest.raises(ValueError):
        monte_carlo(sheet, samples=5)
    with pytest.raises(ValueError):
        monte_carlo(sheet, samples=10**6)
    spread = monte_carlo(sheet, samples=5000, budget_s=0.0)
    assert spread.truncated and spread.samples == 10
    assert math.isfinite(spread.pass_probability)
