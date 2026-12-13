import itertools

import numpy as np
import pytest

from unaverage.lp import Simplex, linprog, milp


def brute_lp(c, A_ub, b_ub, A_eq, b_eq, upper):
    """Exact LP optimum by enumerating every vertex of a tiny polytope."""
    n = len(c)
    rows, rhs = [], []
    for a, b in zip(A_ub, b_ub):
        rows.append(a)
        rhs.append(b)
    for i in range(n):
        e = np.zeros(n)
        e[i] = -1
        rows.append(e)
        rhs.append(0.0)
        if np.isfinite(upper[i]):
            e2 = np.zeros(n)
            e2[i] = 1
            rows.append(e2)
            rhs.append(upper[i])
    rows, rhs = np.array(rows), np.array(rhs)
    best = np.inf
    k = n - len(A_eq)
    for idx in itertools.combinations(range(len(rows)), k):
        M = np.vstack([A_eq, rows[list(idx)]]) if len(A_eq) else rows[list(idx)]
        r = np.concatenate([b_eq, rhs[list(idx)]]) if len(A_eq) else rhs[list(idx)]
        if abs(np.linalg.det(M)) < 1e-10:
            continue
        x = np.linalg.solve(M, r)
        if np.all(rows @ x <= rhs + 1e-8) and (not len(A_eq) or np.allclose(A_eq @ x, b_eq, atol=1e-8)):
            best = min(best, float(c @ x))
    return best


def test_against_vertex_enumeration():
    rng = np.random.default_rng(3)
    checked = 0
    for _ in range(250):
        n = int(rng.integers(2, 5))
        mu, me = int(rng.integers(1, 4)), int(rng.integers(0, 2))
        c = rng.normal(size=n)
        A_ub = rng.normal(size=(mu, n))
        b_ub = rng.uniform(0.5, 3, size=mu)
        A_eq = rng.normal(size=(me, n))
        b_eq = A_eq @ rng.uniform(0, 1, size=n)
        up = rng.uniform(0.5, 3, size=n)              # bounded, so never unbounded
        r = linprog(c, A_ub, b_ub, A_eq, b_eq, up)
        best = brute_lp(c, A_ub, b_ub, A_eq, b_eq, up)
        if np.isfinite(best):
            assert r.status == "optimal"
            assert r.obj == pytest.approx(best, abs=1e-7)
            assert np.all(A_ub @ r.x <= b_ub + 1e-7) and np.all(r.x <= up + 1e-9)
            checked += 1
        else:
            assert r.status == "infeasible"
    assert checked > 150


def test_detects_unbounded_and_infeasible():
    assert linprog([-1, 0], [[0, 1]], [1]).status == "unbounded"
    assert linprog([1, 1], [[1, 1]], [-1]).status == "infeasible"
    assert linprog([1], None, None, [[1]], [5], upper=[2]).status == "infeasible"


def test_dual_values_are_sensitivities():
    rng = np.random.default_rng(5)
    done = 0
    for _ in range(80):
        n, mu, me = 4, 3, 1
        c = rng.normal(size=n)
        A_ub, b_ub = rng.normal(size=(mu, n)), rng.uniform(1, 3, size=mu)
        A_eq = rng.uniform(0.2, 1, size=(me, n))
        b_eq = np.array([1.0])
        up = np.full(n, 5.0)
        r = linprog(c, A_ub, b_ub, A_eq, b_eq, up)
        if r.status != "optimal":
            continue
        h = 1e-6
        for i in range(mu):
            bb = b_ub.copy()
            bb[i] += h
            r2 = linprog(c, A_ub, bb, A_eq, b_eq, up)
            bb[i] -= 2 * h
            r3 = linprog(c, A_ub, bb, A_eq, b_eq, up)
            if r2.status == r3.status == "optimal":
                fd_plus, fd_minus = (r2.obj - r.obj) / h, (r.obj - r3.obj) / h
                if abs(fd_plus - fd_minus) < 1e-4:          # nondegenerate here
                    assert r.y_ub[i] == pytest.approx(fd_plus, abs=1e-4)
                    done += 1
        r2 = linprog(c, A_ub, b_ub, A_eq, b_eq + h, up)
        r3 = linprog(c, A_ub, b_ub, A_eq, b_eq - h, up)
        if r2.status == r3.status == "optimal":
            fp, fm = (r2.obj - r.obj) / h, (r.obj - r3.obj) / h
            if abs(fp - fm) < 1e-4:
                assert r.y_eq[0] == pytest.approx(fp, abs=1e-4)
    assert done > 50


def test_warm_resolve_matches_cold_solve():
    rng = np.random.default_rng(9)
    for _ in range(100):
        n, mu = 6, 4
        c = rng.normal(size=n)
        A_ub, b_ub = rng.normal(size=(mu, n)), rng.uniform(1, 4, size=mu)
        up = rng.uniform(1, 3, size=n)
        sx = Simplex(c, A_ub, b_ub, None, None, None, up)
        root = sx.solve()
        assert root.status == "optimal"
        lo2, up2 = np.zeros(n), up.copy()
        j = int(rng.integers(n))
        if rng.random() < 0.5:
            up2[j] = root.x[j] * 0.5
        else:
            lo2[j] = min(up[j], root.x[j] + 0.5)
        warm = sx.resolve(root, lo2, up2)
        cold = linprog(c, A_ub, b_ub, None, None, up2, lower=lo2)
        assert warm.status == cold.status
        if cold.status == "optimal":
            assert warm.obj == pytest.approx(cold.obj, abs=1e-7)


def test_milp_against_enumeration():
    rng = np.random.default_rng(11)
    for _ in range(60):
        n = int(rng.integers(2, 5))
        mu = int(rng.integers(1, 4))
        c = rng.normal(size=n)
        A_ub, b_ub = rng.normal(size=(mu, n)), rng.uniform(1, 5, size=mu)
        up = rng.integers(1, 4, size=n).astype(float)
        integer = rng.random(n) < 0.7
        r = milp(c, A_ub, b_ub, np.zeros((0, n)), [], up, integer)
        best = np.inf
        ranges = [range(int(up[i]) + 1) if integer[i] else [None] for i in range(n)]
        for z in itertools.product(*ranges):
            lo = np.array([0.0 if v is None else v for v in z])
            hi = np.array([up[i] if v is None else v for i, v in enumerate(z)])
            rr = linprog(c, A_ub, b_ub, None, None, hi, lower=lo)
            if rr.status == "optimal":
                best = min(best, rr.obj)
        if np.isfinite(best):
            assert r.status == "optimal"
            assert r.obj == pytest.approx(best, abs=1e-7)
            assert np.allclose(r.x[integer], np.round(r.x[integer]))
        else:
            assert r.status == "infeasible"


def test_rejects_non_finite_data():
    with pytest.raises(ValueError):
        linprog([np.nan, 1.0], [[1, 1]], [1])
    with pytest.raises(ValueError):
        linprog([1.0], [[1.0]], [np.inf])
