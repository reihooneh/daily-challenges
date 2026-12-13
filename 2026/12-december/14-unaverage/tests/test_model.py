import itertools
import math

import numpy as np
import pytest

from unaverage import model
from unaverage.evidence import parse_case
from unaverage.lp import linprog
from unaverage.synth import ILLUSTRATIVE_TEST, ILLUSTRATIVE_WITHHOLDING, synthetic_case


def tiny(fortnights=3, total=1500.0, payslip=None, mode="earned", cycle="weekly", declared=None):
    emp = {"name": "Cafe", "start": "2023-07-03",
           "end": f"2023-07-{2 + 14 * fortnights:02d}" if fortnights <= 2 else "2023-08-13",
           "cycle": cycle, "max_daily_gross": 300.0, "ato_total": total}
    if fortnights == 3:
        emp["end"] = "2023-08-13"
    if payslip:
        emp["payslip"] = [payslip]
    doc = {"case": {"name": "tiny", "start": "2023-07-03", "fortnights": fortnights, "mode": mode},
           "benefit": dict(ILLUSTRATIVE_TEST),
           "withholding": {"brackets": ILLUSTRATIVE_WITHHOLDING},
           "payments": {"declared": declared or [total / fortnights] * fortnights},
           "employer": [emp]}
    return parse_case(doc)


def brute_bounds(case):
    """Exact min/max debt: enumerate which piece of the payment curve each fortnight is
    on; within a choice the debt is linear, so two LPs settle it."""
    poly = model.build_polytope(case)
    t = case.test
    pieces = [(a, b, t.payment(a) - s * a, s) for a, b, s in t.segments()] + [(t.cutoff, 1e7, 0.0, 0.0)]
    lo_best, hi_best = math.inf, -math.inf
    F = case.fortnights
    for choice in itertools.product(range(len(pieces)), repeat=F):
        A_ub = [poly.A_ub] if poly.A_ub.size else []
        b_ub = [poly.b_ub] if poly.b_ub.size else []
        c = np.zeros(poly.nx)
        const = float(sum(case.paid))
        for f, k in enumerate(choice):
            a, b, a0, s = pieces[k]
            A_ub += [poly.Y[f][None, :], -poly.Y[f][None, :]]
            b_ub += [[b - poly.other[f]], [-(a - poly.other[f])]]
            c -= s * poly.Y[f]
            const -= a0 + s * poly.other[f]
        A, bb = np.vstack(A_ub), np.concatenate(b_ub)
        for sign in (1, -1):
            r = linprog(sign * c, A, bb, poly.A_eq, poly.b_eq, poly.upper)
            if r.status == "optimal":
                d = const + c @ r.x
                lo_best, hi_best = min(lo_best, d), max(hi_best, d)
    return lo_best, hi_best


@pytest.mark.parametrize("total,payslip,mode", [
    (1500.0, None, "earned"),
    (900.0, None, "earned"),
    (3000.0, {"period_start": "2023-07-10", "gross": 1200.0}, "earned"),
    (2200.0, None, "apportioned"),
])
def test_bounds_match_brute_force(total, payslip, mode):
    case = tiny(total=total, payslip=payslip, mode=mode)
    b = model.debt_bounds(case)
    lo, hi = brute_bounds(case)
    assert b.low.status == b.high.status == "optimal"
    assert b.low.debt == pytest.approx(lo, abs=0.02)
    assert b.high.debt == pytest.approx(hi, abs=0.02)


def test_two_max_formulations_agree():
    for seed in (3, 8, 13):
        case, _ = synthetic_case(seed, fortnights=10)
        poly = model.build_polytope(case)
        rb = model.ribbon(case, poly)
        a = model._max_debt(case, poly, 20_000, 60, rb[:, 0], rb[:, 1])
        b = model._max_debt_incremental(case, poly, "max", 20_000, 60, rb[:, 1] + 1e-6)
        assert a.debt == pytest.approx(b.debt, abs=0.02)


def test_truth_satisfies_evidence_and_lies_in_bounds():
    for seed in range(20, 26):
        case, truth = synthetic_case(seed, fortnights=13, mode="earned" if seed % 2 else "apportioned")
        b = model.debt_bounds(case)
        assert b.low.proven - 0.01 <= truth.debt <= b.high.proven + 0.01
        assert b.low.proven <= b.low.debt + 1e-9 and b.high.debt <= b.high.proven + 1e-9
        rb = model.ribbon(case)
        assert np.all(rb[:, 0] - 0.01 <= np.array(truth.incomes))
        assert np.all(np.array(truth.incomes) <= rb[:, 1] + 0.01)


def test_witnesses_are_feasible_and_reproduce_their_debt():
    case, _ = synthetic_case(31, fortnights=13)
    poly = model.build_polytope(case)
    b = model.debt_bounds(case, poly)
    for w in (b.low, b.high):
        x = w.x
        assert np.all(x >= -1e-6) and np.all(x <= poly.upper + 1e-6)
        assert np.allclose(poly.A_eq @ x, poly.b_eq, atol=1e-5)
        assert np.all(poly.A_ub @ x <= poly.b_ub + 1e-5)
        assert model.debt_of(case, poly.incomes(x)) == pytest.approx(w.debt, abs=1e-6)


def test_averaging_closed_form():
    case = tiny(total=2100.0)
    ya = model.averaged_incomes(case)
    assert np.allclose(ya, 700.0)
    assert model.debt_of(case, ya) == pytest.approx(
        sum(case.paid) - 3 * case.test.payment(700.0))


def test_apportioned_spreads_each_period_evenly():
    case = tiny(total=2100.0, mode="apportioned", cycle="monthly")
    poly = model.build_polytope(case)
    r = linprog(np.zeros(poly.nx), poly.A_ub, poly.b_ub, poly.A_eq, poly.b_eq, poly.upper)
    x = r.x
    for (e, p) in {(v.emp, v.period) for v in poly.vars}:
        idx = [i for i, v in enumerate(poly.vars) if (v.emp, v.period) == (e, p)]
        per_day = [x[i] / poly.vars[i].days for i in idx]
        assert np.allclose(per_day, per_day[0], atol=1e-6)


def test_contradictory_evidence_gives_an_irreducible_conflict():
    # three weeks of payslips adding to more than the annual total
    doc_case = tiny(total=500.0)
    emp = doc_case.employers[0]
    emp.payslips = {0: 400.0, 1: 400.0}
    poly = model.build_polytope(doc_case)
    with pytest.raises(model.Infeasible) as err:
        model.debt_bounds(doc_case, poly)
    conflict = err.value.conflict
    assert any("ATO" in c for c in conflict)
    assert sum("payslip" in c for c in conflict) == 2
    # dropping any one member makes the rest consistent
    assert len(conflict) == 3


def test_declared_history_has_zero_debt_when_paid_from_it():
    case, truth = synthetic_case(4)
    assert truth.honest
    assert model.debt_of(case, np.array(case.declared)) == pytest.approx(0.0, abs=0.2)
