"""The evidence polytope and exact debt bounds.

Unknowns: ``x[v]`` = gross pay earned in one pay period of one employer *on days that
fall in one benefit fortnight*.  Every piece of evidence is a linear constraint on
these unknowns:

* the tax office's annual total for an employer fixes the sum of that employer's x;
* a payslip fixes the sum of one pay period's x;
* a net bank deposit, run backwards through the withholding schedule, confines the
  pay period's gross to an interval;
* nobody earns more in a day than ``max_daily_gross`` (an upper bound per x);
* under the 'apportioned' attribution rule, a pay period's pay is spread evenly over
  its days (linear equalities between the pieces).

The set of incomes consistent with the evidence is therefore a polytope, and the
debt ``D(y) = sum_f paid_f - p(y_f)`` is a piecewise-linear function on it.  Its exact
minimum and maximum are found by mixed-integer programming with the incremental
(delta) formulation of a piecewise-linear function (Vielma, Ahmed and Nemhauser
2010; Vielma 2015), whose LP relaxation is locally ideal.
"""

from __future__ import annotations

import math
import time
from dataclasses import dataclass, field

import numpy as np

from .evidence import Case, CaseError
from .lp import LPResult, MILPResult, linprog, milp

GAP = 0.005              # branch and bound stops when the debt is pinned to half a cent
SAMPLING_COLLAPSE = 2.0   # deposit intervals narrower than this ($) become equalities when sampling


@dataclass
class Var:
    emp: int
    period: int
    fortnight: int
    days: int
    cap: float


@dataclass
class Polytope:
    nx: int
    vars: list[Var]
    upper: np.ndarray
    A_eq: np.ndarray
    b_eq: np.ndarray
    eq_labels: list[str]
    A_ub: np.ndarray
    b_ub: np.ndarray
    ub_labels: list[str]
    Y: np.ndarray            # fortnights x nx
    other: np.ndarray        # known other income per fortnight
    groups: dict[str, list[tuple[str, int]]] = field(default_factory=dict)

    def incomes(self, x: np.ndarray) -> np.ndarray:
        return self.Y @ x + self.other

    def feasible(self) -> LPResult:
        return linprog(np.zeros(self.nx), self.A_ub, self.b_ub, self.A_eq, self.b_eq, self.upper)


def build_polytope(case: Case, collapse_for_sampling: bool = False) -> Polytope:
    F = case.fortnights
    fdays = [case.fortnight_days(f) for f in range(F)]
    vars_: list[Var] = []
    by_period: dict[tuple[int, int], list[int]] = {}
    for e, emp in enumerate(case.employers):
        for p, per in enumerate(emp.periods):
            for f, (fa, fb) in enumerate(fdays):
                lo, hi = max(fa, per.first), min(fb, per.last)
                if lo <= hi:
                    days = (hi - lo).days + 1
                    by_period.setdefault((e, p), []).append(len(vars_))
                    vars_.append(Var(e, p, f, days, days * emp.max_daily))
    nx = len(vars_)
    upper = np.array([v.cap for v in vars_], dtype=float)
    Y = np.zeros((F, nx))
    for i, v in enumerate(vars_):
        Y[v.fortnight, i] = 1.0

    eq_rows: list[np.ndarray] = []
    eq_rhs: list[float] = []
    eq_labels: list[str] = []
    ub_rows: list[np.ndarray] = []
    ub_rhs: list[float] = []
    ub_labels: list[str] = []
    groups: dict[str, list[tuple[str, int]]] = {}

    def add(kind: str, row: np.ndarray, rhs: float, label: str, group: str) -> None:
        if kind == "eq":
            groups.setdefault(group, []).append(("eq", len(eq_rows)))
            eq_rows.append(row)
            eq_rhs.append(rhs)
            eq_labels.append(label)
        else:
            groups.setdefault(group, []).append(("ub", len(ub_rows)))
            ub_rows.append(row)
            ub_rhs.append(rhs)
            ub_labels.append(label)

    for e, emp in enumerate(case.employers):
        if emp.ato_total is not None:
            row = np.array([1.0 if v.emp == e else 0.0 for v in vars_])
            add("eq", row, emp.ato_total, f"ATO annual total, {emp.name}", f"ato:{e}")
        for p, gross in sorted(emp.payslips.items()):
            row = np.zeros(nx)
            row[by_period[(e, p)]] = 1.0
            add("eq", row, gross, f"payslip {emp.name} {emp.periods[p].start}", f"slip:{e}:{p}")
        for p, (net, ded) in sorted(emp.deposits.items()):
            if case.withholding is None:
                raise CaseError("deposits need a withholding schedule")
            cands = case.withholding.gross_candidates(round(net * 100), emp.cycle, round(ded * 100))
            if not cands:
                raise CaseError(f"deposit of ${net:.2f} from {emp.name} on {emp.periods[p].start} "
                                "cannot come from any gross pay under the withholding schedule")
            g_lo, g_hi = cands[0] / 100.0, cands[-1] / 100.0
            row = np.zeros(nx)
            row[by_period[(e, p)]] = 1.0
            label = f"deposit {emp.name} {emp.periods[p].start}"
            grp = f"dep:{e}:{p}"
            if collapse_for_sampling and g_hi - g_lo < SAMPLING_COLLAPSE:
                add("eq", row, 0.5 * (g_lo + g_hi), label, grp)
            else:
                add("ub", row, g_hi, label + " (upper)", grp)
                add("ub", -row, -g_lo, label + " (lower)", grp)
        if case.mode == "apportioned":
            for p, per in enumerate(emp.periods):
                idx = by_period.get((e, p), [])
                for i in idx[1:]:
                    row = np.zeros(nx)
                    row[i] = per.days
                    row[idx] -= vars_[i].days
                    add("eq", row, 0.0, f"apportionment {emp.name} {per.start}", f"app:{e}")

    def mat(rows: list[np.ndarray]) -> np.ndarray:
        return np.vstack(rows) if rows else np.zeros((0, nx))

    return Polytope(nx, vars_, upper, mat(eq_rows), np.array(eq_rhs), eq_labels,
                    mat(ub_rows), np.array(ub_rhs), ub_labels, Y,
                    np.array(case.other_income, dtype=float), groups)


# ------------------------------------------------------------------------- debt
def debt_of(case: Case, y: np.ndarray) -> float:
    """Net overpayment if the person's fortnightly incomes were ``y``."""
    return float(sum(pd - case.test.payment(float(v)) for pd, v in zip(case.paid, y, strict=False)))


def debt_vector(case: Case, Ys: np.ndarray) -> np.ndarray:
    """Vectorised ``debt_of`` for a (samples x fortnights) array."""
    t = case.test
    red = np.zeros_like(Ys)
    for i, (th, r) in enumerate(zip(t.thresholds, t.rates, strict=False)):
        up = t.thresholds[i + 1] if i + 1 < len(t.thresholds) else np.inf
        red += r * np.clip(np.minimum(Ys, up) - th, 0.0, None)
    pay = np.maximum(0.0, t.base - red)
    return np.sum(np.asarray(case.paid)[None, :] - pay, axis=1)


def averaged_incomes(case: Case) -> np.ndarray:
    """The income-averaging method: each employer's annual total spread evenly over
    the days of its employment period, whatever was actually earned when."""
    y = np.array(case.other_income, dtype=float)
    for emp in case.employers:
        if emp.ato_total is None:
            continue
        total_days = (emp.end - emp.start).days + 1
        for f in range(case.fortnights):
            a, b = case.fortnight_days(f)
            lo, hi = max(a, emp.start), min(b, emp.end)
            if lo <= hi:
                y[f] += emp.ato_total * ((hi - lo).days + 1) / total_days
    return y


@dataclass
class Bound:
    debt: float
    incomes: np.ndarray            # witness fortnightly incomes
    x: np.ndarray
    status: str
    nodes: int
    proven: float                  # guaranteed limit: true min >= proven (low), max <= proven (high)
    leverage: list[tuple[str, float]]  # (evidence, d debt / d value)


@dataclass
class Bounds:
    low: Bound
    high: Bound
    seconds: float


class Infeasible(Exception):
    def __init__(self, conflict: list[str]):
        super().__init__("the evidence contradicts itself")
        self.conflict = conflict


def _max_debt_incremental(case: Case, poly: Polytope, direction: str, node_limit: int,
               time_limit: float, ymax: np.ndarray) -> Bound:
    F, nx = case.fortnights, poly.nx
    segs = case.test.segments()
    cut = case.test.cutoff
    # per-fortnight segments: (length, slope)
    fsegs: list[list[tuple[float, float]]] = []
    for f in range(F):
        lst = []
        top = max(ymax[f], 0.0)
        for a, b, s in [*segs, (cut, max(cut, top), 0.0)]:
            ln = min(b, top) - a
            if ln > 1e-9:
                lst.append((ln, s))
        if not lst:
            lst.append((0.0, 0.0))
        fsegs.append(lst)
    nd = sum(len(s) for s in fsegs)
    nz = sum(len(s) - 1 for s in fsegs)
    n = nx + nd + nz
    c = np.zeros(n)
    upper = np.concatenate([poly.upper, np.zeros(nd), np.ones(nz)])
    integer = np.zeros(n, dtype=bool)
    integer[nx + nd:] = True
    link = np.zeros((F, n))
    link[:, :nx] = poly.Y
    order_rows = []
    di, zi = nx, nx + nd
    for f, lst in enumerate(fsegs):
        first_d = di
        for ln, s in lst:
            upper[di] = ln
            c[di] = s if direction == "max" else -s
            link[f, di] = -1.0
            di += 1
        for k in range(len(lst) - 1):
            r1 = np.zeros(n)
            r1[first_d + k] = -1.0
            r1[zi] = lst[k][0]
            r2 = np.zeros(n)
            r2[first_d + k + 1] = 1.0
            r2[zi] = -lst[k + 1][0]
            order_rows += [r1, r2]
            zi += 1
    pad = np.zeros((poly.A_eq.shape[0], n - nx))
    A_eq = np.vstack([np.hstack([poly.A_eq, pad]), link])
    b_eq = np.concatenate([poly.b_eq, -poly.other])
    padu = np.zeros((poly.A_ub.shape[0], n - nx))
    A_ub = np.vstack([np.hstack([poly.A_ub, padu])] + ([np.vstack(order_rows)] if order_rows else []))
    b_ub = np.concatenate([poly.b_ub, np.zeros(len(order_rows))])
    zcols = np.arange(nx + nd, n)

    def complete(xfull: np.ndarray) -> tuple[np.ndarray, float]:
        """Fill the segment pieces and switches exactly from the incomes of ``x``."""
        full = np.zeros(n)
        full[:nx] = xfull[:nx]
        yv = poly.incomes(full[:nx])
        di2, zi2 = nx, nx + nd
        for f, lst in enumerate(fsegs):
            rem = max(0.0, yv[f])
            for k, (ln, _s) in enumerate(lst):
                take = min(ln, rem)
                full[di2 + k] = take
                rem -= take
            for k in range(len(lst) - 1):
                full[zi2 + k] = 1.0 if full[di2 + k + 1] > 1e-12 else 0.0
            di2 += len(lst)
            zi2 += len(lst) - 1
        return full, float(c @ full)

    res: MILPResult = milp(c, A_ub, b_ub, A_eq, b_eq, upper, integer, node_limit=node_limit,
                           time_limit=time_limit, heuristic=complete, abs_gap=GAP)
    return _finish(case, poly, res, c, A_ub, b_ub, A_eq, b_eq, upper, zcols, direction,
                   offset=case.test.base * F)


def _finish(case: Case, poly: Polytope, res: MILPResult, c, A_ub, b_ub, A_eq, b_eq, upper,
            zcols: np.ndarray, direction: str, offset: float = 0.0) -> Bound:
    """Re-solve with the switches fixed at the optimum (exact x and local dual values)."""
    nx = poly.nx
    if res.x is None:
        raise Infeasible([])
    zv = np.round(res.x[zcols])
    up2 = upper.copy()
    up2[zcols] = 0.0
    lp: LPResult | None = linprog(c, A_ub, b_ub - A_ub[:, zcols] @ zv, A_eq,
                                  b_eq - A_eq[:, zcols] @ zv, up2)
    if lp is not None and lp.x is not None and lp.status == "optimal" \
            and lp.obj <= res.obj + 1e-7 * (1 + abs(res.obj)):
        x = lp.x[:nx]
    else:
        x, lp = res.x[:nx], None
    y = poly.incomes(x)
    d = debt_of(case, y)
    lev: list[tuple[str, float]] = []
    sgn = -1.0 if direction == "max" else 1.0
    if lp is not None and lp.y_eq is not None and lp.y_ub is not None:
        for lab, val in zip(poly.eq_labels, lp.y_eq[: len(poly.eq_labels)], strict=False):
            if math.isfinite(val) and abs(val) > 1e-7 and not lab.startswith("apportion"):
                lev.append((lab, sgn * float(val)))
        for lab, val in zip(poly.ub_labels, lp.y_ub[: len(poly.ub_labels)], strict=False):
            if math.isfinite(val) and abs(val) > 1e-7:
                lev.append((lab, sgn * float(val)))
    lev.sort(key=lambda t: -abs(t[1]))
    paid = float(sum(case.paid))
    if direction == "min":
        proven = min(d, paid + res.bound) if math.isfinite(res.bound) else -math.inf
    else:
        proven = max(d, paid - offset - res.bound) if math.isfinite(res.bound) else math.inf
    return Bound(d, y, x, res.status, res.nodes, proven, lev)


def _min_debt(case: Case, poly: Polytope, node_limit: int, time_limit: float,
              ymin: np.ndarray, ymax: np.ndarray) -> Bound:
    """Smallest debt = sum(paid) - max sum_f g(y_f), with g = max(0, q) and q concave.

    Each fortnight is either *paid* (income below the cutoff, g = q, a concave
    function written as the minimum of its lines) or *cut off* (g = 0, income at or
    above the cutoff).  The disjunction is modelled by its convex hull, the
    perspective formulation of Balas (1979) / Ceria and Soares (1999): one switch
    per fortnight, and only for fortnights whose income range straddles the cutoff.
    """
    t = case.test
    F, nx = case.fortnights, poly.nx
    cut = t.cutoff
    lines = [(t.payment(a) - s * a, s) for a, _b, s in t.segments()]  # q(y) = min(a + s y)
    # per fortnight: kind 'on' (always below cutoff), 'off' (never), 'mix'
    kinds = []
    for f in range(F):
        if ymax[f] <= cut + 1e-9:
            kinds.append("on")
        elif ymin[f] >= cut - 1e-9:
            kinds.append("off")
        else:
            kinds.append("mix")
    cols: dict[tuple[str, int], int] = {}
    n = nx
    for f, k in enumerate(kinds):
        if k == "on":
            cols[("t", f)] = n
            n += 1
        elif k == "mix":
            for name in ("t", "y1", "y0", "w"):
                cols[(name, f)] = n
                n += 1
    c = np.zeros(n)
    upper = np.concatenate([poly.upper, np.full(n - nx, np.inf)])
    integer = np.zeros(n, dtype=bool)
    eq_rows, eq_rhs, ub_rows, ub_rhs = [], [], [], []
    for f, k in enumerate(kinds):
        if k == "off":
            continue
        ti = cols[("t", f)]
        c[ti] = -1.0
        upper[ti] = t.base
        if k == "on":
            for a0, s in lines:          # t <= a0 + s * y_f
                r = np.zeros(n)
                r[ti] = 1.0
                r[:nx] -= s * poly.Y[f]
                ub_rows.append(r)
                ub_rhs.append(a0 + s * poly.other[f])
            continue
        y1, y0, w = cols[("y1", f)], cols[("y0", f)], cols[("w", f)]
        integer[w] = True
        upper[w] = 1.0
        upper[y1] = cut
        upper[y0] = ymax[f]
        r = np.zeros(n)                  # Y_f x + other = y1 + y0
        r[:nx] = poly.Y[f]
        r[y1] = r[y0] = -1.0
        eq_rows.append(r)
        eq_rhs.append(-poly.other[f])
        for a0, s in lines:              # t <= a0 w + s y1
            r = np.zeros(n)
            r[ti], r[w], r[y1] = 1.0, -a0, -s
            ub_rows.append(r)
            ub_rhs.append(0.0)
        r = np.zeros(n)                  # y1 <= cut w
        r[y1], r[w] = 1.0, -cut
        ub_rows.append(r)
        ub_rhs.append(0.0)
        r = np.zeros(n)                  # y0 >= cut (1 - w)
        r[y0], r[w] = -1.0, -cut
        ub_rows.append(r)
        ub_rhs.append(-cut)
        r = np.zeros(n)                  # y0 <= ymax (1 - w)
        r[y0], r[w] = 1.0, ymax[f]
        ub_rows.append(r)
        ub_rhs.append(ymax[f])
    A_eq = np.vstack([np.hstack([poly.A_eq, np.zeros((poly.A_eq.shape[0], n - nx))])]
                     + ([np.vstack(eq_rows)] if eq_rows else []))
    b_eq = np.concatenate([poly.b_eq, eq_rhs])
    A_ub = np.vstack([np.hstack([poly.A_ub, np.zeros((poly.A_ub.shape[0], n - nx))])]
                     + ([np.vstack(ub_rows)] if ub_rows else []))
    b_ub = np.concatenate([poly.b_ub, ub_rhs])

    def complete(xfull: np.ndarray) -> tuple[np.ndarray, float]:
        full = np.zeros(n)
        full[:nx] = xfull[:nx]
        yv = poly.incomes(full[:nx])
        for f, k in enumerate(kinds):
            if k == "off":
                continue
            g = t.payment(float(yv[f]))
            full[cols[("t", f)]] = g
            if k == "mix":
                on = yv[f] < cut
                full[cols[("w", f)]] = 1.0 if on else 0.0
                full[cols[("y1", f)]] = yv[f] if on else 0.0
                full[cols[("y0", f)]] = 0.0 if on else yv[f]
        return full, float(c @ full)

    res = milp(c, A_ub, b_ub, A_eq, b_eq, upper, integer, node_limit=node_limit,
               time_limit=time_limit, heuristic=complete, abs_gap=GAP)
    return _finish(case, poly, res, c, A_ub, b_ub, A_eq, b_eq, upper,
                   np.flatnonzero(integer), "min")


def _max_debt(case: Case, poly: Polytope, node_limit: int, time_limit: float,
              ymin: np.ndarray, ymax: np.ndarray) -> Bound:
    """Largest debt = sum(paid) - min sum_f g(y_f): minimising a concave-then-flat
    payment curve needs a choice of piece per fortnight.

    Multiple-choice (disaggregated convex combination) formulation, again the convex
    hull of each fortnight's disjunction: ``y_f = sum_k y_fk``,
    ``l_k w_fk <= y_fk <= u_k w_fk``, ``sum_k w_fk = 1``.  Only the pieces that meet
    the fortnight's exact income range are created, so a fortnight whose range lies
    on one piece needs no switch at all.
    """
    t = case.test
    F, nx = case.fortnights, poly.nx
    cut = t.cutoff
    pieces_all = [(a, b, t.payment(a) - s * a, s) for a, b, s in t.segments()]
    pieces_all.append((cut, math.inf, 0.0, 0.0))
    plan: list[list[tuple[float, float, float, float]]] = []
    for f in range(F):
        lo, hi = ymin[f], ymax[f]
        plan.append([(max(a, lo), min(b, hi), a0, s) for a, b, a0, s in pieces_all
                     if min(b, hi) >= max(a, lo) - 1e-9 and not (b <= lo + 1e-9 and b < hi)])
    n = nx
    idx: list[list[tuple[int, int]]] = []
    for lst in plan:
        cols = []
        for _ in lst:
            cols.append((n, n + 1))      # (y_k, w_k)
            n += 2
        idx.append(cols)
    c = np.zeros(n)
    upper = np.concatenate([poly.upper, np.full(n - nx, np.inf)])
    integer = np.zeros(n, dtype=bool)
    eq_rows, eq_rhs, ub_rows, ub_rhs = [], [], [], []
    for f, (lst, cols) in enumerate(zip(plan, idx, strict=False)):
        r = np.zeros(n)
        r[:nx] = poly.Y[f]
        s1 = np.zeros(n)
        for (lo, hi, a0, s), (yk, wk) in zip(lst, cols, strict=False):
            r[yk] = -1.0
            s1[wk] = 1.0
            upper[wk] = 1.0
            upper[yk] = hi
            integer[wk] = len(lst) > 1
            c[yk] += s
            c[wk] += a0
            if len(lst) > 1:
                row = np.zeros(n)
                row[yk], row[wk] = 1.0, -hi
                ub_rows.append(row)
                ub_rhs.append(0.0)
            row = np.zeros(n)
            row[yk], row[wk] = -1.0, lo
            ub_rows.append(row)
            ub_rhs.append(0.0)
        eq_rows += [r, s1]
        eq_rhs += [-poly.other[f], 1.0]
    A_eq = np.vstack([np.hstack([poly.A_eq, np.zeros((poly.A_eq.shape[0], n - nx))]),
                      np.vstack(eq_rows)])
    b_eq = np.concatenate([poly.b_eq, eq_rhs])
    A_ub = np.vstack([np.hstack([poly.A_ub, np.zeros((poly.A_ub.shape[0], n - nx))]),
                      np.vstack(ub_rows)])
    b_ub = np.concatenate([poly.b_ub, ub_rhs])

    def complete(xfull: np.ndarray) -> tuple[np.ndarray, float] | None:
        full = np.zeros(n)
        full[:nx] = xfull[:nx]
        yv = poly.incomes(full[:nx])
        for f, (lst, cols) in enumerate(zip(plan, idx, strict=False)):
            for (lo, hi, _a0, _s), (yk, wk) in zip(lst, cols, strict=False):
                if lo - 1e-7 <= yv[f] <= hi + 1e-7:
                    full[yk], full[wk] = yv[f], 1.0
                    break
            else:
                return None
        return full, float(c @ full)

    def score(xfull: np.ndarray) -> np.ndarray:
        # branch where the relaxation flatters the payment curve most
        out = np.zeros(n)
        yv = poly.incomes(xfull[:nx])
        for f, (lst, cols) in enumerate(zip(plan, idx, strict=False)):
            relaxed = sum(a0 * xfull[wk] + s * xfull[yk]
                          for (_l, _h, a0, s), (yk, wk) in zip(lst, cols, strict=True))
            gap = t.payment(float(yv[f])) - relaxed
            for _yk, wk in cols:
                out[wk] = gap
        return out

    res = milp(c, A_ub, b_ub, A_eq, b_eq, upper, integer, node_limit=node_limit,
               time_limit=time_limit, heuristic=complete, abs_gap=GAP, branch_score=score)
    return _finish(case, poly, res, c, A_ub, b_ub, A_eq, b_eq, upper,
                   np.flatnonzero(integer), "max")


def debt_bounds(case: Case, poly: Polytope | None = None, node_limit: int = 4_000,
                time_limit: float = 15.0) -> Bounds:
    """Smallest and largest debt over every income history the evidence allows."""
    poly = poly or build_polytope(case)
    t0 = time.monotonic()
    if poly.feasible().status != "optimal":
        raise Infeasible(conflict(case, poly))
    # the tightest income ceiling per fortnight makes the relaxation (the concave or
    # convex envelope of each fortnight's payment curve) as tight as it can be
    rb = ribbon(case, poly)
    lo = _min_debt(case, poly, node_limit, time_limit, rb[:, 0], rb[:, 1] + 1e-6)
    hi = _max_debt(case, poly, node_limit, time_limit, rb[:, 0], rb[:, 1])
    return Bounds(lo, hi, time.monotonic() - t0)


def ribbon(case: Case, poly: Polytope | None = None) -> np.ndarray:
    """Exact (min, max) of each fortnight's income over the evidence polytope."""
    poly = poly or build_polytope(case)
    out = np.zeros((case.fortnights, 2))
    for f in range(case.fortnights):
        for k, sgn in enumerate((1.0, -1.0)):
            r = linprog(sgn * poly.Y[f], poly.A_ub, poly.b_ub, poly.A_eq, poly.b_eq, poly.upper)
            if r.status != "optimal":
                raise Infeasible(conflict(case, poly))
            out[f, k] = sgn * r.obj + poly.other[f]
    return out


def conflict(case: Case, poly: Polytope, max_lps: int = 400) -> list[str]:
    """An irreducible set of contradictory evidence, by Chinneck's deletion filter.

    Evidence groups (an annual total, a payslip, a deposit, one employer's daily
    ceiling) are dropped one at a time; a group stays dropped if the rest is still
    infeasible.  What survives is infeasible, but feasible without any one member.
    """
    names = list(poly.groups) + [f"cap:{e}" for e in range(len(case.employers))]
    active = set(names)

    def feasible(act: set[str]) -> bool:
        keep_eq = [i for g in act if g in poly.groups for k, i in poly.groups[g] if k == "eq"]
        keep_ub = [i for g in act if g in poly.groups for k, i in poly.groups[g] if k == "ub"]
        up = poly.upper.copy()
        for e in range(len(case.employers)):
            if f"cap:{e}" not in act:
                up[[i for i, v in enumerate(poly.vars) if v.emp == e]] = np.inf
        keep_eq.sort()
        keep_ub.sort()
        r = linprog(np.zeros(poly.nx), poly.A_ub[keep_ub], poly.b_ub[keep_ub],
                    poly.A_eq[keep_eq], poly.b_eq[keep_eq], up)
        return r.status == "optimal"

    for used, g in enumerate(names):
        if used >= max_lps:
            break
        trial = active - {g}
        if not feasible(trial):
            active = trial

    def describe(g: str) -> str:
        kind, *rest = g.split(":")
        e = int(rest[0])
        emp = case.employers[e]
        if kind == "cap":
            return f"{emp.name} pays at most ${emp.max_daily:.2f} a day"
        if kind == "ato":
            return f"ATO annual total for {emp.name} (${emp.ato_total:,.2f})"
        if kind == "app":
            return f"even apportionment of {emp.name}'s pay periods"
        p = int(rest[1])
        when = emp.periods[p].start
        if kind == "slip":
            return f"payslip from {emp.name} for the period starting {when}"
        return f"bank deposit from {emp.name} for the period starting {when}"

    return [describe(g) for g in names if g in active]
