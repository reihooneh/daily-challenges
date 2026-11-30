# How Knifezone works

## The problem in one paragraph

A telescope mirror has to be a paraboloid to within about a ten-thousandth of a millimetre. Amateur mirror makers check it with Foucault's knife-edge test. A pinhole light sits near the mirror's centre of curvature, a razor blade cuts the returning beam, and a Couder mask exposes one pair of ring-shaped zones at a time. A sphere would go grey all at once. On a paraboloid each zone goes grey at a slightly different knife position, further back for outer zones, and those positions are what you write down. The job is to turn a handful of readings (tenths of a millimetre, scattered by a few hundredths) into the shape of the glass, then decide what that shape means for a star and what to polish next.

## Architecture

```mermaid
flowchart LR
    A[readings.py<br/>parse and validate the sheet] --> B[reduce.py<br/>readings to slopes to surface<br/>conic fit by Gauss-Newton]
    O[optics.py<br/>exact conic geometry] --> B
    B --> C[diffraction.py<br/>Hankel transform PSF<br/>Strehl at best focus]
    B --> D[figuring.py<br/>Preston footprints<br/>NNLS stroke plan<br/>rate calibration]
    C --> D
    B --> E[uncertainty.py<br/>bootstrap over reading sets]
    D --> E
    C --> E
    B & C & D & E --> F[render.py<br/>tables, text charts, SVG card]
    S[simulate.py<br/>exact-ray synthetic sheets] -. tests and bench .-> B
    F --> G[cli.py<br/>9 commands]
```

## File tour

| File | Role |
|---|---|
| `knifezone/optics.py` | Conic sag, slope and normal intercept; ideal knife readings for moving and fixed sources; equal-area zone radius |
| `knifezone/readings.py` | The input layer. A strict line grammar, range checks, safe file opening, and a writer that round-trips |
| `knifezone/reduce.py` | The core engine. Zonal reduction to a surface, piston and focus removal, RMS and P-V, transverse aberration, the conic fit, and the measurement operator used by calibration |
| `knifezone/diffraction.py` | Bessel J0/J1, Simpson quadrature, the pupil, Strehl ratio, golden-section best focus, PSF and encircled energy |
| `knifezone/figuring.py` | Circle-overlap pressure, Preston removal footprints, the Lawson–Hanson NNLS solver, an exhaustive reference solver, the planner, the Pareto sweep and calibration |
| `knifezone/uncertainty.py` | Bootstrap (or Gaussian) resampling pushed through the whole pipeline |
| `knifezone/simulate.py` | Mirrors with a known conic, turned edge, ring zone or any extra height change, read with exact (not linearised) ray geometry |
| `knifezone/render.py` | Zone table, text cross-section, bars and histograms, the SVG test card, the safe output writer |
| `knifezone/cli.py`, `bench.py` | Commands and the accuracy and timing benchmark |
| `tests/` | 87 tests: closed-loop accuracy, reference comparisons, statistics, hostile input |

## Key concepts, simply

- **Conic constant K.** One number describes the family of mirror shapes: 0 is a sphere, −1 a paraboloid, between them an ellipse ("undercorrected"), below −1 a hyperbola ("overcorrected").
- **Normal intercept.** Light from a moving-source tester retraces the surface normals, so a zone nulls where its normal crosses the axis. For a conic that point is `c(h) = z(h) + sqrt(R² − (1+K)h²) − R`, which gives the textbook `h²/2R` for a paraboloid.
- **Wavefront vs surface.** Light reflects, so a 10 nm bump on the glass is a 20 nm bump on the wavefront.
- **Strehl ratio.** The peak brightness of a star image divided by a perfect mirror's. 0.8 is the classic "diffraction-limited" line (Maréchal).
- **Preston's equation.** Polishing removes glass at a rate proportional to pressure × speed. Everything about where a stroke cuts follows from where the tool is, how fast it moves and how hard it presses.

Python features worth noticing: frozen `dataclass`es for value types (`StrokeSpec`, `Defects`); NumPy broadcasting builds the stroke footprint as a 3-D (radius × angle × time) array in one expression; `itertools.product` drives the exhaustive reference solver; `os.open` with `O_NOFOLLOW` plus `fstat` makes file checks race-free.

## The maths

### 1. Reduction (Texereau's zonal method, linearised exactly)

For a surface `z = z_t + e`, with target `z_t` and a small error `e`, the normal intercept changes by

```
δc ≈ e − h e′ / z_t′²   ⇒   e′(h) = −δc · z_t′(h)² / h
```

The `e` term is around 0.4 % of the second and is dropped. A fixed source doubles the readings paraxially, so its δ is halved first. The slope errors at the zones are joined piecewise-linearly (zero at the centre by symmetry, extended linearly past the last zone) and integrated by the trapezoid rule. The micrometer's unknown zero adds a slope proportional to `z_t′²/h ∝ h`, which is pure focus. So piston and focus are removed together by an area-weighted least-squares fit of `a + bρ²`. Linear extension past the last zone keeps that exact (a test checks that shifting every reading leaves the figure unchanged to 1e-9 nm). Zone radii are `sqrt((r₁² + r₂²)/2)`, the radius that halves the zone's area.

*Reference:* J. Texereau, *How to Make a Telescope*, 2nd ed., Willmann-Bell 1984, ch. IV.

### 2. Conic fit (Gauss-Newton)

The readings are modelled as `m_i = offset + s · c_K(h_i)` and fitted by Gauss-Newton on (offset, K). The steps are weighted by `1/SE²` when several sets give per-zone scatter, and `K` is clamped so the surface still reaches the edge. The covariance `(JᵀWJ)⁻¹`, scaled by the reduced χ², gives the standard error. A large χ² is a useful sign in its own right: it means no single conic fits, so there is a zone or a turned edge.

### 3. Star image (Hankel transform)

For a rotationally symmetric pupil the focal-plane field is

```
U(v) = ∫_ε¹ exp(i2πW(ρ)) J₀(vρ) ρ dρ
```

computed with Simpson's rule on 401 points over the clear annulus. J₀ and J₁ use the Abramowitz & Stegun 9.4.1–9.4.6 rational approximations (error below 1e-7; tested against the power series). Strehl is `|U(0)|²` relative to a perfect pupil, maximised over defocus by an 81-point scan followed by golden-section search. Encircled energy uses Parseval's theorem for the Hankel transform, so the normalisation is exact: `∫|U|² v dv = ∫|P|² ρ dρ`. Checked against the closed form `1 − J₀² − J₁²` (0.8378 inside the first dark ring) and the Maréchal approximation `exp(−(2πσ)²)`.

*References:* Born & Wolf, *Principles of Optics*, §8.5 and §9.1; Mahajan, *JOSA* 73 (1983) 860; Abramowitz & Stegun, *Handbook of Mathematical Functions*, §9.4.

### 4. Figuring plan (Preston + NNLS)

A stroke moves a tool disc of radius `a` along `c(t) = (L sin 2πkt, y₀ + W sin 2πt)` while the mirror turns. At each instant the pressure is the load divided by the overlap area of tool and mirror (the circle–circle intersection formula). If less than 30 % of the tool is on the glass, the tool would tip, so that part of the stroke is flagged and not counted. Speed is the stroke speed plus a small spin term. Averaging `p · v · [inside tool]` over time and angle gives a removal footprint `B_j(ρ)`. Footprints are scaled so the reference stroke (full-size tool, ⅓-diameter centre-over-centre) removes the stated nm per minute on average.

The plan solves

```
minimise  ‖ W^{1/2} (e − B t − c₀ − c₁ρ²) ‖² + μ‖t‖²   subject to t ≥ 0
```

Piston and focus are free (a slightly different radius of curvature costs nothing). They are removed exactly by projecting onto the orthogonal complement of their weighted span, found by QR. The weight is area (ρ) with a floor near the centre, so the plan cannot dig a small central hole that pure area weighting would barely notice. The bound-constrained problem is solved by Lawson–Hanson active-set NNLS, written out in full. Tests compare it with exhaustive search on random problems and check the KKT conditions (gradient zero on the active strokes and non-negative on the rest). Sweeping μ gives the time–quality curve.

*References:* F. W. Preston, *J. Soc. Glass Technology* 11 (1927) 214; C. L. Lawson & R. J. Hanson, *Solving Least Squares Problems*, 1974, ch. 23; R. A. Jones, "Optimization of computer controlled polishing", *Applied Optics* 16 (1977) 218.

### 5. Calibration through the measurement operator

`before − after` is what the zonal test *saw* change, and it cannot see detail inside the first zone. So the predicted removal `B t` is passed through the same operator first: take its slope at the zone radii, integrate piecewise-linearly, remove focus. Then a one-parameter least-squares fit gives the rate multiplier `k`. Without this step the example's true 0.70 came out as 0.44. With it, the result is 0.67 ± 0.04.

### 6. Uncertainty (bootstrap)

With three or more sets, whole sets are resampled with replacement, which keeps any correlation between zones within a set. Each resample is reduced, refocused and fitted again. With fewer sets, the zone means are perturbed by the stated tester noise. When a plan is given, the *same* minutes are applied to each resampled surface, so the interval shows how the plan you will actually carry out holds up against what you don't know.

*Reference:* Efron & Tibshirani, *An Introduction to the Bootstrap*, 1993.

## Trade-offs

- **Zonal, not full-aperture.** Couder zones see only a rotationally symmetric average. Astigmatism or a turned-down sector is invisible. That is the Foucault test's limit, not just the code's.
- **Linearised reduction, exact simulation.** The reduction drops the second-order `e` term. The simulator does not, so the tests measure what that approximation costs (a few nm at 6 zones, under 1 nm at 20).
- **Rigid-tool Preston model.** Real pitch laps flow, and pressure shifts under an overhanging tool. The footprints are a well-defined first model, which is why `calibrate` exists and why the advice is to do half a plan and test again.
- **NumPy only.** Writing out Bessel functions and NNLS keeps the dependency list to one pinned package, at the cost of a little speed.
- **Centre weight floor (0.25).** It trades a little predicted Strehl for not digging a central depression. `--centre-weight` changes it.

## Interview questions

1. **Why can you remove focus from the reduced surface without losing information?**
   The micrometer's zero is unknown. Adding a constant to every reading changes the slope by a term proportional to radius, which integrates to `ρ²`, exactly a focus term. Focus is also free in use, because you just refocus the eyepiece. So the data cannot determine it, and it would not matter if they could.

2. **Why is Strehl maximised over defocus instead of taken at the RMS-best focus?**
   RMS-best focus minimises wavefront variance, but the eye and the camera care about peak brightness. For aberrations larger than about λ/14 the two foci differ, and the Maréchal relation between them stops holding. The golden-section search finds the brightest focus directly.

3. **What does NNLS buy over ordinary least squares plus clipping negative minutes to zero?**
   Clipping gives a point that is generally not optimal: once one stroke is removed, the others should change to compensate. Lawson–Hanson keeps an active set and re-solves, which reaches the true constrained optimum. The KKT conditions in the tests prove it.

4. **Why bootstrap whole reading sets instead of individual readings?**
   Readings in one set share the tester's state: air currents, the observer's eye, temperature. Resampling whole sets keeps that correlation between zones. Resampling single readings would treat them as independent and give intervals that are too narrow.

5. **The first calibration attempt gave 0.44 when the truth was 0.70. What was wrong?**
   It compared a predicted change on a fine grid with an observed change that came through six zones. A sub-diameter stroke at the centre removed glass inside the first zone that the test could not see. Pushing the prediction through the same zonal operator compares like with like.

## Extension ideas

1. **Ronchi and Bath interferogram input.** Fit Zernike polynomials to a full-aperture test, so non-symmetric errors such as astigmatism can be reduced and planned for.
2. **A pitch-lap model.** Replace rigid-tool pressure with a viscoelastic lap that flows to the mirror (a Winkler foundation with relaxation), and fit its constants with `calibrate` across several sessions.
3. **Sequential experiment design.** Pick which zones to re-read, or which mask to use next time, to shrink the Strehl interval fastest, using the bootstrap covariance.
