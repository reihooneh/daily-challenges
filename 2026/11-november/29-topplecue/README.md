# Topplecue

**Times a domino run so every branch's finale falls on its cue.**

You have one push, a trunk that splits into branches, and a song. The heart should fall on the chorus and the spiral on the last beat. Topplecue works out how many dominoes to put in each segment so the falling wave arrives on time. It simulates the falling dominoes as linked rigid bodies that hit each other with plastic impacts, then searches the sets of reachable times backwards from each cue.

## Features

- **Rigid-body wave model.** Each domino tips over its front edge. Leaning dominoes slide on each other's faces, so the whole leaning train moves with one degree of freedom. Energy is conserved between impacts, and each impact is perfectly plastic (Carnot's theorem). There is no lookup table of measured speeds.
- **Exact cue planning.** Domino counts are integers, so each segment has a finite menu of travel times. Topplecue keeps the exact set of moments each segment may start, as a union of intervals, from the leaves back to the root.
- **Best effort when the cues are impossible.** Bisection finds the smallest worst-case miss any plan could reach. It also reports that figure when the cues are easy, so you know how much slack you have.
- **Calibration from one stopwatch reading.** Time a straight line of your own dominoes, and Topplecue fits the extra energy lost per impact (friction, sound, wobble).
- **Two outputs.** A text table with a tree, plus a timeline, and an SVG with the timeline and the wave-speed curve. The chosen pitch of each segment is marked on the curve.
- No dependencies outside the Rust standard library.

## Example

`examples/finale.txt`:

```text
domino 4.8 0.75          # standard 48 x 24 x 7.5 mm dominoes
pitch 1.6 4.5 2.4        # smallest, largest, preferred pitch (cm)
push 4                   # a firm finger flick, rad/s
tolerance 0.02           # seconds either side of each cue

segment trunk - 240
segment fork-a trunk 120
segment heart fork-a 150 cue 4.3
segment star fork-a 135 cue 4.3
segment spiral trunk 310 cue 4.9
segment spiral-tail spiral 60
```

```text
$ topplecue plan examples/finale.txt --svg examples/finale.svg
Topplecue plan · domino 4.80 x 0.75 cm · pitch 1.60-4.50 cm · push 4.0 rad/s
All 3 cues met within ±0.020 s (worst miss 0.0198 s; the tightest any plan can do is 0.0002 s).

segment              dominoes pitch cm  gap cm wave m/s  start s    end s    cue s   miss s
trunk                     100    2.400   1.650    1.235    0.000    2.161        -        -
└ fork-a                   50    2.400   1.650    1.235    2.161    3.133        -        -
  └ heart                  69    2.174   1.424    1.264    3.133    4.320    4.300  +0.0198
  └ star                   45    3.000   2.250    1.175    3.133    4.281    4.300  -0.0186
└ spiral                   90    3.444   2.694    1.140    2.161    4.881    4.900  -0.0191
  └ spiral-tail            25    2.400   1.650    1.235    4.881    5.367        -        -

Total dominoes: 379 · last domino falls at 5.367 s

Timeline (each column 0.089 s, ◆ = cue)
trunk              █████████████████████████····································
  fork-a           ························████████████·························
    heart          ···································█████████████◆············
    star           ···································█████████████◆············
  spiral           ························███████████████████████████████◆·····
    spiral-tail    ·······················································██████
```

![Timeline and wave-speed curve](examples/finale.svg)

The heart and the star share a parent but differ in length by 15 cm. Topplecue packs the heart tighter (2.17 cm, faster wave) and spaces the star out (3.00 cm, slower wave), so both land on the chorus.

```text
$ topplecue speed        # a few of the 13 rows
 pitch cm  wave m/s  ms/domino   dominoes/m
     1.65     1.366      12.08         60.6  ██████████████████████████████
     2.39     1.236      19.29         41.9  ███████████████████████████
     3.37     1.146      29.37         29.7  █████████████████████████
     4.59     1.067      43.03         21.8  ███████████████████████
```

## Run file

| Line | Meaning |
|---|---|
| `domino H T` | height and thickness in cm (default 4.8 × 0.75) |
| `pitch MIN MAX [PREFER]` | allowed front-to-front spacing in cm; the planner leans towards PREFER |
| `push W` | starting kick in rad/s (a standard domino needs about 2.7 to tip at all) |
| `tolerance S` | seconds either side of a cue |
| `loss F` | extra fraction of speed lost per impact, 0 to 0.6 |
| `calibrate PITCH COUNT SECONDS` | a measured straight line; fits `loss` for you |
| `segment NAME PARENT LENGTH [cue S]` | a stretch of run, in cm. The first segment has parent `-`. Each segment's last domino knocks over the first domino of every child |

## Run and test

```bash
cargo run --release -- plan examples/finale.txt --svg finale.svg
cargo run --release -- speed --height 4.8 --thickness 0.75
cargo test
cargo clippy --all-targets -- -D warnings
```

The 27 tests cover:

- the physics, checked against an independent RK4 integration and dimensional analysis;
- a check that no impact ever creates energy;
- the planner, checked against brute force over every combination of counts;
- hostile input: NaN and infinity, huge files, NUL bytes, symlinks, hostile names, too many segments, and output paths that are not `.svg`.

## Security

What is protected:

- **Input is bounded.** Files must be regular files of at most 64 KiB (symlinks, folders and devices are refused) and valid UTF-8. The limits are 600 lines, 64 segments and 60,000 possible dominoes. Every number must be finite and inside a physical range.
- **Names are restricted** to letters, digits, `-` and `_`, at most 32 characters. Error messages echo at most 20 characters of bad input.
- **Structure is checked.** A parent must be defined before its children, so cycles cannot be written. There is exactly one root.
- **Output is controlled.** The SVG is written only to a `.svg` path in an existing folder, and never through a symlink. All text in it is escaped.
- **Work is bounded.** The interval sets have a size cap and the bisections have fixed iteration counts.
- There is no `unsafe` (`forbid`), no shell, no `eval`, no deserialisation library, no network and no dependencies.

Known limits:

- The model has frictionless contacts, perfectly plastic impacts and dominoes that never slide on the floor. Real waves lose more energy, which `calibrate` corrects with a single number. Use one measurement of your own set before a big build.
- Branch segments use the steady wave speed. The short speed-up or slow-down where the pitch changes, and the moment a fork splits, are not modelled. Leave a little tolerance.
- Only the root's start is simulated exactly. Time from a real finger push varies by tens of milliseconds.
- No software is completely secure. The code was written carefully and tested against hostile input, but it has not been independently audited.
