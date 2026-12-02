# Heaptend benchmark

## 1. Heat solver vs the exact solution (48 h of conduction, rectangle, 0 °C faces)

```
cell   step    cells  max error  time
─────  ──────  ─────  ─────────  ─────
20 cm     4 h     24     10.09%   2 ms
10 cm     2 h     96      4.02%   4 ms
 5 cm     1 h    384      1.68%  13 ms
 5 cm  0.25 h    384      0.71%   7 ms
```

## 2. Speed

One 30-day replay of the example pile (320 cells, 1 h steps): 48 ms → 4.8 million cell-updates per second.

## 3. Do the 90% intervals hold the truth?

```
synthetic piles                                            inside 90% interval  by parameter                                         fit time  mean ESS
─────────────────────────────────────────────────────────  ───────────────────  ───────────────────────────────────────────────────  ────────  ────────
model exactly right (no vigour wander)                     40/40 (100%)         kmax 10/10, vent 10/10, dOx 10/10, degradable 10/10     1.9 s       100
real piles wander (vigour sd 0.25, unmodelled in the fit)  31/40 (78%)          kmax 6/10, vent 10/10, dOx 10/10, degradable 5/10       2.2 s        93
```

## 4. Beam search vs exhaustive search

9 days, turns at most 4, 6 posterior piles, 80-cell grid.

```
method         work           time     P(success) % for 0/1/2/3/4 turns  worst shortfall in mass treated
─────────────  ─────────────  ───────  ────────────────────────────────  ───────────────────────────────
brute force    163 schedules  1809 ms  83 / 100 / 100 / 100 / 100        -
beam, width 1    60 branches    71 ms  83 / 100 / 100 / 100 / 100                               0.00 pts
beam, width 2    96 branches   103 ms  83 / 100 / 100 / 100 / 100                               0.00 pts
beam, width 4   160 branches   193 ms  83 / 100 / 100 / 100 / 100                               0.00 pts
```

## 5. The example, end to end

fit: 431 replays in 2348 ms; plan: 326 branches over 20 days in 2651 ms (Node v22.23.5).

