# Throngcast

**Reads a venue's gate and doorway counts while an event is running, works out how crowded every zone really is (with error bars), forecasts where and when crowd density will pass the safe limit, and plans gate metering that keeps that risk under a target you choose.**

## The problem

Crowd crushes kill people at events that were licensed, stewarded and counted: Love Parade, Duisburg (2010, 21 dead), Astroworld, Houston (2021, 10 dead), Kanjuruhan stadium (2022, 135 dead), Itaewon, Seoul (2022, 159 dead). Investigations keep finding the same pattern. Density in one area climbed past about 5 people per m² for many minutes. The people in charge saw only gate totals, camera feeds and radio reports, so they had no reliable picture of *where* the crowd was building and *how fast*. Gates kept admitting at full rate until it was too late.

Current practice has two halves that do not meet:

- **Before the event:** capacity and egress calculations. These include Fruin's levels of service, the UK *Guide to Safety at Sports Grounds* (Green Guide) flow rates and the SFPE hydraulic model, or commercial microsimulation (Legion, MassMotion, Pathfinder). They plan for an assumed crowd, not the one that turns up.
- **During the event:** headcounts. Gate counters and turnstiles tell you how many came in. They do not tell you how many are now pressed against the front barrier, because people move inside the site and nobody counts every doorway.

Research has shown that live data assimilation can bridge this (for example Suchak et al. 2024, an ensemble Kalman filter coupled to an agent-based model of a station). That work exists as research code for one corridor. No open tool takes a venue's *own* counters and cameras and turns them into calibrated density estimates for every zone, crossing probabilities, and an admission plan with a stated risk.

Throngcast is that tool:

1. **Model.** A pedestrian cell transmission model on the venue graph: zones, doorways, entrance gates with queues, and exits. It uses Weidmann's fundamental diagram, so doorways into crowded zones pass fewer people and jams build backwards.
2. **Learn from counts.** An ensemble Kalman filter assimilates every counter and camera report. It learns the crowd state together with what was not known in advance: how many people are really arriving, how long they stay, and where they go next.
3. **Forecast.** Each ensemble member runs on with its own learned parameters and random arrivals. This gives the probability that each zone passes the limit, when, and how high it peaks.
4. **Act.** A chance-constrained linear programme (the scenario approach) chooses admission rates per gate per block. Then the full nonlinear model checks the plan on held-out members, and the design limit is tightened until the held-out risk meets the target.

> Throngcast is a planning and situational-awareness aid, not a safety certificate. Crowd safety decisions belong to trained crowd managers on site. The Riverside Festival in `examples/` is fictional, and its counts are simulated.

## Features

| Command | What it solves |
|---|---|
| `check` | Validates the venue file. Prints areas, people at the density limit, Fruin level of service, doorway capacities (Weidmann) and the SFPE hand egress calculation, plus warnings: zones with no way out, zones already over the limit, no sensors. |
| `simulate` | Makes a hidden "true" event and the sensor reports it would produce, optionally with a faulty counter (`--fault`). Use it for drills and for checking the tool against a known truth. |
| `nowcast` | Density in every zone now, with a 90 % interval, a level of service and the learned dwell times. Also shows arrivals against plan for each entrance, the queue outside, and readings rejected by the gross-error quality check. |
| `forecast` | A time × zone risk strip in text: the chance each zone is above the limit at each moment, plus the median time it first crosses and the 50th/90th percentile peak. |
| `meter` | Admission rate per gate per block (open, metered or closed) that keeps P(any zone over the limit) under `--target`, with held-out checks against "gates open" and "every gate shut" (the risk no gate can fix). |
| `egress` | "If we had to clear the site now": a distribution of clearance times (nearest-exit routing, SFPE door flows, congestion), the load and flow time per exit, and the bottleneck exit. |
| `sensors` | Which 1, 2 or 3 extra counters or cameras would most reduce uncertainty about the riskiest zone's peak, by exhaustive search over subsets. |
| `validate` | Twin experiments: many hidden events. Compares the filter with the no-data baseline on RMSE, coverage, CRPS and Brier score, and applies the metering plan to the hidden truth. |
| `report` | All of the above as one HTML page in **Pixel Art** style, with no scripts and a hash-pinned CSP. |
| `bench` | Timings for every stage. |

## Example

The fictional Riverside Festival has six zones, two entrances, three exits, five counters and one camera. It is 20 minutes after doors open, and the north gate is busier than planned.

```
$ throngcast nowcast examples/festival.venue examples/festival-counts.csv
Nowcast at 0:20:00 from 20 analyses (120 readings used, 300 members)

zone   people  p/m²  90% interval  LoS  share of limit        dwell min
-----  ------  ----  ------------  ---  --------------------  ------------
plaza     865  0.54     0.32-0.79  A    ###.................       3 (2-6)
front     823  1.18     1.09-1.27  C    ######..............  100 (52-232)
lawn     2109  0.81     0.63-0.97  A    ####................    23 (13-36)
food      970  1.08     0.64-1.60  B    #####...............     17 (5-46)
river     427  0.39     0.20-0.62  A    ##..................     18 (5-51)
walk      206  0.41     0.12-0.86  A    ##..................       2 (1-7)

entrance  arrivals vs plan  90% interval  queue now
--------  ----------------  ------------  ---------
north                 1.60     1.49-1.72          0
south                 0.89     0.77-1.02          0
```

The hidden truth behind these counts had a north arrival multiplier of 1.54 and zone densities 0.72, 1.21, 0.84, 0.77, 0.53 and 0.27 p/m². All six fall inside the 90 % intervals. The front zone has no counter on its way out, yet the filter learned that people stay there far longer than planned (about 100 minutes, not 40).

```
$ throngcast forecast examples/festival.venue examples/festival-counts.csv
       0:20:00                                              0:50:00
plaza |                                                            |
front |                                             ....::::=====##|
lawn  |                                                            |
food  |                     .........................::::::::::::::|
...
zone   P(over limit)  median first crossing  peak p50  peak p90  LoS p90
front            63%                0:47:50      4.14      4.67  E
food             12%                0:44:10      2.61      4.09  E
```

```
$ throngcast meter examples/festival.venue examples/festival-counts.csv
block    north /min  south /min
0:20:00         215          42
0:25:00  closed              46
0:30:00  closed      closed
0:35:00  closed      closed
0:40:00         129  closed
0:45:00  open (360)  open (180)

Held-out check with the full model (150 members):
  gates open            P(over) 73%, admits 8403 people
  this plan             P(over) 3% (95% upper bound 6%), admits 4784 people
  every gate shut       P(over) 0%  <- the part no gate can fix
```

```
$ throngcast egress examples/festival.venue examples/festival-counts.csv
  median 12:30, 90th percentile 13:40, chance over the 10:00 target 97%
  hand calculation (all exits at SFPE maximum flow, no travel): 4:34
exit        width m  people routed  flow time
east-gate       8.0           2041       3:14
river-gate      4.0            427       1:21
front-gate      3.0           2932      12:23
Bottleneck: front-gate takes 2.7x the all-exits hand calculation. Steward people towards other exits.
```

The usual hand calculation says 4½ minutes. People heading for their *nearest* exit pile into the narrow front gate, so clearance really takes three times as long.

`make example` writes `examples/festival-report.html`, the same results as one page in a **Pixel Art** style: a 16-colour palette, square pixels, stepped borders, each zone drawn as a block of 50 m² squares, and pixel heat strips for the risk with and without metering. It uses no scripts, no external files and no images. Every visual is inline SVG.

## Validation

`throngcast validate examples/festival.venue --runs 60 --until 2100 --meter` ran 60 hidden events, each watched only through its sensors for 35 minutes and then forecast 30 minutes ahead. Each cell shows the mean ± standard error over events:

| metric | with counts (EnKF) | without (open loop) |
|---|---|---|
| density RMSE (p/m²) | **0.162 ± 0.008** | 0.237 ± 0.013 |
| 90 % interval coverage | 0.866 ± 0.014 | 0.882 ± 0.017 |
| CRPS now (p/m²) | **0.138 ± 0.007** | 0.209 ± 0.013 |
| CRPS of the peak in the next 30 min | **0.261 ± 0.013** | 0.384 ± 0.022 |
| Brier score, "crosses the limit in 30 min" | **0.014 ± 0.004** | 0.030 ± 0.008 (climatology 0.032) |

- Learned arrival multipliers fell inside their 90 % posterior interval in 0.883 ± 0.028 of cases.
- **Metering applied to the hidden truth:** with gates open, 11 of 60 events went over 4 p/m² somewhere. With the plan, 2 of 60 did.
- Coverage is slightly below the nominal 90 %. Stronger inflation (1.06) brings it to 0.95 but raises the CRPS by a third, so the default stays at 1.03 (see HOW-IT-WORKS, trade-offs).

The 680 checks in the test suite include:

- **Closed forms.**
  - Weidmann capacity 1.22 p/(m·s) and its argmax, found by golden section and matched to a brute-force grid.
  - SFPE maximum flow k/(4a) = 1.316 p/(m·s).
  - Free-flow occupancy decaying exactly as exp(−t/τ).
  - Gate admissions equal to capacity × time.
  - One room with one door clearing in N/(w·Fs).
  - lnΓ, the incomplete beta function, and the Clopper–Pearson bound with no events.
- **The filter against the exact Kalman filter.** With 40,000 members on a linear-Gaussian case, the posterior mean and variance match (variance within 4 %).
- **Simplex against vertex enumeration.** 400 random LPs agree to 1e-7. The suite also covers Beale's cycling example, a degenerate LP and an unbounded LP.
- **Dijkstra against Floyd–Warshall** on 40 random venue graphs.
- **Superposition and positivity.**
  - The linear metering model equals the full model step by step in free flow (1e-8).
  - Shifted block responses reproduce a direct run.
  - Every response coefficient is ≥ 0, so admitting fewer people can never raise a density.
- **Exact formulas:** CRPS by the sorted formula against the pairwise definition, and binomial tails against direct sums.
- **Behaviour:**
  - People are conserved over 8,000 random steps.
  - No zone exceeds jam density under overload.
  - A counter reporting 4× too high is caught by the quality check, and only that counter is rejected.
  - The filter beats the open loop.
  - The metering plan respects capacities and is feasible for every design scenario.
- **Hostile input:** 26 malformed venue files, 3,000 fuzzed venues, 9 bad counts files, 2,000 fuzzed counts files, symlinks, directories, oversized files, invalid UTF-8, bad command lines and a wall-clock budget.

## How to run

Needs only a JDK (21 or newer). There are no other dependencies.

```
make            # compile into build/classes
make test       # 680 checks, about 3 s
make run        # forecast for the example
make example    # write examples/festival-report.html
make bench
make lint       # javac -Xlint:all -Werror and javadoc -Xdoclint
java -cp build/classes throngcast.Main <command> <venue> [counts.csv] [options]
```

A venue file is a few lines per zone, doorway, gate and sensor (see `examples/festival.venue`):

```
zone front area=700 start=250 dwell=2400 label="Main stage front"
entrance north to=plaza capacity=6 queue=150
arrive north 0:1.2 1800:2.6 3600:2.2
link lawn-front from=lawn to=front width=10 length=40 share=4
exit front-gate from=front width=3 length=30 share=0
counter c-front on=lawn-front sd=0.08
camera cam-front zone=front sd=0.15
```

Counts are `time,sensor,value` rows. A counter reports the people who crossed since its last report. A camera reports its occupancy estimate.

## Benchmark

Median of 5 runs after a warm-up, on the example venue (6 zones, 17 links, 2 gates, 6 sensors), Java 21 in a cloud container:

| stage | members | ms |
|---|---|---|
| nowcast: 20 min, 20 reports | 100 | 26 |
| nowcast: 20 min, 20 reports | 300 | 48 |
| nowcast: 20 min, 20 reports | 1000 | 138 |
| forecast: 30 min ahead | 300 | 50 |
| meter: scenario LP + all held-out checks | 300 | 111 |
| egress: clearance per member | 300 | 9 |
| sensors: every subset up to 3 | 300 | 41 |
| simplex: 400 rows × 60 columns | – | 1.5 |

A full update takes well under a second, so the tool can re-plan every minute as new counts arrive.

## Security

What is protected:

- **Input files.** Only regular files are read: no symlinks, directories or devices. Size caps are 1 MiB for a venue and 8 MiB for counts. Files must be strict UTF-8, with lines of at most 1,000 characters and at most 5,000 lines.
- **Values.** Every number must match a strict decimal pattern, be finite and lie within a stated range. NaN, infinities, hex and 40-digit strings are refused. Names must match `[A-Za-z][A-Za-z0-9_-]{0,31}`, and labels lose control characters.
- **Model size.** At most 64 zones, 256 links, 32 entrances and 64 sensors. The ensemble size, horizon, block length and number of validation runs are all bounded.
- **Run time.** A wall-clock budget (`--budget`, default 120 s) stops runaway runs cleanly.
- **Code.** No `eval`, reflection, deserialisation, shell calls or network access. There are no third-party dependencies.
- **Output.** Writes go only to regular files (symlinks refused). The HTML report escapes every venue string, contains no scripts and no inline style attributes, and carries a Content-Security-Policy of `default-src 'none'` with the one style block pinned by its SHA-256 hash.

Known limits: No software is 100 % hack-proof, and this is no exception. The parsers have been fuzzed, not formally verified. The model is only as good as the venue description and the sensors. A counter that fails slowly (drifting rather than jumping) can pass the quality check. The metering guarantee covers the linear model, and the held-out check covers the full model, but neither covers behaviour the model does not include, such as surges, crowd turbulence or people climbing barriers.
