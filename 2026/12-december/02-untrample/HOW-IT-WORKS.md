# How Untrample works

## The problem in one picture

A tracksite is a scatter of points with a length and maybe a direction. A trackway is a chain of those points: left, right, left, right, each roughly one pace from the last, all about the same size, toes pointing the way the chain goes. Untrample has to choose, for every print, which print comes next (or none), so that:

- every print has at most one next print and at most one previous print,
- following "next" never loops back,
- the result looks like animals walking.

A choice that satisfies the first two rules is a **path cover** of the prints. Each chain in it is one trackway; a chain of one print is a lone print. Untrample gives every path cover an **energy** (a negative log-likelihood: lower means more believable), then searches for low-energy covers and measures how often each link appears among the believable ones.

## Architecture

```mermaid
flowchart LR
    CSV[site.csv] --> P[site.c<br/>strict parser]
    SIM[site.c<br/>simulator] --> S
    P --> S[(prints)]
    S --> G[model.c<br/>candidate graph<br/>+ energy terms]
    G --> H[assoc.c<br/>Hungarian start]
    H --> M[assoc.c<br/>MCMC data association<br/>annealing + sampling]
    M --> EB[model.c<br/>empirical-Bayes refit]
    EB -->|second round| G
    M --> R[(best cover,<br/>link probabilities,<br/>100 sampled covers)]
    R --> A[analysis.c<br/>metrics, speeds,<br/>Monte Carlo]
    R --> PNG[png.c<br/>map, font, DEFLATE]
    A --> OUT[main.c<br/>tables and commands]
    G --> X[assoc.c<br/>exact enumeration] --> OUT
```

## File tour

| File | Lines | What it does |
|---|---|---|
| `src/untrample.h` | 190 | Shared types: `Print`, `Site`, `Params`, `Graph`, `Cover`, `Result`, `Track`, `Metrics`, `Speed`, and every function signature |
| `src/site.c` | 350 | Bounded CSV parser (header by name, strict numbers, id whitelist), safe file loading, and the tracksite simulator |
| `src/model.c` | 260 | The energy: link costs, the three-print node term, the "skipped print" test, the candidate graph, cover validation and the empirical-Bayes refit |
| `src/assoc.c` | 510 | Hungarian algorithm, loop breaking, the two MCMC moves, the annealing schedule, marginals and snapshots, and exact enumeration |
| `src/analysis.c` | 330 | Trackways from covers, gap detection, measurements, trackmaker groups, the speed formulas and their Monte Carlo, scoring against the truth |
| `src/png.c` | 430 | Palette canvas, lines and ellipses, a 5×7 font, a fixed-Huffman DEFLATE encoder, zlib and PNG chunks, the map layout |
| `src/rng.c` | 40 | xoshiro256** random numbers seeded by splitmix64, Box-Muller normals |
| `src/main.c` | 560 | The eight commands and option parsing |
| `tests/test_untrample.c` | 520 | Unit tests, including a brute-force assignment solver and an independent inflater |
| `tests/cli.sh` | 60 | End-to-end and hostile-input tests |

## The energy

For a cover with links `i → j`:

```
E = Σ_links c(i, j) + Σ_prints node(v) + (births)
```

**Link cost** `c(i, j)` (model.c, `link_cost`), with `L` the distance and `F` the mean foot length:

- pace length: `(ln(L / kF) − μ)² / 2σ_r²`, minimised over `k = 1, 2, 3` with `(k − 1) · gap_pen` added, so a link may span one or two missing prints at a price;
- sizes match: `ln(len_j / len_i)² / 2σ_size²`;
- toes point along the step: `wrap(heading − bearing)² / 2σ_head²` for each print that has a heading;
- feet alternate: `side_pen` if both sides are known and equal (unless the link is stride-length);
- **skipped print**: `skip_pen` if another print of similar size, pointing the same way, sits within 0.2 L of the link's midpoint. This is the trap that a pure distance model falls into: one foot's prints form a perfectly regular chain of strides, straighter than the real zigzag. The penalty says "you jumped over a print that fits right here".

**Node term** `node(v)` (model.c, `node_term`) depends on v's previous print `a` and next print `b`:

- a trackway starts here: `birth` (no previous print);
- consecutive paces keep their length: `(|q| − ρ)² / 2σ_q²` with `q = ln(|vb| / |av|)` and `ρ` the nearest of `ln 1, ln 3/2, ln 2, ln 3` (the ratios a missing print can create), plus 0.5 if `ρ ≠ 0`;
- direction changes smoothly: `turn² / 2σ_turn²`.

Because the node term only looks at a print's two neighbours, changing one link changes at most four node terms. That keeps every MCMC move O(1) apart from the loop check.

## The search

### 1. A start from the Hungarian algorithm

Ignore the node terms. Then choosing links is a bipartite matching: each print's "out" side to some print's "in" side. Making a link saves one birth, so its value is `c(i, j) − birth`; "no link" is worth 0. Put `min(0, c − birth)` in an n × n matrix and solve the assignment problem with the Hungarian algorithm (Kuhn 1955, Munkres 1957; shortest-augmenting-path form with potentials, O(n³)). Pairs with negative value become links; the matching may contain loops, so each loop is cut at its dearest link. Sites over 600 prints use a greedy cheapest-link start instead.

### 2. MCMC data association

Markov chain Monte Carlo data association (MCMCDA, Oh, Russell & Sastry, *IEEE TAC* 2009) samples whole partitions in proportion to `exp(−E / T)`. Untrample uses two moves:

**Tail swap.** Pick print `i` and a new next print `j` from its candidates, or "none". If `j` already had a previous print `k`, then `k` takes `i`'s old next print: the two tails are swapped. This one move covers adding, removing and redirecting links and swapping two crossing trackways. Its reverse is the same move picked from `k`, so the Metropolis-Hastings acceptance carries the proposal ratio `(|cand(i)| + 1) / (|cand(k)| + 1)`. Moves that would create a loop are rejected.

**Whole-trackway reversal.** Without headings a trackway and its reverse have the same energy, but turning one into the other link by link means breaking it apart first: an energy barrier the sampler would almost never cross. The `exact` test caught this (the sampler said 78 / 22 where the truth is 50 / 50). Picking any print of a chain picks the same chain, and reversing twice is the identity, so the move is symmetric and needs no correction.

**Schedule.** Temperature falls geometrically from 4 to 1 over 200 sweeps (annealing: escape the start's local minimum), holds at 1 for 60 sweeps of burn-in and 300 sweeps of sampling (each sweep counts every print's current next print, and every third sweep stores the whole cover), then cools to 0.05 over 150 sweeps to polish the best answer. The best cover seen anywhere is the MAP estimate; its energy is recomputed exactly at the end so incremental rounding cannot drift.

### 3. Empirical Bayes

The prior says a pace is about 3.5 foot lengths with a wide spread. A real site is more specific. After the first round, the mean and spread of `ln(pace / foot)`, the pace-change spread and the turn spread are re-estimated from the trackways found, each shrunk toward the prior with ten pseudo-observations, and the whole search runs again. Links that look like they span a missing print are left out of the refit so they do not stretch the pace estimate.

### 4. Exact enumeration (the reference)

For up to 9 prints, `exact` walks every path cover by depth-first search (choosing each print's next print in turn, pruning loops as they form), finds the minimum, and computes exact link probabilities with a second pass of `exp(−(E − E_min))` weights. The 8-print crossing example has 394,353 covers. The tests require the sampler to hit the same minimum and every link probability within 6 points.

## Measurements

(analysis.c, `track_metrics`) For a chain of prints:

- **Direction**: if headings exist and mostly point against the chain, the chain is reversed.
- **Gaps**: links more than 1.5 times the chain's median link are taken to span a missing print; they count as half a pace each in the means.
- **Pace**: mean distance between consecutive prints. **Stride**: mean distance from a print to the print after next (same foot).
- **Pace angulation**: the angle at a print between the prints either side; 180° is a perfectly straight walk.
- **Gauge**: the distance of a print from the stride line of the other foot (Leonardi 1987's trackway width).
- **Sinuosity**: the length of the line through pace midpoints divided by its end-to-end distance.

## Speed

Alexander (1976, *Nature* 261:129) fitted living animals' speed to stride length `SL` and hip height `h`:

```
v = 0.25 · g^0.5 · SL^1.67 · h^−1.17
```

Ruiz & Torices (2013, *Ichnos*) re-fitted the constant to 0.226 from people running on beaches and tracks. Hip height comes from foot length: Thulborn (1990, *Dinosaur Tracks*) gives `h ≈ 4.5 F` for small theropods, `4.9 F` for large ones, `4.8 F` and `5.9 F` for small and large ornithopods; Alexander used `4 F` for a generic biped. Relative stride `SL / h` gives the gait: walk below 2.0, trot 2.0 to 2.9, run above 2.9 (Thulborn & Wade 1984). The Froude number `v² / g h` is the speed scaled for leg length.

The Monte Carlo (4,000 draws per trackway) samples:

1. **which prints belong**: one of the 100 stored covers, taking the chain that holds the middle print of the reported trackway;
2. stride error from print position error (`σ √(2 / n)`);
3. foot length error (3 % per print);
4. the hip-height ratio (8 % log-normal spread, since the ratios are averages over skeletons).

The 5th, 50th and 95th percentiles give the interval. A trackway the sampler is unsure about gets a wide interval because different covers give it different strides.

## The PNG map

The map is drawn into a palette canvas (one byte per pixel, 14 colours, trackway colours adapted from the colour-blind-safe Okabe-Ito set). Lines are stamped discs every half pixel; prints are filled ellipses rotated to their headings; text comes from a 5×7 bitmap font scaled ×2.

Compression is real DEFLATE (RFC 1951) with the fixed Huffman code: at each byte the encoder compares a run match (distance 1) and a match with the row above (distance = row width), takes the longer if it is at least 3 bytes, else writes a literal. On a map that is mostly background this beats storing by 20× or more. The stream is wrapped in zlib (RFC 1950: header `78 01`, Adler-32) and PNG chunks with CRC-32. The test file contains its own inflater, written separately from the encoder, and decodes 30 random, run-heavy and mixed buffers back exactly.

## Language features used (C11)

- **Fixed-size records and flat arrays**: candidates live in one `n × 24` array, so a print's links are contiguous and the inner MCMC loop touches little memory.
- **`static` functions**: everything not in the header is private to its file.
- **`snprintf` with sizes everywhere**, `strspn` to whitelist number characters, `strtod` with end-pointer and `errno` checks.
- **POSIX `open` flags**: `O_NOFOLLOW` (refuse symlinks), `O_NONBLOCK` (a FIFO cannot hang the program), `O_CLOEXEC`; `fstat` then `S_ISREG`.
- **Sanitisers**: the tests build with `-fsanitize=address,undefined`; `-Wconversion -Werror` forces every narrowing to be written out.
- **xoshiro256\***: a small, fast, high-quality generator, so a seed reproduces a run exactly.

## Trade-offs

- **Pairwise candidates (24 per print).** Keeps moves cheap and memory linear, but a true link ranked 25th can never be chosen. With 24 that has not happened in the simulations; very dense sites may need more.
- **Energy, not a full generative model.** The weights (birth 6, gap 2, skip 2.5) were set by reasoning and checked on simulations, not learned from labelled real sites, which hardly exist. Empirical Bayes adapts the spreads but not those penalties.
- **Point prints.** Only position, length, width, heading and side. Print shape (digit angles, heel marks) would separate feet and species far better but needs images.
- **MCMC instead of exact search.** Exact is impossible beyond about a dozen prints (the count of path covers grows faster than n!), so the sampler is the only way to get probabilities at all; the price is that they carry sampling noise of a few points.
- **Hungarian start at O(n³).** Fine to 600 prints (about 50 ms), so larger sites fall back to greedy, and the annealing has to do more work.

## Interview questions

**1. Why not just link every print to its nearest neighbour?**
Because the nearest print is often the wrong one: where two trackways cross, at a missing print, or where one foot's next print is closer than the other foot's. Nearest-neighbour also ignores consistency along the chain (similar paces, smooth turns). The assignment start already does better by optimising all links together, and the MCMC adds the three-print terms and tells you how sure each link is.

**2. Why does the tail-swap move need a Hastings correction?**
The forward move picks `i` then one of `|cand(i)| + 1` options; the reverse move picks `k` then one of `|cand(k)| + 1` options. If those counts differ, the proposal is not symmetric, so without the ratio the chain would over-visit covers that are easy to propose and the link probabilities would be biased. The exact-enumeration test would catch that.

**3. How do you know the sampler is right?**
Three ways. On sites small enough to enumerate (394,353 covers for 8 prints), its best energy matches the exact minimum and its link probabilities agree within a few points. On simulated sites it recovers the true trackways (pairwise F1 about 99 %) and the true speeds fall inside the 90 % intervals. And the energy it tracks incrementally is checked against a full recomputation.

**4. What was the hardest bug?**
The model, not the code. A first version rated two interleaved chains of single-foot strides as more likely than the real zigzag, because strides are straighter and more regular. The MCMC dutifully found that lower energy and scored worse than the plain assignment. The fix was a physical one: a link that jumps over a print that would fit between is penalised. Then a second, sampler-side bug: chain reversal was effectively impossible, found only by comparing with exact enumeration.

**5. How would you scale to 100,000 prints?**
Spatial hashing for the candidate graph (it is O(n²) now), a greedy or auction-algorithm start instead of the Hungarian method, and splitting the site into independent clusters (prints that share no candidate links never interact) so each cluster is sampled separately, in parallel.

## Extension ideas

1. **Quadrupeds**: model manus-pes sets as pairs and the gait cycle as a four-step pattern, so sauropod and ornithopod quadruped trackways can be linked.
2. **Learn the penalties**: fit birth, gap and skip costs by maximising the marginal likelihood across a collection of hand-labelled tracksites.
3. **Photogrammetry input**: read a georeferenced orthophoto or a footprint shape file, and use digit angles and heel positions to tell left from right automatically.
