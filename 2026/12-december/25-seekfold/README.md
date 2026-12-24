# Seekfold

**Where a missing person on foot is likely to be now, and how to spend the next hours of searching so they are found soonest.**

Seekfold is a planning aid for land search and rescue. It reads the terrain, the last-seen point, what is believed about how the person moves, and every search and clue so far. Then it computes the probability map for this moment and the allocation of searcher-hours, period by period, that gives the highest chance of finding someone who is still walking. Every plan comes with a certified bound on how far it can be from the best possible plan.

## The problem

People who go missing outdoors include overdue walkers, people with dementia who wander, children, and despondent people. Survival falls with every hour, so the first operational periods decide most outcomes. Search managers usually work like this:

1. They draw a **probability-of-area (POA) map**, often by consensus or with distance rings around the last-seen point taken from published lost-person statistics.
2. They **split teams across segments** by eye, or with a one-period rule ("most probability per square kilometre first").
3. They **re-plan from the same map** each period. Areas that were searched and found empty are usually marked down by hand, if at all.

This misses three things:

- **The person keeps moving while the search goes on.** Static maps put effort where they were, not where they will be when the team arrives.
- **Empty searches are evidence.** A negative search should lower the probability of that area, raise it elsewhere, and also change what the person is likely doing: a person who was not found near the start is less likely to have stayed put. In practice this Bayesian update is approximate or skipped.
- **Planning for one period at a time is not optimal for a moving target.** Effort spent now changes where the remaining probability will be later.

Military and coast-guard systems for searches at sea handle moving targets (for example the US Coast Guard's SAROPS), but they are closed. Land tools such as distance-ring plugins and agent-based research prototypes produce a map but not an optimal multi-period plan with negative-information updates. As far as I could find, no open tool does the whole loop on land: terrain-aware movement, exact updates from empty searches and clues, optimal effort for a moving target, and a check of how well calibrated the output is.

## What Seekfold does

| Command | Sub-problem it solves |
|---|---|
| `check FILE` | Validates a scenario (every number bounded) and reports unreachable ground and segments that cannot be searched |
| `map FILE` | Probability map now, drawn as a text map with nested 10/25/50/75/90/99 % regions, the area each region covers, the chance the person has left the mapped area, and probability of area by segment |
| `update FILE` | What the record says: the likelihood of each search and clue, the posterior over movement strategies and speeds, and how each segment's probability changed |
| `plan FILE` | The optimal multi-period effort allocation for a moving target (FAB), compared with myopic re-planning, a static POA plan and a uniform spread, plus how the chance of success changes if sweep widths are wrong (Monte Carlo) |
| `score FILE -x -y` | MapScore of the map for a known find location, compared with distance rings: for debriefs and research |
| `report FILE -o out.html` | Self-contained HTML report (Risograph style, strict CSP, no scripts) |
| `study` | Validation on synthetic searches against a simulated person who does not follow the model |
| `example` | Generates a synthetic scenario |
| `bench` | Timings |

## Example

`examples/creek-valley.json` is a synthetic 4.8 × 4.8 km valley with a creek, two tracks, scrub, forest and a cliff line. A day walker was last seen 4 hours ago. A hasty team covered the start segment (POD 0.5) and two more segments, and a glove has been found on the western track.

```
$ seekfold update examples/creek-valley.json
Hour   event                                   likelihood
   1.00 search V                                 0.835
   2.00 search U                                 0.834
   2.50 search W                                 0.994
   3.00 clue: glove on the western track         1.173

Probability of area before and after the record (largest changes)
  T      6.1% ->  13.0%  (+7.0 points)
  V     21.4% ->  14.4%  (-6.9 points)
  U     21.3% ->  16.7%  (-4.6 points)
```

```
$ seekfold plan examples/creek-valley.json
Creek valley: overdue day walker (synthetic) — plan from 4.00 h after last seen (FAB converged in 12 sweeps)

Period  hours since seen  searcher-hours by segment (largest first)              cumulative POS
   1     4.00–6.00       T 5.9  O 3.6  U 3.4  h 2.2  S 0.9                     13.7% ▒▒▒▒▒
   2     6.00–8.00       T 5.3  V 5.0  U 4.5  O 3.6  S 3.6  N 1.1  +2 more     30.2% █████▒▒▒▒▒▒▒
   3     8.00–10.00      V 7.4  U 6.3  P 6.1  O 4.3  h 3.1  T 3.0  +3 more     44.1% ████████████▒▒▒▒▒▒
   4    10.00–12.00      P 4.7  U 4.5  b 4.4  T 4.4  V 4.2  h 3.9  +3 more     51.7% ██████████████████▒▒▒

Planner                 POS by end   gain over uniform
  FAB (Seekfold)          51.71%     +30.36 points
  Myopic re-planning      51.36%     +30.01 points
  Static POA map          45.60%     +24.25 points
  Uniform by area         21.35%      +0.00 points

If sweep widths are off by a log-normal factor (σ = 0.35, 40 samples): POS 48.4% (5%) · 52.1% (median) · 55.9% (95%)
```

Part of `seekfold map` for the same scenario (`X` last seen, `!` the glove, `~` creek, `^` cliff):

```
  23 .....:::::+++++++++*%**%%***+~++::::::......
  24 .....:::::+++++*+++****%@%**++**+++++::.....
  25 .....::::+++++***++*%**%X@%*~+++::::...:::...
  26 ++:::::::+++++******%%*%@%*+*+::::............
  27 ::****+++++******%%%%+*****+~:::::......      ..
  28 .::::+****%%%%@!%**++*++++++~::::.......
  29 ....::++++++*****++++*++++++~::::.........
     @ 10%  % 25%  * 50%  + 75%  : 90%  . 99% of the probability

Probability the person has left the mapped area: 8.0%
Smallest area holding 50% of the in-map probability: 1.30 km² (130 cells)
```

`seekfold report examples/creek-valley.json -o creek.html` writes the same analysis as one HTML page. **Design style: Risograph**: two spot inks (fluorescent pink for probability, medium blue for tracks, water and segments) printed over each other on cream stock, with slight misregistration and grain, a typewriter body and condensed display type. There are no web fonts or images, and nothing is loaded. Every visual is inline SVG. It was checked at 375, 800 and 1300 px wide with no horizontal overflow.

## Validation

`seekfold study -n 100` (seed 2026, 161 s). It uses 100 synthetic 4.8 km valleys, each with a different terrain and a different simulated person. The simulated person deliberately does **not** follow the model. It is a continuous correlated random walk (heading memory of about 8 minutes) that snaps to tracks, with a log-normal walking speed. The model is a grid Markov chain with three speed classes. So these numbers measure the model when it is wrong, as it always is in the field.

| Measure | Result |
|---|---|
| MapScore, Seekfold map (1 = find cell ranked first, 0 = flat map) | **0.737 ± 0.038** |
| MapScore, distance rings with the *same* distance distribution | 0.603 ± 0.056 |
| Paired difference (what terrain and behaviour add) | **+0.134 ± 0.039** |
| True location inside the 50 % region (raw posterior) | 43.0 % (95 % CI 33–54 %), region covers 2.3 % of the area |
| True location inside the 90 % region (raw posterior) | 73.3 % (95 % CI 63–82 %), region covers 20.6 % of the area |
| After temperature scaling (τ = 0.80, fitted on the first 43 cases), held-out 43 cases | 50 % region: **53.5 %**; 90 % region: **83.7 %** (raw: 44.2 % / 74.4 %) |

Simulated search outcomes use 4 periods × 24 searcher-hours, with the same random detection draws for every planner:

| Planner | Predicted POS | Found | 95 % CI |
|---|---|---|---|
| **FAB (Seekfold)** | 57.1 % | **47 / 100** | 37.5–56.7 % |
| Myopic re-planning | 56.8 % | 46 / 100 | 36.6–55.7 % |
| Static POA map | 49.0 % | 39 / 100 | 30.0–48.8 % |
| Uniform by area | 21.1 % | 24 / 100 | 16.7–33.2 % |

What this shows, honestly:

- The terrain-and-behaviour map ranks the true location clearly better than distance rings with identical distances.
- Planning for a moving target with negative-information updates finds about twice as many people as spreading effort by area. It also clearly beats planning from one static POA map. FAB's advantage over careful myopic re-planning is real in every case (it is warm-started from the myopic plan and cannot get worse) but small: 0.3 points predicted on average.
- **The raw posterior is overconfident** when the true walker is more persistent than the model. Its 90 % region held the truth about 74 % of the time, and the predicted POS (57 %) is about 10 points above what was found (47 %). The drawn regions are therefore tempered by default (τ = 0.8, `-tau 1` for the raw posterior), which restores held-out coverage to within sampling error of the nominal 50 % and close to 90 %. Treat predicted POS as optimistic by roughly that margin.

The tests also check correctness against exact answers:

- **Stone's allocation** against the closed form for two segments, and against an exhaustive simplex grid on 200 random 3-segment problems (with and without caps).
- **FAB** against an exhaustive search of every budget split in a 2-period, 2-segment problem. The **Frank-Wolfe certificate** must cover the gap to that brute-force optimum, and the miss probability must never increase between sweeps.
- **Movement model:** mass is conserved exactly. On flat ground the mean squared displacement equals the continuous chain's Σ rate · distance² · survival exactly. The stopped share equals the Weibull CDF. The backward operator is the exact adjoint of the forward one.
- **Bayesian updates:** the posterior after an empty search equals an independent hand computation of prior × P(missed) / evidence to 1e-12, and a neutral clue (LR = 1) changes nothing.
- **Terrain:** Dijkstra times equal the closed-form octile distance on flat ground; water and steep steps block movement; the Koopman coverage rate equals W·v/A.
- **MapScore** gives 0 for a flat map, 1 for the best cell and −1 for the worst. The Wilson interval matches reference values.
- **Input handling:** 30 malformed-scenario cases, trailing data, deep nesting and oversized files are all refused. 3,000 random byte mutations never panic. A Go fuzz target (`FuzzParse`) ran 1.6 million executions with no failure. Symlinks are refused for both reading and writing.

## Benchmark

`seekfold bench`. 2 CPU cores, 15 hypotheses, 4 periods × 2 h, plan stops when certified within 0.2 points of optimal:

| Grid | Replay 4 h | FAB plan | Sweeps | Per sweep |
|---|---|---|---|---|
| 32 × 32 | 13 ms | 1.2 s | 12 | 99 ms |
| 48 × 48 | 19 ms | 2.4 s | 11 | 216 ms |
| 64 × 64 | 47 ms | 4.2 s | 12 | 347 ms |
| 96 × 96 | 72 ms | 5.1 s | 6 | 849 ms |

Hypotheses are propagated in parallel goroutines, so the times scale down with more cores.

## How to run and test

Needs Go 1.24 or newer. There are no third-party dependencies.

```
go build -o seekfold ./cmd/seekfold
./seekfold check  examples/creek-valley.json
./seekfold map    examples/creek-valley.json -segments
./seekfold update examples/creek-valley.json
./seekfold plan   examples/creek-valley.json
./seekfold report examples/creek-valley.json -o creek.html
./seekfold study  -n 100
go test ./...                                   # 69 tests, about 10 s
go test -race ./internal/motion ./internal/search
go test ./internal/scenario -fuzz FuzzParse -fuzztime 60s
go vet ./...
```

A scenario is one JSON file:

- `elevation`: metres, one row per line of the map;
- `landcover`: `.` open, `f` forest, `s` scrub, `t` track, `w` water, `#` cliff;
- `segments`: letters or digits per cell, `-` for not searchable;
- `ipp`: the last-seen point and its uncertainty in cells;
- `profile`: strategy weights for `random`, `route`, `outward`, `uphill` and `stay`, the walking speed with up to three speed factors, and the Weibull stopping time;
- `searches`: segment, hour, and either searcher-hours or the team's POD;
- `clues`: cell, hour, spread, and likelihood ratio;
- `plan`: periods, searcher-hours per period, searcher speed, sweep width per cover, and an optional cap per segment.

## Security

- **Inputs are bounded.** Files must be regular files of at most 2 MiB (no symlinks, devices or directories). JSON with unknown fields or trailing data is refused. Every number is range-checked and must be finite, and every event hour must lie on the 15-minute grid and before "now". The map is at most 96 × 96 cells, with at most 62 segments, 200 searches, 50 clues, 16 periods, a 240-hour horizon and 15 hypotheses. Together these cap memory (well under 100 MB) and run time. The optimiser also has a wall-clock `-timeout`.
- **Output is safe to open.** The report path must end in `.html` and be a new or regular file in an existing directory; symlinks are refused. All scenario text (names, notes, segment labels) is HTML-escaped. The page has a strict Content-Security-Policy: `default-src 'none'` and one inline style allowed by its SHA-256 hash. There are no scripts and no external requests.
- **No `eval`, shell calls, reflection-based decoding into interfaces, network access or secrets.** Only the Go standard library is used.
- **Checks run:** `go vet` and `gofmt` are clean, the race detector passes on the parallel code, and the fuzzer found no crashes. External linters (staticcheck, gosec) could not be installed in the build environment, so they have not been run.
- **Known limits:** no software is hack-proof, and this has had no external security review. More importantly, **it is a decision aid, not an authority.** The movement model, stopping times and sweep widths are assumptions to be replaced with local data, such as published lost-person statistics for the subject's category and sweep-width trials in the local vegetation. The defaults are illustrative. The validation is on synthetic searches, not real case files. Searches are modelled as happening at the end of each period, and detection is Koopman's random search, which is pessimistic for well-run line searches.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the model, the algorithms and their sources.
