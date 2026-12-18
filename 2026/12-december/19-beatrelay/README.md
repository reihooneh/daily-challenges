# Beatrelay

**Learns how a volunteer CPR-responder scheme really performs from its own alert log, then tunes each zone's alert radius and defibrillator-fetch rule for the most survivors a volunteer's phone can bear.**

## The problem

When someone's heart stops outside hospital, survival falls by roughly 7 to 10 % for every minute without CPR or a shock. Ambulances rarely arrive within eight minutes, so many cities run volunteer responder apps that alert trained people nearby: some go straight to the patient to start CPR, some fetch the nearest public defibrillator (AED) first.

Every scheme has to decide **whom to alert**. Alert too few and nobody comes. Alert too many and volunteers get several alerts a week for arrests they can't reach, and they stop answering or leave. Today most schemes use one fixed radius for the whole region (often about 1 km), and pick the AED rule by rule of thumb. Two quieter problems make it worse:

- **Evaluations are biased by stand-downs.** Volunteers who are still on the way when the ambulance arrives are stood down, so their arrival time is never recorded. Averaging only the recorded arrivals makes volunteers look faster than they are (by about 7 % in the synthetic town here).
- **A single radius ignores the map.** A dense centre with fast ambulances needs a small radius. A thin outskirt with slow ambulances needs a large one and an AED run. One number can't be right everywhere.

Responder schemes, their medical directors and the researchers who study them have no open tool that learns from their own log, handles censoring properly, and turns that into an explicit trade-off between survival and volunteer burden. Beatrelay does that.

## What it does

| Command | Sub-problem it solves |
|---|---|
| `check` | Validates the town (streets, zones, AEDs with opening hours) and the alert log; summarises acceptance and stand-down rates and ambulance times |
| `fit` | Bayesian inference of how likely volunteers are to accept (by distance and night), how fast they really travel (stand-downs treated as censored), and ambulance response by zone, with R-hat, ESS and posterior predictive checks |
| `plan` | For a budget of alerts per volunteer per month, picks each zone's radius and AED-fetch rule. Comes with a Lagrangian certificate of how far from optimal it can be, re-scored on fresh simulations |
| `compare` | Scores any town-wide rule (`--radius`, `--detour`) against the plan and against no volunteers, using paired common random numbers |
| `recruit` | Ranks zones by extra survivors a year from 10 more volunteers |
| `map` | Text maps of where the scheme saves lives and where a volunteer beats the ambulance |
| `report` | A self-contained web page (Claymorphism style) with a live budget slider |
| `simulate` | Writes a synthetic town and alert log with known truth |
| `validate` | Coverage of the posterior intervals and plan quality against the truth |

## Example

```
$ node src/cli.js fit examples/town.json examples/alerts.csv
parameter               median     5 %    95 %  R-hat   ESS
----------------------  ------  ------  ------  -----  ----
accept: intercept       -0.664  -0.792  -0.538  0.999  2513
accept: per km          -1.180  -1.374  -0.990  1.000  2130
accept: night           -0.666  -0.816  -0.523  1.005  1414
travel: log s at 1 km    5.800   5.781   5.818  1.000  3504
travel: distance power   0.740   0.717   0.764  1.000  3184
travel: spread           0.345   0.334   0.358  1.000  3091

What it means
  chance a volunteer accepts at 500 m: 22 % by day, 13 % at night; at 1.5 km: 8 % by day
  typical time to cover 1 km of streets: 5.5 min (spread factor x1.41)
  ignoring the 168 stood-down volunteers would say 5.1 min: 7 % too fast
```

```
$ node src/cli.js plan examples/town.json examples/alerts.csv
Plan for at most 2.00 alerts per volunteer per month
zone       rule                              survival  alerted/arrest  volunteer first  AED first
---------  --------------------------------  --------  --------------  ---------------  ---------
Harbour    800 m, fetch if detour <= 600 m     22.1 %            24.0             98 %       77 %
Centre     600 m, fetch if detour <= 600 m     22.7 %            23.1             97 %       58 %
Station    800 m, fetch if detour <= 600 m     22.8 %            30.4             97 %       75 %
Parkside   1000 m, fetch if detour <= 600 m    21.5 %            24.0             95 %       88 %
Hillcrest  1000 m, always fetch                20.0 %            27.5             94 %       95 %
Outskirts  1000 m, always fetch                18.3 %            17.2             82 %       83 %

Lagrangian certificate: the best possible plan is at most 0.076 survivors per 100 arrests better (price of an alert: 0.1106).

Re-scored on fresh simulated arrests
  no volunteers:        10.33 +- 0.10 per 100 arrests, 0.00 alerts/volunteer/month
  current rule (1000 m, no AED fetch): 13.66 +- 0.09 per 100 arrests, 2.91 alerts/volunteer/month
  this plan:            21.47 +- 0.12 per 100 arrests, 1.90 alerts/volunteer/month
  plan minus current rule (paired): +7.71 +- 0.12 survivors per 100 arrests
```

```
$ node src/cli.js recruit examples/town.json examples/alerts.csv
zone       per year    +-
---------  --------  ----  --------------------
Outskirts      0.57  0.05  ████████████████████
Parkside       0.53  0.05  ██████████████████▍
Hillcrest      0.48  0.05  ████████████████▊
Station        0.33  0.04  ███████████▋
Harbour        0.25  0.03  ████████▋
Centre         0.23  0.03  ███████▉
```

`map` draws the town in text (`A` marks an AED, darker means more survival gained), and `report` writes [examples/report.html](examples/report.html): KPI tiles, a street map coloured by survival gain, a budget slider that re-solves the plan in the browser, the survival–burden frontier, recruitment bars and the posterior table.

**Design style: Claymorphism.** Soft pastel clay cards with double outer shadows and inner highlights, chunky rounded tiles, a rounded system typeface and a pressed-in slider track. All visuals are inline SVG drawn by the tool. No images and no external fonts.

## Validation

All numbers come from `node src/cli.js validate` (44 s). The data are synthetic schemes with known true parameters, so the truth is known exactly.

**Part A: are the intervals honest?** 24 synthetic 10-month logs, 90 % posterior intervals:

| parameter | coverage | mean width | bias |
|---|---|---|---|
| accept: intercept | 96 % | 0.368 | 0.034 |
| accept: per km | 92 % | 0.576 | −0.063 |
| accept: night | 100 % | 0.431 | −0.031 |
| travel: log s at 1 km | 100 % | 0.054 | −0.005 |
| travel: distance power | 88 % | 0.069 | −0.009 |
| travel: spread | 92 % | 0.034 | −0.001 |

Overall, 136 of 144 intervals (94 %) held the truth. The censoring-blind fit that drops stood-down volunteers is biased by −0.069 in log time (volunteers look 7 % faster), roughly 14 times the bias of Beatrelay's fit. The worst R-hat was 1.023.

**Part B: are the plans better?** Every plan is scored with the true parameters on 3,000 fresh arrests per zone. The budget is 2.0 alerts per volunteer per month:

| plan | survivors per 100 arrests | alerts / volunteer / month |
|---|---|---|
| no volunteers | 9.77 ± 0.04 | 0.00 |
| alert everyone within 1 km | 13.18 ± 0.04 | 2.93 |
| 1 km, fetch an AED if the detour ≤ 300 m | 20.79 ± 0.05 | 2.93 |
| best single town-wide rule within budget (600 m, always fetch) | 19.63 ± 0.06 | 1.18 |
| **Beatrelay plan learned from the log** | **21.35 ± 0.05** | **1.92** |
| oracle plan made from the true parameters | 21.36 ± 0.05 | 1.91 |

The plan learned from 18 months of log is within 0.01 survivors per 100 of the oracle. It beats the usual 1 km rule with an AED run by 0.56 per 100 arrests while sending 35 % fewer alerts, and beats the best single rule that fits the budget by 1.7. An honest finding: in this town, the plan made from the censoring-blind fit is just as good (21.35). Here the speed bias shifts the estimated survival levels but not which rule wins. Where the bias matters is in reporting how often volunteers beat the ambulance, which it overstates.

**Checks against exact answers** (in `npm test`):
- Pólya-Gamma draws against the closed-form mean and variance at five tilts.
- The logistic Gibbs posterior mean against 1-D quadrature (to 0.02).
- The censored Gibbs fit against ordinary least squares when nothing is censored, and against the truth with 30 % censoring.
- The truncated normal against the inverse Mills ratio.
- Normal CDF values against Abramowitz & Stegun.
- Dijkstra against Floyd–Warshall on random graphs.
- Expected survival against the closed-form integral for a Poisson field of volunteers (within 4 standard errors).
- Alert counts against the exact expectation at a fixed spot.
- The Lagrangian plan against brute force on 61 instances: it is always feasible, never beats the optimum, and its certificate always holds.

## Run it

Needs Node.js 20 or newer. There are no dependencies.

```
node src/cli.js simulate --out examples          # synthetic town + 18 months of alerts
node src/cli.js check  examples/town.json examples/alerts.csv
node src/cli.js fit    examples/town.json examples/alerts.csv
node src/cli.js plan   examples/town.json examples/alerts.csv --budget 1.5
node src/cli.js compare examples/town.json examples/alerts.csv --radius 1300 --detour 300
node src/cli.js recruit examples/town.json examples/alerts.csv
node src/cli.js map    examples/town.json examples/alerts.csv
node src/cli.js report examples/town.json examples/alerts.csv --out examples/report.html
node src/cli.js validate            # or --quick
npm test                            # 27 tests, about 14 s
npm run bench
```

**Inputs.** `town.json` has `zones` (volunteers and arrests per month), `nodes` as `[x, y, zone]` in metres, `edges` as `[a, b]` or `[a, b, metres]`, `aeds` as `{node, hours: [open, close]}`, and optional `settings` (`budget`, `collapseToCallS`, `bystanderCprProb`, `dispatcherCprS`, `aedRetrievalS`, `ambulanceDefibS`). `alerts.csv` has one row per volunteer alerted, with these columns: `alert_id, zone, hour, ambulance_s, straight_m, route_m, accepted, arrival_s, censored`. A row with the volunteer fields left empty records an alert that reached nobody.

## Benchmark

Node 22 on one core, synthetic town (396 nodes, 662 streets, 14 AEDs, 190 alerts, 7,460 volunteer rows):

| stage | time |
|---|---|
| Dijkstra from every node (396 runs) | 17 ms |
| 100,000 Pólya-Gamma draws | 30 ms |
| posterior, 4 chains × 1,500 sweeps | 12.2 s |
| score 36 policies × 6 zones × 600 arrests | 218 ms |
| Lagrangian plan (6 zones × 36 policies) | 0.19 ms |
| brute force 4 zones × 12 policies (20,736 plans) | 5.5 ms; Lagrangian 0.06 ms |
| full analysis (fit, plan, recruitment, map) | 13.6 s |

The Gibbs sampler dominates the run time: it draws one Pólya-Gamma variable per alerted volunteer per sweep.

## Security

**What's protected**
- Input files must be regular files under 20 MB: no directories, devices or FIFOs. Paths with NUL bytes are refused.
- Output files must be regular files or new files in an existing folder. Symlinks and directories are refused.
- JSON is parsed with a reviver that rejects `__proto__`, `constructor` and `prototype` keys.
- Every number is range-checked. Nodes, edges, zones, AEDs, rows and field lengths are capped (see `LIMITS` in `src/validate.js`).
- Zone names and alert ids are whitelisted, so a CSV cell like `=cmd()` is refused.
- Command-line options are bounded: `--sims` runs from 50 to 20,000, and the distance cache is capped at about 160 MB.
- There is no `eval`, no `Function`, no shell, no network access and no dependencies.
- The web page carries a strict Content-Security-Policy (`default-src 'none'`). Only its own SHA-256-hashed style and script may run.
  - Embedded data sits in a JSON block with `<`, `>` and `&` escaped.
  - All text is HTML-escaped. There are no inline `style` attributes and no external requests.
- Tests fuzz the log parser with 3,000 random inputs and feed in hostile JSON, CSV and paths.
- ESLint (recommended rules plus eslint-plugin-security) reports 0 errors. The remaining warnings are `detect-object-injection` on numeric array indexes and `non-literal-fs-filename` on the validated user paths.

**Known limits.** No software is perfectly secure, and this is a planning aid, not a dispatch system.
- The CSP is delivered as a `<meta>` tag, so it cannot set `frame-ancestors`.
- A very large town still takes minutes to simulate. Run times are bounded by the input caps rather than by a timeout.
- The model is only as good as its assumptions:
  - The Valenzuela survival model was fitted to 1990s data.
  - Volunteers are placed at random within their home zone.
  - Acceptance depends only on distance and night.
  - Volunteers who decline are assumed to decline independently.
- Check the posterior predictive p-values before trusting a plan, and treat its survival figures as comparative, not absolute.
