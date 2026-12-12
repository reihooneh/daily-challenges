# Venirescope

**Finds where a court's jury pool stops looking like its community, puts a number with honest error bars on each stage's share of the gap, and plans where to send summonses to close it.**

PHP 8.3, no dependencies. Text tables and charts in the terminal, and a one-page HTML report in a **Victorian court-ledger** style (parchment, ruled double borders, small capitals, an engraved fleuron drawn in SVG).

## The problem

A defendant's right to a jury drawn from a *fair cross-section of the community* (in the US, *Taylor v. Louisiana*, 1975, and the *Duren v. Missouri* test, 1979) is judged with arithmetic that has barely changed in fifty years. A court compares one group's share of the people who turned up with its share of eligible adults, using *absolute disparity*, *comparative disparity* or the *Castaneda* standard-deviation test. In *Berghuis v. Smith* (2010) the US Supreme Court said plainly that no method is settled. Courts in Australia, the UK and Canada face the same question; the Australian Law Reform Commission's *Pathways to Justice* report (2018) found Aboriginal and Torres Strait Islander people under-represented on juries.

What current practice gets wrong:

1. **It sees only the end of the funnel.** People drop out at every step: the source list, undeliverable summonses, people who never reply, disqualification, hardship excusals, no-shows. A single end-of-funnel number can't say *which* step loses a group, and that's what a court administrator needs to fix it and what a lawyer needs to show the exclusion is "systematic" (the third *Duren* prong).
2. **It treats every juror as an independent coin flip.** Real numbers move together from term to term: a bad mail-out or a holiday term hits one group across the whole county at once. In our simulation the standard-deviation test raised a false alarm on **25%** of perfectly fair courts, not the 5% it promises.
3. **It stops at diagnosis.** Nothing tells the court what to do next, or what the gap means for a 12-person jury.

Who it hurts: defendants, the people left off juries, and courts whose verdicts are open to challenge. No open tool I could find models the whole funnel, splits the gap between stages with uncertainty, or plans the fix. There are law-review analyses and court-commissioned reports, not tools.

## What Venirescope does

| Command | Problem it solves |
|---|---|
| `check` | Validates a court's funnel records and warns about thin data |
| `funnel` | Fits every stage as a beta-binomial logistic model (group and area effects), tests for overdispersion, and shows each group's share stage by stage with 90% bands |
| `disparity` | The measures courts use (absolute, comparative, SD test, exact binomial), a quasi-likelihood test that survives term-to-term noise, and the model's representation ratio with a credible interval |
| `decompose` | **Shapley decomposition**: how much of each group's gap each stage causes, adding up exactly to the total, with 90% intervals. `--split` separates each stage's *group* effect from its *geography* effect |
| `panels` | What the gap means on a real venire and jury: the chance a jury of 12 has no member of a group, compared with a fair draw |
| `remedy` | A **summons plan**: how many summonses to send to each area so the jurors who appear match the community. Convex optimisation over posterior draws, whole-number rounding, a floor so no area is dropped, a cap per area |
| `report` | All of the above as one self-contained HTML page |
| `simulate`, `validate`, `bench` | Synthetic courts with a known truth, the calibration study below, and timings |

## Example (a fictional county: synthetic data, not a real court)

```
$ bin/venirescope disparity examples/riverbend.txt
  Representation ratio (share of jurors ÷ share of eligible adults), from the funnel model
  group     ratio   90% interval  P(ratio < 1)  reading
  ───────────────────────────────────────────────────────────────────────
  Black     0.781  0.721 – 0.849          100%  clearly under-represented
  Hispanic  0.795  0.735 – 0.846          100%  clearly under-represented
  Asian     0.991  0.892 – 1.116           56%  no clear gap
  White     1.207  1.162 – 1.243            0%  clearly over-represented
  Other     0.975  0.852 – 1.106           63%  no clear gap

$ bin/venirescope decompose --group Black examples/riverbend.txt
  Black: eligible 15.9% → jurors 12.4% (ratio 0.781, ln -0.247)
    summons              ▆▆▆▆▆▆│                -0.049  ×0.953  [-0.096, +0.006]
    delivered                ▆▆│                -0.016  ×0.984  [-0.035, +0.002]
    responded    ▆▆▆▆▆▆▆▆▆▆▆▆▆▆│                -0.112  ×0.894  [-0.155, -0.066]
    qualified                 ▆│                -0.004  ×0.996  [-0.028, +0.017]
    available              ▆▆▆▆│                -0.034  ×0.967  [-0.070, -0.002]
    appeared               ▆▆▆▆│                -0.033  ×0.968  [-0.061, -0.010]
```

Non-response is the biggest single loss for Black residents of this county, so follow-up of unanswered summonses would do more than fixing the source list. Every true stage share from the simulation that made this file (−0.057, −0.025, −0.086, +0.006, −0.025, −0.016) lies inside its interval.

```
$ bin/venirescope remedy examples/riverbend.txt
  plan          summonses  jurors            Black         Hispanic  …  χ² loss
  eligible                                   15.9%            25.9%
  status quo        2,111     799  12.5% [12%–14%]  20.6% [19%–22%]  …    30.87
  proportional      2,111     800  12.6% [12%–14%]  20.3% [19%–22%]  …    31.54
  optimised         2,111     786  13.4% [12%–15%]  24.4% [23%–26%]  …     9.56
```

With the same 2,111 summonses a term, the plan cuts the distance from a fair panel by about two thirds, while every area keeps at least half of its proportional share of summonses. See [`examples/riverbend-report.html`](examples/riverbend-report.html) for the full report.

## Validation

`bin/venirescope validate --reps 60 --seed 1` runs 60 random synthetic courts (4 groups, 6 areas, 4 stages, 8 terms, random group and area effects, overdispersion and county-wide term shocks) and 60 fair ones:

| Check | Result |
|---|---|
| 90% intervals for the representation ratio holding the truth | **92.5%** of 240 (95% CI 88.5–95.2%) |
| 90% intervals for each stage's Shapley share holding the truth | **91.3%** of 1,200 (89.6–92.8%) |
| False alarms on fair courts: the usual SD test (should be 5%) | **24.6%** |
| False alarms: quasi-likelihood test | **5.4%** |
| False alarms: model 95% interval | **2.5%** |
| χ² distance from a fair panel, judged on the truth (median) | status quo 14.5 · proportional 15.0 · **optimised 2.6** |
| Courts where the optimised plan beat the status quo | **59 of 60** |
| Mean error of the ratio: model vs raw shares | 0.0271 vs 0.0272 |

The model's point estimate is no more accurate than raw shares, and it isn't meant to be. What it adds is **honest uncertainty**, the **stage-by-stage split** and the **plan**. An earlier 20-court run without the cluster-robust step gave only 80% coverage for nominal 90% intervals (and 19% false alarms for the model); that gap is why the step exists.

Exactness tests (`php tests/run.php`, 232 checks): special functions against closed forms (ψ(1) = −γ, ψ₁(1) = π²/6, lnΓ against log-factorials, t and χ² critical values); the binomial CDF by incomplete beta against summed pmfs; the model's gradient and Hessian against finite differences; the Gray-code Shapley values against the average over all 720 orderings (to 1e-10), the efficiency and null-player axioms, and Monte Carlo Shapley within its standard errors; the summons plan against brute force over every whole-number plan and 2,000 random feasible plans.

## Run and test

```
bin/venirescope check examples/riverbend.txt
bin/venirescope funnel examples/riverbend.txt
bin/venirescope disparity examples/riverbend.txt
bin/venirescope decompose --split examples/riverbend.txt
bin/venirescope panels examples/riverbend.txt
bin/venirescope remedy --budget 2500 --floor 0.6 examples/riverbend.txt
bin/venirescope report examples/riverbend.txt --out report.html
bin/venirescope simulate --scenario random --seed 7 > my-test-court.txt
bin/venirescope validate --reps 60

php tests/run.php     # 232 checks
php tests/lint.php    # tokenizer-based static checks
```

### Input format

```
court   Riverbend County Circuit Court (fictional)
groups  Black Hispanic Asian White Other
stages  delivered responded qualified available appeared
venire  40
jury    12
area    Riverside 3175 10225 3271 20457 706        # eligible adults per group
record  2024-T1 Riverside Black 20 18 11 10 8 8    # term area group summoned, then left after each stage
```

## Benchmark

`bin/venirescope bench` (PHP 8.3.6, one core):

| court (groups × areas × terms) | records | parse | fit | 200 draws | split Shapley (12 players) | Shapley × 200 draws | plan |
|---|---|---|---|---|---|---|---|
| 4 × 6 × 8 | 192 | 1 ms | 385 ms | 6 ms | 14 ms | 37 ms | 10 ms |
| 5 × 12 × 12 | 720 | 1 ms | 846 ms | 16 ms | 20 ms | 69 ms | 7 ms |
| 6 × 24 × 16 | 2,304 | 5 ms | 2.1 s | 37 ms | 38 ms | 140 ms | 44 ms |
| 8 × 30 × 20 | 4,800 | 12 ms | 3.3 s | 53 ms | 59 ms | 223 ms | 140 ms |

## Security

What is protected:

- **Input** is a strict line format, parsed by hand: 2 MB, 50,000 lines and 4,096 characters per line at most; whole numbers only (no signs, decimals or exponents), each with a ceiling; names limited to letters, digits, `_` and `-`; at most 8 groups, 8 stages, 60 areas, 200 terms and 6,000 records. NUL bytes, invalid UTF-8 and control characters are refused, and counts that grow along the funnel are rejected. Error messages give the line number and never echo raw bytes. 400 randomly mutated files in the tests all parse or fail cleanly.
- **Files**: input must be a regular file (symbolic links and directories are refused), read with a size cap. The report is written only to a `.html` path in an existing folder, never through a symbolic link, by writing a temporary file and renaming it.
- **Options** are checked against a list for each command and bounded (`--draws` 20–2000, `--reps` 2–500, and so on); unknown options are errors.
- **The HTML report** contains no scripts and loads nothing from elsewhere. Every value is escaped, and a Content-Security-Policy of `default-src 'none'` allows only the page's own stylesheet, pinned by its SHA-256 hash. The tests feed a `<script>` court name through and check it comes out escaped.
- **No `eval`, shell calls, `unserialize` or network access**; `tests/lint.php` checks this with PHP's tokenizer. No secrets, no dependencies.

Known limits: the analysis is only as good as the court's records. In particular it needs each person's group at every stage, which many courts only learn from appearing jurors' questionnaires; imputed groups (for example by surname and address) carry their own error, and that error is not modelled. Shares are compared with eligible adults as counted by the census, which may itself be out of date. Running it on a file of 6,000 records takes a few seconds by design, and CPU time is otherwise unbounded. No software is completely secure, and this tool hasn't had an outside security audit.

**This is statistical evidence, not legal advice.** The plan only targets areas, never individuals by group; courts have struck down plans that removed people from the pool by race (for example *United States v. Ovalle*, 6th Cir. 1998). Check any plan against your jurisdiction's jury law.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the model, the maths and the references.
