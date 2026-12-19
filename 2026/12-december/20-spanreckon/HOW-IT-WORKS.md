# How Spanreckon works

## Architecture

```mermaid
flowchart LR
  INI[bridge .ini] --> CFG[config.rb<br/>validate and bound]
  CSV[strain .csv] --> REC[record.rb<br/>rainflow ASTM E1049]
  CFG --> ENG[engine.rb]
  REC --> ENG
  ENG --> FAT[fatigue.rb<br/>S-N, Paris law, G table,<br/>S-N calibration]
  FAT --> REL[reliability.rb<br/>exact ln C grid integrals,<br/>IS at design point, subset sim]
  FAT --> INF[inference.rb<br/>inspection likelihood,<br/>tempered SMC with pCN]
  REL --> INF
  INF --> PLN[planner.rb<br/>policy cycles, renewal equation,<br/>knapsack DP]
  PLN --> OUT[report.rb / html.rb<br/>tables, timelines, SVG]
  VAL[validation.rb] -.checks.-> REC & REL & INF & PLN
```

## File tour

| File | What it does |
|---|---|
| `lib/spanreckon/config.rb` | Hand-written INI parser with strict number patterns, ranges, name whitelists, size caps and safe file reading and writing. |
| `lib/spanreckon/record.rb` | Strain CSV reader, hysteresis-gated turning points, ASTM rainflow, the brute-force reservoir counter used in tests, and stress spectra. |
| `lib/spanreckon/fatigue.rb` | EN 1993-1-9 S-N curve and Miner's rule. `Crack` (geometry factor, G(a) table and its inverse) and `DetailModel` (random variables in standard-normal form, damage with traffic growth, u*(t), failure year, S-N calibration). |
| `lib/spanreckon/reliability.rb` | `Grid`: exact integrals of piecewise-linear functions against φ. Conditional Monte Carlo with a design-point mixture, crude MC and subset simulation. |
| `lib/spanreckon/inference.rb` | Inspection likelihood at grid nodes, adaptive-tempering SMC with blockwise pCN, and posterior summaries and sample sets. |
| `lib/spanreckon/planner.rb` | `Cycle` (one renewal cycle under a policy), `DetailPlanner` (renewal equation for cost, inspections and fractures), `Allocate` (knapsack) and `Plan`. |
| `lib/spanreckon/engine.rb` | Wires the parts together and chooses between reweighted prior draws and SMC particles by effective sample size. |
| `lib/spanreckon/synth.rb` | Lorry-traffic strain simulator. |
| `lib/spanreckon/report.rb`, `html.rb` | Text tables, risk strips and timelines; the Conceptual Sketch HTML page. |
| `lib/spanreckon/validation.rb`, `cli.rb` | The `validate` checks and the command line. |

## Key ideas, simply

**Rainflow counting** turns a wiggly stress signal into a list of closed loops (stress cycles), the way a material "remembers" them. ASTM E1049 describes it with a stack: keep pushing reversals, and whenever the newest range is at least as big as the previous one, the previous range is a closed cycle and is popped.

**Paris law.** A crack of depth `a` grows by `da/dN = C·ΔK^m` per cycle, where `ΔK = Y(a)·S·√(πa)` is the stress-intensity range. Dividing by `Y(a)^m (πa)^{m/2}` and integrating gives

```
G(a_t) - G(a_0) = C · Yf^m · B^m · Σ S_i^m,     G(a) = ∫ da / (Y(a)√(πa))^m
```

The left side depends only on crack size and the right side only on the loads. One table of `G` (700 Simpson steps in `ln a`) gives the exact crack size after *any* history, from the damage sum `Σ S^m`. Rainflow supplies that sum, and traffic growth makes it a closed-form integral over years.

**Why ln C is special.** Every other variable is fixed per sample. "The crack is critical by year t" then means `ln C ≥ threshold(t)`, which in standard-normal units is `u ≥ u*(t)`. So instead of sampling `u` we integrate it exactly. Inspection likelihoods are smooth in `u`, so we tabulate them on a grid of nodes and treat them as piecewise linear. The integral of `(α + βu)·φ(u)` is `α·Φ + β·(−φ)`, which needs no quadrature error at all. This is Rao-Blackwellisation: averaging an exact conditional probability always has lower variance than counting hits.

**Defensive importance sampling.** Rare failures come from several bad things together: a large initial flaw, a high stress and a bad geometry factor. Spanreckon finds the most likely such combination (the *design point*, by gradient ascent on `log φ(z) + log(1 − Φ(u*(z)))`). It puts half its quasi-random points around it and half around the origin, and weights each point by `φ(z)/q(z)`. The half at the origin keeps the estimator safe when the design point is a poor guide.

**Tempered SMC.** The posterior is `prior × likelihood`. SMC starts with prior particles and raises the likelihood's power β from 0 to 1 in steps chosen so the effective sample size never drops below half. After each step it resamples and moves particles with pCN proposals (`x' = √(1−ρ²)x + ρξ`). pCN leaves the standard-normal prior unchanged, so acceptance needs only the likelihood ratio. Moves are blockwise: traffic growth (shared by all details) and each detail's three variables separately.

**Renewal equation.** A policy's cost over `H` years for a new detail is `V(H) = Σ inspections [cost + P(detect)·(repair + V(H − T))] + Σ years P(fail)·(failure + V(H − k))`, discounted. Each term only needs `V` at shorter horizons, so it is solved upward in `H`.

**Ruby features worth noting:**
- `Struct` with `keyword_init` and methods (`Method#pod`).
- `module_function` modules for pure numerics.
- Memoised hashes (`@lnd[year] ||= …`) for the per-year depth cache.
- `File::NOFOLLOW` for safe writes.
- `# frozen_string_literal: true` everywhere, which is why outputs are built with `+""`.
- The standard library only: no gems.

## The maths, with references

- **Rainflow:** ASTM E1049-85 (2017), *Standard Practices for Cycle Counting in Fatigue Analysis*, §5.4.4. The reservoir equivalence is in Rychlik (1987), *Int. J. Fatigue* 9:119.
- **S-N curve:** EN 1993-1-9:2005, §7, with slopes 3 and 5, the knee at 5·10⁶ cycles, the cut-off at 10⁸ and γ_Mf = 1.35 for safe-life, high-consequence details.
- **Geometry factor:** the edge crack in a finite plate, `F = 1.12 − 0.231r + 10.55r² − 21.72r³ + 30.39r⁴` (Tada, Paris & Irwin, *The Stress Analysis of Cracks Handbook*). The weld-toe magnification `Mk = max(1, k (a/t)^−0.31)` is after BS 7910:2019, Annex M.
- **Probabilistic fracture model and S-N calibration:** Straub, D. (2004), *Generic Approaches to Risk Based Inspection Planning for Steel Structures*, ETH Zürich, ch. 4. Prior spreads follow the JCSS *Probabilistic Model Code*, part 3.12 (fatigue).
- **POD:** log-logistic hit/miss curve (MIL-HDBK-1823A, 2009). The MT defaults are Straub's (x₀ = 0.4 mm, b = 1.43).
- **Subset simulation:** Au, S.-K. & Beck, J. L. (2001), *Probabilistic Engineering Mechanics* 16:263.
- **SMC samplers:** Del Moral, Doucet & Jasra (2006), *J. R. Stat. Soc. B* 68:411. Adaptive tempering follows Jasra et al. (2011). pCN is from Cotter, Roberts, Stuart & White (2013), *Statistical Science* 28:424.
- **Risk-based inspection planning:** Straub, D. & Faber, M. H. (2005), *Computer-Aided Civil and Infrastructure Engineering* 20:179; Faber et al. (2000), *J. OMAE*.
- **Quasi-Monte Carlo:** Halton sequences with a Cranley–Patterson random shift (Owen, *Monte Carlo Theory, Methods and Examples*, ch. 15–17).

## Trade-offs

- **No ΔK threshold.** Without a threshold, the Paris law makes small cycles count, which is conservative, and it keeps the exact separation of variables. A threshold would need cycle-by-cycle integration and would be about 100 times slower.
- **Threshold policies assume "nothing found".** Inspection years are fixed in advance on the no-detection branch. A find triggers repair and a restart. This is the standard simplification (Straub & Faber 2005). It makes each policy a few deterministic dates a crew can actually schedule.
- **Renewed details are priced at today's traffic.** This keeps the renewal equation one-dimensional. With growing traffic it slightly under-prices late renewals.
- **Two samplers.** Reweighted prior draws reach rare tails better. SMC is needed when a find makes the history sharp. Choosing by effective sample size is simple and is reported to the user.
- **Grid in u.** At 121 nodes, linear interpolation of the inspection likelihood is accurate for "nothing found". A very precise size measurement would need more nodes (configurable up to 401).
- **Speed vs Ruby.** Plain Ruby keeps the tool dependency-free and readable. Planning takes about 45 s for the example. Depth caching across policies made it practical.

## Interview questions

1. **Why not just use Miner's rule?** It gives a deterministic "life used" and ignores what inspections found. Two details with the same Miner damage can have completely different crack distributions after four clean inspections. Miner also cannot price an inspection.
2. **How can a probability of 10⁻⁹ be estimated with 2,000 samples?** Failure is a half-line in ln C, so its probability given the other variables is an exact normal tail, `1 − Φ(u*)`. Averaging these over the other variables, with points concentrated near the design point and importance weights, needs no samples to land in the failure region. Subset simulation, a completely different method, agrees.
3. **Why does an inspection that finds nothing reduce risk so much?** Its likelihood `1 − POD(a)` is small exactly where the crack is large, and large cracks are the ones about to fail. The posterior removes them, so annual risk drops and then climbs back as loading continues. That is the sawtooth in the risk chart.
4. **Why pCN instead of a random-walk Metropolis?** pCN proposals are reversible with respect to the Gaussian prior. The prior cancels from the acceptance ratio, acceptance does not collapse as dimension grows, and the move needs no tuning beyond one step size per block.
5. **How do you know the planner's cost formula is right?** `validate` simulates 20,000 complete lifecycles: actual cracks, random detections by POD, repairs, renewals and failures. It compares the mean discounted cost with the renewal-equation value. They agree to within 0.7 standard errors.

## Extension ideas

1. **Structural health monitoring as evidence.** Use acoustic-emission or crack-gauge signals as continuous likelihood terms. The `node_likelihood` interface already takes any outcome model.
2. **Correlated details.** Welds made by the same fabricator likely share flaw sizes. A hierarchical prior over `a0` across details is one more SMC block.
3. **Adaptive policies.** Replace fixed thresholds with a POMDP solved by point-based value iteration over the grid belief, so a find need not always mean an immediate repair.
