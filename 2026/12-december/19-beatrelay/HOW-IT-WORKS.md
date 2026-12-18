# How Beatrelay works

Beatrelay turns a volunteer responder scheme's alert log into a plan. It does this in three layers:

1. **Learn** how volunteers and ambulances behave, with honest uncertainty.
2. **Simulate** what any alerting rule would do to survival, on thousands of random arrests that share their random numbers.
3. **Optimise** each zone's rule under a limit on how often volunteers are alerted, and prove how close to the best possible plan the result is.

## Architecture

```mermaid
flowchart LR
  A[town.json<br>alerts.csv] --> V[validate.js<br>safe reads, schema, CSV]
  V --> N[network.js<br>CSR graph, Dijkstra]
  V --> I[inference.js<br>Polya-Gamma Gibbs<br>censored Gibbs, NIG]
  PG[polyagamma.js<br>Devroye sampler] --> I
  LA[linalg.js<br>Cholesky draws] --> I
  I -->|posterior draws| O[outcome.js<br>worlds, Valenzuela survival<br>common random numbers]
  N --> O
  O -->|policy table| P[optimise.js<br>Lagrangian relaxation<br>certificate, recruitment]
  P --> R[report.js<br>tables, text map<br>Claymorphism page]
  S[synth.js / study.js<br>known-truth towns] --> V
  S --> P
  C[cli.js] --> V & I & P & R
```

## File tour

| file | what it holds |
|---|---|
| `src/rng.js` | Seedable xoshiro128** streams. Normal, gamma (Marsaglia–Tsang), Poisson and truncated normal (Robert 1995) draws. log Φ computed in log space |
| `src/polyagamma.js` | Devroye's exact sampler for Pólya-Gamma PG(1, z) and its closed-form moments |
| `src/linalg.js` | Cholesky factorisation, solves, and Gaussian draws from a precision matrix |
| `src/validate.js` | File-size and type checks, a prototype-safe JSON parse, scenario schema, the RFC 4180 CSV reader and alert-log rules |
| `src/network.js` | Street graph in compressed sparse rows, Dijkstra with a binary heap, a bounded distance cache, and Floyd–Warshall for tests |
| `src/inference.js` | The three Bayesian models, split R-hat, ESS, the censoring-blind baseline and posterior predictive checks |
| `src/outcome.js` | One simulated arrest ("world"), how a policy plays out on it, the survival model, the policy grid and per-node coverage |
| `src/optimise.js` | Lagrangian plan with a dual bound, brute force, frontier, plan scoring, paired comparison and recruitment value |
| `src/synth.js` | Synthetic street-grid town and an alert history with known truth |
| `src/study.js` | The validation study (interval coverage; plan quality against oracle and baselines) |
| `src/report.js` | Terminal tables, Unicode bars, text map and the HTML page with its CSP hashes |
| `src/cli.js` | Subcommands, bounded option parsing and the shared `runAnalysis` pipeline |

## Key ideas, simply

**Censoring.** If a volunteer is still on the way when the ambulance arrives, all we know is that their trip would have taken *longer than* the ambulance's time. Throwing such rows away keeps only the fast trips, so volunteers look quicker than they are. Instead, Beatrelay treats each of these as "somewhere above this bound". In each sweep of the sampler it fills in a plausible value from the right tail of the current travel-time distribution, then updates the parameters as if the data were complete. Repeating this averages over all the possible values (Chib 1992).

**Pólya-Gamma augmentation.** Logistic regression has no conjugate prior, so Bayesian samplers usually need tuning (Metropolis steps). Polson, Scott and Windle (2013) showed a trick. Conditional on one extra random variable ω per row, drawn from a Pólya-Gamma distribution, the logistic likelihood becomes Gaussian in the coefficients. Each sweep then has two exact steps, and there is nothing to tune:

1. draw every ω ~ PG(1, xᵢᵀβ);
2. draw β from a Gaussian with precision Xᵀ Ω X + B⁻¹ and mean (Xᵀ Ω X + B⁻¹)⁻¹ (Xᵀ κ + B⁻¹ b), where κᵢ = yᵢ − ½.

The PG draws use Devroye's alternating-series rejection sampler, which is exact.

**Common random numbers.** A "world" fixes everything random about one arrest: where it happens, the hour, the ambulance time, which volunteers are around, each one's accept or decline coin, and their travel noise. Every policy is scored on the same worlds. Two policies' scores then differ only because the policies differ, so comparisons are far more precise than the scores themselves. The recruitment question ("10 more volunteers here?") reuses the same worlds by superposition: a separate pool of would-be recruits is drawn in every world, and is either counted or ignored.

**Lagrangian relaxation.** We want the most survivors subject to Σ_z w_z A_z(π_z)/V ≤ B. Put a price λ on each alert and the problem falls apart into one tiny choice per zone: maximise w_z(S_z − λA_z/V). Bisection on λ finds the price at which the plan just fits the budget. Weak duality, g(λ) = max_π L(π, λ) ≥ OPT for every λ ≥ 0, gives an upper bound, so the plan comes with a certificate of how far from optimal it can be. A greedy step then spends any budget left over.

**JavaScript features used.**
- ES modules.
- Typed arrays (`Float64Array`, `Int32Array`, `Uint32Array`) for the graph and samples.
- `Math.imul` and `>>> 0` for exact 32-bit integer arithmetic in the PRNG.
- `Object.freeze` for validated configuration.
- `Map` for the bounded LRU-style cache.
- The built-in `node:test` runner and `node:crypto` for the CSP hashes.

## The maths, with references

**Acceptance.** P(accept) = σ(β₀ + β₁·km + β₂·night), with prior β ~ N(0, 2.5² I) (weakly informative, after Gelman et al. 2008). The sampler is the Pólya-Gamma Gibbs sampler of Polson, Scott & Windle (2013, *JASA* 108:1339). The PG(1, z) sampler follows Devroye's method as set out in that paper and in Windle's BayesLogit.

**Travel.** log Tᵢ = α₀ + α₁ log(route kmᵢ) + σεᵢ. Stood-down volunteers are right-censored at the ambulance time. The Gibbs sweep has three steps:

1. Impute each censored zᵢ from N(xᵢᵀα, σ²) truncated below at log Tₐ, using Robert's (1995) exponential-proposal sampler.
2. Draw α from its Gaussian conditional.
3. Draw σ² from InvGamma(a₀ + n/2, b₀ + SSR/2).

This is the Tobit model of Chib (1992, *J. Econometrics* 51:79).

**Ambulances.** Each zone has a log-normal response time with a conjugate Normal-Inverse-Gamma prior. The prior mean and scale come from all zones (empirical Bayes), so a zone with few alerts borrows strength from the others. The update is the standard one (Gelman et al., *BDA3*, sec. 3.3).

**Convergence.** Split R-hat, and an effective sample size from Geyer's initial monotone sequence (Vehtari, Gelman, Simpson, Carpenter & Bürkner 2021, *Bayesian Analysis* 16:667). The model is checked with posterior predictive p-values (Gelman, Meng & Stern 1996).

**Survival.** P(survive to discharge) = 1/(1 + exp(−(0.260 − 0.106·CPR − 0.139·Defib))), with both times in minutes from collapse (Valenzuela et al. 1997, *Circulation* 96:3308). For each policy:

- **CPR time** = collapse-to-call delay + the earliest of: the ambulance, any volunteer's arrival, and dispatcher-assisted bystander CPR (with a set probability).
- **Shock time** = the earlier of the ambulance plus its set-up time, and any AED-fetching volunteer's arrival.

**Policies.** A policy is a pair:

- a radius r: alert everyone whose straight-line distance is ≤ r;
- a detour D: an accepting volunteer goes via the best open AED if d(v, AED) + d(AED, patient) − d(v, patient) ≤ D. The rule can also be "never".

AED opening hours, including overnight ones, are honoured.

**Shortest paths.** Dijkstra (1959) with a binary heap, O(E log V). It is checked against Floyd–Warshall (1962).

**Closed form for testing.** For volunteers forming a Poisson process of density λ, with acceptance p and constant pace c, the distance to the nearest acceptor satisfies P(D > d) = exp(−pλπd²). Expected survival is then ∫₀ʳ f(min(cd, T)) dF(d) + e^{−pλπr²} f(T), which the test integrates numerically and compares with the simulator.

**Optimisation.** Lagrangian relaxation for a multiple-choice knapsack (Everett 1963, *Operations Research* 11:399; Fisher 1981, *Management Science* 27:1). Sample-average approximation with common random numbers (Kleywegt, Shapiro & Homem-de-Mello 2002, *SIAM J. Optim.* 12:479). The chosen plan is re-scored on fresh worlds, because the plan chosen on one sample looks a little better on that sample than it really is (the "optimiser's curse").

## Trade-offs

- **Straight-line alerting, street-distance travel.** Real apps alert by GPS radius, so the radius is straight-line. Travel follows the streets. Using street distance for the radius would be easy, but it would not match how the apps work.
- **Volunteers at random nodes of their home zone.** This is simple and needs only counts per zone. It ignores commuting (people are at work by day). A day/night density per zone would be the next step.
- **A grid of policies, not continuous radii.** 36 policies per zone keep the knapsack exact and the frontier easy to read. Finer grids cost only linear time.
- **Gibbs rather than HMC.** Both conditionals are exact, so there is nothing to tune and nothing to diverge. The cost is one PG draw per row per sweep, which dominates the run time (about 12 s for 7,460 rows).
- **The 1997 survival model.** It is a published, transparent equation. Newer cohorts have higher baseline survival, so treat survival levels as comparative.

## Interview questions

1. **Why not just average the observed arrival times?** Arrivals after the ambulance are never observed, so the average only sees the fast trips. On the synthetic logs that makes volunteers look about 7 % faster. Treating those trips as censored and imputing them inside the sampler removes the bias. Part A's coverage table shows the intervals stay honest.
2. **What does the Pólya-Gamma trick buy over Metropolis?** Every conditional becomes an exact draw: a PG variable per row, then one Gaussian for β. There is no step size to tune, the chains mix in a few sweeps (R-hat ≤ 1.01, ESS in the thousands), and correctness can be checked against quadrature.
3. **How do you know the plan is near-optimal?** For any alert price λ ≥ 0, the relaxed problem's value g(λ) bounds the true optimum from above (weak duality). The smallest g found during bisection, minus the plan's value, is a certificate. In the example it is 0.076 survivors per 100 arrests, and brute force confirms the certificate on 61 test instances.
4. **Why common random numbers?** The decision depends on differences between policies of about 0.1 to 1 survivor per 100 arrests. Independent simulations would need far more arrests to resolve them. Scoring every policy on the same worlds cancels most of the noise.
5. **What would break the model?** Acceptance depending on things not in the log (for example a volunteer's own history), volunteers clustering at workplaces by day, or ambulance times that depend on the hour. The posterior predictive p-values are the first alarm. Each of these is a covariate away.

## Extension ideas

1. **Hierarchical volunteers.** Give each volunteer an acceptance random effect (it is still Pólya-Gamma conjugate). Then alert the *k* most likely acceptors, not everyone in a circle.
2. **Day and night maps.** Learn where volunteers are by hour from their accepted positions (a spatial Poisson process per time band) and plan separate day and night rules.
3. **Live burden control.** Turn the alert price λ into a feedback controller that raises or lowers radii as the month's alert count runs ahead of or behind budget. Each zone's rule is just an argmax at the current price.
