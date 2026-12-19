# Spanreckon

**Reads a steel bridge's strain gauges and inspection records, works out how likely each welded detail is to be cracking, and plans which details to inspect, when and how, within the crew hours you have.**

## The problem

Thousands of road and rail bridges built in the 1960s–80s are welded steel. Every lorry that crosses them flexes the steel a little, and at the toe of a weld (the end of a cover plate, a stiffener, a gusset) those small cycles slowly grow a crack. Fatigue cracks grow silently for decades and then quickly. A crack that runs through a main girder can drop a span, as in the Point Pleasant (1967) and Mianus River (1983) collapses, or close a major bridge for months, as with the Hernando de Soto Bridge in 2021.

Current practice handles this with two blunt tools:

- **A design check.** Miner's rule on the Eurocode/AASHTO S-N curve gives a "safe life". Many old details are already past it. That says nothing about whether *this* weld is cracked today. It only says it might be.
- **Fixed-interval inspection.** For example, hands-on every 24 months (the US NBIS rule for fracture-critical members), whatever each detail's traffic, category and history. Crews spend hours on welds that are almost certainly fine and come back too seldom to the few that matter. An inspection that finds nothing is filed away, although it is real evidence that the crack is small.

Researchers have known how to do better for twenty years: risk-based inspection planning with probabilistic fracture mechanics and Bayesian updating (Straub & Faber; Moan; DNV-RP-C210 offshore). But it lives in papers and expensive offshore software. No open tool lets a bridge owner go from their *own* strain record and inspection log to a defensible schedule.

Spanreckon does that whole chain:

1. **Strain record → stress spectrum.** Rainflow counting per gauge, following ASTM E1049, scaled to a year of traffic.
2. **Spectrum → crack growth.** Paris-law fracture mechanics, calibrated so that it reproduces the EN 1993-1-9 S-N curve for the detail's category.
3. **Inspection history → updated belief.** Every "nothing found" and every measured crack updates what we believe about each detail's flaw, stress and material. Detection probability curves (POD) are part of the model, and the bridge-wide traffic growth is shared by all details.
4. **Belief → plan.** For every detail and every policy (no inspection, fixed intervals, or "inspect when the annual risk passes p"), it prices the expected lifetime cost of inspections, repairs and fractures, including renewed details. Then it chooses one policy per detail to minimise total cost within the crew-hour budget and the risk target.

> Spanreckon is a planning aid, not a structural assessment. Fatigue-critical decisions need a qualified engineer. The bridge in `examples/` is fictional, and its strain record is simulated.

## Features

| Command | What it solves |
|---|---|
| `check` | Validates the bridge file and prints every value the model will use, including the calibrated crack-growth constants. |
| `spectrum` | Rainflow stress-range histograms per detail, equivalent stress range, and the EN 1993-1-9 Miner check that current practice uses ("past safe life"). |
| `life` | Probability that each detail's crack is critical by each year, with no inspections, plus a yearly risk strip against the target. |
| `update` | What past inspections say: posterior crack depth today, the year each crack becomes critical (90 % intervals) and the 10-year fracture probability, before and after. |
| `plan` | The cheapest policy per detail that keeps annual risk under the target within the crew budget, an inspection timeline, and a comparison with "visual every 2 years" and with doing nothing. |
| `report` | All of the above as one self-contained HTML page (strict CSP, no scripts). |
| `synth` | Simulates a strain record from lorry traffic on a span (axle loads, influence lines, dynamics, noise) for trying the tool. |
| `validate` | Checks every layer against a published example, brute force, crude Monte Carlo, subset simulation, importance sampling, simulated truth and lifecycle simulation. |
| `bench` | Timings for each stage. |

What is inside (details and references in [HOW-IT-WORKS.md](HOW-IT-WORKS.md)):

- **Rainflow counting** (ASTM E1049-85 four-point method) with a hysteresis gate, cross-checked against an independent brute-force reservoir counter.
- **Fracture mechanics.** A Paris law with a finite-plate edge-crack geometry factor and a BS 7910-style weld-toe magnification. Separating variables gives an *exact* crack size for any load history from one precomputed integral G(a).
- **S-N calibration.** The Paris constant's distribution is moment-matched so that constant-amplitude lives reproduce the EN 1993-1-9 category curve, including its scatter.
- **Rao-Blackwellised reliability.** ln C enters only as a threshold, so it is integrated out exactly. Integrating a piecewise-linear likelihood against the normal density in closed form turns rare-event probabilities into deterministic tail integrals. The other variables use randomised Halton points, plus defensive importance sampling around the design point for rare events.
- **Subset simulation** (Au & Beck 2001) as an independent rare-event check.
- **Adaptive-tempering SMC** (Del Moral, Doucet & Jasra 2006) with blockwise preconditioned Crank–Nicolson moves over the shared traffic growth and every detail's variables. When the history is weak, the planner instead uses importance-reweighted prior draws, chosen by effective sample size.
- **Pre-posterior decision analysis.** Threshold and fixed-interval policies are priced with a renewal equation over repairs and failures (Straub & Faber 2005 "generic" approach), then allocated by an exact multiple-choice knapsack DP.

## Example

```
$ ./bin/spanreckon plan examples/riverbend.ini
SPANRECKON · inspection plan for Riverbend Viaduct (fictional), years 38-100

  Budget 2.0 crew h/y · target annual risk 1.0e-04
  Every detail stays under the target within budget.

detail                                  policy  next  insp (exp.)   h/y  exp. cost  fractures  max annual
-------------  -------------------------------  ----  -----------  ----  ---------  ---------  ----------
coverplate-g1  visual when annual risk > 1e-04    44         19.0  0.46    $21,484    2.9e-03   9.8e-05
crossbeam-g1       ut when annual risk > 1e-04    40          8.8  1.13    $48,423    1.4e-03   9.0e-05
stiffener-g2                     no inspection     -          0.0  0.00         $7    1.3e-05   2.2e-06
gusset-g3      visual when annual risk > 1e-04    69         10.5  0.25     $6,043    2.1e-03   1.0e-04
splice-g3                        no inspection     -          0.0  0.00         $0    9.1e-11   2.3e-11

                    |40       |50       |60       |70       |80       |90
  coverplate-g1   ·░░░░░V░░V░░V░░V░░V░V░░V░V░V░░V░V░V░V░░V░V░V░V░V░V░░V░V░V░V░V░░
  crossbeam-g1    ··UUUUUU░UU░U░U░U·░U░░U░░U·░U·░░U·░░U·░░U·░░░U·░░░U·░░░░U·░░░░░
  stiffener-g2    ·······························································
  gusset-g3       ····················░░░░░░░░░░░V░░V░░V░░V░░V░V░░V░V░V░V░V░V░V░░
  splice-g3       ·······························································
  · < target/10   ░ < target   ▒ < 3 x target   ▓ above   V/M/U = visual / MT / UT inspection

strategy                     expected cost   h/y  expected fractures
---------------------------  -------------  ----  ------------------
this plan                          $75,957  1.85             6.5e-03
visual every 2 y everywhere       $189,836  3.75                0.05
no fatigue inspections          $2,195,336  0.00                1.46
```

The Miner check (`spectrum`) flags the cover plate and the cross-beam connection as past their safe life. The inspections tell two different stories about them, though:

```
$ ./bin/spanreckon update examples/riverbend.ini
detail         insp  depth now, prior mm  depth now, posterior mm  critical in year (90 %)  Pf 10y prior  Pf 10y post
-------------  ----  -------------------  -----------------------  -----------------------  ------------  -----------
coverplate-g1     4     0.39 (0.08-1.44)         0.26 (0.06-0.84)             112 (72-197)          0.02      1.0e-03
crossbeam-g1      2     0.30 (0.06-1.00)         1.24 (0.98-1.65)               54 (45-74)          0.01         0.17
stiffener-g2      1     0.09 (0.01-0.34)         0.08 (0.01-0.30)            272 (176-718)       1.8e-09      4.2e-11
gusset-g3         2     0.11 (0.02-0.40)         0.10 (0.02-0.33)            163 (102-290)       5.4e-06      2.0e-06
splice-g3         0     0.07 (0.01-0.32)         0.08 (0.01-0.32)           376 (242-999+)       7.6e-19      1.3e-18
```

Four clean inspections cut the cover plate's 10-year fracture risk twentyfold, so its next close look can wait until year 44. The 1.2 mm crack found by ultrasound at the cross-beam raises that detail's risk more than tenfold, so the plan sends UT every year at first. Compared with visual inspection every 2 years everywhere, the plan uses half the crew hours, costs 60 % less over the bridge's life, and expects about 8 times fewer fractures. It does this by moving effort from the splice and stiffener, which never needed it, to the two details that do.

`report` draws the same thing as a field notebook: [examples/riverbend-report.html](examples/riverbend-report.html).

**Design style: Conceptual Sketch.** An engineer's notebook on graph paper. Charts are drawn with pencil-wobbled double strokes (deterministic jitter), cards carry masking tape, findings sit on sticky notes, and a highlighter marks the title. It follows the reader's light or dark setting. Headings use a handwriting font stack where one is installed (Segoe Print, Bradley Hand, Chalkboard), with no web fonts loaded. All visuals are inline SVG drawn by the tool. It was checked at 375, 768 and 1280 px with no overlapping cards and no sideways page scroll (wide charts and tables scroll inside their card).

## Validation

`./bin/spanreckon validate examples/riverbend.ini` (full run, 77 s):

```
1. Rainflow counting
   ASTM E1049 worked example: matches {3=>0.5, 4=>1.5, 6=>0.5, 8=>1.0, 9=>0.5}
   Random closed histories, ASTM vs brute-force reservoir: 500/500 identical damage sums

2. Probability of failure, coverplate-g1: conditional MC vs crude MC vs subset simulation
   year  conditional MC        crude MC          subset simulation
   60    0.07 ± 1.4e-03  0.07 ± 9.2e-04  0.06 (cov 0.14, 2 levels)
   80    0.25 ± 3.6e-03  0.25 ± 1.5e-03  0.25 (cov 0.05, 1 level)
   100   0.50 ± 5.2e-03  0.50 ± 1.8e-03  0.52 (cov 0.03, 1 level)
   Rare event, stiffener-g2 by year 50: conditional 1.1e-09 ± 3.7e-11 vs subset 1.7e-09
   (cov 0.39, 9 levels; crude MC would need ~9e+10 samples)

3. Posterior: tempered SMC vs importance sampling with many prior draws
   coverplate-g1: depth now median 0.247 vs 0.265 mm; 95 % 0.778 vs 0.828; P(fracture, 10 y) 6.0e-04 vs 1.0e-03
   crossbeam-g1: depth now median 1.241 vs 1.255 mm; 95 % 1.655 vs 1.647; P(fracture, 10 y) 0.19 vs 0.18

4. Calibration on 60 simulated coverplate-g1-like details (two inspections each, 20 with a find)
   90 % interval for today's crack depth held the truth 56/60 times
   90 % interval for the year it becomes critical held the truth 55/60 times

5. Planner cost (renewal equation) vs forward simulation of whole lifecycles, no traffic growth
   visual every 4 y               analytic $12,122  simulated $12,143 ± $429  (z = -0.05)
   ut when annual risk > 1e-04    analytic $12,523  simulated $12,749 ± $329  (z = -0.69)

6. Budget allocation: dynamic programme vs exhaustive search: 400/400 identical optima
```

What this shows, and what it does not:

- The exact-in-ln C estimator agrees with crude Monte Carlo where crude MC is possible. It agrees with subset simulation, an unrelated method, at 10⁻⁹, within subset simulation's own ±39 %.
- Coverage of the 90 % intervals on simulated details is 93 % and 92 %: well calibrated, slightly conservative.
- **A finding from item 3:** with a few hundred particles, SMC under-states small tail probabilities (6e-4 against a reference of 1e-3). Its medians and 95 % depth quantiles are right. That is why `update` and `plan` use importance-reweighted prior draws whenever the history is weak enough for their effective sample size to stay above 30 %. They fall back to SMC only when a find makes the history too informative (the cross-beam here). The `update` output names which sampler each detail used.
- The test suite checks the closed-form case, where only ln C is random and Pf(t) = 1 − Φ(u*), exactly with conditional MC, within 4 standard errors with crude MC and within 0.35 decades with subset simulation at 10⁻⁶.
- Not validated: the absolute numbers. The POD curves, flaw sizes and model-error spreads are literature defaults, and the record is synthetic. Real use needs the owner's own POD data and an engineer's review of the priors.

## Run it

Needs Ruby 3.1 or newer and nothing else (standard library only).

```
./bin/spanreckon check    examples/riverbend.ini
./bin/spanreckon spectrum examples/riverbend.ini
./bin/spanreckon life     examples/riverbend.ini
./bin/spanreckon update   examples/riverbend.ini      # ~10 s
./bin/spanreckon plan     examples/riverbend.ini      # ~45 s: 22 policies x 5 details, two cycles each
./bin/spanreckon report   examples/riverbend.ini -o report.html
./bin/spanreckon synth -o my-record.csv --minutes 60 --rate 80 --seed 4
./bin/spanreckon validate examples/riverbend.ini [--quick]
```

A bridge file is plain INI: `[bridge]` (age, design life, traffic growth, discount rate, crew budget, risk target), `[record]` (the CSV of `time_s` plus one microstrain column per gauge), `[costs]`, optional `[method NAME]` POD curves, and one `[detail NAME]` per weld with its gauge, stress concentration, EN category, plate thickness, critical depth and inspection history (`30:mt:none, 36:ut:1.2`). See [examples/riverbend.ini](examples/riverbend.ini).

## Test

```
ruby test/run_all.rb
```

44 tests, 665 assertions, about 10 s. They cover:

- **Closed forms:** the EN S-N knee points, the exact Pf when only ln C is random, Gaussian tail integrals, and the damage integral with traffic growth.
- **Brute force:** G(a) against a 200,000-step trapezoid, the separated Paris law against cycle-by-cycle growth, rainflow against the reservoir counter (300 random histories), and the knapsack against exhaustive search (150 random menus).
- **Statistical agreement:** SMC against importance sampling, subset simulation at 10⁻⁶, and the renewal cost against lifecycle simulation.
- **Hostile input:** 600 fuzzed bridge files, 400 fuzzed strain records, and malformed numbers (`1.`, `NaN`, `1e400`). Also unsafe paths (absolute, `..`, symlinks, directories, NUL bytes), oversized files, symlinked output files, and HTML injection in the bridge name.

Linting: rubygems.org is not reachable from the machine this was built on, so RuboCop could not be installed. Every file passes `ruby -wc`, and the suite runs warning-free under `ruby -w`. A grep confirms there is no `eval`, `send`, shell call, `Marshal` or `YAML`.

## Benchmark

`./bin/spanreckon bench examples/riverbend.ini` (Ruby 3.3.6, one core):

| stage | time |
|---|---|
| rainflow, 18,000 samples | 0.004 s |
| crack table (700 Simpson steps) | 0.001 s |
| Pf at 63 years, 2,000 samples | 0.076 s |
| crude MC, 100k samples | 0.242 s |
| subset simulation, 1,000 per level | 0.003 s |
| SMC, 5 details, 400 particles | 8.8 s |
| plan one detail, 22 policies, 300 samples | 9.2 s |
| knapsack, 12 details × 19 options | 0.029 s |

Planning dominates. Each policy re-integrates every sample over every year, and each inspection updates every grid node. Depths are cached per inspection year and shared across policies, which cut the time roughly fourfold.

## Security

**What's protected**
- **Input files.** Bridge files and records must be regular files: no symlinks, directories, devices or FIFOs. Size caps are 1 MB and 48 MB, and paths with NUL bytes are refused.
- **Record path.** The record path in a bridge file must be relative, without `..`, and limited to `[A-Za-z0-9_./-]`.
- **Output files.** Outputs are written with `O_NOFOLLOW` into an existing folder. An existing symlink or non-regular file at the target is refused.
- **Numbers.** Every number is matched by a strict pattern before `Float()`, so `NaN`, `Infinity`, `1.`, hex and over-long exponents are rejected. Each value is then range-checked.
- **Names.** Section, detail, gauge and method names are whitelisted (`[A-Za-z0-9_-]`, 32 characters), so a CSV cell like `=cmd()` is refused.
- **Size caps.** Lines, sections, details (24), inspections (60), gauges (16) and rows (600,000) are capped. Command-line counts are bounded, for example particles 100–5,000 and samples 50–5,000.
- **No code paths from input.** There is no `eval`, no dynamic `send`, no shell, no deserialisation (no Marshal or YAML), no network access and no dependencies.
- **HTML report.**
  - It carries `default-src 'none'`, with only its own SHA-256-hashed stylesheet allowed.
  - It has no scripts, no inline `style` attributes and no external requests.
  - Every piece of text is HTML-escaped, which a test checks with a `<script>` bridge name.

**Known limits.** No software is perfectly secure, and this is a planning aid, not a safety case.
- **Run time.** The CSP is a `<meta>` tag, so it cannot set `frame-ancestors`. Run time is bounded by the input caps rather than a timeout. The largest allowed problem (24 details, 5,000 samples) would take hours.
- **The model is only as good as its assumptions:**
  - It uses linear-elastic fracture mechanics with no threshold, crack closure or load-sequence effects.
  - It uses one crack per detail, with failure when the crack reaches a set depth.
  - It assumes POD curves, flaw-size and model-error priors from the literature.
  - It treats the traffic spectrum's shape as fixed (only its volume grows).
  - A renewed detail is priced at today's traffic.
- **Sampling noise.** Expected costs carry Monte Carlo error of a few per cent at the default 300 samples, so compare policies (they share common samples) rather than reading costs to the dollar.
