# How Wortcast works

Wortcast has four layers. A **model** says how yeast turns wort into beer. A **filter** reads a noisy hydrometer log to find where this batch really is. **Monte Carlo** turns that uncertainty into a forecast. A **constrained optimiser** chooses the temperatures. Each layer is checked against an independent reference in the tests.

## Architecture

```mermaid
flowchart LR
    subgraph Input["Input layer (io.cpp)"]
        R[recipe key = value] --> V[strict parsing,<br/>bounds, file safety]
        L[Tilt / hydrometer /<br/>refractometer log] --> V
        C[calibration pairs] --> V
    end
    subgraph Engine["Core engine (model.cpp)"]
        M[11-state kinetics<br/>Arrhenius rates] --> I[RK4 integrator]
        B[Balling / ASBC /<br/>Terrill conversions]
    end
    subgraph Inference["Inference (ukf.cpp, analysis.cpp)"]
        U[Unscented Kalman filter<br/>+ χ² spike gate] --> S[Unscented RTS smoother]
        P[Bootstrap particle filter<br/>reference]
        F[Monte Carlo forecast<br/>over the posterior]
        K[PRESS-selected<br/>hydrometer calibration]
    end
    subgraph Optimise["Planning (plan.cpp)"]
        Q[Cubature scenarios] --> A[Augmented Lagrangian]
        A --> G[Spectral projected gradient]
        G --> X[Compass-search polish]
        BF[Brute-force grid<br/>reference]
    end
    subgraph Out["Output (chart.cpp, main.cpp)"]
        FC[Fan charts] --- TB[Tables]
        CH[Chamber setpoints<br/>energy balance] --- CSV[Controller profile CSV]
    end
    V --> U
    V --> K
    I --> U
    I --> F
    S --> FC
    U --> F --> FC
    U --> Q
    I --> A
    X --> CH --> CSV
```

## File tour

| File | What lives there |
|---|---|
| `src/linalg.hpp` | A tiny dense matrix type, Cholesky with automatic jitter, solves and SPD inverse |
| `src/model.hpp/.cpp` | The state vector, kinetic rates, RK4, gravity conversions (ASBC, Balling, Terrill), the readiness test |
| `src/ukf.hpp/.cpp` | Unscented transform weights and sigma points, UKF predict/update with gating, the unscented RTS smoother, the bootstrap particle filter |
| `src/io.hpp/.cpp` | All parsing and file access, with limits |
| `src/analysis.hpp/.cpp` | `track`, `forecast`, `calibrate`, `chamber_plan`, the synthetic log generator |
| `src/plan.hpp/.cpp` | Block profiles, posterior scenarios, plan evaluation, the AL + SPG optimiser, compass polish, brute force |
| `src/chart.hpp/.cpp` | A character canvas for fan charts and line charts |
| `src/main.cpp` | The command line and `bench` |
| `tests/test_main.cpp` | 20 test groups: exact solutions, reference methods, coverage, hostile input |
| `tests/cli.sh` | End-to-end runs of each command, plus refusals of bad input |

## Key concepts, simply

**Gravity.** Sugar makes wort denser than water. A hydrometer floating in it reads *specific gravity* (1.052 = 5.2 % denser). As yeast eats sugar the gravity falls. Alcohol is lighter than water, so a hydrometer in beer reads *apparent* gravity, which is lower than the true leftover extract. Brewers convert with **Balling's relation**: real extract = 0.1808 × original + 0.8192 × apparent (all in degrees Plato). Wortcast's model tracks real sugar and dextrins in g/L and converts to what a hydrometer would show.

**The model (11 states).** It is in the spirit of de Andrés-Toro et al. (1998) and Gee & Ramirez (1994):

- Yeast has three pools: lag-phase (just pitched), active, and settled. Lag yeast wakes at rate μ_L. Active yeast grows (Monod in sugar, capped by a biomass ceiling that stands for oxygen running out) and settles as the sugar runs low.
- Sugar is eaten at `q · S/(K_s+S) / (1 + E/K_i)` per gram of active yeast. Ethanol slows uptake down. Settled yeast still works a little (15 %).
- Ethanol is `0.46 ×` the sugar eaten. Dextrins are never fermented, and they set the final gravity.
- **Diacetyl** (buttery) comes in two steps. Growing yeast leaks α-acetolactate. That turns into diacetyl *by itself*, with no enzyme, at a strongly temperature-dependent rate (activation energy 90 kJ/mol). Yeast then reduces diacetyl. Brewers measure the two together as "total VDK", which is why a cold beer can taste clean today and buttery next week.
- **Ethyl acetate** (an ester) is made in proportion to sugar eaten, more so when warm (+10 % per °C).
- Every rate follows **Arrhenius**: `k(T) = k20 · exp(Ea/R · (1/293.15 − 1/T))`.
- Two extra states are things the filter learns: **log-vigour** multiplies the yeast's rates (pitch health, nutrients, strain), and **bias** is the hydrometer's offset.

The parameters are reasonable defaults, not fitted to a named strain. The filter adjusts the vigour and attenuation of the batch in front of it.

**The unscented Kalman filter.** A Kalman filter keeps a mean and covariance and alternates *predict* (run the model forward, so uncertainty grows) with *update* (a reading arrives, so uncertainty shrinks toward it). The model here is nonlinear, so Wortcast uses the **unscented transform** (Julier & Uhlmann 1997; Wan & van der Merwe 2000). It picks 2n "sigma points" that have exactly the current mean and covariance, pushes each through the real model, and measures the mean and covariance of what comes out. No Jacobians are needed. The weights are α = 1, β = 0, κ = 0, the **spherical-radial cubature rule** of Arasaratnam & Haykin (2009): 22 points, all with equal positive weight. That matters because concentrations are clipped at zero, and negative weights would then bias the mean.

**Spike gating.** Floating hydrometers jump when CO₂ bubbles or krausen lift them. For each reading the filter predicts the reading and its variance, and computes the **normalised innovation squared**, NIS = (z − ẑ)² / S. If the noise model is right, NIS follows χ² with 1 degree of freedom, so a value above 10.83 happens one time in 1,000 by chance. Those readings are rejected and listed (Bar-Shalom, Li & Kirubarajan 2001). The mean NIS over accepted readings is reported as a self-check: about 1 means the filter is honest about its noise.

**The smoother.** The filter only knows the past. The **unscented Rauch–Tung–Striebel smoother** (Särkkä 2008) runs backwards and lets later readings sharpen earlier estimates. Its gain is G = C·P⁻¹, where C is the cross-covariance between consecutive states that the predict step already computed. That is the clean line in the `track` chart.

**The particle filter reference.** A bootstrap particle filter (Gordon, Salmond & Smith 1993) represents the posterior with 3,000–4,000 samples, weights them by likelihood and resamples (systematic resampling when the effective sample size drops below half). It makes no Gaussian assumption, so it is slow but asymptotically exact, which makes it the right reference for checking the UKF.

**Forecasting.** Wortcast draws 400 states from the final posterior (via its Cholesky factor), runs each forward under the planned temperatures, and reads off quantiles hour by hour. The 5/25/50/75/95 % bands are the fan chart. Days-to-ready and P(ready by deadline) are counted directly.

**Planning, as a chance-constrained problem.** The decision is a beer setpoint T₁..T_N for each block. Between blocks the beer ramps at a limited rate. Uncertainty enters through **10 cubature scenarios** of the posterior over pitch, live yeast, sugar, dextrins and vigour. Each scenario is simulated, stopping as soon as it is ready. The weighted mean and sd give:

```
minimise    E[days to ready] + 1·sd[days to ready]
subject to  E[ester] + 1.645·sd[ester] ≤ ester_max      (≈ 95 % one-sided)
            |T_{i+1} − T_i| ≤ max_step                    (don't shock the yeast)
            temp_min ≤ T_i ≤ temp_max
```

- **Augmented Lagrangian** (Powell–Hestenes–Rockafellar; Nocedal & Wright ch. 17) folds the inequalities into the objective as `(max(0, λ + μg)² − λ²)/(2μ)`, updates the multipliers λ, and raises μ when violation stalls.
- **Spectral projected gradient** (Birgin, Martínez & Raydan 2000) minimises each subproblem on the temperature box. It steps along the projected gradient with Barzilai–Borwein step lengths and uses a non-monotone line search (Grippo, Lampariello & Lucidi 1986). Gradients are central differences of 0.05 °C.
- **Compass search** (Kolda, Lewis & Torczon 2003) then polishes on the true constrained problem with steps of 1 → 1/16 °C. Readiness has kinks where the binding condition switches from "sugar gone" to "diacetyl clean", and gradient methods stall on kinks.
- Four starts are tried (flat, cool, rising ramp, and the cool-then-warm shape of a classic diacetyl rest), and the best feasible result wins.
- `--check` enumerates every whole-degree plan as the reference.

**The chamber.** An energy balance for the beer gives m·c·dT_b/dt = Q_yeast + UA·(T_chamber − T_b). Solving for T_chamber gives the air setpoint that holds the beer on profile. Q_yeast is 590 J per gram of sugar times the uptake rate. Twenty litres at high krausen gives off a few watts, enough to sit 2–4 °C above a fridge's air.

**Calibration with PRESS.** Wortcast fits truth = c₀ + c₁p + c₂p² (p = reading in gravity points) by least squares. To choose the degree honestly it uses the leave-one-out error. That needs no refitting, because for linear smoothers the leave-one-out residual is eᵢ/(1 − hᵢᵢ), where hᵢᵢ is the diagonal of the hat matrix X(XᵀX)⁻¹Xᵀ (Allen 1974). The tests confirm it equals real refitting.

**C++ features used.** Value-semantic `std::vector` matrices; `std::function` closures for "the model over this interval" (the UKF, particle filter and planner all take the same transition type); `enum` indices for readable state access; `std::filesystem::symlink_status` for file safety; `<random>` engines with fixed seeds, so every output is reproducible; RAII everywhere, so there is no manual memory management.

## Trade-offs

- **UKF rather than a particle filter in production.** About 200× faster and deterministic. The test shows it stays within one particle-filter sd, but a strongly multi-modal posterior (for example, "has it even started?" in the first hours) would be better served by particles.
- **Clipping at zero.** It is simple and keeps the physics sane, but it slightly biases sigma points near zero. A log-transformed state would avoid that, at the cost of trouble when sugar really reaches zero.
- **Block profiles.** They are what a home controller can run. A finer control parameterisation would find a slightly better profile, but it would be harder to follow and harder to check by brute force.
- **Finite-difference gradients.** They are cheap with 4 decisions and robust to the kinks. Adjoint sensitivities would be needed for dozens of blocks.
- **Illustrative kinetics.** These make the shape of the trade-offs right (warm is fast but estery, diacetyl cleans up faster when warm), but the absolute numbers are not strain-specific. That is why the filter learns vigour and attenuation.

## Interview questions

1. **Why the cubature rule instead of the "classic" UKF weights?** With n = 11, the usual α = 10⁻³ gives a hugely negative centre weight. When states are clipped at zero, the mean then becomes a big cancellation of large numbers and can go wrong or even negative. Cubature weights are all 1/2n and positive. The trade-off is sigma points spread at √n·σ, which is fine here.
2. **How do you know the filter's error bars are honest?** Three ways. Mean NIS near 1 on real data. Coverage: the 95 % vigour interval contains the truth in at least 19 of 24 simulated batches. Agreement in mean and spread with a particle filter that makes no Gaussian assumption.
3. **Why doesn't a rejected reading change the state at all?** A gated reading is treated as having infinite variance. It is the conservative choice for spikes that are almost always upward and physical (bubbles), not information. A Student-t likelihood that down-weights rather than rejects would be the smooth alternative.
4. **What makes the ester constraint a chance constraint, and why 1.645?** The posterior gives a distribution of esters for any plan. Asking that mean + 1.645 sd stays under the limit is the one-sided 95 % normal bound. The unscented scenarios give the mean and sd to second order without sampling noise, so the optimiser sees a smooth, deterministic function.
5. **Why add compass search after a gradient method?** Days-to-ready is the later of two crossing times, so it is a maximum of two smooth functions and has a kink where they swap. SPG converges to the kink but can stop short. Direct search on the true problem only accepts feasible improvements, so it can only make the answer better. In the benchmark the final plan beats the whole-degree grid.

## Extension ideas

1. **Learn the kinetic parameters across batches.** Treat each batch's vigour as drawn from a strain-level distribution and fit the shared rates by maximising the summed UKF marginal likelihood (a hierarchical, empirical-Bayes model). Then forecasts start sharp on day zero.
2. **Closed-loop control.** Re-run `track` → `plan` every few hours as model-predictive control, and push the setpoint to a BrewPi/Fermentrack-style controller over its local API.
3. **More flavours.** Add higher alcohols (fusels) and acetaldehyde from Gee & Ramirez (1994), and let the brewer trade them off on a Pareto front instead of one ester limit (compare Rodman & Gerogiorgis 2016).

## References

- Julier, S. J. & Uhlmann, J. K. (1997). A new extension of the Kalman filter to nonlinear systems. *Proc. SPIE* 3068.
- Wan, E. A. & van der Merwe, R. (2000). The unscented Kalman filter for nonlinear estimation. *IEEE AS-SPCC*.
- Arasaratnam, I. & Haykin, S. (2009). Cubature Kalman filters. *IEEE Trans. Automatic Control* 54(6).
- Särkkä, S. (2008). Unscented Rauch–Tung–Striebel smoother. *IEEE Trans. Automatic Control* 53(3).
- Gordon, N., Salmond, D. & Smith, A. (1993). Novel approach to nonlinear/non-Gaussian Bayesian state estimation. *IEE Proc. F* 140(2).
- Bar-Shalom, Y., Li, X. R. & Kirubarajan, T. (2001). *Estimation with Applications to Tracking and Navigation*. Wiley.
- de Andrés-Toro, B. et al. (1998). A kinetic model for beer production under industrial operational conditions. *Mathematics and Computers in Simulation* 48.
- Gee, D. A. & Ramirez, W. F. (1994). A flavour model for beer fermentation. *J. Institute of Brewing* 100.
- Rodman, A. D. & Gerogiorgis, D. I. (2016). Multi-objective process optimisation of beer fermentation via dynamic simulation. *Food and Bioproducts Processing* 100.
- Birgin, E. G., Martínez, J. M. & Raydan, M. (2000). Nonmonotone spectral projected gradient methods on convex sets. *SIAM J. Optimization* 10(4).
- Grippo, L., Lampariello, F. & Lucidi, S. (1986). A nonmonotone line search technique for Newton's method. *SIAM J. Numerical Analysis* 23(4).
- Kolda, T. G., Lewis, R. M. & Torczon, V. (2003). Optimization by direct search. *SIAM Review* 45(3).
- Nocedal, J. & Wright, S. J. (2006). *Numerical Optimization*, 2nd ed., ch. 17. Springer.
- Allen, D. M. (1974). The relationship between variable selection and data augmentation and a method for prediction (PRESS). *Technometrics* 16(1).
- Terrill, S. (2011). Refractometer final-gravity correction (cubic fit to measured beers), widely used in brewing calculators.
