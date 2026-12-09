# How Hazekeep works

Hazekeep is three problems stacked on top of each other:

1. **Physics.** How does smoke move from outdoors into each room and between rooms?
2. **Inference.** What does *this* home's sensor log say about the unknowns in that physics, and how sure can we be?
3. **Decision.** Given what we know and don't know, which purifiers should go where, and how fast should they run?

## Architecture

```mermaid
flowchart LR
  J[scenario JSON] --> I[input.ts<br/>validate, bound, resolve]
  I --> S[sensor.ts<br/>A/B check, EPA correction, AQI]
  I --> M[model.ts<br/>multi-zone mass balance<br/>expm + Van Loan]
  M --> K[kalman.ts<br/>exact likelihood]
  K --> O[optim.ts<br/>BFGS mode, Laplace]
  O --> F[inference.ts<br/>adaptive Metropolis, R̂, ESS,<br/>held-out check, baseline]
  F --> P[plan.ts<br/>exposure, branch and bound,<br/>usual advice, clean room]
  M --> P
  P --> A[analyse.ts<br/>pipeline]
  F --> A
  A --> R[report.ts<br/>tables, AQI strips, HTML]
  A --> C[cli.ts]
  Y[synth.ts / validate.ts] --> F
```

## File tour

| File | What it holds |
|---|---|
| `src/linalg.ts` | Small dense matrices: multiply, LU with partial pivoting, Cholesky, and the Padé(13) scaling-and-squaring matrix exponential. |
| `src/rng.ts` | Seeded xoshiro128** generator, normal draws, quantiles. Every run is reproducible. |
| `src/sensor.ts` | PurpleAir-style channel check, the EPA extended correction, and AQI with the 2024 breakpoints. |
| `src/input.ts` | Safe file reading and writing, JSON with forbidden keys, the scenario validator. |
| `src/model.ts` | Builds the system matrices, discretises them exactly, simulates, and computes infiltration factors. |
| `src/kalman.ts` | The Kalman filter that gives the log-likelihood and forecasts. |
| `src/optim.ts` | BFGS, finite-difference gradients and Hessians, Laplace covariance. |
| `src/inference.ts` | Priors, sampling coordinates, adaptive Metropolis, R̂, ESS, the held-out check, and the Allen baseline. |
| `src/plan.ts` | The exposure objective, branch and bound, brute force, the usual-advice plan and clean-room bisection. |
| `src/analyse.ts` | Joins the stages: fit, then plan, then the bands the report draws. |
| `src/report.ts` | Terminal tables and strips, and the Swiss-style HTML page with a hash-pinned CSP. |
| `src/synth.ts`, `src/validate.ts`, `src/bench.ts` | Synthetic homes with known truth, the coverage study, and timings. |
| `tests/*.test.ts` | 34 tests: closed forms, brute force, property tests, fuzzing, security. |

## Key concepts, simply

* **PM2.5** means particles under 2.5 µm across, small enough to reach deep into the lungs. Smoke is mostly PM2.5.
* **Penetration P** is the share of particles that survive the trip through cracks in the walls and windows.
* **Air exchange a** is how many times an hour the house's air is swapped with outdoor air.
* **Deposition k** is how fast particles settle onto surfaces indoors.
* **CADR** (clean air delivery rate) is the volume of air a purifier makes particle-free each hour. Its effect on a room is CADR ÷ volume, in "air changes per hour" of clean air.
* **Infiltration factor F_inf** is the steady-state share of outdoor PM2.5 found inside: P·a/(a + k + CADR/V) for one room.
* **Posterior** means what we believe about the unknowns after seeing the data: a cloud of plausible houses rather than one guess.

TypeScript features used: `strict` mode with `exactOptionalPropertyTypes`, `readonly` interfaces for data that must not change, `Float64Array` for fast numerical loops, ES modules, and `node:test` (no test framework needed). Index access uses `!` because the numeric loops are bounds-safe by construction. The stricter `noUncheckedIndexedAccess` was left off for the numerical core, where it would add hundreds of checks without catching anything.

## The maths

### 1. The room model (Nazaroff 2004; Riley et al. 2002)

For room *i* with volume V_i:

V_i dC_i/dt = P·a·V_i·C_out − (a + k)·V_i·C_i − η·CADR_i·C_i + Σ_j m·Q_ij·(C_j − C_i)

In matrix form this is **dC/dt = A·C + B·C_out**. The off-diagonal entries of A are never negative (A is a *Metzler* matrix).

**Exact time steps.** Inputs are held fixed within each 10-minute step, so the solution over a step is exact: C⁺ = e^{AΔ}C + (∫₀^Δ e^{As}ds)·B·ū. Both pieces come from one exponential of an augmented matrix [[A, B],[0, 0]]Δ. The exponential uses Higham's (2005) scaling and squaring with a [13/13] Padé approximant. Unmodelled sources enter as white noise of intensity q². The covariance they add over a step, Q_d = ∫ e^{As}q²e^{Aᵀs}ds, comes from **Van Loan's (1978)** block trick: exponentiate [[−A, q²I],[0, Aᵀ]]Δ and read Φ and Q_d from the blocks.

**Monotonicity.** Because A is Metzler and B ≥ 0, the system is *cooperative*: if you increase any room's CADR, no room's concentration goes up, ever (Smith 1995, *Monotone Dynamical Systems*, ch. 3). The optimiser's bound rests on this, and a property test checks it on 40 random homes.

### 2. The likelihood (Kalman filter)

The model is linear and Gaussian, so the **Kalman filter** gives the exact log-likelihood through the prediction-error decomposition (Harvey 1989): log p(y|θ) = Σ −½(log 2πS_t + v_t²/S_t). Sensors are processed one at a time, which is exact for independent noise (Durbin & Koopman 2012, §6.4) and handles gaps by skipping them. Sensor noise is σ² + (0.1·C)², a floor plus 10 % relative error, in line with the corrected-sensor accuracy reported by Barkjohn et al. (2021). A test checks the filter against the brute-force joint Gaussian density of all readings to 1e-8.

### 3. The posterior

Priors come from the literature: penetration Beta(6, 1.5) (Chen & Zhao 2011), air exchange log-normal around 0.5 /h (Murray & Burmaster 1995), deposition around 0.2 /h (Riley et al. 2002), purifier derating Beta(8, 2), and broad priors on mixing, noise and sources.

**Identifiability and the sampling coordinates.** A log of indoor and outdoor readings pins down two things well: the infiltration factor P·a/(a+k) and the total loss rate a+k. It barely separates P from a, and in raw coordinates that ridge is curved, so a random-walk sampler crawls along it (R̂ was 1.7 in early runs). Hazekeep samples in **(log P, log w, log λ)** with w = a/(a+k) and λ = a+k. There the identified quantity is log P + log w, a straight ridge that a Gaussian proposal follows easily. The prior density in these coordinates includes the Jacobian (+log P from P = e^z, +log λ − log k from the (a, k) change of variables). A test checks every Jacobian by sampling the prior through MCMC and comparing with direct draws.

**Finding and exploring it.**
1. Draw 48 points from the prior and run **BFGS** (Nocedal & Wright, Alg. 6.1) from the best three. If they end at different heights, the report warns of a multi-peaked posterior.
2. Take a central-difference Hessian at the mode. Its inverse is the **Laplace approximation** (Tierney & Kadane 1986), which shapes the first proposal and spreads four overdispersed chain starts.
3. Run **adaptive Metropolis** (Haario, Saksman & Tamminen 2001). The proposal is the running covariance × 2.38²/d, and its scale is tuned toward 23 % acceptance (Andrieu & Thoms 2008). Adaptation stops after warm-up, so the kept draws come from a genuine Markov chain.
4. Check **split R̂** and the multi-chain **ESS** with Geyer's initial monotone sequence (BDA3 §11.4–11.5).

**"Learned"** is posterior contraction, 1 − Var_post/Var_prior (Schad, Betancourt & Vasishth 2021). It tells you which parameters the log actually informed.

**Held-out check.** The last 20 % of the log is hidden from the fit. The filter then forecasts it blind, and we count how often the readings fall inside the 50 % and 90 % forecast bands.

**Baseline.** The standard single-room method is the recursive regression of Allen et al. (2003): C_in,t = a₁C_out,t + a₂C_in,t−1, with F_inf = a₁/(1 − a₂). It is shown next to the Bayesian answer, and the validation compares their errors.

### 4. The decision

**Objective.** The objective is the occupancy-weighted mean PM2.5 over a design episode, averaged over posterior draws. This is a sample-average approximation of the expected exposure (Kleywegt, Shapiro & Homem-de-Mello 2002). Each unit is either left in the box or put in a room with a day speed and a night speed (or off). The constraints are the budget, peak watts, the night noise limit in rooms people sleep in, and a general noise limit everywhere. Levels from several units in one room add as energy: L = 10·log₁₀ Σ 10^{L_i/10}.

**Exact two-layer branch and bound.**
* *Rooms first.* A partial assignment is pruned if it is infeasible even at the quietest settings. It is also pruned if a **monotone relaxation** cannot beat the best plan so far: placed units run flat out, and every unplaced unit's CADR is added to every room at once. By cooperativity, this lower-bounds every completion.
* *Then speeds.* For a full room assignment, only **maximal** feasible speed settings are evaluated, meaning settings where no unit could step up one speed and stay within the limits. A non-maximal setting is never better, again by monotonicity.
* Identical units are interchangeable, so their rooms are enumerated in non-decreasing order.

On the example this proves the optimum with 1 394 evaluations, where plain option-level search had not finished after 60 s. Tests check it against exhaustive enumeration on 12 random cases.

**Honest comparison.** The search uses one set of posterior draws, and the plans are judged on a disjoint set. The comparison is paired, so it gives the improvement's 90 % range and the share of plausible houses in which the plan wins. The "usual advice" plan follows the EPA's *Guide to Air Cleaners in the Home*: put a unit in each most-used room and run it as fast as the noise limit allows.

**Clean-air room.** The probability that a room's worst 24-hour mean stays under the target can only rise as its CADR rises (cooperativity again). So **bisection** finds the smallest CADR that meets the target at the chosen confidence. A test checks it against the single-room closed form V(P·a·C_out/target − a − k)/η.

## Trade-offs

* **Exact discretisation vs ODE solvers.** One matrix exponential per purifier setting, cached and shared by reference, is faster and has no step-size error. The cost is assuming inputs are constant within a step, so the outdoor value is averaged over the step.
* **Adaptive Metropolis vs HMC.** HMC would mix faster but needs gradients of a Kalman filter through matrix exponentials. With 7 parameters, a good coordinate change plus a Laplace start gives R̂ ≈ 1.01–1.03 in about 15 s.
* **One envelope.** A single P and a for the whole house keeps the model identifiable from one or two sensors. Per-room leakiness would need a sensor in most rooms.
* **Exact search vs heuristics.** Branch and bound proves optimality for up to about 8 units. Beyond that the deadline turns it into a best-found search, and the report says so.

## Five interview questions

1. **Why not just use the indoor/outdoor ratio?** The ratio mixes indoor sources and lag with infiltration, and it only describes the rooms you measured. The state-space model separates dynamics from noise, uses every sensor together, carries the result to unmeasured rooms through the mixing model, and gives uncertainty.
2. **Why is the branch-and-bound bound valid?** The dynamics are cooperative: A is Metzler and B ≥ 0. Adding CADR to every room makes each diagonal entry more negative, and a comparison theorem then shows every concentration is no higher at all times. So exposure with "all remaining CADR in every room" is no larger than with any real placement of those units.
3. **What does R̂ = 1.3 tell you, and what did you do about it?** The chains had not converged: variance between chains was larger than within them. The cause was a curved ridge in (logit P, log a, log k). The fix was a reparameterisation that straightens it, plus a Laplace-shaped start, not simply running longer.
4. **Why judge the plan on different posterior draws?** An optimiser picks a plan partly because it happens to do well on the sample it saw (the optimiser's curse). Fresh draws give an unbiased estimate of how much better it really is.
5. **How do you know the Kalman likelihood is right?** For short series, the test builds the full joint Gaussian of all observations directly and computes its density with a Cholesky factor. The filter matches it to 1e-8, gaps included.

## Three extension ideas

1. **Value of information.** Say which room an extra sensor would teach the most about, by expected posterior contraction of exposure.
2. **Windows and HVAC.** Add a central-air fan with a MERV-13 filter as a whole-house CADR, and schedule when to open windows once outdoor air clears.
3. **Live mode.** Run the filter on streaming readings and tell people when to close doors or switch speeds, using a forecast of outdoor smoke.

## References

* Allen R. et al. (2003). Use of real-time light scattering data to estimate the contribution of infiltrated and indoor-generated particles to indoor air. *Environ. Sci. Technol.* 37:3484.
* Andrieu C., Thoms J. (2008). A tutorial on adaptive MCMC. *Stat. Comput.* 18:343.
* Barkjohn K., Gantt B., Clements A. (2021). Development and application of a United States-wide correction for PM2.5 data collected with the PurpleAir sensor. *Atmos. Meas. Tech.* 14:4617.
* Barkjohn K. et al. (2022). Correction and accuracy of PurpleAir PM2.5 measurements for extreme wildfire smoke. *Sensors* 22:9669.
* Chen C., Zhao B. (2011). Review of relationship between indoor and outdoor particles. *Atmos. Environ.* 45:275.
* Durbin J., Koopman S. J. (2012). *Time Series Analysis by State Space Methods*, 2nd ed.
* Gelman A. et al. (2013). *Bayesian Data Analysis*, 3rd ed.
* Haario H., Saksman E., Tamminen J. (2001). An adaptive Metropolis algorithm. *Bernoulli* 7:223.
* Harvey A. (1989). *Forecasting, Structural Time Series Models and the Kalman Filter*.
* Higham N. (2005). The scaling and squaring method for the matrix exponential revisited. *SIAM J. Matrix Anal. Appl.* 26:1179.
* Kleywegt A., Shapiro A., Homem-de-Mello T. (2002). The sample average approximation method for stochastic discrete optimization. *SIAM J. Optim.* 12:479.
* Murray D., Burmaster D. (1995). Residential air exchange rates in the United States. *Risk Anal.* 15:459.
* Nazaroff W. (2004). Indoor particle dynamics. *Indoor Air* 14 (s7):175.
* Nocedal J., Wright S. (2006). *Numerical Optimization*, 2nd ed.
* Riley W. et al. (2002). Indoor particulate matter of outdoor origin. *Atmos. Environ.* 36:57.
* Schad D., Betancourt M., Vasishth S. (2021). Toward a principled Bayesian workflow in cognitive science. *Psychol. Methods* 26:103.
* Smith H. (1995). *Monotone Dynamical Systems*. AMS.
* Talts S. et al. (2018). Validating Bayesian inference algorithms with simulation-based calibration. arXiv:1804.06788.
* Tierney L., Kadane J. (1986). Accurate approximations for posterior moments and marginal densities. *JASA* 81:82.
* US EPA (2018). *Guide to Air Cleaners in the Home*, 2nd ed.
* US EPA (2024). PM2.5 AQI breakpoints, 40 CFR Part 58 Appendix G.
* Van Loan C. (1978). Computing integrals involving the matrix exponential. *IEEE Trans. Autom. Control* 23:395.
* World Health Organization (2021). *WHO Global Air Quality Guidelines*.
