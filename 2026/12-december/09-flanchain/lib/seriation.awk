# seriation.awk: puts the obverse dies of a die-linked chain in the order they were used.
#
# Model: a mint struck with one obverse (anvil) die at a time per workshop, and a reverse (punch)
# die wore out faster, so each reverse die was used with a run of CONSECUTIVE obverse dies.  In the
# obverse-by-reverse incidence matrix that is the consecutive-ones property (C1P): there is an
# obverse order in which every reverse die's partners sit side by side with no holes.
#
#   1. union-find splits the record into die-linked chains (no evidence orders separate chains)
#   2. spectral seriation (Atkins, Boman and Hendrickson 1998): sort the obverses by the Fiedler
#      vector of the Laplacian of their shared-reverse similarity graph.  For data with an exact
#      C1P order and an R-matrix similarity this ordering is exact; otherwise it is the 2-SUM relaxation
#   3. local search (insertions and block reversals) minimising, in order of priority,
#        holes + broken die-state precedences, then the 2-SUM energy sum w_ij (pos_i - pos_j)^2
#   4. orientation: die-state precedences decide it; failing those, the coins' dates
#
# Works on the coin set K_N, K_O[], K_R[] (the record itself, a bootstrap resample or a simulation).
# Precedence constraints are PC_A/PC_B/PC_W (k = 1..PCN); obverse dates OD[o] where OD_HAS[o].
# Results: SER_NC chains; for chain c: SER_M[c] dies, SER_ORD[c,p] (global obverse index),
# SER_NREV[c], SER_HOLES[c], SER_VIOL[c], SER_2SUM[c], SER_LAMBDA[c], SER_ORIENT[c], SER_EXACT[c].

BEGIN { BIG = 1e12 }

function uf_find(x) { while (UF[x] != x) { UF[x] = UF[UF[x]]; x = UF[x] } return x }

function seriate(mode, exact, seed,    c, o, r, k, key, root, rootc, cnt, ord, keyv, first) {
    split("", RL_N); split("", RL_O); split("", LINKC); split("", OPRES); split("", RPRES); split("", UF)
    split("", SER_M); split("", SER_ORD); split("", COMP_OF)
    for (k = 1; k <= K_N; k++) {
        o = K_O[k]; r = K_R[k]
        OPRES[o] = 1; RPRES[r] = 1
        key = o SUBSEP r
        if (!(key in LINKC)) { RL_N[r]++; RL_O[r, RL_N[r]] = o }
        LINKC[key]++
    }
    for (o = 1; o <= NO; o++) if (o in OPRES) UF[o] = o
    for (r = 1; r <= NRV; r++) if (r in RPRES)
        for (k = 2; k <= RL_N[r]; k++) UF[uf_find(RL_O[r, k])] = uf_find(RL_O[r, 1])
    # chains, numbered by size (largest first), then by their first obverse
    SER_NC = 0; split("", CMEM_T); split("", CMEM)
    for (o = 1; o <= NO; o++) if (o in OPRES) {
        root = uf_find(o)
        if (!(root in rootc)) { rootc[root] = ++SER_NC; cnt[SER_NC] = 0; first[SER_NC] = o }
        c = rootc[root]; cnt[c]++; CMEM_T[c, cnt[c]] = o
    }
    for (c = 1; c <= SER_NC; c++) { ord[c] = c; keyv[c] = -cnt[c] * 10000 + first[c] }
    sort_idx(SER_NC, ord, keyv)
    for (c = 1; c <= SER_NC; c++) {
        SER_M[c] = cnt[ord[c]]
        for (k = 1; k <= SER_M[c]; k++) { CMEM[c, k] = CMEM_T[ord[c], k]; COMP_OF[CMEM[c, k]] = c }
    }
    for (c = 1; c <= SER_NC; c++) seriate_chain(c, mode, exact, seed + c)
}

# mode 0: full search; 1: light (two insertion passes, for the bootstrap); 2: spectral order only
function seriate_chain(c, mode, exact, seed,    m, k, j, i, o, r, a, b, key, vec, ord, keyv, cost, rev, sx, sy, sxx, sxy, nd, t, eidx) {
    m = SER_M[c]
    WORK = 0; WORK_CAP = (mode == 0) ? 60000 : 4000
    split("", LIX); split("", S_RN); split("", S_RO); split("", S_EA); split("", S_EB); split("", S_EW)
    split("", G_DEG); split("", G_NBN); split("", G_NB); split("", G_W)
    for (k = 1; k <= m; k++) LIX[CMEM[c, k]] = k
    # reverse dies of this chain, as lists of local obverse indices
    S_NR = 0
    for (r = 1; r <= NRV; r++) if ((r in RPRES) && COMP_OF[RL_O[r, 1]] == c) {
        S_NR++; S_RN[S_NR] = RL_N[r]
        for (k = 1; k <= RL_N[r]; k++) S_RO[S_NR, k] = LIX[RL_O[r, k]]
    }
    # the same lists flattened (whole-number keys keep the cost function fast)
    t = 0
    for (j = 1; j <= S_NR; j++) { S_RS[j] = t + 1; for (k = 1; k <= S_RN[j]; k++) S_RL[++t] = S_RO[j, k]; S_RE[j] = t }
    # similarity graph: weight = number of reverse dies two obverses share
    S_NE = 0
    for (j = 1; j <= S_NR; j++) for (a = 1; a < S_RN[j]; a++) for (b = a + 1; b <= S_RN[j]; b++) {
        i = S_RO[j, a]; k = S_RO[j, b]
        if (i > k) { t = i; i = k; k = t }
        key = i SUBSEP k
        if (!(key in eidx)) { eidx[key] = ++S_NE; S_EA[S_NE] = i; S_EB[S_NE] = k; S_EW[S_NE] = 0 }
        S_EW[eidx[key]]++
    }
    for (k = 1; k <= m; k++) { G_DEG[k] = 0; G_NBN[k] = 0 }
    for (j = 1; j <= S_NE; j++) {
        a = S_EA[j]; b = S_EB[j]
        G_NB[a, ++G_NBN[a]] = b; G_W[a, G_NBN[a]] = S_EW[j]; G_DEG[a] += S_EW[j]
        G_NB[b, ++G_NBN[b]] = a; G_W[b, G_NBN[b]] = S_EW[j]; G_DEG[b] += S_EW[j]
    }
    # precedence constraints inside this chain
    S_NP = 0
    for (k = 1; k <= PCN; k++) {
        a = PC_A[k]; b = PC_B[k]
        if ((a in LIX) && (b in LIX) && (a in COMP_OF) && (b in COMP_OF) && COMP_OF[a] == c && COMP_OF[b] == c) {
            S_NP++; S_PA[S_NP] = LIX[a]; S_PB[S_NP] = LIX[b]; S_PW[S_NP] = PC_W[k]
        }
    }
    # 2. spectral order
    G_N = m
    SER_LAMBDA[c] = 0
    for (k = 1; k <= m; k++) S_P[k] = k
    if (m >= 3) {
        SER_LAMBDA[c] = fiedler(m, vec, seed)
        for (k = 1; k <= m; k++) { ord[k] = k; keyv[k] = sprintf("%.9f", vec[k]) + 0 }
        sort_idx(m, ord, keyv)
        for (k = 1; k <= m; k++) S_P[k] = ord[k]
    }
    cost = chain_cost(m)
    # 3. search: exhaustive for tiny chains, otherwise local search with kicks
    SER_METHOD[c] = (m >= 3) ? "spectral" : "trivial"
    if (mode == 0 && m >= 3 && m <= 7) { brute_force(m, 1); SER_METHOD[c] = "exhaustive" }
    else if (mode == 0 && m >= 3) { iterated_search(m, seed); SER_METHOD[c] = "spectral + iterated local search" }
    else if (mode == 1 && m >= 3 && m <= 80) local_search(m, 2, 0)
    # orientation: try the whole chain reversed
    for (k = 1; k <= m; k++) rev[k] = S_P[m + 1 - k]
    cost = chain_cost(m)
    SER_ORIENT[c] = "none"
    if (S_NP > 0) {
        for (k = 1; k <= m; k++) S_Q[k] = rev[k]
        if (perm_cost(m, S_Q) < cost) for (k = 1; k <= m; k++) S_P[k] = rev[k]
        SER_ORIENT[c] = "die states"
    } else {
        sx = sy = sxx = sxy = nd = 0
        for (k = 1; k <= m; k++) { o = CMEM[c, S_P[k]]; if (OD_HAS[o]) { nd++; sx += k; sy += OD[o]; sxx += k * k; sxy += k * OD[o] } }
        if (nd >= 2 && nd * sxx - sx * sx > 0) {
            if (nd * sxy - sx * sy < 0) for (k = 1; k <= m; k++) S_P[k] = rev[k]
            if (nd * sxy - sx * sy != 0) SER_ORIENT[c] = "dates"
        }
    }
    cost = chain_cost(m)
    SER_HOLES[c] = LAST_HOLES; SER_VIOL[c] = LAST_VIOL; SER_2SUM[c] = LAST_2SUM; SER_NREV[c] = S_NR; SER_NPREC[c] = S_NP
    SER_EXACT[c] = ""
    if (exact && m <= 8) SER_EXACT[c] = brute_force(m, 0)
    for (k = 1; k <= m; k++) SER_ORD[c, k] = CMEM[c, S_P[k]]
}

function chain_cost(m) { return perm_cost(m, S_P) }

# Cost of the order P[1..m] (local indices): (holes + broken precedences) * BIG + 2-SUM.
function perm_cost(m, P,    k, pos) {
    for (k = 1; k <= m; k++) pos[P[k]] = k
    return pos_cost(pos)
}

function pos_cost(pos,    j, k, mn, mx, p, holes, viol, two) {
    holes = 0; WORK++
    for (j = 1; j <= S_NR; j++) {
        mn = 1e9; mx = 0
        for (k = S_RS[j]; k <= S_RE[j]; k++) { p = pos[S_RL[k]]; if (p < mn) mn = p; if (p > mx) mx = p }
        holes += mx - mn + 1 - S_RN[j]
    }
    viol = 0
    for (j = 1; j <= S_NP; j++) if (pos[S_PA[j]] > pos[S_PB[j]]) viol += S_PW[j]
    two = 0
    for (j = 1; j <= S_NE; j++) { p = pos[S_EA[j]] - pos[S_EB[j]]; two += S_EW[j] * p * p }
    LAST_HOLES = holes; LAST_VIOL = viol; LAST_2SUM = two
    return (holes + viol) * BIG + two
}

# Best-improvement local search over two neighbourhoods: move one die elsewhere (insertion) and
# reverse a block of dies (2-opt).  Stops at a local optimum or after maxpass passes.
# Best-improvement local search over two neighbourhoods: move one die elsewhere (insertion) and
# reverse a block of dies (2-opt).  Long chains only try moves within LS_WIN places (the spectral
# order is already close), plus reversing the whole chain.  Stops at a local optimum, after maxpass
# passes, or when the chain's evaluation budget (WORK_CAP cost evaluations) is spent.
function local_search(m, maxpass, use_rev,    pass, improved, cur, best, bi, bj, bt, i, j, k, e, q, nq, pos, c, w, jlo, jhi) {
    w = (m <= 24) ? m : 12
    cur = chain_cost(m)
    for (pass = 1; pass <= maxpass && WORK < WORK_CAP; pass++) {
        improved = 0
        best = cur; bt = 0
        for (i = 1; i <= m; i++) {
            e = S_P[i]; nq = 0
            for (k = 1; k <= m; k++) if (k != i) q[++nq] = S_P[k]
            jlo = max(1, i - w); jhi = min(m, i + w)
            for (j = jlo; j <= jhi; j++) {
                if (j == i) continue
                for (k = 1; k < j; k++) pos[q[k]] = k
                pos[e] = j
                for (k = j; k <= nq; k++) pos[q[k]] = k + 1
                c = pos_cost(pos)
                if (c < best - 1e-9) { best = c; bt = 1; bi = i; bj = j }
            }
        }
        if (use_rev) for (i = 1; i < m; i++) for (j = i + 1; j <= m; j++) {
            if (j - i > w && !(i == 1 && j == m)) continue
            for (k = 1; k <= m; k++) pos[S_P[k]] = (k < i || k > j) ? k : i + j - k
            c = pos_cost(pos)
            if (c < best - 1e-9) { best = c; bt = 2; bi = i; bj = j }
        }
        if (bt == 1) {
            e = S_P[bi]; nq = 0
            for (k = 1; k <= m; k++) if (k != bi) q[++nq] = S_P[k]
            for (k = 1; k < bj; k++) S_P[k] = q[k]
            S_P[bj] = e
            for (k = bj; k <= nq; k++) S_P[k + 1] = q[k]
            improved = 1
        } else if (bt == 2) {
            for (k = 0; bi + k < bj - k; k++) { e = S_P[bi + k]; S_P[bi + k] = S_P[bj - k]; S_P[bj - k] = e }
            improved = 1
        }
        if (!improved) break
        cur = best
    }
    LS_PASSES = pass
}

# Iterated local search (Lourenco, Martin and Stutzle 2003): after the local search settles, kick
# the best order (reverse one random block, move one random die), search again from there, and
# keep the result only if it is better.  The kicks use their own seeded generator stream.
function iterated_search(m, seed,    best, bestp, kick, k, i, j, e, c, saved, nk, w) {
    local_search(m, 40, 1)
    best = chain_cost(m)
    for (k = 1; k <= m; k++) bestp[k] = S_P[k]
    SER_KICKS = 0
    saved = RNG_X; rng_seed(seed * 31 + 17)
    nk = 10 + 2 * m; if (nk > 60) nk = 60
    for (kick = 1; kick <= nk && WORK < WORK_CAP; kick++) {
        SER_KICKS = kick
        for (k = 1; k <= m; k++) S_P[k] = bestp[k]
        w = (m <= 24) ? m : 12
        i = rint(m); j = i + rint(w) - 1; if (j > m) j = m
        for (k = 0; i + k < j - k; k++) { e = S_P[i + k]; S_P[i + k] = S_P[j - k]; S_P[j - k] = e }
        i = rint(m); j = (m <= 24) ? rint(m) : i + rint(9) - 5; if (j < 1) j = 1; if (j > m) j = m
        if (i != j) {
            e = S_P[i]
            if (i < j) for (k = i; k < j; k++) S_P[k] = S_P[k + 1]
            else for (k = i; k > j; k--) S_P[k] = S_P[k - 1]
            S_P[j] = e
        }
        local_search(m, 40, 1)
        c = chain_cost(m)
        if (c < best - 1e-9) { best = c; for (k = 1; k <= m; k++) bestp[k] = S_P[k] }
    }
    RNG_X = saved
    for (k = 1; k <= m; k++) S_P[k] = bestp[k]
}

# Exhaustive search over all m! orders (Heap's algorithm), m <= 8.  Returns the best
# "holes + broken precedences" count; with adopt = 1 it also leaves the order of least total
# cost (that count first, then 2-SUM) in S_P.  It is the reference the local search is tested
# against, and the method used outright for chains of up to 7 dies.
function brute_force(m, adopt,    A, cidx, i, best, bestc, bestp, c, t, prim) {
    for (i = 1; i <= m; i++) { A[i] = S_P[i]; cidx[i] = 1; bestp[i] = A[i] }
    bestc = perm_cost(m, A); best = LAST_HOLES + LAST_VIOL
    i = 2
    while (i <= m) {
        if (cidx[i] < i) {
            if (i % 2 == 1) { t = A[1]; A[1] = A[i]; A[i] = t }
            else { t = A[cidx[i]]; A[cidx[i]] = A[i]; A[i] = t }
            c = perm_cost(m, A); prim = LAST_HOLES + LAST_VIOL
            if (prim < best) best = prim
            if (c < bestc - 1e-9) { bestc = c; for (t = 1; t <= m; t++) bestp[t] = A[t] }
            cidx[i]++; i = 2
        } else { cidx[i] = 1; i++ }
    }
    if (adopt) for (i = 1; i <= m; i++) S_P[i] = bestp[i]
    return best
}

# Loads the record's coins into the working set.
function use_record(    k) { K_N = NC; for (k = 1; k <= NC; k++) { K_O[k] = C_O[k]; K_R[k] = C_R[k] } }

# Mean date per obverse die (orientation evidence when there are no die states).
function obverse_dates(    k, o, s, n) {
    split("", OD); split("", OD_HAS)
    for (k = 1; k <= NC; k++) if (C_DATE[k] != "") { s[C_O[k]] += C_DATE[k]; n[C_O[k]]++ }
    for (o = 1; o <= NO; o++) if (o in n) { OD[o] = s[o] / n[o]; OD_HAS[o] = 1 }
}

# Reverse-die states give obverse precedences (and obverse-die states reverse ones, kept apart).
function build_constraints(    PCW, RPCW, k) {
    split("", PCW); split("", RPCW)
    derive_states(NC, C_R, C_RF, C_O, NRV, "R", PCW)
    derive_states(NC, C_O, C_OF, C_R, NO, "O", RPCW)
    RPCN = 0; for (k in RPCW) RPCN++
    list_constraints(PCW)
}

# Bootstrap over coins: B resamples, each seriated with the light search; for every obverse the
# 5-95% range of its (rescaled) position, and for every neighbouring pair how often nothing else
# came between them.  Must run after the reference seriation, which it copies into REF_*.
function bootstrap(B, seed,    b, k, c, m, p, o, cb, bc, sgn, x, y, nx, cnt, mean, keyv, idx, nm, rk, a, q, sx, sy, sxy, sxx, syy, mb) {
    REF_NC = SER_NC
    for (c = 1; c <= SER_NC; c++) {
        REF_M[c] = SER_M[c]
        for (p = 1; p <= SER_M[c]; p++) { o = SER_ORD[c, p]; REF_ORD[c, p] = o; REF_POS[o] = p; REF_C[o] = c; BS_N[o] = 0 }
        for (p = 1; p < SER_M[c]; p++) { ADJ_T[c, p] = 0; ADJ_S[c, p] = 0 }
    }
    rng_seed(seed)
    for (b = 1; b <= B; b++) {
        K_N = NC
        for (k = 1; k <= NC; k++) { q = rint(NC); K_O[k] = C_O[q]; K_R[k] = C_R[q] }
        seriate(1, 0, seed + 7919 * b)
        # orientation of each bootstrap chain against the reference, and its mean reference position
        split("", sgn); split("", mean); split("", cnt); split("", BPOS)
        for (cb = 1; cb <= SER_NC; cb++) {
            sx = sy = sxy = sxx = syy = 0; nm = SER_M[cb]
            for (p = 1; p <= nm; p++) { o = SER_ORD[cb, p]; sx += p; sy += REF_POS[o]; sxy += p * REF_POS[o]; mean[cb] += REF_POS[o] }
            sgn[cb] = (nm * sxy - sx * sy < 0) ? -1 : 1
            mean[cb] /= nm
            for (p = 1; p <= nm; p++) { o = SER_ORD[cb, p]; BPOS[o] = (sgn[cb] > 0) ? p : nm + 1 - p; BCH[o] = cb }
        }
        for (c = 1; c <= REF_NC; c++) {
            m = REF_M[c]; nm = 0; split("", idx); split("", keyv); split("", rk)
            for (p = 1; p <= m; p++) { o = REF_ORD[c, p]; if (o in BPOS) { idx[++nm] = o; keyv[o] = mean[BCH[o]] * 100000 + BPOS[o] } }
            if (nm == 0) continue
            sort_idx(nm, idx, keyv)
            for (k = 1; k <= nm; k++) rk[idx[k]] = k
            for (k = 1; k <= nm; k++) {
                o = idx[k]
                BS[o, ++BS_N[o]] = (nm == 1) ? REF_POS[o] : 1 + (k - 1) * (m - 1) / (nm - 1)
            }
            for (p = 1; p < m; p++) {
                a = REF_ORD[c, p]; o = REF_ORD[c, p + 1]
                if ((a in rk) && (o in rk)) { ADJ_T[c, p]++; if (abs(rk[a] - rk[o]) == 1) ADJ_S[c, p]++ }
            }
        }
    }
    for (c = 1; c <= REF_NC; c++) for (p = 1; p <= REF_M[c]; p++) {
        o = REF_ORD[c, p]; split("", x)
        for (k = 1; k <= BS_N[o]; k++) x[k] = BS[o, k]
        sort_num(BS_N[o], x)
        BS_LO[o] = pctl(BS_N[o], x, 0.05); BS_HI[o] = pctl(BS_N[o], x, 0.95)
    }
    # The resamples overwrote the working state: callers re-run the (deterministic) reference
    # seriation before printing it.
}
