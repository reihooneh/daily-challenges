# Untrample

**Sorts a trampled surface of footprints back into trackways, says how sure it is about every link, and reads each animal's speed with honest error bars.**

A fossil tracksite (or a muddy riverbank, or fresh snow) is a scatter of prints. Before anyone can say "a theropod walked north at 2 m/s", someone has to decide which print follows which, and where two animals crossed. Untrample treats that as a multi-target tracking problem: it scores every way of chaining the prints into trackways, searches that space with Markov chain Monte Carlo, and carries the leftover doubt all the way into the speed estimates.

![Map of a simulated tracksite](examples/sim6-map.png)

*Six simulated walkers, ten stray prints, 4 cm position error and 12 % of prints missing. Thick lines are links the sampler is sure of, thin dashed ones are doubtful, grey dots are prints that belong to no trackway. Speeds and their 90 % intervals are in the legend.*

## Features

| Command | What it solves |
|---|---|
| `link` | Which print follows which: a most-likely set of trackways plus the posterior probability of every link, the doubtful links with their alternatives, and the lone prints |
| `measure` | Trackway measurements for each trackway: foot length, pace, stride, pace angulation, gauge (trackway width), sinuosity, bearing, and missing prints bridged |
| `speed` | Speed by Alexander (1976) and by Ruiz & Torices (2013), relative stride, Froude number and walk / trot / run probabilities, all with 90 % intervals that include the doubt about which prints belong together |
| `simulate` | Writes a synthetic tracksite with known truth (walkers, strays, position error, missing prints) |
| `check` | Scores the linker on simulated sites against the truth: assignment alone vs MCMC vs MCMC with the learned model, plus how often the true speed lands inside the 90 % interval |
| `exact` | Enumerates every possible set of trackways for a small site (up to 9 prints) and compares the exact link probabilities with the sampler's |
| `bench` | Timings on growing simulated sites |
| `groups` | Trackmaker groups and their hip-height / foot-length ratios |

Under the hood:

- **A trackway model** priced as a negative log-likelihood: pace length in foot lengths, matching print sizes, toes pointing along the step, smooth changes in pace and direction, opposite feet alternating, missing prints allowed at a price, and a penalty for jumping over a print that would fit between (the classic way to mistake one foot's strides for a trackway).
- **Hungarian algorithm** for a fast starting answer from the pairwise costs alone.
- **MCMC data association** (Oh, Russell & Sastry 2009) with simulated annealing: tail-swap moves with a Hastings correction and whole-trackway reversal moves, giving both the best answer and the probability of every link.
- **Empirical Bayes**: after a first pass, the pace and turning spreads are re-estimated from the trackways found (shrunk toward the prior) and the search runs again.
- **Monte Carlo speeds** that sample which prints belong together, position error, foot length and the hip-height ratio.
- **A dependency-free PNG writer**: palette raster, a 5×7 bitmap font and a DEFLATE encoder, checked against an independent decoder in the tests.

## Example

```text
$ ./untrample link examples/sim6.csv --group theropod-large --png examples/sim6-map.png
Untrample: 78 prints -> 7 trackways and 9 lone prints
Energy 170.8 (assignment start 170.8), sampler acceptance 1.0%
Model learned from this site: pace 3.9 foot lengths (log spread 0.37), turn spread 17 deg, pace change spread 11%

    prints  gaps  first      last        bearing   weakest link     mean link
A       19     1  T0P0       T4P8          350              81%           99%
B       15     3  T5P0       T5P17         175              89%           97%
C       11     1  T2P0       T2P12         166              92%           99%
D        9     1  T3P0       T3P9          346             100%          100%
E        9     1  T1P0       T1P9          268              96%           99%
F        4     0  C7         T4P2          343              45%           72%
G        2     0  T0P18      T0P19           4              98%           98%

Uncertain links (posterior below 60%):
  C7         -- T4P0        45%  or: T4P1 9%

Lone prints: C1 C8 C3 C2 C0 C6 C4 C9 C5
```

The print names give the simulated truth away (`T4P2` is walker 4's third print, `C7` is a stray). Trackway A shows the hard case honestly: walker 0 and walker 4 pass within a few centimetres and the best answer swaps from one to the other, while trackway F is a short stub whose first link is only 45 % sure.

```text
$ ./untrample speed examples/sim6.csv --group theropod-large
Trackmaker group: theropod-large, hip height = 4.9 x foot length (Thulborn 1990, foot 25 cm and over)

    prints   stride   SL/h    Alexander m/s (90%)     Ruiz-Torices (90%)    walk/trot/run %  Froude
A       19     2.45   1.28     1.63 (1.37- 1.92)     1.47 (1.23- 1.73)    100/  0/  0       0.14
B       15     2.07   2.05     2.62 (2.24- 3.06)     2.37 (2.03- 2.76)     37/ 63/  0       0.69
C       11     2.92   1.43     2.04 (1.75- 2.38)     1.84 (1.58- 2.16)    100/  0/  0       0.21
D        9     1.40   1.14     1.08 (0.93- 1.27)     0.98 (0.84- 1.15)    100/  0/  0       0.10
E        9     3.30   1.47     2.23 (1.91- 2.61)     2.02 (1.72- 2.36)    100/  0/  0       0.23
F        4     3.98   2.01     3.41 (2.69- 7.88)     3.08 (2.43- 7.12)     48/ 43/  9       0.64
G        2   too short for a stride
```

The true speeds were 1.47 (walker 0, trackway A), 2.62 (B), 1.98 (C), 1.09 (D), 2.21 (E) and 3.01 m/s (walker 4, F). Every one sits inside its interval; F's interval is wide because the sampler cannot decide which prints it owns.

```text
$ ./untrample exact examples/crossing.csv
Exact: 394353 path covers in 0.354 s, minimum energy 12.6488
MCMC : best energy 12.6488 in 0.019 s (same optimum)

print      next          exact P     MCMC P
a1         a2              49.5%      50.7%
a1         (ends)          50.1%      49.0%
...
Largest difference in any link probability: 2.3 points
```

With no print headings, nothing says which way either animal walked, so each direction is 50 % likely. The sampler finds that too (this is what the whole-trackway reversal move is for; without it the sampler stuck at 78 / 22).

## Input

A CSV file with a header. Coordinates in metres (x east, y north), one row per print:

```text
id,x,y,length,width,heading,side
a1,0.00,0.00,0.30,0.22,0,L
a2,0.10,1.05,0.31,0.22,2,R
```

`id`, `x`, `y` and `length` (footprint length, m) are required. `width` (m), `heading` (compass bearing the toes point, degrees) and `side` (`L`, `R` or blank) are optional but help: headings fix the direction of travel, sides rule out same-foot links. `#` starts a comment line.

## Run and test

```sh
make                 # builds ./untrample (C11, no dependencies beyond libm)
make test            # unit tests under AddressSanitizer + UBSan, then command-line tests
make lint            # clang-tidy and gcc -fanalyzer
./untrample link examples/sim6.csv --png map.png
./untrample simulate --tracks 5 --clutter 8 --seed 3 > site.csv
./untrample check --sites 30
```

The test suite (22,497 checks) compares the Hungarian solver with brute force over all permutations, the sampler with exact enumeration of every path cover, the trackway measurements with geometry worked by hand, the speed formula with its inverse, and the PNG encoder with an independent DEFLATE decoder written in the test file. It also feeds hostile input: NaN and infinity, hex floats, shell metacharacters in ids, NUL bytes, over-long lines, too many columns and prints, a 2 MB binary file, a FIFO, `/dev/zero`, directories and symlinks.

## Accuracy

`./untrample check --sites 30` (pairwise F1: of every pair of prints, did it put them in the same trackway exactly when the truth does):

| Simulated sites | Assignment only | MCMC | MCMC + learned model | True speed inside 90 % interval |
|---|---|---|---|---|
| 2 cm error, 5 % missing, 4 strays | 98.8 % | 99.4 % | 99.5 % | 120 of 120 |
| 5 cm error, 15 % missing, 15 strays | 95.6 % | 96.8 % | 96.9 % | 117 of 119 |

The intervals cover more than 90 % on simulated sites because they include an 8 % spread on the hip-height ratio, which the simulator (using exactly 4.9) does not have. On real trackways that spread is real.

## Benchmark

`./untrample bench` on one core of an Intel Xeon at 2.1 GHz (one sampler round of 710 sweeps over all prints; `link` runs a second round with the learned model, so it takes about twice as long):

| Walkers | Prints | Candidate graph | Assignment | Sampler | Moves per second |
|---|---|---|---|---|---|
| 3 | 56 | 0.9 ms | 0.1 ms | 20 ms | 2.0 M |
| 8 | 127 | 5.2 ms | 0.6 ms | 66 ms | 1.4 M |
| 16 | 253 | 24 ms | 8.2 ms | 167 ms | 1.1 M |
| 30 | 457 | 68 ms | 47 ms | 340 ms | 1.1 M |

## Security

- **Input files**: opened with `O_NOFOLLOW | O_NONBLOCK`, must be regular files (no symlinks, FIFOs, devices or directories), at most 1 MiB, lines at most 1,024 characters, at most 12 columns and 1,500 prints. NUL bytes are refused.
- **Numbers**: only digits, sign, point and exponent are accepted, must parse completely, must be finite and within physical bounds (coordinates ±10 km, foot 1 cm to 2 m). Ids may hold only letters, digits, `-`, `_` and `.`.
- **Output map**: name must end in `.png`; opened with `O_NOFOLLOW` so a planted symlink cannot redirect the write; must end up a regular file; canvas capped at 4000 × 4000.
- **Work is bounded**: candidate links capped at 24 per print, sampler length capped by `--effort` ≤ 10, exact enumeration refused above 9 prints, every chain walk bounded by the print count.
- **No shell, no `eval`-like behaviour, no network, no secrets.** Built with `-fstack-protector-strong -D_FORTIFY_SOURCE=2 -Wconversion -Werror`; tests run under AddressSanitizer and UBSan, and valgrind reports no leaks.

Known limits: no software is perfectly secure, and this is no exception. A 1,500-print site with `--effort 10` takes several seconds, which is a deliberate cost rather than a hang. The PNG writer trusts the palette it is given (it is internal).

Scientific limits: Alexander's formula was fitted on firm ground and living animals; a 2025 study of birds on soft mud found it does not hold there ([PMC12187409](https://www.ncbi.nlm.nih.gov/pmc/articles/PMC12187409/)). The model is for bipeds or one set of feet (pes only); quadruped hand-and-foot sets need a richer step model. Paces read on mud are ambiguous, and when two similar animals walk side by side in step, no point-based method can be sure: Untrample says so with low link probabilities rather than guessing quietly.
