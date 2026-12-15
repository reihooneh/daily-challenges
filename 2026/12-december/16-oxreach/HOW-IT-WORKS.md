# How Oxreach works

Contents: [the big picture](#the-big-picture), [file tour](#file-tour), [the pipes](#1-one-pipe-one-curve), [the network](#2-the-whole-network-as-one-hill), [the surge search](#3-how-many-patients-fit), [calibration](#4-learning-the-real-pipes), [rare failures](#5-rare-failures-without-millions-of-runs), [ice](#6-ice), [rooms, failures, upgrades](#7-the-smaller-models), [C ideas used](#c-ideas-worth-knowing), [trade-offs](#trade-offs), [interview questions](#interview-questions), [extensions](#three-ways-to-extend-it), [references](#references).

## The big picture

```mermaid
flowchart LR
    F[hospital file] --> P[parse.c<br>checks every word]
    P --> M[(Model)]
    M --> C[calib.c<br>learns friction from load tests]
    C --> N[network.c<br>Newton solve + adjoints]
    G[gas.c<br>one pipe] --> N
    L[linalg.c<br>sparse LDL] --> N
    I[frost.c<br>vaporiser ice] --> M
    N --> S[surge.c<br>LP + tangent cuts + branching]
    N --> R[risk.c<br>subset simulation]
    N --> K[plan.c<br>failures, rooms, upgrades]
    S --> K
    S --> T[main.c<br>terminal]
    R --> T
    K --> T
    S --> H[report.c<br>HTML]
    R --> H
    K --> H
```

Everything rests on one fast operation: given how much each ward draws, find the pressure everywhere. It takes about 50 microseconds for a 12-ward hospital, so the modules above it can afford to call it thousands of times.

## File tour

| File | Job |
|---|---|
| `src/oxreach.h` | Every shared type and function, with units. Start here. |
| `src/gas.c` | Pressure drop in one pipe, its slope and its inverse |
| `src/linalg.c` | Sparse symmetric solver, small dense Cholesky |
| `src/network.c` | Solves the whole network; adjoint sensitivities |
| `src/parse.c` | Reads and checks the hospital file |
| `src/calib.c` | Bayesian fit to load tests; which test to do next |
| `src/surge.c` | The optimiser |
| `src/risk.c` | Rare-event simulation |
| `src/frost.c` | Vaporiser icing and tank endurance |
| `src/plan.c` | Room oxygen, single failures, upgrade choices |
| `src/synth.c` | Random hospitals for validation |
| `src/report.c`, `src/sha256.c`, `assets/` | The HTML report |
| `tests/test_oxreach.c`, `tests/cli.sh` | 36,000 checks, then the command line |

## 1. One pipe, one curve

Gas in a pipe at steady temperature obeys

    p1² − p2² = (f L / D) (ṁ / A)² R T

The *squares* of the pressures matter, because gas speeds up as it expands. Writing the flow as a Reynolds number, Re, collapses everything about the pipe into one constant:

    p1² − p2² = C · φ(Re),   C = L R T μ² / D³,   φ(Re) = f · Re²

The friction factor `f` is 64/Re for smooth, slow flow. For turbulent flow the code uses Haaland's formula.

**Height.** Oxygen is a little heavier than air, and the top of a tall building really does get less pressure. Using ψ = p² · exp(2 g z / R T) instead of p² makes height vanish from the equations exactly. A test integrates the raw differential equation up a riser and gets the same answer to 1e-6 kPa.

**A deliberate choice.** Real pipes jump from laminar to turbulent somewhere near Re = 2,300. Oxreach takes whichever of the two curves is *larger*. Both bend upwards (they are convex), and the larger of two convex curves is convex. The cost is a slightly pessimistic drop between about Re = 1,200 and 4,000, where ward pipes rarely sit under load. The benefit arrives in section 3.

## 2. The whole network as one hill

At every junction, flow in equals flow out plus what is drawn there. Each pipe's flow is an increasing function of the ψ drop across it. That makes the balance equations the slope of a single bowl-shaped function (Birkhoff and Diaz, 1956), so there is exactly one solution and Newton's method can always walk downhill to it.

- Each Newton step solves a symmetric positive definite system. Junctions are renumbered with **reverse Cuthill-McKee** so the matrix hugs its diagonal, and it is factored as LDLᵀ in **skyline** storage.
- The step is halved until the slope along it has turned by no more than a tenth. With a bowl, that alone guarantees progress, so the bowl's height is never computed.
- Two demand modes exist. `DEMAND_FIXED` draws every litre whatever happens, which keeps the maths convex for finding limits. `DEMAND_PRESSURE` lets devices starve below 280 kPa, which shows what would actually happen.

**Adjoints.** "How does the last bed's pressure change with each ward's demand?" looks like one solve per ward. Since the matrix is symmetric, a single extra back-substitution with the factor already in hand answers it for every ward at once. Another multiplication gives the sensitivity to every pipe's friction. Sections 3 and 4 live on this.

## 3. How many patients fit?

Choose whole numbers of patients per ward, as many as possible, so that no bed drops below the limit, no plant goes over its rating, and no room gets too rich in oxygen.

Two facts make it solvable:

1. **More demand never helps anyone.** So rounding a safe plan down keeps it safe.
2. **On a branching network the safe region is convex.** The ψ lost on the way to a bed is a sum of convex curves of the flows. Draw a line between two safe plans, and everything on it is safe.

So the curved boundary can be wrapped in flat cuts:

```
fractional plan  <- linear programme under the cuts so far
if the real network accepts it: stop
walk back towards today's demand until the first bed is just failing
add the tangent plane there (one adjoint solve per failing bed)
repeat
```

This is the *extended supporting hyperplane* method (Kronqvist, Lundell and Westerlund, 2016). When the fractional answer is pinned down, its total, rounded down, is a ceiling nothing can beat. Rounding the plan to whole patients and topping it up gives a floor. If they meet, the job is done and **proven**. If not, branch on a ward whose share isn't whole and repeat inside each half.

A plan is only ever accepted after a full network solve. A bad cut could cost optimality but never safety.

**What "proven" covers.** It means proven for the model, on a branching network with one plant, within ordinary floating-point accuracy. With rings, the safe region needn't be convex, so the program says "best found". In testing it still matched exhaustive search on all 48 ringed cases. An earlier version missed by 0.03 kPa on one ring, which is why a final pass tries moving patients one at a time.

`place N` asks for the best worst-bed pressure with exactly N patients. It raises the limit by bisection until N no longer fit.

## 4. Learning the real pipes

Each pipe gets a friction multiplier e^θ, with a prior belief that θ is about 0 ± 0.25. Each plant gets a set-point error of 0 ± 3 kPa. A load test is one noisy measurement that depends on many of them.

Most likely values come from **damped Gauss-Newton**. There are far fewer tests than pipes, so the algebra is arranged around a tests × tests matrix S = J P Jᵀ + R. The uncertainty left afterwards is P − P Jᵀ S⁻¹ J P, the **Laplace approximation**.

- **Is the fit believable?** The total misfit should follow a chi-squared distribution with one degree of freedom per test.
- **Which reading is wrong?** Each misfit is divided by the spread it *should* have. The largest such number names the suspect. Power grids find bad meters the same way.
- **Which test next?** The gain from a test can be worked out before doing it, because in a linearised model the new error bar doesn't depend on the reading. `nexttest` ranks wards and flows by how much they would shrink the error bar on the weakest bed, and marks tests that would push a bed below the limit today.

It deliberately doesn't try to locate leaks or blockages. It only says how each pipe's friction compares with the drawing.

## 5. Rare failures without millions of runs

Demand varies for the whole hospital and for each ward, and friction varies within what calibration left open. If the answer is 1 in 20,000, plain simulation needs millions of solves.

**Subset simulation** (Au and Beck, 2001) goes in stages. Run 1,000 random days and keep the worst 100. Their margin becomes a stepping stone with probability 1/10. Grow 1,000 new days from those 100 that are all at least that bad, keep the worst 100 again, and continue. Five stages of 1/10 reach 1 in 100,000 with about 5,000 solves.

New days are grown with x' = √(1−s²) x + s·ξ, where ξ is fresh random noise. This step leaves the normal distribution unchanged in any number of dimensions. Eight independent repeats give the error bar.

The average of the failing days shows *what they had in common*. In the example it is a heavy day in the high dependency unit (+1.9 standard deviations), then a heavy day overall.

**A bug worth remembering.** The step size `s` adapts while the chains run. The first version processed chains in order, worst days first, so the step learnt from an unrepresentative sample, and answers came out 7 to 13 % high. One run's error bar hid it. Averaging hundreds of runs against an exact answer showed it, and shuffling the chains fixed it. `test_subset_bias` now guards it.

## 6. Ice

A vaporiser is a bank of finned tubes warmed only by the air. Frost grows on the fins, insulates them and narrows the gaps. The tube is cut into 100 segments. In each, the frost surface temperature is found where heat arriving equals heat leaving:

    h·b·(Ta − Ts) + (frost forming)·L = (Ts − Tf) / (1/h_in + d/k)

Frost thickness `d` then grows over a two-minute step, and the oxygen is carried to the next segment with the exact exponential for constant conditions. Frost density follows Hayashi (1977) and its conductivity follows Yonko and Sepsy (1967).

The bank is "iced" when gas leaves below −20 °C, an assumed cut-off. `frost_capacity` finds the flow that lasts exactly one changeover period, and the rest of the program uses that instead of the rating. The frost formulas were fitted on warmer surfaces than these fins, so take the hours as an estimate.

## 7. The smaller models

- **Rooms.** In a well-mixed room fed A litres a minute of useful fresh air and Q of oxygen, the level settles at (0.2095 A + Q) / (A + Q). `mixing` scales down the air changes, since real rooms mix badly.
- **Failures.** Each pipe and plant is switched off in turn and the network solved again.
- **Upgrades.** Every affordable combination is tried, up to 1,024, with a full surge search each. Only combinations that beat everything cheaper are shown.

## C ideas worth knowing

- **Fixed tables instead of lists.** `Model` holds arrays with a hard maximum. No pointers inside means it can be copied with `=`, which is how `model_apply` tries an upgrade. Overflow is one check in the parser.
- **Function pointers with a context.** `subset_simulation` takes `double (*)(void *ctx, const double *u)`, so the same code runs on a hospital and on a formula with a known answer. That is what made the bias test possible.
- **`const` as documentation.** `const Net *` means "reads the factor". A plain `Net *` means "will solve and overwrite it".
- **X-macro style helpers.** `FINDER(...)` writes five near-identical lookup functions once.
- **Embedding files.** `tools/embed.c` turns the font and stylesheet into arrays at build time, so the binary stands alone.
- **`open` flags as security.** `O_NONBLOCK` before `fstat` stops a FIFO from hanging the program. `O_NOFOLLOW` without `O_TRUNC` means nothing is erased until we know what the file is.

## Trade-offs

| Choice | Gives | Costs |
|---|---|---|
| Steady flow | Microsecond solves, proofs | No view of swings lasting seconds |
| Larger of two friction curves | Convexity | Slight pessimism at low flow |
| Constant 20 °C | One simple law | Cold gas near the vaporiser is ignored |
| Laplace posterior | Instant error bars | Wrong for strongly curved problems; coverage was 94.6 % here |
| Own linear programme | No dependencies | Slower than a commercial solver at 40 wards |
| Demand as a continuous spread | Smooth rare-event search | Doesn't simulate single arrivals |

## Interview questions

**Why solve for squared pressure and not pressure?**
The gas law is linear in p². The sum around any route becomes simple, height drops out with one scaling, and the balance equations become the slope of a convex function.

**Your optimiser handles a nonlinear network with a linear programme. Why is that allowed?**
On a branching network the safe region is convex, so every tangent plane has the whole region on one side. The programme therefore never excludes a safe plan and its optimum is an upper bound. When the real network accepts a plan that reaches the bound, nothing better exists.

**What breaks if the network has a loop?**
Flow can split and re-split as demand moves, so the pressure lost at a bed need not be a convex function of demand. A tangent might cut off a good plan. Plans are still checked by a full solve, so the answer stays safe, but it isn't proven best and the program says so.

**How do you know a rare-event estimate is right when you can't simulate it directly?**
Three ways: a problem with a closed-form answer, a network where the event is just common enough for plain simulation, and many repeats to expose bias that one error bar hides. The third one found a real bug.

**Why not a general optimisation library?**
It would be faster on big cases. Here the problems are small, and a dependency-free binary is easier to install and audit in a hospital. The structure (no negative coefficients, and nobody extra is always feasible) also removes the hardest part of a simplex code, which is finding a starting point.

## Three ways to extend it

1. **Time.** Add pipe volume and solve for the swing after a sudden demand, to size the alarm delay.
2. **Robust placement.** Choose the plan that keeps risk under a target across the calibration's uncertainty, not only at its best estimate.
3. **Medical air and vacuum.** The same network code with other gas constants; vacuum needs a different device curve.

## References

- HSSIB, *Oxygen issues during the COVID-19 pandemic*, investigation report. [hssib.org.uk](https://www.hssib.org.uk/patient-safety-investigations/oxygen-issues-during-covid-19-pandemic/investigation-report/)
- NHS England, *Performance of healthcare cryogenic liquid oxygen systems* (C0871, 2021). Load-test flows and the 3.7 bar stopping point. [PDF](https://www.england.nhs.uk/wp-content/uploads/2021/11/C0871_Performance-of-healthcare-cryogenic-liquid-oxygen-systems_18112021.pdf)
- NHS England, *Health Technical Memorandum 02-01, Medical gas pipeline systems, Part A*. Ward design flows. [PDF](https://www.england.nhs.uk/wp-content/uploads/2021/05/HTM_02-01_Part_A.pdf)
- ASHE, *How to size a medical gas system for Covid 19 emergency units* (2020). The pressure-loss table. [PDF](https://www.ashe.org/system/files/media/file/2020/04/MedGasSizing-updated.pdf)
- S. E. Haaland, "Simple and explicit formulas for the friction factor in turbulent pipe flow", *J. Fluids Engineering* 105 (1983).
- G. Birkhoff and J. B. Diaz, "Non-linear network problems", *Quarterly of Applied Mathematics* 13 (1956).
- M. Collins et al., "Solving the pipe network analysis problem using optimization techniques", *Management Science* 24 (1978).
- E. Cuthill and J. McKee, "Reducing the bandwidth of sparse symmetric matrices", *Proc. ACM National Conference* (1969).
- J. Kronqvist, A. Lundell and T. Westerlund, "The extended supporting hyperplane algorithm for convex mixed-integer nonlinear programming", *J. Global Optimization* 64 (2016).
- S.-K. Au and J. L. Beck, "Estimation of small failure probabilities in high dimensions by subset simulation", *Probabilistic Engineering Mechanics* 16 (2001).
- I. Papaioannou et al., "MCMC algorithms for subset simulation", *Probabilistic Engineering Mechanics* 41 (2015).
- Y. Hayashi et al., "Study of frost properties correlating with frost formation types", *J. Heat Transfer* 99 (1977).
- J. D. Yonko and C. F. Sepsy, "An investigation of the thermal conductivity of frost while forming on a flat horizontal plate", *ASHRAE Transactions* 73 (1967).
- D. M. Murphy and T. Koop, "Review of the vapour pressures of ice and supercooled water", *Q. J. Royal Meteorological Society* 131 (2005).
