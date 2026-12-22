# How Burstkin works

Burstkin treats a water utility's break log as a **spatial self-exciting point process** on the
pipe network. Each main breaks for two reasons: it is getting old and the season is hard on it
(the *background*), or a recent break nearby set it off (an *aftershock*: the pressure surge
when the main is shut and refilled, ground disturbed by the dig, a corroded run that fails in
several places). The tool learns how much of each there is, checks that the model actually fits,
and uses it to forecast, to point crews at the mains at risk right after a break, and to choose
which mains to replace.

## Architecture

```mermaid
flowchart LR
  F[network file<br/>pipes, breaks, stress, costs] --> I[input.lua<br/>parse and validate]
  I --> N[network.lua<br/>segment distances,<br/>spatial hash]
  I --> MO[model.lua<br/>intensity, exposure cells,<br/>likelihood]
  N --> MO
  MO --> FI[fit.lua<br/>EM + SQUAREM, Newton,<br/>Hessian, LRT]
  FI --> D[diagnose.lua<br/>time rescaling, calibration,<br/>replay check]
  FI --> FC[forecast.lua<br/>cluster simulation,<br/>cascade algebra, watch list]
  FC --> P[plan.lua<br/>cascade multipliers,<br/>exact knapsack]
  S[simulate.lua<br/>exact simulation,<br/>synthetic towns] --> V[validate.lua<br/>simulation study]
  FI --> V
  D --> R[report.lua<br/>text map, tables,<br/>timeline, blueprint SVG]
  FC --> R
  P --> R
  R --> C[cli.lua]
```

## File tour

| File | What it does |
|---|---|
| `burstkin.lua` | Entry point: sets the module path and hands the arguments to `cli.lua` |
| `burstkin/util.lua` | xoshiro256** random numbers, exact Poisson sampling, erfc, normal quantile, Kolmogorov distribution, Cholesky, golden-section and parabolic line searches |
| `burstkin/input.lua` | Reads the network file with hard limits on every value, turns dates into model time, reports the first problem with its line number |
| `burstkin/network.lua` | Exact segment-to-segment distance and neighbour lists through a uniform spatial hash |
| `burstkin/model.lua` | The intensity, the exposure cells that make the baseline integral cheap, the log-likelihood, expected breaks per main, spectral radius |
| `burstkin/fit.lua` | EM over the branching structure, accelerated by SQUAREM; Newton for the regression; numerical Hessian; Wald intervals; boundary likelihood-ratio test |
| `burstkin/diagnose.lua` | Time-rescaling Kolmogorov-Smirnov test, calibration by material and age, posterior-predictive clustering check |
| `burstkin/simulate.lua` | Exact simulation through the cluster representation; synthetic towns with a known truth |
| `burstkin/forecast.lua` | Monte Carlo forecasts with parameter uncertainty, the cascade algebra `(I - A)^-1`, the after-break watch list |
| `burstkin/plan.lua` | Breaks avoided per main via cascade multipliers, exact branch-and-bound knapsack, rules of thumb for comparison, plan stability |
| `burstkin/report.lua` | Text map, tables, record-plus-forecast timeline, blueprint SVG |
| `burstkin/validate.lua` | The simulation study quoted in the README |
| `test/test_burstkin.lua` | 32 tests against closed forms, quadrature and brute force, plus fuzzing |

## The model

For main *i* at time *t* (in years) the break rate is

```
lambda_i(t) = mu_i(t) + sum over earlier breaks j of  phi(i, j) * omega * exp(-omega (t - t_j))

mu_i(t)  = (L_i / 1000) * k * a^(k-1) * exp(c + beta . x_i + gamma * F(month))
phi(i,j) = alpha_s                     (break j on main i itself)
         = alpha_n * exp(-d_ij / ell)  (break j on a main within the neighbour radius, d_ij metres away)
```

* `k * a^(k-1)` is the Weibull (power-law) ageing hazard, the standard model for pipe
  deterioration (Le Gat & Eisenbeis 2000; Kleiner & Rajani 2001). `a` is the main's age plus 3
  months, so `k < 1` stays integrable.
* `x_i` holds an indicator for each material except the most common one and
  `log(diameter / 150 mm)`; `F` is a monthly stress index such as a freezing index or soil
  moisture deficit (Kleiner & Rajani 2002 used both).
* The excitation is a Hawkes process (Hawkes 1971) with an exponential delay and an exponential
  distance kernel, the same structure as the epidemic-type aftershock sequence models of
  seismology (Ogata 1988) and the crime models of Mohler et al. (2011).

### Left truncation: why the record window matters

Most mains were laid decades before anybody kept a break log. The usual quick fix, "breaks
divided by age", counts years nobody recorded. Burstkin integrates the hazard only over the part
of each main's life inside the record window, `[max(window start, installed), min(window end,
removed)]`, so the ageing curve is estimated from what was actually observed. This is the
left-truncation correction of survival analysis (Klein & Moeschberger 2003, ch. 3).

### The likelihood, and how it is made cheap

```
log L = sum over breaks of log lambda_{pipe}(t)  -  sum over mains of integral of lambda over its service in the window
```

The baseline integral has a closed form month by month, `(L/1000)(a1^k - a0^k) exp(eta + gamma F_m)`.
Months with the same material, diameter, installation date and month are merged into one
*exposure cell*, and for a given `k` the cells collapse into a small table `D[group][month]`, so
a Newton step for the regression touches only groups and months, not pipes. The excitation
integral is closed form too: a break at `t_j` puts `alpha * w * (e^{-omega s} - e^{-omega e})`
on a target in service over `[t_j + s, t_j + e]`.

## Fitting: EM over who-caused-what

If we knew which earlier break caused each break (or that it was background), the fit would be
easy: Poisson regression for the background, simple ratios for the alphas. EM (Dempster, Laird &
Rubin 1977) makes that guess soft, as in Veen & Schoenberg (2008):

* **E-step.** For break *b*, the chance it was background is `mu_b / lambda_b`, and the chance
  earlier break *j* caused it is `phi omega e^{-omega dt} / lambda_b`.
* **M-step (ECM, Meng & Rubin 1993).** Three conditional maximisations, each raising the
  expected complete-data log-likelihood:
  1. the regression `(c, beta, gamma)` for each `k` by damped Newton (concave, with the gradient
     and Hessian built from month sums `S0, S1, S2`), and `log k` by golden-section search;
  2. `alpha_s = expected self-aftershocks / kernel mass on own mains` and
     `alpha_n = expected neighbour aftershocks / weighted kernel mass on neighbours`, closed form
     for each `(omega, ell)`;
  3. `log omega`, then `log ell`, by one-dimensional search with the alphas profiled out.
* **SQUAREM** (Varadhan & Roland 2008). Two EM steps define a secant; the parameters jump along
  it by `-2 alpha r + alpha^2 v` with `alpha = -|r|/|v|`, and one EM step stabilises the jump.
  The jump is kept only when its likelihood beats the plain double step, so the likelihood
  still never falls. On towns without aftershocks plain EM creeps toward `alpha = 0`; SQUAREM
  and cheap parabolic M-steps cut that fit from about 22 s to 4 s.

Standard errors come from the observed information, a central-difference Hessian of the
log-likelihood on the unconstrained scale (log of every positive parameter), inverted by
Cholesky; intervals for positive parameters are `exp(u +- 1.645 se)`.

**Do breaks beget breaks?** The likelihood-ratio statistic against the plain ageing model puts
both alphas on the boundary of the parameter space, so its null distribution is the chi-bar
mixture `1/4 chi2_0 + 1/2 chi2_1 + 1/4 chi2_2` (Self & Liang 1987). `omega` and `ell` vanish under
the null (Davies' problem), so the mixture is only approximate. The validation measured how
approximate: 38 % false alarms at the 5 % level on towns with no aftershocks, because a fast decay
rate can latch onto chance coincidences. So `fit` leads with two tests that have the right size:

* the **replay test**, a Monte Carlo test (Davison & Hinkley 1997, ch. 4) with a statistic aimed
  at the claim itself: the number of breaks within 30 days and 100 m of an earlier one, compared
  with 199 replays of the record under the fitted plain ageing model (2 % false alarms, 100 %
  power in the study);
* with `--boot N`, a **parametric bootstrap of the likelihood ratio**: N records simulated under the
  plain model, both models refitted to each.

## Checking the fit

* **Time rescaling** (Ogata 1988; Brown et al. 2002). Map every break through the network's
  compensator `Lambda(t)`. If the model is right the gaps `Lambda(t_i) - Lambda(t_{i-1})` are
  independent Exp(1), so `u = 1 - e^{-gap}` is uniform, and a Kolmogorov-Smirnov test (with
  Stephens' small-sample correction) measures the misfit. The excitation part of `Lambda` is
  updated in O(1) per break with a running sum `sum W_j e^{-omega (t - t_j)}`.
* **Calibration**: observed and expected breaks by material and age band, with Poisson z-scores.
* **Replay check**: the record window is simulated 100 times under each fitted model and the
  number of breaks within 30 days and 100 m of an earlier break is compared with the real count.
  A plain ageing model cannot produce the clusters a real network shows.

## Forecasting and the watch list

**Exact simulation** uses the cluster representation (Hawkes & Oakes 1974): background breaks
month by month (Poisson count, then times by inverting `a^k` exactly), and every break, recorded
or simulated, has a Poisson number of children on its own main and each neighbour, at delays from
a truncated exponential. Each simulated future draws its own parameters from the fitted Gaussian
approximation, rejecting draws whose cascades would not die out (the largest row sum of the
offspring matrix bounds its spectral radius, Perron-Frobenius, with an exact power iteration only
when that bound is inconclusive).

**Cascade algebra.** If `m` is the vector of breaks that start on each main by themselves over a
horizon `H`, and `A_ij` is the mean number of children a break on *j* leaves on *i* within it,
the expected breaks are `x = m + A x = (I - A)^{-1} m`. `A` uses
`kappa = 1 - (1 - e^{-omega H}) / (omega H)`, the share of a child's kernel that lands inside the
horizon when the parent falls uniformly in it. `x` is found by fixed-point iteration, which
converges because the spectral radius is below 1. The tests check this against 3,000 simulated
futures.

**Watch list.** After a new break on main *p*, the first-generation risk on each target over
`tau` days is `phi(target, p)(1 - e^{-omega tau})`; later generations go through the same cascade
algebra. Comparing with the risk without the new break gives each nearby main's chance of breaking
before and after, which is what a leak-detection crew needs.

## Planning replacements

Total expected breaks are linear in `m`: `total = 1^T (I - A)^{-1} m = v . m` with
`v = (I - A^T)^{-1} 1`. `v_j` is the **cascade multiplier**: how many breaks one break on main *j*
leads to, itself included. Replacing main *i* changes only `m_i` (its own ageing, plus the
aftershocks its recent breaks would still cause), so it saves exactly
`v_i * (m_i(old) - m_i(new))` breaks. That separability turns the plan into a 0/1 knapsack, solved
exactly by depth-first branch and bound with the Dantzig fractional bound (Martello & Toth 1990),
which the tests check against brute force on 250 random instances. Re-solving under 30 parameter
draws gives each chosen main's selection frequency and a 90 % band on breaks avoided.

## Lua features used

* **64-bit integers with wrap-around and bit operators** (`<<`, `>>`, `~`) make xoshiro256** a
  dozen lines, exactly as in the reference C.
* **Modules are tables**: each file returns `M`, and `require` caches it.
* **Closures** carry state into line searches: `golden_max(function(lk) ... end, lo, hi)`.
* **`pcall`** turns every error into a message, so a bad file or argument never crashes the
  command line with a stack trace.
* **Flat arrays instead of tables of records** for the hot loops (exposure cells, parent pairs):
  much less garbage and faster indexing.

## Trade-offs

* **Exponential kernels** give closed-form integrals and O(1) compensator updates; heavier-tailed
  delays (power law) would need numerical integration.
* **Gaussian (Wald) intervals** on the log scale are fast and covered the truth about 9 times in
  10 in the study, but the neighbour reach `ell` is poorly identified in small networks, where a
  profile-likelihood interval would be more honest.
* **Linear plan objective.** Keeping a replaced main's coupling to its neighbours unchanged is
  conservative and keeps the plan exact; modelling that new mains also stop *receiving*
  aftershocks would make the objective non-linear (a quadratic knapsack).
* **Climatology for future stress.** A forecast is for an average future season; a severe winter
  forecast can be fed in as a stress scenario.

## Interview questions

1. **Why not fit the model with a general optimiser directly?** The likelihood couples every
   break to its possible parents, and the alphas sit near a boundary. EM splits the problem into
   pieces with closed forms (the alphas) or concave subproblems (the regression), never leaves the
   feasible region, and never decreases the likelihood. SQUAREM recovers most of the speed a
   quasi-Newton method would have.
2. **What does left truncation change?** A main laid in 1930 whose record starts in 2009 has only
   been watched for 15 years. Dividing breaks by 94 years of age would make old mains look 6 times
   safer than they are. The likelihood only integrates the hazard over the observed years.
3. **How do you know the model fits?** Time rescaling turns any correct point-process model into
   a unit-rate Poisson process, so the rescaled gaps must look exponential; KS measures that. The
   replay check targets the specific claim, clustering, and the plain ageing model fails it.
4. **Why is replacement planning a knapsack and not something harder?** Because expected breaks
   are linear in the seed vector `m`, the benefit of replacing a main is separable once the
   cascade multipliers are known. The interaction between mains is folded into `v`.
5. **What stops the simulation running away?** A fitted network with spectral radius at or above 1
   would break forever. Burstkin reports the spectral radius, rejects explosive parameter draws in
   forecasts and caps every simulation at a fixed number of events.

## Extension ideas

1. **Marked breaks**: let the break type (circumferential crack, corrosion hole, joint failure)
   change both the background and how many aftershocks it causes.
2. **Pressure-transient covariate**: add the pressure logger record so that surges from pump
   trips excite all mains in a pressure zone, not just neighbours.
3. **Profile-likelihood intervals and a bootstrap LRT** for small utilities where the Wald
   approximation and the chi-bar mixture are least reliable.

## References

* Brown, E. N., Barbieri, R., Ventura, V., Kass, R. E. & Frank, L. M. (2002). The time-rescaling theorem and its application to neural spike train data analysis. *Neural Computation* 14, 325-346.
* Davison, A. C. & Hinkley, D. V. (1997). *Bootstrap Methods and their Application*. Cambridge University Press.
* Dempster, A. P., Laird, N. M. & Rubin, D. B. (1977). Maximum likelihood from incomplete data via the EM algorithm. *JRSS B* 39, 1-38.
* Hawkes, A. G. (1971). Spectra of some self-exciting and mutually exciting point processes. *Biometrika* 58, 83-90.
* Hawkes, A. G. & Oakes, D. (1974). A cluster process representation of a self-exciting process. *J. Applied Probability* 11, 493-503.
* Klein, J. P. & Moeschberger, M. L. (2003). *Survival Analysis: Techniques for Censored and Truncated Data*, 2nd ed. Springer.
* Kleiner, Y. & Rajani, B. (2001). Comprehensive review of structural deterioration of water mains: statistical models. *Urban Water* 3, 131-150.
* Kleiner, Y. & Rajani, B. (2002). Forecasting variations and trends in water-main breaks. *J. Infrastructure Systems* 8(4), 122-131.
* Le Gat, Y. & Eisenbeis, P. (2000). Using maintenance records to forecast failures in water networks. *Urban Water* 2, 173-181.
* Martello, S. & Toth, P. (1990). *Knapsack Problems: Algorithms and Computer Implementations*. Wiley.
* Meng, X.-L. & Rubin, D. B. (1993). Maximum likelihood estimation via the ECM algorithm. *Biometrika* 80, 267-278.
* Mohler, G. O., Short, M. B., Brantingham, P. J., Schoenberg, F. P. & Tita, G. E. (2011). Self-exciting point process modeling of crime. *JASA* 106, 100-108.
* Ogata, Y. (1988). Statistical models for earthquake occurrences and residual analysis for point processes. *JASA* 83, 9-27.
* Self, S. G. & Liang, K.-Y. (1987). Asymptotic properties of maximum likelihood estimators and likelihood ratio tests under nonstandard conditions. *JASA* 82, 605-610.
* Stephens, M. A. (1970). Use of the Kolmogorov-Smirnov, Cramér-von Mises and related statistics without extensive tables. *JRSS B* 32, 115-122.
* Varadhan, R. & Roland, C. (2008). Simple and globally convergent methods for accelerating the convergence of any EM algorithm. *Scandinavian J. Statistics* 35, 335-353.
* Veen, A. & Schoenberg, F. P. (2008). Estimation of space-time branching process models in seismology using an EM-type algorithm. *JASA* 103, 614-624.
