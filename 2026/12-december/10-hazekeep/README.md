# Hazekeep

**Keeps wildfire smoke out of the air your household actually breathes.** From a few days of cheap sensor readings it learns how smoke gets into each room of *your* home, and then works out which purifiers to buy, which room each one goes in and what speed to run it at by day and by night. You set the budget, the power limit and how loud a bedroom may be at night. It tells you how sure it is.

## The problem

Wildfire smoke now reaches hundreds of millions of people a year, far beyond the fire zones (Sydney 2019–20, the US west coast and New York 2023, Canada 2023 and 2025). Fine particles (PM2.5) from smoke are linked to more emergency visits for asthma and COPD, heart attacks and deaths, and young children, older people and pregnant women are the most at risk. Most smoke exposure happens **indoors**, because that is where people are, so what matters is the air inside.

Current practice is rule-of-thumb: "pick a room, buy a purifier with a CADR of two-thirds of the floor area, run it on high". This advice has real gaps:

* **Every home leaks differently.** The share of outdoor smoke that ends up inside (the infiltration factor) ranges from about 0.3 to over 0.8 between homes. A rule of thumb can't know which one you live in.
* **People move between rooms**, and the air does too. A purifier in the living room helps the bedrooms through open doors, but by how much?
* **Noise decides what really runs at night.** A unit that is too loud gets switched off, so a plan that ignores noise fails exactly when people are asleep.
* **Low-cost sensors are now common** (PurpleAir-type sensors indoors and out), but owners have no tool that turns their readings into decisions. Research papers estimate infiltration for one room at a time (e.g. Allen et al. 2003; Lunderberg et al. 2023). None of them turn that into a placement plan with uncertainty.

Hazekeep closes that loop. Readings go in, and out comes a calibrated model of your home and a plan proven optimal for it, with error bars.

## What it does

| Command | Sub-problem it solves |
|---|---|
| `correct` | Cleans raw sensor data: drops readings where the A and B channels disagree, applies the US EPA extended smoke correction (Barkjohn et al. 2021, 2022) and counts hours in each AQI category (2024 breakpoints). |
| `fit` | Learns penetration, air exchange, deposition, room-to-room mixing, purifier derating, sensor noise and unmodelled sources from the log. Uses a Kalman-filter likelihood, a quasi-Newton mode, a Laplace start and adaptive Metropolis. Reports R̂, ESS, how much each parameter was learned, and a **held-out forecast check**. |
| `forecast` | Hour-by-hour AQI strips for every room through a design smoke episode, with and without the plan. |
| `plan` | The best purifiers, rooms and day/night speeds within the budget, wattage and per-room noise limits. Exact branch and bound, compared with the usual advice on posterior draws the search never saw. |
| `cleanroom` | The always-on CADR each room needs to stay under a target (WHO 24-h guideline 15 µg/m³ by default) with 90 % confidence. |
| `report` | All of the above as a single HTML page, with a floor plan you can scrub hour by hour. |
| `validate` | Plants known truths in random synthetic homes and checks how often the intervals contain them. |
| `bench` | Timings of the main algorithms. |

## Example

`examples/smoke-house.json` is a six-room house with three days of 10-minute readings: an outdoor sensor (raw A/B channels, including some channel faults), indoor sensors in the living room and main bedroom, and a 200 m³/h purifier that ran in the living room for the last day and a half. The data is synthetic, generated from known "true" parameters so the answers can be checked.

```
$ node dist/src/cli.js plan examples/smoke-house.json
Best plan (proven optimal for the search sample):
  • DIY box-fan filter cube → Living room: day speed 1 (420 m³/h, 47 dBA), night speed 1 (420 m³/h, 47 dBA)
  • DIY box-fan filter cube → Study: day speed 1 (420 m³/h, 47 dBA), night speed 1 (420 m³/h, 47 dBA)
  • Compact HEPA purifier → Main bedroom: day speed 3 (240 m³/h, 49 dBA), night speed 2 (160 m³/h, 38 dBA)
  • Compact HEPA purifier → Kids' room: day speed 3 (240 m³/h, 49 dBA), night speed 2 (160 m³/h, 38 dBA)
  cost 510 of 520, peak power 162 W

what the household breathes  mean PM2.5  vs nothing
───────────────────────────  ──────────  ──────────
no purifiers                 85.2 µg/m³
usual advice (EPA guide)     16.6 µg/m³       −81 %
Hazekeep plan                11.5 µg/m³       −87 %

Plan beats usual advice by 5.12 µg/m³ (90 % over the posterior: 4.93 to 5.30), better in 100 % of held-out posterior draws.
Search: 1622 nodes, 1394 exposure evaluations, 3.5 s.

Hourly AQI-equivalent, each character one hour (posterior median), starting 0:00
outdoor       -----==▒▒▒▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓███████████▓▓▓▓▓▓▓▓▓▓▓▓▓▓████▓▓▓▓▓▒▒▒===----
Main bedroom  ....----==▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▓▓▓▓▓▓▓▓▓▓▓▒▒▒▒▒▒▒▒▒▒▒▒▒▓▓▓▓▒▒▒▒▒▒▒==-----  nothing
              ..........---------...---------------------------------------...........  plan
Kids' room    ....----==▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▓▓▓▓▓▓▓▓▓▓▓▒▒▒▒▒▒▒▒▒▒▒▒▒▓▓▓▓▒▒▒▒▒▒▒==-----  nothing
              ............-----.....---------------------...---------------...........  plan
. Good   - Moderate   = Unhealthy for sensitive groups   ▒ Unhealthy   ▓ Very unhealthy   █ Hazardous
```

The usual advice puts the big box-fan cube in the kids' room. At night it is too loud there (47 dBA against a 40 dBA limit), so it has to be switched off just when the child is asleep. Hazekeep puts the loud, cheap cubes where nobody sleeps (living room, study). Through the open doors they clean the air the bedrooms draw from, while the quiet units run in the bedrooms. That cuts the smoke breathed by a further 31 % compared with the usual advice.

```
$ node dist/src/cli.js fit examples/smoke-house.json
parameter               median   90% interval  learned     R̂  ESS      truth
penetration P            0.836  0.687 – 0.970     58 %  1.014  237      0.84
air exchange a (/h)      0.408  0.345 – 0.503     99 %  1.013  237      0.42
deposition k (/h)        0.182  0.092 – 0.242     86 %  1.009  321      0.19
mixing multiplier m      1.158  1.043 – 1.310     99 %  1.020  267      1.25
purifier derating η      0.805  0.748 – 0.866     92 %  1.022  256      0.82
sensor noise σ (µg/m³)   1.100  0.929 – 1.261    100 %  1.027  183      1.10
unmodelled sources q     1.155  0.475 – 1.823     97 %  1.017  188      1.60
Steady-state infiltration factor: every room 0.577 (90 %: 0.571 – 0.585)        truth 0.578
Held-out check (170 readings never used for fitting): 53 % inside the 50 % band, 91 % inside the 90 % band.
```

(The "truth" column is added here for the README; the tool never sees it.) All seven planted values lie inside their 90 % intervals. "Learned 58 %" for penetration is an honest result: the log pins down the *product* of penetration and the air-exchange share very well (F_inf ±1 %) but cannot fully separate the two, and the report says so.

`report` writes a single HTML page in the **Swiss (International Typographic) style**: strict 12-column grid, one red accent, flush-left sans-serif type and numbered sections. It has a floor plan coloured by AQI category with an hour slider and a "no purifiers / with the plan" toggle, per-room timelines with 90 % bands against the WHO guideline, the plan, clean-room sizes and the fit. It works with no network, has no external fonts or images, and was checked at 390, 820 and 1280 px wide with no overlap or horizontal scroll.

## Validation

| Check | Result |
|---|---|
| Matrix exponential vs closed forms (diagonal, rotation, nilpotent) and expm(A)·expm(−A) = I on 50 random matrices | ≤ 1e-11 relative error |
| Exact multi-room steps vs independent fine RK4 on 10 random homes | ≤ 1e-9 |
| Van Loan process-noise covariance vs Simpson quadrature | ≤ 1e-8 |
| Single-room infiltration factor and step response vs textbook formulas | ≤ 1e-12 |
| Kalman log-likelihood vs brute-force joint Gaussian density (with a missing reading) | ≤ 1e-8 |
| Adaptive Metropolis on a ρ = 0.9 Gaussian: mean, variance, covariance | within 0.1–0.15 |
| ESS on AR(1) chains vs theory N(1−φ)/(1+φ) | within 15 % |
| Sampling the prior by MCMC vs drawing it directly (checks every Jacobian) | medians within 8 % |
| Branch and bound vs exhaustive search, 12 random homes and catalogues | identical optimum every time |
| Clean-room CADR vs closed form V(P·a·C_out/target − a − k)/η | within 1 m³/h |
| Example: planted truth in 90 % intervals; held-out 90 % band coverage | 7 / 7; 91 % |
| **Synthetic homes (`validate --homes 30`)**: interval coverage over all 7 parameters | 50 % intervals: 49 % on average (33–60 % per parameter); 90 % intervals: 94 % (90–100 %) |
| Infiltration factor error, Hazekeep vs Allen et al. (2003) regression | mean absolute error **0.010 vs 0.035** (3.5× smaller); truth in the 90 % interval 83 % of homes |

The 30 synthetic homes have 3–5 rooms, one or two sensors, two days of smoke and a purifier switched on halfway, and took 316 s to run. Coverage near 50 % and 90 % is the target: intervals that are too narrow would be overconfident, and intervals that are too wide would waste the data. With 30 homes each rate has a standard error of about ±5–9 points, so the 83 % for the infiltration factor sits at the edge of what chance allows and is worth a larger study.

## Benchmark

On the example (six rooms, 432 ten-minute steps), Node 22, one core:

```
matrix exponential, 7×7 (Padé 13)                    48.1 µs
one-step discretisation with Van Loan noise          110.1 µs
Kalman log-likelihood, 432 steps × 2 sensors         2.07 ms
exposure of one plan over 16 posterior draws         1.48 ms
full fit: 4 chains × 2000 iterations + quasi-Newton  12.65 s
exact purifier plan (branch and bound)               5.02 s  (1622 nodes, 1394 evaluations)
```

## Run and test

Needs Node 20 or newer. The only dependencies are TypeScript and Node's type definitions, both pinned and used for development only.

```
npm install
npm run build
node dist/src/cli.js example --out my-home.json      # start from the worked example
node dist/src/cli.js report my-home.json --out report.html
npm test                                              # 34 tests, about 20 s
npm run lint                                          # tsc --strict, no emit
```

To use your own home, describe the rooms (volume, a rough floor-plan box), which rooms open onto which (a guess of the air exchanged, m³/h), who is where when, and the readings (raw `{a, b, rh}` or corrected µg/m³, `null` for gaps). Add the purifiers you could buy (CADR, dBA and watts per speed) and your limits. A log where a purifier is on for part of the time lets Hazekeep measure how well purifiers really work in your rooms.

## Security

* **Input is hostile until checked.** Files are opened without following symlinks (`O_NOFOLLOW`), must be regular files and at most 8 MB. JSON keys `__proto__`, `constructor` and `prototype` are refused. Every number is range-checked, every list has a size cap (12 rooms, 20 000 steps, 8 purifier units, 5 speeds), every room reference is resolved, and names may not contain control characters.
* **No code execution paths.** There is no `eval`, no `Function`, no shell, no child processes, no network, and no deserialisation beyond `JSON.parse`.
* **The HTML report** escapes every user string. Embedded data is JSON with `<`, `>` and `&` escaped so it cannot close its tag. A strict Content-Security-Policy (`default-src 'none'`) allows only the one inline stylesheet and the one script, each pinned by its SHA-256 hash, with no inline style attributes. Output files are written without following a planted symlink.
* **Bounded work.** The sampler and the plan search have deadlines. If the search stops early, the plan is reported as "not proven".
* **Tested:** 400 structural mutations and 200 byte-level corruptions of the scenario JSON only ever produce a clean error. Tests also cover symlink and oversize files, a script-injection room name and bad CLI arguments.
* **Known limits.** No software is 100 % hack-proof. This tool trusts the Node.js runtime and the operating system. A crafted input can still make it run for up to its deadlines (a few minutes), so don't expose it as a public web service without your own rate limits.

## Honest limits of the science

* It is a model. It assumes each room is well mixed and the whole house leaks through one envelope (the same penetration and air exchange everywhere). Window opening, range hoods and HVAC changes during the log are not modelled.
* Indoor sources such as cooking and candles are absorbed as random noise, not identified. Very spiky logs widen the intervals.
* The plan is exact for the posterior *sample* it searched. Its advantage is then measured on separate draws to avoid flattering itself.
* Noise levels are combined as incoherent energy in each room. Sound passing through walls is not modelled, so the general limit applies to every room at all times.
* Not medical advice. Leave the area if told to, follow official smoke warnings, and wear a well-fitted P2/N95 mask when you must be outside.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the maths, the design and the references.
