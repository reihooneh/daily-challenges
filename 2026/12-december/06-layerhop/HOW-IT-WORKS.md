# How Layerhop works

Layerhop answers one question a balloon pilot asks every morning: *the wind is different at every
height, so which heights should I fly, and when, to land on the target?* It splits the question
into four smaller ones, each with its own technique:

| Question | Technique |
|---|---|
| What is the wind at a height and time nobody measured? | Gaussian-process regression |
| What does the balloon do when the pilot asks for a height? | Thermodynamic model, RK4 |
| Which sequence of heights lands on the target? | MPPI, plus two-fidelity defect correction |
| How sure can we be? | Monte Carlo over posterior wind fields, checked by an exact formula |

## Architecture

```mermaid
flowchart LR
    F[flight file] --> P[parse.lua<br/>strict, bounded]
    P --> W[wind.lua<br/>GP fit: grid + Nelder-Mead]
    P --> A[atmos.lua<br/>standard atmosphere]
    A --> B[balloon.lua<br/>thermal model + pilot, RK4]
    W --> G[gridded posterior<br/>mean field + Cholesky of covariance]
    G --> S[steer.lua<br/>fast surrogate, MPPI, brute force, hull]
    B --> S
    S --> C[cli.lua<br/>two-fidelity correction]
    B --> C
    G --> M[spread.lua<br/>Monte Carlo + exact Gaussian]
    S --> M
    C --> R[render.lua<br/>tables, text map, profile]
    M --> R
    C --> V[svg.lua<br/>flight sheet]
    M --> V
```

## File tour

| File | Lines | What it does |
|---|---|---|
| `layerhop.lua` | 10 | Entry point: sets the module path from the script's folder and calls `cli.main` |
| `layerhop/parse.lua` | ~280 | Flight-file grammar, strict numbers, plan strings, safe output names, size-capped file reading |
| `layerhop/linalg.lua` | ~170 | Cholesky (with jitter), triangular solves, Gaussian elimination for tests, 2x2 eigen, splitmix64 RNG |
| `layerhop/atmos.lua` | ~40 | ICAO standard troposphere shifted to the day's temperature and QNH |
| `layerhop/wind.lua` | ~350 | GP kernel, marginal likelihood, Nelder-Mead, prediction, gridded posterior and sampling |
| `layerhop/balloon.lua` | ~220 | Envelope physics, RK4, the pilot controller, equilibrium, ceiling, hover cost, full flight |
| `layerhop/steer.lua` | ~300 | Fast surrogate, cost, best single height, MPPI, brute force, convex hull, reachable set |
| `layerhop/spread.lua` | ~130 | Monte Carlo landing spread, statistics, Wilson interval, exact Gaussian variance |
| `layerhop/render.lua` | ~235 | Text map (track as height digits, density shading, ellipse, hull), profile chart, tables |
| `layerhop/svg.lua` | ~165 | SVG flight sheet: map, height profile, wind by height; escapes all text |
| `layerhop/cli.lua` | ~570 | Commands, options, the two-fidelity correction, benchmark |
| `test/test_layerhop.lua` | ~540 | 40 tests: exact solutions, brute force, statistics, hostile input |

## Key ideas

### 1. The wind: a Gaussian process over height and time

Wind reports arrive as "at minute *t*, at height *h*, the wind came from *d* degrees at *s* m/s".
Each is turned into east and north components (*u*, *v*). Each component is modelled as a smooth
random function of (*h*, *t*) whose covariance is

k((h, t), (h', t')) = σ² · m(r),  r = √(((h − h')/ℓh)² + ((t − t')/ℓt)²),
m(r) = (1 + √5 r + 5r²/3) e^(−√5 r)  (Matérn 5/2)

Matérn 5/2 is twice differentiable, so the wind changes smoothly with height but not unrealistically
so (the squared-exponential kernel is infinitely smooth and tends to over-trust extrapolation).

Given reports **y** with noise σn, the posterior mean and variance at a new point are
(Rasmussen & Williams 2006, eq. 2.25-2.26)

μ* = m + k*ᵀ (K + σn² I)⁻¹ (**y** − m),  σ*² = k** − k*ᵀ (K + σn² I)⁻¹ k*

computed with one Cholesky factor L of K + σn² I. Because *u* and *v* share inputs and
hyperparameters, they share L, so the work is done once.

**Learning σ, ℓh and ℓt.** The log marginal likelihood (eq. 5.8),

log p(**y**) = −½ **y**ᵀ α − Σ log Lᵢᵢ − (n/2) log 2π,

balances fit against complexity. It is often multi-modal, so Layerhop scores a 48-point grid and
then polishes the best point with Nelder-Mead (1965) in log space, inside bounds.

**Leave-one-out without refitting.** The error you would make predicting report *i* from all the
others is rᵢ = αᵢ / [K⁻¹]ᵢᵢ (eq. 5.12). `winds` reports this as an honest accuracy figure next to
the error of a single mean wind.

**Whole wind fields.** For Monte Carlo we need wind fields, not single values. The posterior on a
height-time grid (up to 520 nodes) is a multivariate normal with mean **μ** and covariance
S = K** − Vᵀ V, V = L⁻¹ K*. With S = Lₚ Lₚᵀ, a draw is **μ** + Lₚ **z**, z ~ N(0, I). Errors in a
draw are correlated, so a layer that is faster than forecast stays faster for the whole flight, the
way real forecast errors behave. Bilinear interpolation turns grid values into wind anywhere.

### 2. The balloon: buoyancy and a heat balance

A hot-air balloon is a fixed volume V of air, open at the bottom, so the inside is at outside
pressure *p*. With ideal-gas densities ρ = p/(R T):

- **Lift:** F = (ρair − ρin) V g − M g − ½ ρair Cd A w|w|
- **Motion:** (M + m_in + ½ ρair V) dw/dt = F. The last term is the *added mass*: to accelerate
  the balloon you also have to push the surrounding air out of the way (½ for a sphere).
- **Heat:** m_in cp dTi/dt = η P·duty − U S (Ti − Ta) + (adiabatic term) − (vent). Because the
  volume is open, heating does not raise the pressure; it pushes air out of the mouth, and the
  energy goes into warming what stays.
- **Adiabatic cooling:** rising, the pressure falls and the inside air expands and cools at the dry
  adiabatic rate (9.8 K/km), faster than the standard atmosphere cools (6.5 K/km). That difference
  is why a balloon is stable in height and why the burner works harder on a climb.

**The ceiling.** Level flight needs ρin = ρair − M/V, so Ti = p/(R ρin). This rises with height,
and the fabric has a temperature limit (about 120 C); the height where they meet is found by
bisection. `ceiling` also gives the burner power to hold each height, U S (Ti − Ta)/η, and the
propane it costs.

**The pilot.** A real pilot pulses the burner; Layerhop models the average duty. The controller
asks for a climb rate proportional to the height error (time constant 40 s, capped by the
balloon's climb and sink limits), works out the envelope temperature that gives that climb, and
sets the burner to close the temperature gap in 25 s, cancelling the adiabatic term and the fabric
loss (feedback linearisation). Too hot, it opens the parachute vent.

**RK4.** The state (z, w, Ti, x, y, fuel) is advanced with classic fourth-order Runge-Kutta at
1 s. With the burner off at a fixed height, the heat balance reduces to dT/dt = −k T (T − Ta),
which has the exact solution T(t) = Ta / (1 − c e^(−k Ta t)); the test suite checks RK4 against it
to one part in a million.

### 3. Planning: MPPI on a fast surrogate

A plan is one target height per segment (e.g. 12 segments of 5 minutes). The full model takes
40 ms a flight, too slow to try thousands. The **surrogate** keeps only what matters for drift:
height relaxes toward the set-point with the pilot's 40 s time constant and rate limits, and the
balloon moves with the wind at its height. One surrogate flight costs 0.17 ms.

**MPPI** (Williams, Aldrich & Theodorou 2017; Williams et al. 2016) is a sampling optimiser from
stochastic optimal control. Each iteration:

1. draw N perturbed plans uᵢ = clamp(U + εᵢ), with εᵢ an AR(1) sequence (ε_k = ρ ε_(k−1) + √(1−ρ²) σ n_k),
   so neighbouring segments move together and samples explore whole manoeuvres, not saw-teeth;
2. score each by cost Sᵢ = miss distance + fuel weight × metres climbed + avoid-zone penalties;
3. weight wᵢ = exp(−(Sᵢ − S_min)/λ) and move U to Σ wᵢ uᵢ / Σ wᵢ;
4. shrink σ.

λ is set each iteration from the spread of costs, which keeps the weights informative. Clamping
every sample before it is scored ("projection") keeps every plan inside the floor and ceiling.
MPPI needs no gradient, which matters: the cost has kinks (closest approach, landing in a zone).
It starts from the best single height, found by scanning.

**Robust planning** (`--robust N`) scores each plan on the mean wind plus N − 1 posterior draws and
minimises the average, preferring plans whose result does not hinge on one uncertain layer.

**Two-fidelity defect correction.** The surrogate's landing is off by a small, smooth amount (the
thermal lag on every climb). Rather than plan with the slow model, Layerhop flies the surrogate's
plan once with the full model, measures the offset, aims the surrogate at target − offset, re-plans
warm from the current plan, and repeats three times: a fixed-point iteration in the spirit of
defect correction (Böhmer, Hemker & Stetter 1984) and multi-fidelity optimisation (Peherstorfer,
Willcox & Gunzburger 2018). On the example it takes the full-model miss from 177 m to 13 m with
four full flights.

**Reference.** `steer.brute` tries every combination of 60 heights for 2 segments (3,600 plans).
The test requires MPPI to match or beat it; in the benchmark MPPI wins outright because its
heights are continuous.

**Reachable set.** `reach` flies every single height plus random two-layer plans (bang-bang plans
reach the extremes) and wraps the landings in a convex hull with Andrew's monotone chain (1979).
The real set can be non-convex, so the tool says so rather than promising a target inside the hull.

### 4. Uncertainty: Monte Carlo, checked exactly

`spread` flies the plan through hundreds of posterior wind fields and reports the landing cloud:
mean, covariance, the 95% ellipse (eigenvectors of the 2x2 covariance, scaled by √(−2 ln 0.05)),
the chance of scoring with a Wilson score interval (Wilson 1927; better than ±1.96√(p(1−p)/n) when
p is near 0), the chance of landing in a zone, and which field is nearest.

**The exact check.** In the surrogate, the heights flown do not depend on the wind, and position
is a sum of interpolated winds. So the landing point is a *linear* function of the gridded wind:
x = Σ wₖ Uₖ, y = Σ wₖ Vₖ, with weights from the bilinear interpolation × time step. A linear
function of a Gaussian is Gaussian, with variance **w**ᵀ S **w**. The test suite requires the Monte
Carlo variance to match it (within the sampling error of 800 draws), and `spread` prints both.

## Lua features used, simply

- **Modules are tables.** Each file returns a table of functions; `require("layerhop.wind")` finds
  `layerhop/wind.lua` through `package.path`, which the entry point builds from its own folder.
- **Metatables as classes.** `setmetatable(obj, Field)` with `Field.__index = Field` gives wind
  fields a method `field:at(h, t)`; the atmosphere and RNG work the same way.
- **64-bit integers and bit operators.** Lua 5.4 integers wrap on overflow and have `~`, `>>`, so
  splitmix64 is four lines and every run is reproducible on every platform.
- **Errors as values.** The parser raises a table `{parse = true, msg = ...}`; `cli.main` catches
  it with `pcall` and prints one clean line, while real bugs still show as internal errors.
- **Closures.** MPPI and the GP fit take the cost function as a closure, so the optimisers never
  know about balloons.
- **A strict global table in tests.** The test file puts a metatable on `_G` that raises on any read
  or write of an undeclared global, catching typos `luacheck` could miss at run time.

## Trade-offs

- **Average burner duty instead of blasts.** Real burners are on or off; modelling the average
  keeps the ODE smooth for RK4 and changes the track by metres, not hundreds of metres.
- **Constant-mean GP, separate u and v.** Simple and fast; it ignores that speed and direction are
  linked (a coregionalised or divergence-free kernel would capture that).
- **Surrogate for search, full model for checking.** Thousands of plans in a second, at the price
  of a small model error that the defect correction removes.
- **A grid for the posterior.** Sampling whole fields needs a finite grid; 520 nodes keep the
  Cholesky under half a second in pure Lua, at the cost of interpolating between nodes.
- **Open-loop plans.** The Monte Carlo flies the same plan through every wind field. Real pilots
  re-plan as they see their drift, so the spread is a pessimistic bound on a good pilot.

## Interview questions

**Q: Why a Gaussian process for the wind rather than interpolating between reports?**
A: Interpolation gives a value with no idea how wrong it is. The GP gives a mean and a variance
everywhere, learns how quickly the wind changes with height and time from the data itself, and its
posterior can be sampled as whole correlated fields, which is exactly what the uncertainty layer
needs.

**Q: Why is the landing spread so large when the wind uncertainty is only half a metre per second?**
A: Because the error is correlated in time. Half a metre per second held for an hour is 1.8 km. If
errors were independent minute to minute they would average out; the GP's long time scale says
they do not, and the exact formula **w**ᵀ S **w** shows how the correlation adds up.

**Q: Why MPPI instead of gradient descent or dynamic programming?**
A: The cost is non-smooth (closest approach, zone penalties, clamped heights), so gradients are
unreliable. Dynamic programming over (position, height, time) would need a 4-D grid. MPPI only
needs to evaluate rollouts, parallelises trivially and handles any cost.

**Q: How do you know the planner is any good?**
A: Against a brute-force search on a two-segment problem it matches or beats the best of 3,600
plans with five times fewer evaluations, and on the example it turns a 9 km miss (best single
height) into 13 m with the full model.

**Q: What does the added-mass term do, and what happens without it?**
A: Accelerating the balloon also accelerates air around it. Without the term the balloon responds
to the burner unrealistically fast, the pilot model would be tuned to a balloon that doesn't exist,
and the surrogate's 40 s time constant would be wrong.

## Extension ideas

1. **Closed-loop re-planning in the Monte Carlo.** At each segment the simulated pilot observes its
   own drift (a new wind report at its height), updates the GP, and re-runs MPPI. The difference
   between open- and closed-loop spread is the value of watching your drift.
2. **Terrain and airspace.** A height map for minimum heights above ground and no-fly volumes as
   extra costs; the hull would become a real (non-convex) reachable set by tracking landings on a
   grid.
3. **Live data.** Read pibal theodolite angles or GPS tracks of other balloons (IGC files) directly,
   turning each track segment into a wind report with its own noise.

## References

- C. E. Rasmussen and C. K. I. Williams, *Gaussian Processes for Machine Learning*, MIT Press, 2006
  (ch. 2 and 5).
- G. Williams, A. Aldrich and E. A. Theodorou, "Model Predictive Path Integral Control: From Theory
  to Parallel Computation", *J. Guidance, Control, and Dynamics* 40(2), 2017.
- G. Williams, P. Drews, B. Goldfain, J. M. Rehg and E. A. Theodorou, "Aggressive driving with model
  predictive path integral control", ICRA 2016.
- L. A. Carlson and W. J. Horn, "New thermal and trajectory model for high-altitude balloons",
  *Journal of Aircraft* 20(6), 1983.
- ICAO, *Manual of the ICAO Standard Atmosphere*, Doc 7488.
- J. A. Nelder and R. Mead, "A simplex method for function minimization", *Computer Journal* 7, 1965.
- A. M. Andrew, "Another efficient algorithm for convex hulls in two dimensions", *Information
  Processing Letters* 9(5), 1979.
- E. B. Wilson, "Probable inference, the law of succession, and statistical inference", *JASA* 22, 1927.
- K. Böhmer, P. Hemker and H. J. Stetter, "The defect correction approach", *Computing Suppl.* 5, 1984.
- B. Peherstorfer, K. Willcox and M. Gunzburger, "Survey of multifidelity methods in uncertainty
  propagation, inference, and optimization", *SIAM Review* 60(3), 2018.
