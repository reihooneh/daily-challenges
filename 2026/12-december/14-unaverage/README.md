# Unaverage

**Check a welfare overpayment debt against the evidence, not against an average.**

Unaverage takes one person's benefit history and every document about what they earned (the tax office's annual totals, payslips, bank deposits of net pay, their own fortnightly reports). It works out exactly which debts those documents can and cannot support, how likely each one is, and which missing payslip would settle the question. It answers with a verdict: the debt *cannot be right*, *is not established*, or *is proven to at least $X*.

## The problem

Means-tested payments are assessed fortnight by fortnight, but the records that later "find" overpayments are usually yearly: one total per employer from the tax office. Turning a yearly total into fortnightly incomes by spreading it evenly, **income averaging**, quietly assumes that a casual worker earned the same every fortnight. For anyone with lumpy work (a summer job, weeks off, a run of night shifts) that assumption invents income in fortnights when they earned little and were rightly paid, and so invents debts.

This is not hypothetical:

- Australia's **Robodebt** scheme (2016-2019) raised hundreds of thousands of debts this way. The Federal Court approved a A$1.8 billion settlement in 2021, and the 2023 Royal Commission found the scheme unlawful. The government had conceded in *Amato v Commonwealth* (2019) that a debt built on averaging alone had no lawful basis.
- Similar automated overpayment systems have hurt people elsewhere: Michigan's MiDAS unemployment fraud system and the Dutch childcare benefits scandal are two examples.
- Even after Robodebt, people facing an overpayment claim, and the advocates and legal services helping them, have no open tool that asks what the evidence really proves. They get a spreadsheet of averages and a deadline.

**What current practice gets wrong:** it replaces "we don't know when this money was earned" with "it was earned evenly", and then treats the output as a finding. It also throws away evidence the agency already holds, namely the person's own fortnightly declarations.

**What Unaverage does that's new:** it treats the question as one of inference under constraints. The set of income histories consistent with all the documents is a polytope. The debt is a piecewise-linear function on it. Unaverage gives the debt's **exact** minimum and maximum over that set (mixed-integer programming), a **posterior distribution** over it (hit-and-run Monte Carlo with an empirical-Bayes prior and a likelihood for the declarations), and **which documents** the bounds lean on (LP dual values). I could not find an open tool, paper or patent that does this for benefit overpayments.

## Features

| Command | What it solves |
|---|---|
| `rules` | Audits the income test and the withholding schedule: where payment stops, and the effective marginal rate in every income band (benefit taper plus tax). Flags poverty traps (≥ 100 %) and brackets where the marginal rate drops. |
| `average` | Reproduces the income-averaging calculation fortnight by fortnight, so you can see exactly what it assumed. |
| `bounds` | The exact smallest and largest debt over every income history that matches the documents, with a witness history for each, a verdict on the debt raised, the evidence each bound leans on (dual values) and the payslips most worth requesting. |
| `ribbon` | A fortnight-by-fortnight chart of the income range each fortnight could have had, against what was declared and what averaging assumed. |
| `posterior` | How likely each debt is: median, 90 % interval, the chance the debt is at least the amount raised, with R-hat and effective sample size. Choice of `gamma` (default), `flat` or `steady` prior. |
| `whatif` | How much a payslip you could get from an employer would narrow the range. |
| `report` | A self-contained Neo-Brutalist HTML report (no scripts, strict CSP) to hand to an advocate. |
| `validate` | Synthetic claimants with a known truth: is averaging right, are the bounds sound, is the posterior calibrated? |
| `bench` | Timings. |

When documents contradict each other (payslips adding up to more than the annual total, say), it names the smallest set of documents that cannot all be true (Chinneck's deletion filter) instead of computing nonsense.

## Example

`examples/honest-casual.toml` is a synthetic casual worker with two employers who declared every fortnight correctly. Averaging bills them $2,596.12.

```
$ python -m unaverage bounds examples/honest-casual.toml
Smallest debt any history matching the documents gives: -$3,797.80  [optimal, 39 nodes]
Largest debt any history matching the documents gives:  $4,235.52  [optimal, 333 nodes]
Solved in 1.76 s.

The evidence does not establish the $2,596.12 debt.
Income histories that match every document give debts anywhere from -$3,797.80 to $4,235.52; $2,596.12 is one possibility, not a finding.

evidence the largest debt leans on        $ per $
----------------------------------------  -------
ATO annual total, Bayview Hotel            +0.600
payslip Bayview Hotel 2024-01-04           -0.600
...
Payslips most worth asking for (pay that differs most between the extremes):
  Bayview Hotel, pay period starting 2023-11-09: $5,166.00
  Northside Aged Care, pay period starting 2023-11-11: $2,593.00
```

```
$ python -m unaverage posterior examples/honest-casual.toml
Debt: median -$35.04, 90% interval -$251.63 to $172.66
Chance the debt is at least the $2,596.12 raised: 0.0%
```

```
$ python -m unaverage ribbon examples/honest-casual.toml
fortnight      0                                     $11,641.00   allowed range
2023-09-25        ░░░|░x░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░  $1,584.00-$11,641.00
2023-10-09           ░░x░░░░░░░|░░░░░░░░                    $2,402.00-$6,942.80
2023-11-20  ░░░░░░░░░░░|░░░░░░░░░░░░░░░░░░░░░░░░            $0.00-$8,977.00
...
░ allowed by the evidence   | declared   x averaging   o posterior median
```

`examples/overstated.toml` is someone who really did under-report, with a well-documented file. Averaging raises $7,678.16:

```
The $7,678.16 debt cannot be right.
No income history that matches every document gives a debt above $6,705.69. ... The documents do prove a debt of at least $3,982.05.
```

(The true synthetic debt is $5,625.33.) `examples/under-reported.toml` is a third case. Each example has its HTML report next to it.

## Validation

Everything below is on synthetic claimants whose day-by-day earnings, and therefore true debt, are known (`python -m unaverage validate --n 40 --draws 600`). Their work is seasonal and lumpy, generated by a different mechanism from the sampler's prior, and 40 % of them under-report in some fortnights.

| Measure | Result |
|---|---|
| Claimants (honest / under-reported) | 40 (24 / 16) |
| **Income averaging**: honest people billed a debt over $50 | **21 / 24 (88 %)** |
| Income averaging: mean absolute error | $1,286 |
| **Exact bounds**: true debt inside the proven range | **40 / 40 (100 %)** |
| Exact bounds: honest people proven to owe anything | 0 / 24 |
| Exact bounds: real debts (> $50) proven from documents alone | 2 / 16 (12 %) |
| Exact bounds: mean width of the range | $6,047 |
| **Posterior**: mean absolute error of the median | **$134** (vs $1,286 for averaging) |
| Posterior: true debt inside the 90 % interval | 36 / 40 (90 %) |
| Posterior: honest people whose 5 % quantile is above $50 | 0 / 24 |
| Posterior: real debts whose 5 % quantile is above $50 | 16 / 16 (100 %) |
| Posterior: worst split R-hat (600 draws a chain) | 1.41 |

How to read it: averaging bills almost every honest casual worker. The exact bounds never accuse anyone, but on their own they are wide: annual totals and a few payslips rarely prove a particular debt. That is the honest answer, and it is exactly why an averaged figure is not a finding. Adding the person's declarations gives a posterior that is calibrated here (90 % coverage), never flags the honest claimants and finds every real debt, with ten times less error than averaging. The worst R-hat says a few files need more draws than 600. The CLI and report default to 1,500 and print a warning above 1.05.

The posterior relies on its prior and on the declaration model, so its coverage is something to check, not assume. The exact bounds rely on neither: they are sound by construction and in testing.

Correctness checks in the test suite (`pytest`, 87 tests):

- **LP solver** against enumeration of every vertex on 250 random problems; dual values against finite differences; warm-started dual simplex against cold solves.
- **Branch and bound** against exhaustive enumeration of every integer assignment.
- **Debt bounds** against brute force: every combination of payment-curve pieces per fortnight, each solved as an LP. Two different MILP formulations (multiple-choice and incremental) agree.
- **Withholding inversion**: on 900 random pays the true gross is always among the candidates, and every candidate reproduces the deposit.
- **Sampler**: uniform on a simplex gives Beta(2, 6) marginals; the Gamma prior gives the Dirichlet variance; truncated-normal moments match the closed form, including at 12 standard deviations; R-hat and ESS are checked on i.i.d. and AR(1) chains with known autocorrelation time.
- **Hostile input**: 400 fuzzed case files, random garbage, NaN and infinity, oversize files, FIFOs, directories, control characters, script tags in names, symlinked output paths.

## Benchmark

`python -m unaverage bench` (one core of a cloud container; posterior: 2 chains × 300 draws):

| fortnights | pay pieces | ribbon | exact bounds | B&B nodes | exact? | posterior |
|---:|---:|---:|---:|---:|:---:|---:|
| 13 | 32 | 31 ms | 0.09 s | 24 | yes | 1.5 s |
| 26 | 14 | 38 ms | 0.10 s | 36 | yes | 0.5 s |
| 26 | 56 | 40 ms | 2.73 s | 372 | yes | 4.0 s |
| 52 | 36 | 105 ms | 0.53 s | 36 | yes | 1.1 s |
| 52 | 140 | 125 ms | 21.9 s | 374 | no: gap $3,818 | 48.5 s |

A typical year (26 fortnights) solves exactly in a few seconds. Two-year files with three employers can hit the time limit. The report then gives the proven range rather than pretending, and it is better to analyse one financial year at a time, which is how debts are assessed anyway.

## Run and test

Needs Python 3.11+ and NumPy.

```
pip install -e ".[test]"          # or: export PYTHONPATH=src
python -m unaverage rules examples/honest-casual.toml
python -m unaverage bounds examples/honest-casual.toml
python -m unaverage posterior examples/honest-casual.toml
python -m unaverage report examples/honest-casual.toml -o report.html
python -m unaverage whatif examples/honest-casual.toml --payslip "Bayview Hotel|2023-11-09|1500"
python -m pytest                   # 87 tests, about a minute
ruff check src tests && mypy src && bandit -r src
```

A case file is TOML: `[case]` (start date, number of fortnights, attribution `mode` of `earned` or `apportioned`, optional `raised_debt`), `[benefit]` (maximum rate, thresholds, taper rates), optional `[withholding]` coefficients, `[payments]` (`paid` and/or `declared` per fortnight), and one `[[employer]]` per job with pay cycle, employment dates, a daily pay ceiling, the annual total and any `[[employer.payslip]]` and `[[employer.deposit]]`.

**The rule values shipped in the examples are illustrative.** They have the shape of an Australian allowance income test (free area, then 50 % and 60 % tapers) and of an ATO Schedule 1 withholding scale, but they are not current official rates. Put the official figures for the period in the case file. Unaverage is an evidence analysis to take to an advocate, a legal service or a tribunal. It is not legal advice.

## Report style

The HTML report is **Neo-Brutalist**: flat bright blocks (sun yellow, teal, coral, lilac) on cream, thick black borders, hard offset shadows, and Space Grotesk with Space Mono for figures. The fonts are self-hosted, inlined from the files in `src/unaverage/fonts/` under the SIL Open Font Licence. Charts are inline SVG drawn by the program, with no images from anywhere else. It was checked at 375, 768 and 1280 px wide with no page-level horizontal scroll or overlap (wide tables scroll inside their own box).

## Security

- **Input**: case files are parsed by the standard library's `tomllib`, which never executes anything. Only regular files of at most 1 MB are read (no FIFOs, devices or directories). Every field is type- and range-checked (finite numbers, money ≤ $10 M, dates 1990-2100, ≤ 260 fortnights, ≤ 20 employers, ≤ 600 pay periods each, names ≤ 80 characters without control characters), and unknown keys are rejected so a typo can't silently drop evidence.
- **Computation**: LP iteration caps, branch-and-bound node and time limits, sampler draw, chain and time limits. CLI numbers are range-checked.
- **Output**: the HTML report has no JavaScript, and its Content-Security-Policy is `default-src 'none'` plus a SHA-256 hash for its one stylesheet and `data:` fonts. All case text is HTML-escaped. Reports are written with `O_NOFOLLOW`, refusing symlinks and non-regular targets.
- **No** `eval`, `pickle`, shell calls or network access. The only dependency is NumPy. `ruff` (including the bandit `S` rules), `bandit` and `mypy` all pass.
- **Privacy**: everything runs locally. A case file holds sensitive financial data, so keep it and the report somewhere private.
- **Limits**: no software is perfectly secure. A case file crafted to be huge within the limits can still take the full time limit to analyse. The illustrative rules are not official rates. The posterior is only as good as its prior and declaration model, so the bounds are the part to lean on in a dispute.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the mathematics, the design and its references.
