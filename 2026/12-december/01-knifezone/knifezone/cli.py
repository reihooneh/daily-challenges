"""Command line: knifezone <command> ... (run with --help for each command)."""

from __future__ import annotations

import argparse
import json
import math
import sys

import numpy as np

from .bench import run_bench
from .diffraction import AIRY_ZERO, best_focus, make_pupil, marechal, star_image
from .figuring import DEFAULT_STROKES, Planner
from .optics import airy_radius_arcsec, ideal_readings
from .readings import Sheet, SheetError, StrokeSpec, format_sheet, read_sheet
from .reduce import Reduction, fit_conic, reduce_readings
from .render import cross_section, plan_table, spread_text, test_card, write_output, zone_table
from .simulate import Defects, simulate_sheet
from .uncertainty import monte_carlo


def _bounded(lo: float, hi: float, kind: type = float):  # type: ignore[no-untyped-def]
    def parse(text: str) -> float:
        try:
            value = kind(text)
        except ValueError:
            raise argparse.ArgumentTypeError(f"'{text[:20]}' is not a valid number") from None
        if not (math.isfinite(value) and lo <= value <= hi):
            raise argparse.ArgumentTypeError(f"must be between {lo:g} and {hi:g}")
        return value

    return parse


def _strokes(sheet: Sheet, which: str) -> list[StrokeSpec]:
    if which == "sheet":
        if not sheet.strokes:
            raise SheetError("the sheet defines no strokes")
        return list(sheet.strokes)
    if which == "default":
        return list(DEFAULT_STROKES)
    names = {s.name for s in sheet.strokes}
    return [s for s in DEFAULT_STROKES if s.name not in names] + list(sheet.strokes)


def _planner(sheet: Sheet, red: Reduction, args: argparse.Namespace) -> Planner:
    return Planner(
        red.rho,
        sheet.obstruction,
        sheet.radius,
        sheet.roc,
        sheet.wavelength,
        _strokes(sheet, args.strokes),
        args.rate,
        args.centre_weight,
    )


def _verdict(strehl: float) -> str:
    if strehl >= 0.95:
        return "excellent"
    if strehl >= 0.8:
        return "diffraction-limited (Strehl ≥ 0.8)"
    if strehl >= 0.5:
        return "usable, but keep figuring"
    return "needs more figuring"


def cmd_reduce(args: argparse.Namespace) -> int:
    sheet = read_sheet(args.sheet)
    red = reduce_readings(sheet)
    ideal = ideal_readings(sheet.zone_radii, sheet.roc, sheet.conic, sheet.source)
    pupil = make_pupil(red.rho, red.wavefront, sheet.obstruction)
    focus, s = best_focus(pupil)
    if args.json:
        print(
            json.dumps(
                {
                    "rms_waves": red.rms,
                    "pv_waves": red.pv,
                    "strehl": s,
                    "marechal": marechal(red.rms),
                    "zones_mm": list(map(float, sheet.zone_radii)),
                    "zone_mean_mm": list(map(float, red.zone_mean)),
                    "ta_airy": list(map(float, red.ta_airy)),
                    "profile": {"rho": list(map(float, red.rho[::10])), "wave": list(map(float, red.wavefront[::10]))},
                },
                indent=2,
            )
        )
        return 0
    print(
        f"Knifezone — {sheet.diameter:g} mm f/{sheet.focal_ratio:.2f} mirror, target conic {sheet.conic:+g}, "
        f"{sheet.source} source, {len(sheet.sets)} reading set(s), λ = {sheet.wavelength:g} nm\n"
    )
    print(zone_table(sheet, red, ideal))
    print("\nWavefront across the mirror (piston and focus removed):\n")
    print(cross_section(red.rho, red.wavefront, sheet.obstruction))
    print(f"\n  RMS {red.rms:.4f} λ (1/{1 / max(red.rms, 1e-9):.0f})   P-V {red.pv:.4f} λ (1/{1 / max(red.pv, 1e-9):.1f})")
    print(f"  Strehl {s:.3f} at best focus ({focus:+.3f} λ of defocus)   Maréchal estimate {marechal(red.rms):.3f}")
    print(f"  verdict: {_verdict(s)}")
    worst = int(np.argmax(np.abs(red.ta_airy)))
    print(f"  worst zone: #{worst + 1} spreads light {abs(red.ta_airy[worst]):.2f} Airy radii from the centre of the image")
    return 0


def cmd_conic(args: argparse.Namespace) -> int:
    sheet = read_sheet(args.sheet)
    fit = fit_conic(sheet)
    print(
        f"Fitted conic constant K = {fit.conic:+.4f} ± {fit.se:.4f}   "
        f"(target {sheet.conic:+g}; {fit.iterations} Gauss-Newton steps)"
    )
    print(f"  micrometer zero {fit.offset:+.4f} mm, reduced chi-square {fit.chi2_red:.3g}")
    gap = fit.conic - sheet.conic
    if math.isfinite(fit.se) and abs(gap) <= 2 * fit.se:
        print("  within two standard errors of the target: correction is right")
    elif gap > 0 and sheet.conic < 0:
        print(f"  undercorrected: {fit.conic / sheet.conic:.0%} of the way to the target — deepen the centre")
    elif gap > 0:
        print("  flatter in the centre than the target — deepen the centre")
    else:
        print("  overcorrected: the centre is too deep — work the edge zones or return toward a sphere")
    if fit.chi2_red > 4:
        print("  the readings do not follow any single conic well: a zone or turned edge is present (see 'reduce')")
    return 0


def cmd_star(args: argparse.Namespace) -> int:
    sheet = read_sheet(args.sheet)
    red = reduce_readings(sheet)
    img = star_image(make_pupil(red.rho, red.wavefront, sheet.obstruction))
    perfect = star_image(make_pupil(red.rho, np.zeros_like(red.rho), sheet.obstruction), defocus=0.0)
    airy = airy_radius_arcsec(sheet.diameter, sheet.wavelength)
    print(f'Star image at best focus — Strehl {img.strehl:.3f}; Airy radius {airy:.2f}" for this aperture\n')
    print("   radius     this mirror        perfect           encircled energy")
    for v in (0.0, 1.0, 2.0, AIRY_ZERO, 5.0, 7.0156, 10.0, 15.0):
        i = float(np.interp(v, img.v, img.intensity))
        ip = float(np.interp(v, perfect.v, perfect.intensity))
        ee = float(np.interp(v, img.v, img.encircled))
        eep = float(np.interp(v, perfect.v, perfect.encircled))
        print(f'  {v / AIRY_ZERO * airy:>6.2f}"   {i:>8.4f} {"█" * int(i * 20):<20} {ip:>8.4f}   {ee:>6.1%} (perfect {eep:.1%})')
    return 0


def cmd_spread(args: argparse.Namespace) -> int:
    sheet = read_sheet(args.sheet)
    spread = monte_carlo(sheet, samples=args.samples, seed=args.seed)
    print("How much the readings' scatter leaves uncertain:\n")
    print(spread_text(spread))
    return 0


def cmd_plan(args: argparse.Namespace) -> int:
    sheet = read_sheet(args.sheet)
    red = reduce_readings(sheet)
    planner = _planner(sheet, red, args)
    plan = planner.plan(red.surface_nm, mu=args.mu)
    print(f"Figuring plan (Preston removal model, reference stroke 'cot' removes {args.rate:g} nm/min on average):\n")
    print(plan_table(plan))
    print(f"\n  total {plan.total:.1f} min of polishing")
    print(
        f"  RMS {plan.rms_before:.4f} λ → {plan.rms_after:.4f} λ    "
        f"Strehl {plan.strehl_before:.3f} → {plan.strehl_after:.3f} (predicted)"
    )
    print(f"  radius of curvature changes by about {plan.roc_change_mm:+.2f} mm (focus is free)")
    print("  do about half of it, then test again: real removal rates vary and overshooting is the costly mistake")
    if args.pareto:
        print("\n  time vs quality (larger penalty = less polishing):")
        print("     penalty    minutes   Strehl after")
        for mu, p in zip(np.logspace(-5, 0, 6), planner.pareto(red.surface_nm, np.logspace(-5, 0, 6)), strict=True):
            print(f"    {mu:>8.0e} {p.total:>9.1f}   {p.strehl_after:>8.3f}")
    if args.samples:
        spread = monte_carlo(sheet, samples=args.samples, seed=args.seed, planner=planner, minutes=plan.minutes)
        print("\n  robustness of the plan to reading scatter:")
        print(spread_text(spread))
    return 0


def _parse_minutes(text: str, strokes: list[StrokeSpec]) -> np.ndarray:
    names = [s.name for s in strokes]
    out = np.zeros(len(strokes))
    if len(text) > 1000:
        raise SheetError("--minutes is too long")
    for item in text.split(","):
        name, sep, val = item.strip().partition("=")
        if not sep or name not in names:
            raise SheetError(f"unknown stroke in --minutes: '{name[:24]}' (known: {', '.join(names)})")
        minutes = _bounded(0.0, 600.0)(val)
        out[names.index(name)] += minutes
    return out


def cmd_calibrate(args: argparse.Namespace) -> int:
    before = read_sheet(args.before)
    after = read_sheet(args.after)
    if (before.diameter, before.roc, before.obstruction) != (after.diameter, after.roc, after.obstruction):
        raise SheetError("the two sheets describe different mirrors")
    rb, ra = reduce_readings(before), reduce_readings(after)
    planner = _planner(before, rb, args)
    minutes = _parse_minutes(args.minutes, planner.strokes)
    k, se = planner.calibrate(rb.surface_nm, ra.surface_nm, minutes, rb.zone_rho)
    print(f"Observed removal was {k:.2f} ± {se:.2f} times the assumed rate")
    print(
        f"  → your reference stroke removes about {k * args.rate:.1f} ± {se * args.rate:.1f} nm/min; "
        f"use --rate {k * args.rate:.1f}"
    )
    if k <= 0:
        print(
            "  the change does not look like these strokes at all: check the stroke list and that both tests used the same zones"
        )
    return 0


def cmd_simulate(args: argparse.Namespace) -> int:
    defects = Defects(true_conic=args.conic, turned_edge_nm=args.edge, zone_nm=args.zone, zone_at=args.zone_at)
    sheet = simulate_sheet(
        args.diameter,
        args.roc,
        defects,
        zones=args.zones,
        sets=args.sets,
        noise_mm=args.noise,
        obstruction=args.obstruction,
        seed=args.seed,
    )
    text = format_sheet(sheet)
    if args.out == "-":
        sys.stdout.write(text)
    else:
        write_output(args.out, text, (".txt", ".fou"))
        print(f"wrote {args.out}")
    return 0


def cmd_card(args: argparse.Namespace) -> int:
    sheet = read_sheet(args.sheet)
    red = reduce_readings(sheet)
    ideal = ideal_readings(sheet.zone_radii, sheet.roc, sheet.conic, sheet.source)
    img = star_image(make_pupil(red.rho, red.wavefront, sheet.obstruction), v_max=15.0, points=601)
    plan = _planner(sheet, red, args).plan(red.surface_nm, mu=args.mu) if args.plan else None
    write_output(args.out, test_card(sheet, red, ideal, img, plan), (".svg",))
    print(f"wrote {args.out}")
    return 0


def cmd_bench(args: argparse.Namespace) -> int:
    print(run_bench(args.samples))
    return 0


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(
        prog="knifezone", description="Foucault-test reduction, star image, uncertainty and figuring plans"
    )
    sub = ap.add_subparsers(dest="command", required=True)

    def plan_opts(p: argparse.ArgumentParser) -> None:
        p.add_argument("--rate", type=_bounded(0.1, 1000.0), default=20.0, help="nm/min removed by the reference 'cot' stroke")
        p.add_argument("--strokes", choices=["default", "sheet", "both"], default="both")
        p.add_argument("--mu", type=_bounded(0.0, 10.0), default=1e-4, help="penalty on polishing time")
        p.add_argument(
            "--centre-weight",
            type=_bounded(0.0, 1.0),
            default=0.25,
            help="minimum weight near the centre (area weighting alone lets a plan dig a central hole)",
        )

    p = sub.add_parser("reduce", help="zone table, wavefront profile, RMS, P-V and Strehl")
    p.add_argument("sheet")
    p.add_argument("--json", action="store_true")
    p.set_defaults(func=cmd_reduce)
    p = sub.add_parser("conic", help="fit the conic constant with a standard error")
    p.add_argument("sheet")
    p.set_defaults(func=cmd_conic)
    p = sub.add_parser("star", help="point-spread function and encircled energy at best focus")
    p.add_argument("sheet")
    p.set_defaults(func=cmd_star)
    p = sub.add_parser("spread", help="bootstrap the readings: intervals for RMS, Strehl and conic")
    p.add_argument("sheet")
    p.add_argument("--samples", type=_bounded(10, 5000, int), default=400)
    p.add_argument("--seed", type=_bounded(0, 2**31, int), default=7)
    p.set_defaults(func=cmd_spread)
    p = sub.add_parser("plan", help="minutes of each polishing stroke that bring the figure in (NNLS)")
    p.add_argument("sheet")
    plan_opts(p)
    p.add_argument("--pareto", action="store_true", help="show polishing time against predicted Strehl")
    p.add_argument("--samples", type=_bounded(0, 5000, int), default=0, help="also test the plan against resampled readings")
    p.add_argument("--seed", type=_bounded(0, 2**31, int), default=7)
    p.set_defaults(func=cmd_plan)
    p = sub.add_parser("calibrate", help="measure your real removal rate from tests before and after a session")
    p.add_argument("before")
    p.add_argument("after")
    p.add_argument("--minutes", required=True, help="e.g. cot=10,sub@0.75=4")
    plan_opts(p)
    p.set_defaults(func=cmd_calibrate)
    p = sub.add_parser("simulate", help="write a synthetic test sheet for a mirror with known faults")
    p.add_argument("out", help="output .txt file, or - for stdout")
    p.add_argument("--diameter", type=_bounded(25, 2500), default=200.0)
    p.add_argument("--roc", type=_bounded(50, 150000), default=1600.0)
    p.add_argument("--conic", type=_bounded(-10, 10), default=-1.0, help="the mirror's true conic")
    p.add_argument("--edge", type=_bounded(-500, 500), default=0.0, help="turned edge depth, nm")
    p.add_argument("--zone", type=_bounded(-500, 500), default=0.0, help="raised ring height, nm")
    p.add_argument("--zone-at", type=_bounded(0.05, 0.95), default=0.6)
    p.add_argument("--zones", type=_bounded(3, 40, int), default=6)
    p.add_argument("--sets", type=_bounded(1, 200, int), default=8)
    p.add_argument("--noise", type=_bounded(0, 5), default=0.02, help="tester scatter, mm")
    p.add_argument("--obstruction", type=_bounded(0, 0.5), default=0.0)
    p.add_argument("--seed", type=_bounded(0, 2**31, int), default=1)
    p.set_defaults(func=cmd_simulate)
    p = sub.add_parser("card", help="write a four-panel SVG test card")
    p.add_argument("sheet")
    p.add_argument("out")
    p.add_argument("--plan", action="store_true")
    plan_opts(p)
    p.set_defaults(func=cmd_card)
    p = sub.add_parser("bench", help="timings and accuracy against reference methods")
    p.add_argument("--samples", type=_bounded(10, 2000, int), default=200)
    p.set_defaults(func=cmd_bench)
    return ap


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return int(args.func(args))
    except (SheetError, ValueError) as exc:
        print(f"knifezone: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
