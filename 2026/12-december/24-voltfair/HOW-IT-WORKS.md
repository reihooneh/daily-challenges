# How Voltfair works

Voltfair turns smart-meter readings into a model of a low-voltage street, and the model into export limits that are fair and safe with a stated probability. This walk-through goes from the data to the limits.

## Architecture

```mermaid
flowchart LR
    CSV[meter CSV] --> D[data.cpp<br/>parse, validate, align]
    D --> L1[learn.cpp stage 1<br/>spanning tree of<br/>voltage-difference variance]
    L1 --> L2[stage 2<br/>per-span conjugate score<br/>local search]
    L2 --> L3[stage 3<br/>joint evidence, transformer<br/>voltage projected out]
    L3 --> W[watch.cpp<br/>GLR step test,<br/>wild bootstrap]
    W -- steps --> L3
    L3 --> M[Feeder model<br/>mean + full posterior covariance]
    M --> E[envelope.cpp<br/>chance constraints,<br/>max-min or proportional fair]
    E --> PF[feeder.cpp<br/>exact AC power flow<br/>correction + Monte Carlo]
    PF --> E
    E --> R[report.cpp<br/>tables, text charts,<br/>Art Deco HTML]
    S[simulate.cpp] --> CSV
    S --> V[validate.cpp<br/>truth comparison]
```

## File tour

| File | What it holds |
|---|---|
| `src/util.*` | Bounded, symlink-refusing file I/O; strict number parsing; normal quantile (AS 241); Wilson intervals; SHA-256 and base64 for the report's CSP |
| `src/feeder.*` | The radial tree, impedances and their posterior covariance; the model file format; backward/forward-sweep AC power flow; LinDistFlow |
| `src/data.*` | Long-form meter CSV: validation, alignment to a model, transformer voltage statistics per time of day |
| `src/simulate.*` | Synthetic streets: tree, loads, PV with shared clouds, transformer voltage, meter noise, rounding, offsets, a degrading connection |
| `src/learn.*` | The three-stage structure search, the per-span conjugate score, the joint model and its Gram-matrix evidence, posterior summaries |
| `src/watch.*` | Change-point test per span, bootstrap threshold, and the learn↔watch alternation |
| `src/envelope.*` | Chance constraints, progressive filling, the interior-point method, AC correction, joint Monte-Carlo calibration, hosting curves |
| `src/report.*` | Text tables and charts, the HTML report with inline SVG |
| `src/validate.*` | The calibration study |
| `src/main.cpp` | Command line with per-command option whitelists |
| `tests/` | 168 unit checks (`test_main.cpp`) and command-line checks (`cli_test.sh`) |

## Key concepts, simply

**Voltage rises with export.** Current flowing back from a house through a cable of resistance r lifts the house's voltage by about r × current. Every span between the transformer and a house carries the current of *all* houses below it, so a house's voltage depends on its own export and its neighbours'.

**The meters already know the network.** If house B is fed through house A, B's voltage minus A's voltage moves exactly with the current through that span. Fitting that relationship tells you the span's resistance, and which fit is best tells you who is connected to whom.

**Evidence, not best fit.** A tree with more spans in the wrong place can still fit noise. The Bayesian *evidence* (the probability of the data with the parameters averaged over the prior) penalises that automatically, so comparing trees by evidence is fair.

**Uncertainty becomes a margin.** If the predicted voltage is 250 V ± 1 V, a 253 V limit with "at most a 5 % chance" leaves a margin of z × 1 V. Voltfair carries the uncertainty of every resistance and of tomorrow's transformer voltage into that ± and lets the margin shrink where the data is sure.

**Fair has two meanings.** *Max-min* fairness raises everyone together until someone's voltage hits the limit, then freezes only those whose export would push it over. *Proportional* fairness maximises the sum of the logarithms of the allowances: no one gets zero, and a house near the transformer (whose export lifts fewer neighbours) gets more.

**C++ features used.** Value types and `std::vector` everywhere (no raw ownership), `std::array` for small fixed blocks, `std::map` keyed by `std::pair` for sparse covariances, lambdas capturing by reference for the search moves and line searches, `std::complex` for the power flow, `<random>` engines seeded for reproducibility, and RAII-free POSIX calls wrapped so every file descriptor is closed on every path.

## The maths

### Power flow

Each house is a constant-power injection S = P + jQ (positive for export). The backward/forward sweep (Kersting, *Distribution System Modeling and Analysis*, ch. 10) alternates: currents I_k = conj(S_k / V_k), summed up the tree; then voltages V_child = V_parent + z·J_child down the tree, until no voltage moves by 10⁻⁹ V. For a single line with real export the fixed point is V₂ = (V₀ + √(V₀² + 4rP))/2, which the tests check.

LinDistFlow (Baran & Wu 1989) in magnitude form gives v_j ≈ v₀ + Σ_{e above j} (r_e P_e + x_e Q_e)/V, with P_e the export below span e. Voltfair uses it to make the constraints convex, then corrects with the exact power flow (below).

### Stage 1: spanning tree

For independent injections, the variance of v_i − v_j grows along the path between i and j, so the minimum spanning tree on Var(Δ(v_i − v_j)) is the feeder (Deka, Backhaus & Chertkov, "Structure learning in power distribution networks", IEEE TCNS 2018). Time-differencing removes the transformer's slow drift. Solar makes injections correlated, so this is only a start: it got 67.5 % of parents right in the validation.

### Stage 2: per-span conjugate score

For span e (child c, parent p): y_t = v_c − v_p = o + r·I_e(t) + x·J_e(t) + ε, where I_e, J_e are the active and reactive currents below e, each house's current computed from **its own** measured voltage (using the parent's voltage for every house biases R by a few per cent). With a normal-inverse-gamma prior the log evidence is closed-form (Murphy 2007; Bishop, *PRML* §3.5):

log p(y) = −(n/2) log 2π + ½ log(|V_n|/|V₀|) + a₀ log b₀ − a_n log b_n + log Γ(a_n) − log Γ(a₀).

The tree's score is the sum over spans, like the BDe score of a Bayesian network (Heckerman, Geiger & Chickering 1995), so moving one subtree changes only the spans on the two paths to the root. Moves: re-attach a node under any of its 8 nearest nodes or any ancestor, and swap a node with its parent.

### Stage 3: the joint model

The per-span model is slightly wrong: a meter's noise appears in the span above it *and* the spans below it, so neighbouring regressions share noise. Stage 3 models all meters at once:

v_i(t) = u₀(t) + o_i + Σ_{e above i} (r_e I_e(t) + x_e J_e(t)) + ε_i(t),

with u₀(t) the transformer's true voltage, unknown at every interval. Integrating u₀(t) out under a flat prior is the same as projecting every interval's vector of readings with C = I − 11ᵀ/n. The normal equations then need X_tᵀ C X_t summed over t. Because a span's feature reaches every meter in its subtree S(e),

Σ_t X_tᵀ C X_t [r_e, r_f] = (|S(e) ∩ S(f)| − |S(e)||S(f)|/n) · G[e, f],

where G = Σ_t g_t g_tᵀ is the Gram matrix of the span currents. One pass over time builds G in O(T·F²), and the rest is a dense Cholesky of size 3m. The evidence formula is the same as above with n = T·m. A unit test builds the full design explicitly and agrees to 10⁻⁶.

On one validation street the per-span score preferred a wrong tree by e¹² while the joint evidence preferred the truth; with zero meter noise both agreed, which is how the shared-noise problem was found.

### Steps and the learn↔watch loop

A step on span e from day τ adds a parameter δ with feature I_e(t)·[day ≥ τ], acting through the same subtree; the Gram-matrix formula handles it as one more column. The model's "current" resistance is r_e + δ, and its variance comes from mapping the posterior covariance through that sum.

### Watch: the change-point test

For span e, regress y on F = (1, I, J); a step from τ adds z_t = I_t·[day ≥ τ]. With M = I − F(FᵀF)⁻¹Fᵀ the drop in residual sum of squares is (zᵀMy)²/(zᵀMz); the GLR statistic is its maximum over τ divided by σ̂² (Hinkley 1970; Siegmund & Venkatraman 1995), counting only increases. All z-sums are suffix sums by day, so it is O(T + days) per span. The threshold is the 1 − α/m quantile of the statistic under "no change", simulated with a **dependent wild bootstrap**: the fitted values plus the span's own residuals with one random sign per day (Wu 1986; Shao 2010), which keeps the within-day correlation and the load-dependent spread that real residuals have.

### Envelopes

With everyone exporting at their limit E and inverters at power factor cos φ (q = −tan φ·p), meter j's voltage is

mean_j(E) = μ₀ + δ_j + Σ_{e above j} k(r_e − tan φ·x_e) A_e(E),  var_j(E) = σ₀² + Σ_{e,f above j} A_e A_f W_ef,

where A_e is the export below e, k = 1000/V, W_ef = k²(1, −tan φ) Cov[(r_e, x_e), (r_f, x_f)] (1, −tan φ)ᵀ, and δ_j is the AC correction. σ₀² is the **predictive** variance of tomorrow's transformer voltage at that time of day: a Student-t with n − 1 degrees of freedom and scale s√(1 + 1/n), plus the transformer meter's calibration uncertainty. The chance constraint mean_j + z·sd_j ≤ 253 V is a second-order cone (Calafiore & El Ghaoui 2006).

- **Max-min (progressive filling).** Raise every active allowance by t. Each constraint is convex along that ray and holds at t = 0, so the feasible steps are an interval and bisection finds its end exactly. Then freeze every customer with a positive derivative on a binding constraint (Bertsekas & Gallager, *Data Networks*, §6.5.2).
- **Proportional (interior point).** Minimise t·(−Σ log E_i) − Σ log(−g_j) − Σ log(cap − E_i) by Newton's method, raising t twenty-fold each round (Boyd & Vandenberghe, *Convex Optimization*, §11.3). Because the spans above j are nested, every sum over "spans above customer i" is a prefix sum, and each constraint's Hessian is z(C/sd − uuᵀ/sd³) with C a 2-D prefix sum of W, in O(L² + m²).
- **AC correction.** Solve, run the exact power flow at the limits, set δ_j to exact minus linear, solve again, until δ moves by less than 1 mV (sequential linearisation).
- **Joint calibration.** z starts at Φ⁻¹(1 − ε/N) (Bonferroni over N meters), which is conservative because neighbouring voltages move together. Voltfair bisects z downward while a Monte Carlo check (draws from the joint posterior of all impedances and the transformer voltage, exact power flow, the same random numbers for every z) keeps the upper end of a one-sided 90 % Wilson interval for the joint over-voltage chance under ε.

## Trade-offs

- **Single-phase.** Real LV networks are three-phase and unbalanced. Modelling one phase (or a balanced equivalent) keeps the identification problem well posed; phase identification would be a separate first step.
- **Every node metered.** Poles and joints without meters are hidden nodes. The tree search could add latent nodes, but that makes the evidence non-conjugate.
- **Joint search cost.** Exact joint evidence is O(T·F²) per tree, so stage 3 is skipped above 80 meters and has a time budget. Rank-one updates of G would make each move much cheaper.
- **Gaussian margins.** The constraints are Gaussian; the transformer's Student-t tail and the linearisation error are handled afterwards by the Monte-Carlo calibration and AC correction rather than inside the optimiser.
- **Validation is synthetic.** The truth is only known for simulated streets. The simulator includes the things that break naive methods (correlated solar, meter offsets, rounding, changing impedances), but real data will hold surprises.

## Interview questions

1. **Why integrate out the transformer voltage instead of using the transformer meter as the reference?** The transformer meter is just another noisy meter. Treating it as exact puts its noise into every house's equation as a shared error, which is exactly the misspecification that made the per-span score pick wrong trees. Projecting onto the space orthogonal to the all-ones vector removes the unknown common voltage exactly and leaves independent noise.
2. **How can max-min fairness be computed exactly with nonlinear constraints?** Along the direction "everyone active rises together", each constraint mean + z·sd is convex and holds at the start, so the set of feasible step sizes is an interval; bisection finds its end to any precision. Freezing then only needs the sign of each derivative.
3. **Why not just use the Bonferroni z?** It bounds the joint chance by the sum of per-meter chances, which is far too pessimistic when 18 meters on one street rise and fall together. Monte Carlo with common random numbers makes the joint chance a smooth, monotone function of z that bisection can handle.
4. **What stops a single noisy day from triggering the neutral alarm?** The threshold comes from the span's own residuals with random day-level signs, so day-to-day correlation and heteroscedasticity are in the null distribution; Bonferroni over spans bounds the chance of any false alarm on the street.
5. **Why does the topology confidence say 100 % on a tree that is wrong?** It is the conditional posterior of one connection given the rest of the tree and only over the moves considered; with weeks of data the evidence differences are huge. It measures the local decision, not the global search. The validation reports how often whole trees are right for that reason.

## Extension ideas

1. **Phase identification and three-phase envelopes**: cluster meters by voltage correlation into phases first, then learn one tree per phase with a shared neutral.
2. **Hidden junctions**: allow unmetered nodes in the tree and integrate their voltages out, the same way the transformer voltage is now.
3. **Rolling, streaming operation**: update the Gram matrix with each new day (it is a sum over time), forget old days with a weight, and publish the next day's envelopes before sunrise.
