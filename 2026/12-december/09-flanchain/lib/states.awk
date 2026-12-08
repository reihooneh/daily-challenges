# states.awk: die states.  A die picks up cracks and breaks as it is used, and never loses them,
# so the flaws seen on a die's coins must form a chain under set inclusion: each later state holds
# every flaw of the earlier ones.  From that chain:
#   * the order of the die's states (and which flaws appeared when)
#   * conflicts: two coins of one die whose flaw sets are not nested (a misreading, or two dies)
#   * precedence: if reverse R shows fewer flaws when paired with obverse A than with obverse B,
#     A was in use before B.  These "A before B" facts steer and orient the seriation.
#
# derive_states(nc, DIE, FL, PART, ndie, pfx, PCW)
#   DIE[c]  die of coin c on the side being studied; FL[c] its canonical flaw string
#   PART[c] the coin's die on the other side; PCW[a SUBSEP b] += 1 for each "a before b" pair found
# Results for display, keyed by pfx ("R" or "O") and die x: STN[pfx,x] states, STSET[pfx,x,k] and
# STPART[pfx,x,k] the k-th state's flaws and partner dies, STCONF[pfx,x] conflicts, STEX[pfx,x] one example.

function derive_states(nc, DIE, FL, PART, ndie, pfx, PCW,    c, x, k, j, a, b, ns, sid, S, SZ, P, ord, nconf, i, pa, pb, na, nb, ua, ub, kz, key, seen) {
    split("", S)
    for (x = 1; x <= ndie; x++) { ns[x] = 0 }
    # group each die's coins by flaw set
    for (c = 1; c <= nc; c++) {
        x = DIE[c]; key = x SUBSEP FL[c]
        if (!(key in sid)) { sid[key] = ++ns[x]; S[x, ns[x]] = FL[c]; SZ[x, ns[x]] = flaw_count(FL[c]); P[x, ns[x]] = "" }
        k = sid[key]
        if (!((x SUBSEP k SUBSEP PART[c]) in seen)) { seen[x, k, PART[c]] = 1; P[x, k] = P[x, k] " " PART[c] }
    }
    for (x = 1; x <= ndie; x++) {
        STN[pfx, x] = ns[x]; STCONF[pfx, x] = 0; STEX[pfx, x] = ""
        if (ns[x] == 0) continue
        # states sorted by number of flaws
        split("", ord); split("", kz)
        for (k = 1; k <= ns[x]; k++) { ord[k] = k; kz[k] = SZ[x, k] }
        sort_idx(ns[x], ord, kz)
        for (k = 1; k <= ns[x]; k++) { STSET[pfx, x, k] = S[x, ord[k]]; STPART[pfx, x, k] = P[x, ord[k]] }
        nconf = 0
        for (a = 1; a < ns[x]; a++) for (b = a + 1; b <= ns[x]; b++) {
            i = ord[a]; j = ord[b]
            if (flaw_subset(S[x, i], S[x, j])) {
                # state i (fewer flaws) came first: its partners precede state j's partners
                if (SZ[x, i] == SZ[x, j]) continue
                na = split(P[x, i], pa, " "); nb = split(P[x, j], pb, " ")
                for (ua = 1; ua <= na; ua++) for (ub = 1; ub <= nb; ub++)
                    if (pa[ua] != pb[ub]) PCW[pa[ua], pb[ub]]++
            } else {
                nconf++
                if (STEX[pfx, x] == "") STEX[pfx, x] = S[x, i] " vs " S[x, j]
            }
        }
        STCONF[pfx, x] = nconf
    }
}

# Turns the PCW table into a list PC_A[k], PC_B[k], PC_W[k] (k = 1..PCN); also counts the pairs that
# point both ways (PC_BOTH), which the seriation can only partly satisfy.
function list_constraints(PCW,    key, parts, k) {
    PCN = 0; PC_BOTH = 0
    for (key in PCW) {
        split(key, parts, SUBSEP)
        PCN++; PC_A[PCN] = parts[1] + 0; PC_B[PCN] = parts[2] + 0; PC_W[PCN] = PCW[key]
        if ((parts[2] SUBSEP parts[1]) in PCW) PC_BOTH++
    }
    PC_BOTH = PC_BOTH / 2
    # deterministic order (awk's 'in' order is not)
    for (k = 1; k <= PCN; k++) { PC_ORD[k] = k; PC_KEY[k] = PC_A[k] * 100000 + PC_B[k] }
    sort_idx(PCN, PC_ORD, PC_KEY)
    for (k = 1; k <= PCN; k++) { PC_TA[k] = PC_A[PC_ORD[k]]; PC_TB[k] = PC_B[PC_ORD[k]]; PC_TW[k] = PC_W[PC_ORD[k]] }
    for (k = 1; k <= PCN; k++) { PC_A[k] = PC_TA[k]; PC_B[k] = PC_TB[k]; PC_W[k] = PC_TW[k] }
}

function flaw_pretty(s) { if (s == ",") return "(clean)"; s = substr(s, 2, length(s) - 2); gsub(/,/, "+", s); return s }
