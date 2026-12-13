"""Validation on synthetic claimants with a known truth, and a timing benchmark."""

from __future__ import annotations

import time
from dataclasses import dataclass, field

import numpy as np

from .model import averaged_incomes, build_polytope, debt_bounds, debt_of, ribbon
from .sampler import sample
from .synth import synthetic_case


@dataclass
class Study:
    n: int = 0
    honest: int = 0
    cheats: int = 0
    avg_false_debts: int = 0          # honest people averaging would bill (> $50)
    avg_abs_err: list[float] = field(default_factory=list)
    contained: int = 0                # truth inside the proven bounds
    provable_false: int = 0           # honest people the bounds prove owe (> $0.50)
    provable_detect: int = 0          # real debts (> $50) the bounds prove
    real_debts: int = 0
    widths: list[float] = field(default_factory=list)
    post_abs_err: list[float] = field(default_factory=list)
    covered90: int = 0
    post_false: int = 0               # honest with the 5 % quantile above $50
    post_detect: int = 0              # real debts with the 5 % quantile above $50
    rhat_max: float = 0.0
    rows: list[dict] = field(default_factory=list)


def run_study(n: int = 12, seed: int = 100, time_limit: float = 5.0, draws: int = 300,
              chains: int = 4, progress=None) -> Study:
    st = Study()
    for i in range(n):
        mode = "earned" if i % 3 else "apportioned"
        case, truth = synthetic_case(seed + i, mode=mode, p_cheat=0.4)
        st.n += 1
        honest = abs(truth.debt) < 1.0
        st.honest += honest
        st.cheats += not honest
        avg = debt_of(case, averaged_incomes(case))
        st.avg_abs_err.append(abs(avg - truth.debt))
        if honest and avg > 50:
            st.avg_false_debts += 1
        b = debt_bounds(case, time_limit=time_limit)
        lo, hi = b.low.proven, b.high.proven
        st.contained += lo - 0.01 <= truth.debt <= hi + 0.01
        st.widths.append(hi - lo)
        if honest and lo > 0.5:
            st.provable_false += 1
        if truth.debt > 50:
            st.real_debts += 1
            st.provable_detect += lo > 0.5
        p = sample(case, draws=draws, chains=chains, seed=seed + i)
        st.post_abs_err.append(abs(p.q50 - truth.debt))
        st.covered90 += p.q05 - 0.01 <= truth.debt <= p.q95 + 0.01
        if honest and p.q05 > 50:
            st.post_false += 1
        if truth.debt > 50:
            st.post_detect += p.q05 > 50
        st.rhat_max = max(st.rhat_max, p.rhat)
        row = {"case": i, "mode": mode, "truth": truth.debt, "averaging": avg, "low": lo, "high": hi,
               "q05": p.q05, "q50": p.q50, "q95": p.q95, "rhat": p.rhat}
        st.rows.append(row)
        if progress:
            progress(row)
    return st


def summary(st: Study) -> list[tuple[str, str]]:
    def pct(a: int, b: int) -> str:
        return f"{a}/{b} ({100 * a / b:.0f}%)" if b else "n/a"

    def mean(xs: list[float]) -> str:
        return f"${float(np.mean(xs)):,.0f}" if xs else "n/a"

    return [
        ("claimants (honest / under-reported)", f"{st.n} ({st.honest} / {st.cheats})"),
        ("averaging: honest people billed a debt > $50", pct(st.avg_false_debts, st.honest)),
        ("averaging: mean absolute error", mean(st.avg_abs_err)),
        ("exact bounds: truth inside the proven interval", pct(st.contained, st.n)),
        ("exact bounds: honest people proven to owe", pct(st.provable_false, st.honest)),
        ("exact bounds: real debts (> $50) proven from documents alone",
         pct(st.provable_detect, st.real_debts)),
        ("exact bounds: mean interval width", mean(st.widths)),
        ("posterior: mean absolute error of the median", mean(st.post_abs_err)),
        ("posterior: truth inside the 90% interval", pct(st.covered90, st.n)),
        ("posterior: honest people with 5% quantile > $50", pct(st.post_false, st.honest)),
        ("posterior: real debts with 5% quantile > $50", pct(st.post_detect, st.real_debts)),
        ("posterior: worst split R-hat", f"{st.rhat_max:.3f}"),
    ]


def benchmark(seeds: tuple[int, ...] = (3, 7, 11), fortnights: tuple[int, ...] = (13, 26, 52)) -> list[dict]:
    out = []
    for F in fortnights:
        for s in seeds:
            case, _ = synthetic_case(s, fortnights=F)
            t0 = time.perf_counter()
            poly = build_polytope(case)
            t1 = time.perf_counter()
            ribbon(case, poly)
            t2 = time.perf_counter()
            b = debt_bounds(case, poly, time_limit=10.0)
            t3 = time.perf_counter()
            p = sample(case, draws=300, chains=2, seed=s)
            t4 = time.perf_counter()
            out.append({"fortnights": F, "seed": s, "pieces": poly.nx,
                        "build_ms": 1e3 * (t1 - t0), "ribbon_ms": 1e3 * (t2 - t1),
                        "bounds_s": t3 - t2, "nodes": b.low.nodes + b.high.nodes,
                        "exact": b.low.status == "optimal" and b.high.status == "optimal",
                        "gap": (b.low.debt - b.low.proven) + (b.high.proven - b.high.debt),
                        "posterior_s": t4 - t3, "dims": p.dims})
    return out
