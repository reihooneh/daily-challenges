# How Vergeward works

Vergeward turns a year of road-kill surveys into two answers: how many animals the road really
kills, cell by cell, and where a fixed budget of fencing saves the most of them once you account
for animals walking around the ends of a fence. It is about 2,100 lines of awk and Bash, with no other dependencies.

## Architecture

```mermaid
flowchart LR
    F[study file] --> I[input.awk<br/>parse, bound, link carcasses to surveys]
    I --> P[fits.awk<br/>Weibull persistence MLE<br/>logistic searcher efficiency]
    P --> E[model.awk: exposure<br/>closed form, incomplete gamma]
    E --> L[model.awk: kill rate<br/>Poisson GMRF, Laplace over a tau grid]
    P -. parameter draws .-> L
    L --> D[(posterior draws<br/>kills per cell per year)]
    D --> C[plan.awk<br/>Hels-Buchwald crossings<br/>fence-end values]
    C --> O[plan.awk<br/>exact DP: plan + frontier]
    O --> R[plan.awk<br/>baselines, regret, stability]
    R --> T[main.awk<br/>terminal tables and bars]
    R --> H[report.awk<br/>HTML + inline SVG]
    S[simulate.awk<br/>synthetic roads, truth known] --> I
    S --> V[validation study]
    LA[linalg.awk<br/>arrowhead Cholesky] --- L
    CM[common.awk<br/>special functions, RNG] --- P
```

## File tour

| File | Lines | What it holds |
|---|---|---|
| `bin/vergeward` | ~170 | Bash wrapper: argument parsing, path and size checks, time limit, stylesheet assembly and its CSP hash, atomic report writes |
| `lib/common.awk` | ~170 | Errors, strict number parsing, log-gamma (Stirling), incomplete gamma, Weibull helpers, L'Ecuyer random numbers, normal quantile, heapsort, HTML escaping |
| `lib/input.awk` | ~175 | The study-file reader: sections, ranges, caps, cells, structures, matching every carcass to the survey that found it |
| `lib/linalg.awk` | ~120 | Dense solve, inverse and Cholesky for tiny systems; the arrowhead (tridiagonal + dense border) Cholesky, solves and log-determinant |
| `lib/fits.awk` | ~200 | Interval-censored Weibull regression (Nelder–Mead, numerical Hessian, likelihood-ratio test) and logistic regression (Newton–Raphson) |
| `lib/model.awk` | ~230 | Per-cell survey lists, exposure, the Laplace approximation, the tau grid, importance-corrected posterior draws |
| `lib/plan.awk` | ~240 | Crossing model, fence values, the dynamic programme, brute force, three baselines, plan scoring, regret |
| `lib/simulate.awk` | ~200 | Synthetic roads with known truth, the example generator and the validation study |
| `lib/selftest.awk` | ~185 | 21 checks against closed forms, dense algebra, Monte Carlo and brute force |
| `lib/main.awk`, `lib/report.awk` | ~400 | Command dispatch, terminal output, the HTML report |
| `tests/run.sh` | ~130 | End-to-end tests, hostile inputs, a mutation fuzzer, shellcheck |

## Key concepts, simply

**Found is not killed.** A koala hit at night may be eaten by foxes by morning, thrown into the
verge, or simply missed from a car at 60 km/h. If carcasses last two days on average and you drive
the road weekly, most deaths are never seen. So the count of carcasses is the count of deaths
multiplied by a *detection probability* that depends on how long carcasses last, how often you
look and how good the search is.

**Interval censoring.** In a persistence trial you put a carcass out and check it on days 1, 2, 3,
5, 8... You never see the moment it vanishes, only "still there on day 3, gone by day 5". The
likelihood of that trial is S(3) − S(5), the chance the removal time falls in that window.

**Exposure.** For each 100 m cell, Vergeward computes how many carcasses a search programme is
expected to find per animal killed per day. A carcass that dies between two searches must survive
until the next one and then be spotted; if missed it may still be there next time. Summing these
chances over every search gives the cell's exposure E. Finds are then Poisson with mean
E × (kill rate).

**Borrowing strength along the road.** One cell has few finds, often zero. A random walk prior
says neighbouring cells have similar rates unless the data say otherwise, and habitat and traffic
explain part of the pattern. How smooth the walk is (its precision tau) is itself uncertain and is
integrated out.

**The fence-end effect.** A fence does not make animals disappear. Many walk along it and cross at
its ends, where they are killed instead (Huijser et al. 2016). A short bare-ended fence on a busy
road can therefore save almost nothing. Tying an end into a culvert or underpass sends most of those
animals under the road.

**Language features worth knowing.** awk has no local variables except function parameters, so
every function lists its locals as extra parameters after a gap. Arrays are associative, so a
matrix is `A[i, j]` (the key is `i SUBSEP j`), and they are passed by reference. awk's own `rand()`
is not reproducible under mawk (it may ignore `srand`), so Vergeward carries its own generator. The
Bash wrapper uses `set -euo pipefail`, quotes every expansion, and passes settings to awk through
environment variables (`ENVIRON`) rather than `-v`, which would interpret backslashes.

## The maths

### 1. Carcass persistence (Weibull accelerated failure time)

Removal time T has survival S(t) = exp(−(t/s)^k), scale s = exp(a0 + a1 z), z the standardised log
traffic. A trial seen last on day lo and gone by day hi contributes log(S(lo) − S(hi)), computed as
−A + log(−expm1(−(B − A))) with A = (lo/s)^k and B = (hi/s)^k so that it never cancels to zero. A
trial still present contributes log S(lo). The log-likelihood, plus a weakly informative N(0, 1)
prior on the traffic slope a1, is maximised over (log k, a0, a1) with Nelder–Mead (Nelder and Mead 1965); standard errors come from inverting a central-difference
Hessian. The exponential model (k = 1) is fitted too and compared by a likelihood-ratio test.
References: Huso (2011), *Environmetrics* 22:318; Korner-Nievergelt et al. (2011), *Wildlife
Biology* 17:350; Dalthorp et al. (2018), *GenEst statistical models*, USGS Techniques and Methods
7-A2.

### 2. Searcher efficiency (logistic regression)

logit p = b1 + b2·driving + b3·cover, fitted by Newton–Raphson with step halving and priors
N(0, 10²), N(0, 2.5²) and N(0, 1) (Gelman et al. 2008, *Annals of Applied Statistics* 2:1360), so
perfectly separated trials stay finite and the weakly identified cover slope cannot run wild.

Why the slope priors matter: kills are estimated roughly as finds divided by exposure, and 1/x is
convex, so random errors in a poorly identified slope do not cancel; they inflate kills on the
stretches the slope pushes towards low exposure. The first validation run, without these priors,
showed exactly that: road totals about 30 % too high on average. Driving surveys find far fewer
carcasses than walking ones (Collinson et al. 2014, *Nature Conservation* 7:1; Teixeira et al.
2013, *Biological Conservation* 157:317).

### 3. Exposure in closed form

For a cell searched on days d1 < d2 < ... < dm (the first is a clearance search),

    E = Σ_{s≥2} p_s Σ_{j=2..s} Π_{l=j}^{s−1} (1 − p_l) [G(d_s − d_{j−1}) − G(d_s − d_j)]

where G(x) = ∫₀ˣ S(u) du = s Γ(1 + 1/k) P(1/k, (x/s)^k) and P is the regularised lower incomplete
gamma function (series or continued fraction, Numerical Recipes §6.2). Arrivals are uniform within
each interval (Poisson process), a carcass is found at most once, and Poisson thinning makes the
total found Poisson with mean λE. The inner sum stops once a carcass from further back has less
than a 10⁻⁹ chance of still being there and unfound. Cells with the same traffic, cover and survey
list share one computation. The self-test compares E with a simulation of 400,000 carcasses.

### 4. Kill rate: a latent Gaussian model with a Laplace approximation

    y_c ~ Poisson(E_c exp(η_c)),  η_c = u_c + b1 + b2 habitat_c + b3 z_c + b4 (z_c² − 1)

u is a first-order random walk with precision tau (structure matrix R = path-graph Laplacian), plus
a 10⁻⁴ ridge. For a given tau the posterior of x = (u, b) is replaced by the Gaussian at its mode,
found by Newton's method with line search. The precision Q = tau R + diag(μ) + border terms is
tridiagonal in u with four dense rows and columns for b: an *arrowhead*. Its Cholesky factor has the
same shape, so factorising, solving, sampling (x = mode + L⁻ᵀω) and the log-determinant cost O(n).

The marginal posterior of tau uses the Laplace approximation (Tierney and Kadane 1986; Rue, Martino
and Chopin 2009, *JRSS B* 71:319):

    log p(tau | y) ≈ log p(y | x*) + log p(x* | tau) + log p(tau) + ½ log|Q_prior| − ½ log|Q_post|

with log|Q_prior| exact from the eigenvalues 2 − 2cos(πk/n) of the path Laplacian (checked against
a dense Cholesky). The prior on tau is a penalised-complexity prior, P(sd > 0.5) = 0.01 (Simpson
et al. 2017, *Statistical Science* 32:1). Draws are spread over a grid of 25 log-tau values in
proportion to their weights.

The Gaussian is only an approximation: for cells with no or few finds the true posterior of the log
rate is skewed, and exponentiating a too-heavy right tail inflates kills. So the Gaussian is used as
a *proposal*. For each tau, 4 × as many draws as needed are made, each weighted by
p(y, x | tau) / q(x) (with log q = −ωᵀω/2 + const, since x = mode + L⁻ᵀω), and resampled
systematically. The effective sample size (Kish) is reported; on the example it stays above half
of the proposals, so the correction is cheap and stable. This is importance sampling with a
Laplace proposal (Geweke 1989, *Econometrica* 57:1317).

Uncertainty in the trial models is carried through by drawing their parameters from their
asymptotic normal distributions, recomputing exposure for each draw and scaling each cell's rate by
E(θ̂)/E(θ). This first-order correction is exact for a common scale factor and an approximation
otherwise.

### 5. Crossings and the value of a fence

The chance an animal crossing cell c is hit is q_c = 1 − exp(−N_c a / v) (Hels and Buchwald 2001,
*Biological Conservation* 99:331), with N_c the vehicles per second while animals move, a the kill
width and v the walking speed. Crossings per year are k_c / q_c. A fence over cells a..b with
effectiveness e and end share ρ is worth

    V(a,b) = e K(a,b) − ρ e C(a,b)/2 · [(1 − φ_L) M_L(a) + (1 − φ_R) M_R(b)]

K and C are prefix-sum differences of kills and crossings; M is the kill probability just beyond
each end, weighted by a discrete exponential kernel of reach r; φ is the share a structure at that
end takes safely. Fences are kept at least the kernel's reach apart, so plan values add up.

### 6. The exact optimiser

F[j, B] = the best value using cells 1..j with B budget units:

    F[j, B] = max( F[j−1, B],  max over a, end options: F[a−1−D, B − cost] + V(a, j) )

with D the kernel reach in cells. Each end may be bare, tied to an existing structure (free) or
tied to a new underpass (costed). This is O(n · L · B · 4) for maximum fence length L. One table
gives the optimum at every budget: the cost-benefit frontier. The self-test enumerates every
possible fence set on 40 random roads and finds the same optimum every time.

### 7. Uncertainty about the plan

Each plan (Vergeward's and three baselines) is scored on every posterior draw, which gives a
distribution of animals saved and the probability one plan beats another. The plan is then
re-optimised on 24 draws: the shortfall of the chosen plan against each draw's own optimum is the
*regret*, and how often each cell is fenced in those optima shows which fences are safe bets.

Finally the least certain input, the share of turned-back animals that cross at the ends, is
varied (0, 0.3, 0.6, 0.9): the chosen plan is re-scored and the plan re-optimised for each share,
which shows how much a wrong guess would cost. On the example it costs at most 5 %.

On the example road the median regret is 0.4 % and the 90th percentile 2.7 %: the plan is close to
optimal under almost every plausible truth.

### 8. Validation by simulation

`simulate` builds roads where everything is known: segments, structures, a smooth log rate with
creek-line hotspots, Weibull persistence slowed by low traffic, method- and cover-dependent
detection, a year of weekly driving and monthly walking surveys, and each carcass simulated one by
one. The whole pipeline runs on the result and is compared with the truth.

## Trade-offs

* **awk instead of a statistics library.** Everything (special functions, the sparse Cholesky, the
  optimiser) is written out and tested, so nothing is a black box, but it is slower than compiled
  code: about 5 s for the model on a 20 km road.
* **A grid over tau and importance sampling instead of full MCMC.** The Laplace proposal plus
  importance weights gives exact-posterior draws in seconds with a built-in diagnostic (effective
  sample size). If the weights ever degenerated (very sparse data), MCMC would be the fallback.
* **Spacing rule for fences.** Requiring fences to be one kernel-reach apart makes plan values add
  up and the DP exact. It rules out plans with two fences very close together, which are rarely
  sensible (one longer fence is usually better).
* **Linear plan value.** The value of a plan is linear in the kills, so the plan from the posterior
  mean maximises expected animals saved. A risk-averse planner might prefer a quantile; the regret
  and stability outputs show how much that would matter.
* **Fence-end parameters are inputs.** They should come from local tracking or the literature for
  the species; the defaults are placeholders, and the sensitivity of the plan to them is the first
  thing to check.

## Interview questions

1. **Why not just divide the carcass count by a single detection probability?**
   Because detection differs by cell and by search: busier roads clear carcasses faster, walking
   finds more than driving, and stretches searched more often see more. A single factor would get
   the total roughly right and the map wrong, and the map is what decides where to fence.

2. **What makes the precision matrix cheap to factorise?**
   It is tridiagonal in the 200 random-walk values, plus four dense rows and columns for the
   regression coefficients. A Cholesky factor of that arrowhead has the same sparsity, so every
   operation is linear in the road length rather than cubic.

3. **How do you know the dynamic programme is right?**
   On 40 random small roads it finds exactly the value of an exhaustive search over every set of
   fences and end options; the plan read back from the table is re-scored and matches. The
   spacing rule is what makes the problem decomposable, and both methods use it.

4. **Why does ignoring the fence ends lose so much in the validation?**
   An end-blind optimiser happily builds short fences on busy stretches. Most of the animals they
   turn away cross a few hundred metres further on, on the same busy road, and die there. Vergeward
   either makes fences longer, ends them where traffic is lighter, or ties them to culverts.

5. **What would you change to handle several species?**
   Fit persistence and searcher models by size class, give each species its own kill-rate field
   (possibly sharing the random walk), and plan on a weighted sum of kills with conservation
   weights. The DP is unchanged because plan values stay additive.

## Extension ideas

* **Survey design.** Use the posterior to choose where and how often to search next year so as to
  reduce regret most (expected value of sample information), not just to count more carcasses.
* **Before–after evaluation.** Fit the model to surveys before and after fencing with a
  change-in-rate term, to estimate how well the fences actually work and update e, ρ and φ.
* **Road networks.** Replace the line of cells with a graph and the random walk with an intrinsic
  CAR prior on the network; the Laplace machinery stays the same with a sparse (not arrowhead)
  Cholesky.
