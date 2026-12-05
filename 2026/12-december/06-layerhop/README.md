# Layerhop

**Steer a hot-air balloon you cannot steer. Layerhop learns the morning's winds from a few
reports, flies a thermal model of your balloon through them, and finds the climbs and descents
that put the basket down on the target, with honest odds of getting there.**

A hot-air balloon has no rudder. It goes wherever the air it sits in is going. But the wind turns
and strengthens with height, so a pilot steers by choosing a layer: low and slow toward the north,
then up into the westerlies, then down again to land. Competition pilots do this in their heads
from a pilot balloon (pibal) and the tracks of balloons already in the air. Layerhop does it with
the tools used for robots and weather:

1. **Input layer.** A strict flight-file parser: launch, target, task type, height limits, balloon,
   wind reports, landing fields and zones to avoid. Every number is range-checked.
2. **Wind engine.** Gaussian-process regression over height and time (Matern 5/2 kernel,
   hyperparameters by maximum marginal likelihood: grid start, then Nelder-Mead), with closed-form
   leave-one-out error. Its posterior on a height-time grid gives both the wind to plan with and
   whole, coherent wind fields to sample.
3. **Balloon engine.** A lumped thermodynamic model of the envelope in the standard atmosphere:
   buoyancy, drag, added mass, burner heat, fabric losses, adiabatic cooling on the climb and the
   parachute vent, integrated by RK4, flown by a pilot model that pulses the burner to follow a
   height plan. Gives the ceiling (by bisection), propane burn and endurance.
4. **Planner.** Model Predictive Path Integral control (MPPI) over the height of each segment, with
   correlated noise so samples explore whole manoeuvres. It plans on a fast surrogate, then a
   **two-fidelity defect correction** re-aims it with a handful of full-model flights.
5. **Reachable set.** Random layer-switching plans, wrapped in a convex hull (monotone chain).
6. **Uncertainty layer.** Monte Carlo over wind fields drawn from the GP posterior: landing cloud,
   95% ellipse, chance of scoring (Wilson interval), chance of landing in an avoid zone and which
   field you will probably use, checked against the exact Gaussian answer.
7. **Output.** Tables, a text map with the track drawn in height digits, a height-time chart, and
   a self-contained SVG flight sheet.

![Flight sheet for the example flight](docs/flight-sheet.svg)

## Commands

| Command | What it answers |
|---|---|
| `winds FILE` | What is the wind at each height, now and later, and how sure are we? How much steering is there? |
| `ceiling FILE` | How hot must the envelope be to hold each height, what does that burn, and how high can we go? |
| `fly FILE --plan 120@0,550@35,1000@40` | Fly this plan with the full thermal model: minute-by-minute timeline, landing, propane |
| `plan FILE [--robust N] [--iters N]` | Which heights, when, reach the target? (MPPI plus full-model correction) |
| `reach FILE [--samples N]` | Everywhere this morning's winds can take us, and how far each single height goes |
| `spread FILE [--plan P] [--samples N] [--model fast\|full]` | Where will we really land, given what we don't know about the wind? |
| `bench` | Timings, MPPI against brute force, and Monte Carlo against the exact variance |

`--svg NAME.svg` writes the flight sheet for `fly`, `plan` and `spread`. `--seed N` makes every
random step reproducible (default 7).

## Example output

A winter dawn task near Canberra, target 15.6 km to the east-north-east (`examples/dawn.flight`).
Low down the wind comes from the south; at 1,500 m it comes from 300 degrees. No single height
gets there: the best one misses by 9 km.

```
$ lua5.4 layerhop.lua plan examples/dawn.flight
Dawn task, Yarralumla: planning the climb and descent
  launch 580 m above sea level, 4 C; target 15.65 km at 063 deg; 60 min then land; heights 100-1500 m

  MPPI: 12 segments of 5 min, 2064 plans scored, cost 9128 -> 135
  two-fidelity correction against the full thermal model: miss 177 m -> 13 m

    minutes   height  wind there
  ---------  -------  ------------------------
        0-5    115 m  ↑ 3.1 m/s from 168
       ...
      30-35    123 m  ↑ 3.3 m/s from 175
      35-40    549 m  ↗ 6.8 m/s from 239
      40-45    945 m  → 8.8 m/s from 279
      45-50   1076 m  → 9.6 m/s from 288
      50-55   1100 m  → 9.8 m/s from 289
      55-60   1016 m  → 9.3 m/s from 284

  fast model miss 160 m; best single height (459 m) misses by 9.08 km
  full thermal model, flying the same plan:
  landed after 71.3 min at (14006, 7011): 13 m from the target  (inside the scoring circle)
  propane used 22.2 kg of 80, burner on 8% of the time, hottest envelope 81 C

  +------------------------------------------------------------------+  N
  |                                                      oo          |  ^
  |                                                   ooo  oo        |
  |        455666                                     oo    o        |
  |    33344    666666666                              oooooF        |
  |  233                 666667                                X     |
  |  2                         777777                         21     |
  |  1                               7776666                 22   F  |
  |  1                                     666666666    44433        |
  |  1                                             655554            |
  |  11                                               F              |
  |   1                                                              |
  |    11                                                            |
  |     11                                                           |
  |      L                                                           |
  +------------------------------------------------------------------+
   |-------| 2 km
  L launch   X target   F field   0-9 track height (9 = ceiling)   o avoid zone

  1167 m |                                              #####    :
  1000 m |                                    ---########   #######
   833 m |                                      ##               :##
   500 m |                                --####                 :   ###
   167 m |-#################################                     :       ##
     0 m |##                                                     :        ##
         +------------------------------------------------------------------
          0        10       20       30       40        50       60       70  min
```

Sit low and drift north for 35 minutes, then climb into the westerlies and ride them in. And the
honest part: how much of that 13 m survives the wind we haven't measured?

```
$ lua5.4 layerhop.lua spread examples/dawn.flight
  mean landing (14064, 6905), 114 m from the target
  95% ellipse: 7.45 km by 6.99 km, long axis toward 138 deg
  chance of scoring (within 150 m): 0.0%  (95% interval 0.0-1.0%)
  chance of landing in an avoid zone: 5.0%
  check: exact Gaussian sd 1458 m per axis; Monte Carlo 1471 m east, 1480 m north

  landing           chance
  ----------------  ------  ------------------------------
  within 150 m          0%  ..............................
  within 500 m          4%  #.............................
  within 1.00 km       22%  #######.......................
  within 2.00 km       61%  ##################............
  within 4.00 km       97%  #############################.
```

A wind error of half a metre per second, held for an hour, is 1.8 km. That is why pilots keep
watching their drift and re-planning in the air, and it is what this number is for: a plan that
is perfect on paper is a 1-in-5 chance of being within a kilometre.

```
$ lua5.4 layerhop.lua winds examples/dawn.flight     (excerpt)
  learned: signal 4.97 m/s, height scale 779 m, time scale 600 min
  leave-one-out error 1.03 m/s (a single mean wind would miss by 5.01 m/s)
   1500 m     ↘ 10.9 m/s 300 ±0.9     ↘ 10.9 m/s 300 ±1.0     ↘ 10.8 m/s 300 ±1.1
    722 m     →  7.5 m/s 258 ±0.4     →  7.7 m/s 258 ±0.5     →  7.8 m/s 257 ±0.7
    100 m     ↑  3.0 m/s 165 ±0.4     ↑  3.1 m/s 170 ±0.5     ↑  3.2 m/s 175 ±0.7
  steering: the layers at 1500 m and 100 m differ by 136 degrees at launch

$ lua5.4 layerhop.lua ceiling examples/dawn.flight   (excerpt)
   height       air    envelope    burner     propane  endurance
      0 m     4.0 C        71 C    185 kW   14.4 kg/h    334 min
   1200 m    -3.8 C        72 C    209 kW   16.3 kg/h    295 min
  ceiling (envelope at 120 C): 6.75 km with full tanks, 7.98 km with tanks nearly empty
```

## Run and test

```sh
lua5.4 layerhop.lua plan examples/dawn.flight --svg sheet.svg
lua5.4 layerhop.lua help
lua5.4 test/test_layerhop.lua      # 40 tests
luacheck layerhop layerhop.lua test
```

Lua 5.4 and nothing else: no libraries, no LuaRocks. Without a `lua5.4` binary,
`python3 tools/lua.py layerhop.lua ...` runs the same code on lupa's embedded Lua 5.4
(`pip install lupa`).

The tests check every numerical piece against something independent: Cholesky against Gaussian
elimination, the GP mean and log likelihood against the textbook formulas, RK4 against the exact
solution of the envelope's cooling law, the bisection ceiling against the equilibrium temperature,
both balloon models against uniform-wind drift, MPPI against a 3,600-plan brute force, Monte
Carlo against the exact Gaussian variance, posterior samples against the posterior covariance,
and the hull against a point-in-polygon check. Then they throw hostile input at the parser and the
command line.

## Benchmark

`lua5.4 layerhop.lua bench` on one core of the build machine (Lua 5.4.6):

| Task | Time |
|---|---|
| Setup: GP fit + 520-node posterior covariance and its Cholesky | 381 ms |
| GP hyperparameter fit (6 reports) | 4.1 ms |
| Full thermal model, 60 min at 1 s steps | 40 ms |
| Fast surrogate, one flight | 0.17 ms |
| Brute force, 3,600 two-segment plans | 735 ms |
| MPPI, 780 plans | 122 ms |
| Monte Carlo, 400 posterior wind fields | 1.4 s |

On the two-segment benchmark task MPPI found a plan with cost 162 against the brute-force grid's
306 (60 heights per segment, 24 m apart) with 5 times fewer flights: MPPI's heights are continuous,
and 24 m of height is worth 140 m of drift here. The Monte Carlo landing spread matched the exact
Gaussian standard deviation to 1-2% (1,424 m exact, 1,408 / 1,388 m sampled).

## Security

What is protected:

- **Input is data, never code.** The flight file is parsed by hand with Lua patterns: no `load`,
  no `dofile`, no `require` of anything user-named, no shell, no `os.execute` or `io.popen`.
- **Bounded input.** Files over 256 KB, more than 4,000 lines, lines over 400 characters, more
  than 200 wind reports, 50 fields or 50 zones are refused before any work is done. The size is
  checked with `seek` before reading, and directories and other non-files are refused.
- **Strict numbers.** Decimal only (no hex, `nan`, `inf` or `1e400`), finite, inside a physical
  range for each field. Unknown directives, unknown keys and repeated keys are errors, not ignored.
- **Bounded work.** Sample counts, MPPI iterations, plan length and the GP grid (520 nodes) are
  capped, so no input can make a run take more than seconds.
- **Safe output.** `--svg` takes a plain file name ending in `.svg`, written in the current folder
  only: no paths, no `..`, no hidden files. Every label is restricted to a safe character set by
  the parser and escaped again by the SVG writer; the SVG has no scripts or external references.
- **Clean failures.** Bad input gives one `error:` line and exit code 2, never a stack trace.
- **No dependencies, no secrets, no network.**

Known limits: no software is completely secure. Pure Lua cannot tell a symlink from a file, so a
symlink named like your `--svg` output in the current folder would be followed; opening a named
pipe as the flight file waits for a writer. The model is a planning aid, not a navigation
instrument: it knows nothing about terrain, airspace, thermals, fog or sea breezes, and its odds
are only as good as the wind reports you give it.
