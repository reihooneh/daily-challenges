# Writes a small random die-study record (4-8 obverse dies, messy links, some flaws) for the
# test that compares the local search with exhaustive search.  Usage: awk -v seed=N -f common.awk -f this
BEGIN {
    rng_seed(seed)
    b = (maxb > 0 ? maxb : 8) - rint(2) + 1; nr = 2 + rint(b + 2); n = b + rint(3 * b)
    for (k = 1; k <= n; k++) {
        o = rint(b)
        # mostly a reverse die near the obverse's place in time, sometimes anywhere
        r = (rng() < 0.75) ? int((o - 1) * nr / b) + rint(2) : rint(nr)
        if (r > nr) r = nr
        line = "c" k " O" o " R" r
        if (rng() < 0.3) { f = rint(3); fl = "x1"; for (j = 2; j <= f; j++) fl = fl ",x" j; line = line " rflaws=" fl }
        print line
    }
}
