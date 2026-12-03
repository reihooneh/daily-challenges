# Ladlewise

**Plans the löyly: when to throw water on the sauna stones, and how much, from the physics of the room and the person on the bench.**

Throwing water on hot stones (löyly) turns a dry 80 °C room into a wave of steam. When the air's dew point climbs above your skin temperature, that steam *condenses on you* and hands over its latent heat. That is the "bite" you feel, and it heats your body much faster than dry air does. Ladlewise simulates the whole evening: the heater warming the room under its thermostat, every ladle of water flashing off the stones, the steam spreading and venting away, and your body's core and skin temperatures responding through a standard thermoregulation model. Then it searches for the ladle schedule that keeps the heat you feel in the band you like without pushing your core temperature past your limit.

> Not medical advice. If you have a heart condition, are pregnant, unwell or have been drinking, ask a doctor before using a sauna at all. The model is uncalibrated against your body; treat its limits as rough guides.

## Features

| Command | What it solves |
|---|---|
| `simulate` | A minute-by-minute timeline of the session: air at head height, humidity, dew point, skin and core temperature, the heat flux you feel, every ladle and thermostat click. Optional SVG chart. |
| `plan` | The ladle schedule (times and volumes) that keeps felt heat in your band while respecting core, skin and burn limits. CMA-ES with restarts, compared with your own plan. |
| `size` | The smallest heater that gets the room ready within your preheat time (bisection on power), with a table of common heater sizes and the "1 kW per m³" rule of thumb for contrast. |
| `spread` | How much the answer moves when the inputs nobody measures at home (wall losses, ventilation, how well the stones hand heat to the air, ...) vary: Latin-hypercube runs with 5/50/95 % bands, drawn on the chart. |
| `sensitivity` | Sobol' first-order and total-effect indices with bootstrap intervals: which unknown input matters most for your core temperature, felt heat, minutes in band or warm-up time. |
| `bench` | Solvers against a tight reference, CMA-ES against an exhaustive grid, and the Sobol' estimator against the Ishigami function's exact indices. |
| `check` | Validates a sauna description and prints every value it will use. |

What is inside (details in [HOW-IT-WORKS.md](HOW-IT-WORKS.md)):

- **Room model.** Moist air tracked as total enthalpy plus vapour mass, so the energy books close exactly (the residual is printed: about 1e-15 of the energy supplied). Also heater stones, warming wood panelling, wall losses, ventilation, a vertical temperature gradient, a thermostat bulb that lags, and ladle water flashing off the stones.
- **Bather model.** Gagge's two-node model (core and skin) with skin blood flow and sweating control, convection, radiation from walls and stones, sweat evaporation and **condensation of steam onto the skin**. The Henriques burn integral runs on skin surface temperature as a safety check.
- **Two ODE solvers.** TR-BDF2 (L-stable, implicit, Newton with a reused Jacobian) and Dormand-Prince 5(4). Both use adaptive steps and locate thermostat clicks by bisection. The default `auto` mode starts explicit and switches to TR-BDF2 when the step count shows stiffness.
- **CMA-ES**, written from Hansen's tutorial, for the ladle schedule. **Sobol' indices** (Saltelli 2010 / Jansen 1999) with bootstrap intervals. **Latin hypercube** sampling. **Bisection** for heater sizing.

## Example

```
$ ./bin/ladlewise simulate examples/home-sauna.ini
LADLEWISE · session timeline
  8.4 m3 room, 6.0 kW heater with 25 kg of stones set to 80 °C; head 1.88 m above the floor

  time   bench   RH   dew  skin   core  felt heat 0-445 W/m2 (band 180-320)  events
  0:00   77.8°   3%    9°  34.0 37.00  ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓▓▓█████████  · bather sits down
  1:00   76.9°   3%   10°  37.5 37.00  ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓▓▓███        · heater on
  2:00   81.3°   3%   11°  39.3 37.07  ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓▓▓│          · heater off
  3:00   82.9°   3%   13°  39.9 37.20  ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓  │          ◆ 150 ml on the stones
  4:00   78.1°   9%   30°  39.8 37.35  ░░░░░░░░░░░░░▓▓▓▓▓▓    │
  ...
  11:00  80.4°  12%   36°  40.8 38.40  ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓  │          ◆ 200 ml on the stones, · heater off
  12:00  84.1°  16%   43°  41.6 38.57  ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓▓▓█████
  13:00  78.2°  19%   42°  41.9 38.76  ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓▓▓██
  14:00  76.6°  20%   42°  41.9 38.94! ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓▓▓│          · heater on
  15:00  77.6°  18%   41°  41.9 39.11! ░░░░░░░░░░░░░▓▓▓▓▓▓▓▓▓ │          · bather leaves

  ░ below the band   ▓ in the band   █ above it   ! core above 38.8 °C

  Room ready (thermostat first cuts out) after 33:53
  Felt heat in the band for 9.0 of 15.0 minutes (mean 313 W/m2, peak 445)
  Core peaked at 39.11 °C (limit 38.8)  <- over the limit: leave sooner or ladle less
  Skin surface peaked at 42.4 °C (sting limit 43.0); burn integral 0 (limit 0.05)
  Steam: dew point up to 43.6 °C, RH at the bench up to 20%; it condensed on skin for 2.4 min
  Sweat 0.18 L · heat taken in by the bather 540 kJ · heater energy so far 4.06 kWh
  Energy books balance to 2.7e-15 of the energy supplied
```

The last 200 ml ladle pushes the dew point to 43 °C, above skin temperature, so steam condenses on the skin and core temperature passes the limit. The planner finds a better evening:

```
$ ./bin/ladlewise plan examples/home-sauna.ini
  your plan : 150 ml at 3:00, 150 ml at 7:00, 200 ml at 11:00 objective 3.2519,  9.0 min in band, core 39.11 °C
  best plan : 171 ml at 0:00                                 objective 0.0162, 13.5 min in band, core 38.79 °C
  searched 231 sessions; best objective by evaluations: 1:3.7393 41:0.0251 81:0.0206 121:0.0176 161:0.017 201:0.0162 231:0.0162
```

In this room, steam lingers (three air changes an hour means a 20-minute time constant). So one early ladle keeps the felt heat in the band for 13.5 minutes and stays under the core limit, while three spread-out ladles stack up and overshoot. Four ladles were allowed; the search shrank the rest below 20 ml and dropped them.

```
$ ./bin/ladlewise size examples/cold-cabin.ini
    heater  warm-up to the thermostat
     3.6 kW  never      too slow
     4.5 kW  109:42     too slow
     6.0 kW  68:28      too slow
     8.0 kW  46:06      meets
     ...
  Smallest heater that is ready within 50 min: 7.56 kW (bisection to 0.05 kW)
  Rule of thumb (1 kW per m3) would say 10.0 kW.

$ ./bin/ladlewise spread examples/home-sauna.ini
  40 runs                           5 %     median       95 %
  warm-up, min                    30.13      34.77      40.16
  peak core, °C                   38.66      39.19      40.14
  minutes in band                  0.00       7.06      13.22
  mean felt heat, W/m2           238.53     325.85     481.53
  peak dew point, °C              41.63      43.69      44.82
  peak skin surface, °C           41.31      42.70      45.09

$ ./bin/ladlewise sensitivity examples/home-sauna.ini
  576 sessions; output variance 0.184
  input                    first-order (90 % CI)  total effect (90 % CI) share of total
  stone-to-air transfer     0.79 (-0.57.. 2.32)  0.78 ( 0.59.. 1.05)  █████████████████████████
  height gradient          -0.04 (-0.52.. 0.59)  0.12 ( 0.08.. 0.16)  ████
  skin convection           0.08 (-0.24.. 0.36)  0.03 ( 0.02.. 0.05)  █
  ventilation               0.08 (-0.15.. 0.28)  0.02 ( 0.01.. 0.03)  █
  ...
```

Almost all the uncertainty in how hot you get comes from one number: how quickly the stones hand their heat to the air. That sets how hot the stones run, and so how much steam each ladle makes. The first-order intervals are wide at the default N = 64, while total effects are much tighter. That is normal for these estimators; use `--n 256` for a tighter split.

`--svg FILE` on `simulate`, `plan` or `spread` draws three panels (air and dew point, body temperatures with the core limit, felt heat with the wanted band and the ladles), with 90 % bands on `spread`.

## Run it

Ruby 3.0 or newer, standard library only (no gems).

```
cd 2026/12-december/04-ladlewise
./bin/ladlewise simulate examples/home-sauna.ini --svg session.svg
./bin/ladlewise plan examples/home-sauna.ini --ladles 4 --evals 300
./bin/ladlewise size examples/cold-cabin.ini
./bin/ladlewise spread examples/club-sauna.ini --runs 60 --svg bands.svg
./bin/ladlewise sensitivity examples/home-sauna.ini --output band
./bin/ladlewise bench
```

A sauna description is a small INI file. Every key is optional and has a default; `ladlewise check FILE` prints them all.

```ini
[room]
volume_m3 = 8.4
wall_u = 0.35          # W/(m2 K) through the walls
ach = 3                # air changes per hour
[heater]
power_kw = 6
stones_kg = 25
setpoint_c = 80
[bather]
mass_kg = 75
bench_m = 1.0
[session]
preheat_min = 45
duration_min = 15
ladles = 3:150, 7:150, 11:200     # minute:ml
[plan]
felt_lo = 180                     # the felt-heat band you like, W/m2
felt_hi = 320
[limits]
core_max_c = 38.8
```

## Test

```
ruby -w test/run_all.rb
```

52 tests, 211 assertions, about 11 s. Highlights:

- TR-BDF2 is shown to be second order (the error falls 4× when h halves) and stays stable on a system with eigenvalues −1 and −1000 at steps 30× beyond the explicit limit. Both adaptive solvers match the exact solution, and event times match the analytic crossing.
- The energy books (stored + lost + given to the bather − supplied) close to 1e-9 with both solvers, with a bather and ladles. Both solvers agree on core temperature to 2 mK and on ready time to 0.5 s.
- Physics sanity: steam condenses on skin only after a big ladle, more water heats the core, a bigger heater warms faster, a bather in 30 °C air stays near 37 °C, and a typical session's core rise falls in the range Finnish sauna studies report.
- Regression for the phantom-steam bug the benchmark found (see HOW-IT-WORKS).
- CMA-ES matches or beats an exhaustive 10 × 10 grid; heater sizing matches a 0.25 kW scan; CMA-ES finds the minima of an ill-conditioned ellipsoid and Rosenbrock reproducibly.
- Sobol' indices match the Ishigami function's analytic values within 0.05, and an additive function's split exactly.
- Hostile input: NaN, Infinity, `1e999`, hex, backticks, `system('id')`, control bytes, invalid UTF-8, 500-line and 70 KB files, overlong lines, symlinks, directories, duplicate keys, a head in the ceiling, ladles after the session ends, out-of-range overrides, unknown options, oversized budgets, and an SVG path that is a symlink to another file (refused, target untouched).

Lint: `ruby -wc` on every file and the whole suite under `ruby -w` are warning-free. RuboCop could not be installed in the build environment (the gem registry was blocked), so it has not been run.

## Benchmark

`./bin/ladlewise bench` on the build machine (Ruby 3.3, one core):

```
1. Both solvers against a tight reference (preheat + session)
   solver            rtol     steps    rhs evals  seconds  end core err peak felt err  energy err
   TR-BDF2          1e-03     35+92    1937+3487    0.128     3.5e-04 K   1.1e+00 W/m2     1.3e-13
   TR-BDF2          1e-04    44+112    2102+4070    0.180     6.1e-04 K   4.1e-01 W/m2     1.7e-13
   TR-BDF2          1e-06   130+291    3571+7330    0.317     3.7e-05 K   1.5e-02 W/m2     3.6e-13
   Dormand-Prince   1e-04     52+96     875+1379    0.030     6.4e-05 K   1.3e-01 W/m2     0.0e+00
   Dormand-Prince   1e-06    73+131    1029+1631    0.036     4.1e-07 K   8.9e-04 W/m2     1.1e-15

   A stiff room (1.5 m3 barrel, steam flashes off in 1 s) at loose and normal tolerance:
   TR-BDF2          1e-03    53+107    3325+5292    0.144     1.0e-03 K
   Dormand-Prince   1e-03    74+268    1421+3234    0.080     1.5e-03 K
   TR-BDF2          1e-04    67+124    3567+5816    0.257     3.4e-04 K
   Dormand-Prince   1e-04    82+274    1477+3311    0.085     9.5e-05 K

2. CMA-ES against an exhaustive 12 x 12 grid (one ladle)
   grid search : objective 0.10093 with 150 ml at 0:20, 144 runs, 2.20 s
   CMA-ES      : objective 0.09956 with 155 ml at 0:01, 55 runs, 0.90 s

3. Sobol' estimator against the Ishigami function's exact indices
   N =  256 ( 1280 evals): max error first-order 0.084, total 0.151  (0.01 s)
   N = 1024 ( 5120 evals): max error first-order 0.024, total 0.028  (0.04 s)
   N = 4096 (20480 evals): max error first-order 0.027, total 0.010  (0.14 s)
```

An honest reading: a normal sauna is only mildly stiff (the fastest time constant is the air, about 40 s). So the explicit solver is faster in wall time here, and `auto` uses it first. In the stiff barrel sauna it needs 2.5× more steps than TR-BDF2 during the session, which is the stiffness showing. Ruby's cost per implicit step (a finite-difference Jacobian and LU solves) still keeps it ahead on the clock. CMA-ES beats the grid with 38 % of the runs. Whole commands: `simulate` 0.3 s, `plan` 6.5 s, `spread` (40 runs) 1.3 s, `sensitivity` (576 sessions) 25 s.

## Security

What is protected:

- **No code execution from input.** No `eval`, `system`, backticks, `Marshal`, YAML or JSON object loading. The config reader is a hand-written line parser with a fixed list of sections and keys. Numbers must match a strict decimal pattern (no hex, underscores, `NaN`, `Infinity` or three-digit exponents), and every number has a range.
- **Bounded input.** Config files are capped at 64 KB, 400 lines and 300 characters a line; at most 20 ladles; control bytes and invalid UTF-8 are rejected. Command-line options are typed and range-checked, and there are at most 30 arguments.
- **Safe files.** Configs must be regular files (symlinks refused via `lstat`). The SVG writer requires a `.svg` name, refuses to overwrite anything that is not a regular file, opens with `O_NOFOLLOW`, and caps the output at 4 MB. All text in the SVG is XML-escaped, and it contains no scripts.
- **Bounded work.** Every command has a wall-clock budget (`--budget`, default 300 s, at most 3600 s). Each solver run has a step cap; Newton iterations, CMA-ES generations, bisections and bootstrap replicates are all bounded.
- **No network, no dependencies.** Standard library only, so there is no supply chain to pin.

Known limits: no software is completely hack-proof. A determined user can still pick inputs within range that make a slow but finite run up to the budget. The SVG is safe to open in a browser, but other tools that render SVG have had their own bugs. Most importantly, the physiology is a model: its safety limits are not a medical guarantee.

## Files

```
bin/ladlewise                 command line entry point
lib/ladlewise/psychro.rb      moist-air properties (Hyland-Wexler)
lib/ladlewise/config.rb       strict INI reader and value ranges
lib/ladlewise/linalg.rb       LU with pivoting, Jacobi eigenvalues
lib/ladlewise/integrators.rb  TR-BDF2, Dormand-Prince, adaptive driver with events
lib/ladlewise/model.rb        sauna room + Gagge two-node bather
lib/ladlewise/session.rb      thermostat, ladles, metrics, energy books
lib/ladlewise/cmaes.rb        CMA-ES
lib/ladlewise/planner.rb      ladle planner, heater sizing
lib/ladlewise/sensitivity.rb  Latin hypercube, spread bands, Sobol' indices
lib/ladlewise/render.rb       terminal timeline, SVG chart
lib/ladlewise/bench.rb        benchmark
lib/ladlewise/cli.rb          subcommands
examples/*.ini                a home sauna, a club sauna, a draughty cabin
test/                         minitest suite
```
