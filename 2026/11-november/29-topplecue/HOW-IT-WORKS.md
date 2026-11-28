# How Topplecue works

## Architecture

```text
run.txt ──► parse.rs ──► Run ──► plan.rs ─────────────────────► report.rs ──► table, timeline, SVG
            (bounded)             │  menus: counts → seconds
                                  │  backward pass: reachable sets
                                  │  bisection: tightest tolerance
                                  │  forward pass: pick counts
                                  ▼
                              physics.rs
                              (train shape, energy quadrature,
                               plastic impacts, wave table)
```

The program has two halves. **Physics** answers one question: how long does a wave take to cross `n` dominoes spaced `s` apart? **Planning** turns those answers into a choice of `n` for every segment so that the cues line up.

## File tour

| File | What it holds |
|---|---|
| `src/physics.rs` | The domino block, the contact relation, the leaning train, the time of each fall, impacts, the steady-wave table and loss calibration |
| `src/plan.rs` | Interval sets, travel-time menus, the backward reachability pass, feasibility, bisection, the forward choice |
| `src/parse.rs` | The run-file format, with every bound and structural check |
| `src/report.rs` | The text table with tree and timeline, and the SVG |
| `src/lib.rs` | Safe file reading and output-path checks |
| `src/main.rs` | The `plan` and `speed` commands |
| `tests/physics.rs` | RK4 cross-check, energy, scaling, resting angle, calibration |
| `tests/plan.rs` | Brute-force comparison, plan consistency, impossible cues |
| `tests/hostile.rs` | Malformed and malicious input, file and path handling, the command line |

## Key concepts

### 1. One degree of freedom for a whole train

A domino of height `h` and thickness `t` tips about its front bottom edge. When domino `i` leans on domino `i+1`, its front top corner lies on the back face of `i+1`. Working through the geometry gives

```
h · sin(θᵢ − θᵢ₊₁) = s · cos θᵢ₊₁ − t
```

so every angle behind the front is a function of the front angle φ. `train_shape` walks backwards along this relation and multiplies the derivatives with the chain rule. The result is the rate `dθⱼ/dφ` of every member. Far back, the angles settle at `acos(t/s)`, where fallen dominoes rest on each other, and their rates fall to zero. That is why tracking 24 members is enough.

### 2. Energy gives the speed; quadrature gives the time

Between impacts nothing loses energy, so

```
½ · I · φ̇² · Σ(dθⱼ/dφ)²  +  g · Σ yⱼ(φ)  =  E
```

This gives φ̇ at any φ directly, and the time to reach the next domino is `∫ dφ / φ̇`, done with Simpson's rule. The domino's mass cancels out. The first domino must climb over its own edge first, because its centre of mass rises until `θ = atan(t/h)`. A push that is too gentle is reported as a stall instead of being silently accepted.

### 3. Plastic impacts are a projection

When the front domino strikes an upright one, the system gains a new constraint. For a perfectly plastic impact, Carnot's theorem says the new velocity is the projection of the old velocity onto the newly allowed motion, measured in the mass metric. All dominoes have the same inertia, so this becomes a ratio of dot products:

```
ψ̇ = (r′ · q̇) / (r′ · r′)
```

Here `r′` holds the new train's rates and `q̇` the velocities just before impact. A test checks that kinetic energy never increases across an impact.

### 4. Integer counts make a menu; sets make it exact

A segment of length `L` with `n` dominoes has pitch `L/n`. Only the `n` values that keep the pitch in range are allowed, so each segment has a finite menu of travel times.

The planner works backwards from the leaves:

- **end(v)** = the cue window ∩ the start sets of all of v's children;
- **start(v)** = the union, over every menu item `τ`, of `end(v) − τ`.

These sets are sorted unions of closed intervals, merged as they are built, so nothing is approximated. A plan exists exactly when `0 ∈ start(root)`. The forward pass then walks down the tree and picks, at each segment, the count that lands inside `end(v)` with the pitch closest to the preferred one.

Feasibility only gets easier as the tolerance grows, so bisection on the tolerance finds the smallest worst-case miss any plan can achieve, to within 10⁻⁷ s.

### Rust features used

- `Result` with small error enums (`PhysicsError`, `PlanError`) and `From`, so `?` crosses module boundaries.
- Closures that capture the energy state (`speed`, `time`) and return `Result`.
- `Option::is_none_or` and `let … else` in the forward pass.
- `#![forbid(unsafe_code)]` through `[lints]` in `Cargo.toml`, and `overflow-checks` in release builds.
- Integration tests that run the real binary through `env!("CARGO_BIN_EXE_topplecue")`.

## Interview questions

**Q: Why not just measure wave speed and divide length by speed?**
A: That works for one straight line, but the speed depends on the pitch, and the pitch is `L/n` with `n` an integer. Two branches that must land together, with different lengths, need different pitches. Sometimes no pair of counts works within the tolerance. The model gives a speed for every pitch, and the integer menus make the search exact, so Topplecue can say "impossible, best is 0.106 s" instead of guessing.

**Q: Why is the backward pass exact when the times are real numbers?**
A: Each segment offers finitely many travel times. Shifting a finite union of intervals by finitely many amounts, then intersecting, always gives another finite union of intervals. Nothing is sampled or gridded, so `0 ∈ start(root)` is a true yes or no for the given menus. The brute-force test confirms this on a small fork.

**Q: How do you know the impact rule is right?**
A: There are three checks. Kinetic energy after each impact is never more than before. The steady wave forgets how hard the first domino was pushed. Scaling every length by 4 scales every time by exactly 2, the square root that dimensional analysis requires. Separately, the energy quadrature for the first fall agrees with a direct RK4 integration of the equation of motion to within 20 µs.

## Extension ideas

1. **Fork and pitch-change transients.** Simulate across the change of pitch, and the moment one domino strikes two, instead of assuming each branch starts at its steady speed.
2. **Friction in the contact.** Add Coulomb friction where the leaning dominoes slide. Published experiments show it slows real waves noticeably. Then calibration would fit a friction coefficient instead of a loss fraction.
3. **Curves and spirals.** Turn a drawn path into a segment whose minimum pitch tightens on bends, so the inner edges do not touch.
