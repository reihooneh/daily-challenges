# Creasewing

**A paper aeroplane design lab: vortex-lattice aerodynamics, a nonlinear glide model with its dynamic modes, Monte Carlo hand throws and robust tuning of the clip, the elevator and the throw.**

You describe a folded paper plane in a small text file: its wing shape, how many layers of paper are in it, where the nose folds and any paper clip sit, and how you throw it. Creasewing then:

1. cuts the wing into a **vortex lattice** and solves for the lift, the neutral point, the static margin, the elevator power and the pitch damping;
2. builds a **nonlinear longitudinal flight model** for paper: Polhamus leading-edge vortex lift for slender sharp-edged wings, laminar skin friction, a stall blend and the pitch inertia of the air the wing drags along;
3. finds the **trimmed glide** and the **dynamic modes** (phugoid and short period) from the eigenvalues of the linearised equations;
4. **flies throws** with an adaptive Dormand–Prince integrator, then hundreds of imperfect human throws sampled by **Latin hypercube**, and gives **bootstrap confidence intervals**;
5. **tunes** the clip position, clip mass, elevator bend and launch angle for the best *robust* distance or time aloft (mean − κ·std) with multi-start **Nelder–Mead** on common random numbers;
6. writes a self-contained **HTML report** with six charts.

Each method is checked against an independent reference: Helmbold's lift-slope formula, slender-wing theory, mesh refinement with Richardson extrapolation, a fine fixed-step RK4 run, a nonlinear simulation of the phugoid, Lanchester's phugoid formula and an exhaustive grid search.

![The HTML report for the classic dart](docs/report.png)

## Features

| Command | What it does |
|---|---|
| `analyze` | Vortex lattice: lift slope, pitch stiffness, elevator and pitch-rate derivatives, neutral point, static margin, span efficiency (Glauert series fit), spanwise loading |
| `trim` | Steady glide (angle of attack, glide angle, speed, L/D, sink rate) and the phugoid/short-period eigenvalues, with Lanchester's estimate beside them |
| `fly` | One throw, drawn side on in the terminal; optional steady headwind |
| `scatter` | Hundreds of throws with human-sized errors in speed, angle, attitude, spin, wind and height; histogram, percentiles, bootstrap CI of the median, stall and loop rates |
| `tune` | Robust optimisation of clip position, clip mass, elevator bend and launch angle, keeping at least 3 % static margin; `-save` writes the tuned design |
| `report` | Self-contained HTML: throw fan, planform with lattice loading, span loading vs ellipse, distance histogram, lift and L/D polar, s-plane, derivative table |
| `validate` | Runs the reference checks on any design |
| `bench` | Times the lattice at four mesh sizes and a single throw, and measures Latin hypercube's variance reduction |

## Example

```
$ creasewing trim examples/dart.plane
Classic dart glides at α 11.0°, glide -14.2°, 3.53 m/s, L/D 3.94
sink rate 0.87 m/s: from shoulder height (1.7 m) it would glide 6.7 m in still air

mode          eigenvalue (1/s)  period      ζ  halves in
────────────  ────────────────  ──────  ─────  ─────────
phugoid          -0.188+2.599i  2.42 s  0.072     3.69 s
short period    -16.243+8.753i  0.72 s  0.880     0.04 s

Lanchester's phugoid estimate: period 1.60 s, ζ 0.180 (assumes stiff pitch and constant lift coefficient)
```

The phugoid of a paper dart is half as fast as Lanchester's textbook formula predicts. That is not a bug: a paper plane's pitch damping is so large compared with its tiny inertia that its nose lags behind the flight path. HOW-IT-WORKS explains it, and `validate` shows the formula does hold on a stiff textbook glider (−3.3 %).

```
$ creasewing fly examples/dart.plane
Classic dart thrown at 7.0 m/s, 5° up, from 1.7 m

 3.0m |                                            *
      |                                       *********
      |                                   *****        **
      |                               *****             **
      |                          *****                   **
      |                    *******                        **
      |            *********                               **
      |*************                                        **
      |                                                      **
      |                                                       **
      |                                                         **
      |                                                          ***
      |                                                            ***
      |                                                              ***
      |                                                                 ***
      |                                                                   *****
   0m +------------------------------------------------------------------------
       0.0 m                                                                5.4 m

landed 5.40 m away after 1.89 s, highest point 3.03 m, stalled 1 time(s)
```

A hard throw makes a dart climb, stall and drop: the extra speed balloons it. `tune` finds the fix:

```
$ creasewing tune examples/dart.plane
Classic dart: robust distance = mean − 0.5·std over 48 common throws, 362 evaluations in 2.984s

knob            before     after
─────────────  ───────  ────────
clip position  20.0 mm  112.9 mm
clip mass        0.0 g     1.3 g
elevator bend    3.0 °     0.8 °
launch angle     5.0 °   -10.0 °

score  4.92 → 13.15 m
mean   5.33 → 14.12 m (std 0.81 → 1.94)
margin 6.1% → 3.1%
```

Less up-elevator, a clip that brings the margin down to the 3 % floor, and a throw aimed slightly downwards so the speed goes into a long glide rather than a climb. (Folders of paper darts know the downward throw; the model found it unprompted.)

```
$ creasewing scatter examples/glider.plane
median 10.12 m (95% CI 9.93–10.37), mean 10.06 ± 1.55 m, p10 7.87 m, p90 11.96 m
mean time aloft 2.70 s; 0% of throws stall, 0% loop
```

```
$ creasewing validate examples/dart.plane
1. Lift slope of flat rectangular wings: lattice vs Helmbold's formula
AR   lattice  Helmbold  difference      e
───  ───────  ────────  ──────────  ─────
0.5    0.806     0.773       +4.3%  0.991
1      1.518     1.483       +2.3%  0.990
2      2.560     2.603       -1.6%  0.987
4      3.714     3.883       -4.4%  0.975
8      4.685     4.906       -4.5%  0.943
12     5.112     5.323       -4.0%  0.912

2. Mesh refinement on Classic dart with Richardson extrapolation
    6 spanwise panels: CLα = 1.7205
   12 spanwise panels: CLα = 1.6666
   24 spanwise panels: CLα = 1.6375
   extrapolated 1.6030, observed order 0.88, default mesh error ≈ 3.42%

3. Phugoid period: eigenvalue vs nonlinear simulation of a 1% speed kick
   eigenvalue 2.418 s, simulation 2.418 s (6 peaks), difference +0.002%

4. Lanchester's phugoid on a stiff synthetic glider
   eigenvalue ω = 1.357 rad/s, Lanchester √2·g/V = 1.404 rad/s (-3.3%)
```

Helmbold's formula is itself an approximation (good to a few per cent), so agreement within ±5 % is what a correct lattice should show. The span efficiency of the AR 8 rectangle, 0.943, matches lifting-line theory's ≈ 0.95.

## Benchmark

`creasewing bench examples/dart.plane` on one core of the build machine (Go 1.24, linux/amd64):

| Mesh | Panels | CLα | Time per solve |
|---|---|---|---|
| 6×3 | 36 | 1.7205 | 97 µs |
| 14×6 (default) | 168 | 1.6578 | 2.44 ms |
| 24×10 | 480 | 1.6370 | 37.1 ms |
| 32×12 | 768 | 1.6293 | 141 ms |

* One throw (Dormand–Prince 5(4), 1.9 s of flight): **136 µs**.
* Mean distance from 64 throws, repeated 40 times: standard error **0.0947 m** with plain Monte Carlo vs **0.0128 m** with Latin hypercube, a **54× variance reduction** at the same cost (about 9 ms per batch).
* `tune` with the default budget (360 evaluations × 48 throws): about **3–4 s**.

## Run it

```
go build -o creasewing ./cmd/creasewing
./creasewing analyze examples/dart.plane
./creasewing report -o dart.html examples/dart.plane
./creasewing tune -goal time -kappa 1 -save tuned.plane examples/glider.plane
```

Go 1.22 or newer, standard library only: no third-party modules.

### Design file

```
name = Classic dart
sheet = A4            # A4, A5, letter or WxH in mm
gsm = 80
elevator = 3          # degrees of up-bend on the trailing edge

surface wing          # up to 4 surfaces (wing, tail, canard…), mirrored
  root_le = 0         # mm back from the nose
  root_chord = 200
  tip_le = 150
  tip_chord = 50
  semispan = 72
  dihedral = 6
  layers = 2.2        # average layers of paper
  elevator = 0.15     # rear fraction of the chord that bends
end

ballast nose_folds    # up to 8
  mass = 1.9          # grams
  x = 30              # mm back from the nose
end

launch
  speed = 7           # m/s
  angle = 5           # degrees above level
  aoa = 2             # attitude above the flight path at release
  height = 1.7        # m
  pitch_rate = 0      # deg/s
end
```

## Test

```
go test ./...              # 57 tests and a fuzz target
go test -race ./...
go vet ./...
go test ./internal/design -run x -fuzz FuzzParse -fuzztime 30s
```

The tests compare against references rather than against the code's own output: random linear systems, eigenvalue trace and determinant, Helmbold, slender-wing theory, the quarter-chord neutral point, lifting-line span efficiency, a brute-force centroid, a fine RK4 run, the glide slope from trim, the nonlinear phugoid, Lanchester's limit, `math.Erfinv`, Latin hypercube stratification and variance reduction, Rosenbrock's function and an exhaustive grid. Coverage is 88–98 % per package (70 % for the command line). `go vet` and the race detector are clean, and the parser was fuzzed. `staticcheck` and `gosec` could not be installed in the build environment, so they have not been run.

## Security

The design file is treated as untrusted input:

* **Bounded input**: files must be regular files (symlinks and devices are refused) under 64 KiB, with at most 2,000 lines of 256 characters, 4 surfaces and 8 ballast items. Every number must parse as a finite decimal inside a stated physical range; NaN, Inf and unknown keys are errors that name the line. Control characters are rejected and names are truncated to 60 characters.
* **Bounded work**: the lattice is capped at 1,200 panels; throws at 20,000; tuning at 5,000 evaluations and 16 starts; each simulation at 60 s of flight and 200,000 steps, with non-finite states stopped and reported instead of hidden.
* **Safe output**: `report` and `tune -save` create new files only (`O_EXCL`), never overwrite or follow an existing path, and insist on the `.html` / `.plane` extension. The HTML goes through `html/template`, so a design named `<script>` is shown as text. The charts contain only numbers the program computed, and the page carries a Content-Security-Policy that forbids scripts and every external request.
* **No dangerous features**: no shell, no `eval`, no reflection-based deserialisation, no network access, no third-party dependencies, no secrets.

Known limits: a large mesh or throw count can still take seconds of CPU, which is by design. The flight model is longitudinal only, so it says nothing about rolling, spiralling or a wing that is folded crooked. No software is ever completely hack-proof; this is a careful single-user tool, not a hardened service.

## Honest limits of the model

Paper aeroplanes fly at Reynolds numbers of 10,000–50,000, where real flow is messy. The lattice is inviscid and linear; vortex lift uses Polhamus' analogy with a constant fitted for slender wings, and the stall is a smooth blend to a flat plate. Use the numbers to compare designs and to guide the next fold, not as wind-tunnel truth.
