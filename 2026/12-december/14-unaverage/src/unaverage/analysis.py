"""Putting the pieces together: the averaging baseline, the exact bounds, the
posterior, a verdict on a raised debt, and 'what if this payslip turned up'."""

from __future__ import annotations

import copy
import datetime as dt
import math
from dataclasses import dataclass

import numpy as np

from .evidence import Case, CaseError
from .model import Bounds, averaged_incomes, build_polytope, debt_bounds, debt_of, ribbon
from .rules import MAX_MONEY, Audit, audit
from .sampler import Posterior, sample


def money(x: float) -> str:
    """$1,234.56 with a leading minus sign for credits."""
    if not math.isfinite(x):
        return "n/a"
    s = f"${abs(x):,.2f}"
    return f"-{s}" if x < -0.004 else s


@dataclass
class Verdict:
    code: str       # impossible | unproven | supported | none
    headline: str
    detail: str


def verdict(case: Case, b: Bounds, post: Posterior | None) -> Verdict:
    raised = case.raised_debt
    lo, hi = b.low.proven, b.high.proven
    if raised is None:
        return Verdict("none", "No debt was raised in this case file",
                       f"The evidence allows any net debt from {money(lo)} to {money(hi)}.")
    if raised > hi + 0.005:
        return Verdict(
            "impossible", f"The {money(raised)} debt cannot be right",
            f"No income history that matches every document gives a debt above {money(hi)}. "
            "The figure must rest on an assumption the evidence contradicts, such as income "
            "averaging." + (f" The documents do prove a debt of at least {money(lo)}." if lo > 0.005 else ""))
    if raised <= lo + 0.005:
        return Verdict(
            "supported", f"The evidence proves a debt of at least {money(lo)}",
            f"Every income history that matches the documents gives a debt of {money(lo)} or "
            f"more, so the {money(raised)} raised is supported by the evidence alone.")
    p = "" if post is None or post.p_raised is None else (
        f" Under the {post.prior} prior the chance the real debt is {money(raised)} or more is "
        f"{100 * post.p_raised:.1f}%.")
    return Verdict(
        "unproven", f"The evidence does not establish the {money(raised)} debt",
        f"Income histories that match every document give debts anywhere from {money(lo)} to "
        f"{money(hi)}; {money(raised)} is one possibility, not a finding.{p}")


@dataclass
class Analysis:
    case: Case
    audit: Audit
    averaged: np.ndarray
    averaged_debt: float
    declared_debt: float | None
    ribbon: np.ndarray
    bounds: Bounds
    posterior: Posterior | None
    verdict: Verdict


def analyse(case: Case, prior: str = "gamma", draws: int = 1500, chains: int = 4, seed: int = 1,
            time_limit: float = 15.0, posterior: bool = True) -> Analysis:
    poly = build_polytope(case)
    b = debt_bounds(case, poly, time_limit=time_limit)
    rb = ribbon(case, poly)
    ya = averaged_incomes(case)
    post = sample(case, prior=prior, draws=draws, chains=chains, seed=seed) if posterior else None
    dd = debt_of(case, np.asarray(case.declared) + np.asarray(case.other_income)) \
        if case.declared is not None else None
    return Analysis(case, audit(case.test, case.withholding), ya, debt_of(case, ya), dd, rb, b,
                    post, verdict(case, b, post))


def parse_payslip_arg(case: Case, text: str) -> tuple[int, int, float]:
    """'Employer name|YYYY-MM-DD|gross' -> (employer, period, gross)."""
    parts = text.split("|")
    if len(parts) != 3 or len(text) > 200:
        raise CaseError("a payslip is written 'Employer name|YYYY-MM-DD|gross'")
    name, day, gross = (p.strip() for p in parts)
    for e, emp in enumerate(case.employers):  # noqa: B007 - e is used after the loop
        if emp.name == name:
            break
    else:
        raise CaseError(f"no employer called {name!r}")
    try:
        when = dt.date.fromisoformat(day)
        g = float(gross)
    except ValueError:
        raise CaseError("payslip date must be YYYY-MM-DD and gross a number") from None
    if not math.isfinite(g) or not 0 <= g <= MAX_MONEY:
        raise CaseError("payslip gross out of range")
    for p, per in enumerate(emp.periods):
        if when in (per.start, per.first):
            return e, p, g
    raise CaseError(f"{day} is not the start of one of {name}'s pay periods")


def with_payslips(case: Case, slips: list[tuple[int, int, float]]) -> Case:
    new = copy.deepcopy(case)
    for e, p, g in slips:
        new.employers[e].payslips[p] = g
    return new


def request_list(case: Case, b: Bounds, top: int = 5) -> list[tuple[str, float]]:
    """Pay periods whose totals differ most between the two extreme histories:
    the payslips most worth asking an employer for."""
    poly = build_polytope(case)
    diffs: dict[tuple[int, int], float] = {}
    for i, v in enumerate(poly.vars):
        key = (v.emp, v.period)
        diffs[key] = diffs.get(key, 0.0) + float(b.high.x[i] - b.low.x[i])
    ranked = sorted(((abs(d), k) for k, d in diffs.items()
                     if k[1] not in case.employers[k[0]].payslips), reverse=True)
    out = []
    for d, (e, p) in ranked[:top]:
        if d < 0.01:
            break
        emp = case.employers[e]
        out.append((f"{emp.name}, pay period starting {emp.periods[p].start}", d))
    return out
