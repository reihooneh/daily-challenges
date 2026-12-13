"""Command line: ``python -m unaverage <command> ...``."""

from __future__ import annotations

import argparse
import os
import stat
import sys
from pathlib import Path

import numpy as np

from . import __version__
from .analysis import analyse, parse_payslip_arg, request_list, verdict, with_payslips
from .evidence import CaseError, load_case
from .model import Infeasible, averaged_incomes, debt_bounds, debt_of, ribbon
from .report import audit_text, histogram, html_report, money, ribbon_chart, table
from .rules import audit
from .sampler import SamplerError, sample
from .synth import generate, to_toml
from .validate import benchmark, run_study, summary


def _safe_output(path: str) -> Path:
    """Refuse to write through symlinks or onto anything but a regular file."""
    p = Path(path)
    if len(str(p)) > 4096:
        raise CaseError("output path too long")
    if p.is_symlink():
        raise CaseError("refusing to write through a symbolic link")
    if p.exists() and not stat.S_ISREG(os.stat(p).st_mode):
        raise CaseError("output exists and is not a regular file")
    if not p.parent.is_dir():
        raise CaseError("output folder does not exist")
    return p


def _write(path: str, text: str) -> None:
    p = _safe_output(path)
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(p, flags, 0o644)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(text)


def cmd_rules(a) -> None:
    case = load_case(a.case)
    print(audit_text(audit(case.test, case.withholding)))


def cmd_average(a) -> None:
    case = load_case(a.case)
    ya = averaged_incomes(case)
    rows = []
    for f in range(case.fortnights):
        d0, _ = case.fortnight_days(f)
        dec = case.declared[f] + case.other_income[f] if case.declared is not None else float("nan")
        rows.append([d0.isoformat(), money(dec), money(ya[f]), money(case.paid[f]),
                     money(case.paid[f] - case.test.payment(ya[f]))])
    print(table(["fortnight", "declared", "averaged", "paid", "averaging says owed"], rows,
                {1, 2, 3, 4}))
    print(f"\nIncome averaging gives a net debt of {money(debt_of(case, ya))}.")
    if case.declared is not None:
        print("It spreads each employer's annual total evenly over the employment period, "
              "ignoring what was declared fortnight by fortnight.")


def cmd_bounds(a) -> None:
    case = load_case(a.case)
    b = debt_bounds(case, time_limit=a.time_limit)
    print(f"Smallest debt any history matching the documents gives: {money(b.low.debt)}"
          f"  [{b.low.status}, {b.low.nodes} nodes]")
    print(f"Largest debt any history matching the documents gives:  {money(b.high.debt)}"
          f"  [{b.high.status}, {b.high.nodes} nodes]")
    if b.low.debt - b.low.proven > 0.01 or b.high.proven - b.high.debt > 0.01:
        print(f"(time limit reached: proven range {money(b.low.proven)} to {money(b.high.proven)})")
    print(f"Solved in {b.seconds:.2f} s.\n")
    v = verdict(case, b, None)
    print(f"{v.headline}.\n{v.detail}\n")
    if b.high.leverage:
        rows = [[lab, f"{val:+.3f}"] for lab, val in b.high.leverage[:8]]
        print(table(["evidence the largest debt leans on", "$ per $"], rows, {1}))
    req = request_list(case, b)
    if req:
        print("\nPayslips most worth asking for (pay that differs most between the extremes):")
        for lab, d in req:
            print(f"  {lab}: {money(d)}")


def cmd_ribbon(a) -> None:
    case = load_case(a.case)
    from .analysis import Analysis  # local: only for the chart's data holder
    rb = ribbon(case)
    ya = averaged_incomes(case)
    post = sample(case, draws=a.draws, chains=2, seed=a.seed) if a.posterior else None
    dummy = Analysis(case, audit(case.test, case.withholding), ya, debt_of(case, ya), None, rb,
                     None, post, None)  # type: ignore[arg-type]
    print(ribbon_chart(dummy))


def cmd_posterior(a) -> None:
    case = load_case(a.case)
    p = sample(case, prior=a.prior, draws=a.draws, chains=a.chains, seed=a.seed,
               use_declared=not a.ignore_declared)
    print(f"Prior: {p.prior}   free dimensions: {p.dims}   draws: {p.debts.size}   "
          f"split R-hat: {p.rhat:.3f}   ESS: {p.ess:.0f}   ({p.seconds:.1f} s)")
    print(f"Debt: median {money(p.q50)}, 90% interval {money(p.q05)} to {money(p.q95)}, "
          f"mean {money(p.mean)}")
    print(f"Chance of any debt over 50 cents: {100 * p.p_positive:.1f}%")
    if p.rhat > 1.05:
        print(f"Warning: the chains have not mixed well (R-hat {p.rhat:.2f}); run with more --draws.")
    marks = {"averaging": debt_of(case, averaged_incomes(case))}
    if case.raised_debt is not None:
        marks["raised"] = case.raised_debt
        print(f"Chance the debt is at least the {money(case.raised_debt)} raised: "
              f"{100 * (p.p_raised or 0):.1f}%")
    print()
    print(histogram(p.debts, marks))


def cmd_whatif(a) -> None:
    case = load_case(a.case)
    slips = [parse_payslip_arg(case, s) for s in a.payslip]
    before = debt_bounds(case, time_limit=a.time_limit)
    after = debt_bounds(with_payslips(case, slips), time_limit=a.time_limit)
    print(table(["", "smallest debt", "largest debt", "width"],
                [["now", money(before.low.debt), money(before.high.debt),
                  money(before.high.debt - before.low.debt)],
                 ["with the payslip(s)", money(after.low.debt), money(after.high.debt),
                  money(after.high.debt - after.low.debt)]], {1, 2, 3}))


def cmd_report(a) -> None:
    case = load_case(a.case)
    an = analyse(case, prior=a.prior, draws=a.draws, seed=a.seed, time_limit=a.time_limit)
    _write(a.output, html_report(an))
    print(f"{an.verdict.headline}. Report written to {a.output}")


def cmd_validate(a) -> None:
    def progress(r: dict) -> None:
        print(f"  case {r['case']:>3} {r['mode']:<11} truth {money(r['truth']):>11}  "
              f"averaging {money(r['averaging']):>11}  bounds [{money(r['low'])}, {money(r['high'])}]"
              f"  posterior {money(r['q50'])} [{money(r['q05'])}, {money(r['q95'])}]", flush=True)
    st = run_study(a.n, a.seed, time_limit=a.time_limit, draws=a.draws, progress=progress)
    print()
    print(table(["measure", "result"], [[k, v] for k, v in summary(st)]))


def cmd_bench(a) -> None:
    rows = benchmark(fortnights=tuple(a.fortnights))
    print(table(["fortnights", "pieces", "build ms", "ribbon ms", "bounds s", "B&B nodes", "exact",
                 "posterior s", "dims"],
                [[str(r["fortnights"]), str(r["pieces"]), f"{r['build_ms']:.1f}",
                  f"{r['ribbon_ms']:.0f}", f"{r['bounds_s']:.2f}", str(r["nodes"]),
                  "yes" if r["exact"] else f"±{money(r['gap'])}", f"{r['posterior_s']:.1f}",
                  str(r["dims"])] for r in rows], set(range(9)) - {6}))


def cmd_example(a) -> None:
    doc, _ = generate(a.seed, mode=a.mode)
    doc["case"]["name"] = f"Example claimant {a.seed}"
    case_ = doc["case"]
    from .evidence import parse_case
    c = parse_case(doc)
    case_["raised_debt"] = round(max(0.0, debt_of(c, averaged_incomes(c))), 2)
    _write(a.output, to_toml(doc))
    print(f"Example case written to {a.output}")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="unaverage", description=(
        "Check a welfare overpayment debt against the evidence: exact bounds, "
        "a posterior and a verdict, instead of income averaging."))
    ap.add_argument("--version", action="version", version=f"unaverage {__version__}")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def add(name: str, fn, helptext: str, case: bool = True) -> argparse.ArgumentParser:
        p = sub.add_parser(name, help=helptext, description=helptext)
        if case:
            p.add_argument("case", help="case file (TOML)")
        p.set_defaults(fn=fn)
        return p

    add("rules", cmd_rules, "audit the income test and withholding schedule")
    add("average", cmd_average, "reproduce the income-averaging calculation")
    p = add("bounds", cmd_bounds, "exact smallest and largest debt the documents allow")
    p.add_argument("--time-limit", type=float, default=15.0)
    p = add("ribbon", cmd_ribbon, "fortnight-by-fortnight chart of the incomes the evidence allows")
    p.add_argument("--posterior", action="store_true", help="add the posterior median")
    p.add_argument("--draws", type=int, default=300)
    p.add_argument("--seed", type=int, default=1)
    p = add("posterior", cmd_posterior, "how likely each debt is (hit-and-run Monte Carlo)")
    p.add_argument("--prior", choices=["gamma", "flat", "steady"], default="gamma")
    p.add_argument("--draws", type=int, default=1500)
    p.add_argument("--chains", type=int, default=4)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--ignore-declared", action="store_true",
                   help="leave the person's fortnightly declarations out of the posterior")
    p = add("whatif", cmd_whatif, "how much a payslip you could obtain would narrow the debt")
    p.add_argument("--payslip", action="append", required=True,
                   help="'Employer name|period start YYYY-MM-DD|gross' (repeatable)")
    p.add_argument("--time-limit", type=float, default=15.0)
    p = add("report", cmd_report, "write a self-contained HTML report")
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--prior", choices=["gamma", "flat", "steady"], default="gamma")
    p.add_argument("--draws", type=int, default=1500)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--time-limit", type=float, default=15.0)
    p = add("validate", cmd_validate, "synthetic claimants with known truth", case=False)
    p.add_argument("--n", type=int, default=12)
    p.add_argument("--seed", type=int, default=100)
    p.add_argument("--draws", type=int, default=300)
    p.add_argument("--time-limit", type=float, default=5.0)
    p = add("bench", cmd_bench, "timings", case=False)
    p.add_argument("--fortnights", type=int, nargs="+", default=[13, 26, 52])
    p = add("example", cmd_example, "write a synthetic example case file", case=False)
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--seed", type=int, default=7)
    p.add_argument("--mode", choices=["earned", "apportioned"], default="earned")

    args = ap.parse_args(argv)
    for name, lo, hi in (("draws", 10, 20000), ("n", 1, 500), ("time_limit", 0.1, 3600)):
        v = getattr(args, name, None)
        if v is not None and not lo <= v <= hi:
            ap.error(f"--{name.replace('_', '-')} must be between {lo} and {hi}")
    if getattr(args, "fortnights", None) and not all(1 <= f <= 260 for f in args.fortnights):
        ap.error("--fortnights must be between 1 and 260")
    try:
        args.fn(args)
    except Infeasible as exc:
        print("The evidence contradicts itself. These items cannot all be true:", file=sys.stderr)
        for c in exc.conflict:
            print(f"  - {c}", file=sys.stderr)
        return 3
    except (CaseError, SamplerError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    except BrokenPipeError:
        return 0
    except UnicodeDecodeError:
        print("error: the case file is not UTF-8 text", file=sys.stderr)
        return 2
    np.seterr(all="warn")
    return 0
