# cmd_seriate.awk: the die-link chains in striking order, drawn as a die-use timeline.
# Variables: boot (resamples, 0 = none), seed, exact (0/1), ascii (0/1), maxchains.

{ parse_line() }

END {
    if (FAILED) exit 2
    require_coins()
    obverse_dates()
    build_constraints()
    use_record()
    seriate(0, exact, seed)
    if (boot > 0) { bootstrap(boot, seed); use_record(); seriate(0, exact, seed) }
    for (k = 1; k <= NC; k++) { OC[C_O[k]]++; RC[C_R[k]]++ }
    singles = 0; for (c = 1; c <= SER_NC; c++) if (SER_M[c] == 1) singles++
    printf "Die-link chains: %d (%d of them a single obverse die)   coins %d   obverse dies %d   reverse dies %d\n", SER_NC, singles, NC, NO, NRV
    printf "Die-state precedences: %d obverse pairs from reverse-die flaws (%d pairs point both ways)\n", PCN, PC_BOTH
    drawn = 0
    for (c = 1; c <= SER_NC; c++) {
        if (SER_M[c] < 2) continue
        if (++drawn > maxchains) { printf "\n(%d more chains not drawn; use --chains)\n", count_left(c); break }
        draw_chain(c)
    }
    if (singles > 0) {
        printf "\nUnlinked obverse dies (no shared reverse, so no evidence of order):"
        k = 0
        for (c = 1; c <= SER_NC; c++) if (SER_M[c] == 1) { if (k++ < 30) printf " %s", ONAME[SER_ORD[c, 1]] }
        if (k > 30) printf " ... (%d in all)", k
        printf "\n"
    }
    if (HAS_WEIGHT) weights()
}

# Weight by chain: mints often let the weight standard slip, so heavier chains tend to be earlier.
# For each chain: mean weight with its standard error, and the least-squares trend of weight
# against position along the chain (with its standard error), which also checks the direction.
function weights(    c, k, o, p, n, sx, sy, sxx, sxy, syy, mean, sd, slope, se, sse, ord, key, nn, line, x, y, pos) {
    printf "\nWeight by chain (a slipping weight standard hints at how chains follow one another):\n"
    printf "  %-6s %6s %18s   %s\n", "chain", "coins", "mean weight (g)", "trend down the chain (g per die)"
    nn = 0
    for (c = 1; c <= SER_NC; c++) {
        if (SER_M[c] < 2) continue
        for (p = 1; p <= SER_M[c]; p++) pos[SER_ORD[c, p]] = p
        n = sx = sy = sxx = sxy = syy = 0
        for (k = 1; k <= NC; k++) {
            o = C_O[k]
            if (C_W[k] == "" || !(o in pos) || COMP_OF[o] != c) continue
            x = pos[o]; y = C_W[k]
            n++; sx += x; sy += y; sxx += x * x; sxy += x * y; syy += y * y
        }
        if (n < 3) continue
        mean = sy / n
        sd = sqrt(max(syy - n * mean * mean, 0) / (n - 1))
        line = sprintf("  %-6d %6d %10.3f +- %.3f", c, n, mean, 1.96 * sd / sqrt(n))
        if (sxx - sx * sx / n > 0) {
            slope = (sxy - sx * sy / n) / (sxx - sx * sx / n)
            sse = (syy - sy * sy / n) - slope * (sxy - sx * sy / n)
            se = (n > 2) ? sqrt(max(sse, 0) / (n - 2) / (sxx - sx * sx / n)) : 0
            line = line sprintf("   %+.4f +- %.4f%s", slope, 1.96 * se, (abs(slope) > 1.96 * se ? (slope < 0 ? "  (falls: fits the direction)" : "  (rises: check the direction)") : ""))
        }
        print line
        ord[++nn] = c; key[nn] = -mean
    }
    if (nn >= 2) {
        sort_idx(nn, ord, key)
        line = "  heaviest first:"
        for (k = 1; k <= nn; k++) line = line " " ord[k]
        print line "   (a hint, not proof: weights also vary from coin to coin and with wear)"
    }
}

function count_left(c0,    c, n) { n = 0; for (c = c0; c <= SER_NC; c++) if (SER_M[c] >= 2) n++; return n }

function draw_chain(c,    m, p, o, r, k, j, nr, rlist, first, keyv, ord, cell, maxlen, row, h, name, mn, mx, pos, ncoin, line, shared, sup, blk, b0, b1, LINK, HOLE, EMPTY) {
    LINK = ascii ? "#" : "\342\226\240"; HOLE = ascii ? "x" : "\342\234\227"; EMPTY = ascii ? "." : "\302\267"
    m = SER_M[c]
    for (p = 1; p <= m; p++) pos[SER_ORD[c, p]] = p
    # reverse dies of the chain, ordered by first use
    nr = 0
    for (r = 1; r <= NRV; r++) if ((r in RPRES) && (RL_O[r, 1] in pos)) {
        nr++; rlist[nr] = r; mn = 1e9; mx = 0
        for (k = 1; k <= RL_N[r]; k++) { p = pos[RL_O[r, k]]; if (p < mn) mn = p; if (p > mx) mx = p }
        RMN[r] = mn; RMX[r] = mx; keyv[nr] = mn * 1000 + mx; ord[nr] = nr
    }
    sort_idx(nr, ord, keyv)
    ncoin = 0; for (p = 1; p <= m; p++) ncoin += OC[SER_ORD[c, p]]
    printf "\nChain %d: %d obverse dies, %d reverse dies, %d coins\n", c, m, nr, ncoin
    printf "  holes %d (%s)   broken precedences %d of %d   2-SUM %d   Fiedler value %.4f\n", SER_HOLES[c], (SER_HOLES[c] == 0 ? "consecutive ones: every reverse die used in one unbroken run" : "no order keeps every reverse die's run unbroken"), SER_VIOL[c], SER_NPREC[c], SER_2SUM[c], SER_LAMBDA[c]
    if (SER_EXACT[c] != "") printf "  exhaustive check of all %d! orders: best holes+breaks = %d (%s)\n", m, SER_EXACT[c], (SER_EXACT[c] == SER_HOLES[c] + SER_VIOL[c] ? "matches" : "local search missed it")
    printf "  direction: %s\n", (SER_ORIENT[c] != "none" ? "earliest at the top, set by " SER_ORIENT[c] : (HAS_DATE ? "unknown (the dates here do not differ): read either way" : "unknown (no die states or dates): read either way"))
    for (b0 = 1; b0 <= nr; b0 += 36) {
        b1 = b0 + 35; if (b1 > nr) b1 = nr
        if (nr > 36) printf "  reverse dies %d-%d of %d\n", b0, b1, nr
        # vertical reverse-die names (up to 5 characters)
        maxlen = 0; for (j = b0; j <= b1; j++) { h = length(RNAME[rlist[ord[j]]]); if (h > maxlen) maxlen = h }
        if (maxlen > 5) maxlen = 5
        for (h = 1; h <= maxlen; h++) {
            line = sprintf("  %-8s ", "")
            for (j = b0; j <= b1; j++) { name = RNAME[rlist[ord[j]]]; line = line sprintf("%-2s", (h <= length(name) ? substr(name, h, 1) : " ")) }
            print line
        }
        for (p = 1; p <= m; p++) {
            o = SER_ORD[c, p]
            line = sprintf("  %-8s ", substr(ONAME[o], 1, 8))
            for (j = b0; j <= b1; j++) {
                r = rlist[ord[j]]
                if ((o SUBSEP r) in LINKC) { k = LINKC[o, r]; cell = (k > 9) ? "+" : k; if (k == 1) cell = LINK }
                else cell = (p > RMN[r] && p < RMX[r]) ? HOLE : EMPTY
                line = line cell " "
            }
            line = line sprintf(" %3d coin%s", OC[o], (OC[o] == 1 ? " " : "s"))
            if (boot > 0 && BS_N[o] > 0) line = line sprintf("  pos %2d [%4.1f-%4.1f]", p, BS_LO[o], BS_HI[o])
            if (boot > 0 && p < m && ADJ_T[c, p] > 0) line = line sprintf("  next %3.0f%%", 100 * ADJ_S[c, p] / ADJ_T[c, p])
            print line
        }
    }
    printf "  key: %s one coin, 2-9 coins, + ten or more, %s a hole (reverse die idle inside its run), %s not used\n", LINK, HOLE, EMPTY
    if (boot > 0) printf "  bootstrap: %d resamples of the coins; pos = 5-95%% range of each die's place, next = how often\n  nothing came between a die and the one below it\n", boot
    # the chain the way numismatists write it: obverse =shared reverses= obverse
    line = "  links: " ONAME[SER_ORD[c, 1]]
    for (p = 2; p <= m; p++) {
        shared = ""
        for (j = 1; j <= nr; j++) { r = rlist[ord[j]]; if (((SER_ORD[c, p - 1] SUBSEP r) in LINKC) && ((SER_ORD[c, p] SUBSEP r) in LINKC)) shared = shared (shared == "" ? "" : ",") RNAME[r] }
        line = line " " (shared == "" ? "~" : "=" shared "=") " " ONAME[SER_ORD[c, p]]
        if (length(line) > 90 && p < m) { print line; line = "        " }
    }
    print line
    print "  ('=R=' a reverse die shared by neighbours, '~' no shared die: placed by the wider pattern)"
}
