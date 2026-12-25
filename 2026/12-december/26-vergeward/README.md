# Vergeward

**Where to fence a road so fewer animals die: from carcass surveys to the true death toll, and
from the death toll to the fences that save the most, ends included.**

![The top of the HTML report](docs/report.png)

## The problem

Roads kill wildlife on a scale few people see. In Australia they are a leading threat to koalas
(listed as endangered in Queensland, New South Wales and the ACT in 2022), and around the world
they kill millions of animals a year. Road agencies respond with fauna fencing and underpasses,
which cost a few hundred thousand dollars per kilometre, so where they go matters.

Current practice gets two things wrong:

1. **It plans from carcasses found, not animals killed.** Carcasses are scavenged or thrown into
   the verge within days, and surveys done from a car miss many of those still there. Busy
   stretches lose carcasses fastest, so the count is not just too low; it is biased in space.
   Hotspot tools (kernel density or Ripley's K along the road, as in Siriema or KDE+) work on the
   raw finds.
2. **It treats a fence as if the animals vanish.** Animals turned back by a fence often walk to
   its end and cross there (the *fence-end effect*). A short fence with bare ends on a busy road
   can move deaths a few hundred metres instead of preventing them. Tying an end into a culvert or
   underpass changes the picture.

Ecologists who know both problems correct for them by hand, one at a time. Vergeward does both in
one model and plans exactly.

## What is new

No open tool goes from a year of surveys to a fencing plan with both corrections. Vergeward
joins four pieces that usually live apart: GenEst-style detection correction (from wind-farm
fatality monitoring) applied cell by cell along a road; a latent Gaussian model fitted by a
Laplace approximation on a sparse arrowhead matrix, so the corrected kill rate is smooth where data
are thin and carries honest uncertainty; a crossing model (Hels and Buchwald) that turns kills into
crossings and prices the animals displaced to each fence end; and an exact dynamic programme over
fences, end ties and new underpasses that gives the optimal plan for every budget at once, scored
against the posterior, with regret.

## Features

| Command | Sub-problem it solves | How |
|---|---|---|
| `check` | Is the study file complete and consistent? | Strict parser; every carcass must match a survey that covered its km that day; clearance finds set aside |
| `persist` | How long do carcasses last, and does traffic shorten it? | Interval-censored Weibull regression, Nelder–Mead MLE, Hessian standard errors, LRT against exponential |
| `searcher` | How often does a survey find a carcass that is there? | Logistic regression on method (drive/walk) and verge cover, Newton–Raphson |
| `rates` | How many animals does each 100 m kill per year? | Closed-form exposure (incomplete gamma) + Poisson random-walk model, Laplace approximation over a PC-prior grid, trial uncertainty propagated |
| `plan` | Which fences, end ties and underpasses save the most for the money? | Hels–Buchwald crossings, fence-end kernel, exact DP; full cost-benefit frontier; three baselines on the same posterior |
| `robust` | How sure is the plan? | Re-optimised on posterior draws: regret distribution and how often each block is fenced |
| `plan` (sensitivity) | What if the fence-end share is wrong? | The chosen plan re-scored, and the plan re-optimised, for end shares 0, 0.3, 0.6, 0.9 |
| `report` | One page to hand to a road agency | Self-contained HTML, inline SVG, no scripts, hash-pinned CSP |
| `simulate` | Does any of this work? | Synthetic roads with known truth, the full pipeline, calibration and plan quality against the true optimum |
| `selftest` | Are the numerics right? | 21 checks against closed forms, dense algebra, Monte Carlo and brute force |
| `generate`, `bench` | Example data and timings | |

## Example

`examples/ridge-creek-road.txt` is a synthetic 20 km road (invented, not a real place) made by
`vergeward generate --seed 2`: 15 segments, 4 culverts, 40 persistence trials, 70 searcher trials,
a year of weekly drives and monthly walks, and the carcasses those surveys would find.

```
$ bin/vergeward summary examples/ridge-creek-road.txt
...
Animals killed per year (posterior from 400 draws; tau mode 148; Laplace proposal kept 72% effective sample size)
  Whole road: 203 (90% interval 140-296); carcasses found would suggest 61 per year
  so roughly 3.3 animals die for each one found.

Fencing plan for Ridge Creek Road (synthetic) (budget $1,500,000)
  fence effect 90%, 60% of blocked animals walk to an end (reach 400 m), structures take 80% of them

  #   km             length west end           east end                   cost   saves/yr
  1     4.8 - 6.2      1.4km bare end           bare end               $198,000        5.8
  2     7.4 - 9.4      2.0km bare end           bare end               $270,000       13.5
  3    10.6 - 14.6     4.0km tied to structure  tied to structure      $510,000       57.4
  4    15.8 - 19.7     3.9km bare end           tied to structure      $498,000       41.5
  Total: 11.3 km, $1,476,000; saves 118.2 animals a year (90% interval 80.3-179.0) of 203 killed

  Against other ways to spend the same budget (all scored on the same posterior):
  plan                                                       km       saves/yr   90% lo P(VW better)
  Vergeward (corrected rates, ends, anchors)               11.3          118.2     80.3          -
  Optimal but blind to fence ends                          11.3           98.2     66.5       100%
  Optimal on raw finds (no detection correction)            8.4          104.7     70.3        98%
  Hotspot practice (fence where most were found)           10.7           32.1      9.0       100%

  If the end share is not what you assumed (animals saved per year):
  share crossing at fence ends              0      0.3      0.6      0.9
  this plan                             141.6    129.9    118.2    106.5
  best plan for that share              145.9    129.9    118.2    111.8

  Cost-benefit frontier (exact optimum for every budget; animals saved per year):
      $250,000    22.4  #######+
      $500,000    54.5  ##################
    $1,000,000    98.0  #################################
    $1,500,000   118.2  ########################################

Robustness: the plan re-optimised on 24 posterior draws
  expected regret 1.55 animals/yr; median 0.4%, 90th percentile 2.7% of what each draw's own best plan saves
```

Because the road is synthetic, the truth is known: it kills **235** animals a year, inside the
140–296 interval, while the raw count suggested 61. Scored against the truth, Vergeward's
plan saves **150** animals a year, against **153** for the best plan possible, **127** for the
end-blind optimum and **65** for hotspot practice.


`report` puts all of it on one page: the road cell by cell (kills with their interval, finds,
habitat, traffic, structures, fences), the plan, the four plans compared, the frontier, plan
stability, the persistence and searcher fits and the method.

## Validation

`bin/vergeward simulate --reps 30 --seed 2026` builds 30 synthetic 20 km roads (40 persistence
trials, 70 searcher trials, a year of surveys, carcasses simulated one by one), runs the whole
pipeline, and compares it with the truth. Nothing was tuned on these roads. Full output:
[docs/validation.txt](docs/validation.txt).

| Check (30 roads) | Result |
|---|---|
| Carcasses found ÷ animals killed (what raw counts see) | 0.26 ± 0.01 |
| Vergeward road total ÷ truth | median **1.05** (quartiles 0.86–1.34), mean 1.12 ± 0.06 |
| Truth inside the 90 % interval for the road total | **90 %** (27 of 30) |
| Cells whose true rate lies inside their 90 % interval | 85 % ± 2 |
| Top 10 % of 1 km blocks recovered | 55 % ± 6 |
| Persistence mean, estimate ÷ truth | 1.05 ± 0.04 |
| Searcher efficiency (driving), estimate ÷ truth | 0.99 ± 0.04 |
| **Vergeward plan, animals saved as a share of the true optimum** | **96.2 % ± 1.0** |
| Optimal plan that ignores fence ends | 61.5 % ± 5.5 |
| Optimal plan on raw finds (no detection correction) | 88.3 % ± 1.5 |
| Hotspot practice (fence where most carcasses were found) | 35.8 % ± 5.8 |

What this says: raw finds see about a quarter of the deaths; the corrected totals are close to
right with near-nominal intervals for the whole road; the cell-level intervals are a little
narrow (85 % against 90 %), mostly where the simulated hotspots are sharper than the random walk
assumes. For planning, the end effect matters most (ignoring it loses 35 points), then detection
correction (8 points), and the usual hotspot practice saves about a third of what the same money
could.

Two changes came straight out of this study. The first version used the Gaussian (Laplace)
approximation directly and had no priors on the slopes of the trial models; it over-estimated road
totals by about 30 % and covered the truth 80 % of the time. Weakly informative slope priors and an
importance-sampling correction of the Laplace draws brought it to the numbers above. A second run
with 120 persistence trials per road (before those changes) showed persistence bias vanishing,
which is the practical advice: trials are cheap, and they are what limits the accuracy.

The numerical parts are checked separately (`bin/vergeward selftest`, 21 checks): incomplete gamma
and log-gamma against closed forms, the Weibull survival integral against Simpson's rule, the
arrowhead Cholesky against dense elimination, the random-walk log-determinant against its
eigenvalues, the Weibull MLE against a fine grid search, logistic regression against group
logits, exposure against a 400,000-carcass Monte Carlo (17.23 vs 17.30 ± 0.06), the Laplace mode's
gradient, and the fence optimiser against brute force on 40 random roads (identical optimum every
time).

## Run and test

Needs only Bash 4+ and a POSIX awk (tested with mawk 1.3.4); `openssl` or `sha256sum` for the
report's CSP hash.

```
bin/vergeward check  examples/ridge-creek-road.txt
bin/vergeward summary examples/ridge-creek-road.txt            # rates, plan, robustness
bin/vergeward report examples/ridge-creek-road.txt -o road.html
bin/vergeward plan   examples/ridge-creek-road.txt --budget 600000
bin/vergeward simulate --reps 30 --seed 2026                    # validation study
bin/vergeward selftest
tests/run.sh            # full suite (about 3 minutes); tests/run.sh --quick for a shorter fuzz
```

The study file is plain text: a `[study]` block of `key = value` settings (costs, budget, fence
effect, end share and reach, structure funnel share, kill width, animal speed) and tables
`[segments]`, `[structures]`, `[persistence]`, `[searcher]`, `[surveys]`, `[carcasses]`. See the
example for every field.

## Benchmark

On one core of the build machine (mawk 1.3.4); every command refits from the file:

| Step (20 km road, 200 cells, 79 surveys) | Time |
|---|---|
| `check`, `persist`, `searcher` | 0.02 s each |
| `rates` (25 tau values, 400 importance-corrected draws, 20 exposure draws) | 4.2 s |
| `plan` (model + 4 exact DPs + scoring every plan on 400 draws) | 5.5 s |
| `robust` (plus 24 re-optimisations) | 16.1 s |
| `report` | 15.4 s |
| `selftest` (includes 400,000 simulated carcasses and 40 brute-force searches) | 2.4 s |
| `plan` on a 10 km / 40 km road | 3.7 s / 11.7 s |
| `simulate --reps 30` | about 6 minutes |

The planner's work grows as cells × maximum fence length × budget steps × 4 end options; a 40 km
road at $25,000 steps is about 2.4 million table updates.

## The report

* **Design style: Neo-Brutalism.** Thick ink borders, hard offset shadows, flat road-sign yellow,
  sky blue, pink and green, a dotted paper ground, Archivo Black headings and Space Mono text
  (both embedded from `assets/fonts` under the SIL Open Font License). Shapes are mixed on purpose:
  square cards, one card with a single rounded corner, pill navigation and pill toggles.
* **Layout: sticky side rail + bento grid.** The rail holds the brand, the study and a pill
  contents list; the grid packs cards of one, two and three columns densely. Below 900 px the rail
  becomes a header with a sideways-scrolling contents strip; below 640 px the grid is one column,
  and wide charts scroll inside their own frame. Checked at 375, 768 and 1280 px with no sideways
  page scroll.
* **Micro-interactions (CSS only, keyboard and touch friendly):** a *tap pill glide* that slides a
  yellow pill under the chosen layer (Killed, Found, Plan) and fades the others; a *toggle squash*
  switch for the 90 % band whose knob squashes while pressed; a *brutal press* on the method
  steps, which sink into their shadow; a lift on cards and a nudge on contents links. Only
  transform and opacity move; under `prefers-reduced-motion` everything becomes a plain fade.
* All visuals are SVG drawn by the program. No images, no scripts, nothing fetched.

## Security

What is protected:

* **Input bounds.** Study files must be regular files (not links, devices or folders), at most
  5 MB, with no NUL bytes; lines are capped at 1,000 characters and 200,000 lines; every section has
  a row cap; every number must be a plain decimal (no `nan`, `inf`, hex) inside a stated range;
  names may only contain letters, digits, spaces and `().,'/-`. The road is capped at 2,000 cells
  and the plan search at a fixed amount of work, and the whole run at 15 minutes (`timeout`).
* **No injection.** The shell quotes every expansion, refuses file names starting with `-` and
  unknown options, and never evaluates input. Settings reach awk through the environment, not
  through `-v` (which would interpret escapes) or program text. awk opens only the one checked file.
* **Safe output.** The report is written to a temporary file in the target folder and renamed, so
  a failed run never leaves half a page; it refuses to write through a symbolic link or to a
  non-`.html` name. All text placed in the page is HTML-escaped.
* **A locked-down page.** No JavaScript at all. The Content-Security-Policy is `default-src 'none'`
  with the one stylesheet pinned by its SHA-256 hash and fonts only from `data:`; no inline style
  attributes, no external requests, `no-referrer`.
* **Tests for it.** `tests/run.sh` feeds symbolic links, devices, folders, a 6 MB file, NUL bytes,
  overlong lines, `$(...)` in a file name, overflowing and hex numbers, markup in names, gaps in the
  road, impossible carcasses, oversized searches and hostile output paths, and fuzzes 300 mutated
  study files: each must be accepted or refused with a clean error, never crash.

Known limits: no software is hack-proof. awk itself has had bugs, and a very large but valid file
can still take minutes (bounded by the time limit). Study files may describe sensitive locations
of threatened species; the tool never sends data anywhere, but treat the files and reports with the
same care as the data. The ecological parameters (fence-end share and reach, structure funnel
share) are inputs, and a plan is only as good as they are; it is a ranked shortlist for an
ecologist, not an engineering order.

## References

Hels and Buchwald 2001 (*Biological Conservation* 99:331); Huso 2011 (*Environmetrics* 22:318);
Korner-Nievergelt et al. 2011 (*Wildlife Biology* 17:350); Dalthorp et al. 2018 (GenEst, USGS);
Teixeira et al. 2013 (*Biological Conservation* 157:317); Collinson et al. 2014 (*Nature
Conservation* 7:1); Huijser et al. 2016 (*Biological Conservation* 197:61); Plante et al. 2019;
Rue and Held 2005 (*Gaussian Markov Random Fields*); Rue, Martino and Chopin 2009 (*JRSS B*
71:319); Simpson et al. 2017 (*Statistical Science* 32:1); Nelder and Mead 1965; L'Ecuyer 1988
(*CACM* 31:742). Full detail in [HOW-IT-WORKS.md](HOW-IT-WORKS.md).
