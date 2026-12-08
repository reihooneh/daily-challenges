# Flanchain

**A die-study lab for ancient coins.** Tell it which obverse and reverse die struck each coin you have
recorded, and it works out how many dies the whole issue used, puts the die-linked dies back in the
order they were struck, reads the cracks on each die as a clock, and checks every one of those answers
against synthetic mints where the truth is known.

Every ancient coin was hammered between two hand-cut dies: the obverse (anvil) die and the reverse
(punch) die. Numismatists match coins to dies by eye, then ask two questions of the record: *how big was
this issue?* (how many dies, and so roughly how much silver) and *in what order were the dies used?*
(the mint's working sequence, which dates coins against each other). Flanchain answers both from the
record alone, in Bash and awk, with no other dependencies.

## Features

| Command | What it solves | How |
|---|---|---|
| `estimate` | How many obverse and reverse dies the issue used, with 95% intervals, and how many more coins a study would need | Five estimators side by side: Carter's formula, Good–Turing coverage (Esty), bias-corrected Chao1 with its log-normal interval, ACE for unequal die output, and an exact occupancy likelihood with a profile-likelihood interval. Coverage extrapolation (Chao and Jost) for "coins still to find" |
| `seriate` | The striking order of each die-linked chain, drawn as a die-use timeline | Union–find chains; spectral seriation (Fiedler vector by Lanczos, finished by envelope-Cholesky inverse iteration); iterated local search over holes in reverse-die runs, broken die-state precedences and the 2-SUM energy; exhaustive search for chains of up to 7 dies |
| `seriate --boot N` | How sure each die's place is | Bootstrap over coins: a 5–95% range for every die's position and how often each neighbour pair survives |
| `states` | What each die's cracks say | Flaw sets must nest as a die wears; conflicts are flagged, and the nesting gives "A was used before B" facts that orient the chain |
| `seriate` (weights) | How separate chains follow each other | Mean weight per chain and a least-squares weight trend along each chain, since a slipping weight standard hints at the order |
| `simulate estimate` | Which estimator to trust for an issue like yours | Synthetic mints with gamma-distributed die output: bias, RMSE and how often each interval covers the truth |
| `simulate seriate` | How well the order is recovered | Synthetic mints with die lives, stray pairings and growing flaws: Kendall's tau against the true order, spectral alone versus spectral plus search |
| `dot` | A die-link diagram for publication | Graphviz DOT, obverse dies laid out in seriated order |
| `eigcheck`, `bench` | Trust in the numerics | Lanczos against dense Jacobi and against the exact path-graph eigenpair; timings |

## Example

`examples/hoard-of-veltis.txt` is an invented hoard of 120 tetradrachms (made up for this project, not
real coins), generated from a known striking order with the dies given scrambled names.

```
$ bin/flanchain seriate --boot 200 examples/hoard-of-veltis.txt
Die-link chains: 4 (1 of them a single obverse die)   coins 120   obverse dies 16   reverse dies 25
Die-state precedences: 14 obverse pairs from reverse-die flaws (0 pairs point both ways)

Chain 1: 7 obverse dies, 9 reverse dies, 53 coins
  holes 0 (consecutive ones: every reverse die used in one unbroken run)   broken precedences 0 of 7   2-SUM 11   Fiedler value 0.2764
  direction: earliest at the top, set by die states
           P P P P P P P P P
           1 1 1 1 2 0 2 2 1
           9 2 8 0 9 5 5 3 3
  A06      2 9 · · · · · · ·   11 coins  pos  1 [ 1.0- 2.0]  next  96%
  A16      · ■ 2 4 · · · · ·    7 coins  pos  2 [ 1.0- 2.0]  next  90%
  A09      · · · 5 2 · · · ·    7 coins  pos  3 [ 3.0- 3.0]  next  96%
  A13      · · · ■ ■ 5 · · ·    7 coins  pos  4 [ 4.0- 4.0]  next  84%
  A08      · · · · · 3 ■ 4 ·    8 coins  pos  5 [ 5.0- 7.0]  next  99%
  A12      · · · · · · · 3 ■    4 coins  pos  6 [ 5.0- 6.0]  next  93%
  A02      · · · · · · · · 9    9 coins  pos  7 [ 5.0- 7.0]
  key: ■ one coin, 2-9 coins, + ten or more, ✗ a hole (reverse die idle inside its run), · not used
  bootstrap: 200 resamples of the coins; pos = 5-95% range of each die's place, next = how often
  nothing came between a die and the one below it
  links: A06 =P12= A16 =P10= A09 =P10,P29= A13 =P05= A08 =P23= A12 =P13= A02
...
Weight by chain (a slipping weight standard hints at how chains follow one another):
  chain   coins    mean weight (g)   trend down the chain (g per die)
  1          53     16.822 +- 0.033   -0.0050 +- 0.0158
  2          31     16.782 +- 0.037   +0.0022 +- 0.0348
  3          27     16.826 +- 0.052   +0.0129 +- 0.0480
  heaviest first: 3 1 2   (a hint, not proof: weights also vary from coin to coin and with wear)
```

All three chains come back in their true order and the right way round, and the weights put the
chains themselves in their true order (3, then 1, then 2). Time runs down the page; each column is a
reverse die, and each reverse die is used in one unbroken run of obverse dies, which is what a mint
that replaces worn punches looks like.

The die states that set the direction:

```
$ bin/flanchain states examples/hoard-of-veltis.txt
Reverse dies with flaws:
  P28      (clean) → die-break → die-break+rim-crack → cud+die-break+rim-crack
             with: A10 | A15 A10 | A15 | A15 A07
...
Obverse order implied by reverse-die states (14 pairs):
  A01      before A04      (evidence 2)
  A13      before A08      (evidence 2)
...
```

How big was the issue? `examples/dated-drachms.txt` is a sparse invented study (75 coins, most dies seen
once or twice) from a mint that really used **40** obverse dies:

```
$ bin/flanchain estimate examples/dated-drachms.txt
Obverse dies: 30 seen on 75 coins (13 seen once, 4 twice); sample coverage 83%
  estimator       dies   95% interval          assumes
  carter          41.8                         unequal output, fixed spread (Carter 1983)
  coverage        36.3                         equal output (Good-Turing, Esty 2006)
  chao1           45.4   [34.1, 87.6]          any output; lower bound (Chao 1987)
  ace             40.3                         unequal output (Chao and Lee 1992)
  occupancy       33.0   [30.0, 38.0]          equal output, exact likelihood
  More coins to reach 90% coverage: +66   95%: +150
  Coins per die
     1 █████████████ 13
     2 ████ 4
     3 ████ 4
...
```

The die output in that mint was uneven, so the estimators that assume equal output fall short and the
exact occupancy interval misses the truth, while ACE, Carter and Chao1's interval hold it. That is
exactly what the calibration predicts:

```
$ bin/flanchain simulate estimate --dies 120 --coins 150 --shape 2 --reps 400
Estimator calibration: 120 dies, 150 coins per sample, die output Gamma(shape 2), 400 samples (seed 7)
  dies seen per sample: 74.8 on average
  estimator        mean       bias       RMSE   95% covers    inf
  carter          122.0      +1.7%       11.9            -      0
  coverage         97.8     -18.5%       23.8            -      0
  chao1           104.2     -13.1%       20.8          82%      0
  ace             107.6     -10.3%       17.9            -      0
  occupancy        93.1     -22.4%       28.1          10%      0
```

With equal die output (`--shape 0`) the occupancy estimate is unbiased and its interval covers 97% of
the time, Chao1's 93–96%, and Carter's formula overshoots by about 30%: the right estimator depends on
the mint, which is why Flanchain shows them all and lets you test them.

Order recovery on 20 synthetic mints with 2% stray pairings (a second workshop, a die brought back):

```
$ bin/flanchain simulate seriate --obverse 30 --coins 450 --life 1.0 --stray 0.02 --reps 20
  method                        chain     |tau|       tau    holes=0      holes  direction
  spectral order only            18.8     0.917    +0.917        40%       3.40       100%
  spectral + iterated search     18.8     0.989    +0.989        35%       2.70       100%
```

## Benchmark

`bin/flanchain bench` on the build machine (mawk 1.3.4, one core):

| Task | Time |
|---|---|
| Fiedler pair by Lanczos, path graph of 50 dies | 26 ms |
| Fiedler pair by Lanczos, path graph of 150 dies | 546 ms |
| Fiedler pair by Lanczos + envelope inverse iteration, 400 dies | 1.3 s |
| Fiedler pair by Lanczos + envelope inverse iteration, 1000 dies | 3.5 s |
| Dense Jacobi reference check, 60 dies | 518 ms |
| Simulate and seriate an 80-obverse mint (1,200 coins), both methods | 1.9 s |
| Five estimators on 100 samples (200 dies, 300 coins) | 46 ms |
| Example hoard, seriation with 100 bootstrap resamples | 205 ms |

A path graph is the hardest case for the eigen solver (its smallest eigenvalues crowd together), and a
die-link chain is nearly a path.

## Run it

Needs Bash 4+, a POSIX awk (tested with mawk; gawk works too), and coreutils `timeout` and `head`.

```
bin/flanchain check examples/hoard-of-veltis.txt
bin/flanchain estimate examples/dated-drachms.txt
bin/flanchain seriate --boot 200 examples/hoard-of-veltis.txt
bin/flanchain states examples/hoard-of-veltis.txt
bin/flanchain dot examples/hoard-of-veltis.txt > chains.dot     # then: dot -Tsvg chains.dot
bin/flanchain simulate estimate --dies 80 --coins 100 --shape 1.5
bin/flanchain simulate seriate --obverse 40 --coins 600 --stray 0.03
bin/flanchain eigcheck --n 60
```

`--ascii` replaces the Unicode marks with plain characters; `--seed` makes every random part
reproducible.

### Record format

One coin per line; `#` starts a comment.

```
# coin   obverse  reverse  [optional extras]
V001     A01      P30      rflaws=crack-N,cud weight=16.64
V002     A13      P05      oflaws=blob-eye date=-150
```

* `oflaws=` / `rflaws=`: flaws seen on the obverse / reverse die of this coin (comma-separated names)
* `weight=`: grams, used for the weight trend
* `date=`: a year (negative for BCE), used to orient chains that have no die states

## Test

```
tests/run.sh
```

66 checks, including:

* Lanczos against dense Jacobi on random graphs, and against the exact path-graph eigenpair up to 600 dies
* every estimator against hand-worked values, the occupancy MLE against a brute-force likelihood scan
* interval coverage on synthetic mints (Chao1 and occupancy near 95% when their assumptions hold, and
  the occupancy interval failing, as it should, when die output is unequal)
* the iterated local search against exhaustive search over all 8! orders on random messy records
* the example hoard's true order recovered, independent of line order, and a scrambled staircase restored
* bootstrap reproducibility, die-state conflicts and precedences, DOT validity
* hostile input: links, folders, oversized files, shell syntax in names, control characters, bad
  numbers, duplicate coins and keys, too many fields, flaws or dies, bad options

`shellcheck` passes on both scripts.

## Security

What is protected:

* **The record is only ever data.** awk splits each line into fields and checks every field against a
  strict pattern (names are 1–32 characters of letters, digits, `_ . -`; weights and dates are bounded
  plain numbers; keys come from a fixed list). Nothing from the record is passed to a shell, `eval`,
  `system()` or a command line, and output file names are never taken from it.
* **Bounded work.** Records are capped at 1 MB, 20,000 lines, 5,000 coins, 1,500 dies per side and 24
  flaws per die; every option has a range; simulations are capped by reps × coins; the search has an
  evaluation budget; every awk run is killed after 120 seconds.
* **Safe file handling.** Only regular files are read (no symbolic links, folders, pipes or devices),
  and the path is never echoed back. `-` reads standard input with the same size cap.
* **No dependencies to trust** beyond Bash, awk and coreutils, and no network access.
* Control characters and non-ASCII bytes in a record are refused, so output cannot be used to inject
  terminal escape sequences.

Known limits: a 120-second limit stops runaway jobs but a very large record can still use a core for
that long; awk's memory use is not capped separately; the tool trusts the die identifications you give
it (it flags inconsistent flaw states but cannot see the coins). No software is perfectly secure; this
is defence in depth, not a guarantee.

## Honest limits of the model

* The seriation assumes one obverse die in use at a time per chain and reverse dies replaced as they
  wore out. Mints with several workshops sharing dies break that pattern; Flanchain reports the holes
  this leaves rather than hiding them, but it cannot separate workshops on its own.
* Chains with no shared dies cannot be ordered against each other from die links. The weight trend is
  offered as a hint only.
* Die-count estimators extrapolate from the dies you have seen. With mostly singletons every estimate is
  shaky (Flanchain says `inf` when the data cannot bound it), and which one to believe depends on how
  uneven die output was: use `simulate estimate` with a mint like yours.
* Carter's coefficients are those restated by Esty (2011); they reproduce Carter's calibration on
  unequal output and overshoot when every die struck alike, as the calibration shows.
