# How Unaverage works

## The idea in one paragraph

An overpayment debt is a function of *when* money was earned. The documents rarely say exactly when, but they do rule a lot out: the annual total is fixed, some pay periods are known exactly, a net deposit pins a gross pay to within a dollar or two, and nobody earns more than a day's wage in a day. Every such fact is a linear constraint, so the histories that fit the documents form a **polytope**. Within it, the debt is a **piecewise-linear function**. That turns "is this debt right?" into three questions with mathematical answers:

1. What are the smallest and largest debts on the polytope? (mixed-integer programming, exact)
2. How plausible is each debt? (Monte Carlo over the polytope with a prior and the person's declarations)
3. Which documents decide the answer? (LP dual values, and the pay periods where the extreme histories differ most)

## Architecture

```mermaid
flowchart LR
  A[case.toml] --> B[evidence.py<br/>parse and validate]
  R[rules.py<br/>income test, withholding,<br/>static audit] --> B
  B --> C[model.py<br/>evidence polytope]
  C --> D[model.py<br/>exact bounds:<br/>perspective and multiple-choice MILPs]
  D --> L[lp.py<br/>bounded primal and dual simplex,<br/>warm-started branch and bound]
  C --> E[sampler.py<br/>hit-and-run MCMC,<br/>Gamma prior, declaration likelihood]
  E --> L
  D --> F[analysis.py<br/>verdict, what-if, requests]
  E --> F
  F --> G[report.py<br/>terminal charts, HTML]
  S[synth.py<br/>claimants with known truth] --> V[validate.py<br/>study and benchmark]
  V --> D
  V --> E
  H[cli.py] --> F
  H --> V
```

## File tour

| File | Lines | What it does |
|---|---:|---|
| `rules.py` | ~270 | `IncomeTest` (maximum rate, thresholds, tapers) compiled to exact breakpoints and slopes; `Withholding` (ATO-style `round(a·x − b)` on weekly-equivalent whole dollars) with exact inversion from net to every possible gross; `audit` for effective marginal rates and traps. |
| `evidence.py` | ~330 | Safe reading (regular files ≤ 1 MB), TOML parsing, strict validation with unknown-key rejection, generation of pay periods (weekly, fortnightly, calendar-monthly) clipped to employment. |
| `model.py` | ~590 | Builds the polytope, then the exact bound MILPs, the per-fortnight income ribbon, averaging, and the infeasibility explanation. |
| `lp.py` | ~420 | The LP and MILP engine, written from scratch on NumPy. |
| `sampler.py` | ~480 | Chebyshev-centre start, null-space coordinates, hit-and-run with transfer and adapted Gaussian directions, slice and truncated-normal line samplers, Gamma prior, declaration likelihood, R-hat and ESS. |
| `analysis.py` | ~130 | Verdict logic, what-if payslips, payslip request ranking. |
| `report.py` | ~310 | Text tables, ribbon chart, histogram, and the HTML report with hashed CSP and inline fonts. |
| `synth.py`, `validate.py`, `cli.py` | ~550 | Synthetic claimants, the validation study, the benchmark, the command line. |

## Key concepts

**Pieces.** The unknowns are `x[v]`: the gross pay earned in *one pay period* of *one employer* on days falling in *one benefit fortnight*. A weekly pay period lies in one or two fortnights, and a monthly one in two or three. The fortnight's income is `y_f = Σ x[v] over pieces in f + other income`.

**Attribution modes.** `earned` (pre-2020 Australian practice: income counts when the work was done) leaves each piece free between 0 and `days × max_daily`. `apportioned` (the 2020 income-apportionment rule: a pay period's pay is spread evenly over its days) adds equalities `x[v]·days(period) = days(v)·Σ x[period]`.

**Evidence rows.** The annual total gives `Σ x[employer] = T`. A payslip gives `Σ x[period] = g`. A deposit gives `g_lo ≤ Σ x[period] ≤ g_hi`, where `[g_lo, g_hi]` is the hull of every gross whose net pay equals the deposit.

**Inverting withholding.** Withholding depends only on the weekly-equivalent *whole-dollar* amount `d`. For each `d` there is at most one gross `g = net + deductions + W(d)`, and it is valid if it maps back to `d`. Because of rounding, net pay is *not* monotone at cent resolution: it can drop by up to a dollar when earnings cross a dollar. So more than one gross can match, which is why all candidates are enumerated instead of bisecting.

**The payment curve.** `p(y) = max(0, base − R(y))`, where `R` is convex and piecewise linear. On `[0, cutoff]`, `p` is concave (slopes 0, −0.5, −0.6…), and beyond the cutoff it is flat at zero. The debt is `D(y) = Σ_f paid_f − p(y_f)`.

## The algorithms

### Exact bounds

*Smallest debt* means maximising `Σ p(y_f)`, a sum of functions that are concave and then flat. That is non-convex because of the kink at the cutoff. Each fortnight is either **paid** (income below the cutoff, `p = q(y)` with `q` concave, written as the minimum of its lines) or **cut off** (`p = 0`, income at or above the cutoff). The disjunction is modelled by its convex hull, the **perspective formulation** (Balas 1979; Ceria and Soares 1999): `y_f = y1 + y0`, `y1 ≤ cut·w`, `cut·(1−w) ≤ y0 ≤ ymax·(1−w)`, `t ≤ a_k·w + s_k·y1` for every line. This needs one binary per fortnight, and *only* for fortnights whose exact income range straddles the cutoff.

*Largest debt* means minimising a concave-then-flat sum, which needs a choice of piece in every fortnight. The **multiple-choice (disaggregated convex combination) formulation** (Vielma, Ahmed and Nemhauser 2010; Vielma 2015) uses `y_f = Σ_k y_fk`, `l_k·w_fk ≤ y_fk ≤ u_k·w_fk`, `Σ_k w_fk = 1`. Only the pieces that meet the fortnight's exact income range are created. As a cross-check, the incremental (delta) formulation is also implemented and the tests confirm both give the same answer.

Both formulations are locally ideal: each fortnight's LP relaxation is the convex or concave envelope of its payment curve over its range. That is why the per-fortnight income range (the "ribbon", `2F` LPs) is computed first: a tighter range gives a tighter envelope.

**Branch and bound** (Land and Doig 1960) runs best-first on the most fractional binary. Every child differs from its parent by one variable bound, so the parent's optimal basis stays *dual* feasible. The child is re-optimised by the **bounded dual simplex method** (Lemke 1954; Koberstein 2005), usually in a handful of pivots. A **heuristic** turns every node's LP point `x` into an achievable debt (its true `D(y(x))`), which gives strong incumbents early. If a limit stops the search, the returned *proven* bound is still valid (the best open node's relaxation), and the report shows a proven range.

**The LP engine** is a bounded-variable simplex method (Chvátal 1983, ch. 8): bounds `l ≤ x ≤ u` live in the ratio test, not as rows. It uses two phases with artificials, Dantzig pricing with a switch to **Bland's rule** (Bland 1977) after 30 degenerate pivots so it cannot cycle, and a full refactorisation every 150 pivots. Dual values `y = c_B·B⁻¹` are reported per row.

**Which evidence matters.** After branch and bound, the binaries are fixed at the optimum and the LP is re-solved. Its dual value on each evidence row is the change in the extreme debt per dollar of that evidence (e.g. `+0.6` on an annual total: each extra dollar the tax office reports adds 60 cents to the worst-case debt). Pay periods are also ranked by how differently the two extreme histories fill them. Those are the payslips worth asking an employer for.

**Contradictory evidence** is explained by **Chinneck's deletion filter** (Chinneck and Dravnieks 1991). It drops evidence groups one at a time and keeps a group dropped if the rest is still infeasible. What survives is an irreducible infeasible subset: every member is needed for the contradiction.

### The posterior

**Coordinates.** An SVD null-space basis `N` of the equality rows gives free coordinates `z` with `x = x₀ + N z`. The start `x₀` is the **Chebyshev centre**, the largest ball inside the polytope within that subspace (an LP; Boyd and Vandenberghe 2004, §8.5). If the ball has zero radius, inequalities that are tight everywhere are detected (each by an LP, only among those tight at the centre) and moved to the equalities.

**Hit-and-run** (Smith 1984): choose a direction, find the chord through the current point, and draw from the target restricted to the chord. Directions come from a fixed, symmetric mixture: *local transfers* between two pieces of one employer in the same or neighbouring fortnights, *any transfers* within one employer, and Gaussian directions shaped by the warm-up covariance (adaptation stops before sampling, so the kernel is fixed and the target is invariant). Each direction law, with exact line sampling, leaves the target invariant, and so does their mixture.

**Priors.**
- `gamma` (default, empirical Bayes): if each day's pay has mean `μ` and variance `v`, a piece of `d` days is approximately Gamma(`α·d`, `β`) with `α = μ²/v` and `β = μ/v`. Independent Gammas conditioned on their total are a **Dirichlet** split, so `α` is literally how lumpy the work is. `μ` comes from the annual total. `v` is estimated from documented pay periods (`Σ(g − dμ)² / Σd`) and shrunk towards a "lumpy casual work" default (day-level CV 1.6) with weight `n/(n+3)`.
- `flat`: uniform on the polytope.
- `steady`: a Gaussian random-walk penalty on fortnight-to-fortnight changes. This is the smoothness assumption hidden in averaging, kept so you can see what it does. Along a chord it is a truncated normal, drawn exactly by inversion, or in far tails by Robert's (1995) exponential rejection sampler.

**Declaration likelihood.** Each fortnight's report `d_f` is either right up to noise (Normal, sd `$25 + 0.1·d_f`, because pay is often estimated before payday) or, with probability `π = 0.15`, short by an Exponential amount whose mean is set from the gap between the documented totals and the declarations. Mixing the two is a `logaddexp`. This is what lets the posterior tell an honest casual worker (declarations add up to the totals) from someone who under-reported (they don't).

**Line sampling** for the `gamma` prior and the likelihood uses **slice sampling with shrinkage** (Neal 2003) on the bounded chord. It needs no stepping out, and it is exact for any density.

**Diagnostics.** Split R-hat (Gelman et al. 2013) and effective sample size by Geyer's (1992) initial monotone sequence, with autocorrelations by FFT. Chains start at different mixes of the declaration-nearest history (an L1-projection LP) and the centre, so R-hat can detect non-convergence.

## Python features used, simply explained

- **`dataclasses`** for plain records (`Case`, `Bound`, `Posterior`) with type hints. `frozen=True` makes rules immutable once validated.
- **`tomllib`** (standard library since 3.11): a TOML parser that only builds dicts and lists, so it is safe on untrusted files.
- **NumPy** linear algebra: `np.linalg.svd` for the null space, `inv` for refactorisation, `np.outer` for rank-one pivots, and FFT for autocorrelation.
- **`heapq`** for best-first branch and bound. Dataclasses with `order=True` compare nodes by bound.
- **`importlib.resources`** to read the bundled fonts from inside the package.
- **`os.open(..., O_NOFOLLOW)`** so a report can never be written through a symlink.

## Trade-offs

- **Own solver vs. a library (HiGHS).** Writing the simplex and branch and bound made warm starts, duals and the payment-curve heuristic first-class, kept NumPy as the only dependency, and gave everything a test. A professional solver would be faster on two-year, three-employer files. During testing, the brute-force enumeration even caught a case where SciPy's MILP interface stopped at a worse point.
- **Bounds vs. posterior.** The bounds assume nothing beyond the documents, so they are what holds up in a dispute. The posterior is more informative but depends on a prior. Both are shown, and the verdict is based on the bounds.
- **Gap tolerance.** Branch and bound prunes nodes that cannot improve by more than half a cent. Under a time limit it reports a proven range instead of a single number.
- **Sampling-only simplifications.** Deposit intervals narrower than $2 are treated as equalities when sampling (thin slabs mix badly), but never for the bounds.
- **Not modelled:** working credit or income bank balances, partner income, assets tests, and multi-rate payments within a fortnight. Each is a further linear or mixed-integer layer.

## Interview questions

1. **Why can't you bisect to invert withholding?**
   Net pay isn't monotone at cent resolution. Withholding is computed on whole weekly dollars and rounded, so crossing a dollar can raise withholding by a whole dollar while gross rises by a cent. Enumerating each whole-dollar band gives at most one candidate per band, and all of them, exactly.

2. **Why do the minimum and maximum debt need different formulations?**
   The minimum maximises a concave-then-flat payment, where the only non-convexity is the cutoff kink, so one on/off switch per fortnight (the perspective hull) is enough. The maximum *minimises* a concave function, so every kink is a choice and you need a multiple-choice formulation. Using each formulation where it is tight keeps branch and bound small.

3. **Why is warm-starting with the dual simplex valid after branching?**
   Changing a variable's bound leaves the basis and the reduced costs unchanged, so the parent's optimal basis is still dual feasible. Only primal feasibility breaks, and that is exactly what the dual simplex restores.

4. **Is hit-and-run with a changing direction distribution still correct?**
   Only if the distribution is fixed while samples are kept. Directions adapt during warm-up only. After that, each kernel (a fixed direction law plus exact sampling on the line) is reversible with respect to the target, and so is a fixed mixture of them.

5. **Why does a "steady earnings" assumption manufacture debts?**
   The payment is concave in income below the cutoff and flat above it. Spreading a lumpy year evenly moves money from fortnights above the cutoff (where it cost nothing) into the taper (where it costs 50-60 cents a dollar). This is Jensen's inequality working against the claimant, and the validation shows it as false debts for honest people.

## Extension ideas

1. **Working credit and income banks**: a running balance that offsets income in later fortnights, modelled as extra linear state per fortnight with min/max handled by the same perspective technique.
2. **Value of information for document requests**: replace the extreme-history ranking with an expected reduction in the bound width or posterior variance per requested payslip, computed by re-solving with simulated payslip values.
3. **A browser version** compiled with Pyodide, so an advocate can analyse a file without it ever leaving their laptop, with the same hashed-CSP report.

## References

- Balas, E. (1979). Disjunctive programming. *Annals of Discrete Mathematics* 5.
- Bland, R. G. (1977). New finite pivoting rules for the simplex method. *Mathematics of Operations Research* 2(2).
- Boyd, S. and Vandenberghe, L. (2004). *Convex Optimization*, §8.5 (Chebyshev centre).
- Ceria, S. and Soares, J. (1999). Convex programming for disjunctive convex optimization. *Mathematical Programming* 86.
- Chinneck, J. W. and Dravnieks, E. W. (1991). Locating minimal infeasible constraint sets in linear programs. *ORSA Journal on Computing* 3(2).
- Chvátal, V. (1983). *Linear Programming*, ch. 8 (bounded variables).
- Gelman, A. et al. (2013). *Bayesian Data Analysis*, 3rd ed. (split R-hat).
- Geyer, C. J. (1992). Practical Markov chain Monte Carlo. *Statistical Science* 7(4).
- Koberstein, A. (2005). *The dual simplex method, techniques for a fast and stable implementation*. PhD thesis, Paderborn.
- Land, A. H. and Doig, A. G. (1960). An automatic method of solving discrete programming problems. *Econometrica* 28(3).
- Lemke, C. E. (1954). The dual method of solving the linear programming problem. *Naval Research Logistics Quarterly* 1(1).
- Neal, R. M. (2003). Slice sampling. *Annals of Statistics* 31(3).
- Robert, C. P. (1995). Simulation of truncated normal variables. *Statistics and Computing* 5.
- Smith, R. L. (1984). Efficient Monte Carlo procedures for generating points uniformly distributed over bounded regions. *Operations Research* 32(6).
- Vielma, J. P., Ahmed, S. and Nemhauser, G. (2010). Mixed-integer models for nonseparable piecewise-linear optimization. *Operations Research* 58(2).
- Vielma, J. P. (2015). Mixed integer linear programming formulation techniques. *SIAM Review* 57(1).
- Royal Commission into the Robodebt Scheme (2023). *Report*. Commonwealth of Australia.
- *Amato v Commonwealth of Australia*, Federal Court of Australia, VID611/2019, consent orders 27 November 2019.
- Social Security Guide (Department of Social Services), allowance income test and income apportionment provisions.
