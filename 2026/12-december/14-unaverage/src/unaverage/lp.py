"""A bounded-variable simplex method (primal and dual) with dual values, and a
warm-started branch-and-bound mixed-integer solver on top of it.

Linear programs here are small (a few hundred rows) but have many simple bounds (a
pay period cannot earn more than its days allow; a switch is 0 or 1).  Bounds
``l <= x <= u`` are handled inside the ratio tests, as in Chvatal, *Linear
Programming* (1983), ch. 8, so they never become rows.

* Cold solves use the two-phase primal method: phase 1 minimises a sum of
  artificial variables.  Dantzig's pricing is used normally and Bland's rule
  (Bland 1977) after a run of degenerate pivots, so the method cannot cycle.
* Branch-and-bound children differ from their parent only in one variable's bound,
  so the parent's optimal basis stays *dual* feasible.  The child is re-optimised by
  the bounded dual simplex method (Lemke 1954; Koberstein 2005, ch. 3), usually in a
  handful of pivots instead of hundreds.
* The tableau is rebuilt from the basis every 150 pivots to stop rounding drift.

Dual values ``y = c_B B^-1`` are returned for every row: ``y_i`` is the change in
the optimum per unit increase in that row's right-hand side, which is how the
program says which piece of evidence a debt bound leans on.
"""

from __future__ import annotations

import heapq
import math
import time
from dataclasses import dataclass, field

import numpy as np

PIV_TOL = 1e-9
OPT_TOL = 1e-9
FEAS_TOL = 1e-7


@dataclass
class LPResult:
    status: str                     # optimal | infeasible | unbounded | iteration_limit
    x: np.ndarray | None = None
    obj: float = math.nan
    y_ub: np.ndarray | None = None  # d(obj)/d(b_ub)
    y_eq: np.ndarray | None = None  # d(obj)/d(b_eq)
    iterations: int = 0
    basis: np.ndarray | None = None
    at_upper: np.ndarray | None = None


def _as2d(a, n: int) -> np.ndarray:
    if a is None:
        return np.zeros((0, n))
    return np.asarray(a, dtype=float).reshape(-1, n)


class Simplex:
    """``min c x`` s.t. ``A_ub x <= b_ub``, ``A_eq x = b_eq``, ``lower <= x <= upper``.

    Internally ``[A_ub I 0; A_eq 0 0] [x; s; a] = b`` plus one artificial column per
    row, whose sign is fixed when the object is built.
    """

    def __init__(self, c, A_ub, b_ub, A_eq, b_eq, lower=None, upper=None,
                 max_iter: int = 50_000):
        c = np.asarray(c, dtype=float).ravel()
        n = c.size
        Aub, Aeq = _as2d(A_ub, n), _as2d(A_eq, n)
        bub = np.asarray(b_ub if b_ub is not None else [], dtype=float).ravel()
        beq = np.asarray(b_eq if b_eq is not None else [], dtype=float).ravel()
        if Aub.shape[0] != bub.size or Aeq.shape[0] != beq.size:
            raise ValueError("constraint matrix and right-hand side sizes differ")
        lo = np.zeros(n) if lower is None else np.asarray(lower, dtype=float).ravel().copy()
        up = np.full(n, np.inf) if upper is None else np.asarray(upper, dtype=float).ravel().copy()
        if lo.size != n or up.size != n:
            raise ValueError("bound vectors have the wrong length")
        if np.any(np.isnan(lo)) or np.any(np.isnan(up)) or np.any(~np.isfinite(lo)):
            raise ValueError("lower bounds must be finite and bounds not NaN")
        for arr in (c, Aub, Aeq, bub, beq):
            if not np.all(np.isfinite(arr)):
                raise ValueError("LP data must be finite")
        self.n, self.mub, self.meq = n, Aub.shape[0], Aeq.shape[0]
        m = self.m = self.mub + self.meq
        self.ns = n + self.mub                 # structural + slack columns
        self.ntot = self.ns + m
        A = np.zeros((m, self.ntot))
        A[: self.mub, :n] = Aub
        A[: self.mub, n: self.ns] = np.eye(self.mub)
        A[self.mub:, :n] = Aeq
        self.b = np.concatenate([bub, beq])
        start = np.where(np.isfinite(up) & (up <= lo), up, lo)
        resid = self.b - A[:, :n] @ start
        self.art_sign = np.where(resid < 0, -1.0, 1.0)
        A[:, self.ns:] = np.diag(self.art_sign)
        self.A = A
        self.c = np.concatenate([c, np.zeros(self.mub + m)])
        self.c_cur = self.c
        self.lo = np.concatenate([lo, np.zeros(self.mub + m)])
        self.up = np.concatenate([up, np.full(self.mub, np.inf), np.zeros(m)])
        self.max_iter = max_iter
        self.iters = 0
        self.scale = 1.0 + (float(np.max(np.abs(self.b))) if m else 0.0)

    # ------------------------------------------------------------ helpers
    def _nonbasic_values(self, basis: np.ndarray, at_upper: np.ndarray,
                         lo: np.ndarray, up: np.ndarray) -> np.ndarray:
        xN = np.where(at_upper, up, lo)
        xN[~np.isfinite(xN)] = 0.0
        xN[basis] = 0.0
        return xN

    def _refactor(self, basis, at_upper, lo, up):
        try:
            Binv = np.linalg.inv(self.A[:, basis])
        except np.linalg.LinAlgError:
            return None
        T = Binv @ self.A
        xB = Binv @ (self.b - self.A @ self._nonbasic_values(basis, at_upper, lo, up))
        return Binv, T, xB

    @staticmethod
    def _pivot(T: np.ndarray, r: int, j: int) -> None:
        T[r] /= T[r, j]
        colj = T[:, j].copy()
        colj[r] = 0.0
        T -= np.outer(colj, T[r])

    # ------------------------------------------------------------ primal
    def _primal(self, cost, basis, at_upper, T, xB, lo, up):
        m = self.m
        degenerate = since = 0
        while True:
            if self.iters >= self.max_iter:
                return "iteration_limit", T, xB
            if since >= 150:
                fac = self._refactor(basis, at_upper, lo, up)
                if fac is not None:
                    _, T, xB = fac
                since = 0
            d = cost - cost[basis] @ T
            isb = np.zeros(self.ntot, dtype=bool)
            isb[basis] = True
            movable = (~isb) & (up > lo)
            inc = movable & ~at_upper & (d < -OPT_TOL)
            dec = movable & at_upper & (d > OPT_TOL)
            cand = np.flatnonzero(inc | dec)
            if cand.size == 0:
                return "optimal", T, xB
            j = int(cand[0]) if degenerate > 30 else int(cand[np.argmax(np.abs(d[cand]))])
            dirn = 1.0 if inc[j] else -1.0
            rate = dirn * T[:, j]
            t_best, r_best, to_upper = up[j] - lo[j], -1, False
            if m:
                loB, upB = lo[basis], up[basis]
                with np.errstate(divide="ignore", invalid="ignore"):
                    pos = rate > PIV_TOL
                    neg = rate < -PIV_TOL
                    t_pos = np.where(pos, np.maximum(xB - loB, 0.0) / np.where(pos, rate, 1.0),
                                     np.inf)
                    t_neg = np.where(neg & np.isfinite(upB),
                                     np.maximum(upB - xB, 0.0) / np.where(neg, -rate, 1.0), np.inf)
                tmin = min(float(t_pos.min()), float(t_neg.min()))
                if tmin < t_best - 1e-12:
                    t_best = tmin
                    ties = np.flatnonzero((t_pos <= tmin + 1e-12) | (t_neg <= tmin + 1e-12))
                    r_best = int(ties[np.argmin(basis[ties])])
                    to_upper = bool(t_neg[r_best] <= tmin + 1e-12
                                    and not t_pos[r_best] <= tmin + 1e-12)
            if not math.isfinite(t_best):
                return "unbounded", T, xB
            self.iters += 1
            since += 1
            degenerate = degenerate + 1 if t_best < 1e-11 else 0
            xB -= t_best * rate
            if r_best < 0:
                at_upper[j] = not at_upper[j]
                continue
            leaving = basis[r_best]
            enter_val = lo[j] + t_best if dirn > 0 else up[j] - t_best
            self._pivot(T, r_best, j)
            xB[r_best] = enter_val
            basis[r_best] = j
            at_upper[j] = False
            at_upper[leaving] = to_upper

    # ------------------------------------------------------------ dual
    def _dual(self, basis, at_upper, T, xB, lo, up):
        since = 0
        while True:
            if self.iters >= self.max_iter:
                return "iteration_limit", T, xB
            if since >= 150:
                fac = self._refactor(basis, at_upper, lo, up)
                if fac is not None:
                    _, T, xB = fac
                since = 0
            loB, upB = lo[basis], up[basis]
            below = loB - xB
            above = xB - upB
            viol = np.maximum(below, above)
            r = int(np.argmax(viol))
            if viol[r] <= FEAS_TOL * self.scale:
                return "optimal", T, xB
            d = self.c - self.c[basis] @ T
            row = T[r]
            isb = np.zeros(self.ntot, dtype=bool)
            isb[basis] = True
            free = (~isb) & (up > lo)
            if below[r] > 0:          # x_r must rise; x_r changes by -row_j * dx_j
                elig = free & ((~at_upper & (row < -PIV_TOL)) | (at_upper & (row > PIV_TOL)))
                target = loB[r]
            else:
                elig = free & ((~at_upper & (row > PIV_TOL)) | (at_upper & (row < -PIV_TOL)))
                target = upB[r]
            cand = np.flatnonzero(elig)
            if cand.size == 0:
                return "infeasible", T, xB
            ratios = np.abs(d[cand]) / np.abs(row[cand])
            rmin = ratios.min()
            ties = cand[ratios <= rmin + 1e-12]
            j = int(ties[np.argmax(np.abs(row[ties]))])
            self.iters += 1
            since += 1
            xj = up[j] if at_upper[j] else lo[j]
            dx = (xB[r] - target) / row[j]
            xB -= dx * T[:, j]
            leaving = basis[r]
            self._pivot(T, r, j)
            xB[r] = xj + dx
            basis[r] = j
            at_upper[j] = False
            at_upper[leaving] = bool(below[r] <= 0)

    # ------------------------------------------------------------ public
    def _result(self, status, basis, at_upper, lo, up) -> LPResult:
        if status != "optimal":
            return LPResult(status, iterations=self.iters)
        fac = self._refactor(basis, at_upper, lo, up)
        if fac is None:
            return LPResult("iteration_limit", iterations=self.iters)
        Binv, _, xB = fac
        full = self._nonbasic_values(basis, at_upper, lo, up)
        full[basis] = xB
        x = np.clip(full[: self.n], lo[: self.n], up[: self.n])
        y = self.c[basis] @ Binv
        return LPResult("optimal", x, float(self.c[: self.n] @ x), y[: self.mub], y[self.mub:],
                        self.iters, basis.copy(), at_upper.copy())

    def _bounds(self, lower, upper) -> tuple[np.ndarray, np.ndarray]:
        lo, up = self.lo.copy(), self.up.copy()
        if lower is not None:
            lo[: self.n] = lower
        if upper is not None:
            up[: self.n] = upper
        return lo, up

    def solve(self, lower=None, upper=None) -> LPResult:
        """Cold two-phase solve, optionally with different structural bounds."""
        lo, up = self._bounds(lower, upper)
        if np.any(lo > up + 1e-12):
            return LPResult("infeasible")
        basis = np.arange(self.ns, self.ntot)
        at_upper = np.zeros(self.ntot, dtype=bool)
        at_upper[: self.n] = np.isfinite(up[: self.n]) & (up[: self.n] <= lo[: self.n])
        xN = self._nonbasic_values(basis, at_upper, lo, up)
        resid = self.b - self.A[:, : self.ns] @ xN[: self.ns]
        if np.any(resid * self.art_sign < -FEAS_TOL * self.scale):
            # artificial signs were fixed for other bounds: rebuild for these
            fresh = Simplex(self.c[: self.n], self.A[: self.mub, : self.n], self.b[: self.mub],
                            self.A[self.mub:, : self.n], self.b[self.mub:], lo[: self.n],
                            up[: self.n], self.max_iter)
            return fresh.solve()
        T = self.A * self.art_sign[:, None]     # B^-1 A with B = diag(art_sign)
        xB = resid * self.art_sign
        if self.m:
            p1_up = up.copy()
            p1_up[self.ns:] = np.inf
            c1 = np.zeros(self.ntot)
            c1[self.ns:] = 1.0
            st, T, xB = self._primal(c1, basis, at_upper, T, xB, lo, p1_up)
            if st != "optimal":
                return LPResult(st, iterations=self.iters)
            fac = self._refactor(basis, at_upper, lo, up)
            if fac is None:
                return LPResult("iteration_limit", iterations=self.iters)
            _, T, xB = fac
            if float(np.sum(np.abs(xB[basis >= self.ns]))) > FEAS_TOL * self.scale:
                return LPResult("infeasible", iterations=self.iters)
        st, T, xB = self._primal(self.c, basis, at_upper, T, xB, lo, up)
        return self._result(st, basis, at_upper, lo, up)

    def resolve(self, start: LPResult, lower, upper) -> LPResult:
        """Warm re-solve from a previous optimal basis after tightening bounds."""
        lo, up = self._bounds(lower, upper)
        if np.any(lo > up + 1e-12):
            return LPResult("infeasible")
        if start.basis is None or start.at_upper is None:
            return self.solve(lower, upper)
        basis, at_upper = start.basis.copy(), start.at_upper.copy()
        at_upper &= np.isfinite(up)
        fac = self._refactor(basis, at_upper, lo, up)
        if fac is None:
            return self.solve(lower, upper)
        _, T, xB = fac
        d = self.c - self.c[basis] @ T
        isb = np.zeros(self.ntot, dtype=bool)
        isb[basis] = True
        free = (~isb) & (up > lo)
        if np.any(free & ~at_upper & (d < -1e-7)) or np.any(free & at_upper & (d > 1e-7)):
            return self.solve(lower, upper)
        st, T, xB = self._dual(basis, at_upper, T, xB, lo, up)
        if st == "iteration_limit":
            return self.solve(lower, upper)
        if st == "optimal":
            st, T, xB = self._primal(self.c, basis, at_upper, T, xB, lo, up)
        return self._result(st, basis, at_upper, lo, up)


def linprog(c, A_ub=None, b_ub=None, A_eq=None, b_eq=None, upper=None, lower=None,
            max_iter: int = 50_000) -> LPResult:
    """Minimise ``c @ x`` s.t. ``A_ub x <= b_ub``, ``A_eq x == b_eq``, ``lower <= x <= upper``."""
    return Simplex(c, A_ub, b_ub, A_eq, b_eq, lower, upper, max_iter).solve()


# ------------------------------------------------------------------------ MILP
@dataclass(order=True)
class _Node:
    bound: float
    seq: int
    lo: np.ndarray = field(compare=False)
    hi: np.ndarray = field(compare=False)
    lp: LPResult = field(compare=False)


@dataclass
class MILPResult:
    status: str                      # optimal | infeasible | node_limit | time_limit
    x: np.ndarray | None
    obj: float
    bound: float                     # proven lower bound on the optimum
    nodes: int


def _improves(value: float, incumbent: float, abs_gap: float = 0.0) -> bool:
    if not math.isfinite(incumbent):
        return True
    return value < incumbent - max(abs_gap, 1e-9 * (1.0 + abs(incumbent)))


def milp(c, A_ub, b_ub, A_eq, b_eq, upper, integer, lower=None,
         node_limit: int = 20_000, time_limit: float = 60.0, int_tol: float = 1e-6,
         heuristic=None, abs_gap: float = 0.0, branch_score=None) -> MILPResult:
    """Minimise ``c @ x`` with the variables flagged in ``integer`` restricted to integers.

    Best-first branch and bound (Land and Doig 1960) on the most fractional variable,
    each child warm-started from its parent's basis by the dual simplex method.
    ``heuristic(x)``, if given, maps any node's LP solution to a feasible point and
    its true objective (or ``None``); good incumbents found this way prune early.
    ``branch_score(x)``, if given, ranks the fractional variables to branch on.
    Nodes that cannot beat the incumbent by more than ``abs_gap`` are pruned.  The
    returned ``bound`` is a proven lower bound even when a limit stops the search.
    """
    c = np.asarray(c, float)
    n = c.size
    integer = np.asarray(integer, bool)
    lo0 = np.zeros(n) if lower is None else np.asarray(lower, float).copy()
    up0 = np.asarray(upper, float).copy()
    sx = Simplex(c, A_ub, b_ub, A_eq, b_eq, lo0, up0)
    t0 = time.monotonic()
    best_x: np.ndarray | None = None
    best_obj = math.inf

    def try_heuristic(res: LPResult) -> None:
        nonlocal best_x, best_obj
        if heuristic is None or res.x is None:
            return
        out = heuristic(res.x)
        if out is not None and _improves(out[1], best_obj):
            best_x, best_obj = out[0], out[1]

    root = sx.solve()
    if root.status != "optimal":
        return MILPResult(root.status, None, math.inf, math.inf, 1)
    try_heuristic(root)
    heap = [_Node(root.obj, 0, lo0, up0, root)]
    seq = nodes = 1
    status = "optimal"
    while heap:
        node = heapq.heappop(heap)
        if not _improves(node.bound, best_obj, abs_gap):
            continue
        xv = node.lp.x
        if xv is None:
            continue
        frac = np.abs(xv - np.round(xv))
        frac[~integer] = 0.0
        j = int(np.argmax(frac))
        if frac[j] > int_tol and branch_score is not None:
            score = np.where(frac > int_tol, branch_score(xv) + frac, -np.inf)
            j = int(np.argmax(score))
        if frac[j] <= int_tol:
            if _improves(node.lp.obj, best_obj):
                best_x, best_obj = xv, node.lp.obj
            continue
        if nodes >= node_limit or time.monotonic() - t0 > time_limit:
            status = "node_limit" if nodes >= node_limit else "time_limit"
            heapq.heappush(heap, node)
            break
        for side in (0, 1):
            lo, hi = node.lo.copy(), node.hi.copy()
            if side == 0:
                hi[j] = math.floor(xv[j])
            else:
                lo[j] = math.ceil(xv[j])
            if lo[j] > hi[j]:
                continue
            nodes += 1
            child = sx.resolve(node.lp, lo, hi)
            if child.status != "optimal":
                continue
            try_heuristic(child)
            if _improves(child.obj, best_obj, abs_gap):
                heapq.heappush(heap, _Node(child.obj, seq, lo, hi, child))
                seq += 1
    bound = min([best_obj - abs_gap] + [nd.bound for nd in heap])
    if best_x is None:
        return MILPResult("infeasible" if status == "optimal" else status, None, math.inf,
                          bound, nodes)
    return MILPResult(status, best_x, best_obj, bound, nodes)
