"""How likely is each debt?  Hit-and-run Monte Carlo over the evidence polytope.

The exact bounds say what is *possible*; this module says what is *plausible*.  A
prior over income histories is restricted to the polytope of histories that match
the evidence, and sampled by hit-and-run (Smith 1984): pick a direction, find the
chord of the polytope through the current point, and draw the next point from the
target density restricted to that chord.

* ``flat`` prior: uniform on the polytope (maximum ignorance about *when* money was
  earned, given everything the documents pin down).
* ``gamma`` prior (the default): each day's pay from an employer is a draw from a
  compound distribution with mean ``mu`` and variance ``v``, so the pay in a piece
  of ``d`` days is approximately Gamma(shape ``alpha d``, rate ``beta``) with
  ``alpha = mu^2 / v`` and ``beta = mu / v`` (independent Gammas conditioned on a
  total are a Dirichlet split, so ``alpha`` is literally how lumpy the work is).
  ``mu`` and ``v`` are estimated per employer from the payslips and deposits by the
  method of moments (empirical Bayes), falling back to lumpy casual work.  Along a
  chord the density is sampled by Neal's (2003) slice sampler with shrinkage.
* ``steady`` prior: a Gaussian random-walk penalty on fortnight-to-fortnight changes
  in income, the smoothness assumption hiding inside income averaging.  Along a
  chord the density is a truncated normal, drawn exactly by inversion, or by
  Robert's (1995) exponential rejection sampler in the far tails.

When the person's own fortnightly declarations are on file they are evidence too,
and the posterior multiplies in their likelihood: each fortnight's report is either
right up to reporting noise (a Normal with $25 plus a tenth of the amount as spread,
since a fortnight's pay is often estimated before payday)
or, with probability ``pi``, short by an Exponential undeclared amount whose mean is
set from the gap between the tax office totals and the declarations (empirical
Bayes).  Income averaging throws this evidence away; it is often what separates an
honest casual worker from someone who under-reported.

The chain runs in coordinates of the affine subspace cut out by the equality
evidence (an SVD null-space basis), starts at the Chebyshev centre of the polytope
(an LP), and after warm-up draws directions from the warm-up covariance, which
rounds long thin polytopes; any fixed symmetric direction law leaves the target
invariant, so this adaptation stops before sampling begins.  Convergence is checked
with split R-hat and Geyer's initial-monotone-sequence effective sample size.
"""

from __future__ import annotations

import math
import time
from dataclasses import dataclass
from statistics import NormalDist

import numpy as np

from .evidence import Case
from .lp import linprog
from .model import Polytope, build_polytope, debt_vector

_N = NormalDist()
MAX_DRAWS = 20_000
MAX_CHAINS = 8


class SamplerError(RuntimeError):
    pass


# --------------------------------------------------------------- truncated normal
def truncated_normal(mu: float, sd: float, a: float, b: float, rng: np.random.Generator) -> float:
    """One draw from N(mu, sd^2) restricted to [a, b] (a < b, either may be infinite)."""
    if not a < b:
        return a
    if sd <= 0 or not math.isfinite(sd):
        return min(max(mu, a), b)
    al, be = (a - mu) / sd, (b - mu) / sd
    if al > 4.0:
        return mu + sd * _tail(al, be, rng)
    if be < -4.0:
        return mu - sd * _tail(-be, -al, rng)
    lo, hi = _N.cdf(al) if math.isfinite(al) else 0.0, _N.cdf(be) if math.isfinite(be) else 1.0
    u = lo + (hi - lo) * rng.random()
    u = min(max(u, 1e-300), 1 - 1e-16)
    return mu + sd * min(max(_N.inv_cdf(u), al), be)


def _tail(al: float, be: float, rng: np.random.Generator) -> float:
    """Standard normal restricted to [al, be] with al > 0 large (Robert 1995)."""
    if math.isfinite(be) and be - al < 2.0 / al:
        while True:  # uniform proposal; acceptance >= exp(-2 - ...) is high on narrow strips
            z = al + (be - al) * rng.random()
            if rng.random() <= math.exp(0.5 * (al * al - z * z)):
                return z
    lam = 0.5 * (al + math.sqrt(al * al + 4.0))
    while True:
        z = al - math.log(1.0 - rng.random()) / lam
        if z <= be and rng.random() <= math.exp(-0.5 * (z - lam) ** 2):
            return z


def _slice_on_chord(logf, lo: float, hi: float, rng: np.random.Generator) -> float:
    """Neal's (2003) slice sampler on a bounded interval: shrink toward 0 (the current point)."""
    f0 = logf(0.0)
    if not math.isfinite(f0):
        return lo + (hi - lo) * rng.random()
    level = f0 + math.log(1.0 - rng.random())
    a, b = lo, hi
    for _ in range(200):
        t = a + (b - a) * rng.random()
        if logf(t) >= level:
            return t
        if t < 0:
            a = t
        else:
            b = t
    return 0.0


# --------------------------------------------------------------- diagnostics
def split_rhat(chains: np.ndarray) -> float:
    """Split R-hat (Gelman et al., BDA3, 2013) for a (chains x draws) array."""
    _c, n = chains.shape
    h = n // 2
    if h < 2:
        return math.nan
    parts = np.vstack([chains[:, :h], chains[:, h: 2 * h]])
    means = parts.mean(axis=1)
    var_w = parts.var(axis=1, ddof=1).mean()
    var_b = h * means.var(ddof=1)
    if var_w <= 0:
        return 1.0 if var_b <= 0 else math.inf
    return float(math.sqrt(((h - 1) / h * var_w + var_b / h) / var_w))


def ess(chains: np.ndarray) -> float:
    """Effective sample size with Geyer's (1992) initial monotone sequence estimator."""
    c, n = chains.shape
    if n < 4:
        return float(c * n)
    x = chains - chains.mean(axis=1, keepdims=True)
    var = x.var(axis=1).mean()
    if var <= 0:
        return float(c * n)
    acf = np.zeros(n)
    for k in range(c):
        f = np.fft.rfft(x[k], 2 * n)
        acf += np.fft.irfft(f * np.conj(f))[:n] / n
    acf /= c * var
    rho_sum, prev = 0.0, math.inf
    for t in range(0, n - 1, 2):
        pair = acf[t] + acf[t + 1]
        if pair <= 0:
            break
        pair = min(pair, prev)
        prev = pair
        rho_sum += pair
    tau = -1.0 + 2.0 * rho_sum
    return float(c * n / max(tau, 1.0 / math.log10(max(c * n, 10))))


# --------------------------------------------------------------- polytope prep
@dataclass
class Prepared:
    x0: np.ndarray
    N: np.ndarray            # nx x k basis of the free directions
    G: np.ndarray            # inequality rows in z coordinates
    h: np.ndarray            # right-hand sides at z = 0
    radius: float


def gamma_prior(case: Case, poly: Polytope, default_cv: float = 1.6) -> tuple[np.ndarray, np.ndarray]:
    """Per-piece Gamma shape and rate from each employer's documented pay periods.

    With per-day mean ``mu`` and variance ``v``, a period of ``d`` days has mean
    ``d mu`` and variance ``d v``; moments are pooled over the employer's payslips
    and deposit midpoints.  With fewer than three documented periods the day-level
    coefficient of variation falls back to ``default_cv`` (casual, lumpy work) and
    ``mu`` comes from the annual total.
    """
    shape = np.ones(poly.nx)
    rate = np.ones(poly.nx)
    for e, emp in enumerate(case.employers):
        days_total = sum(p.days for p in emp.periods)
        known: list[tuple[int, float]] = [(emp.periods[p].days, g) for p, g in emp.payslips.items()]
        if case.withholding is not None:
            for p, (net, ded) in emp.deposits.items():
                cands = case.withholding.gross_candidates(round(net * 100), emp.cycle, round(ded * 100))
                if cands:
                    known.append((emp.periods[p].days, 0.5 * (cands[0] + cands[-1]) / 100))
        if emp.ato_total is not None and emp.ato_total > 0:
            mu = emp.ato_total / days_total
        elif known:
            mu = sum(g for _, g in known) / sum(d for d, _ in known)
        else:
            mu = emp.max_daily / 4
        mu = max(mu, 1e-3)
        v = (default_cv * mu) ** 2
        if len(known) >= 3:
            v_hat = sum((g - d * mu) ** 2 for d, g in known) / sum(d for d, _ in known)
            # shrink toward the default with weight by number of periods (3 = equal weight)
            w = len(known) / (len(known) + 3.0)
            v = max(w * v_hat + (1 - w) * v, (0.05 * mu) ** 2)
        alpha, beta = mu * mu / v, mu / v
        for i, var in enumerate(poly.vars):
            if var.emp == e:
                shape[i] = max(alpha * var.days, 0.05)
                rate[i] = beta
    return shape, rate


@dataclass
class DeclarationModel:
    declared: np.ndarray
    tau: np.ndarray          # reporting noise sd per fortnight
    pi: float                # chance a fortnight was under-reported
    lam: float               # mean undeclared amount when it was

    def loglik(self, Ys: np.ndarray) -> np.ndarray:
        """Log-likelihood of the declarations for each row of incomes ``Ys``."""
        e = np.atleast_2d(Ys) - self.declared[None, :]
        ok = np.log1p(-self.pi) - 0.5 * (e / self.tau) ** 2 - np.log(self.tau * math.sqrt(2 * math.pi))
        with np.errstate(divide="ignore"):
            under = np.where(e > 0, math.log(self.pi) - math.log(self.lam) - e / self.lam, -np.inf)
        with np.errstate(under="ignore"):
            return np.sum(np.logaddexp(ok, under), axis=1)


def declaration_model(case: Case, pi: float = 0.15) -> DeclarationModel | None:
    if case.declared is None:
        return None
    dec = np.asarray(case.declared, float) + np.asarray(case.other_income, float)
    tau = 25.0 + 0.10 * dec
    documented = sum(e.ato_total or 0.0 for e in case.employers) + float(np.sum(case.other_income))
    gap = max(0.0, documented - float(np.sum(dec)))
    lam = max(50.0, gap / max(1.0, pi * case.fortnights))
    return DeclarationModel(dec, tau, pi, lam)


def prepare(poly: Polytope) -> Prepared:
    nx = poly.nx
    G = np.vstack([poly.A_ub, np.eye(nx)[np.isfinite(poly.upper)], -np.eye(nx)])
    h = np.concatenate([poly.b_ub, poly.upper[np.isfinite(poly.upper)], np.zeros(nx)])
    A_eq, b_eq = poly.A_eq, poly.b_eq
    for _ in range(3):
        N = _null_space(A_eq, nx)
        norms = np.linalg.norm(G @ N, axis=1) if N.shape[1] else np.zeros(G.shape[0])
        # Chebyshev centre within the affine subspace: max r, G x + r |G_i N| <= h
        c = np.zeros(nx + 1)
        c[-1] = -1.0
        res = linprog(c, np.hstack([G, norms[:, None]]), h,
                      np.hstack([A_eq, np.zeros((A_eq.shape[0], 1))]) if A_eq.size else None,
                      b_eq if A_eq.size else None,
                      upper=np.concatenate([np.full(nx, np.inf), [1e7]]),
                      lower=None)
        if res.status != "optimal" or res.x is None:
            raise SamplerError("the evidence polytope is empty")
        x0, r = res.x[:nx], float(res.x[-1])
        if N.shape[1] == 0 or r > 1e-6:
            Gz = G @ N
            keep = np.linalg.norm(Gz, axis=1) > 1e-12 if N.shape[1] else np.zeros(G.shape[0], bool)
            return Prepared(x0, N, Gz[keep], (h - G @ x0)[keep], r)
        # flat polytope: find inequalities that hold with equality everywhere
        implicit = []
        # an inequality that is tight everywhere is tight at the centre too
        candidates = np.flatnonzero(h - G @ x0 < 1e-6 * (1 + np.abs(h)))
        for i in candidates:
            ri = linprog(G[i], G, h, A_eq if A_eq.size else None, b_eq if A_eq.size else None)
            if ri.status == "optimal" and h[i] - ri.obj < 1e-7 * (1 + abs(h[i])):
                implicit.append(i)
        if not implicit:
            break
        A_eq = np.vstack([A_eq, G[implicit]]) if A_eq.size else G[implicit]
        b_eq = np.concatenate([b_eq, h[implicit]]) if b_eq.size else h[implicit]
    raise SamplerError("could not find an interior point of the evidence polytope")


def _null_space(A: np.ndarray, n: int) -> np.ndarray:
    if A.size == 0:
        return np.eye(n)
    _, s, vt = np.linalg.svd(A, full_matrices=True)
    tol = max(A.shape) * np.finfo(float).eps * (s[0] if s.size else 1.0) * 1e3
    rank = int(np.sum(s > tol))
    return vt[rank:].T


def _closest_to_declared(poly: Polytope, declared: np.ndarray) -> np.ndarray | None:
    """The history matching the evidence whose fortnightly incomes are nearest (L1) to
    what was declared: min sum |y_f - d_f| as an LP with split deviations."""
    F, nx = poly.Y.shape
    n = nx + 2 * F
    c = np.concatenate([np.zeros(nx), np.ones(2 * F)])
    A_eq = np.zeros((poly.A_eq.shape[0] + F, n))
    A_eq[: poly.A_eq.shape[0], :nx] = poly.A_eq
    A_eq[poly.A_eq.shape[0]:, :nx] = poly.Y
    A_eq[poly.A_eq.shape[0]:, nx: nx + F] = -np.eye(F)
    A_eq[poly.A_eq.shape[0]:, nx + F:] = np.eye(F)
    b_eq = np.concatenate([poly.b_eq, declared - poly.other])
    A_ub = np.hstack([poly.A_ub, np.zeros((poly.A_ub.shape[0], 2 * F))])
    res = linprog(c, A_ub, poly.b_ub, A_eq, b_eq,
                  np.concatenate([poly.upper, np.full(2 * F, np.inf)]))
    return res.x[:nx] if res.status == "optimal" and res.x is not None else None


# --------------------------------------------------------------- the sampler
@dataclass
class Posterior:
    debts: np.ndarray            # chains x draws
    incomes_q: np.ndarray        # fortnights x 3 (5 %, 50 %, 95 %)
    mean: float
    q05: float
    q50: float
    q95: float
    p_positive: float
    p_raised: float | None
    rhat: float
    ess: float
    prior: str
    dims: int
    seconds: float


def sample(case: Case, prior: str = "gamma", chains: int = 4, draws: int = 600,
           warmup: int = 200, thin: int | None = None, seed: int = 1,
           sigma: float | None = None, time_limit: float = 120.0,
           use_declared: bool = True) -> Posterior:
    if prior not in ("flat", "steady", "gamma"):
        raise SamplerError("prior must be 'gamma', 'flat' or 'steady'")
    if not 1 <= chains <= MAX_CHAINS or not 10 <= draws <= MAX_DRAWS or not 0 <= warmup <= MAX_DRAWS:
        raise SamplerError("chains must be 1-8, draws 10-20000 and warmup 0-20000")
    t0 = time.monotonic()
    poly = build_polytope(case, collapse_for_sampling=True)
    prep = prepare(poly)
    k = prep.N.shape[1]
    YN = poly.Y @ prep.N
    y0 = poly.Y @ prep.x0 + poly.other
    F = case.fortnights
    if sigma is None:
        total = float(np.sum(y0))
        sigma = max(50.0, 0.5 * total / max(F, 1))
    if prior == "steady" and F > 1:
        D = np.diff(np.eye(F), axis=0)
        M = D @ YN
        H = M.T @ M / sigma**2
        g0 = M.T @ (D @ y0) / sigma**2
    else:
        H = np.zeros((k, k))
        g0 = np.zeros(k)
    rng = np.random.default_rng(seed)
    thin = thin or max(1, min(k // 2, 50))
    # pieces whose value the evidence pins exactly carry no density of their own
    free = np.linalg.norm(prep.N, axis=1) > 1e-9 if k else np.zeros(poly.nx, bool)
    if prior == "gamma":
        shape, rate = gamma_prior(case, poly)
        shape, rate = shape[free], rate[free]
    Nf = prep.N[free]
    x0f = prep.x0[free]
    # transfer directions: move money between two pieces of the same employer,
    # projected into the free subspace; with Gaussian directions they form a fixed,
    # symmetric mixture of direction laws, each of which leaves the target invariant
    by_emp: dict[int, list[int]] = {}
    for i, v in enumerate(poly.vars):
        if free[i]:
            by_emp.setdefault(v.emp, []).append(i)
    groups = [g for g in by_emp.values() if len(g) >= 2]
    # local transfers: pieces of one employer in the same or neighbouring fortnights
    near = [(i, j) for g in groups for a, i in enumerate(g) for j in g[a + 1:]
            if abs(poly.vars[i].fortnight - poly.vars[j].fortnight) <= 1]
    scale = np.where(np.isfinite(poly.upper), poly.upper, 1.0)
    L0 = prep.N.T * scale[None, :] if k else np.zeros((0, poly.nx))

    dm = declaration_model(case) if use_declared else None

    def log_prior(xs: np.ndarray) -> float:
        if prior != "gamma":
            return 0.0
        if np.any(xs <= 0):
            return -math.inf
        return float(np.sum((shape - 1.0) * np.log(xs) - rate * xs))

    def log_line(z: np.ndarray, u: np.ndarray, xz: np.ndarray, yz: np.ndarray,
                 xu: np.ndarray, yu: np.ndarray):
        if prior == "steady":
            b, a = float((H @ z + g0) @ u), float(u @ H @ u)
        else:
            b = a = 0.0

        def f(t: float) -> float:
            v = log_prior(xz + t * xu) - b * t - 0.5 * a * t * t
            if dm is not None and math.isfinite(v):
                v += float(dm.loglik(yz + t * yu)[0])
            return v
        return f

    all_debts = np.zeros((chains, draws))
    all_y = np.zeros((chains * draws, F))
    if k == 0:   # the evidence pins every pay piece: a point mass
        all_y[:] = y0[None, :]
        all_debts[:] = debt_vector(case, y0[None, :])[0]
    else:
        anchor = _closest_to_declared(poly, dm.declared) if dm is not None else None
        for ch in range(chains):
            z = np.zeros(k)
            if anchor is not None:
                # start between the history closest to the declarations and the centre,
                # at a different mix for every chain (overdispersed starts for R-hat)
                w = 0.6 + 0.35 * rng.random()
                z = w * (prep.N.T @ (anchor - prep.x0))
            slack = prep.h - prep.G @ z
            xcur, ycur = x0f + Nf @ z, YN @ z + y0
            L = L0
            adapted = False
            hist: list[np.ndarray] = []
            for step in range((warmup + draws) * thin):
                if step % 64 == 0 and time.monotonic() - t0 > time_limit:
                    raise SamplerError("sampling took longer than the time limit")
                if step == warmup * thin and len(hist) // 2 > k + 2:
                    late = np.array(hist[len(hist) // 2:])
                    try:
                        L = np.linalg.cholesky(np.cov(late.T) + 1e-6 * np.eye(k))
                        adapted = True
                    except np.linalg.LinAlgError:
                        L = L0
                kind = rng.random()
                if near and kind < 0.4:
                    i, j = near[int(rng.integers(len(near)))]
                    u = prep.N[i] - prep.N[j]
                elif groups and kind < 0.7:
                    g = groups[int(rng.integers(len(groups)))]
                    i, j = rng.choice(len(g), size=2, replace=False)
                    u = prep.N[g[i]] - prep.N[g[j]]
                else:
                    u = L @ rng.standard_normal(k if adapted else L.shape[1])
                nu = float(np.linalg.norm(u))
                if nu < 1e-12:
                    continue
                u /= nu
                Gu = prep.G @ u
                with np.errstate(divide="ignore", invalid="ignore"):
                    tt = slack / Gu
                up_mask, dn_mask = Gu > 1e-12, Gu < -1e-12
                hi = max(float(np.min(tt[up_mask])), 0.0) if up_mask.any() else math.inf
                lo = min(float(np.max(tt[dn_mask])), 0.0) if dn_mask.any() else -math.inf
                if not (math.isfinite(hi) and math.isfinite(lo)):
                    raise SamplerError("the evidence polytope is unbounded")
                xu, yu = Nf @ u, YN @ u
                if prior == "gamma" or dm is not None:
                    t = _slice_on_chord(log_line(z, u, xcur, ycur, xu, yu), lo, hi, rng)
                elif prior == "steady" and (a := float(u @ H @ u)) > 1e-14:
                    b = float((H @ z + g0) @ u)
                    t = truncated_normal(-b / a, 1.0 / math.sqrt(a), lo, hi, rng)
                else:
                    t = lo + (hi - lo) * rng.random()
                z = z + t * u
                slack = slack - t * Gu
                xcur = xcur + t * xu
                ycur = ycur + t * yu
                if step % 200 == 199:
                    slack = prep.h - prep.G @ z
                    xcur, ycur = x0f + Nf @ z, YN @ z + y0
                if step % thin == thin - 1:
                    i_draw = step // thin
                    if i_draw < warmup:
                        hist.append(z.copy())
                    else:
                        all_y[ch * draws + i_draw - warmup] = ycur
            all_debts[ch] = debt_vector(case, all_y[ch * draws:(ch + 1) * draws])
    flat = all_debts.ravel()
    qs = np.quantile(all_y, [0.05, 0.5, 0.95], axis=0).T
    raised = case.raised_debt
    return Posterior(
        all_debts, qs, float(flat.mean()), float(np.quantile(flat, 0.05)),
        float(np.quantile(flat, 0.5)), float(np.quantile(flat, 0.95)),
        float(np.mean(flat > 0.5)),
        float(np.mean(flat >= raised - 0.005)) if raised is not None else None,
        split_rhat(all_debts) if k else 1.0, ess(all_debts) if k else float(flat.size),
        prior, k, time.monotonic() - t0)
