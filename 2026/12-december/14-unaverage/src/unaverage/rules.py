"""Benefit income tests and PAYG withholding schedules as exact piecewise-linear rules.

Two kinds of rule live here:

* ``IncomeTest`` - the fortnightly means test of an allowance: a maximum rate,
  a free area and one or more taper rates.  Its payment function
  ``p(y) = max(0, base - R(y))`` is piecewise linear in the fortnight's income ``y``
  and is compiled into explicit breakpoints and slopes, which the optimiser needs.

* ``Withholding`` - a PAYG-style tax withholding schedule of the form
  ``round(a*x - b)`` on weekly-equivalent earnings, used to turn a net bank deposit
  back into the set of gross pays that could have produced it.

Both are checked statically (``audit``) for the properties the rest of the program
relies on and for traps a policy reader would care about.
"""

from __future__ import annotations

import itertools
import math
from dataclasses import dataclass, field
from decimal import ROUND_HALF_UP, Decimal

MAX_MONEY = 10_000_000.0  # nothing in a single fortnight or pay period comes near this
CYCLES = ("weekly", "fortnightly", "monthly")


class RuleError(ValueError):
    """A rule set that cannot be used."""


def _finite(name: str, value: float, lo: float, hi: float) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise RuleError(f"{name} must be a number")
    v = float(value)
    if not math.isfinite(v) or v < lo or v > hi:
        raise RuleError(f"{name} must be a finite number in [{lo}, {hi}], got {value!r}")
    return v


@dataclass(frozen=True)
class IncomeTest:
    """``p(y) = max(0, base - sum_i rates[i] * clip(y - thresholds[i], 0, width_i))``.

    ``rates[i]`` is the marginal reduction applying between ``thresholds[i]`` and the
    next threshold (or without limit for the last one), as in the Social Security
    Guide's description of allowance income tests.
    """

    base: float
    thresholds: tuple[float, ...]
    rates: tuple[float, ...]

    def __post_init__(self) -> None:
        _finite("base", self.base, 0.01, 100_000.0)
        if not 1 <= len(self.thresholds) <= 12 or len(self.thresholds) != len(self.rates):
            raise RuleError("need 1-12 thresholds and the same number of taper rates")
        prev = -1.0
        for i, (t, r) in enumerate(zip(self.thresholds, self.rates, strict=False)):
            _finite(f"thresholds[{i}]", t, 0.0, 100_000.0)
            _finite(f"rates[{i}]", r, 0.0, 2.0)
            if t <= prev:
                raise RuleError("thresholds must be strictly increasing")
            prev = t
        if sum(self.rates) == 0:
            raise RuleError("at least one taper rate must be positive")

    def reduction(self, y: float) -> float:
        total = 0.0
        for i, (t, r) in enumerate(zip(self.thresholds, self.rates, strict=False)):
            upper = self.thresholds[i + 1] if i + 1 < len(self.thresholds) else math.inf
            total += r * max(0.0, min(y, upper) - t)
        return total

    def payment(self, y: float) -> float:
        return max(0.0, self.base - self.reduction(max(0.0, y)))

    @property
    def cutoff(self) -> float:
        """Smallest fortnightly income at which the payment reaches zero."""
        acc = 0.0
        for i, (t, r) in enumerate(zip(self.thresholds, self.rates, strict=False)):
            upper = self.thresholds[i + 1] if i + 1 < len(self.thresholds) else math.inf
            span = upper - t
            if r > 0 and acc + r * span >= self.base:
                return t + (self.base - acc) / r
            acc += r * span
        raise RuleError("payment never reaches zero (last taper rate is zero)")

    def segments(self) -> list[tuple[float, float, float]]:
        """``(start, end, slope)`` of the payment on [0, cutoff]; slope 0 beyond the cutoff.

        Thresholds past the cutoff are dropped, so every segment is non-empty.
        """
        cut = self.cutoff
        pts = [0.0] + [t for t in self.thresholds if 0.0 < t < cut] + [cut]
        segs = []
        for a, b in itertools.pairwise(pts):
            slope = (self.payment(b) - self.payment(a)) / (b - a)
            segs.append((a, b, slope if abs(slope) > 1e-15 else 0.0))
        return segs


def _round_half_up(x: float) -> int:
    return int(Decimal(repr(x)).quantize(Decimal(1), rounding=ROUND_HALF_UP))


@dataclass(frozen=True)
class Withholding:
    """Weekly coefficients ``(upper_exclusive, a, b)``: withhold ``round(a*x - b)`` where
    ``x`` is weekly earnings in whole dollars plus 99 cents (the ATO Schedule 1 recipe).

    Fortnightly pay is withheld as twice the weekly amount on half the pay; monthly
    pay as 13/3 of the weekly amount on 3/13 of the pay.
    """

    brackets: tuple[tuple[float, float, float], ...]
    _uppers: tuple[float, ...] = field(init=False, repr=False, compare=False)

    def __post_init__(self) -> None:
        if not 1 <= len(self.brackets) <= 40:
            raise RuleError("need 1-40 withholding brackets")
        prev = 0.0
        for i, br in enumerate(self.brackets):
            if len(br) != 3:
                raise RuleError(f"bracket {i} must be [upper, a, b]")
            up = _finite(f"brackets[{i}].upper", br[0], 0.0, 1e9)
            _finite(f"brackets[{i}].a", br[1], 0.0, 0.95)
            _finite(f"brackets[{i}].b", br[2], -1e6, 1e6)
            if up <= prev:
                raise RuleError("withholding bracket upper limits must increase")
            prev = up
        object.__setattr__(self, "_uppers", tuple(float(b[0]) for b in self.brackets))

    def weekly(self, dollars: int) -> int:
        """Withholding for weekly earnings of ``dollars`` whole dollars."""
        x = dollars + 0.99
        for up, a, b in self.brackets:
            if x < up:
                return max(0, _round_half_up(a * x - b))
        up, a, b = self.brackets[-1]
        return max(0, _round_half_up(a * x - b))

    # ---- per-cycle helpers -------------------------------------------------
    @staticmethod
    def _weekly_dollar(cents: int, cycle: str) -> int:
        if cycle == "weekly":
            return cents // 100
        if cycle == "fortnightly":
            return cents // 200
        if cycle == "monthly":
            # weekly equivalent = monthly * 3 / 13, cents ignored
            return (cents * 3) // 1300
        raise RuleError(f"unknown pay cycle {cycle!r}")

    @staticmethod
    def _scale(w: int, cycle: str) -> int:
        if cycle == "weekly":
            return w
        if cycle == "fortnightly":
            return 2 * w
        return _round_half_up(w * 13 / 3)

    def withheld_cents(self, gross_cents: int, cycle: str) -> int:
        d = self._weekly_dollar(gross_cents, cycle)
        return 100 * self._scale(self.weekly(d), cycle)

    def net_cents(self, gross_cents: int, cycle: str, deductions_cents: int = 0) -> int:
        return gross_cents - self.withheld_cents(gross_cents, cycle) - deductions_cents

    def gross_candidates(self, net_cents: int, cycle: str, deductions_cents: int = 0,
                         max_gross_cents: int = 100_000_000) -> list[int]:
        """Every gross pay (in cents) whose deposit would be exactly ``net_cents``.

        Withholding is constant while the weekly-equivalent whole-dollar amount ``d``
        is constant, so for each ``d`` there is at most one matching gross:
        ``g = net + deductions + W(d)``, valid if it maps back to ``d``.  Net pay
        is *not* monotone at cent resolution (rounding makes it step down by up to a
        dollar), so more than one gross can match; all are returned.
        """
        if net_cents < 0 or deductions_cents < 0:
            raise RuleError("net pay and deductions must be non-negative")
        target = net_cents + deductions_cents
        if target > max_gross_cents:
            raise RuleError("deposit too large")
        amax = max(b[1] for b in self.brackets)
        per = {"weekly": 100, "fortnightly": 200, "monthly": 1300 / 3}[cycle]
        d_lo = int(target // per) - 2
        d_hi = math.ceil(target / ((1 - amax) * per)) + 2
        out: list[int] = []
        for d in range(max(0, d_lo), d_hi + 1):
            g = target + 100 * self._scale(self.weekly(d), cycle)
            if g <= max_gross_cents and self._weekly_dollar(g, cycle) == d:
                out.append(g)
        return sorted(set(out))


@dataclass
class Audit:
    cutoff: float
    bands: list[dict]
    warnings: list[str]


def audit(test: IncomeTest, wh: Withholding | None = None) -> Audit:
    """Static analysis of a rule set.

    Reports every income band with the benefit taper, the withholding marginal rate
    and the combined effective marginal rate on gross earnings; warns about poverty
    traps (combined rate >= 100 %), withholding brackets that jump at a boundary
    and rates that fall as income rises.
    """
    warns: list[str] = []
    cut = test.cutoff
    for i, r in enumerate(test.rates):
        if r >= 1.0:
            warns.append(f"taper {i} withdraws {r:.0%} of each extra dollar: working more never pays")
    bands: list[dict] = []
    edges = {0.0, cut}
    edges.update(t for t in test.thresholds if t < cut)
    wh_edges: list[float] = []
    if wh is not None:
        # fortnightly earnings -> weekly equivalent x/2: bracket uppers double
        wh_edges = [2 * u for u, _, _ in wh.brackets[:-1]]
        edges.update(e for e in wh_edges if e < 2 * cut + 1000)
        prev_a = None
        for (up, a, b), nxt in zip(wh.brackets, wh.brackets[1:], strict=False):
            jump = (nxt[1] * up - nxt[2]) - (a * up - b)
            if abs(jump) > 1.0:
                warns.append(f"withholding jumps by ${jump:.2f} a week at ${up:.0f}")
            if prev_a is not None and a < prev_a - 1e-12:
                warns.append(f"withholding marginal rate falls to {a:.1%} below ${up:.0f}/week")
            prev_a = a
    pts = sorted(e for e in edges if e >= 0)
    pts.append(pts[-1] + 500.0)
    for lo, hi in itertools.pairwise(pts):
        mid = 0.5 * (lo + hi)
        h = 1e-3
        taper = -(test.payment(mid + h) - test.payment(mid - h)) / (2 * h) if mid > h else 0.0
        wrate = 0.0
        if wh is not None:
            wk = mid / 2.0
            for up, a, _ in wh.brackets:
                if wk < up:
                    wrate = a
                    break
            else:
                wrate = wh.brackets[-1][1]
        combined = taper + wrate
        bands.append({"from": lo, "to": hi, "taper": taper, "withholding": wrate,
                      "combined": combined})
        if combined >= 1.0:
            warns.append(f"between ${lo:.0f} and ${hi:.0f} a fortnight an extra dollar earned "
                         f"leaves {1 - combined:+.0%} after taper and withholding")
    return Audit(cut, bands, warns)
