# How Venirescope works

## Architecture

```mermaid
flowchart LR
    F[court file] --> C[Court.php<br/>strict parser, limits]
    C --> M[Funnel.php<br/>beta-binomial GLM per stage<br/>Newton MAP, profile κ<br/>Laplace + cluster-robust inflation]
    M --> D[draws<br/>posterior parameter sets]
    D --> DS[Disparity.php<br/>customary tests, quasi test,<br/>representation ratio, jury pmf]
    D --> SH[Shapley.php<br/>exact Gray-code game,<br/>Monte Carlo for big games]
    D --> RM[Remedy.php<br/>SAA convex QP, FISTA,<br/>capped-simplex projection,<br/>integer exchange moves]
    DS --> OUT[TextReport.php / HtmlReport.php]
    SH --> OUT
    RM --> OUT
    S[Simulator.php] --> V[Validation.php<br/>coverage, false alarms]
    S --> C
```

`Analysis.php` runs the fit and draws once and caches every result, so the terminal and the HTML page show the same numbers.

## File tour

| File | What it does |
|---|---|
| `src/Court.php` | The data model and the strict line parser (all size, range and name limits live here) |
| `src/Mathx.php` | lnΓ, ψ, ψ₁, incomplete gamma and beta, normal and t quantiles, binomial pmf/CDF, quantiles |
| `src/Linalg.php` | Cholesky, solves, inverse, power iteration |
| `src/Rng.php` | Seeded normal, gamma, beta and binomial draws on PHP's xoshiro256** engine |
| `src/Funnel.php` | The statistical model: summons rates and beta-binomial stages, fitting, uncertainty, draws, shares |
| `src/Disparity.php` | Customary measures, quasi-likelihood test, representation ratio, venire and jury distributions |
| `src/Shapley.php` | The cooperative game over stages: exact, brute force, Monte Carlo, intervals over draws |
| `src/Remedy.php` | The summons plan: quadratic loss, FISTA, projection, rounding, brute force |
| `src/Simulator.php` | Synthetic courts with known truth (the example file, the tests, the study) |
| `src/Validation.php` | The calibration and false-alarm study |
| `src/Analysis.php` | Runs it all once and caches it |
| `src/TextReport.php`, `src/HtmlReport.php` | Output |
| `src/Cli.php`, `bin/venirescope` | Command line |
| `tests/run.php`, `tests/lint.php` | 232 checks; tokenizer-based static checks |

## Key ideas, simply

**The funnel.** Everyone starts as an eligible adult. Some get a summons; some summonses arrive; some people reply; some qualify; some are not excused; some turn up. A group's share of the final pool is its share of eligible adults multiplied, stage by stage, by how well it survives relative to everyone else.

**Representation ratio.** RR = (group's share of jurors) ÷ (its share of eligible adults). 1 is fair; 0.78 means the group has 78% of the seats it should.

**Overdispersion.** If each person's chance of replying were the same coin every term, counts would vary binomially. Real counts vary more, because some terms are worse than others for some groups. Ignoring this makes every gap look "significant".

**Shapley value.** Imagine making stages fair one at a time, in every possible order. A stage's Shapley share is its average effect on the gap over all those orders. The shares are the only split that adds up exactly, treats equal stages equally, and gives zero to a stage that treats everyone alike.

**PHP features used.** `declare(strict_types=1)` everywhere; `readonly` constructor properties for fitted results (`StageFit`, `Record`); `match` expressions; first-class closures; the built-in `\Random\Randomizer` with a seeded `Xoshiro256StarStar` engine for reproducible draws; `hrtime()` for timings; generators for the permutation brute force.

## The maths

### 1. Summons stage

For area *a* and group *g* with N eligible adults, summoned S times over T terms, the summons rate per adult per term r gets the Jeffreys posterior Gamma(S + ½, N·T) (Poisson counts). Term-to-term variation is measured by the Pearson X²/df of the term × group table of summonses, both within each area and county-wide (the larger is used), scaled by the small-cluster factor below. The Gamma's variance is multiplied by that dispersion φ and its mean is kept.

### 2. Each later stage: a beta-binomial logistic model

n_s ~ BetaBinomial(n_{s−1}, p, κ_s), logit p = μ_s + β_{s,g} + γ_{s,a}

log-likelihood per cell (Skellam 1948; Williams 1975), with a = pκ, b = (1−p)κ:

ℓ = lnΓ(y+a) − lnΓ(a) + lnΓ(n−y+b) − lnΓ(b) − lnΓ(n+κ) + lnΓ(κ)

The gradient and Hessian are exact, through ψ and ψ₁ (digamma and trigamma; AS 103 and AS 121 style recurrence plus asymptotic series):

∂ℓ/∂p = κ[ψ(y+a) − ψ(a) − ψ(n−y+b) + ψ(b)],  ∂²ℓ/∂p² = −κ²[Σ_{k<y} (a+k)⁻² + Σ_{k<n−y} (b+k)⁻²]

then the chain rule through p = σ(η). When y is small, differences like ψ(y+a) − ψ(a) are computed as exact finite sums, which is faster and avoids cancellation. Gaussian priors (sd 10 on μ, 1.5 on β and γ) keep the model identifiable; the posterior mode is found by **damped Newton** (Levenberg–Marquardt damping with backtracking). **κ** is chosen by **profile likelihood**: a 9-point grid over ln κ ∈ [0, ln 10⁶], then golden-section search (Brent 1973). It is compared with the binomial limit, and because κ = ∞ is on the boundary the likelihood-ratio test uses ½χ²₀ + ½χ²₁ (Self & Liang 1987).

### 3. Honest uncertainty

The **Laplace approximation** (Tierney & Kadane 1986) gives Σ = (−∇²log posterior)⁻¹. Cells are not independent, though: a term shock moves every area. So the **cluster-robust sandwich** V = Σ B Σ, with B = C/(C−1) Σ_t s_t s_tᵀ summed over term clusters (Liang & Zeger 1986), is compared with Σ on what the shares depend on, each group's area-averaged linear predictor. The average variance ratio, multiplied by (t_{C−1,0.95} / z_{0.95})² so a variance estimated from only C clusters behaves like a t interval (Cameron & Miller 2015), becomes a **design effect** (never below 1) that inflates Σ. In validation this moved 90% coverage from 80% (an earlier 20-court run) to 92.5% (60 courts).

### 4. Shares, ratio, jury

Expected juror yield of group g: Y_g = Σ_a N_{a,g} r_{a,g} Π_s p_s(g,a), and q_g = Y_g / Σ Y. Every figure is computed on each posterior draw; intervals are the 5% and 95% quantiles. The members of a group on a jury of 12 follow the posterior predictive, the binomial averaged over draws of q.

### 5. Customary tests and the quasi-likelihood fix

Absolute disparity π − o, comparative (π − o)/π, Castaneda's z = (o − π)/√(π(1−π)/N) (*Castaneda v. Partida*, 1977), and the exact binomial tail through the incomplete beta, P(X ≤ k) = I_{1−π}(N−k, k+1). The quasi-likelihood test divides z by √φ, where φ is the Pearson X²/df of the group's per-term counts (McCullagh & Nelder 1989, §4.5).

### 6. Shapley decomposition

Players are stages (or, with `--split`, each stage's group part and area part). When a player is "off", its stage factor is replaced by the population-weighted average over groups within the area (group part off), over areas within the group (area part off), or over both. With everything off the factor is the same for everyone, so q = π and v(∅) = 0. The game is v(F) = ln(q_g(F)/π_g), and the Shapley value is

φ_i = Σ_{F ⊆ N∖{i}} |F|!(n−|F|−1)!/n! · [v(F ∪ {i}) − v(F)]

(Shapley 1953; this use for decomposition follows Shorrocks 2013). Every one of the 2ⁿ coalitions is visited in **Gray-code order**, so each step changes one stage's factor: one multiply and one divide per cell, with an exact recomputation every 256 steps to stop rounding drift. That is exact up to 14 players. Above 14 it uses **permutation sampling** (Castro, Gómez & Tejada 2009) with antithetic reversed orders and reports standard errors. Stage-level values are recomputed on every posterior draw for intervals.

### 7. The summons plan

Choose x_a summonses for area a, with floor_a ≤ x_a ≤ cap_a and Σ x_a ≤ B. With u^d_{a,g} = (share of area-a summonses reaching group g) × Π_s p_s(g,a) on draw d,

L(x) = (1/D) Σ_d Σ_g (Σ_a x_a u^d_{a,g} − π_g J)² / (π_g J)

This is a **sample-average approximation** (Shapiro, Dentcheva & Ruszczyński 2009) of the expected χ² distance from every group's fair quota of the J jurors needed. It is a convex quadratic xᵀQx + cᵀx + J. **FISTA** (Beck & Teboulle 2009) with step 1/L, where L = 2λ_max(Q) comes from power iteration, solves it with adaptive restart (O'Donoghue & Candès 2015). The projection onto the capped simplex is exact: clip to the box, and if the budget binds, find the shift τ with Σ clip(y − τ) = B by bisection. Rounding uses largest remainders, then exchange moves (move one summons from area i to j, or add or remove one) while the exact quadratic change ΔL = g_j − g_i + Q_jj + Q_ii − 2Q_ij is negative. The tests compare the result with brute force over every whole-number plan.

## Trade-offs

- **Additive logit model** (group + area, no interaction): stable with few terms, but it smooths real group × area quirks. Overdispersion and the design effect absorb what's left over into the uncertainty rather than the mean.
- **Laplace plus inflation instead of MCMC**: fast (a 5,000-record court fits in about 3 s in PHP) and validated, but it's an approximation. κ's own uncertainty isn't propagated.
- **Neutral = population-weighted average**: a natural "treat everyone alike" baseline. Other baselines (weighting by who reaches the stage) give slightly different splits, though they always add up to the same total.
- **χ² loss on yields**: convex, so the solver is exact and fast. A loss on shares would be closer to the legal question but isn't convex.
- **Floor on every area**: keeps everyone in the pool at some cost in fit (the χ² loss is 4.3 with no floor and 9.6 with the default half-share floor on the example).

## Interview questions

1. **Why does the standard-deviation test raise false alarms on fair courts?** It assumes binomial sampling of independent jurors. Term-level shocks that hit a whole group make the counts overdispersed, so the true standard error is larger than √(π(1−π)/N) and z is inflated. Dividing by √φ (quasi-likelihood) brought false alarms from 25% to 5%.
2. **Why Shapley instead of stage-by-stage ratios?** The stages multiply, so the order you fix them in changes each stage's apparent effect. Shapley averages over all orders and is the only split with efficiency, symmetry, a null player and additivity.
3. **How do you compute 2ⁿ coalition values cheaply?** In Gray-code order only one player changes per step, so the product of stage factors is updated by one ratio per cell, with an exact refresh every 256 steps to bound rounding error.
4. **Why a cluster-robust correction on top of a beta-binomial?** The beta-binomial handles extra variation *within* cells but assumes cells are independent. A term shock is shared by every area, which only a term-clustered sandwich can see. With 8 clusters the sandwich is itself noisy, hence the t-based small-cluster factor.
5. **Why is the plan convex, and why does that matter?** Each group's expected yield is linear in the summonses, and a sum of squares of linear functions is a convex quadratic. So FISTA's answer is the global optimum (KKT residual reported), and the only approximation is rounding to whole summonses, which the tests compare with brute force.

## Extension ideas

1. **Imputed groups**: accept probabilistic group membership (for example BISG from surname and address) at early stages and carry its error into the model as a mixture likelihood.
2. **Trend detection**: a dynamic version with a random walk on each stage's group effect over terms, to show whether a reform (such as follow-up postcards) changed response.
3. **Policy simulator**: let the user switch a stage's group effect off ("what if hardship excusals were equal?") and see the predicted ratio and jury distribution, using the same game machinery as the Shapley values.

## References

- *Duren v. Missouri*, 439 U.S. 357 (1979); *Castaneda v. Partida*, 430 U.S. 482 (1977); *Berghuis v. Smith*, 559 U.S. 314 (2010); *United States v. Ovalle*, 136 F.3d 1092 (6th Cir. 1998).
- Kairys, Kadane & Lehoczky (1977), "Jury representativeness: a mandate for multiple source lists", *California Law Review* 65.
- Australian Law Reform Commission (2018), *Pathways to Justice*, Report 133.
- Skellam (1948); Williams (1975), "The analysis of binary responses from toxicological experiments involving reproduction and teratogenicity", *Biometrics* 31.
- McCullagh & Nelder (1989), *Generalized Linear Models*, 2nd ed.
- Self & Liang (1987), "Asymptotic properties of maximum likelihood estimators and likelihood ratio tests under nonstandard conditions", *JASA* 82.
- Tierney & Kadane (1986), "Accurate approximations for posterior moments and marginal densities", *JASA* 81.
- Liang & Zeger (1986), "Longitudinal data analysis using generalized linear models", *Biometrika* 73; Cameron & Miller (2015), "A practitioner's guide to cluster-robust inference", *J. Human Resources* 50.
- Shapley (1953), "A value for n-person games"; Shorrocks (2013), "Decomposition procedures for distributional analysis", *J. Economic Inequality* 11; Castro, Gómez & Tejada (2009), *Computers & Operations Research* 36.
- Beck & Teboulle (2009), "A fast iterative shrinkage-thresholding algorithm", *SIAM J. Imaging Sci.* 2; O'Donoghue & Candès (2015), "Adaptive restart for accelerated gradient schemes", *Found. Comput. Math.* 15.
- Shapiro, Dentcheva & Ruszczyński (2009), *Lectures on Stochastic Programming*.
- Bernardo (1976), Algorithm AS 103 (digamma); Schneider (1978), Algorithm AS 121 (trigamma); Lanczos (1964); Press et al., *Numerical Recipes*, §6.2–6.4; Acklam's normal quantile; Marsaglia & Tsang (2000) gamma sampler; Brent (1973), *Algorithms for Minimization without Derivatives*.
