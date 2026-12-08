# How Flanchain works

Flanchain is a Bash front door over a set of awk libraries. Bash checks the options and the file, then
pipes the record into one awk program built from the shared libraries plus one `cmd_*.awk` file per
command. All the numerical work (eigenvectors, likelihoods, search, simulation) is plain awk.

## Architecture

```mermaid
flowchart LR
    CLI["bin/flanchain<br/>options, file checks,<br/>time limit"] --> P["common.awk<br/>parse + validate record,<br/>portable RNG"]
    P --> E["estimators.awk<br/>Carter, Good-Turing, Chao1,<br/>ACE, occupancy MLE"]
    P --> S["states.awk<br/>flaw-set nesting,<br/>conflicts, precedences"]
    S --> R["seriation.awk<br/>union-find chains,<br/>spectral order, iterated search,<br/>bootstrap"]
    L["linalg.awk<br/>Lanczos, Sturm bisection,<br/>envelope Cholesky, Jacobi"] --> R
    M["mint.awk<br/>synthetic mints<br/>with known truth"] --> C
    E --> C["cmd_*.awk<br/>estimate, seriate, states,<br/>dot, simulate, eigcheck"]
    R --> C
    C --> O["timelines, tables,<br/>histograms, DOT"]
```

## File tour

| File | Role |
|---|---|
| `bin/flanchain` | Command-line parsing, option ranges, regular-file and size checks, the 120 s limit, `bench` |
| `lib/common.awk` | Record parser and validator, the Park–Miller random generator, normal and gamma draws, sorting, percentiles, Kendall's tau |
| `lib/estimators.awk` | The five die-count estimators, their intervals, and coverage extrapolation |
| `lib/states.awk` | Groups each die's coins by flaw set, checks the sets nest, derives "A before B" pairs |
| `lib/linalg.awk` | Sparse Laplacian products, Lanczos with full reorthogonalisation, Sturm bisection and inverse iteration on the tridiagonal, envelope Cholesky inverse iteration, dense Jacobi (reference) |
| `lib/seriation.awk` | Chains by union–find, the cost function, spectral order, local and iterated search, exhaustive search, orientation, bootstrap |
| `lib/mint.awk` | Synthetic mints: gamma-distributed die output; obverse dies in sequence with exponential reverse-die lives, stray pairings and growing flaws |
| `lib/cmd_*.awk` | One small program per command: drawing the timeline, tables, histograms, DOT, calibration tables |
| `tests/run.sh`, `tests/random_record.awk` | The test suite and a generator of messy small records |

## Key concepts, simply

* **Die link.** Two coins struck with the same die are "die-linked". An obverse die and a reverse die
  seen together on a coin were in use at the same time, so a run of shared dies is a chain through time.
* **Consecutive ones.** Write a table with obverse dies as rows and reverse dies as columns, marking
  which pairs occur. If the mint replaced worn reverse dies one after another, there is a row order in
  which every column's marks sit together with no gaps. Finding that order is the *consecutive-ones*
  problem; a gap is a **hole**.
* **Spectral ordering.** Build a graph whose nodes are obverse dies, joined when they share reverse dies.
  The graph's Laplacian has an eigenvector (the Fiedler vector) that changes slowly along the graph's
  long direction. Sorting the dies by it lays the chain out end to end, like stretching a tangled
  string.
* **Die states.** Dies crack and chip with use and never heal. If a reverse die shows a crack on coins
  struck with obverse B but not with obverse A, A came first. These facts point the chain in time.
* **Estimating the unseen.** Dies seen on one coin only (singletons) say how much is still missing: many
  singletons mean many dies never found. Good–Turing coverage, Chao1 and ACE turn that into a number.

### awk and Bash features used

* **awk functions with local variables**: awk has no `local`, so extra parameters after a gap
  (`function f(a, b,    tmp, i)`) act as locals. Arrays are passed by reference, which is how results
  come back.
* **Associative arrays as matrices**: `A[i, j]` is a string key and slow, so hot matrices are flat,
  `A[(i - 1) * n + j]`, and the graph is stored in compressed rows (`G_OFF`, `G_ADJ`, `G_WT`).
* **A portable random generator**: awk's `rand()` differs between awks, so Flanchain uses Park and
  Miller's `x = 16807 x mod (2^31 - 1)`, whose products stay below 2^53 and are exact in any awk's
  doubles. Every result is reproducible from `--seed`.
* **Octal escapes for Unicode** (`"\342\226\240"` is ■), so the awk source stays ASCII.
* **Bash**: `set -euo pipefail`, `[[ =~ ]]` for option checks, `timeout` around every awk run, and
  `head -c` to cap reading before anything is parsed.

## The maths

### 1. Die-count estimators

With `n` coins, `d` distinct dies, `f_k` dies seen on exactly `k` coins:

* **Good–Turing coverage** (Good 1953): the share of the mint's output belonging to dies already seen is
  `C = 1 - f1/n`; the coverage estimate is `d / C` (as used for dies by Esty 2006).
* **Carter** (1983), coefficients as restated by Esty (2011):
  `D = nd / (1.214n - 1.197d)` for `n/d < 2`, `nd / (1.124n - 1.016d)` for `2 <= n/d < 3`,
  `nd / (1.069n - 0.843d)` otherwise. Calibrated on unequal output; the simulations show it overshoots
  by about 30% when every die struck alike.
* **Chao1, bias-corrected** (Chao 1984, 1987): `D = d + (n-1)/n · f1(f1-1) / (2(f2+1))`, with Chao's
  variance and the log-normal interval `[d + f0/K, d + f0·K]`, `K = exp(1.96 sqrt(log(1 + var/f0²)))`,
  which never falls below `d`.
* **ACE** (Chao and Lee 1992): splits dies into rare (seen ≤ 10 times) and abundant, estimates coverage of
  the rare part and a squared coefficient of variation `γ²` of die output, and corrects for it:
  `D = S_abund + S_rare/C_ace + f1/C_ace · γ²`.
* **Occupancy MLE**: if each of `D` dies struck equally, `P(d | D, n) = D!/(D-d)! · S(n, d) / D^n`
  (`S` is a Stirling number of the second kind, constant in `D`). The log-likelihood
  `l(D) = Σ_{i<d} log(D - i) - n log D` is unimodal, and `l(D+1) - l(D) = log(D+1) - log(D+1-d) - n log((D+1)/D)`,
  so the whole profile is walked in O(1) per step. The 95% interval is `{D : 2(l_max - l(D)) ≤ 3.84}`.
* **Coins still needed** (Chao and Jost 2012): coverage after `m` more coins is
  `1 - (f1/n) A^(m+1)` with `A = (n-1)f1 / ((n-1)f1 + 2f2)`; solved for `m`.

### 2. Spectral seriation (Atkins, Boman and Hendrickson 1998)

Similarity `w_ij` = number of reverse dies obverses `i` and `j` share; Laplacian `L = D - W`.
Minimising the 2-SUM energy `Σ w_ij (π_i - π_j)²` over orderings `π` is NP-hard; relaxing `π` to a real
unit vector orthogonal to the ones vector gives the eigenproblem `L x = λ x`, solved by the second
eigenvector. Atkins et al. prove that if the data have a consecutive-ones order (and the similarity is a
Robinson matrix), sorting by the Fiedler vector finds it.

**Computing it.** Lanczos (Lanczos 1950) on `L`, with every new vector projected off the ones vector and
reorthogonalised twice against all earlier ones ("twice is enough", Parlett 1980). The small
tridiagonal matrix's lowest eigenvalue is found by Sturm-sequence bisection and its vector by inverse
iteration. When the Krylov space reaches dimension `n - 1` (chains up to 161 dies) the result is exact.
Longer chains are finished by inverse iteration with `(L + δI)⁻¹`, factorised by envelope Cholesky
(George and Liu 1981) after renumbering the dies in the order of the Lanczos estimate, which makes a
chain almost banded, so the factor stays tiny. Each step shrinks the error by about `λ2/λ3`.

**Reference.** Cyclic Jacobi rotations (Jacobi 1846; Golub and Van Loan §8.5) on the dense Laplacian,
and the exact path graph, `λ2 = 2 - 2cos(π/n)`, `v_i ∝ cos(π(i - ½)/n)`.

### 3. Search

Cost of an order: `(holes + weight of broken precedences) × 10¹² + 2-SUM`, so the search first fixes the
consecutive-ones and die-state evidence, then prefers compact orders. Moves: insert one die elsewhere,
or reverse a block (2-opt), best improvement per pass, within a window of 12 places on long chains.
Iterated local search (Lourenço, Martin and Stützle 2003) then kicks the best order (a random block
reversal plus a random move) and searches again, keeping improvements, under an evaluation budget.
Chains of up to 7 dies are solved exhaustively by Heap's algorithm (Heap 1963); the tests compare the
search with exhaustive search on 8-die chains.

### 4. Uncertainty

* **Bootstrap** (Efron 1979): resample coins with replacement, re-seriate with a light search, align each
  resample's chains to the reference orientation, and record each die's rescaled rank: 5th and 95th
  percentiles, plus how often each neighbouring pair stays adjacent.
* **Calibration**: `simulate` draws mints whose truth is known and reports bias, RMSE, interval coverage
  and Kendall's tau (Kendall 1938). The gamma draws use Marsaglia and Tsang (2000).
* **Weight trend**: ordinary least squares of weight on chain position, with a 95% interval on the slope.

## Trade-offs

* **awk for numerics.** No libraries, so every algorithm is written out and testable, and the tool runs
  anywhere a shell does. The price is speed: awk is roughly 50–100× slower than C, so matrices are
  flattened and the search has a budget.
* **Spectral start + local search** instead of an exact consecutive-ones algorithm (PQ-trees, Booth and
  Lueker 1976). PQ-trees answer "is there a perfect order?" in linear time but give nothing useful when
  the data are noisy, which real die studies always are. The spectral order degrades gracefully.
* **Lexicographic cost.** Holes and broken precedences are counted on the same scale, so the search may
  accept one hole to honour two die-state facts. That matches how numismatists weigh evidence, but it is
  a choice, and the output reports both counts.
* **Several estimators, no single answer.** Each assumes something different about die output; the
  calibration command lets the user see which assumption matters for their numbers.

## Interview questions

1. **Why does the Fiedler vector order a chain?** It minimises `Σ w_ij (x_i - x_j)²` over unit vectors
   orthogonal to the constant vector, so strongly linked dies get close values. On a path-like graph the
   minimiser varies monotonically along the path (on a pure path it is a half cosine wave).
2. **Why reorthogonalise in Lanczos?** In floating point the Lanczos vectors lose orthogonality as Ritz
   values converge, producing ghost copies of eigenvalues. Full reorthogonalisation costs O(m²n) but
   keeps the basis clean; for chains of a few hundred dies that is affordable.
3. **Why is the occupancy interval badly calibrated on real-looking mints?** It assumes equal output. With
   unequal output, the busy dies are seen repeatedly and the quiet ones not at all, so the sample looks
   more complete than it is; the likelihood becomes confidently wrong. ACE and Chao1 use the singleton
   and doubleton counts to detect this.
4. **How do you know the local search is good enough?** For chains of up to 8 dies, exhaustive search over
   all 40,320 orders gives the true optimum; the tests check the search matches it on random noisy
   records. For longer chains, synthetic mints give Kendall's tau against the true order.
5. **How is the work bounded against hostile input?** Size caps before parsing, strict field patterns,
   fixed option ranges, a search budget and a wall-clock `timeout`. Input is never interpreted as code.

## Extension ideas

1. **Workshop separation**: model two or more parallel obverse sequences (a mixture of consecutive-ones
   orders) and let the search assign dies to workshops, which would explain the holes stray pairings leave.
2. **Image-assisted die matching**: take similarity scores from photographs (keypoint matching) as soft
   evidence for die identity, and propagate uncertainty in the identifications into the estimates.
3. **Bayesian die counts**: a hierarchical model of die output (a gamma or Pitman–Yor prior) sampled by
   MCMC, giving a full posterior for the number of dies and the volume of silver struck.
