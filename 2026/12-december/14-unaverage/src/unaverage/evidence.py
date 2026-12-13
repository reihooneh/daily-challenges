"""Reading and validating a case file.

A case is one person's benefit history over a run of fortnights plus every piece of
evidence about what they earned: the tax office's annual total for each employer,
any payslips, any bank deposits of net pay, and a plausible ceiling on a day's pay.
The file format is TOML (parsed by the standard library's ``tomllib``, which never
executes anything).  Every field is checked for type, range and consistency, and
unknown keys are rejected so a typo cannot silently drop evidence.
"""

from __future__ import annotations

import calendar
import datetime as dt
import math
import os
import stat
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from .rules import CYCLES, MAX_MONEY, IncomeTest, RuleError, Withholding

MAX_FILE_BYTES = 1_000_000
MAX_FORTNIGHTS = 260          # ten years
MAX_EMPLOYERS = 20
MAX_PERIODS = 600             # per employer
MAX_NAME = 80
MODES = ("earned", "apportioned")


class CaseError(ValueError):
    """The case file is unreadable, malformed or inconsistent."""


@dataclass
class Period:
    start: dt.date          # nominal first day of the pay period
    first: dt.date          # first day worked-able (clipped to employment)
    last: dt.date           # last day (inclusive, clipped)

    @property
    def days(self) -> int:
        return (self.last - self.first).days + 1


@dataclass
class Employer:
    name: str
    start: dt.date
    end: dt.date
    cycle: str
    max_daily: float
    ato_total: float | None
    periods: list[Period]
    payslips: dict[int, float] = field(default_factory=dict)
    deposits: dict[int, tuple[float, float]] = field(default_factory=dict)  # net, deductions


@dataclass
class Case:
    name: str
    start: dt.date
    fortnights: int
    mode: str
    test: IncomeTest
    withholding: Withholding | None
    paid: list[float]
    declared: list[float] | None
    other_income: list[float]
    employers: list[Employer]
    raised_debt: float | None = None

    def fortnight_days(self, f: int) -> tuple[dt.date, dt.date]:
        a = self.start + dt.timedelta(days=14 * f)
        return a, a + dt.timedelta(days=13)

    @property
    def end(self) -> dt.date:
        return self.fortnight_days(self.fortnights - 1)[1]


# --------------------------------------------------------------------------- io
def read_bounded(path: str | os.PathLike[str], limit: int = MAX_FILE_BYTES) -> bytes:
    """Read a regular file of at most ``limit`` bytes (no devices, FIFOs or dirs)."""
    p = Path(path)
    try:
        st = os.stat(p)
    except OSError as exc:
        raise CaseError(f"cannot open {p.name!r}: {exc.strerror}") from None
    if not stat.S_ISREG(st.st_mode):
        raise CaseError(f"{p.name!r} is not a regular file")
    if st.st_size > limit:
        raise CaseError(f"{p.name!r} is larger than {limit} bytes")
    with open(p, "rb") as fh:
        data = fh.read(limit + 1)
    if len(data) > limit:
        raise CaseError(f"{p.name!r} is larger than {limit} bytes")
    return data


def load_case(path: str | os.PathLike[str]) -> Case:
    return parse_case_text(read_bounded(path).decode("utf-8-sig", errors="strict"))


def parse_case_text(text: str) -> Case:
    if len(text) > MAX_FILE_BYTES:
        raise CaseError("case text too large")
    try:
        doc = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        raise CaseError(f"not valid TOML: {exc}") from None
    return parse_case(doc)


# ------------------------------------------------------------------- checkers
def _keys(where: str, d: Any, allowed: set[str], required: frozenset[str] | set[str] = frozenset()) -> dict:
    if not isinstance(d, dict):
        raise CaseError(f"{where} must be a table")
    extra = set(d) - allowed
    if extra:
        raise CaseError(f"{where}: unknown key(s) {sorted(extra)}")
    missing = set(required) - set(d)
    if missing:
        raise CaseError(f"{where}: missing key(s) {sorted(missing)}")
    return d


def _num(where: str, v: Any, lo: float = 0.0, hi: float = MAX_MONEY) -> float:
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        raise CaseError(f"{where} must be a number")
    x = float(v)
    if not math.isfinite(x) or x < lo or x > hi:
        raise CaseError(f"{where} must be in [{lo}, {hi}], got {v!r}")
    return x


def _int(where: str, v: Any, lo: int, hi: int) -> int:
    if isinstance(v, bool) or not isinstance(v, int) or not lo <= v <= hi:
        raise CaseError(f"{where} must be a whole number in [{lo}, {hi}]")
    return v


def _date(where: str, v: Any) -> dt.date:
    if isinstance(v, dt.datetime):
        raise CaseError(f"{where} must be a date without a time")
    if isinstance(v, dt.date):
        d = v
    elif isinstance(v, str) and len(v) == 10:
        try:
            d = dt.date.fromisoformat(v)
        except ValueError:
            raise CaseError(f"{where} is not a YYYY-MM-DD date") from None
    else:
        raise CaseError(f"{where} must be a date")
    if not dt.date(1990, 1, 1) <= d <= dt.date(2100, 12, 31):
        raise CaseError(f"{where} is outside 1990-2100")
    return d


def _text(where: str, v: Any) -> str:
    if not isinstance(v, str) or not 1 <= len(v) <= MAX_NAME:
        raise CaseError(f"{where} must be text of 1-{MAX_NAME} characters")
    if any(ord(c) < 32 or 0x7F <= ord(c) < 0xA0 or c in "  " for c in v):
        raise CaseError(f"{where} contains control characters")
    return v


def _money_list(where: str, v: Any, n: int) -> list[float]:
    if not isinstance(v, list) or len(v) != n:
        raise CaseError(f"{where} must be a list of {n} amounts")
    return [_num(f"{where}[{i}]", x) for i, x in enumerate(v)]


def _add_month(d: dt.date, months: int = 1) -> dt.date:
    y, m = divmod(d.month - 1 + months, 12)
    year, month = d.year + y, m + 1
    return dt.date(year, month, min(d.day, calendar.monthrange(year, month)[1]))


def pay_periods(cycle: str, anchor: dt.date, start: dt.date, end: dt.date) -> list[Period]:
    """Pay periods of a cycle anchored at ``anchor`` that touch [start, end], clipped."""
    if anchor > start:
        raise CaseError("first_period_start must not be after the employment start")
    out: list[Period] = []
    k = 0
    while True:
        if cycle == "monthly":
            ps, nxt = _add_month(anchor, k), _add_month(anchor, k + 1)
        else:
            step = 7 if cycle == "weekly" else 14
            ps = anchor + dt.timedelta(days=step * k)
            nxt = ps + dt.timedelta(days=step)
        pe = nxt - dt.timedelta(days=1)
        k += 1
        if ps > end:
            break
        if pe >= start:
            out.append(Period(ps, max(ps, start), min(pe, end)))
            if len(out) > MAX_PERIODS:
                raise CaseError(f"more than {MAX_PERIODS} pay periods for one employer")
        if k > 20_000:
            raise CaseError("pay-period anchor is too far before the employment start")
    return out


# ---------------------------------------------------------------------- parse
def parse_case(doc: dict) -> Case:
    """Validate a parsed case document; every problem becomes a ``CaseError``."""
    try:
        return _parse_case(doc)
    except RuleError as exc:
        raise CaseError(str(exc)) from None


def _parse_case(doc: dict) -> Case:
    _keys("file", doc, {"case", "benefit", "withholding", "payments", "employer"},
          {"case", "benefit", "payments"})
    c = _keys("[case]", doc["case"],
              {"name", "start", "fortnights", "mode", "raised_debt", "other_income"},
              {"name", "start", "fortnights"})
    name = _text("case.name", c["name"])
    start = _date("case.start", c["start"])
    nf = _int("case.fortnights", c["fortnights"], 1, MAX_FORTNIGHTS)
    mode = c.get("mode", "earned")
    if mode not in MODES:
        raise CaseError(f"case.mode must be one of {MODES}")
    raised = _num("case.raised_debt", c["raised_debt"]) if "raised_debt" in c else None
    other = _money_list("case.other_income", c["other_income"], nf) if "other_income" in c \
        else [0.0] * nf

    b = _keys("[benefit]", doc["benefit"], {"base", "thresholds", "rates"},
              {"base", "thresholds", "rates"})
    if not isinstance(b["thresholds"], list) or not isinstance(b["rates"], list):
        raise CaseError("benefit.thresholds and benefit.rates must be lists")
    test = IncomeTest(b["base"], tuple(b["thresholds"]), tuple(b["rates"]))

    wh = None
    if "withholding" in doc:
        w = _keys("[withholding]", doc["withholding"], {"brackets"}, {"brackets"})
        if not isinstance(w["brackets"], list) or not all(isinstance(r, list) for r in w["brackets"]):
            raise CaseError("withholding.brackets must be a list of [upper, a, b]")
        wh = Withholding(tuple(tuple(r) for r in w["brackets"]))

    pmt = _keys("[payments]", doc["payments"], {"paid", "declared"})
    declared = _money_list("payments.declared", pmt["declared"], nf) if "declared" in pmt else None
    if "paid" in pmt:
        paid = _money_list("payments.paid", pmt["paid"], nf)
    elif declared is not None:
        paid = [round(test.payment(d + o), 2) for d, o in zip(declared, other, strict=False)]
    else:
        raise CaseError("payments needs 'paid', 'declared' or both")
    for i, p in enumerate(paid):
        if p > test.base + 0.005:
            raise CaseError(f"payments.paid[{i}] exceeds the maximum rate")

    case_end = start + dt.timedelta(days=14 * nf - 1)
    emps_raw = doc.get("employer", [])
    if not isinstance(emps_raw, list) or len(emps_raw) > MAX_EMPLOYERS:
        raise CaseError(f"employer must be a list of at most {MAX_EMPLOYERS} tables")
    employers: list[Employer] = []
    seen: set[str] = set()
    for i, e in enumerate(emps_raw):
        where = f"employer[{i}]"
        _keys(where, e, {"name", "start", "end", "cycle", "first_period_start", "max_daily_gross",
                         "ato_total", "payslip", "deposit"},
              {"name", "start", "end", "cycle", "max_daily_gross"})
        ename = _text(f"{where}.name", e["name"])
        if ename in seen:
            raise CaseError(f"two employers are called {ename!r}")
        seen.add(ename)
        es, ee = _date(f"{where}.start", e["start"]), _date(f"{where}.end", e["end"])
        if ee < es:
            raise CaseError(f"{where}: end is before start")
        if es < start or ee > case_end:
            raise CaseError(f"{where}: employment must lie inside the case window "
                            f"{start} to {case_end}")
        cycle = e["cycle"]
        if cycle not in CYCLES:
            raise CaseError(f"{where}.cycle must be one of {CYCLES}")
        anchor = _date(f"{where}.first_period_start", e.get("first_period_start", es))
        periods = pay_periods(cycle, anchor, es, ee)
        emp = Employer(ename, es, ee, cycle, _num(f"{where}.max_daily_gross", e["max_daily_gross"],
                                                    1.0, 20_000.0),
                       _num(f"{where}.ato_total", e["ato_total"]) if "ato_total" in e else None,
                       periods)
        index = {p.start: k for k, p in enumerate(periods)}
        index.update({p.first: k for k, p in enumerate(periods)})
        for kind in ("payslip", "deposit"):
            items = e.get(kind, [])
            if not isinstance(items, list) or len(items) > MAX_PERIODS:
                raise CaseError(f"{where}.{kind} must be a list of at most {MAX_PERIODS} tables")
            for j, it in enumerate(items):
                w2 = f"{where}.{kind}[{j}]"
                if kind == "payslip":
                    _keys(w2, it, {"period_start", "gross"}, {"period_start", "gross"})
                else:
                    _keys(w2, it, {"period_start", "net", "deductions"}, {"period_start", "net"})
                ps = _date(f"{w2}.period_start", it["period_start"])
                if ps not in index:
                    raise CaseError(f"{w2}: {ps} is not the start of one of {ename}'s pay periods")
                k = index[ps]
                if kind == "payslip":
                    if k in emp.payslips:
                        raise CaseError(f"{w2}: second payslip for the same period")
                    emp.payslips[k] = _num(f"{w2}.gross", it["gross"])
                else:
                    if wh is None:
                        raise CaseError("deposits need a [withholding] schedule to undo tax")
                    if k in emp.deposits:
                        raise CaseError(f"{w2}: second deposit for the same period")
                    emp.deposits[k] = (_num(f"{w2}.net", it["net"]),
                                       _num(f"{w2}.deductions", it.get("deductions", 0.0)))
        employers.append(emp)

    return Case(name, start, nf, mode, test, wh, paid, declared, other, employers, raised)
