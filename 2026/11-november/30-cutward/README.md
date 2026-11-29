# Cutward

**Where to start the tile grid so no piece against a wall is a sliver.**

Tilers say "never start in the corner": a full tile in one corner pushes all the leftover width to the far wall, and you end up with a 12 mm strip that snaps when you cut it and looks wrong forever. Fixing that by eye is easy in a rectangle and hard in a real room with a jog for the shower, a vanity and a toilet in the way, and a half-bond pattern where every other row moves sideways.

Cutward takes the room outline, the things that stay untiled, the tile, the joint and the bond, and finds **exactly** where to start the grid so the thinnest cut anywhere is as thick as possible. Then it lays every tile for real, measures every piece and writes a cut list.

## Features

- **Rectilinear rooms** up to 64 corners (L-shapes, alcoves, shower recesses) and up to 16 rectangular obstacles (vanity, bath, island bench, toilet).
- **Stack, half and third bond.** In a running bond, which rows a short wall meets changes the answer; Cutward handles that exactly.
- **Exact optimiser.** The smallest cut is a lower envelope of sawtooth functions of the grid offset; its maximum is found from a short list of breakpoints and crossings, not by trying offsets. Tests check it against a 60 x 60 grid search on 40 random rooms.
- **Turns the tile** when that's better (a 600 x 100 plank in a 650 mm deep room), unless you say `orientation as-given`.
- **Pins:** put a grout line or a tile centre on a line you choose (`pin centre-x 1185` for a doorway or the middle of a bench).
- **Real layout:** every tile clipped against the floor, notched pieces around obstacles, and pieces cut on two sides that a per-wall view can't see.
- **Cut list and tiles to buy**, with a spare allowance.
- **HTML report** (`--html`): the plan side by side with "full tile in the corner", a map of every possible start, and the cut list. It works on phone, tablet and desktop, in light and dark mode, with no scripts.

## Example

`examples/ensuite.txt`:

```
name Ensuite
tile 600 300
grout 3
bond half
min-cut 75
room 0 0, 2370 0, 2370 1620, 1450 1620, 1450 2510, 0 2510
obstacle Vanity 0 1880 1450 2510
obstacle Toilet 1650 1120 2370 1620
```

```
$ php bin/cutward examples/ensuite.txt
Cutward: Ensuite  (600 x 300 tile, 3 mm joint, half bond)

Start the grid here
  Lay tiles 300 along x (turned 90 degrees)
  Put a tile's lower-left corner at x = 3 mm, y = 517 mm

                                    Cutward  from corner
  Thinnest cut                      83.5 mm        62 mm
  Pieces under 75 mm                      0            3
  Tiles laid                             28           28
  Full tiles                             11           14
  Cut tiles                              17           14
  To buy (+10% spare)                    31           31

Cut list (width x height, mm)
     7  300 x 514
     4  300 x 157
     1  284 x 600 notched
     1  246 x 600
     1  235 x 157
     1  152 x 600
     1  152 x 514
     1  95 x 514
```

On the open kitchen (`examples/kitchen.txt`, 450 mm tiles around an island) the thinnest cut goes from 48 mm to 143 mm, using 4 fewer tiles. On the hallway (`examples/hallway.txt`, 1200 x 200 planks in a third bond) it goes from 9.3 mm to 160 mm.

## Room file

| Setting | Meaning | Default |
|---|---|---|
| `tile W H` | tile size in mm (20 to 2000) | required |
| `room x y, x y, ...` | outline corners in mm, walls along x or y only | required |
| `grout MM` | joint width (0 to 20) | 3 |
| `bond stack\|half\|third` | how far each row moves sideways | stack |
| `orientation any\|as-given\|rotated` | may the tile turn 90 degrees | any |
| `min-cut MM` | thinner pieces count as slivers | 50 |
| `obstacle Name x0 y0 x1 y1` | rectangle that isn't tiled | none |
| `pin grout-x\|grout-y\|centre-x\|centre-y AT` | joint or tile centre on that line | none |
| `slack MM` | starts this close to the best are compared by tile count | 5 |
| `waste PERCENT` | spare tiles to buy | 10 |
| `name Text` | title of the report | Floor |

Measure to where the tile edge will be (the wall minus your expansion gap). `#` starts a comment.

## Run

Needs PHP 8.1 or later, nothing else.

```
php bin/cutward examples/kitchen.txt --html kitchen.html
php bin/cutward - --min-cut 100 --bond half < myroom.txt
```

Exit codes: 0 no piece under `min-cut`, 3 some piece is under it (no start avoids it), 1 bad room file, 2 usage.

## Test

```
php tests/run.php        # 256 checks
php phpstan.phar analyse --level 8 src bin/cutward tests/run.php
```

The tests cover the cut formula, a worked example with a known answer, the exact optimiser against brute force on random L-shaped rooms in every bond, piece areas adding up to the floor area exactly, notched and two-sided cuts, pins, orientation choice, about 30 kinds of bad input and the command line's file handling.

## Security

What's protected:

- **Bounded input:** room files are capped at 64 KB and 400 lines, must be UTF-8 without control characters, and every number must be a plain decimal (no `1e9`, `NaN` or `INF`) within a stated range. At most 64 corners, 16 obstacles and 5,000 tiles, and planning stops comparing finalists after 20 seconds.
- **Validated geometry:** walls must be axis-aligned with length, the outline can't cross itself, obstacles must be inside the room and can't overlap.
- **Files:** the input must be a regular file (links and folders are refused) and is read with a size cap. `--html` must end in `.html`, can't be a link or a folder, and is written to a temporary file then renamed, so a half-written report never replaces a good one.
- **No code execution paths:** no `eval`, no shell calls, no unserialize, no dependencies. Command-line overrides are checked against a strict pattern, so they can't inject extra lines into the room.
- **HTML output** escapes every value, names are limited to letters, digits and a few marks, and the page carries a Content-Security-Policy that allows no scripts and no outside resources.

Known limits:

- Walls must run along x or y; angled walls and curved baths aren't modelled.
- The optimiser scores each wall separately; a strip of floor narrower than a tile (cut on both sides) is caught by the real layout and reported, but not optimised for directly.
- The measurements are only as good as yours. No software is completely secure or bug-free, and this is no exception: treat the plan as a careful second opinion, and dry-lay the first rows.
