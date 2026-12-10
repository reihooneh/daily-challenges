# How Redspout works

Redspout turns a village's patchy arsenic records into decisions. It works
through five questions:

1. **What is in each well?** It builds a probabilistic map of arsenic in 3D
   (across the land and down through the aquifer).
2. **Which wells should be tested next?** It ranks them by the value of the
   information a test would bring.
3. **Who should fetch water from which well?** It solves a minimum-cost flow.
4. **Where, and how deep, should a new well go?** It reads a depth profile and
   searches over possible sites.
5. **What does it all mean for health?** It draws joint posterior samples and
   reports every number with an interval.

This page explains each part in plain words first, then gives the maths and
where it comes from.

## Architecture

```mermaid
flowchart LR
  CSV[survey CSV] --> IN[Input.pm<br/>validate, bound, project]
  IN --> FIT[Fit.pm<br/>variogram start, MAP by Nelder-Mead,<br/>Laplace errors]
  FIT --> MOD[Model.pm + EP.pm<br/>GP prior, censored likelihoods,<br/>expectation propagation]
  MOD --> POST[Posterior.pm<br/>predict, joint covariance]
  POST --> PLAN[Plan.pm<br/>value of information]
  POST --> SW[Switch.pm<br/>min-cost flow]
  POST --> DR[Drill.pm<br/>depth profile, site search]
  POST --> RISK[Risk.pm<br/>joint draws, health burden]
  PLAN & SW & DR & RISK --> REP[Report.pm<br/>tables, text map, HTML]
  SYN[Synth.pm<br/>villages with known truth] --> VAL[Validate.pm<br/>calibration, planning, switching]
  VAL --> MOD
```

## File tour

| File | What it does |
|---|---|
| `bin/redspout` | Command line: parses options, bounds every number, sets a time limit, runs a command and turns errors into one clean line |
| `lib/Redspout/Input.pm` | Reads the survey (regular files only, 1 MB cap, 600 wells) and the kit's colour-chart levels; projects lat/lon to metres |
| `lib/Redspout/Normal.pm` | Normal CDF and log CDF accurate far into the tails, censored-observation moments, inverse CDF, Gauss–Hermite nodes |
| `lib/Redspout/Linalg.pm` | Cholesky with adaptive jitter and triangular solves, in pure Perl |
| `lib/Redspout/Model.pm` | The field model: kernel, depth trend, turning each record into a likelihood "site" |
| `lib/Redspout/EP.pm` | Expectation propagation and its evidence |
| `lib/Redspout/Posterior.pm` | Predictions and joint covariances from a fitted field |
| `lib/Redspout/Fit.pm` | Robust variogram, Nelder–Mead, MAP hyperparameters, Laplace standard errors |
| `lib/Redspout/Plan.pm` | Bayes loss, exact and approximate value of information, greedy batch |
| `lib/Redspout/Switch.pm` | Successive-shortest-path minimum-cost flow and the switching plan |
| `lib/Redspout/Drill.pm` | Depth profiles, shallowest safe depth, branch-and-bound site search |
| `lib/Redspout/Risk.pm` | Joint posterior draws, people exposed, cancer burden |
| `lib/Redspout/Synth.pm`, `Rng.pm` | Synthetic villages with a known truth and a portable random number generator |
| `lib/Redspout/Validate.pm` | The simulation study |
| `lib/Redspout/Report.pm` | Terminal tables, the text map and the Wabi-Sabi HTML page |

## Key ideas, simply

**Arsenic is smooth sideways but changes quickly with depth.** Wells
a hundred metres apart usually have similar water, but two wells 30 m apart
in depth can tap different layers of sediment. The model gives distance across
the land and distance in depth their own length scales (`lh` and `lz`).

**A kit reading is a range, not a number.** If the colour chart shows "50",
the true value could be anywhere from about 35 to 70 µg/L, and the kit itself
can be off by a shade. Writing down "50" and treating it as exact is the
shortcut Redspout avoids. Each reading is a *likelihood*: the chance of seeing
that colour for each possible true value. A red or green painted spout from
an old campaign is the same idea with only two ranges.

**Expectation propagation (EP) makes those ranges computable.** A Gaussian
process needs Gaussian observations to give exact answers. EP replaces each
range-shaped likelihood with the Gaussian that best matches it *in context*,
meaning given what every other well already says. It repeats until nothing
changes. With a single observation the result is exact. With two or three it
matches brute-force integration to within 0.001 (see `t/03-ep.t`).

**A test is worth what it changes.** Testing a well moves your beliefs about
that well and about its neighbours. A test is valuable only if it could change
a decision: a household told "safe" that isn't, or one sent walking for
nothing. Redspout adds up that expected change over every colour the kit could
show.

**Switching is a transport problem.** Households are supply, safer wells are
demand with limited capacity, and walking costs something. Minimum-cost flow
solves this exactly, and in whole households.

## The maths

### Field model

Let `f(s) = ln As` at location `s = (x, y, depth)`:

```
f(s) = h(depth)ᵀβ + g(s) + e_well
g ~ GP(0, σ² exp(−r)),   r = √(Δh²/Lh² + Δz²/Lz²)
e_well ~ N(0, τ²),   β ~ N(0, 9 I)
h(depth) = [1, min(depth, 40)/100, max(depth − 40, 0)/100]
```

The exponential kernel with geometric anisotropy is standard geostatistics
(Cressie 1993, ch. 2). Integrating β out exactly adds `h(s)ᵀ B h(s')` to the
kernel (Rasmussen & Williams 2006, §2.7). The depth trend is a linear spline,
not a quadratic, because a quadratic invents a hump in the 60–150 m gap that
most surveys have.

### Likelihoods

A kit level `j` stands for the interval `(a_j, b_j]` of the kit's own
log reading. Boundaries are at geometric means of neighbouring chart levels,
and a zero level ends at half the next level. With kit error `ε ~ N(0, sk²)`:

```
p(level j | f) = Φ((b_j − f)/sk) − Φ((a_j − f)/sk)
```

This is the ordinal probit likelihood of Chu & Ghahramani (2005). A spout is
the same with one cut at 50 µg/L. A lab value is `N(ln y; f, 0.1²)`, and a lab
"<DL" is an interval open at the bottom.

### Expectation propagation

Each site `i` is approximated by an unnormalised Gaussian `t̃_i(f_i)` with
natural parameters `(τ̃_i, ν̃_i)`. Each sweep does the following for every site:

1. Form the cavity: `τ₋ = 1/Σ_ii − τ̃_i`, `ν₋ = μ_i/Σ_ii − ν̃_i`.
2. Compute `log Z`, `α = ∂ log Z/∂μ` and `β = ∂² log Z/∂μ²` of the true site
   under the cavity. For an interval with `S = √(v₋ + sk²)`, `z_a = (a − μ₋)/S`
   and `z_b = (b − μ₋)/S`:
   `Z = Φ(z_b) − Φ(z_a)`, `α = (φ(z_a) − φ(z_b))/(S Z)`,
   `β = (z_a φ(z_a) − z_b φ(z_b))/(S² Z) − α²`.
3. Update the site: `τ̃ = −β/(1 + β v₋)`, `ν̃ = (α − μ₋ β)/(1 + β v₋)`.
4. Rank-one update `Σ` and `μ`.

The posterior is recomputed from scratch with a Cholesky factorisation every
few sweeps to wash out round-off (Rasmussen & Williams 2006, Algorithm 3.5;
Minka 2001). The evidence `log Z_EP` uses the stable form from the GPML
toolbox. In the far tails both `φ` and `Z` underflow, so everything runs in
log space. The interval is also reflected so that the larger tail is the one
computed directly, and `log Φ(z)` for `z < −30` uses the Mills-ratio series
(Abramowitz & Stegun 26.2.12).

### Fitting

1. The starting point comes from rough log values (midpoints of kit intervals)
   with the depth trend removed by least squares. From these, the
   Cressie–Hawkins (1980) robust semivariogram is computed:
   `γ̂(h) = ½ (mean |Δ|^½)⁴ / (0.457 + 0.494/N)`. An exponential variogram is
   then fitted by weighted least squares with Cressie's (1985) weights
   `N/γ(h)²`.
2. MAP: the objective is `log Z_EP(θ) + log p(θ)` with log-normal priors,
   maximised over `ln θ` by Nelder–Mead with dimension-adaptive coefficients
   (Gao & Han 2012). EP is warm-started from the previous site parameters,
   which roughly halves the run time.
3. The Laplace approximation inverts the central-difference Hessian of the
   negative log posterior in `ln θ`. A standard error `s` is reported as a
   multiplicative factor `×/ e^s`.

### Value of information

For a well with `p = P(As > T)` and `n` households, the Bayes loss is
`n · min(p, c(1 − p))`. Labelling an unsafe well safe costs 1; labelling a
safe well unsafe costs `c` (default 0.2). The optimal label switches at
`p = c/(1 + c)` (Raiffa & Schlaifer 1961).

- **Exact single-test value.** For candidate `k`, sum over the kit's finite
  set of outcomes `j`. For each outcome, moment-match `f_k` to `(μ̂_j, v̂_j)`
  and update every other well by the Gaussian projection:
  `m_u' = m_u + C_uk/C_kk (μ̂_j − m_k)` and
  `v_u' = C_uu − (C_uk/C_kk)² (C_kk − v̂_j)`. Then
  `EVSI = L₀ − Σ_j P_j L(j)`.
- **Greedy batch.** Each test is treated as a Gaussian reading whose precision
  gives the same expected posterior variance:
  `τ_eff = 1/E_j[v̂_j] − 1/C_kk`. By the law of total variance, a well's
  predictive mean then spreads by exactly the variance it loses. The expected
  loss is integrated with 16-point Gauss–Hermite quadrature, and the
  covariance gets a rank-one update after each pick.
- **Check.** `exact_batch_value` enumerates every combination of outcomes
  for up to 4 tests. In the tests, the greedy pair matches the best pair found
  by exhaustive search.

### Switching

Minimise `Σ E[As at the well used] + λ · metres` with these constraints:
households may move only from wells with `p > c/(1 + c)`, receivers must have
`p ≤ 0.1`, nobody walks more than `D` metres, and each receiver takes at most
its capacity. The graph runs source → group → (sink | receiver slot) → sink.
Successive shortest paths with Johnson potentials and a binary-heap Dijkstra
solve it (Ahuja, Magnanti & Orlin 1993, ch. 9). Because the capacities are
integers, the optimum is in whole households. The concentration is lognormal,
so `E[As] = exp(m + v/2)`.

### Drilling

For each candidate site on a grid, Redspout reads the predictive
`P(As ≤ T)` at depths from 10 to 300 m and takes the shallowest depth that
reaches the target. It then fills the new well's capacity with the households
that gain most. With equal weight per household, this greedy fill is exact.
An upper bound that assumes the new well has zero arsenic prunes sites that
cannot win, so the search is exact over the grid.

### Health burden

Redspout draws `x = m + L z` with `L = chol(C)` over all used wells together,
so neighbouring wells rise and fall together. For each draw it counts people
above 10 and 50 µg/L and computes the excess lifetime cancer risk as
`SF × C × IR / BW` (US EPA, RAGS Part A). The report gives the mean and the
5–95% quantiles of the draws.

## Perl features used, simply

- `use v5.36` turns on `strict`, `warnings`, `say` and **subroutine
  signatures**: `sub predict ($self, $p) { ... }` names the arguments instead
  of unpacking `@_`.
- **Array-of-arrays matrices.** `$K->[$i][$j]` is row `i`, column `j`.
  Cholesky factors are *ragged*: row `i` stores only `i + 1` numbers.
- **Closures.** `fit_hyper` builds an objective `sub ($u) { ... }` that
  remembers the last EP sites in `$warm`, so each evaluation warm-starts from
  the previous one.
- **Hash references as identity.** `$self->{tix}{$well}` uses a hash
  reference's address as the key, which tells "this exact well" apart from
  "a new well at the same spot".
- **`eval { ... }` and `die "message\n"`.** Every error is a one-line
  message; the trailing newline stops Perl from appending file and line.
- **Multiple-value returns.** `my ($m, $v) = $post->predict($w)` returns a
  list, which is idiomatic Perl.

## Trade-offs

- **EP rather than MCMC or the Laplace approximation.** For probit-type
  likelihoods EP is far more accurate than the Laplace approximation and
  close to MCMC, at a fraction of the cost (Kuss & Rasmussen 2005, JMLR 6).
  The price is that EP has no convergence guarantee in general. Here every
  site is log-concave, and convergence is checked.
- **Hyperparameters are plugged in at the MAP.** Intervals therefore ignore
  hyperparameter uncertainty, which is part of why 90% intervals covered
  85.5% in validation. The Laplace errors are reported so you can see how
  sure the fit is.
- **Pure Perl, O(n³).** There are no compiled dependencies and the code is
  easy to audit, but a village is capped at 400 tested wells. A district
  needs splitting by village, or a sparse approximation (see below).
- **The greedy batch uses a Gaussian preposterior.** It is fast and was
  checked against exhaustive search, but it is not guaranteed optimal: the
  objective is not submodular in general.
- **Risk-neutral switching.** The plan minimises expected dose, not the
  chance that some household ends up above 50 µg/L. The `--safe-p` filter on
  receivers is the guard against that.

## Interview questions

**1. Why not just krige the kit readings?**
Kriging treats "50" as the number 50, with Gaussian noise. That works when
the colour chart is fine-grained (our validation shows near-identical scores
for a 7-level chart). It fails when the records are coarse. With red/green
spout records it gave a calibration error several times Redspout's (see the
README). The interval likelihood uses exactly the information a reading
carries and no more.

**2. How do you know EP is right here?**
Four checks. With Gaussian observations EP must reproduce exact GP
regression: it does, to 1e-9. With one censored observation EP is exact:
checked against the closed form. With two or three, it was compared with
brute-force grid integration of the true posterior: within 0.001 on the mean
and 0.3% on the variance. Finally, predictive calibration was measured on
synthetic villages with a known truth.

**3. Why is the value of information never negative, and why does that matter?**
The Bayes loss `min(p, c(1 − p))` is concave in the belief `p`, and beliefs
are a martingale under the preposterior. By Jensen's inequality, the expected
loss after testing can't exceed the loss before. A negative value from the
code would therefore signal a bug, and the tests assert this property for
every candidate.

**4. Your min-cost flow has real-valued costs. Is Dijkstra still safe?**
Yes. All original costs are non-negative, and Johnson potentials keep reduced
costs non-negative after each augmentation. Small tolerances (1e-12) avoid
re-relaxing on round-off, and 40 random instances match brute-force
enumeration exactly.

**5. What would break first on a real district dataset?**
The cubic cost and the stationarity assumption. Across a district, both the
sideways range and the depth trend change from one geological unit to the
next. The fix is to fit per village (which the 600-well cap encourages) or to
let the trend vary spatially.

## Extension ideas

1. **Sparse EP.** Inducing points (FITC-EP, Naish-Guzman & Holden 2008) would
   make whole upazilas tractable at roughly O(n m²).
2. **Hyperparameter uncertainty.** Integrate over θ with the Laplace
   approximation, or with a few importance-weighted draws, so intervals widen
   honestly in small surveys.
3. **Repeat tests over time.** Wells change. A temporal kernel term would let
   old spout paint and new kit readings be weighed by age, and the planner
   could then decide which old results to *re*-test.

## References

- Abramowitz, M. & Stegun, I. (1964). *Handbook of Mathematical Functions*, 26.2.12.
- Ahuja, R., Magnanti, T. & Orlin, J. (1993). *Network Flows*, ch. 9.
- Chu, W. & Ghahramani, Z. (2005). Gaussian processes for ordinal regression. *JMLR* 6.
- Cressie, N. & Hawkins, D. (1980). Robust estimation of the variogram. *Math. Geology* 12.
- Cressie, N. (1985). Fitting variogram models by weighted least squares. *Math. Geology* 17.
- Gao, F. & Han, L. (2012). Implementing the Nelder–Mead simplex algorithm with adaptive parameters. *Comput. Optim. Appl.* 51.
- Kuss, M. & Rasmussen, C. E. (2005). Assessing approximate inference for binary GP classification. *JMLR* 6.
- Marsaglia, G. (2003). Xorshift RNGs. *J. Stat. Software* 8(14).
- Minka, T. (2001). Expectation propagation for approximate Bayesian inference. *UAI*.
- Raiffa, H. & Schlaifer, R. (1961). *Applied Statistical Decision Theory*.
- Rasmussen, C. E. & Williams, C. K. I. (2006). *Gaussian Processes for Machine Learning*, §2.7, §3.6.
- US EPA (1989). *Risk Assessment Guidance for Superfund*, Part A.
- van Geen, A. et al. (2005). Reliability of a commercial kit to test groundwater for arsenic in Bangladesh. *Environ. Sci. Technol.* 39.
- *Well-switching to reduce arsenic exposure in Bangladesh: making the most of inaccurate field kit measurements.* *GeoHealth* (2021).
