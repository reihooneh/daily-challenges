# How Moatwise works

Moatwise answers one question, "when does this sandcastle fall?", by joining three pieces of
engineering that are normally used for embankments and dams: unsaturated soil mechanics (why damp
sand is strong), groundwater flow (where the water goes), and slope stability (what slides when the
strength runs out). A reliability layer and a design layer sit on top.

## Architecture

```mermaid
flowchart LR
    F[castle.txt] --> C[Config<br/>whitelist, bounds, UTF-8, no symlinks]
    C --> S[Soil<br/>van Genuchten, Mualem, Lu-Likos suction stress]
    C --> P[Profile<br/>cross-section polyline]
    S --> M[Moisture<br/>Richards' equation, Celia Picard, IC0-CG]
    P --> M
    M --> G[Ground.Moist<br/>strength and weight at any point]
    G --> SL[Slope<br/>Bishop and Fellenius slices]
    SL --> SE[Search<br/>grid + Nelder-Mead]
    SE --> A[Analysis<br/>factor of safety through time]
    A --> R[Reliability<br/>FORM, importance sampling, Monte Carlo]
    A --> D[Design<br/>golden section, bisection]
    A --> O[Render / HtmlReport / Main]
    R --> O
    D --> O
```

Data flows one way: the moisture solver knows nothing about stability, the stability engine sees
only the `Ground` interface, and the reliability and design layers only call `Analysis.run`. That
is what lets the tests swap in a uniform textbook soil, or a material whose Richards' equation is
plain diffusion, and compare with exact answers.

## File tour

| File | Lines | Role |
|---|---|---|
| `Soil.java` | ~140 | Retention curve, conductivity, suction stress, apparent cohesion, unit weight, best water |
| `Hydraulics.java` | ~30 | What the water solver needs from a material: theta(h), C(h), K(h) |
| `Profile.java` | ~65 | The castle's surface y = S(x), with vertical faces and moats |
| `Moisture.java` | ~420 | Richards' equation on a grid, evaporation, tide, IC(0)-preconditioned CG, lookup tables |
| `Ground.java` | ~60 | Strength and weight at a point: uniform (for textbook tests) or from the moisture field |
| `Slope.java` | ~130 | Circle geometry and Bishop / Fellenius factors of safety |
| `Search.java` | ~165 | Critical circle: grid, warm starts, Nelder-Mead |
| `Analysis.java` | ~90 | Steps the water, searches at each checkpoint, finds collapse times |
| `Reliability.java` | ~250 | FORM with HLRF, importance sampling, Monte Carlo, the castle limit state |
| `Design.java` | ~130 | Water-mix table, tallest wall, best mix, tallest castle |
| `Config.java` | ~210 | Strict parser for castle files |
| `Render.java`, `HtmlReport.java` | ~400 | Text map and timeline; the HTML report with SVG charts |
| `Main.java`, `Bench.java` | ~340 | Command line and benchmark |
| `tests/moatwise/Tests.java` | ~480 | 216 checks, no framework |

## Key concepts, simply

**Suction.** Water clings to sand grains and forms little bridges where grains touch. The water in
those bridges is under tension (negative pressure, measured as a "head" h in metres of water), and
that tension pulls the grains together. The drier the sand, the stronger the tension in each
bridge, but the fewer bridges there are.

**Suction stress.** Lu and Likos (2006) showed that the strength-giving stress is
sigma_s = (suction) x (effective saturation Se). Suction grows as Se falls, Se falls by definition,
so the product rises from zero (saturated) to a peak and falls back to zero (dry). That hump is the
sandcastle builder's experience in one formula. With friction angle phi, it acts as an apparent
cohesion c = sigma_s tan(phi).

**Water retention** (van Genuchten 1980). Se = [1 + (alpha |h|)^n]^(-m), m = 1 - 1/n. alpha is
roughly the inverse of the height water climbs above a water table (bigger for coarser sand), and n
sets how sharply the sand empties. Conductivity follows Mualem (1976):
K = Ks Se^0.5 [1 - (1 - Se^(1/m))^m]^2, which falls by orders of magnitude as sand dries, so a dry
crust protects the wet core.

**Factor of safety.** Pick a candidate slip surface; the factor of safety is how much stronger the
sand along it is than it needs to be to hold the block above it. Below 1, it slides. The castle's
factor of safety is the lowest over every possible surface: the critical one.

**Reliability index.** Instead of one answer for guessed inputs, ask how far (in standard
deviations) the inputs must stray from their best guesses before the castle falls. That distance is
beta; P(fall) is about Phi(-beta).

## The maths and algorithms

### Richards' equation, mixed form

Water conservation with Darcy's law, where the driving potential is pressure head plus height:

    d theta(h) / dt = div( K(h) grad(h + y) ) - E

Moatwise discretises it with square cells (finite volumes), backward Euler in time, and the
modified Picard iteration of **Celia, Bouloutas and Zarba (1990)**: at Picard step m,

    C(h^m) (h^{m+1} - h^m) + theta(h^m) - theta^n = dt [ div(K(h^m) grad h^{m+1}) + dK/dy ] - dt E

where C = d theta / dh. Two properties make this the right form:

- It updates **theta**, so on convergence the water books close exactly (the README's 10^-16).
  The pure h-form loses mass; the pure theta-form breaks down near saturation.
- The flux is written with grad(h + y), so a hydrostatic profile (h + y constant) has exactly zero
  flux. An earlier draft of Moatwise used the theta-form with a capped diffusivity, and a still
  water table drained by 0.18 in water content in an hour; the test now demands a drift below 10^-6.

Each Picard step is a symmetric positive-definite five-point system (face conductivities are
arithmetic means). It is solved by conjugate gradients preconditioned with **incomplete Cholesky
IC(0)** (Meijerink and van der Vorst 1977), which on this stencil has the same sparsity as the
matrix and cut iterations by about 3x against a Jacobi preconditioner. theta(h), C(h) and K(h) are
tabulated once on 8,193 points spaced evenly in log-suction, because each van Genuchten call costs
several `pow()`s and the solver needs millions.

Boundary conditions: cells below the tide level and the bottom row are held at hydrostatic head
from the table (the tide is the M2 constituent, period 12.42 h). Faces open to the air lose water
at the evaporation rate times min(1, Se/0.3): the "stage two" slowdown once the surface can no
longer be supplied from inside (a common bucket model of soil evaporation).

### Bishop's simplified method

For a circle through the surface, the sliding block is cut into 40 vertical slices. Slice i has
weight W (integrated through the moisture field, plus any standing moat water), base angle alpha,
width b, apparent cohesion c and pore pressure u at its base. Moment equilibrium about the centre,
with vertical force equilibrium on each slice and horizontal interslice forces (**Bishop 1955**):

    F = sum[ (c b + (W - u b) tan phi) / m_alpha ] / sum[ W sin alpha ],
    m_alpha = cos alpha + sin alpha tan phi / F

F appears on both sides, so it is found by fixed-point iteration from F = 1 (converges in a handful
of steps). m_alpha is kept above 0.2, after **Whitman and Bailey (1967)**, because it can approach
zero at the toe of steep slips and blow the answer up. The ordinary method (**Fellenius 1936**),
F = sum[c l + (W cos alpha - u l) tan phi] / sum[W sin alpha], is computed on the same circle as a
cross-check; with phi = 0 the two are algebraically identical, which a test confirms on 200 random
circles.

### The critical circle

Circles are parameterised by where they enter and leave the surface (x_a, x_b) and how far the
centre sits above the chord (t chord lengths along its normal). This guarantees every candidate
actually cuts the surface at both ends. A grid (24 x 24 x 12 at normal setting) finds the right
valley; **Nelder-Mead** (Nelder and Mead 1965) polishes the best four. Between checkpoints the
previous critical circle is passed as a warm start and the grid is halved. Slips thinner than
`min_slip_m` are ignored: a dry cohesionless skin always "fails" at tan phi / tan beta, but that is
ravelling, not collapse.

Checks: **Taylor's (1948) stability chart** for frictionless soil (stability numbers 3.83, 4.57,
5.24 for 90, 75 and 60 degree cuts, all within 3%), **Culmann's** planar wedge for a vertical cut
with friction (critical height 4c/gamma tan(45 + phi/2)), and a 163,800-circle brute force that the
normal search matches to within 0.3%.

### FORM, the design point and importance sampling

Each uncertain input X_i is mapped to a standard normal U_i (normal: X = mu + sigma U; lognormal:
X = exp(lambda + zeta U)). The limit state is g = (lowest factor of safety over the afternoon) - 1.
The **Hasofer-Lind-Rackwitz-Fiessler** iteration (Hasofer and Lind 1974; Rackwitz and Fiessler 1978)

    u_{k+1} = [ (grad g . u_k - g(u_k)) / |grad g|^2 ] grad g

walks to the design point u*, the most probable failure combination. beta = |u*|, and
alpha_i^2 = (d g / d u_i)^2 / |grad g|^2 are the shares of the risk shown in the bar chart. A
simple halving line search keeps a bad step from running away.

**The envelope theorem gradient.** g is a minimum over circles and times. At the minimum, a small
change in an input changes g only through the factor of safety of the critical circle at the
critical time (the change in which circle is critical is second order). So the gradient freezes
the circle and the time, re-runs only the cheap moisture solver for each perturbed input, and skips
the expensive search. A test checks it against a full re-search finite difference.

FORM linearises g at u*, so it is then checked by **importance sampling** (Melchers 1989): draw u
from a unit normal centred on u*, weight each failure by phi(u) / phi(u - u*). Most samples land
near the failure surface, so tens of runs do the work of thousands. Plain Monte Carlo is available
with `--mc` for comparison; both are seeded per sample, so parallel runs are reproducible.

### Design searches

`bestMix` scans nine water contents, brackets the best, and refines by **golden-section search**
(the objective is the lowest factor of safety over the afternoon, which is unimodal in practice
but not guaranteed, hence the scan first). `tallest` bisects a height multiplier for the largest
castle that keeps `target_fs` throughout; `tallestWall` bisects the height of a vertical wall at a
uniform water content.

## Java features worth knowing

- **Records** (`Circle`, `Point`, `Var`, `Ground.Uniform`) for immutable data with free equals and
  toString; a record can implement an interface, which is how `Ground` has two implementations in a
  dozen lines.
- **Text blocks** (`"""`) hold the usage text, CSS and the benchmark castle.
- **Switch expressions** with arrows map `--method` strings to the enum without fall-through bugs.
- **`IntStream.parallel()`** spreads importance samples across cores; each sample gets its own
  `SplittableRandom` seeded from a root, so results do not depend on thread scheduling.
- **`LinkOption.NOFOLLOW_LINKS`** on both reading and writing makes the kernel refuse symlinks
  (O_NOFOLLOW), not just a check that could race.
- **Strict `CharsetDecoder`** with `CodingErrorAction.REPORT` refuses malformed UTF-8 instead of
  silently inserting replacement characters.

## Trade-offs

- **Plane strain.** A 2D cross-section is the standard slope-stability idealisation and keeps the
  water solver to thousands of cells. Round towers get extra support from hoop action, so the answer
  is conservative for them.
- **Circles only.** Non-circular slips (Spencer, Morgenstern-Price) would capture flatter mechanisms
  but need a much bigger search space.
- **Bishop on vertical faces.** With friction, Bishop's circle comes out about 15% below Culmann's
  wedge on a vertical wall; Fellenius matches the wedge to 1%. Moatwise keeps Bishop (the conservative
  side) and reports both on the critical circle.
- **Speed versus fidelity.** Reliability and design call the whole model dozens of times, so they use
  a coarser grid (2x cell, 3-minute steps, hourly checks). The benchmark shows the fast search within
  0.2% of brute force.
- **Search noise.** The minimum over discrete candidates is not perfectly smooth, so FORM accepts
  beta to about 0.05 rather than chasing noise.
- **Evaporation model.** A bucket model with a stage-two slowdown, not a full energy balance; the rate
  is an input with a spread.

## Interview questions

1. **Why does damp sand stand but dry or soaked sand does not?**
   Strength comes from suction stress = suction x saturation. Dry sand has huge suction in almost no
   water (Se near 0), soaked sand has plenty of water but no suction; the product peaks in between.

2. **Why the mixed form of Richards' equation and not the h-form or theta-form?**
   The h-form discretisation loses mass because C(h) dh is not exactly d theta; the theta-form
   cannot represent saturated cells, and capping its diffusivity breaks hydrostatic equilibrium.
   Celia's mixed form updates theta for mass balance and keeps grad(h + y) for equilibrium.

3. **Why does Bishop's factor of safety need iteration?**
   Each slice's base normal force depends on the mobilised shear, which depends on F. Writing
   vertical equilibrium per slice puts F inside m_alpha, so F = f(F) is solved by fixed point.

4. **How do you get gradients of a "minimum over circles" cheaply, and when does it fail?**
   Envelope theorem: freeze the minimiser, differentiate the objective at it. It fails at a switch
   between two nearly equal mechanisms, where the minimum has a kink; the FORM tolerance and the
   importance-sampling check cover that.

5. **Why check FORM with importance sampling, and why centre it on the design point?**
   FORM assumes the failure surface is flat at u*; curvature makes it over- or under-estimate.
   Sampling around u* puts most samples where failures happen, so the estimator's variance is
   far lower than plain Monte Carlo for the same runs (the test shows this).

## Extension ideas

1. **Three dimensions for towers**: an axisymmetric water solver and spherical or ellipsoidal slip
   surfaces (Hungr's 3D Bishop), so round towers get credit for hoop support.
2. **Measure instead of guess**: fit alpha and n from a cheap home test (how high water climbs in a
   jar of the sand, or how tall a column stands at known water) by Bayesian inference, and feed the
   posterior to `risk`.
3. **Wave run-up**: add a swash model that wets the castle's seaward face from outside and erodes
   the toe, to predict which side goes first when the tide comes in.

## References

- van Genuchten, M. Th. (1980). A closed-form equation for predicting the hydraulic conductivity of unsaturated soils. *Soil Sci. Soc. Am. J.* 44, 892-898.
- Mualem, Y. (1976). A new model for predicting the hydraulic conductivity of unsaturated porous media. *Water Resources Research* 12(3), 513-522.
- Lu, N. and Likos, W. J. (2006). Suction stress characteristic curve for unsaturated soil. *J. Geotech. Geoenviron. Eng.* 132(2), 131-142.
- Celia, M. A., Bouloutas, E. T. and Zarba, R. L. (1990). A general mass-conservative numerical solution for the unsaturated flow equation. *Water Resources Research* 26(7), 1483-1496.
- Meijerink, J. A. and van der Vorst, H. A. (1977). An iterative solution method for linear systems of which the coefficient matrix is a symmetric M-matrix. *Math. Comp.* 31, 148-162.
- Bishop, A. W. (1955). The use of the slip circle in the stability analysis of slopes. *Géotechnique* 5(1), 7-17.
- Fellenius, W. (1936). Calculation of the stability of earth dams. *Trans. 2nd Congress on Large Dams*, Washington.
- Whitman, R. V. and Bailey, W. A. (1967). Use of computers for slope stability analysis. *J. Soil Mech. Found. Div.* 93(SM4), 475-498.
- Taylor, D. W. (1948). *Fundamentals of Soil Mechanics*. Wiley.
- Nelder, J. A. and Mead, R. (1965). A simplex method for function minimization. *Computer Journal* 7(4), 308-313.
- Hasofer, A. M. and Lind, N. C. (1974). Exact and invariant second-moment code format. *J. Eng. Mech. Div.* 100(1), 111-121.
- Rackwitz, R. and Fiessler, B. (1978). Structural reliability under combined random load sequences. *Computers and Structures* 9(5), 489-494.
- Melchers, R. E. (1989). Importance sampling in structural systems. *Structural Safety* 6(1), 3-10.
- Pakpour, M., Habibi, M., Møller, P. and Bonn, D. (2012). How to construct the perfect sandcastle. *Scientific Reports* 2, 549 (the physics of wet-sand columns that inspired this).
