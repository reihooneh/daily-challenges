# Swabtrail

**Who caught it on the ward?** Swabtrail reads a hospital ward's admissions and
screening swabs for a drug-resistant organism (MRSA, VRE, CPE) and works out
how much of the spread is patient-to-patient, which carriers picked it up on
the ward and on which day, whether transmission has stepped up recently, and
which screening policy would prevent the most for the money.

Rust, no dependencies. Ten subcommands, an editorial-style HTML report, and a
validation study against brute force, closed forms and known truth.

## The problem

Drug-resistant bacteria such as MRSA, vancomycin-resistant enterococci and
carbapenemase-producing Enterobacterales spread inside hospitals, mostly
silently: most people carrying them have no symptoms, but carriers can go on
to serious bloodstream and wound infections, and antimicrobial resistance is
linked to over a million deaths a year worldwide. Infection-prevention teams
screen patients with swabs and isolate carriers. Then they have to answer
questions with real consequences: *is this ward spreading it, or are carriers
just arriving from the community and other hospitals? Is there an outbreak?
Should we screen more often, or spend the money on hand hygiene?*

Current practice answers with a counting rule: a first positive swab more
than 48 hours after admission is called "hospital-onset". The rule is easy
but wrong in predictable ways:

* a swab misses roughly 10–30% of carriers, so a carrier whose admission swab
  was falsely negative is counted as a ward acquisition;
* carriers who are never swabbed again before discharge are never counted, so
  real spread is missed;
* it says nothing about *why* acquisitions happen (other patients vs other
  sources), how sure we should be, or what a change of policy would do.

Statistical methods that fix this exist in the research literature — hidden
Markov and data-augmentation models of ward transmission (Cooper et al. 1999;
Forrester et al. 2007; Kypraios et al. 2010; Worby et al. 2013) — but they live
in one-off research code, usually slow MCMC, and none gives a ward team
patient-level attributions, an outbreak test and a costed policy comparison
from a plain admissions-and-swabs file.

## What Swabtrail does that is new

* **Exact inference for ICU-sized units.** The hidden state is *which of the
  patients now on the ward are colonised*. Swabtrail runs the forward–backward
  algorithm over every subset (up to 14 patients at once), enumerating only the
  susceptible stayers' sub-masks so a day costs O(3ⁿ). It matches brute force
  over every possible history to 10⁻¹⁵.
* **A closed-form filter for big wards.** For larger wards it keeps one
  probability per patient (Boyen–Koller assumed-density filtering), using the
  identity E[e^{−βP}] = Π (1 − mⱼ(1 − e^{−βwⱼ})) so each day costs O(n). It is
  checked against the exact engine.
* **Patient-level attribution.** Exact smoothing (small wards) or a mean-field
  fixed point (large wards) gives each patient P(brought in), P(acquired on
  the ward), P(from another patient) and the most likely acquisition day, and
  flags where the 48-hour rule gets it wrong.
* **Honest uncertainty.** Profile-likelihood intervals for the transmission and
  background rates, Wald intervals elsewhere, and parameter draws carried into
  every what-if.
* **Policies with statistical guarantees.** The real census is replayed under
  other screening policies with perfectly common random numbers; a two-stage
  ranking-and-selection procedure picks the cheapest with
  multiple-comparisons-with-the-best intervals.
* **An outbreak alarm.** A likelihood-ratio scan over "recent" windows, with a
  parametric-bootstrap p-value, asks whether transmission has stepped up.

## Features

| Command | What it answers |
|---|---|
| `fit` | Importation, background and transmission rates with 95% intervals; expected ward acquisitions and the share from other patients; the ward reproduction number R_A |
| `attribute` | For each carrier: brought in or acquired, from whom (patients vs background), most likely day, and the 48-hour rule's verdict |
| `timeline` | A text chart of the ward, a row per stay and a column per day, shaded by the chance of carriage, with every swab and the expected number of carriers |
| `scenario` | The real admissions replayed under other policies, with 90% ranges from parameter uncertainty |
| `plan` | The cheapest policy (swabs, isolation days, hygiene programme, acquisitions) by ranking and selection |
| `alarm` | Has transmission stepped up? Scan statistic and bootstrap p-value |
| `report` | All of it as one self-contained HTML page |
| `demo` | A synthetic ward record to try (optionally with a planted outbreak) |
| `validate` | The simulation study below |
| `bench` | Timings |

The HTML report uses an **Editorial (broadsheet newspaper)** design: a
small-caps masthead, double rules, a red drop cap, justified newspaper columns
with column rules, a pull quote and italic figure captions, in a serif type
stack already on the reader's device. Every figure is drawn in SVG. It has no
scripts, no remote fonts or images, a strict Content-Security-Policy that pins
the one stylesheet by its SHA-256 hash, light and dark themes, and has been
checked for overlap and sideways scrolling at phone (390 px), tablet (820 px)
and desktop (1366 px) widths.

## Example

`examples/ward.csv` is synthetic (`swabtrail demo --outbreak`): a 16-bed ward
over 240 days, admission swabs and repeat swabs every 4 days, carriers isolated,
true transmission β = 0.015 rising fourfold from 19 July. The input format is
two kinds of line:

```text
stay,P0001,2026-01-05,2026-01-07      patient, admitted, discharged
test,P0001,2026-01-05,neg             patient, swab day, result
```

```text
$ swabtrail fit examples/ward.csv
Ward record: 471 stays, 3707 patient-days, 1100 swabs, 240 days (2026-01-05 to 2026-09-01), up to 16 patients at once
Engine: assumed-density filter (attribution by mean-field smoothing)   log-likelihood -379.558   1012 evaluations   isolation effect rho = 0.5

parameter                                          estimate   95% interval
-------------------------------------------------  ---------  ------------------------
phi   colonised on arrival                            0.0805  0.0577 – 0.1113 (Wald)
alpha background acquisition / patient-day                ≈0  0 – 0.0033 (profile)
beta  transmission / carrier / patient-day            0.0212  0.0182 – 0.0240 (profile)
sens  swab sensitivity                                0.8000  fixed

Expected ward acquisitions: 115.4  (100% from other patients, 0% background; background share 95% range 0–7%)
Ward reproduction number R_A under current practice: 1.301  (each carrier directly causes 1.30 acquisitions)
```

(β is above the baseline 0.015 because the fit averages over the planted
outbreak, which `alarm` then finds.)

```text
$ swabtrail timeline examples/ward.csv --from 2026-07-20 --to 2026-08-31 --rows 10
Ward timeline 2026-07-20 to 2026-08-31   (· <5%  ░ <25%  ▒ <50%  ▓ <75%  █ ≥75% chance colonised;  + positive swab  - negative swab)

           |      |      |      |      |      |      |
P0362      █+  ward 100%
P0378      +  ward 82%
P0380      ·-·░░-▒▓█+███+███-███+██  ward 100%
P0382      ··-░░░
P0383      ···-░░
P0384      ···-··░-
P0385      -░░░
P0386      -▒▓█+███  ward 98%
P0387      ░-▒▒▓+  ward 98%
P0388      ·-···-
… 83 more stays (narrow the window with --from/--to)

carriers   ▂▂▂▃▃▄▄▆▆▆▅▅▆▇▇▇▇▇▇█▇█▆▇▇▆▇▆▇▆▇██▇▇██████▇▆  (expected carriers on the ward, peak 11.6)
```

```text
$ swabtrail scenario examples/ward.csv
policy                                         acq/1000 pd  90% range      from pts  swabs/1000pd  iso-days/1000pd   R_A
current: admission + every 4 d, isolate              31.99  19.68 – 44.51      100%           297              155   1.30
no screening                                         55.21  41.26 – 67.17      100%             0                0   2.08
admission swab only                                  48.28  33.99 – 62.87      100%           127               57   1.37
admission + weekly                                   38.20  24.01 – 52.90      100%           197              128   1.34
admission + every 3 days                             29.55  18.07 – 41.56      100%           374              164   1.28
admission + weekly + hand hygiene                    25.15  13.22 – 36.15      100%           197              105   1.07

$ swabtrail alarm examples/ward.csv | tail -3
Scan statistic 43.36: strongest evidence for transmission x3.2 since 2026-07-22.
Parametric bootstrap p-value 0.010 (99 replicate wards). ALARM: transmission has stepped up.
```

The planted outbreak began on 19 July; the scan puts it at 22 July.
`examples/report.html` is the full report for the same ward.

## Validation

`swabtrail validate` (synthetic wards with a known truth; full run 43 s):

| Check | Result |
|---|---|
| Exact forward algorithm vs brute force over every complete history (30 tiny wards) | max \|Δ log-likelihood\| = 1.8 × 10⁻¹⁵ |
| Exact forward–backward attribution vs brute-force posterior | max error 3.9 × 10⁻¹⁶ |
| Mean-field attribution vs exact posterior (166 patients) | mean error 0.007, worst 0.17 |
| Assumed-density filter vs exact likelihood (40 eight-bed units × 90 days) | mean \|Δ\| 0.0029 log-lik units per swab (max 0.012) |
| Filter's estimate judged by the exact likelihood (10 refits) | costs 0.08 log-lik units on average; inside the exact 95% confidence region in 10/10 |
| 95% profile interval for β covers the truth (100 sixteen-bed wards × 180 days) | **96/100** (Wald: 92/100) |
| Error in ln β̂ | median \|error\| 0.135, bias −0.23; 2/100 fits put the spread on background sources instead (β and α trade off when data are thin) |
| Ward acquisitions, mean absolute error | **3.97** (Swabtrail) vs **12.45** (48-hour rule) |
| Carriers with a positive swab classified imported/acquired correctly | 93.9% vs 93.9% (48-hour rule); AUC of P(ward) = 0.962 |
| Ward reproduction number: closed form vs Monte Carlo of single carriers | 0.950 vs 0.946 ± 0.011 |

The main gain over the 48-hour rule is in counting: it finds the acquisitions
the rule cannot see (carriers never caught by a later swab), cutting the error
in the number of ward acquisitions by a factor of three. For carriers who *do*
test positive, the rule and the model agree about as often as each other.

The test suite (31 tests) also checks the single-patient likelihood against a
hand-derived closed form, Nelder–Mead on Rosenbrock's function, Student-t
quantiles against tables, SHA-256 against the FIPS vectors, that common random
numbers make swabbing without isolation change nothing at all, that the scan
finds a planted outbreak in the right place, and fuzzes the parser with random
bytes and random structured records.

## Benchmarks

`swabtrail bench` (one core of a cloud container):

| Engine | Ward (180 days) | Time per log-likelihood |
|---|---|---|
| exact forward | 6 beds | 0.39 ms |
| exact forward | 8 beds | 2.0 ms |
| exact forward | 10 beds | 13 ms |
| exact forward | 12 beds | 84 ms |
| assumed-density filter | 12 beds | 0.039 ms |
| assumed-density filter | 40 beds × 365 days | 0.33 ms |

A full fit of a 40-bed ward over a year takes 0.4 s, its profile interval 1.0 s
and attribution 7 ms. `--engine auto` (the default) uses the exact engine up to
8 patients at once and the filter above that.

## Run it

```sh
cargo build --release
B=target/release/swabtrail
$B demo --outbreak > ward.csv
$B fit ward.csv                      # --sens 0.8 --rho 0.5 --engine auto|adf|exact --estimate-sens
$B attribute ward.csv --top 20
$B timeline ward.csv --from 2026-07-01
$B scenario ward.csv --policy "adm=1,every=3,iso=1,hh=0.8,name=twice weekly + hygiene"
$B plan ward.csv --cost-acq 12000 --cost-swab 30 --cost-iso 120
$B alarm ward.csv --boot 199
$B report ward.csv --out report.html
$B validate            # or --quick
cargo test --release
cargo clippy --release --all-targets
```

Important settings: `--sens` (swab sensitivity, default 0.8; estimate it with
`--estimate-sens` only if patients are swabbed repeatedly) and `--rho` (how
much contact precautions cut a carrier's spread, default 0.5). Both change the
answers; try a range.

## Security

* **Input is bounded and validated**: regular files only (symlinks, devices
  and directories are refused), at most 8 MiB, 512 bytes per line, 300,000
  records, a span of 3,660 days and 64 patients on the ward at once; patient ids
  are 1–32 characters from `A–Z a–z 0–9 _ - .`; dates must be real calendar
  dates; every swab must fall inside its patient's stay; duplicate stays are
  rejected. Every numeric option is range-checked (NaN and infinity rejected),
  every loop is capped (bootstrap replicates, draws, replications), and the
  exact engine refuses wards it cannot finish.
* **No code execution paths**: no `unsafe` (`#![forbid(unsafe_code)]`), no shell
  calls, no `eval`, no deserialisation framework, and no dependencies at all.
* **Output**: the report is written only to a path ending in `.html` and never
  over a directory or special file. All text in it is HTML-escaped; it carries
  no scripts and a strict CSP (`default-src 'none'`, stylesheet pinned by hash).
* **Privacy**: everything runs locally and nothing is sent anywhere. Use
  pseudonymous patient ids; the tool never needs names or record numbers.
* **Known limits**: no software is completely secure, and a model is not a
  diagnosis. Swabtrail assumes carriage lasts the whole stay, a well-mixed
  ward, perfect swab specificity and known isolation effectiveness; clinical
  cultures taken because a patient is unwell are treated like screening swabs.
  It supports, and does not replace, infection-prevention judgement.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the model, the algorithms and the
references.
