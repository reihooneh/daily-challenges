# How Heaptend works

Heaptend answers one question a composting site has every day: *has all of this windrow been hot enough for long enough, and if not, when should we turn it?* The probe only tells you about the core. To say anything about the rest, you need a model of the whole cross-section, a way to tune it to this pile, a way to say how sure you are, and a way to search over turning schedules. Those are the four big parts.

## Architecture

```mermaid
flowchart LR
  A[pile.json + log.csv] --> B[input.js<br/>schema, ranges, safe files]
  B --> C[pile.js<br/>2D windrow model<br/>heat, O2, food, parcels]
  C --> D[fit.js<br/>robust LM from LHS starts<br/>Laplace + importance sampling]
  D --> E[assess.js<br/>probe-record rules<br/>whole-mass parcels]
  D --> F[planner.js<br/>projection with vigour wander<br/>stratified beam search]
  F --> E
  E --> G[plot.js + cli.js<br/>Braille charts, cross-sections, tables]
  F --> G
  D --> G
```

Every box below `input.js` calls `pile.js`: the fitter replays the history hundreds of times, the assessment and planner run posterior piles forward. The model is the engine; everything else is statistics and search wrapped around it.

## File tour

| File | Lines | What it does |
|---|---|---|
| `src/input.js` | ~190 | Safe file reading, the JSON schema with defaults and ranges, the CSV log parser |
| `src/kinetics.js` | ~40 | Cardinal-temperature growth law, Monod oxygen limit, thermal death, physical constants |
| `src/pile.js` | ~235 | The grid, the implicit line solver, one time step, a turn, parcel bookkeeping |
| `src/fit.js` | ~320 | Levenberg-Marquardt, Latin hypercube, Laplace approximation, importance sampling, the pile fit |
| `src/assess.js` | ~85 | AS 4454-style and EPA rules on a probe series; whole-mass outcomes |
| `src/planner.js` | ~180 | Ensembles, schedule projection, beam search and brute force |
| `src/plot.js` | ~155 | Braille charts, shaded cross-sections, tables |
| `src/cli.js` | ~300 | Commands and flag parsing |
| `src/rng.js`, `stats.js`, `linalg.js`, `synth.js` | ~240 | Seeded random numbers, small statistics, 4×4 linear algebra, synthetic logs |

## Key concepts, simply

**A windrow is a long triangle-ish heap**, so a slice across it tells the whole story. Heaptend grids that slice (a trapezoid) into square cells, 10 cm by default. Each cell holds a temperature `T`, the food left `S` (degradable organic matter, kg/m³) and the oxygen in its pores `c` (a volume fraction, 0.209 in fresh air).

**Each hour, four things happen in each cell:**

1. Microbes eat. The rate is `kmax × γ(T) × c/(K_O + c) × S`. `γ(T)` is the *cardinal temperature model with inflection* (Rosso et al. 1993), which is 0 below 5 °C, peaks at 58 °C and falls back to 0 at 71.6 °C, the shape Richard & Walker (2006) fitted to compost. The oxygen term is a Monod limit. Over one step the food decays exactly as `S·exp(-rate·dt)`.
2. Eating releases heat: about 20 MJ per kg of organic matter (Haug 1993), raising `T` by `ΔS × 20e6 / C`, where `C` is the heat capacity of wet compost.
3. Heat leaves: by *ventilation* (air drawn through the pile by its own heat, a lumped loss `vent × (T − T_air)`), and by *conduction* to neighbours, the air at the surface and the ground underneath.
4. Oxygen diffuses in from the surface and is used up in proportion to the eating.

**Turning** mixes everything to the average, loses a share of the heat to the air (35 % by default), and refills the pores with fresh air. It also shuffles **parcels**: every cell's material is a parcel with a history (log kill reached, longest run above 55 °C), and a turn applies a random permutation to which parcel sits in which cell. That is how a probe-free question, "did every bit of this pile get hot?", becomes answerable.

**JavaScript features worth knowing here:** `Float64Array` and `Int32Array` keep the grid in flat, cache-friendly typed arrays (the solver does 4.8 million cell updates a second); ES modules (`import`/`export`) keep the files independent; `Object.create(Pile.prototype)` makes fast clones without re-running the constructor; `node:test` gives a test runner with no dependencies.

## The maths

### 1. Implicit locally-one-dimensional (LOD) diffusion

Conduction is `C ∂T/∂t = k ∇²T`. Explicit time stepping would need steps shorter than `C dx²/(4k)`, which is fine here, but oxygen diffuses fast and is consumed in minutes, which would force tiny steps. So both fields use backward Euler, split by direction (Yanenko 1971): an implicit sweep along every row, then along every column, alternating the order each step. Each sweep is a set of tridiagonal systems

```
-a u[i-1] + (1 + 2a + sink/2) u[i] - a u[i+1] = u_old[i] + boundary terms,  a = k dt / (C dx²)
```

solved in O(n) with the Thomas algorithm. Because the trapezoid's rows and columns are contiguous runs of cells, a line only has two ends, each with a Robin condition: flux `U (T_boundary − T)` with `U = 1/(1/h + dx/2k)`, which blends the surface film coefficient with the half-cell of compost. Oxygen consumption, linearised as `α c`, goes on the diagonal (half per sweep) so it stays stable however fast it is. The scheme is unconditionally stable and first-order in time; the test and benchmark measure 4.0 % error at 10 cm / 2 h steps against the exact eigenmode `sin(πx/Lx) sin(πy/Ly) e^{−κπ²(1/Lx²+1/Ly²)t}`, falling as the grid and step shrink.

### 2. Robust fit: Levenberg-Marquardt on a Student-t likelihood

Probes glitch: a loose connector reads 15 °C wrong. A Gaussian likelihood lets one such reading drag the whole fit. Heaptend uses a Student-t likelihood with 4 degrees of freedom (Lange, Little & Taylor 1989), minimising

```
f(θ) = (ν+1)/2 · Σ log(1 + r_i² / (ν σ²))
```

by iteratively reweighted least squares: each reading gets weight `(ν+1)/(ν + r²/σ²)`, so wild ones count for little. Each iteration builds the Jacobian by finite differences (one replay per parameter), solves `(JᵀWJ + λ diag) δ = −JᵀWr` (Levenberg 1944, Marquardt 1963), and shrinks or grows `λ` depending on whether the step helped. Parameters live in transformed space (logs for the positive ones, logit for the fraction) and stay inside the prior box. Because the rate and the degradable fraction trade off along a ridge, LM starts from the two best of 16 Latin-hypercube points (McKay et al. 1979).

### 3. How much is a reading worth? Laplace with an autocorrelation correction

Twelve readings a day from a slowly changing pile are not twelve independent facts: the residuals are correlated because the model's errors last for hours. Heaptend measures the lag-1 autocorrelation `ρ` of the residuals and counts each reading as `κ = (1−ρ)/(1+ρ)` of an independent one, the AR(1) effective sample size (Zwiers & von Storch 1995). The Laplace approximation (Tierney & Kadane 1986) then takes the curvature at the optimum, `H = κ · (ν+1)/((ν+3)σ̂²) · JᵀJ` (the expected Fisher information of the t likelihood) plus a weak prior term, and inverts it into a covariance.

### 4. Importance sampling

A Gaussian at the optimum is only an approximation, especially along a ridge or near a prior bound. So Heaptend draws 200 points from a heavier-tailed multivariate-t proposal around it, replays each one, and weights it by `posterior / proposal`, with weights capped at `mean × √m` (truncated importance sampling, Ionides 2008). The effective sample size `1/Σw²` is reported; below 20 it warns. The weighted draws are the posterior, and each draw carries its replayed pile, parcels and all, so assessment and planning start from piles that already explain the log.

The replays hold microbial vigour fixed, so the fitted `kmax` is really "kmax times the average vigour over the record". The average of an Ornstein-Uhlenbeck process over a window `T` has log-variance `s² (2τ/T) [1 − (τ/T)(1 − e^{−T/τ})]`, and the reported `kmax` interval is convolved with it. The benchmark is honest about what is left: with the model exactly right the intervals held the truth 40 times out of 40; when real day-to-day wander is present, 31 out of 40.

### 5. Pasteurisation: thermal death on moving parcels

Thermal death follows Bigelow (1921): the decimal reduction time `D(T) = D_ref · 10^{(T_ref − T)/z}` hours, so each hour adds `1/D(T)` log reductions. The default design organism (`D = 4 h` at 55 °C, `z = 5 °C`, target 6 logs) is illustrative and configurable; it makes "time above about 50 °C" what matters. The probe record rules are evaluated on the probe series: an AS 4454-style count of turns preceded by 72 continuous hours at ≥55 °C (three are needed), and US EPA 40 CFR 503's windrow PFRP (15 days at ≥55 °C with five turns). The whole-mass result is the share of parcels reaching the target. Across posterior piles this becomes a probability, reported with a Wilson score interval (Wilson 1927).

### 6. Planning: stratified beam search with common random numbers

A schedule is a yes/no turn decision at 08:00 on each of the next 21 days: about two million schedules. The planner walks forward a day at a time. Every node in the beam holds an ensemble (12 posterior piles, each with its own random stream for vigour wander). Each node branches into "turn today" (if far enough from the last turn) and "don't", and both run 24 hours. The children are grouped **by number of turns** and the best `width` of each group survive, scored by chance of success plus mass treated. Stratifying keeps a 1-turn plan from being crowded out by 5-turn plans, so at the end there is a frontier: the best schedule for each number of turns, and the recommendation is the fewest turns that reach the confidence you asked for.

**Common random numbers** make this fair: when a node branches, both children copy the same random-number state, so they see exactly the same vigour wander and the same parcel shuffles. Differences between branches are caused by the decision, not by luck (a standard variance-reduction trick in simulation; Law & Kelton). The test suite and benchmark check the beam against brute force over every schedule: with a wide beam the frontier is identical, and even width 1 matched it on the benchmark case.

## Trade-offs

- **2D slice, not 3D.** A long windrow is close to uniform along its length; 2D is 50 times cheaper, which is what makes hundreds of replays affordable. Ends and gaps are ignored.
- **Lumped ventilation.** Real airflow is a chimney: cold air in at the toe, hot moist air out of the top, with evaporation removing most of the heat. One coefficient `vent` stands in for all of it. It is the parameter the data pins down best.
- **Perfect mixing at a turn.** Real turners leave clumps. A partial-mixing parameter would be easy to add and would make the whole-mass result more cautious.
- **Laplace + importance sampling instead of MCMC or a particle filter.** A particle filter was tried first and collapsed onto single parameter values (static parameters are its weak spot). Full MCMC would need tens of thousands of replays. Laplace + IS needs about 430 and reports its own health (ESS).
- **Vigour wander is not in the fit.** This keeps the fit deterministic and fast, at the cost of optimistic intervals for `kmax` and `degradable` (measured in the benchmark). Forecasts and plans do include the wander.
- **Beam search is a heuristic.** It is exact when wide enough and is checked against brute force on small cases, but there is no optimality proof for wide horizons.

## Interview questions

1. **Why implicit time stepping for oxygen when explicit is simpler?** Oxygen in the core is consumed in a few hundred seconds and diffuses across a 10 cm cell in minutes; explicit stepping would need steps of seconds over a 30-day run. Backward Euler with the consumption on the diagonal is unconditionally stable, so one-hour steps work, and the error stays controlled because the fields change slowly between hours.
2. **What does the lag-1 autocorrelation correction protect you from?** Overconfidence. Correlated residuals mean the model is wrong in a slow, structured way; treating every reading as independent makes the likelihood far too sharp and the intervals far too narrow. Scaling the log-likelihood by `(1−ρ)/(1+ρ)` is the AR(1) effective-sample-size argument applied to the information matrix.
3. **Why Student-t rather than throwing away outliers?** It is automatic and smooth: a reading's weight falls continuously as its residual grows, no threshold is needed, and the same likelihood gives the Fisher information for the Laplace step. A hard cut-off makes the objective discontinuous, which breaks gradient-based fitting.
4. **How do you know the beam search isn't missing better schedules?** Test it: on small horizons, enumerate every legal schedule and compare frontiers. They match exactly for a wide beam, and the narrow beam is never better than brute force (a sanity check on the evaluation itself). Common random numbers matter here too; without them, two schedules' scores would differ by noise and the comparison would be meaningless.
5. **The probe record says "pass" but the whole-mass number says 90 %. Which is right?** Both, for different questions. The record is what the standard asks for and is measured. The whole-mass number is a model estimate of what the outer layer experienced. When they disagree, the useful action is usually one more turn, which the planner can price.

## Extension ideas

1. **Particle-filter nowcasting on top of the fit.** Hold the fitted parameters, track vigour and temperature with a particle filter over the last few days only, so forecasts start from the current state rather than a deterministic replay.
2. **A moisture state.** Track water lost to evaporation (most of the heat leaves as steam) so the model can say when a pile is drying out and the microbes are slowing for lack of water, a common cause of a stalled windrow.
3. **Where to put the next probe.** For each candidate position, estimate how much a week of readings there would shrink the uncertainty in the whole-mass pasteurisation probability (expected information gain over the posterior draws), and recommend the most informative spot.

## References

- Rosso, L., Lobry, J. R., Flandrois, J. P. (1993). An unexpected correlation between cardinal temperatures of microbial growth highlighted by a new model. *Journal of Theoretical Biology* 162, 447–463.
- Richard, T. L., Walker, L. P. (2006). Modeling the temperature kinetics of aerobic solid-state biodegradation. *Biotechnology Progress* 22(1), 70–77.
- Haug, R. T. (1993). *The Practical Handbook of Compost Engineering*. Lewis Publishers.
- Yanenko, N. N. (1971). *The Method of Fractional Steps*. Springer.
- Thomas, L. H. (1949). Elliptic problems in linear difference equations over a network. Watson Scientific Computing Laboratory.
- Bigelow, W. D. (1921). The logarithmic nature of thermal death time curves. *Journal of Infectious Diseases* 29, 528–536.
- Levenberg, K. (1944). A method for the solution of certain non-linear problems in least squares. *Quarterly of Applied Mathematics* 2, 164–168. Marquardt, D. W. (1963). *SIAM Journal on Applied Mathematics* 11, 431–441.
- Lange, K. L., Little, R. J. A., Taylor, J. M. G. (1989). Robust statistical modeling using the t distribution. *JASA* 84, 881–896.
- McKay, M. D., Beckman, R. J., Conover, W. J. (1979). A comparison of three methods for selecting values of input variables. *Technometrics* 21, 239–245.
- Tierney, L., Kadane, J. B. (1986). Accurate approximations for posterior moments and marginal densities. *JASA* 81, 82–86.
- Ionides, E. L. (2008). Truncated importance sampling. *Journal of Computational and Graphical Statistics* 17, 295–311.
- Zwiers, F. W., von Storch, H. (1995). Taking serial correlation into account in tests of the mean. *Journal of Climate* 8, 336–351.
- Wilson, E. B. (1927). Probable inference, the law of succession, and statistical inference. *JASA* 22, 209–212.
- Law, A. M., Kelton, W. D. *Simulation Modeling and Analysis* (common random numbers).
- Standards Australia, AS 4454-2012 *Composts, soil conditioners and mulches*; US EPA, 40 CFR Part 503, Appendix B (processes to further reduce pathogens).
