# How Cutward works

## Architecture

```
room file ──► Room (parse, validate, walls with the floor's side)
                 │
                 ▼
            Optimizer ── per orientation: exact best grid offsets (ox, oy)
                 │
                 ▼
            Planner ──── lays the best few for real (Layout), picks one,
                 │       and lays "full tile in the corner" for comparison
                 ▼
            Report ───── text summary + cut list, optional HTML page
```

A tile grid is fixed by two numbers: the offset `(ox, oy)` of one tile corner, taken inside one period of the lattice (`tile + joint` in each direction). Every other start is the same layout moved by whole tiles. So "where do I start?" is a search over a small rectangle of offsets, and Cutward solves it exactly.

## File tour

| File | What it does |
|---|---|
| `bin/cutward` | Entry point: loads the classes, runs the CLI. |
| `src/Room.php` | Parses the room file with strict bounds, checks the outline is rectilinear and simple, turns it counter-clockwise, and lists every wall with the side the floor is on (holes run clockwise, so "floor on the left" holds for them too). |
| `src/Optimizer.php` | `Grid` (one orientation of the tile and its bond) and the exact offset search: the cut formula, the oy cells, the envelope maximiser, and a brute-force grid search for tests. |
| `src/Layout.php` | Clips each tile against the floor on a compressed grid, splits it into connected pieces, measures each piece's thinnest cut, counts tiles, builds the cut list. |
| `src/Planner.php` | Runs the optimiser for each allowed orientation, lays the finalists, ranks them. |
| `src/Report.php` | Text table, and an HTML page with two inline SVG plans, a map of all starts and the cut list. |
| `src/Cli.php` | Arguments, safe file reading and writing, exit codes. |
| `tests/run.php` | 256 checks, no framework. |

## Key concepts

**One wall, one sawtooth.** Take a vertical wall at `x = X` with the floor to its right. Let `u = (X − ox) mod (tile + joint)`, how far the wall sits into the tile pattern. If `0 < u < tile`, the piece against the wall is `tile − u` wide; otherwise the wall lands on a tile edge or in a joint and nothing is cut. With the floor on the left the piece is `u` wide instead. As `ox` moves, each wall's cut is a sawtooth: a straight line of slope +1 or −1 that jumps between "sliver" and "no cut".

**The smallest cut is a lower envelope.** The thinnest cut for a start is the minimum over all walls, so the function to maximise is the lower envelope of many sawtooths on a circle. Its maximum must sit either at a breakpoint (where some wall lands exactly on a tile edge) or where a rising line meets a falling one, which happens at `ox = (a_i + a_j − tile) / 2` and half a period on. Every jump goes *up* to "no cut" at the breakpoint itself (the envelope is upper semicontinuous), so the maximum is attained, and evaluating that short candidate list is exact. Tests compare it against a 60 x 60 grid search; the exact method is never worse and was up to 23 mm better, because good starts can be narrow bands that a grid steps over.

**Running bonds couple x and y.** In a half bond every second row moves half a tile sideways, so a vertical wall's cut depends on which rows it meets, and that depends on `oy`. A row meets the wall from `lo` to `hi` exactly when `oy + r·period < hi` and `oy + r·period + tile > lo`, so the set of rows only changes at `oy ≡ hi` and `oy ≡ lo − tile`. Cutward splits `[0, period)` at those points into cells (open intervals and the points themselves). Inside a cell the x problem and the y problem are independent, so the best is `min(best over ox, best over oy in the cell)`.

**Lay it for real.** The per-wall view can't see a strip cut on both sides, or a tile with a post through it. `Layout` clips each tile on a compressed grid made of the tile's edges plus every room and obstacle coordinate inside it, tests each small cell's centre against the floor, and joins cells into pieces with a flood fill. A piece's thinnest cut is its shortest run of cells across any row or column, counting only runs shorter than the tile (a 100 mm plank isn't a sliver). Because every cell is either floor or not, the piece areas add up exactly to the floor area when the joint is zero, which the tests check.

**Choosing.** The optimiser gives the best few starts per orientation (within `slack` mm of the best). The planner lays them all and ranks by fewest pieces under `min-cut`, then fewest tiles, then the thickest thinnest cut. That's how a tiler thinks: no slivers first, then don't waste tiles.

### Language features used

- PHP 8 `match` with a throwing `default`, constructor property promotion, `?: throw` expressions, first-class arrow functions in `usort` with array-spaceship comparison for multi-key sorts.
- `declare(strict_types=1)` everywhere, and PHPStan level 8 array shapes (`array{at: float, lo: float, ...}`) in docblocks.
- Heredoc `<<<'CSS'` (nowdoc) so the stylesheet can't interpolate anything.
- `htmlspecialchars(..., ENT_QUOTES | ENT_SUBSTITUTE)` for every value that reaches the page.

## Interview questions

**Q: Why not just try every offset on a 1 mm grid?**
A: It's slower (two orientations x up to 600 x 600 offsets x every wall) and still not exact: a good start can be a band narrower than the step. The envelope argument gives a candidate list of size O(n²) for n distinct walls, usually a few hundred points, and the answer is the true maximum. The brute force stays in the tests as an independent check.

**Q: How do you know the maximum isn't approached but never reached, given the jumps?**
A: At every jump, the value *at* the breakpoint is the high one ("the wall is on a tile edge, nothing is cut"), so each sawtooth is upper semicontinuous. A minimum of upper semicontinuous functions is upper semicontinuous, and such a function on a compact set (the circle of offsets) attains its maximum. Between breakpoints it's piecewise linear, so the maximum is at a breakpoint or a crossing.

**Q: How would you handle a herringbone or a 45-degree layout?**
A: The lattice idea still holds (any periodic pattern is a lattice of a repeating unit), but cuts against a wall become functions of a rotated offset and a 45-degree wall-tile intersection gives triangles; the "thinnest cut" needs a new definition (the inscribed width). I'd sample the offset space with the exact clipper and use the envelope method only for the axis-aligned case.

## Extension ideas

1. **Offcut reuse:** pair cut pieces that can come from one tile (a 214 mm and a 380 mm piece from a 600 mm tile) with a small matching, so "tiles to buy" drops.
2. **Wall tiling:** the same engine for a shower wall, with the window and niche as obstacles and a rule that the top row is never a sliver.
3. **Angled walls:** clip against general polygons and score each wall by the narrowest width of the triangle it leaves.
