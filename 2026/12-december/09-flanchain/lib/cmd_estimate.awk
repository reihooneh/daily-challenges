# cmd_estimate.awk: "how many dies did this issue use?" for both sides, five ways, with
# intervals, a coins-per-die histogram and how many more coins a die study would need.
# Variables: ascii (0/1).

{ parse_line() }

END {
    if (FAILED) exit 2
    require_coins()
    BAR = ascii ? "#" : "\342\226\210"
    for (k = 1; k <= NC; k++) { co[C_O[k]]++; cr[C_R[k]]++ }
    side("Obverse", NO, co)
    print ""
    side("Reverse", NRV, cr)
    print ""
    print "Notes: the coverage and occupancy estimates assume every die struck about as many coins;"
    print "Carter's formula builds in one fixed amount of inequality; ACE and Chao1 adapt to it (Chao1"
    print "is a lower bound).  'inf' means the sample cannot bound the number: find more coins."
    print "'flanchain simulate estimate' shows how each estimator behaves on mints like this one."
}

function side(label, nd, cnt,    F, i, names, nn, e, n, d, m90, m95, width, scale, k, bar, maxf, line) {
    n = NC; d = nd
    freq_from_counts(nd, cnt, F)
    est_all(n, d, F)
    printf "%s dies: %d seen on %d coins (%d seen once, %d twice); sample coverage %.0f%%\n", label, d, n, EST_F1, EST_F2, 100 * COV
    printf "  %-10s %9s   %-21s %s\n", "estimator", "dies", "95% interval", "assumes"
    nn = est_names(names)
    for (i = 1; i <= nn; i++) {
        e = names[i]
        line = (LO[e] == "" ? "" : "[" fmt1(LO[e]) ", " fmt1(HI[e]) "]")
        printf "  %-10s %9s   %-21s %s\n", e, (EST[e] == "inf" ? "inf" : sprintf("%.1f", EST[e])), line, assumption(e)
    }
    m90 = coins_for_coverage(n, EST_F1, EST_F2, 0.90)
    m95 = coins_for_coverage(n, EST_F1, EST_F2, 0.95)
    printf "  More coins to reach 90%% coverage: %s   95%%: %s\n", (m90 == "" ? "cannot tell" : "+" m90), (m95 == "" ? "cannot tell" : "+" m95)
    printf "  Coins per die\n"
    maxf = 0; for (k in F) if (F[k] > maxf) maxf = F[k]
    width = 40; scale = (maxf > width) ? width / maxf : 1
    for (k = 1; k <= FMAX && k <= 12; k++) {
        bar = (k in F) ? rep(BAR, int(F[k] * scale + 0.5)) : ""
        if ((k in F) && F[k] > 0 && bar == "") bar = BAR
        printf "  %4d %s %s\n", k, bar, ((k in F) ? F[k] : 0)
    }
    if (FMAX > 12) { m = 0; for (k = 13; k <= FMAX; k++) if (k in F) m += F[k]; printf "   13+ %s %d\n", rep(BAR, int(m * scale + 0.5)), m }
}

function assumption(e) {
    if (e == "carter") return "unequal output, fixed spread (Carter 1983)"
    if (e == "coverage") return "equal output (Good-Turing, Esty 2006)"
    if (e == "chao1") return "any output; lower bound (Chao 1987)"
    if (e == "ace") return "unequal output (Chao and Lee 1992)"
    return "equal output, exact likelihood"
}

function fmt1(x) { return (x == "inf") ? "inf" : sprintf("%.1f", x) }
