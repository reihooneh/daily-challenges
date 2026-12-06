# Wortcast

**Follow a beer fermentation from a floating hydrometer's readings, forecast when it will be ready, and plan the temperature schedule that gets it there soonest without making it taste of nail-polish esters.**

A Tilt or iSpindel in the fermenter sends a gravity reading every 15 minutes. Most apps draw those points as a line and leave the brewer to guess. Wortcast treats them as noisy evidence about a hidden fermentation. It works out where the beer really is and how vigorous this batch's yeast is, then asks the question brewers care about: *when is it ready, and can I make it ready sooner?*

"Ready" means two things: the sugar is gone, **and** the buttery diacetyl the yeast makes early on has been cleaned back up. A warmer beer ferments and cleans up faster but makes more fruity esters. Wortcast weighs that trade-off for your batch.

## Features

| Command | What it solves |
|---|---|
| `track` | An **unscented Kalman filter** and **unscented RTS smoother** over an 11-state fermentation model give the gravity with a 95 % band, sugar left, this batch's yeast vigour, the hydrometer's own offset and diacetyl. A χ² innovation gate rejects the bubble and krausen spikes floating hydrometers are known for |
| `forecast` | Monte Carlo over the filter's posterior: fan charts of gravity and diacetyl, when it ferments out, when diacetyl is clean, final gravity, ABV, esters, and the **chance it is ready by your deadline** (say, brew day for the next batch) |
| `plan` | A **chance-constrained temperature profile**: block setpoints that minimise days-to-ready (mean + 1 sd over posterior scenarios) while keeping esters under your limit at 95 %, with ramp-rate and step limits. Solved by an augmented Lagrangian around a spectral projected gradient solver, then a compass-search polish. `--check` compares it with exhaustive grid search |
| `chamber` | Turns a beer profile into **chamber air setpoints**. The yeast gives off heat (about 590 J per gram of sugar), so the fridge has to run below the beer at high krausen. An energy balance gives the setpoint for each hour and flags hours the fridge cannot reach |
| `calibrate` | Fits a correction for a floating hydrometer against a glass one. The model (offset, line or quadratic) is chosen by **leave-one-out error computed in closed form** from the hat matrix, and the result is ready to paste into the recipe |
| `refract` | Corrects a refractometer reading for alcohol (Terrill's cubic) |
| `simulate`, `synth` | Run the model forward, or write a realistic synthetic Tilt log with noise, an offset and spikes, for demos and tests |
| `bench` | Timings, plus accuracy against a fine-step integrator, a 4000-particle filter and brute-force planning |

## Example

The batch in `examples/`: an American pale ale (OG 1.052) at 16.5 °C, three days in. The Tilt reads 0.002 high, and every so often a bubble lifts it.

```
$ ./wortcast track --recipe examples/pale-ale.recipe --log examples/pale-ale-log.csv
Batch status at day 3.0 (289 readings)

  apparent gravity     1.0214 ± 0.0012 (95 %)
  ABV so far           4.05 %
  apparent attenuation 59 %
  sugar left           21.6 ± 6.8 g/L
  yeast vigour         1.33 × typical (95 %: 1.19 – 1.48)
  Tilt offset          +0.0018 ± 0.0011
  diacetyl + precursor 0.87 mg/L (clean below 0.10)
  filter consistency   mean NIS 0.93 (≈1 when the noise model fits)
  rejected as spikes   6 reading(s): row 18 (day 0.2), row 59 (day 0.6), row 94 (day 1.0), row 157 (day 1.6), row 212 (day 2.2), row 267 (day 2.8)

Apparent gravity: readings and smoothed estimate
   1.061 │
         │    ×         ×
         │   ···  ·              ×
   1.053 │━━━━━━━━━━━━━━···░·  ·
         │ ···░······░··━━━━━━━━━━━·░··         ×
         │                    ··░·━━━━━━━━·░··
   1.044 │                         · ·░░·━━━━━━░ ·
         │                                  ··━━━━━··         ×
         │                                       ·░━━━━━··
   1.035 │                                          ·░·━━━━━━·░  ·
         │                                                ··━━━━━·░         ×
         │                                                     ·━━━━━━░░  ·
   1.026 │                                                         ··━━━━━━··· ·
         │                                                             ·░░·━━━━━━░
         │                                                                    ··━━
   1.018 │
         └────────────────────────────────────────────────────────────────────────
          0                       1                      2                       3 days
          · reading (offset removed)   × rejected spike   ━ smoothed   ░ 95 % band
```

(The log was made with `synth` using a true vigour of 1.3 and a true offset of +0.0020. The filter recovered both.)

If the beer stays at 16.5 °C, will it be ready by day 9?

```
$ ./wortcast forecast --recipe examples/pale-ale.recipe --log examples/pale-ale-log.csv --deadline-days 9
Forecast from day 3.0, 400 futures drawn from the filter's posterior (145 ms)

  fermented out (day)   4.4   (50 %: 4.3 – 4.5,  90 %: 4.0 – 4.7)
  diacetyl clean (day)  10.6   (50 %: 10.4 – 10.8,  90 %: 10.0 – 11.1)
  final gravity         1.0113   (50 %: 1.0102 – 1.0123,  90 %: 1.0089 – 1.0137)
  ABV %                 5.39   (50 %: 5.26 – 5.53,  90 %: 5.08 – 5.71)
  ester mg/L            15.8   (50 %: 15.1 – 16.5,  90 %: 14.1 – 17.4)
  chance it is ready by day 9.0: 0 %

Diacetyl + precursor (mg/L), fan chart
    1.04 │
         │░░
         │▓░░
    0.80 │━▓░░
         │░━━░░
         │ ░▓━▓░
    0.56 │   ░━━░░
         │    ░▓━━░░
         │      ░▓━━▓░░
    0.32 │        ░▓━━━▓░
         │           ░▓━━━▓░░
         │               ░━━━━━▓░
    0.08 │┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄░━━━━━━━━━━░░┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄
    0.00 │                             ░▓━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
         └────────────────────────────────────────────────────────────────────────
               4         6         8          10        12        14        16     days
          ━ median   ▓ 50 % of futures   ░ 90 %   ┄ limit
```

No. So plan a schedule:

```
$ ./wortcast plan --recipe examples/pale-ale.recipe --log examples/pale-ale-log.csv --check --out examples/pale-ale-plan.csv
Robust temperature plan from day 3.0 (10 posterior scenarios, 1177 simulations of each, 638 ms)

  block   days          beer C
  1       3.0 – 5.0      18.9  #########
  2       5.0 – 7.0      22.9  #################
  3       7.0 – 9.0      23.0  ##################
  4       9.0 – on      19.2  ##########   (beer already clean: hold or cold-crash)

  ready in 4.5 ± 0.1 days
  ester 16.7 ± 0.8 mg/L, 95 % bound 18.0 vs limit 18  ✓
  best single temperature: 19.0 C, ready in 5.6 ± 0.1 days  → the profile saves 1.1 days

  brute force on a 1 C grid: 6561 plans, 4193 ms
    grid best 4.940 d vs optimiser 4.584 d (objective = mean + 1 sd of days to ready)

  peak heat from the yeast 4.1 W at day 3.0; the chamber must run up to 1.7 C below the beer

Beer target and chamber setpoint (C)
      26 │
         │                                 ▪▪
         │                               ▪▪▪                  ▪
      23 │                              ▪▪  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
         │                           ▪▪▪  ━━━
         │                          ▪▪   ━━
      21 │                             ━━
         │                          ▪━━
         │━━━━━━━━━━━━━━━━━━━━━━━━━━━
      18 │  ▪▪▪▪▪▪▪▪▪
         │▪▪
      16 │
         └────────────────────────────────────────────────────────────────────────
          3            4            5            6            7            8       days
          ━ beer   ▪ chamber air

Controller profile written to examples/pale-ale-plan.csv
```

The plan warms the beer as the sugar runs out, because esters are made while sugar is being eaten and diacetyl is cleared faster when warm. That is the brewer's classic diacetyl rest, found here by the optimiser and timed for this batch. Forecasting again with the plan (`--profile examples/pale-ale-plan.csv`) gives ready on day 7.5 (90 %: 7.2–7.8), and the chance of being ready by day 9 goes from 0 % to 100 %.

```
$ ./wortcast calibrate --points examples/tilt-calibration.csv
  model            leave-one-out RMS error (gravity points)
  offset only      29.047
  straight line    0.465
  quadratic        0.375   ← chosen
  paste into the recipe:  tilt_cal = -3.3217 1.0436 0.00051046
```

## Run and test

Needs a C++17 compiler and `make`. There are no other dependencies.

```bash
make                 # builds ./wortcast
make test            # unit tests (built with AddressSanitizer + UBSan) and command-line tests
make lint            # clang-tidy (bugprone, cert, clang-analyzer, performance) + shellcheck
make bench
```

Inputs:
- **recipe** (`key = value`): `og`, `volume_l`, `pitch_gpl`, `attenuation`, temperature range, `ramp_c_per_h`, `block_hours`, `blocks`, `max_step_c`, `ester_max`, `vdk_max`, `horizon_days`, `ua_w_per_k`, chamber limits, `tilt_cal`, `tilt_sd`. See `examples/pale-ale.recipe`.
- **log** (CSV `hours,kind,value,temp_c`): `kind` is `tilt`, `hydrometer` (trusted, no offset) or `brix` (refractometer, corrected for alcohol). Kinds can be mixed.
- **profile** (CSV `hours,beer_c[,chamber_c]`), as written by `plan`.

## Tests

The tests make 1,483 checks in 20 groups. Each method is checked against something independent:

- **Exact solutions:** diacetyl chemistry without yeast against its closed form (to 1e-8); RK4's observed order of convergence (≈4); mass balance (ethanol + yield × sugar is conserved to 1e-6); energy balance (the integrated heat equals 590 J/g × the sugar fermented, within 2 %).
- **A linear-Gaussian reference:** the UKF and URTS reproduce the textbook Kalman filter and RTS smoother to 1e-9.
- **A brute-force reference:** the UKF's posterior mean is within 1 sd of a 3,000-particle bootstrap particle filter, and its spread is comparable. The planner matches or beats an exhaustive 1 °C grid. PRESS from the hat matrix equals actually refitting with each point left out.
- **Statistical honesty:** the 95 % interval for vigour covers the truth in at least 19 of 24 simulated batches. The forecast's 90 % band contains the true ready day and final gravity. Mean NIS is close to 1.
- **Hostile input:** NaN, inf, hex, `1e999`, spreadsheet formulas, NUL bytes, over-long lines, 20,000+ rows, time running backwards, duplicate keys, directories, `/dev/zero`, symlinks for reading and writing, and oversized files.

## Benchmark

Single thread, `-O2`, in this sandbox (`./wortcast bench`):

| Task | Time | Accuracy |
|---|---|---|
| Simulate 14 days, RK4 step 1 h | 0.16 ms | max gravity error 4e-9 vs step 0.01 h |
| UKF + RTS smoother, 385 readings | 10.5 ms | 8 spikes rejected, mean NIS 1.06 |
| UKF, 97 hourly readings | 2.5 ms | within 0.04–0.48 PF sd of the particle filter |
| Particle filter, 4000 particles, same data | 533 ms | (reference) |
| Forecast, 400 futures × 14 days | 129 ms | |
| Planner, 3 blocks from pitching | 3.8 s | 0.21 days *better* than the best 1 °C grid plan |
| Brute force, 729 grid plans | 0.86 s | (reference) |

## Security

- **Input is bounded everywhere:** files must be regular files (no symlinks or devices) of at most 4 MiB. Lines are capped at 512 bytes and tables at 20,000 rows. Only printable ASCII is accepted, and every number goes through a strict parser (decimal only, finite, range-checked, with a physical range for each field). Unknown or duplicate keys and options are errors, not ignored.
- **Work is bounded:** Monte Carlo runs are capped at 5,000, horizons at 60 days, planning blocks at 8, and optimiser iterations are fixed. No input can make it loop forever.
- **Output:** only the file you name is written, and only if it is a new or existing regular file. Wortcast never writes through a symlink.
- **No `eval`, no shell, no network, no deserialisation of objects, no secrets, no dependencies.** The tests run under AddressSanitizer and UndefinedBehaviorSanitizer (which caught an integer overflow in the chart code during development, now fixed), and clang-tidy's bugprone, cert and clang-analyzer checks are clean.
- **Known limits:** no software is hack-proof, and this is a planning aid, not a food-safety or process-control system. The kinetic parameters are illustrative defaults in the spirit of published beer-fermentation models, not values fitted to your yeast strain. The filter adjusts the overall vigour and attenuation, but not each rate separately. Diacetyl and esters are model predictions, not measurements: taste before you package.
