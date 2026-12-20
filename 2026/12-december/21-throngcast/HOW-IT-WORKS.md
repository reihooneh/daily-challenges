# How Throngcast works

## Architecture

```mermaid
flowchart LR
    V[venue file] --> P[Venue parser<br/>validation, caps]
    C[counts.csv] --> K[Counts parser]
    P --> M[Model<br/>pedestrian CTM]
    M --> E[Enkf<br/>state + parameters]
    K --> E
    E --> F[Forecast<br/>ensemble run-on]
    E --> MT[Meter<br/>scenario LP + back-off]
    MT --> S[Simplex]
    MT --> F
    E --> EG[Egress<br/>Dijkstra + SFPE flows]
    F --> SN[Sensors<br/>targeted observation]
    F --> R[Commands / Render<br/>text tables, risk strip]
    MT --> R
    EG --> R
    F --> H[HtmlReport<br/>Pixel Art, CSP]
    T[Twin<br/>hidden truth] --> VA[Validation<br/>RMSE, CRPS, Brier]
    E --> VA
```

The pipeline has five layers:

1. **Input and validation:** `Venue`, `Counts`, `SafeFiles`.
2. **Physical model:** `Diagram`, `Model`.
3. **Inference:** `Enkf`.
4. **Decision and analysis:** `Forecast`, `Meter` with `Simplex`, `Egress`, `Sensors`, `Stats`.
5. **Reporting:** `Commands`, `Render`, `HtmlReport`.

`Twin` and `Validation` close the loop by checking the whole chain against known truths.

## File tour

| File | What it does |
|---|---|
| `Venue.java` | Data model (zones, entrances, links and exits, sensors) and the line-based parser. Unique names, ranges for every number and hard caps. |
| `SafeFiles.java` | Regular-file-only reads with size caps and strict UTF-8; safe writes. |
| `Counts.java` | `time,sensor,value` reports grouped into batches that are assimilated together. |
| `Diagram.java` | Weidmann and SFPE fundamental diagrams, the CTM supply function and Fruin levels of service. |
| `Model.java` | The augmented state vector, prior draws, one CTM step, and the projection back to physical states. |
| `Rng.java` | Seeded streams: normals, Marsaglia–Tsang gammas, Dirichlet draws and Poisson counts. |
| `Enkf.java` | Stochastic EnKF analysis with inflation and a gross-error check; the assimilation run. |
| `Forecast.java` | Ensemble run-on: quantiles, exceedance probabilities, first crossing times and peaks. |
| `Meter.java` | The linear scenario model, lazy constraint generation, held-out validation and back-off. |
| `Simplex.java` | Dense tableau simplex (Dantzig, then Bland's rule) and a vertex-enumeration brute force for tests. |
| `Egress.java` | BFS reachability, Dijkstra routes, CTM evacuation with SFPE door flows, and per-exit loads. |
| `Sensors.java` | Ensemble-based targeting: exact variance reduction for every candidate subset. |
| `Stats.java` | Quantiles, CRPS, lnΓ, the incomplete beta function, Clopper–Pearson, binomial tails and the scenario-approach ε. |
| `Twin.java`, `Validation.java` | Identical-twin experiments and their scores. |
| `Commands.java`, `Render.java`, `HtmlReport.java`, `Main.java`, `Bench.java`, `Deadline.java` | Output, command line, timings and the wall-clock budget. |

## Key concepts, simply

- **Density and the limit.** A crowd is measured in people per m². At about 2 p/m² people can still walk freely. At 4 they are touching. Above 5–6, pressure passes from body to body and people can be crushed (Fruin 1993; Still 2014). The default limit is 4 p/m² (`limit` in the venue file).
- **Fundamental diagram.** Walking speed falls as density rises (Weidmann 1993): v(k) = 1.34·[1 − exp(−1.913·(1/k − 1/5.4))]. The flow through a metre of doorway, q = k·v(k), peaks at about 1.22 people per second at 1.75 p/m², then *falls*. A crowded room lets fewer people in, which is how jams spread backwards.
- **Cell transmission model** (Daganzo 1994). Each zone is a cell. In each 10-second step a doorway passes the *smaller* of what the upstream zone wants to send and what the downstream zone can receive. If too many people head for one zone, every inbound doorway is scaled down in proportion. People conserve exactly.
- **Ensemble.** We never know the exact crowd, so Throngcast keeps 300 versions of it ("members"). Each member has its own guess of how many people are coming, how long they stay and where they go. The spread of the members *is* the uncertainty.
- **Ensemble Kalman filter.** When a counter reports, members whose prediction was too high or too low are nudged towards the reading. The nudge is larger for quantities that, across the ensemble, move together with what the sensor sees. A gate counter therefore also corrects the arrival multiplier, and a doorway counter corrects the dwell time upstream.
- **Chance constraint.** "Keep P(any zone over 4 p/m²) ≤ 10 %." The scenario approach turns this into ordinary linear constraints, one set per sampled member.

### Java features used

- **Records** (`Zone`, `Link`, `Report`, `Result`) for immutable data with generated accessors.
- **Text blocks** (`"""`) for the usage text, CSS and the built-in example venue.
- **Switch expressions** with `->` in the parser and the CLI.
- **`SplittableRandom.split()`.** Each member gets an independent stream, so results do not depend on processing order, and the same seed gives the same output.
- **Package-private visibility.** The tests live in the same package without making anything `public`. The test runner is self-contained, so the project needs nothing but a JDK.
- **`-Xlint:all -Werror` and `javadoc -Xdoclint`** act as the linters: any warning fails the build.

## The maths

### Crowd model

The state of member m is x = (N, Q, C, ln θ, ln τ, ln β):

- N: people in each zone;
- Q: the queue at each gate;
- C: crossings since each counter last reported;
- θ: arrival multipliers;
- τ: dwell times;
- β: route weights.

In each step:

- Arrivals ~ Poisson(λ_g(t)·θ_g·Δ) join Q_g.
- A fraction 1 − e^(−Δ/τ_z) of zone z wants to move on and splits over its links by softmax(ln β).
- Link sending is min(want, w·q_max·Δ, w·supply(k_to)·Δ).
- Zone receiving is capped by the space left, (k_max·A − N).
- Gates send min(Q, metered rate·Δ, capacity·Δ·supply(k)/q_max).

The supply function is the CTM receiving function: q_max below critical density, then the congested branch of the Weidmann diagram (Hänseler et al. 2014).

### Inference

This is the stochastic EnKF of Evensen (1994) and Burgers, van Leeuwen and Evensen (1998), with the parameters kept in the state vector (state augmentation; Evensen 2009, ch. 7):

K = P_xy (P_yy + R)⁻¹, and for each member x_m ← x_m + K (y + ε_m − h(x_m)), with ε_m ~ N(0, R).

- **Observation error.** For counters, R = (sd·y)² + y, the relative error plus Poisson counting noise.
- **Inflation.** Parameter anomalies are inflated by 3 % before each analysis (Anderson and Anderson 1999).
- **Random walk.** Parameters also follow a slow random walk (0.04 per √(10 min)), so the filter can track drift.
- **Quality check.** A reading whose innovation exceeds 5 predicted standard deviations is rejected. This is the operational "background check" of numerical weather prediction.
- **Projection.** After each update the state is projected back to the physical set.

### Metering

Below jam conditions the model is linear: N(t+1) = A_s N(t) + B u(t). A_s is a *positive* matrix (stay-fractions on the diagonal, route fractions off it), so N_s(t) = base_s(t) + Σ_v R_s,v(t)·u_v with every R ≥ 0. The model is also time-invariant, so the response to block b equals the block-0 response shifted by b·B steps. Only one response per gate per scenario has to be computed.

The LP maximises the people admitted subject to:

- gate capacity;
- the queue actually being there;
- N_s,z(t) ≤ L·A_z for every design scenario s, zone z and step t.

Rows are added lazily, Kelley-style: solve the LP, add each scenario's worst violated row, and repeat.

- **Guarantee.** Campi and Garatti (2008) give the scenario guarantee: P(violation > ε) ≤ Σ_{i<d} C(N,i) ε^i (1−ε)^(N−i). Throngcast reports the ε that makes this ≤ 10⁻³.
- **Hopeless scenarios.** Scenarios already over the limit with every gate shut are reported separately and left out of the design.
- **Back-off.** The plan is then run through the *full* nonlinear model on held-out members (the odd-numbered ones). Their exceedance rate is reported with a one-sided Clopper–Pearson 95 % upper bound. If it misses the target, the design limit is lowered by 5, 10, … 70 % (constraint back-off) and the LP is solved again.

### Egress

- **Routes.** Dijkstra from the exits over reversed links gives each zone's nearest exit and first hop.
- **Flows.** Doorways pass at most the SFPE maximum specific flow, k/(4a) = 1.40/(4 × 0.266) = 1.316 p/(s·m), reduced by the congested supply of the zone ahead.
- **Clearance.** As in the hydraulic model, the clearance time is the larger of the flow time and the walking time from the farthest occupied zone (SFPE Handbook, ch. 64).
- **Bottlenecks.** Per-exit loads show when nearest-exit behaviour overloads a narrow exit.

### Sensor targeting

For the riskiest zone's peak density z and candidate readings h, a linear-Gaussian update would reduce var(z) by cᵀ(C_hh + R)⁻¹c, where c = cov(h, z) (Hamill and Snyder 2002; Ancell and Hakim 2007). Every subset up to size 3 is scored exactly. Greedy selection would be wrong here: in the example, the best three sensors do not contain the best pair.

### Scores

- **CRPS.** The ensemble CRPS uses the sorted O(m log m) identity for E|X − y| − ½E|X − X′| (Gneiting and Raftery 2007).
- **Brier score.** The squared error of a crossing probability.
- **Coverage.** The fraction of truths inside the 5–95 % ensemble interval.

## Trade-offs

- **Zones, not people.** A zone-level CTM runs in milliseconds and can be filtered. It cannot show crowd turbulence or density gradients *inside* a zone (a barrier front is denser than the zone's average). Draw small zones where it matters, such as a front-of-stage pen.
- **A stochastic EnKF, not a particle filter.** It scales to hundreds of state variables with 300 members, but assumes roughly Gaussian errors. Coverage is 0.87 instead of 0.90. Raising inflation to 1.06 gives 0.95, but the RMSE rises by about 17 % and the CRPS by a third. Calibration is honest about the trade, so the sharper setting is the default.
- **A linear LP plus a nonlinear check.** The LP is solved exactly and fast, with a real guarantee for the linear model. The back-off loop and the held-out check cover the part the linear model misses: door capacities and jams.
- **Plans tend to be bang-bang.** LP optima sit at vertices, so gates are open, closed or at one metered rate per block. The plan is meant to be re-solved every block (a receding horizon), which also deals with people admitted late in the horizon.
- **Only gates are controlled.** Closing an internal barrier (for example a pen gate in front of the stage) would make the flow min(want, cap), which is not linear. See the extensions below.

## Interview questions

1. **Why keep the unknown parameters inside the filter's state rather than fitting them offline?**
   Arrival rates and dwell times are what differ most between the plan and the night. State augmentation lets every count update them jointly with the crowd, with uncertainty, at no extra cost. The cross-covariances in the ensemble do the work.

2. **Why can the metering problem be a linear programme at all?**
   In free flow each step is linear in the people present and the admissions. Composition keeps it linear, so densities are affine in the plan. The system is positive, so the coefficients are non-negative, and admitting less than planned is always safe.

3. **What does the scenario approach guarantee, and what does it not?**
   With N sampled scenarios and d decisions, the chance that the plan violates a *new scenario from the same distribution* exceeds ε with probability at most β. It says nothing about model error. That is why there is also a held-out check on the nonlinear model, and the honest "gates shut" baseline.

4. **How do you know the uncertainty is right, not just the mean?**
   Twin experiments. Compare 90 % interval coverage (0.87), CRPS and the Brier score against an open-loop ensemble and against climatology, over 60 hidden events.

5. **Why is the hand egress calculation so optimistic in the example?**
   It assumes everyone spreads perfectly over all exits. People go to the nearest exit, and here that sends 2,900 people to a 3 m gate. The model finds the bottleneck because it routes people the way they actually behave.

## Extension ideas

1. **Internal barrier control.** Model pen gates as controllable links using a mixed-integer or piecewise-linear formulation, so the plan can hold people on the lawn instead of at the gate.
2. **Count-line cameras as density sensors.** Assimilate density maps from computer-vision crowd counting (with their own error model) and localise the EnKF update by distance between zones.
3. **Live mode.** Tail a counts stream, re-plan every block, and keep the decisions in a timeline, with an alert when P(over) for any zone passes a trigger level.

## References

- Weidmann, U. (1993). *Transporttechnik der Fussgänger.* ETH Zürich, IVT Schriftenreihe 90.
- Daganzo, C. F. (1994). The cell transmission model. *Transportation Research B* 28(4).
- Hänseler, F., Bierlaire, M., Farooq, B., Mühlematter, T. (2014). A macroscopic loading model for time-varying pedestrian flows in public walking areas. *Transportation Research B* 69.
- Fruin, J. J. (1971). *Pedestrian Planning and Design*; Fruin (1993), The causes and prevention of crowd disasters.
- Still, G. K. (2014). *Introduction to Crowd Science.* CRC Press.
- Gwynne, S. M. V., Rosenbaum, E. R. Employing the hydraulic model in assessing emergency movement. *SFPE Handbook of Fire Protection Engineering*, ch. 64 (5th ed. 2016).
- Evensen, G. (1994), *J. Geophys. Res.* 99(C5); Evensen (2009), *Data Assimilation: The Ensemble Kalman Filter*, Springer.
- Burgers, G., van Leeuwen, P. J., Evensen, G. (1998). Analysis scheme in the ensemble Kalman filter. *Monthly Weather Review* 126.
- Anderson, J. L., Anderson, S. L. (1999). A Monte Carlo implementation of the nonlinear filtering problem. *Monthly Weather Review* 127.
- Suchak, K., Kieu, M., Oswald, Y., Ward, J. A., Malleson, N. (2024). Coupling an agent-based model and an ensemble Kalman filter for real-time crowd modelling. *Royal Society Open Science* 11.
- Calafiore, G., Campi, M. C. (2006). The scenario approach to robust control design. *IEEE TAC* 51(5); Campi, M. C., Garatti, S. (2008). The exact feasibility of randomized solutions of uncertain convex programs. *SIAM J. Optim.* 19(3).
- Kelley, J. E. (1960). The cutting-plane method for solving convex programs. *J. SIAM* 8(4).
- Chvátal, V. (1983). *Linear Programming.* Freeman.
- Hamill, T. M., Snyder, C. (2002). Using improved background-error covariances from an ensemble Kalman filter for adaptive observations. *Monthly Weather Review* 130; Ancell, B., Hakim, G. J. (2007). Comparing adjoint- and ensemble-sensitivity analysis. *Monthly Weather Review* 135.
- Gneiting, T., Raftery, A. E. (2007). Strictly proper scoring rules, prediction, and estimation. *JASA* 102.
- Clopper, C. J., Pearson, E. S. (1934). *Biometrika* 26; Marsaglia, G., Tsang, W. W. (2000). *ACM TOMS* 26(3); Press et al., *Numerical Recipes*, 3rd ed., §6.4.
