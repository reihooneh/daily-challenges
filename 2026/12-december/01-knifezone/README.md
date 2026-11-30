# Knifezone

**Reads a telescope mirror through a Foucault knife edge, says how sharp its stars will be (with error bars), and plans the polishing strokes that fix it.**

People who grind their own telescope mirrors test them with a knife edge and a Couder mask: for each ring-shaped zone of the mirror they slide the knife along the axis until that zone goes grey, and write the reading down. Knifezone turns those columns of numbers into the shape of the glass to a few nanometres. It then works out what that shape does to a star, how much of that answer the scatter in the readings leaves uncertain, and which polishing strokes, for how many minutes each, would bring the mirror in. When you test again after a session, it measures how fast *your* glass actually came off, so the next plan uses your real rate.

## Features

| Command | What it solves |
|---|---|
| `reduce` | Exact zonal reduction: readings → slope errors → surface profile, best-fit piston and focus removed. Zone table, a text cross-section of the wavefront, RMS, P-V, Strehl and each zone's transverse aberration in Airy radii |
| `conic` | Gauss-Newton fit of the conic constant the mirror actually has, with a standard error, and whether it is under- or overcorrected |
| `star` | The star image: radial point-spread function and encircled energy at best focus (a Hankel transform with Bessel functions), next to a perfect mirror's |
| `spread` | Bootstrap over reading sets: 90 % intervals for RMS, Strehl and conic, and the chance the mirror is diffraction-limited |
| `plan` | Preston-equation removal footprints for nine strokes (or your own), and the best minutes of each by non-negative least squares, with a time–quality curve and a check of the plan against resampled readings |
| `calibrate` | Measures your real removal rate from tests before and after a session, comparing like with like through the zonal measurement |
| `simulate` | Writes a test sheet for a mirror with a known conic, turned edge and zone, from exact ray geometry |
| `card` | A four-panel SVG test card: wavefront, readings vs ideal, star image and plan |
| `bench` | Accuracy against reference answers and timings for every stage |

## Example

The example sheet is an 8-inch f/4.5 mirror that is about three quarters parabolised and has a slightly turned edge, read eight times on a moving-source tester.

```
$ python -m knifezone reduce examples/eight-inch-f45.txt
Knifezone — 203.2 mm f/4.50 mirror, target conic -1, moving source, 8 reading set(s), λ = 550 nm

 zone   radius   reading ± SE        ideal     Δ (mm)      glass     TA/Airy
    1    27.2mm   -1.329 ± 0.007     -1.650    +0.321     +46.8 nm    -1.64  ← outside Airy disc
    2    47.0mm   -1.150 ± 0.010     -1.247    +0.097      +4.3 nm    -0.95
    3    60.7mm   -0.663 ± 0.009     -0.844    +0.180     -30.4 nm    -2.11  ← outside Airy disc
    4    71.8mm   -0.474 ± 0.006     -0.441    -0.034     -47.6 nm    +0.26
    5    81.5mm   -0.172 ± 0.005     -0.037    -0.135     -31.3 nm    +1.79  ← outside Airy disc
    6    90.1mm    0.160 ± 0.007      0.366    -0.206      +3.6 nm    +3.13  ← outside Airy disc
    7    97.9mm    0.545 ± 0.008      0.769    -0.223     +48.0 nm    +3.72  ← outside Airy disc

Wavefront across the mirror (piston and focus removed):

+0.304 λ │                           ███████
         │█                       █████████████                       █
         │██                    █████████████████                    ██
         │███                 █████████████████████                 ███
         │████             ███████████████████████████             ████
+0.000 λ │─────────────────────────────────────────────────────────────
         │     ██████████                               ██████████
         │      ███████                                   ███████
         │        ███                                       ███
         │
-0.304 λ │
         └edge                        centre                       edge

  RMS 0.1351 λ (1/7)   P-V 0.4785 λ (1/2.1)
  Strehl 0.467 at best focus (-0.005 λ of defocus)   Maréchal estimate 0.487
  verdict: needs more figuring
  worst zone: #7 spreads light 3.72 Airy radii from the centre of the image
```

```
$ python -m knifezone conic examples/eight-inch-f45.txt
Fitted conic constant K = -0.7628 ± 0.0309   (target -1; 7 Gauss-Newton steps)
  micrometer zero -1.5265 mm, reduced chi-square 71.1
  undercorrected: 76% of the way to the target — deepen the centre
  the readings do not follow any single conic well: a zone or turned edge is present (see 'reduce')
```

```
$ python -m knifezone plan examples/eight-inch-f45.txt --pareto --samples 300
Figuring plan (Preston removal model, reference stroke 'cot' removes 20 nm/min on average):

  sub@0.00      1.7 min  ███████▃
  sub@0.35      7.0 min  ██████████████████████████████
  sub@0.55      3.6 min  ███████████████▂

  total 12.4 min of polishing
  RMS 0.1351 λ → 0.0498 λ    Strehl 0.467 → 0.906 (predicted)
  radius of curvature changes by about +0.19 mm (focus is free)
  do about half of it, then test again: real removal rates vary and overshooting is the costly mistake

  time vs quality (larger penalty = less polishing):
     penalty    minutes   Strehl after
       1e-05      12.4      0.906
       1e-04      12.4      0.906
       1e-03      12.2      0.906
       1e-02      10.6      0.901
       1e-01       5.6      0.875
       1e+00       3.4      0.818

  robustness of the plan to reading scatter:
  300 resamples (bootstrap over reading sets)
  RMS wavefront   0.1351 λ   90% interval 0.1315 – 0.1380
  Strehl ratio    0.467     90% interval 0.450 – 0.487
  conic constant  -0.761    90% interval -0.787 – -0.736
  P(Strehl ≥ 0.8) 0%
  Strehl 0 ┤                 ▁█▄                    ├ 1
  after the plan  0.907     90% interval 0.898 – 0.914   P(≥ 0.8) 100%
```

After a session of `sub@0.00` 1 min, `sub@0.35` 4 min and `sub@0.55` 2 min, the mirror was tested again (the second example sheet was made with the glass coming off at 0.7 times the assumed rate):

```
$ python -m knifezone calibrate examples/eight-inch-f45.txt examples/eight-inch-after-session.txt \
      --minutes "sub@0.00=1,sub@0.35=4,sub@0.55=2"
Observed removal was 0.67 ± 0.04 times the assumed rate
  → your reference stroke removes about 13.4 ± 0.8 nm/min; use --rate 13.4
```

`python -m knifezone card examples/eight-inch-f45.txt card.svg --plan` draws the test card ([example](examples/test-card.svg)):

![Test card](examples/test-card.svg)

## Run and test

Needs Python 3.11+ and NumPy (pinned in `pyproject.toml`). No SciPy: the Bessel functions, quadrature, NNLS and fitting are written out.

```
pip install numpy==2.5.3 pytest==9.1.1
python -m knifezone --help
python -m knifezone reduce examples/eight-inch-f45.txt
python -m knifezone simulate my-test.txt --diameter 254 --roc 2540 --conic -0.8 --edge 40
python -m pytest -q          # 87 tests
ruff check . && bandit -r knifezone
```

### Writing your own sheet

```
mirror diameter=203.2 roc=1828.8 conic=-1 source=moving obstruction=0.18 wavelength=550
zones  0 38.4 54.31 66.51 76.8 85.87 94.06 101.6     # Couder-mask edges, mm
set    -1.3066 -1.1244 -0.6708 -0.4686 -0.1924 0.1785 0.5527
set    ...                                           # one knife reading per zone, mm
stroke ring70 tool=0.35 length=0.10 offset=0.70 sweep=0.05   # optional extra strokes
```

`source=fixed` if your light source stays still while the knife moves. Stroke sizes are fractions of the mirror's radius.

## Benchmark

`python -m knifezone bench` on the build machine:

| Check | Result |
|---|---|
| Reduction vs true surface, 6 / 10 / 20 / 40 zones (exact rays, no noise) | 4.10 / 2.59 / 0.71 / 0.26 nm worst error |
| Conic fit on a pure K = −0.85 mirror | −0.850000 |
| Encircled energy of a perfect pupil at the 1st / 2nd dark ring | 0.83776 / 0.90990 (closed form 0.83778 / 0.90993) |
| Strehl vs Maréchal, primary spherical 0.022 / 0.045 / 0.089 λ rms | 0.9804 / 0.9237 / 0.7240 (0.9805 / 0.9241 / 0.7292) |
| NNLS vs exhaustive 81³ grid | 0.074903 vs 0.076798 (NNLS finds the true optimum between grid points) |

| Stage | Time |
|---|---|
| reduce one sheet | 0.23 ms |
| fit conic | 0.49 ms |
| Strehl at best focus | 1.4 ms |
| star image, 1201 radii | 20 ms |
| 9 stroke footprints | 313 ms |
| NNLS plan with quality check | 3.2 ms |
| brute force, 3 strokes on a 41³ grid | 235 ms |
| bootstrap, 200 resamples | 594 ms |

The tests also check the conic standard error is honest (in 60 noisy simulations at least 85 % land within two standard errors of the truth), that NNLS meets the KKT optimality conditions, and that calibration recovers a known removal rate.

## Security

What is protected:

- **Input files** are opened without following symlinks, must be regular files under 256 KB, and must be strict UTF-8. Lines, zones, sets and strokes are all capped.
- **Every value is parsed against a fixed grammar** and checked against a physical range (diameter, f-ratio, conic, wavelength, readings, stroke sizes). NaN, infinity, over-long tokens and control characters are rejected with the line number. Nothing is ever evaluated: no `eval`, no pickle, no shell.
- **Output files** (`card`, `simulate`) must end in `.svg` or `.txt`, go into an existing folder, are written with `O_NOFOLLOW`, and never replace a symlink, directory or other non-regular file. SVG text is HTML-escaped.
- **Work is bounded**: Monte Carlo samples are capped at 5,000 and stop at a 30-second budget; grids have fixed sizes; the NNLS and Gauss-Newton loops have iteration limits.
- **One pinned dependency** (NumPy), and `ruff` (with the bandit `S` rules) and `bandit` report nothing.

Known limits: no software is completely secure, and this is a single-user command-line tool, not a hardened service. A sheet within the limits can still ask for a slow but bounded computation. The optics are a model too: the Preston footprints assume a rigid tool with even pressure, so treat minutes as a starting point and use `calibrate`.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the maths, references and design decisions.
