# Voltfair

**Fair rooftop-solar export limits learned from smart meters alone, with the uncertainty priced in.**

Voltfair takes a few weeks of ordinary half-hourly smart-meter readings from one low-voltage street (voltage, active and reactive power at every house, plus the transformer's meter) and, without any network drawings, works out who is fed from whom, how much every span of cable resists, and how much solar each house can safely export, so that no house's voltage goes above 253 V more often than the operator allows. It also watches every span for the sudden rise in resistance that a loose or corroded neutral causes.

C++17, no dependencies. Nine subcommands, terminal tables and charts, and a one-page HTML report in an **Art Deco** style.

![The top of the HTML report](docs/report.png)

## The problem

Rooftop solar now pushes so much power back into suburban streets that voltages climb above the 230 V +10 % limit (AS 61000.3.100, EN 50160). Inverters then trip off, appliances wear out, and network operators respond with blunt rules: a flat 5 kW export cap per house, or 1.5 kW (sometimes zero) in "constrained" areas. Australian distributors are moving to **dynamic operating envelopes**: export limits that change with the conditions. Computing them needs a model of the low-voltage network, and that is the snag.

- **Who suffers.** Households with solar lose income when they are curtailed or refused a connection; the house at the end of the street suffers most; operators carry voltage complaints and safety risk.
- **What current practice gets wrong.** Low-voltage network records are notoriously poor: which house is on which branch, cable sizes and lengths are often wrong or missing. Envelopes computed on a wrong model either waste hosting capacity or let voltages run high. Data-driven methods in the literature typically learn the topology *or* the impedances, return a point estimate, and then treat it as the truth, so the envelope is over-confident exactly where the data is thin. Fixed caps ignore both the network and fairness.
- **A hidden safety issue in the same data.** A deteriorating neutral connection raises a service's loop impedance weeks before it can give someone a shock. Some distributors run proprietary smart-meter "neutral integrity" checks; there is no open tool that does it on a learned network with a calibrated false-alarm rate.

## What is new

Voltfair joins four things that are usually done separately (or not at all), and checks each one against brute force or the truth:

1. **Topology and impedances from meters alone, by exact Bayesian evidence.** A spanning tree of voltage-difference variance (Deka, Backhaus & Chertkov 2018) gives a start; a decomposable conjugate score (each meter given its parent) searches quickly; then a **joint model of all meters at once**, with the transformer's unknown true voltage integrated out by projection and every meter's calibration offset as a parameter, re-searches with the exact evidence. The joint evidence is computed from a Gram matrix of span currents in O(T·F²) instead of building the design matrix, and a test checks it against a brute-force dense build to 10⁻⁶.
2. **Change-aware learning.** A resistance step makes the data non-stationary and can drag the tree search into a wrong tree. Voltfair alternates tree search and step detection, lets a step travel with a swap during the search, and builds detected steps into the model, so limits are for the network **as it is now**.
3. **Chance-constrained, fair envelopes from a posterior.** Each meter's voltage is Gaussian in the exports (with the full joint posterior covariance of all impedances, not just per-span variances). The limits maximise either the minimum (lexicographic max-min, by progressive filling with exact bisection) or the sum of logs (proportional fairness, by a log-barrier interior-point method on second-order-cone constraints). The linearisation is corrected against the exact AC power flow, and the Bonferroni bound over meters is tightened by bisection on a Monte-Carlo check of the **joint** over-voltage chance with common random numbers.
4. **Neutral watch with a calibrated false-alarm rate.** A generalised likelihood-ratio change-point test per span, with its threshold from a day-block wild bootstrap of the span's own residuals, Bonferroni over spans.

I searched for open tools and papers doing the combination (learned topology + impedance posterior + chance-constrained fair envelopes + step detection) and found research on each piece, but no tool that does them together. The name Voltfair is not used by a known product.

## Features

| Command | What it solves |
|---|---|
| `simulate` | Synthetic street with known truth: random radial feeder, household loads and PV, transformer voltage, exact AC power flow, meter noise, 0.1 V rounding, calibration offsets, optional degrading neutral |
| `topology` | Who is fed from whom, with the conditional posterior probability of each connection and the runner-up |
| `fit` | The tree plus every span's resistance and reactance with 90 % intervals, meter offsets, and the full posterior covariance written to a model file |
| `envelope` | Fair export limits for a time of day, per house, with the predicted voltage, the AC correction, which meters bind, and Monte-Carlo over-voltage chances versus a fixed 5 kW rule |
| `hosting` | Chance of over-voltage if everyone exported the same amount, with Wilson intervals |
| `watch` | Spans whose loop resistance stepped up, the day it happened and by how much (exit code 3 on an alarm, for scripts) |
| `report` | All of it as one self-contained HTML page |
| `validate` | The calibration study below, on synthetic streets where the truth is known |
| `bench` | Timings |

## Example

`make example` simulates Elm Street (18 houses, 28 days, a loose connection on M11's span from day 16), fits it and writes the report.

```
$ ./voltfair topology examples/elm-street.csv --truth examples/elm-street-truth.feeder
TX
└─ M01  100.0% sure
   └─ M02  100.0% sure
      ├─ M03  100.0% sure  [moved by search]
      │  └─ M04  100.0% sure
      │     └─ M05  100.0% sure
      │        ├─ M06  100.0% sure
      │        └─ M09  100.0% sure
      ├─ M07  100.0% sure  [moved by search]
      │  └─ M08  100.0% sure
      ├─ M10  100.0% sure  [moved by search]
      │  └─ M11  100.0% sure  [resistance step from day 16]
      │     └─ M12  100.0% sure
      │        └─ M13  100.0% sure
      └─ M14  100.0% sure
         ├─ M15  100.0% sure  [moved by search]
         │  ├─ M16  100.0% sure
         │  └─ M18  100.0% sure
         └─ M17  100.0% sure

stage 1  spanning tree of voltage-difference variance
stage 2  per-span Bayesian search: 5 moves, log evidence 8267.5 -> 8764.2
stage 3  joint-model search: 0 moves, joint log evidence 20194.2 (3 rounds with the step test)
against the truth: 18/18 parents right; joint log evidence of the true tree 20194.2
```

Learning the tree once and testing for steps afterwards gives a wrong tree on this data (16 of 18 parents right, with M11 hung below M12 and the step blamed on M12); alternating the two fixes it.

```
$ ./voltfair envelope examples/elm-street.feeder examples/elm-street.csv
Export limits for 12:00 (transformer 245.1 ± 1.30 V over 28 days; limit 253 V; at most 5.0% chance any meter goes over)
policy proportional (max sum of log export); z 1.64 (tuned from Bonferroni 2.77 by a joint Monte Carlo check); equal share would be 1.39 kW each

M01 ███████████████████ ┊                    4.69 kW
M02 ███████████         ┊                    2.74 kW
M03 ████████            ┊                    2.01 kW
...
M11 ███                 ┊                    0.71 kW
M13 ██                  ┊                    0.62 kW

rule        total kW  smallest kW   Jain  P(over-voltage)  95% interval
----------  --------  -----------  -----  ---------------  ------------
fixed 5 kW      90.0         5.00  1.000           100.0%   99.8-100.0%
Voltfair        38.5         0.62  0.822             4.9%      4.0-5.9%
```

The fixed 5 kW rule would put some house over 253 V on essentially every sunny noon. The equal share (`--policy equal`) is 1.39 kW each, 25 kW in total; proportional fairness lets the same street export 38.5 kW (+54 %) with nobody at zero.

```
$ ./voltfair watch examples/elm-street.csv --model examples/elm-street.feeder
M11: loop resistance rose by about 0.120 ohm from day 16. Check this service's neutral connection.
```

(The simulated step was 0.12 Ω from day 16.)

## Validation

`./voltfair validate --feeders 40` (full output in [`docs/validation.txt`](docs/validation.txt)): 40 synthetic streets of 10–30 houses, 28 days each, with an exact AC power flow, 0.1 V meter noise, 0.1 V rounding and ±0.3 V calibration offsets on every meter including the transformer's. In every second street one random span's resistance steps up by 0.12 Ω halfway through.

| What | Result |
|---|---|
| Parents right: spanning-tree start → Voltfair | 67.5 % → **92.7 %** (28 of 40 trees exactly right, 0 of 40 for the start) |
| 90 % intervals for R / X contain the truth | **88.9 %** (CI 86.2–91.2) / 87.1 % (CI 84.3–89.6) |
| Median relative error of R | 1.8 % |
| True over-voltage chance at noon, target 5 % | fixed 5 kW: 75.9 %; best guess without uncertainty: 6.7 %; **Voltfair: 6.0 % ± 1.6** (5.0 % on streets whose tree was right, 8.4 % on the rest); oracle that knows the network: 4.3 % |
| Streets above twice the target | fixed 32/40, best guess 9/40, **Voltfair 7/40**, oracle 0/40 |
| Total export versus the oracle | 100.3 % |
| Resistance steps detected / dated within a day | **19/20 / 19/20**, size error median 0.0004 Ω |
| False alarms | 0 of 20 healthy streets; 1 of 653 healthy spans |

Tests (`make test`): 168 checks and 23 command-line checks, including

- power flow against the closed-form solution of a single line (real and complex cases) to 10⁻⁷ V;
- the conjugate evidence against the chain rule of one-step-ahead Student-t predictives (an exact identity) to 10⁻⁸;
- the incremental tree score against a full rescore over 60 random moves;
- the joint model's Gram-matrix evidence and posterior against a brute-force dense design with explicit projection;
- the tree search against **all 1,296 trees on 6 nodes**, exhaustively scored (agreement on every seed);
- max-min and proportional-fair limits against brute-force grids;
- 3,000 randomly mutated CSV files (every result is a parse or a clean error), plus symlinks, directories, NUL bytes, oversize lines, NaN and infinity;
- the report's CSP hash, absence of scripts, and an escaped `<script>` title.

`make check` runs the unit tests under AddressSanitizer and UndefinedBehaviorSanitizer (clean). `clang-tidy` (bugprone, cert, clang-analyzer, performance) is clean on the sources apart from string-concatenation style notes, and `shellcheck` is clean on the test script.

## Benchmark

`./voltfair bench` on one core (from [`docs/bench.txt`](docs/bench.txt)), 28 days of half-hour data:

| Meters | Learn (3 stages) | Envelope (with joint calibration) | 1000 exact AC checks | Watch (500 bootstrap draws/span) |
|---|---|---|---|---|
| 10 | 30 ms | 14 ms | 2 ms | 83 ms |
| 20 | 293 ms | 133 ms | 4 ms | 162 ms |
| 40 | 3.2 s | 0.98 s | 8 ms | 326 ms |
| 60 | 10.5 s | 3.1 s | 15 ms | 489 ms |

The joint-model search dominates learning; above 80 meters it is skipped, and it has a 30-second time budget.

## How to run

```sh
make                    # builds ./voltfair (g++ or clang++, C++17)
make test               # unit tests + command-line tests
make check              # unit tests under ASan + UBSan
make example            # Elm Street: data, fitted model, HTML report
./voltfair validate --feeders 40
```

Your own data: a CSV with the header `interval,meter,voltage_v,p_kw,q_kvar`, one row per meter per half hour, `p` and `q` positive for export, and a meter named `TX` for the transformer's LV side.

## Report style

**Art Deco**: midnight navy, brass gold and ivory; a sunburst crest drawn in SVG; panels with stepped, chamfered corners and double gold rules; condensed capitals for headings (Anton) and a geometric sans for text (Montserrat), both embedded from `assets/fonts` under the SIL Open Font License. All charts are inline SVG made by the program. Checked at 375, 768 and 1280 px: no overlapping text and no sideways page scroll (the tree and wide tables scroll inside their panel).

## Security

What is protected:

- Every input is bounded: files ≤ 64 MiB, lines ≤ 4 KiB, ≤ 200 meters, ≤ 50,000 intervals; numbers must be finite and in physical ranges (150–300 V, ±200 kW); meter names are 1–32 characters from `[A-Za-z0-9_-]`; duplicate readings, missing meters and NUL bytes are rejected or handled explicitly.
- Files are opened as regular files only, with `O_NOFOLLOW`; symlinks and directories are refused for reading and writing, and the inode is re-checked after opening.
- No shell, no `eval`, no network access, no deserialisation beyond a strict line parser. Options are whitelisted per command; a repeated option is an error.
- Running time is bounded: the joint search has a time budget and a meter cap, all iterations have caps.
- The HTML report has no scripts, loads nothing from the network, escapes all text, and carries a Content-Security-Policy of `default-src 'none'` with the one style block pinned by its SHA-256 hash.
- Built with `-D_FORTIFY_SOURCE=2 -fstack-protector-strong`, PIE and full RELRO; the tests run clean under ASan and UBSan.

Known limits: no software is completely secure, and this has not had an independent audit. The model is single-phase (one phase of a feeder, or a balanced equivalent) and assumes every node in the tree has a meter; unmetered junctions, phase mislabelling and three-phase unbalance are not modelled. The transformer's voltage is treated as independent of this street's export, and absolute voltage rests on the transformer meter's calibration (`--ref-sd`). The envelope assumes everyone exports at their limit at once (the usual worst case). The validation is on synthetic streets; real data will be messier. Voltfair is decision support for a network engineer, not a protection system.
