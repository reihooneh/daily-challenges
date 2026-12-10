# Redspout

**Reads a village's tubewell arsenic records (rough field kits, old
red/green painted spouts and a few lab results) as what they really are,
then works out which wells to test next, who should walk to which safer
well, and where and how deep to drill. Every answer comes with its
uncertainty.**

Language: Perl 5.36 (core modules only) · Field: groundwater arsenic and drinking-water safety ·
Techniques: Gaussian-process geostatistics with censored likelihoods (expectation propagation),
Bayesian decision analysis (value of information), minimum-cost flow, Monte Carlo risk.

## The problem

Tens of millions of people in Bangladesh, West Bengal, Nepal, Cambodia,
Vietnam and elsewhere drink from shallow tubewells. In parts of the Bengal
basin, those wells tap naturally arsenic-rich groundwater. Long-term exposure
causes skin lesions and cancers of the skin, bladder and lung, as well as
heart disease. The Bangladesh episode has been called the largest mass
poisoning of a population in history (Smith, Lingas & Rahman, *Bull. WHO*
2000). Later estimates put the resulting deaths in the tens of thousands per
year (Flanagan, Johnston & Zheng, *Bull. WHO* 2012). Arsenic in wells varies
sharply from one well to the next, and the most effective measure has been
cheap: **find out which wells are unsafe, and let households switch to a
nearby safe one.**

Current practice gets three things wrong:

- **Kit readings are treated as exact.** A colour chart showing "50" means
  "somewhere around 35–70 µg/L, give or take the kit's own error." Field kits
  misclassify a real share of wells around the 50 µg/L line (van Geen et al.,
  *ES&T* 2005). Millions of spouts were painted red or green from a single
  kit reading, and that record still guides people today.
- **Each well is judged alone.** Arsenic is strongly correlated sideways but
  changes over tens of metres of depth. An untested well next to five red
  ones at the same depth is not a mystery, yet a deep neighbour tells you
  little.
- **Tests, switching and drilling are planned by rule of thumb.** Teams test
  wells at random, or the most uncertain ones, rather than the ones whose
  result would actually change what households do.

Recent work (*Well-switching to reduce arsenic exposure in Bangladesh: making
the most of inaccurate field kit measurements*, GeoHealth 2021) models kit
imprecision well by well. **What Redspout adds** is one open, auditable tool
that:

- models kit, spout and lab records with their exact interval likelihoods;
- shares information between wells through a 3D (across and down)
  Gaussian-process field fitted by expectation propagation;
- turns that posterior into decisions, using value of information for the
  next tests, an optimal flow for switching and a depth profile for drilling;
- carries the uncertainty through to the health numbers.

## Features

| Command | Sub-problem it solves |
|---|---|
| `check` | Validates a survey (kit, lab, spout or untested wells; x/y metres or lat/lon) and summarises it |
| `fit` | Fits the arsenic field: robust variogram start, MAP by EP evidence and Nelder–Mead, Laplace error bars |
| `map` | Text map of P(As > threshold) for a new well at any depth, plus every well's probability and 90% interval |
| `plan` | The next *k* kit tests ranked by value of information, with the exact single-test value for each |
| `switch` | Who should fetch water from which well: min-cost flow with walking limits and per-well capacity |
| `drill` | Depth profile of P(safe) at a spot, or a search of the whole village for the best community-well site and depth |
| `risk` | People above 10 and 50 µg/L, mean dose and excess cancer cases, before and after switching, with 90% intervals |
| `report` | All of the above as one self-contained HTML page |
| `validate` | The simulation study below, on synthetic villages with a known truth |
| `bench` | Timings |
| `demo` | A synthetic village survey (kit or spout records) to try it on |

The HTML report uses a **Wabi-Sabi** design: a washi-paper background, ink
and clay colours, uneven hand-drawn card edges and generous asymmetric white
space. It has no scripts, no remote fonts or images and a strict CSP, and it
works at phone, tablet and desktop widths. Every visual is drawn in SVG.

## Example

The example village is synthetic (`bin/redspout demo --seed 11`): 140
wells, 830 households, 84 of them tested.

```
$ bin/redspout fit examples/village.csv
Fitted model (maximum a posteriori, EP evidence, 113 evaluations)
  field spread (ln units)         1.02
  sideways range (m)               387
  vertical range (m)              37.5
  well-to-well spread (ln)       0.347
  kit error (ln units)           0.353
  reuse with: --hyper sigma=1.018,lh=386.9,lz=37.47,tau=0.3473,sk=0.3533

$ bin/redspout plan examples/village.csv --hyper ... --k 5
Next kit tests (value of information, threshold 50 ug/L)
  expected misclassification loss now: 29.18 household-equivalents
  #   well     depth   hh   P(>50)       gain  exact one cumulative
  1   W106       154   10      23%      0.984      1.181      0.984
  2   W003        52    5      17%      0.532      0.566      1.516
  3   W127        22    4      21%      0.431      0.493      1.947
  4   W031        24    5      33%      0.391      0.407      2.338
  5   W017        22    5      34%      0.351      0.371      2.688

  P(As > 50 ug/L) for a new well 30 m deep;  1180 m x 789 m
  +----------------------------------------------------------------+
  |%%%%%%%%%%@X@@@?@@%X%%%%%%?@@@@@@@@%%%%####*****o++++++========+|
  |%%%?%%%%%@@@@@D@@@X%%%%X%%%@@@@X@@@@@%%%####****+++++======?====|
  |%%%%%%%%@@@@@@@?@%%%%%%%%%%%@@@@@@@@@@%o%###****++++============|
  |%%%%%%%?%@@?@@@%%%%%X%%%%%%%%%%%@@@@X@%%%####***+++==?===X-=?===|
  ...

$ bin/redspout switch examples/village.csv --hyper ...
Switching plan: 830 households, 44 wells may receive
  mean expected arsenic drunk: 45.7 -> 12.6 ug/L
  from     -> to         hh metres     E[As] ug/L   P(>50) now
  W001     -> W092        6     63    227 ->    4   100% ->  0%
  W027     -> W107        6     60    216 ->    4    96% ->  0%
  W126     -> W117       15     39     78 ->   13    84% ->  2%
  ...

$ bin/redspout drill examples/village.csv --hyper ...
Best site for a new community well: (256, 711), drill to 170 m
  P(As <= 50) there 97%; serves 13 groups; expected benefit 6096 household-ug/L
   depth   P(<=50)   P(<=10) median [90% interval]
    150m       71%       10%     30 [    7,   131] ##############
    160m       85%       15%     22 [    6,    82] #################
    170m       97%       33%     13 [    4,    41] ###################   <- shallowest at target

$ bin/redspout risk examples/village.csv --hyper ... --with-switch
Now (3485 people, 400 joint posterior draws; mean [90% interval])
  people drinking above 50 ug/L      1028 [  878,  1172]
  mean concentration drunk (ug/L)    45.4 [ 39.6,  51.8]
  excess lifetime cancer cases      11.87 [10.36, 13.54]
After the switching plan (3485 people, 400 joint posterior draws; mean [90% interval])
  people drinking above 50 ug/L       111 [   50,   215]
  mean concentration drunk (ug/L)    12.6 [  9.9,  16.3]
  excess lifetime cancer cases       3.29 [ 2.60,  4.26]
```

## Validation

**Correctness checks (in `t/`):**

- With Gaussian data, EP reproduces exact GP regression to 1e-9, both
  evidence and prediction.
- With one censored reading, EP matches the closed form exactly.
- With two censored readings, EP matches brute-force 2D integration of the
  true posterior to within 0.001 on the mean and 0.3% on the variance.
- Interval moments match 20,000-point quadrature to 1e-6, including far tails
  where naive formulas give 0/0.
- Gauss–Hermite reproduces normal moments up to degree 10.
- Min-cost flow equals brute-force enumeration on 40 random instances.
- The greedy test batch matches the best pair found by exhaustive search,
  using exact enumeration over every combination of outcomes.
- The site search equals a hand-written exhaustive search.
- The value of information is never negative (asserted for every candidate).

**Simulation study** (`bin/redspout validate --villages 12`): 12 synthetic
villages of 120 wells, with hyperparameters *fitted* per village. The true
depth trend has a different shape from the model's, so the model is
deliberately a little wrong. Scores are for P(As > 50 µg/L) at 560 wells the
model never saw.

| Records | Method | Brier ↓ | log loss ↓ | ECE ↓ | AUC ↑ |
|---|---|---|---|---|---|
| 7-level kit | **Redspout (EP, interval likelihood)** | **0.156** | **0.467** | 0.045 | **0.853** |
| 7-level kit | kriging the readings as exact numbers | 0.157 | 0.470 | **0.037** | 0.852 |
| 7-level kit | vote of 3 nearest tested wells (field practice) | 0.211 | 1.677 | 0.126 | 0.758 |
| red/green spouts | **Redspout** | **0.167** | **0.495** | **0.037** | **0.830** |
| red/green spouts | kriging the readings as exact numbers | 0.183 | 0.545 | 0.093 | 0.817 |
| red/green spouts | vote of 3 nearest tested wells | 0.206 | 1.462 | 0.108 | 0.766 |

With a fine colour chart, plug-in kriging is about as good. With the coarse
red/green record that most villages actually have, its calibration error is
2.5× Redspout's. The 90% predictive intervals covered 85.5% (kit) and 86.6%
(spout) of true values. That is slightly under nominal, because fitted
hyperparameters are plugged in and the depth trend is misspecified.

Realised misclassification loss after 10 more kit tests, judged against the
truth (households; mean ± SE over 12 villages, paired against doing no
further tests):

| Strategy | Loss saved (kit records) | Loss saved (spout records) |
|---|---|---|
| **value of information (Redspout)** | **3.35 ± 0.88** | **4.72 ± 1.50** |
| users × p(1 − p) heuristic | 2.48 ± 1.03 | 3.35 ± 1.72 |
| random wells | 1.70 ± 0.63 | 2.45 ± 1.21 |
| most uncertain wells | 0.25 ± 0.41 | 1.07 ± 1.06 |

The switching plan, judged against the true concentrations, cut the mean
arsenic households drink from **48.0 to 12.1 µg/L**. The share of households
above 50 µg/L fell from **26.9% to 4.9%**. With spout records the figures are
48.0 → 14.4 µg/L and 26.9% → 6.9%.

## Run and test

```
bin/redspout demo > my-village.csv                 # or use your own survey
bin/redspout fit my-village.csv                    # prints a --hyper string to reuse
bin/redspout plan my-village.csv --hyper ... --k 10
bin/redspout report my-village.csv --hyper ... --out report.html
prove -l t                                         # 309 tests
perlcritic --profile .perlcriticrc --severity 4 lib bin
```

Perl 5.36 or later is required, with nothing to install beyond the core modules.

Survey format (CSV; `#` comments allowed, columns in any order):

```
id,x,y,depth,users,test,result
W001,340.9,739.6,57,6,kit,500
W002,1131.3,447.9,34,1,lab,37.5
W003,820,95,210,20,lab,<1
W004,640,410,25,3,spout,red
W005,700,300,30,2,none,
```

## Benchmark

Pure Perl, one core (`bin/redspout bench`, synthetic villages):

| Task | Seconds |
|---|---|
| EP, 50 tested wells | 0.08 |
| EP, 100 tested wells | 0.40 |
| EP, 208 tested wells | 3.6 |
| EP, 287 tested wells | 9.2 |
| fit hyperparameters (98 EP evaluations, 140-well village) | 29 |
| plan 10 tests | 0.72 |
| switching min-cost flow | 0.11 |
| community-well site search | 0.42 |
| risk, 400 joint posterior draws | 0.60 |

## Security

- **Input is untrusted.** The tool reads only regular files: it refuses
  symlinks, directories, devices, and paths that are too long or contain a NUL
  byte. It enforces caps of 1 MB, 600 wells, 400 tested wells, 2,000
  characters per line and 20 columns. It rejects control characters. Every
  number must match a strict pattern, be finite and lie in its range. IDs are
  limited to `[A-Za-z0-9_.-]{1,32}`. The fuzz tests apply 600 random
  mutations, and each is either parsed or rejected with a one-line message
  and no Perl warning.
- **Bounded work.** Every command-line number has a range. There is a global
  time limit (`--time-limit`, default 600 s), and EP sweeps, Nelder–Mead
  evaluations, grid sizes and draw counts are all capped.
- **No code execution paths.** There is no `eval` of strings, no shell, no
  `system`/backticks and no deserialisation of untrusted formats. The CLI
  tests launch the program with list-form `exec`.
- **HTML report.** All text is HTML-escaped. The page has a strict
  Content-Security-Policy (`default-src 'none'`, with the one stylesheet
  allowed by its SHA-256 hash). It has no scripts, no inline style attributes
  and no remote resources. `--out` must be a `.html` path and will not
  overwrite a symlink or special file.
- **No secrets and no network.** Only core Perl modules are used.

**Known limits.** No software is completely secure, and this is no exception.
Perl's own parsers and the C library's `erfc` are trusted. A determined user
can still make a run slow up to the time limit. And this is a **screening
aid, not a laboratory**: confirm unsafe wells, and the wells people switch
to, with a laboratory test. The cancer figures depend on a slope factor that
is a policy choice; the default of 1.5 per mg/kg/day is the long-standing US
EPA IRIS value, and newer assessments are higher. Use them to compare
options, not as forecasts. All example data is synthetic.
