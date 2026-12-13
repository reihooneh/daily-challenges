"""Synthetic claimants with a known truth, for validation and the worked example.

Each synthetic person has day-by-day casual earnings from one to three employers
(seasonal, lumpy rosters with whole weeks off), is paid an allowance on what they
declared each fortnight, and leaves the kind of paper trail a real file has: the tax
office's annual total for every employer, a scattering of payslips and some bank
deposits.  Honest claimants declare exactly what they earned, so their true debt is
zero; a share of claimants under-declare in some fortnights, so theirs is not.
"""

from __future__ import annotations

import datetime as dt
import math
import random
from dataclasses import dataclass
from typing import Any

from .evidence import Case, parse_case, pay_periods
from .rules import IncomeTest, Withholding

# Illustrative rule shapes.  The income test has the structure of an Australian
# allowance (free area, then 50 % and 60 % tapers); the withholding coefficients have
# the shape of an ATO Schedule 1 "tax-free threshold claimed" scale.  Neither is a
# statement of current rates: put the official figures in your case file.
ILLUSTRATIVE_TEST: dict[str, Any] = {"base": 780.0, "thresholds": [150.0, 256.0], "rates": [0.5, 0.6]}
ILLUSTRATIVE_WITHHOLDING = [
    [361.0, 0.0, 0.0], [500.0, 0.16, 57.8462], [625.0, 0.26, 107.8462],
    [721.0, 0.18, 57.8462], [865.0, 0.189, 64.3365], [1282.0, 0.3227, 180.0385],
    [2596.0, 0.32, 176.5769], [3653.0, 0.39, 358.3077], [1e9, 0.47, 650.6154],
]
START = dt.date(2023, 7, 3)          # a Monday at the start of a financial year


def illustrative_test() -> IncomeTest:
    t = ILLUSTRATIVE_TEST
    return IncomeTest(float(t["base"]), tuple(t["thresholds"]), tuple(t["rates"]))  # type: ignore[arg-type]


def illustrative_withholding() -> Withholding:
    return Withholding(tuple((b[0], b[1], b[2]) for b in ILLUSTRATIVE_WITHHOLDING))


@dataclass
class Truth:
    incomes: list[float]             # true fortnightly income under the case's mode
    debt: float                      # true net overpayment
    honest: bool


def _toml_value(v) -> str:
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(round(float(v), 4)) if isinstance(v, float) else str(v)
    if isinstance(v, dt.date):
        return v.isoformat()
    if isinstance(v, str):
        return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'
    if isinstance(v, list):
        return "[" + ", ".join(_toml_value(x) for x in v) + "]"
    raise TypeError(type(v))


def to_toml(doc: dict) -> str:
    """Write the subset of TOML a case file uses (tables, arrays of tables, scalars)."""
    out: list[str] = []
    for key in ("case", "benefit", "withholding", "payments"):
        if key in doc:
            out.append(f"[{key}]")
            out += [f"{k} = {_toml_value(v)}" for k, v in doc[key].items()]
            out.append("")
    for emp in doc.get("employer", []):
        out.append("[[employer]]")
        out += [f"{k} = {_toml_value(v)}" for k, v in emp.items() if not isinstance(v, list)
                or (v and not isinstance(v[0], dict))]
        out.append("")
        for kind in ("payslip", "deposit"):
            for it in emp.get(kind, []):
                out.append(f"[[employer.{kind}]]")
                out += [f"{k} = {_toml_value(v)}" for k, v in it.items()]
                out.append("")
    return "\n".join(out)


# synthetic data only: a seeded PRNG is wanted for reproducibility
def generate(seed: int, fortnights: int = 26, mode: str = "earned", p_payslip: float = 0.2,
             p_deposit: float = 0.3, p_cheat: float = 0.25) -> tuple[dict, Truth]:
    rng = random.Random(seed)  # noqa: S311  # nosec B311
    test = illustrative_test()
    wh = illustrative_withholding()
    ndays = 14 * fortnights
    n_emp = rng.choice([1, 1, 2, 2, 3])
    names = rng.sample(["Harbour Cafe", "Northside Aged Care", "Gumtree Removals",
                        "Bayview Hotel", "Corner Grocer", "Eastside Cleaning"], n_emp)
    emps = []
    daily_total = [0] * ndays
    for name in names:
        s = rng.randrange(0, ndays // 3)
        e = rng.randrange(min(ndays - 1, s + 60), ndays)
        cycle = rng.choice(["weekly", "fortnightly", "monthly"])
        rate = rng.choice([28, 31, 34, 38, 45])
        # season: busy weight per day from a smooth bump, plus whole weeks off
        peak = rng.randrange(s, e + 1)
        width = rng.uniform(20, 90)
        daily = [0] * ndays
        week_off = False
        for d in range(s, e + 1):
            if (d - s) % 7 == 0:
                week_off = rng.random() < 0.25
            busy = math.exp(-0.5 * ((d - peak) / width) ** 2)
            if not week_off and rng.random() < 0.15 + 0.6 * busy:
                hours = rng.choice([3, 4, 5, 6, 7.6, 8, 10])
                daily[d] = round(hours * rate * 100)
        for d in range(ndays):
            daily_total[d] += daily[d]
        sd, ed = START + dt.timedelta(days=s), START + dt.timedelta(days=e)
        anchor = sd - dt.timedelta(days=rng.randrange(0, 7)) if cycle != "monthly" \
            else dt.date(sd.year, sd.month, 1)
        periods = pay_periods(cycle, anchor, sd, ed)
        gross = []
        for per in periods:
            a, b = (per.first - START).days, (per.last - START).days
            gross.append(sum(daily[a:b + 1]))
        emp: dict[str, Any] = {"name": name, "start": sd, "end": ed, "cycle": cycle,
                               "first_period_start": anchor,
               "max_daily_gross": float(rate * 12), "ato_total": sum(gross) / 100.0,
               "payslip": [], "deposit": []}
        for per, g in zip(periods, gross, strict=False):
            u = rng.random()
            if u < p_payslip:
                emp["payslip"].append({"period_start": per.start, "gross": g / 100.0})
            elif u < p_payslip + p_deposit:
                emp["deposit"].append({"period_start": per.start,
                                       "net": wh.net_cents(g, cycle) / 100.0})
        emps.append((emp, periods, gross, daily))

    # true fortnightly income under the attribution mode
    incomes = [0.0] * fortnights
    for _emp, periods, gross, daily in emps:
        for per, g in zip(periods, gross, strict=False):
            a, b = (per.first - START).days, (per.last - START).days
            for d in range(a, b + 1):
                f = d // 14
                incomes[f] += (g / (b - a + 1) if mode == "apportioned" else daily[d]) / 100.0
    cheat = rng.random() < p_cheat
    declared = []
    for y in incomes:
        if cheat and y > 0 and rng.random() < 0.4:
            declared.append(round(y * rng.choice([0.0, 0.3, 0.5]), 2))
        else:
            declared.append(round(y, 2))
    paid = [round(test.payment(v), 2) for v in declared]
    debt = sum(pd - test.payment(y) for pd, y in zip(paid, incomes, strict=False))
    doc = {
        "case": {"name": f"Synthetic claimant {seed}", "start": START, "fortnights": fortnights,
                 "mode": mode},
        "benefit": dict(ILLUSTRATIVE_TEST),
        "withholding": {"brackets": ILLUSTRATIVE_WITHHOLDING},
        "payments": {"paid": paid, "declared": declared},
        "employer": [e for e, *_ in emps],
    }
    return doc, Truth(incomes, debt, not cheat or declared == [round(y, 2) for y in incomes])


def synthetic_case(seed: int, **kw) -> tuple[Case, Truth]:
    doc, truth = generate(seed, **kw)
    return parse_case(doc), truth
