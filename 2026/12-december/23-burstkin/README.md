# Burstkin

**Water-main breaks beget breaks. Burstkin learns by how much, from a utility's own break log,
and uses it to forecast, to send crews to the right mains after a break, and to choose what to
replace.**

## The problem

Every year water utilities repair hundreds of thousands of main breaks. Each one means people
without water, boil-water notices, flooded streets, sinkholes and lost treated water. Utilities
choose which mains to renew mostly by age, material and past break counts, and the statistical
tools they use (Poisson and Weibull regressions, the Linear Extended Yule Process) treat a main's
breaks as either independent or self-reinforcing *only on that one main*.

Field crews know something those models leave out: **breaks cluster in space and time.** Shutting
and refilling a main sends pressure surges through the area, digging disturbs the ground and the
pipes next to it, and a corroded stretch tends to fail in several places within weeks. A break
on one main raises the risk on its neighbours for a while. Ignoring that has three costs:

* forecasts are too sure of themselves, because breaks come in bursts, not one at a time;
* nobody gets told, after a break, which *nearby* mains are now at many times their usual risk;
* replacement plans undervalue the mains whose breaks set off their neighbours.

There is a second, quieter error. Most mains were laid decades before anyone kept a break log.
"Breaks divided by age" counts years nobody watched, and makes old mains look safer than they
are (left truncation).

## What Burstkin does differently

It models a network's breaks as a **spatial self-exciting (Hawkes) point process** on the pipe
graph: a Weibull ageing hazard per kilometre with material, diameter and a monthly stress index
(frost, soil drying), fitted only over the years actually recorded, plus aftershocks on the same
main and on every main within a radius, decaying in time and distance. As far as I could find,
no open tool fits this kind of model to water mains, checks it, and turns it into crew watch lists
and replacement plans.

## Features

| Command | Sub-problem it solves |
|---|---|
| `fit` | Maximum likelihood by EM over who-caused-what, accelerated by SQUAREM; 90 % intervals from the observed information; a replay test of whether breaks beget breaks (plus an optional parametric-bootstrap likelihood ratio); the network's cascade spectral radius |
| `check` | Time-rescaling Kolmogorov-Smirnov test, calibration by material and age band, and a replay check of how clustered the record is under each model |
| `forecast` | Breaks per year and per main for the next years, with 90 % bands that include parameter uncertainty (exact cluster simulation), a text map and a blueprint SVG |
| `watch` | After a new break: each nearby main's chance of breaking in the next *n* days, before and after, so leak-detection crews go to the right streets |
| `plan` | Which mains to replace for a budget: cascade multipliers make the benefit exact and separable, an exact knapsack picks the set, compared with oldest-first and most-breaks-first and re-solved under parameter draws |
| `map` | Text map of recorded breaks per km and rates per material |
| `simulate` | Synthetic towns with a known truth, for testing and teaching |
| `validate` | The simulation study below |
| `bench` | Timings |

Outputs are terminal tables, a text map, a record-plus-forecast timeline and SVG drawings in a
**Blueprint (cyanotype)** style: white linework on Prussian blue, a drafting grid, a title block,
scale bar and north arrow, with no fonts or images loaded.

## Example

`examples/riverton.net` is a synthetic town (706 mains, 78 km, 379 breaks over 2009-2023) made by
`simulate --seed 7`. Its true values are in `burstkin/simulate.lua` (`M.TRUTH`), so you can see
how close the fit gets: true `k` 1.7, aftershocks on the same main 0.30, per neighbour 0.045,
reach 35 m, decay 8 per year.

```
$ lua5.4 burstkin.lua fit examples/riverton.net
706 mains, 77.8 km, 379 breaks from 2009-01-01 to 2023-12-30; 3731 neighbour pairs within 150 m
EM: 6 iterations, converged, log-likelihood -1047.63 (never decreased)

  parameter                           estimate  90% interval
  ----------------------------------  --------  ----------------
  ageing shape k                          1.49  1.13 to 1.95
  ...
  stress effect gamma                    0.332  0.159 to 0.506
  aftershocks on same main               0.311  0.265 to 0.365
  aftershocks per neighbour (at 0 m)    0.0421  0.0343 to 0.0516
  neighbour reach (m)                     30.1  21.1 to 43.1
  aftershock decay (per year)             7.84  6.7 to 9.18

Do breaks set off more breaks? 131 breaks came within 30 days and 100 m of an earlier one;
  199 replays without aftershocks gave 7-19 (90%): replay test p = 0.005
  likelihood ratio 956.9 (chi-bar mixture p = < 0.0001, which runs liberal; see README)
Each break leaves 0.55 more on average (cascade spectral radius 0.57: cascades die out)
Share of recorded breaks that were aftershocks: 55%; median delay 32 days
```

```
$ lua5.4 burstkin.lua check examples/riverton.net        (excerpt)
  model                  KS D       p
  breaks beget breaks  0.0343   0.757
  plain ageing         0.0798  0.0151
```

```
$ lua5.4 burstkin.lua forecast examples/riverton.net      (excerpt)
  2022  ##############                                   18
  2023  ##############                                   18
  2024  =========------------|----------------           28  (90%: 11-48) forecast
  2025  ==========--------------|---------------------   31  (90%: 12-58) forecast
  2026  ===========-------------|-------------------     32  (90%: 14-56) forecast
  total over 3 years: 91 expected (90%: 55-135)

  main   mat   mm  laid    m  past  expected  P(>=1)
  P0367  CI   150  1959  111     2      0.89     46%     <- broke twice in the last 5 weeks
  P0165  AC   100  1959  125     0      0.50     29%
```

```
$ lua5.4 burstkin.lua watch examples/riverton.net --break P0165 --date 2024-01-10
New break on P0165 (AC, 100 mm, laid 1959) on 2024-01-10: risk over the next 30 days
  main   mat  dist m  P(break) before  after   risk
  P0165  AC        0             0.7%  15.6%  x24.7
  P0167  AC        0             0.4%   2.8%   x7.8
  P0127  AC        0             0.6%   3.0%   x5.1
  ...
  P0202  CI       97             0.3%   0.5%   x1.5
Expected follow-on breaks within 30 days: 0.33 (including later generations)
```

```
$ lua5.4 burstkin.lua plan examples/riverton.net --budget 2000000 --svg plan.svg   (excerpt)
Budget $2000000 over 10 years: 42 mains chosen, $1999452 spent (exact: proven optimal, 664061 nodes)
Expected breaks in the next 10 years with no replacements: 283
  rule                            avoided  spent $
  cascade-aware plan (this tool)     50.7  1999452
  plan from a plain ageing model     50.3  1999848
  oldest mains first                 22.6  1994783
  most breaks per km first           22.8  1973455
Under 30 parameter draws the chosen plan avoids 54.0 breaks (90%: 41.8-69.3)
```

`examples/plan.svg` and `examples/forecast.svg` are the blueprint drawings for this town.

## Input format

```
window 2009-01 2023-12                        # record window, whole months
stress 2009-01 0.85                           # monthly stress index (optional)
cost 150 520                                  # replacement $/m up to 150 mm (optional)
pipe P0001 0 0 120 0 CI 150 1958 [removed=2021-06] [length=118.5]
break 2012-07-14 P0001
```

Coordinates are metres on any local grid. Materials are free codes; the most common one is the
reference level.

## Validation

`lua5.4 burstkin.lua validate --reps 40 --null 40`: 40 synthetic towns of about 470 mains with
aftershocks (a 3-year burn-in before each record starts, so the record opens mid-cascade as a
real one does) and 40 towns without. Three-year futures are simulated from the truth.

Simulation study: 40 synthetic towns (221 breaks each on average), 40 without aftershocks.

| Parameter | 90 % interval covers the truth | Bias | RMSE |
|---|---|---|---|
| ageing shape k (log) | 34/40 (85 %) | +0.049 | 0.220 |
| stress effect gamma | 39/40 (98 %) | +0.029 | 0.116 |
| aftershocks on same main (log) | 38/40 (95 %) | -0.011 | 0.112 |
| aftershocks per neighbour (log) | 35/40 (88 %) | -0.074 | 0.172 |
| aftershock decay (log) | 35/40 (88 %) | -0.001 | 0.117 |
| neighbour reach (log) | 40/40 (100 %) | -0.047 | 0.237 |
| log(diameter) effect | 32/40 (80 %) | -0.021 | 0.330 |

| Test for aftershocks (5 % level) | Power (40 towns with) | False alarms (40 towns without) |
|---|---|---|
| **Replay test, 99 replays (what `fit` reports)** | **100 %** | **2 %** |
| Likelihood ratio with the chi-bar mixture | 100 % | 38 % |

Time-rescaling KS test at 5 %: rejects 0 % of the fitted models and 72 % of the plain ageing
models.

| Three-year forecast of each main (2,049 future breaks) | Poisson log score (higher is better) | Future breaks on the top 10 % of mains |
|---|---|---|
| **Breaks beget breaks (this tool)** | **-6,690** | **24 %** |
| Plain ageing model | -6,817 | 21 % |
| Each main's own break rate (common practice) | -9,638 | 18 % |

| Replacement rule, budget 5 % of network value, 10 years | Breaks avoided per town (true model) |
|---|---|
| **Cascade-aware plan (this tool)** | **29.9** |
| Plan from a plain ageing model | 28.9 |
| Oldest mains first | 17.6 |
| Most breaks per km first | 15.6 |

What this shows, honestly:

* The aftershock parameters are recovered with little bias, and the intervals cover the truth
  80-100 % of the time against a target of 90 % (with 40 towns one standard error is about 5
  points). The ageing shape and the diameter effect fall short (85 % and 80 %): with about 220
  breaks a town, the Gaussian approximation is optimistic for them, and the breaks inherited from
  before the record starts are counted as ageing. Profile-likelihood intervals would be the fix.
* **The textbook boundary test is unreliable here.** The chi-bar mixture likelihood ratio (Self &
  Liang) raised false alarms in far more than 5 % of the towns without aftershocks, because the
  decay rate and reach are undefined under the null and the maximum over them inflates the
  statistic (Davies' problem). Burstkin therefore leads with the replay test, which is a Monte
  Carlo test at the fitted plain model, and offers `--boot N` for a parametric-bootstrap
  likelihood ratio.
* Forecasts beat both baselines on the Poisson log score and put more of the future breaks on
  the mains they flag.
* Replacement plans avoid far more breaks than the usual rules of thumb. In these grid towns the
  cascade multipliers vary little between mains, so the cascade-aware plan is only slightly better
  than a plan from a plain ageing model; it matters more where connectivity differs (dense
  centres, long isolated mains).

The tests (`test/test_burstkin.lua`, 32 of them) check the log-likelihood against a brute-force
evaluation with Simpson quadrature (to 1e-5), the exposure integral per main, the kernel mass,
EM monotonicity and a zero gradient at the optimum, SQUAREM against plain EM, the Poisson score
equation, cluster simulation against the cascade algebra (3,000 futures), uniform rescaled gaps
under the true model, the multiplier equation and exact additivity of plan benefits, the two-main
spectral radius in closed form, branch and bound against brute force on 250 knapsacks, the spatial
hash against brute force, and the special functions against tabulated values.

## Run and test

```sh
lua5.4 burstkin.lua help
lua5.4 burstkin.lua fit examples/riverton.net
lua5.4 burstkin.lua plan examples/riverton.net --budget 2000000 --svg plan.svg
lua5.4 test/test_burstkin.lua        # 32 tests, about a minute
luacheck burstkin burstkin.lua test  # 0 warnings
```

Lua 5.4 and nothing else: no libraries, no LuaRocks. Without a `lua5.4` binary,
`python3 tools/lua.py burstkin.lua ...` runs the same code on lupa's embedded Lua 5.4
(`pip install lupa`).

## Benchmark

`lua burstkin.lua bench` on one core of a 2.1 GHz Xeon, under lupa's embedded Lua 5.4, for the
example-sized town (706 mains, 379 breaks):

| Step | Time |
|---|---|
| parse network file | 0.013 s |
| build model (neighbours, cells, pairs) | 0.36 s |
| log-likelihood x 100 | 0.82 s |
| EM fit with SQUAREM | 3.7 s |
| plain ageing fit | 0.48 s |
| observed information (numerical Hessian) | 3.0 s |
| forecast, 400 futures x 3 years | 6.8 s |
| time-rescaling KS test | 0.006 s |
| exact replacement plan (5 % budget) | 0.22 s |

The full validation study (80 towns, two fits each, plus replays) takes about 14 minutes.

## Security

Burstkin reads files that may come from outside your team, so it treats them as hostile:

* **Nothing is executed.** The network file is parsed field by field with Lua patterns; there is no
  `load`, `dofile` or `require` of user data, and no shell commands anywhere.
* **Every value is bounded.** File size (20 MB), line length, field count, numbers of pipes,
  breaks, months and materials, coordinate, length, diameter, year, stress and cost ranges; NaN and
  infinity are rejected. Ids are 1-32 safe characters, so nothing odd reaches the SVG, which also
  escapes every string it writes.
* **Regular files only.** Inputs must open and seek (directories, FIFOs and devices fail); outputs
  must be relative paths of safe characters with no `..`, ending in `.svg` or `.net`.
* **Bounded work.** Neighbour pairs, parent pairs, EM iterations, simulation events per future,
  knapsack nodes and every command-line number have hard caps; explosive parameter draws are
  rejected instead of simulated.
* **Errors, not crashes.** Every command runs under `pcall`; the fuzz tests feed 3,000 random and
  mutated files and hostile command lines and require a clean error each time.
* **No secrets, no network, no dependencies** beyond Lua itself.

Known limits: no software is hack-proof. Lua patterns are linear-time here, but a 20 MB file with
millions of near-duplicate neighbours could still take minutes (bounded by the caps above). The
output path check cannot see symbolic links, so do not run it in a directory where someone else
can plant one. The statistical limits are in the Validation section: treat the mixture p-value
as a rough guide and the plan's assumptions (stated in `plan.lua`) as assumptions.

## How it was chosen

Eight candidate ideas, scored 1-5 on novelty, seriousness, technical depth, usefulness and wow:

| Idea | Nov | Ser | Depth | Use | Wow |
|---|---|---|---|---|---|
| **Water-main breaks as a spatial Hawkes process (this)** | 4 | 5 | 5 | 5 | 4 |
| Heat-health warning thresholds by extreme-value theory | 3 | 5 | 4 | 4 | 3 |
| Lift-outage-aware step-free routing in train stations | 4 | 4 | 4 | 4 | 3 |
| Antibiogram pooling for small hospitals | 3 | 5 | 4 | 4 | 3 |
| Low-voltage feeder hosting capacity for rooftop solar | 3 | 4 | 5 | 4 | 3 |
| Wage-underpayment audit from rosters and award rules | 4 | 4 | 4 | 4 | 3 |
| GNSS spoofing detection from receiver logs | 3 | 4 | 4 | 3 | 4 |
| Landslide early warning from rainfall thresholds | 3 | 5 | 3 | 4 | 3 |

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the model, the algorithms, references and trade-offs.
