# cmd_simulate.awk: calibration on synthetic mints where the truth is known.
#   what=estimate  dies, coins, shape, reps: bias, error and interval coverage of every estimator
#   what=seriate   obv, life, coins, stray, flaws, reps: how well the striking order is recovered,
#                  spectral order alone against spectral order + local search
# Every run is reproducible from its seed.

BEGIN {
    rng_seed(seed)
    if (what == "estimate") calibrate_estimators()
    else calibrate_seriation()
    exit 0
}

function calibrate_estimators(    rp, nn, names, i, e, d, F, cnt, sum, sq, cov, ninf, nci, x, D) {
    D = dies
    nn = est_names(names)
    printf "Estimator calibration: %d dies, %d coins per sample, die output %s, %d samples (seed %d)\n", D, coins, (shape > 0 ? "Gamma(shape " shape ")" : "all equal"), reps, seed
    sd = 0
    for (rp = 1; rp <= reps; rp++) {
        sim_output(D, coins, shape)
        d = 0; for (i = 1; i <= D; i++) if (SIM_CNT[i] > 0) { cnt[++d] = SIM_CNT[i] }
        sd += d
        freq_from_counts(d, cnt, F)
        est_all(coins, d, F)
        for (i = 1; i <= nn; i++) {
            e = names[i]
            if (EST[e] == "inf") { ninf[e]++; continue }
            x = EST[e]; sum[e] += x; sq[e] += (x - D) ^ 2; n[e]++
            if (LO[e] != "") { nci[e]++; if (LO[e] <= D && (HI[e] == "inf" || HI[e] >= D)) cov[e]++ }
        }
    }
    printf "  dies seen per sample: %.1f on average\n", sd / reps
    printf "  %-10s %10s %10s %10s %12s %6s\n", "estimator", "mean", "bias", "RMSE", "95% covers", "inf"
    for (i = 1; i <= nn; i++) {
        e = names[i]
        if (n[e] == 0) { printf "  %-10s %10s %10s %10s %12s %6d\n", e, "-", "-", "-", "-", ninf[e]; continue }
        printf "  %-10s %10.1f %+9.1f%% %10.1f %12s %6d\n", e, sum[e] / n[e], 100 * (sum[e] / n[e] - D) / D, sqrt(sq[e] / n[e]), (nci[e] > 0 ? sprintf("%.0f%%", 100 * cov[e] / nci[e]) : "-"), ninf[e] + 0
    }
    print "  (bias and RMSE over the samples where the estimate was finite; 'covers' = how often the"
    print "   95% interval held the true number; a well-calibrated interval covers about 95%)"
}

function calibrate_seriation(    rp, c, p, k, best, m, x, y, t, mode, label, st, sa, sh, nz, ok, no, sumt) {
    printf "Seriation calibration: %d obverse dies, reverse life %.2f of an obverse life, %d coins,\n", obv, life, coins
    printf "  stray pairings %.0f%%, %d flaws per reverse die, %d mints (seed %d)\n", 100 * stray, flaws, reps, seed
    printf "  %-27s %7s %9s %9s %10s %10s %10s\n", "method", "chain", "|tau|", "tau", "holes=0", "holes", "direction"
    for (mode = 2; mode >= 0; mode -= 2) {
        rng_seed(seed)
        sa = st = sh = nz = ok = no = sm = 0
        for (rp = 1; rp <= reps; rp++) {
            sim_mint(obv, life, coins, stray, flaws)
            obverse_dates(); build_constraints(); use_record()
            seriate(mode, 0, seed + rp)
            best = 1
            m = SER_M[1]; sm += m
            for (p = 1; p <= m; p++) { x[p] = p; y[p] = TRUE_O[SER_ORD[1, p]] }
            t = kendall(m, x, y)
            sa += abs(t); st += t; sh += SER_HOLES[1]; nz += (SER_HOLES[1] == 0)
            if (SER_ORIENT[1] != "none") { no++; ok += (t > 0) }
        }
        label = (mode == 2) ? "spectral order only" : "spectral + iterated search"
        printf "  %-27s %7.1f %9.3f %+9.3f %9.0f%% %10.2f %10s\n", label, sm / reps, sa / reps, st / reps, 100 * nz / reps, sh / reps, (no > 0 ? sprintf("%.0f%%", 100 * ok / no) : "unknown")
    }
    print "  (chain = obverse dies in each mint's largest chain, the one scored; tau = Kendall rank"
    print "   correlation with the true order, 1 = perfect; holes = reverse-die runs broken, which the"
    print "   search may accept to honour die states; direction = how often the states pointed it right)"
}
