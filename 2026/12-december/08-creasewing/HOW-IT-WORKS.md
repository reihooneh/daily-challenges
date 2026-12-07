# How Creasewing works

Creasewing answers one question a paper-aeroplane folder keeps asking: *why does this one swoop and stall, and what should I change?* It does it the way an aircraft designer would, in five steps: geometry → aerodynamics → flight dynamics → imperfect throws → optimisation.

## Architecture

```mermaid
flowchart LR
    F[".plane file"] --> P["design<br/>parser, limits,<br/>mass properties"]
    P --> V["vlm<br/>vortex lattice<br/>LU, 4 right-hand sides"]
    V --> M["flight<br/>Polhamus lift, drag, stall<br/>trim, modes, Dormand–Prince"]
    M --> C["montecarlo<br/>Latin hypercube throws<br/>bootstrap CIs"]
    C --> O["optimize<br/>multi-start Nelder–Mead<br/>grid reference"]
    O -->|new design| P
    M --> R["report<br/>terminal plots, HTML + SVG"]
    C --> R
    V --> K["check<br/>Helmbold, Richardson,<br/>phugoid vs simulation"]
    M --> K
    L["linalg<br/>LU, Faddeev–LeVerrier,<br/>Durand–Kerner"] -.-> V
    L -.-> M
```

## File tour

| File | What is in it |
|---|---|
| `cmd/creasewing/main.go` | The eight subcommands, flag checks, safe file writing |
| `internal/design/design.go` | The `.plane` parser with its limits, defaults, mass, CG and pitch inertia |
| `internal/design/write.go` | Writes a design back out (used by `tune -save`) |
| `internal/linalg/linalg.go` | 3-vectors, LU with partial pivoting, characteristic polynomial, polynomial roots |
| `internal/vlm/vlm.go` | Meshing, Biot–Savart horseshoes, the solve, derivatives, Glauert span efficiency |
| `internal/flight/model.go` | Aerodynamic coefficients at any angle, the equations of motion, trim |
| `internal/flight/sim.go` | Linearisation and modes, the Dormand–Prince integrator, touchdown |
| `internal/montecarlo/montecarlo.go` | Latin hypercube, Acklam's inverse normal, throws, quantiles, bootstrap |
| `internal/optimize/optimize.go` | Knobs, robust objective, Nelder–Mead, brute-force grid |
| `internal/check/check.go` | Reference comparisons shared by `validate` and the tests |
| `internal/report/*.go` | Terminal side view, histogram and tables; HTML template and SVG charts |

## Key concepts, simply

**Neutral point and static margin.** Every wing has a point where extra lift "acts" when the angle of attack changes: the neutral point. If the centre of gravity is in front of it, a gust that lifts the nose makes extra lift *behind* the CG, which pushes the nose back down: stable. The gap, as a fraction of the mean chord, is the static margin. Paper darts need about 5–10 %. That is why you fold the nose over and over.

**Elevator.** Bending the trailing edge up pushes the tail down, which raises the nose. It also *loses* a little lift (CLδ < 0), which the lattice captures.

**Phugoid.** A glider swapping height for speed and back: it dives, speeds up, gains lift, climbs, slows, and repeats over a few seconds. **Short period** is the quick nodding about the CG; on paper planes it is so heavily damped it is often two plain decays ("pitch subsidence").

**Why a hard throw stalls.** Trim fixes the angle of attack, not the speed. Throw faster than the glide speed and lift exceeds weight, so the plane climbs until it has slowed down. Thrown too hard, it climbs steeply, runs out of speed past the stall and drops.

### Go features used

* **Packages under `internal/`** cannot be imported from outside the module, so the API surface is just the command.
* **Value types** (`Vec3`, `State [6]float64`) are copied, not shared, so the integrator and the optimiser can't accidentally change each other's data.
* **Closures** describe each tunable knob (`Get`/`Set` functions), so the optimiser doesn't need to know what a paper clip is.
* **`html/template`** escapes every string by context; SVG is assembled only from numbers.
* **`math/rand/v2` with PCG seeds** makes every Monte Carlo run reproducible.
* **Native fuzzing** (`go test -fuzz`) hammers the parser with random text.

## The maths

### 1. Vortex lattice (Katz & Plotkin, *Low-Speed Aerodynamics*, ch. 12)

Each surface is split into `Spanwise × Chordwise` panels per half, spaced by a cosine rule so panels crowd towards the tip where the load changes fastest. Each panel carries a **horseshoe vortex**: a bound segment on its quarter-chord line and two trailing legs running downstream. The velocity a straight vortex segment from P₁ to P₂ induces at P is the Biot–Savart law

  **v** = Γ/(4π) · (**r₁**×**r₂**)/|**r₁**×**r₂**|² · **r₀**·(**r₁**/|r₁| − **r₂**/|r₂|).

The **boundary condition** says no air flows through the paper at each panel's three-quarter-chord control point: Σⱼ Aᵢⱼ Γⱼ = −**V**·**n**ᵢ. Linearised, the right-hand side is a sum of four independent causes: built-in incidence, angle of attack α, elevator δ and pitch rate q. One LU factorisation of A (O(n³)) therefore serves four cheap back-substitutions (O(n²)), and every stability derivative falls out:

* lift from Kutta–Joukowski, Fᵢ = ρ V Γᵢ Δyᵢ;
* moments about the CG from each bound vortex's position;
* neutral point x_np = x_cg − Cmα·c̄/CLα.

**Span efficiency.** The main wing's spanwise circulation is fitted by least squares to Glauert's odd sine series Γ(θ) = Σ Aₙ sin nθ with y = −(b/2)cos θ, and e = 1/(1 + Σₙ₌₃ n(Aₙ/A₁)²) (Anderson, *Fundamentals of Aerodynamics*, §5.3). The fit smooths the lattice's stepped load; a direct Trefftz-plane sum on cosine-spaced strips over-predicted e by a few per cent.

### 2. Paper-plane aerodynamics

Darts have aspect ratios near 1 and sharp leading edges. The flow separates along the edge into two vortices that add lift. **Polhamus' leading-edge suction analogy** (NASA TN D-3767, 1966) gives the normal force

  C_N = K_p sin α cos α + K_v sin α |sin α|,

with K_p the lattice lift slope and K_v ≈ π for slender wings, fading to zero by aspect ratio 4. Past vortex breakdown the normal force blends smoothly (a smoothstep over 12°) to a flat plate's 1.9 sin α, and the centre of pressure slides back. Axial force is laminar Blasius skin friction on both faces, 2 × 1.328/√Re, plus a small edge drag. Lift and drag are the normal and axial forces rotated by α. Pitch inertia gets an **added-mass** term for the air the plate drags along (Brennen 1982), because a 5 g sheet's inertia is comparable to the air's.

### 3. Equations of motion, trim and modes

State (x, h, V, γ, θ, q), with α = θ − γ:

  V̇ = (−D − mg sin γ)/m, γ̇ = (L − mg cos γ)/(mV), θ̇ = q, q̇ = M/I_yy.

**Trim** solves Cm(α) = 0 on the *stable* branch (where Cm falls through zero), then tan γ = −C_D/C_L and V from lift = weight. Because drag depends on V through the Reynolds number, it iterates to a fixed point.

**Modes**: the 4×4 Jacobian of (V, γ, θ, q) by central differences; its characteristic polynomial by the **Faddeev–LeVerrier** recursion; the roots by **Durand–Kerner** iteration with Newton polishing. Damping ζ = −Re λ/|λ|, period 2π/Im λ.

**Why Lanchester fails for paper.** Lanchester's phugoid (ω = √2 g/V, 1908) assumes the nose follows the flight path instantly. In a paper plane, pitch damping (Cmq) is huge compared with the tiny inertia, so the attitude *lags*: α ≈ −(Cmq c̄/2V)/Cmα · γ̇. That lag feeds back into γ̇ and divides the effective "spring" by 1 + Z_α·(lag), here about 3.8, halving the frequency. The `validate` command shows both: the nonlinear simulation agrees with the eigenvalue to 0.002 %, and Lanchester agrees within 3.3 % only on a textbook glider with small pitch damping.

**Integration**: Dormand–Prince 5(4) with embedded error control (Hairer, Nørsett & Wanner, *Solving ODEs I*, §II.4): rtol 1e-7, step limits, touchdown by linear interpolation inside the final step.

### 4. Throws: Latin hypercube and bootstrap

Six launch errors (speed, angle, attitude, spin, gust, height) are normal. **Latin hypercube sampling** (McKay, Beckman & Conover 1979) splits each input's probability range into n equal strata and uses each exactly once, then maps through the inverse normal CDF (**Acklam's** rational approximation plus one Halley step). When the output is close to additive in its inputs, as landing distance is, the variance falls dramatically: 54× in the benchmark. The median's uncertainty comes from a 400-resample **percentile bootstrap** (Efron 1979).

### 5. Robust tuning

The score is mean − κ·std over a *fixed* set of draws (**common random numbers**), so two designs are compared on identical throws and the objective is a smooth deterministic function. A static-margin penalty keeps solutions flyable. **Nelder–Mead** with the adaptive coefficients of Gao & Han (2012) runs in the unit box from the current design plus random starts. A brute-force grid search on two knobs is the reference in the tests.

## Trade-offs

| Choice | Why | Cost |
|---|---|---|
| Dense LU, not an iterative solver | Exact, simple, four right-hand sides for free | O(n³): capped at 1,200 panels |
| Longitudinal model only | Captures dives, stalls, phugoid and distance | No roll, yaw or spiral; a crooked fold is invisible |
| Polhamus + smoothstep stall | Smooth, so trim and the optimiser behave | An approximation of messy low-Reynolds flow |
| Eigenvalues via characteristic polynomial | Tiny, dependency-free, exact enough for 4×4 | Ill-conditioned for large matrices (QR would be needed) |
| Nelder–Mead | No gradients needed; robust to the stall's kinks | No optimality guarantee, hence multi-start and the grid check |
| Common random numbers | Turns a noisy objective into a smooth one | The optimum is tuned to one sample of 48 throws |

## Interview questions

1. **Why can one LU factorisation give all the stability derivatives?**
   The influence matrix depends only on geometry. Angle of attack, elevator, pitch rate and incidence enter only the right-hand side, and the problem is linear, so each is a back-substitution on the same factors.

2. **How would you know the vortex lattice is right?**
   Compare with independent results: Helmbold's formula across aspect ratios, slender-wing theory (π AR/2) as AR → 0, the quarter-chord neutral point for straight wings, e ≈ 0.95 for a rectangle, symmetric circulation, and a mesh-refinement study with Richardson extrapolation giving the observed order and error.

3. **Why does the optimiser use the same random throws for every design?**
   With fresh draws, the difference between two designs is buried in sampling noise and the simplex chases noise. Common random numbers make the noise cancel, so the objective is deterministic and smooth.

4. **Why is Latin hypercube so much better here than plain Monte Carlo?**
   It removes the variance of the additive part of the response by forcing each input's sample to cover its distribution evenly. Landing distance is mostly a sum of effects of each input, so most of the variance goes away.

5. **The eigenvalue phugoid disagrees with Lanchester by 50 %. Which is wrong?**
   Neither: they answer different models. A direct nonlinear simulation agrees with the eigenvalue to 0.002 %. Lanchester assumes instant pitch response. A paper plane's heavy pitch damping makes the attitude lag the path, which slows the oscillation. On a stiff glider Lanchester agrees within 3 %.

## Extension ideas

1. **Lateral-directional dynamics.** Add sideslip, roll and yaw to the lattice (the same horseshoes give Clβ, Cnβ, Clp) and predict spiral divergence and Dutch roll, which is what makes darts bank and spiral.
2. **Calibrate from video.** Track a few real throws with a phone, then fit K_v, the friction factor and the launch spread by maximum likelihood so the model matches *your* paper and arm.
3. **Fold optimisation.** Parameterise the fold sequence itself (how far the nose triangles go, where the wing crease sits) and optimise the planform, not just the trim, under the constraint that it comes from one sheet.
