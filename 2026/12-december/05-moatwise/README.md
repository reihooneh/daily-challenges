# Moatwise

**Will your sandcastle stand, and for how long? Moatwise follows the water through the sand as the
sun dries it and the tide turns, finds the slip surface that fails first, and says how likely the
castle is to fall and which unknown it hangs on.**

Damp sand stands up because water in the gaps between grains pulls them together. Too dry and the
grains run; too wet and the pull is gone. A castle starts at one water content and then changes
all afternoon: water drains down, the surface dries, and a rising tide lifts the water table and
soaks its base from below. Moatwise puts the tools geotechnical engineers use for slopes and dams
onto a sandcastle:

1. **Unsaturated soil model.** The van Genuchten water-retention curve and Mualem conductivity
   for your sand, and the Lu-Likos suction stress that turns water content into strength.
2. **Water engine.** Richards' equation in two dimensions over the castle and the beach under it
   (mixed form, Celia's mass-conserving Picard scheme, conjugate gradients with an incomplete
   Cholesky preconditioner), with evaporation from every face open to the air and a tidal water
   table holding the bottom.
3. **Stability engine.** Bishop's simplified method of slices on circular slip surfaces, reading
   the strength and weight of every slice from the moisture field, with Fellenius as a cross-check.
4. **Critical-circle search.** A grid over entry point, exit point and depth, polished by
   Nelder-Mead, checked against a 160,000-circle brute force.
5. **Reliability layer.** FORM (Hasofer-Lind-Rackwitz-Fiessler) finds the most likely way the
   castle falls given uncertain friction, water, grain size, packing and sun; importance sampling at
   that design point checks it. The gradient uses the envelope theorem, so it needs no extra search.
6. **Design layer.** Golden-section search for the water to mix in, bisection for the tallest
   version of your shape that keeps a safety margin all afternoon.
7. **Output.** A text cross-section shaded by wetness with the slip surface drawn in, an hour-by-hour
   timeline, tables, and a self-contained HTML report with charts.

## Commands

| Command | What it answers |
|---|---|
| `check castle.txt [--at H] [--method bishop\|fellenius]` | Where would it slip now (or after H hours), and how safe is it? |
| `dry castle.txt` | Factor of safety every half hour through the afternoon; when it falls; the water books |
| `mix castle.txt` | Suction, cohesion and the tallest vertical wall for each water content |
| `risk castle.txt [--samples N] [--mc N] [--seed S]` | Chance of collapse, and which unknown carries the risk |
| `design castle.txt` | The water to mix in, and how tall this shape can be built |
| `report castle.txt --out page.html` | Everything above as one page |
| `bench` | Timings, and the search against brute force |

## Example output

A three-tier castle, 46 cm tall, on a sunny afternoon with the tide going out
(`examples/terrace.txt`):

```
$ java -cp build/classes moatwise.Main dry examples/terrace.txt
Three-tier keep: 46 cm tall, sand at 14% water (cohesion 1005 Pa, best mix 31%)

  hour   tide    wet   factor of safety (| = 1.0, ! = target)
   0.0    -37cm   32%  ##########################|##### .        1.26  at risk
   0.5    -34cm   33%  ##########################|######.        1.30  holds
   1.0    -32cm   33%  ##########################|######.        1.30  holds
   1.5    -30cm   34%  ##########################|######!        1.31  holds
   2.0    -30cm   35%  ##########################|######!        1.31  holds
   2.5    -30cm   35%  ##########################|######.        1.30  holds
   3.0    -32cm   34%  ##########################|######.        1.29  at risk
   3.5    -34cm   32%  ##########################|##### .        1.27  at risk
   4.0    -37cm   30%  ##########################|##### .        1.24  at risk
   4.5    -40cm   28%  ##########################|####  .        1.20  at risk
   5.0    -44cm   25%  ##########################|###   .        1.17  at risk
   5.5    -48cm   23%  ##########################|##    .        1.13  at risk
   6.0    -52cm   22%  ##########################|#     .        1.11  at risk
   6.5    -55cm   20%  ##########################|#     .        1.08  at risk
   7.0    -57cm   19%  ##########################|      .        1.06  at risk
   7.5    -59cm   18%  ##########################|      .        1.04  at risk
   8.0    -60cm   18%  ##########################:      .        1.02  at risk
   8.5    -60cm   17%  ##########################:      .        1.01  at risk
   9.0    -59cm   16%  ######################### :      .        0.99  falls
   9.5    -57cm   16%  ######################### :      .        0.98  falls
  10.0    -54cm   15%  ######################### :      .        0.97  falls

Weakest moment: 10.0 h, factor of safety  0.97.
    46 cm |                                      o
    44 cm |                            .........oo.....
    41 cm |                            ........oo......
    39 cm |                            .......oo.......
    36 cm |                            ......oo........
    34 cm |                      .........::oo:::::::........
    31 cm |                      .......:::oo::::::::::......
    29 cm |                      ....:::::oo::::::::::::::...
    26 cm |                      ..::::::oo:::::::::::::::::.
    24 cm |                      .::::::oo:::::::::::::::::::
    21 cm |                      .:::::oo::::::::::::::::::::
    19 cm |                      ::::ooo:::::::::::::::::::::
    16 cm |                .....::::oo:::::::::::::::::::::::::....
    14 cm |                .:::::::oo::::::::::::::::::::::::::::::
    11 cm |                .:::::ooo:::::::::::::::::::::::::::::::
     9 cm |                .::::oo:::::::::::::::::::::::::::::::::
     6 cm |                .::ooo::::::::::::::::::::::::::::::::::
     4 cm |                .ooo::::::::::::::::::::::::::::::::::::
     1 cm |               ooo:::::::::-------------------::::::::::
    -1 cm |:::::::::::::::o:::::::---------------------------:::::::::::::::::::::: beach
    -4 cm |::::::::::::::::::::---------------------------------:::::::::::::::::::
    -6 cm |:::::::::::::::-------------------------------------------::::::::::::::
    -9 cm |------------------------------------------------------------------------
   -11 cm |------------------------------------------------------------------------
   -14 cm |========================================================================
   -16 cm |========================================================================
   -19 cm |++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
   -21 cm |************************************************************************
   -24 cm |########################################################################
          +------------------------------------------------------------------------
           x from -20 to 70 cm   shading: dry .:-=+*#%@ wet   o slip surface   ~ water table
Collapse expected at about 8.7 h.
Water books: 5.01 L/m evaporated, -42.18 L/m from the water table, closure error 3.4e-16.
```

It holds through the first hours while the sand is still damp, then the top dries to dust (`.`)
and the strength it lost lets the slip circle through all three tiers run at about 8.7 h. The
water books close: everything the sun took and the table gave or took back is accounted for to
the last 10^-16.

The tower by the water (`examples/tower.txt`), just built:

```
$ java -cp build/classes moatwise.Main check examples/tower.txt
Tower by the water: 30 cm tall, sand at 20% water (cohesion 969 Pa, best mix 34%)
After 0.0 h, tide at -21 cm:

    32 cm |                          o
    28 cm |                       +++o+++++
    25 cm |                       +++o++++++
    22 cm |                       +++o++++++
    19 cm |                      ++++oo+++++
    16 cm |                      +++++oo+++++
    13 cm |                     +++++++oo++++
    10 cm |                     ++++++++oo++++
     7 cm |                     +++++++++ooo++
     4 cm |                    ++++++++++++ooo
     1 cm |                    **************oo beach
    -2 cm |@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@               @@@@@@@@@
    -5 cm |@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@         @@@@@@@@@@@@
    -8 cm |@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
   -11 cm |@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
   -14 cm |@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
   -17 cm |@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
   -20 cm |~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
   -23 cm |@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
          +------------------------------------------------------------------------
           x from -30 to 80 cm   shading: dry .:-=+*#%@ wet   o slip surface   ~ water table

Critical circle: centre (46.8, 30.0) cm, radius 37.0 cm, from x = 9.8 to 25.2 cm, 24.2 cm thick
Factor of safety:  1.38 (bishop)   on that circle: Bishop  1.38, Fellenius  1.50
Verdict: it stands, with margin.
```

How much water should you mix in?

```
$ java -cp build/classes moatwise.Main mix examples/tower.txt
Tower by the water: 30 cm tall, sand at 20% water (cohesion 969 Pa, best mix 34%)

  water  suction  suction stress  cohesion   tallest vertical wall (no drying)
   4.0%   58.7 cm       156 Pa      109 Pa     4.3 cm ###
   7.0%   44.2 cm       463 Pa      324 Pa    12.7 cm #########
   9.9%   39.0 cm       715 Pa      501 Pa    19.2 cm #############
  12.9%   35.8 cm       938 Pa      657 Pa    24.7 cm #################
  15.8%   33.4 cm      1137 Pa      796 Pa    29.5 cm ####################
  18.8%   31.4 cm      1317 Pa      922 Pa    33.6 cm #######################
  21.8%   29.7 cm      1476 Pa     1034 Pa    37.0 cm ##########################
  24.7%   28.1 cm      1615 Pa     1131 Pa    39.8 cm ###########################
  27.7%   26.4 cm      1729 Pa     1210 Pa    42.0 cm #############################
  30.6%   24.7 cm      1811 Pa     1268 Pa    43.3 cm ##############################
  33.6%   22.8 cm      1847 Pa     1293 Pa    43.5 cm ##############################
  36.5%   20.2 cm      1797 Pa     1258 Pa    41.6 cm #############################
  39.5%   14.4 cm      1395 Pa      976 Pa    31.8 cm ######################

Most suction stress at 33.7% water: a vertical wall up to 43.4 cm. Dry sand (3%) and saturated sand (40%) hold nothing.
```

What could bring the tower down?

```
$ java -cp build/classes moatwise.Main risk examples/tower.txt
Tower by the water: 30 cm tall, sand at 20% water (cohesion 969 Pa, best mix 34%)

FORM: reliability index beta = 2.14, chance of collapse within 6 h = 1.6%
Importance sampling at the design point (80 runs): 3.8% +/- 1.3%

  input                         mean     most likely failure   share of the risk
  friction angle                35.000    32.620               28% ######
  water mixed in                 0.200     0.173               18% ####
  grain size (vG alpha)          3.500     4.695               54% ###########
  packing (porosity)             0.400     0.400                0% 
  sun and wind (evaporation)     0.350     0.335                0% 

(10.4 s; inputs whose design value sits below the mean weaken the castle as they fall.)
```

FORM linearises the failure surface at the design point, which is why the sampling estimate sits
above it: the surface curves towards the mean. The grain size (how high water climbs in the sand)
carries most of the risk, more than how much water you mixed in, because it decides how strongly
the sand holds whatever water stays.

```
$ java -cp build/classes moatwise.Main design examples/terrace.txt
Three-tier keep: 46 cm tall, sand at 14% water (cohesion 1005 Pa, best mix 31%)

Water to mix in: 36.0% by volume (you planned 14.0%). Its weakest factor of safety over 10 h is 0.99 (below target from 3.9 h).
Tallest version of this shape that keeps a factor of safety of 1.30 for 10 h:
  with your mix:   31.6 cm  (heights x 0.69)
  with best mix:   31.9 cm  (heights x 0.69)
(43 moisture-and-stability runs at the fast setting)
```

The HTML report (`report examples/terrace.txt --out keep.html`) shows the castle's wetness as a
heat map before and at its weakest, the slip circle in each, the factor of safety and tide over
time, the water-mix curve and the risk breakdown, and works at phone width.

## Castle file

```
name = Tower by the water
phi_deg = 35          # friction angle
porosity = 0.40
theta_r = 0.03        # water the sand never gives up
vg_alpha = 3.5        # 1/m, van Genuchten: larger for coarser sand
vg_n = 6
ks = 6e-5             # m/s, saturated conductivity
water = 0.20          # volumetric water content you packed it at
evap_mm_per_h = 0.35
tide_mean_m = -0.16   # water table relative to the beach surface
tide_amp_m = 0.12
tide_high_h = 4
hours = 6
target_fs = 1.3
profile = -0.30,0 0,0 0.06,0.30 0.19,0.30 0.25,0 0.40,0 0.50,-0.06 0.60,-0.06 0.70,0 0.80,0
```

The profile is the surface height along a cross-section, in metres; two points at one x make a
vertical face, and negative heights make a moat. Optional keys: `side_evap_ratio`, `cell_m`,
`depth_m`, `min_slip_m` (thinner slips are surface ravelling, not collapse), `grain_density`, and
the spreads `cov_phi`, `cov_water`, `cov_alpha`, `cov_porosity`, `cov_evap` used by `risk`.

## Build, run and test

```sh
make            # javac -Xlint:all -Werror
make run        # dry examples/tower.txt
make test       # 216 checks, no JUnit needed
make lint       # javac lint plus javadoc doclint
make bench
```

Java 21, standard library only, no dependencies.

The tests check the physics against known answers: Taylor's stability chart (3.83, 4.57 and 5.24
for 90°, 75° and 60° cuts), Culmann's wedge, the infinite-slope limit tan φ / tan β, Bishop equal
to Fellenius for frictionless soil, an exact diffusion mode decay, a still water table that stays
still to 10^-6, closed water books, the search against brute force, FORM against closed-form
reliability indices, importance sampling and Monte Carlo against exact failure probabilities, and
the envelope-theorem gradient against a full re-search. Then hostile input: NaN, infinities, hex,
huge numbers, escape sequences, duplicate keys, symlinks, directories, oversized and non-UTF-8
files, a symlinked output path, and a run past its time limit.

## Benchmark

```
$ make bench
Moatwise benchmark (single run each after one warm-up; times vary by machine)

  moisture: 4675 cells x 360 steps of 60 s         2111.7 ms  (3.3 Picard iterations per step, 26 CG per solve)
  Bishop factor of safety, 40 slices             14.83 us each
  circle search, fast   (  1829 circles)            26.3 ms  FS 0.9416  (-0.18% vs brute)
  circle search, normal (  5098 circles)            55.9 ms  FS 0.9407  (-0.28% vs brute)
  brute-force grid      (163800 circles)          1578.2 ms  FS 0.9433
  full 6 h run, normal (13 checkpoints)          1712.4 ms  water books closed to 8.9e-17
  full 6 h run, fast                             289.4 ms
  FORM design point (5 inputs, 3 iterations)     1320.3 ms  beta -0.50
```

On the 2-core cloud machine this was built on. `risk` takes about 10 seconds (one FORM search and
80 importance samples, each a full drying-and-search run, spread over the cores); `design` about
20 seconds.

## Security

- **Input files**: castle files must be regular files (symlinks are not followed), at most 16 KB of
  valid UTF-8, at most 200 lines of 400 characters. Control characters, including terminal escape
  sequences, are refused. Every key is on a whitelist, every number must match a plain decimal
  pattern and lie in a stated range, so NaN, infinities, hex and absurd values never reach the maths.
- **Bounded work**: the grid is capped at 60,000 cells, time at 48 hours, samples at 1,000 (Monte
  Carlo 2,000), and each command stops cleanly after 10 minutes of wall-clock time.
- **Output**: `report` writes only a `.html` file in an existing directory, refuses symlinks and
  non-regular files, and opens the file with `NOFOLLOW_LINKS`. Every string from the castle file is
  HTML-escaped, and the page carries a Content-Security-Policy that blocks all network loads.
- **No eval, reflection, deserialisation, shell calls or network access.** No secrets.
- **Known limits**: there is a small window between checking the output path and opening it (the
  open itself still refuses a symlink). The tool trusts the JVM and the file system. No software is
  completely secure; this is careful, not proven.

## Limits of the model

The castle is treated as a long wall seen end-on (plane strain), so round towers are a little
stronger than reported. Slip surfaces are circles; Bishop's method runs about 15% conservative on
near-vertical faces with friction compared with Culmann's planar wedge. Waves, footsteps, wind and
vibration are not modelled, nor is sea water topping the beach. The sand parameters are estimates
unless you measure them; `risk` shows which ones matter.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the physics, the algorithms and their references.
