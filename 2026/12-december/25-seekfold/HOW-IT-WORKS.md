# How Seekfold works

Seekfold joins four ideas that are usually kept apart. A **terrain-aware movement model** with several behaviour hypotheses is filtered **exactly** with every empty search and clue (Bayesian model averaging). Its output feeds an **optimal search plan for a moving target** (Stone's allocation inside Brown and Washburn's FAB iteration), which carries a **certificate** of how close it is to optimal. Around this sit **checks of how well the output is calibrated**: MapScore, coverage of the highest-probability regions, temperature scaling and Monte Carlo over sweep widths.

## Architecture

```mermaid
flowchart LR
    A[scenario JSON] -->|bounded, validated| B[scenario]
    B --> C[terrain<br/>Tobler speeds, Dijkstra,<br/>segments, Koopman rates]
    C --> D[motion<br/>15 hypotheses × CTMC on the grid<br/>+ stopped layer + rest of world]
    B -->|searches, clues| E[exact Bayesian filter<br/>negative information,<br/>clue likelihoods, evidence]
    D --> E
    E -->|posterior now| F[search<br/>Stone per period<br/>FAB over periods<br/>Frank-Wolfe certificate]
    E --> G[analysis<br/>HPD regions, MapScore,<br/>ring baseline, tempering]
    F --> H[analysis<br/>sweep-width Monte Carlo]
    F --> I[report<br/>text map, timeline,<br/>Risograph HTML]
    G --> I
    H --> I
    J[synth<br/>terrain generator,<br/>independent walker,<br/>validation study] --> E
    J --> F
```

## File tour

| File | What it does |
|---|---|
| `cmd/seekfold/main.go` | The nine subcommands, flag checks, safe output files |
| `internal/scenario/scenario.go` | JSON decoding (unknown fields and trailing data refused), every bound and range check |
| `internal/terrain/terrain.go` | Tobler's hiking function, land-cover factors, neighbour steps, Dijkstra walking times, segment areas and coverage rates |
| `internal/motion/model.go` | Hypotheses (strategy × speed), the strategies' move preferences, transition rates, Weibull stopping |
| `internal/motion/filter.go` | Forward propagation, its adjoint (backward), searches and clues as likelihoods, replaying the record, posterior and map, parallel workers |
| `internal/search/plan.go` | Stone's one-period allocation, FAB for several periods, the Frank-Wolfe gap, plan evaluation, three baseline planners |
| `internal/analysis/analysis.go` | MapScore, highest-probability regions, distance-ring baseline, POA, quantiles, sweep-width Monte Carlo, Wilson intervals, temperature scaling |
| `internal/synth/synth.go` | Synthetic valleys and a continuous lost-person simulator that is deliberately *not* the model |
| `internal/synth/study.go` | The validation study |
| `internal/report/text.go`, `html.go` | Text maps and tables; the HTML report with its CSP hash |

## Key concepts, simply

- **IPP**: the initial planning point, where the person was last seen.
- **POA, POD, POS**: probability of area (the person is in this segment), probability of detection (if they are there, the search finds them), and probability of success (POA × POD summed over everything done).
- **Sweep width (W)**: the effective width of the strip a searcher reliably clears. Dense scrub has a small W and open ground a large one. Coverage = W × distance walked ÷ area.
- **Negative information**: an empty search is evidence. The probability inside the searched area is multiplied by the chance the team missed the person there, and everything is renormalised.
- **Rest of world (ROW)**: the probability that the person has walked off the mapped area. It is tracked explicitly, so a map never pretends to hold 100 %.

### Go features used

- **Goroutines with a worker pool** (`motion.Parallel`). The 15 hypotheses are independent Markov chains, so each one advances on its own goroutine with its own scratch buffers. No locks are needed because each worker writes only to its own hypothesis' slices. The race detector checks this in the tests.
- **Slices as views.** `h.rate[i*8 : i*8+8]` reads the eight outgoing rates of a cell without copying anything. Two buffers are swapped each substep (`mov, buf = buf, mov`) instead of allocating new ones.
- **`encoding/json` with `DisallowUnknownFields`** and a check for trailing data, decoding into typed structs only (never `interface{}` in the main path).
- **Table-driven tests and native fuzzing** (`func FuzzParse(f *testing.F)`), plus `t.TempDir()` for tests that touch the file system.
- **`math/rand/v2` PCG** with explicit seeds, so every study and Monte Carlo run can be reproduced.

## The mathematics

### 1. Walking speed on terrain

The speed of a step from cell *i* to neighbour *j* uses **Tobler's hiking function**, *v* = 6·exp(−3.5·|dh/dx + 0.05|) km/h (Tobler 1993). It peaks on a gentle 5 % descent, and it is not symmetric, so going uphill is slower than coming down the same slope. The result is multiplied by a land-cover factor (track 1.0, open 0.8, forest 0.5, scrub 0.35). Water, cliffs and steps steeper than 1.2 cannot be crossed. Dijkstra's algorithm over the 8-neighbour graph gives the shortest walking time from the IPP. The "outward" strategy uses it.

### 2. Lost-person behaviour as hypotheses

Koester's *Lost Person Behavior* (2008) describes the strategies lost people use. Seekfold models five of them as **move preferences**: a choice probability π_ij ∝ exp(β·feature):

| Strategy | Feature | β |
|---|---|---|
| random | none | – |
| route following | target cell is a track | 2.0 |
| outward (direction travelling) | gain in walking time from the IPP, per step | 2.5 |
| uphill (view enhancing) | rise per step in units of a 10 % grade | 1.0 |
| staying put | random, at 15 % speed, stopping 10× sooner | – |

Each strategy is crossed with up to three speed factors, which gives at most 15 hypotheses with prior weights. Under hypothesis *h*, the person is a **continuous-time Markov chain**. The rate of moving from *i* to *j* is λ_ij = (v_ij / d_ij) · π_ij, so the expected speed matches Tobler's function. The chain is advanced with exact substeps of length dt, chosen so that Σ_j λ_ij·dt ≤ 0.85. Each substep is then a proper stochastic matrix. For a symmetric walk it keeps the continuous chain's second moment exactly, and a test checks this. Moving people stop according to a **Weibull hazard**: P(still moving at t) = exp(−(t/λ)^k). Stopped people form an absorbing layer that does not move but can still be found. A person who steps off the map moves into an absorbing "rest of world" state.

Lin and Goodrich (2010) model lost-person movement on terrain with a Bayesian approach. Seekfold differs by using several competing hypotheses that are weighed by evidence, and by solving the planning problem on top of them.

### 3. Exact Bayesian filtering, including which hypothesis is right

The state is the *unnormalised* joint probability over (hypothesis, layer, cell). It starts at prior(h) × the IPP distribution. When there is:

- an **empty search** with coverage *c* in a cell, multiply by exp(−c). This is Koopman's random-search detection, POD = 1 − exp(−W·L/A) (Koopman 1946; Stone 1975).
- a **clue** with likelihood ratio LR and spread σ, multiply by 1 + (LR − 1)·exp(−d²/2σ²).

Because nothing is renormalised per hypothesis, the mass left under each hypothesis is exactly prior × P(everything observed | h). So the posterior over hypotheses is **Bayesian model averaging** (Hoeting et al. 1999) at no extra cost. For example, a person not found near the IPP becomes less likely to be a "stayer". The drop in total mass at each event is that event's likelihood, which `update` prints.

### 4. Optimal effort in one period (Stone)

Suppose segment *s* holds weight G_s and has coverage rate r_s per searcher-hour (r = W·v/A). Then the problem minimise Σ_s G_s·exp(−r_s·e_s), subject to Σ e_s = E and 0 ≤ e_s ≤ cap, is convex. Its KKT conditions give e_s = clamp(ln(G_s·r_s/λ)/r_s, 0, cap). The multiplier λ is found by bisection, because the total allocated effort decreases monotonically in λ (Stone 1975, *Theory of Optimal Search*, ch. 2).

### 5. Optimal effort for a moving target (FAB)

Over several periods, the person moves between searches. Two vectors describe this:

- **Forward vectors** α_t: the probability that the person is undetected and in each cell just before search *t*.
- **Backward vectors** β_t: the probability of escaping every later search, starting from each cell just after search *t*.

The miss probability can be written as Σ_x α_t(x)·exp(−c_t(x))·β_t(x) for *any* *t*. With all the other periods held fixed, period *t* is therefore exactly a Stone problem with G_s = Σ_{x∈s} α_t(x)·β_t(x). The **FAB algorithm** (Brown 1980; Washburn 1983) alternates a backward sweep and a forward sweep that re-optimises each period in turn. The miss probability never increases. Because it is convex in the efforts (a mixture of exponentials of linear functions of all the efforts), the iteration converges to the global optimum. The backward vectors come from the exact **adjoint** of the forward propagation, and a test checks that ⟨F a, b⟩ = ⟨a, Bᵀ b⟩.

### 6. A certificate of optimality (Frank-Wolfe gap)

Using consistent forward and backward vectors for the current plan, the gradient is ∂miss/∂e_{t,s} = −r_s·G_{t,s}·exp(−r_s·e_{t,s}). The linear model is minimised over the feasible set by pouring each period's budget into the steepest segments, up to the cap. The difference between the current plan and that vertex is the **Frank-Wolfe duality gap** (Frank and Wolfe 1956; Jaggi 2013). For a convex objective it is an upper bound on miss(plan) − miss(optimum). Seekfold stops when the bound falls below 0.2 points of POS. The tests compare it with a brute-force optimum.

### 7. Checking the output

- **MapScore** (Twardy and colleagues' scoring scheme for search probability maps) ranks the find cell among all cells: (lower − higher)/(N − 1). It is 1 if the find cell is at the top, 0 for a flat map, and it does not depend on how the map is scaled.
- **Distance-ring baseline:** the same probability per distance band, spread evenly within each band. Comparing against it isolates what terrain and behaviour add.
- **Calibration:** how often the true location falls inside the 50 % and 90 % regions, with **Wilson score intervals** (Wilson 1927).
- **Temperature scaling** (Guo et al. 2017): use p^τ renormalised, with τ fitted on half the synthetic cases and checked on the other half. The ranking, and so MapScore, does not change.
- **Sweep-width Monte Carlo:** each segment's rate is multiplied by an independent log-normal factor, the plan is replayed, and the 5/50/95 % quantiles of POS are reported. A fixed seed makes this reproducible.

## Trade-offs

- **Grid Markov chain rather than an agent model.** It allows exact filtering, an exact adjoint and convex planning. The cost is that it cannot remember a heading, so persistent walkers are under-dispersed. The validation measures this cost (overconfidence), and tempering corrects the drawn regions.
- **Searches happen at the end of each period**, not continuously through it. This keeps the FAB structure simple. It is slightly optimistic about people walking out of a segment during its search.
- **Koopman random search** is pessimistic compared with well-run parallel sweeps, but it is the detection function that makes the problem convex.
- **The same coverage everywhere in a segment.** Segments are what teams are assigned to. Effort is continuous in searcher-hours and is not rounded to whole teams.
- **Coordinate descent (FAB) converges slowly in its tail.** The certificate makes it safe to stop early, and the myopic warm start makes FAB never worse than myopic re-planning.

## Interview questions

**1. Why can't you just re-plan each period from the latest probability map?**
Because effort now changes where the remaining probability will be later. FAB's backward vectors put a value on searching a cell now by how much of the person's *future* path it intercepts. Myopic planning only values the next search. The gap is small when the person moves slowly relative to the segment size, and it grows when people move fast or along funnels such as tracks.

**2. How does an empty search change which behaviour you believe?**
Each hypothesis keeps its own unnormalised mass. If stayers would almost surely still be near the IPP, an empty hasty search there removes most of their mass but little of the walkers'. Renormalising across hypotheses then moves belief towards walkers, exactly as Bayes' rule says.

**3. Why is the multi-period problem convex, and why does that matter?**
For each path, the miss probability is exp(−Σ coverage on that path), and coverage is linear in the efforts. The expected miss is a positive mixture of convex functions, so it is convex. Convexity makes FAB's fixed point the global optimum, and the Frank-Wolfe gap a valid optimality certificate.

**4. How do you test a backward operator?**
By checking that it is the adjoint: for random a and b, ⟨forward(a), b⟩ plus the off-map mass must equal ⟨a, backward(b)⟩, including the stopping layer and its time-varying hazard. If it is not the adjoint, FAB optimises the wrong objective without any visible error.

**5. Your predicted POS was 57 % and 47 % were found. Is the model broken?**
It is overconfident under misspecification. The simulated person had heading memory and the model does not. MapScore shows the *ranking* is good, while coverage shows the *spread* is too narrow. That is why the regions are tempered by default and the README tells users to read predicted POS as optimistic. Reporting this matters more than hiding it.

## Extension ideas

1. **Import real data:** read ESRI ASCII or GeoTIFF elevation and OpenStreetMap tracks and water, and fit the strategy weights to a published lost-person category (hiker, dementia, child 4–6).
2. **Teams and travel:** turn continuous effort into whole teams with travel time between segments and a rest schedule, as a mixed-integer problem that uses the FAB weights as its objective.
3. **Persistent movement:** add a heading state (8 directions × cells) to capture correlated walks. The adjoint and FAB carry over unchanged, at eight times the cost.

## References

- Brown, S. S. (1980). Optimal search for a moving target in discrete time and space. *Operations Research* 28(6), 1275–1289.
- Dijkstra, E. W. (1959). A note on two problems in connexion with graphs. *Numerische Mathematik* 1, 269–271.
- Frank, M. and Wolfe, P. (1956). An algorithm for quadratic programming. *Naval Research Logistics Quarterly* 3, 95–110.
- Guo, C., Pleiss, G., Sun, Y. and Weinberger, K. Q. (2017). On calibration of modern neural networks. *ICML*.
- Hoeting, J. A., Madigan, D., Raftery, A. E. and Volinsky, C. T. (1999). Bayesian model averaging: a tutorial. *Statistical Science* 14(4), 382–417.
- Jaggi, M. (2013). Revisiting Frank-Wolfe: projection-free sparse convex optimization. *ICML*.
- Koester, R. J. (2008). *Lost Person Behavior*. dbS Productions.
- Koopman, B. O. (1946). *Search and Screening*. OEG Report 56, US Navy.
- Lin, L. and Goodrich, M. A. (2010). A Bayesian approach to modeling lost person behaviors based on terrain features in wilderness search and rescue. *Computational and Mathematical Organization Theory* 16, 300–323.
- Stone, L. D. (1975). *Theory of Optimal Search*. Academic Press.
- Tobler, W. (1993). Three presentations on geographical analysis and modeling. NCGIA Technical Report 93-1.
- Washburn, A. R. (1983). Search for a moving target: the FAB algorithm. *Operations Research* 31(4), 739–751.
- Wilson, E. B. (1927). Probable inference, the law of succession, and statistical inference. *JASA* 22, 209–212.
