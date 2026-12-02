# Heaptend

**Reads a compost windrow from its thermometer log, then plans the turns that pasteurise all of it, not just the core.**

A composting site proves its compost is pasteurised with a probe in the hot middle of each windrow. But the probe only sees the middle. The outer skin of the pile runs 20 to 30 °C cooler, and whether every bit of it gets its turn in the hot core depends on how often, and when, the pile is turned. Heaptend fits a physical model of the whole cross-section to your probe readings, works out what each parcel of compost has actually been through, and searches for the turning schedule that gets at least 99 % of the mass pasteurised with the fewest turns, as a probability rather than a guess.

It is a command-line tool in plain JavaScript (Node 20+, no dependencies).

## Features

| Command | What it solves |
|---|---|
| `simulate` | Runs the 2D windrow model (heat, oxygen, food, ventilation cooling, turns) and draws shaded cross-sections and every probe over time |
| `fit` | Learns the pile's microbial rate, ventilation cooling, oxygen diffusivity and degradable fraction from the probe log, with 90 % intervals, and checks how much each reading is really worth (residual autocorrelation) |
| `assess` | Compares the **probe record** (AS 4454-style and US EPA 503 PFRP rules) with what the **whole mass** went through, parcel by parcel, and gives the chance that 99 % of it is pasteurised |
| `forecast` | Projects every probe forward under turns you choose, with 90 % bands and the chance of success, including random swings in microbial vigour |
| `plan` | Searches day-by-day turning decisions (beam search over posterior piles with common random numbers) for the fewest turns that reach your confidence, and shows the best schedule for every number of turns |
| `synth` | Makes a realistic probe log from known parameters, outliers included, to try the tool or test it |

Under the hood: an implicit locally-one-dimensional finite-volume solver (Thomas algorithm, Robin boundaries) for coupled heat and oxygen, a cardinal-temperature growth law and Monod oxygen limit, a robust Student-t Levenberg-Marquardt fit from Latin-hypercube starts, a Laplace approximation with an autocorrelation-corrected likelihood, importance sampling with truncated weights, Bigelow thermal-death kinetics on parcels that are shuffled at each turn, and a stratified beam search checked against brute force. [HOW-IT-WORKS.md](HOW-IT-WORKS.md) walks through all of it.

## Example

The example is a 3 m wide, 1.6 m high green-waste windrow with three probes (core, shoulder and toe), logged every 6 hours for a week and turned once on day 4 (`examples/windrow.json`, `examples/windrow-log.csv`, made by `synth`).

```
$ node src/cli.js fit examples/windrow.json examples/windrow-log.csv
Heaptend · fit · Green-waste windrow, bay 3

  84 readings from 3 probes over 7.0 days; turns at day 4.0
  320 cells of 10 cm; 431 replays of the pile in 2.3 s

parameter   meaning                                   best fit       5%  median       95%  unit
──────────  ────────────────────────────────────────  ────────  ───────  ───────  ───────  ──────
kmax        microbial rate at its best temperature      0.0711   0.0655   0.0818   0.0941  /day
vent        cooling by air moving through the pile        14.1     8.21     12.2     16.6  W/m³/K
dOx         oxygen diffusivity                        2.97e-4   1.95e-4  2.74e-4  3.28e-4  m²/s
degradable  share of organic matter that breaks down       0.7    0.489    0.614    0.686

  Residuals: RMS 2.41 °C, robust scale 2.44 °C, lag-1 autocorrelation 0.70
  → each reading counts as 0.18 of an independent one; importance sampling kept an effective 22 of 200 draws

  core probe: readings (dots), model median (line) and 90% band (stipple)
   73 ┤⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⡀⠀⠀⠀⠀
      ┤⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠄⠄⢅⡥⠵⡗⠗⢗⠧⠥⠗⠗⠗⠗⠷⠗⠗⡗⠗⢷⠀⠀⠀⠀⠀⠄⠄⠄⣥⣅⠥⠥⠗⠗⠗⠗⠥⠥⠥⠕⠟⠗⠗⠗⠗⠗⠷⢥
      ┤⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠅⢅⠵⠏⠅⠅⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢸⠀⠀⠀⠄⣅⠕⢏⠍⠅⠅⠁⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
      ┤⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠄⢥⠗⠅⠅⠅⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢸⠀⡥⠕⠏⠃⠁⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
      ┤⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠅⢝⠕⠅⠍⠅⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⢸⠏⠉⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀⠁⠈⠀
   48 ┤⠀⠀⠀⠀⠀⠀⠀⠀⠀⡀⢄⡭⠗⠅⠅⠅⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
      ┤⠀⠀⠀⠀⠀⠀⢀⠀⡤⠕⠇⠅⠅⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
      ┤⠀⠀⠀⠀⠀⠀⢤⠏⠅⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
      ┤⠀⠀⠀⠀⢬⠏⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
      ┤⠀⠀⣠⠏⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
   22 ┤⡤⠎⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
      └─────────────────────────────────────▲────────────────────────────
       0            1            3            4            6            7  day (▲ turn)
  ...
  Now (day 7.0): mean temperature across the cross-section
                      --++++++++++++++++--
                    ==**##%%%%%%%%%%%%##**==
                  --**%%%%%%%%%%%%%%%%%%%%**--
                ...
      ++##%%%%%%%%%%%%%%%%############%%%%%%%%%%%%%%%%##++
    --**%%%%%%%%%%%%##########****##########%%%%%%%%%%%%**--
  ..==**############********++++++++********############**==..
  ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔  ground
  key (°C and up): ␣20 .26 :31 -37 =42 +48 *53 #59 %64 @70
```

The cross-section shows the classic windrow: a hot body, a cooler skin, and a cooler, oxygen-starved pocket low in the middle. An honest note on the table: the log was made with a true `kmax` of 0.15, outside its interval. In this synthetic pile the microbes wandered slow for most of the week, and the four-parameter fit folds that into `kmax` and `degradable`. The forecast and plan put the wander back in, and the benchmark below measures how often this happens.

```
$ node src/cli.js assess examples/windrow.json examples/windrow-log.csv
  What the core probe record shows (day 0 to 7.0):
rule             needs                      record has          verdict
───────────────  ─────────────────────────  ──────────────────  ───────
AS 4454-style    3 turns after 72 h ≥55 °C  0 qualifying turns  not yet
US EPA 503 PFRP  15 days ≥55 °C, 5 turns              2.5 days  not yet

  What the whole mass went through (60 posterior piles, parcels mixed at every turn):
measure                      share of mass
───────────────────────────  ────────────────────  ────────────────────
reached a 6-log kill         99% (90%: 98%–99.6%)  ███████████████████▊
had 72 h straight at ≥55 °C                    5%  █
did that before 3 turns                        0%

  Chance at least 99% of the mass is pasteurised: 72% (90% interval 61%–80%)
```

```
$ node src/cli.js plan examples/windrow.json examples/windrow-log.csv
  Now day 7.0. Searched 20 daily decisions (turn at 08:00 or not), ≥2 days apart, at most 5 turns,
  over 12 posterior piles with common random numbers: 326 branches in 2.9 s.

  Best schedule for each number of turns:
turns  days to turn                 P(≥99% pasteurised)  90% interval  mass pasteurised
─────  ───────────────────────────  ───────────────────  ────────────  ────────────────
    0  -                                            67%  43%–84%                    99%
    1                         10.0                 100%  82%–100%                 99.9%
    2  8.0, 10.0                                   100%  82%–100%                  100%
    ...
  Recommended: 1 more turn (fewest that reach 90% confidence)
from      action  core °C at day end
────────  ──────  ──────────────────
day 7.0           67 (64–70)
day 8.0           67 (65–70)
day 9.0           68 (65–70)
day 10.0  ▲ TURN  64 (59–69)
day 11.0          67 (60–69)
...
```

So the probe record is nowhere near a sign-off yet, but the physics says one more turn on day 10 almost certainly gets 99 % of the mass through. These are different questions, and Heaptend answers both.

## Run it

```bash
cd 2026/12-december/03-heaptend
node src/cli.js simulate examples/windrow.json --days 20 --snap 3,10
node src/cli.js fit      examples/windrow.json examples/windrow-log.csv
node src/cli.js assess   examples/windrow.json examples/windrow-log.csv
node src/cli.js forecast examples/windrow.json examples/windrow-log.csv --days 10 --turn-days 2,5
node src/cli.js plan     examples/windrow.json examples/windrow-log.csv --days 21
node src/cli.js synth    examples/windrow.json --days 14 --every 4 --out my-log.csv
```

Add `--color` for a coloured cross-section. Your own pile is a JSON file (every key is optional except what differs from the defaults; see `examples/windrow.json` and `src/input.js` for every key and its allowed range) and a CSV log:

```
time_h,probe,temp_c
6,core,25.7
6,shoulder,26.3
96,TURN
```

`time_h` is hours since the pile was built; a `TURN` row records a turn.

## Test and benchmark

```bash
npm test              # 37 tests, about 7 s
node bench/bench.js   # about 50 s; --quick for a shorter run
```

The tests check the Thomas solver against dense Gaussian elimination, the heat solver against the exact decaying eigenmode of a rectangle, energy conservation in a sealed pile, Levenberg-Marquardt against the normal equations and against a 200-point grid search on the real model, importance sampling against an exact Gaussian posterior, the beam search against brute force over every schedule, and a long list of hostile inputs.

Benchmark results (`bench/RESULTS.md`, Node 22):

| Check | Result |
|---|---|
| Heat solver vs exact solution, 10 cm / 2 h steps | 4.0 % max error (1.7 % at 5 cm / 1 h; 0.7 % at 5 cm / 15 min) |
| Speed | 4.8 million cell-updates per second; a 30-day replay of the example pile takes 48 ms |
| 90 % intervals on 10 synthetic piles, model exactly right | 40 of 40 parameters inside (slightly conservative) |
| Same, with unmodelled day-to-day vigour wander | 31 of 40 (78 %): `vent` and `dOx` 10/10, `kmax` 6/10, `degradable` 5/10 |
| Beam search (width 1, 2, 4) vs brute force over 163 schedules | Same best success chance for every number of turns; 71–193 ms vs 1.8 s |
| Example end to end | fit 2.3 s (431 replays), plan 2.7 s (326 branches over 20 days) |

## Security

What is protected:

- **Inputs are bounded.** The pile file is capped at 256 KB and the log at 8 MB and 200,000 rows. Every number has a range, every key is checked against a schema, and unknown keys (including `__proto__`) are refused rather than ignored. Probe names must match `[A-Za-z][A-Za-z0-9_-]{0,31}`, with at most 16 probes and 200 turns.
- **Safe files.** Only regular files are read: symbolic links, directories and devices are refused, size is checked before and after reading, and text must be valid UTF-8. `synth --out` never overwrites (`wx` flag).
- **Bounded work.** The grid is capped at 4,000 cells, the fit and plan check their total work before starting, and every long loop honours a wall-clock deadline (`--timeout`, default 300 s).
- **No code execution paths.** No `eval`, no `Function`, no shell, no network, no dependencies. JSON is parsed with `JSON.parse` only. Output is plain text (ANSI colour only with `--color`).
- **Linted** with ESLint's recommended rules plus `no-eval`, `no-implied-eval`, `no-new-func` and `eqeqeq` (clean).

Known limits:

- No software is completely secure; this is a careful command-line tool, not a hardened service. Run it on files you are willing to parse.
- A file could still be swapped between the size check and the read on a hostile shared filesystem; the post-read size check limits but does not remove that race.
- The model is a teaching-grade physical model, not a certified one. Rate constants, the thermal-death values (an illustrative design organism) and the rules are configurable defaults; the AS 4454 and EPA rules are summarised, not quoted. Heaptend is a decision aid and does not replace the standard, your regulator or your own probe records.
