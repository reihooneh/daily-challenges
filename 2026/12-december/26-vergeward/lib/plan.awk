# plan.awk - where to fence, with the fence-end effect, exactly, for every budget at once.
#
# Crossing model: an animal crossing cell c is hit with probability
#     q_c = 1 - exp(-N_c a / v)                      (Hels and Buchwald 2001)
# with N_c vehicles per second while animals move, a the kill width, v the animal's speed.
# So the yearly kills k_c imply k_c / q_c crossing attempts.
#
# Fence-end effect: a fence over cells a..b stops a share e of the crossings inside it. A share
# rho of the stopped animals walk to an end and cross there (Huijser et al. 2016; Plante et al.
# 2019), spread over the next cells by a discrete exponential kernel with reach r. An end tied
# into an underpass, culvert or bridge sends a share phi of them through it safely. So
#     V(a, b) = e K(a,b) - rho e C(a,b) / 2 * [ (1 - phi_L) M_L(a) + (1 - phi_R) M_R(b) ]
# with K and C the kills and crossings inside (prefix sums) and M the kernel-weighted q beyond
# each end. Fences must be at least D cells apart (the kernel's reach), so ends never spill into
# another fence and the value of a plan is the sum of its fences' values.
#
# Optimiser: exact dynamic programme over (last cell, budget units). Each fence end may be left
# bare, tied to an existing structure, or tied to a new underpass. The table gives the optimum
# for every budget at once: the cost-benefit frontier.

function crossing_setup(    c, N, D, d, w, sw, r) {
    for (c = 1; c <= NC; c++) {
        N = C_T[c] * P["night_share"] / (10 * 3600)
        Q[c] = 1 - exp(-N * P["kill_width_m"] / P["animal_speed_ms"])
    }
    r = P["end_reach_m"] / P["cell_m"]
    KD = (r <= 0) ? 1 : int(3 * r + 0.999)
    if (KD < 1) KD = 1
    if (KD > 60) KD = 60
    sw = 0
    for (d = 1; d <= KD; d++) { w = (r <= 0) ? (d == 1) : exp(-(d - 0.5) / r); KW[d] = w; sw += w }
    for (d = 1; d <= KD; d++) KW[d] /= sw
    for (c = 1; c <= NC; c++) {
        ML[c] = 0; MR[c] = 0
        for (d = 1; d <= KD; d++) { ML[c] += KW[d] * Q[max(c - d, 1)]; MR[c] += KW[d] * Q[min(c + d, NC)] }
        ANC_L[c] = C_ST[c] || (c > 1 && C_ST[c - 1])
        ANC_R[c] = C_ST[c] || (c < NC && C_ST[c + 1])
    }
    LMAX = int(P["max_fence_km"] * 1000 / P["cell_m"] + 1e-9); if (LMAX < 1) LMAX = 1
    UNIT = P["budget_step"]; BU = int(P["budget"] / UNIT + 1e-9)
    if (BU > 2000) die("budget / budget_step is more than 2000 steps; use a larger budget_step")
    if (NC * LMAX * BU * 4 > 4e8) die("plan search too large: raise budget_step or lower max_fence_km")
}

# Kills k[1..NC] (per year) -> prefix sums PK_[], PC_[] of kills and crossings.
function prefix(k, rho_on,    c) {
    PK_[0] = 0; PC_[0] = 0
    for (c = 1; c <= NC; c++) {
        PK_[c] = PK_[c - 1] + k[c]
        PC_[c] = PC_[c - 1] + (Q[c] > 1e-9 ? k[c] / Q[c] : 0)
    }
    RHO_ON = rho_on
}

# Value of a fence a..b with end options oL, oR (0 bare, 1 existing structure, 2 new underpass).
function fval(a, b, oL, oR,    e, K, C, phiL, phiR, rho) {
    e = P["fence_effect"]; rho = RHO_ON ? P["end_share"] : 0
    K = PK_[b] - PK_[a - 1]; C = PC_[b] - PC_[a - 1]
    phiL = (oL > 0) ? P["anchor_funnel"] : 0; phiR = (oR > 0) ? P["anchor_funnel"] : 0
    return e * K - rho * e * C / 2 * ((1 - phiL) * ML[a] + (1 - phiR) * MR[b])
}
function fcost(a, b, oL, oR) {
    return P["fence_cost_per_km"] * (b - a + 1) * P["cell_m"] / 1000 + 2 * P["end_cost"] + P["underpass_cost"] * ((oL == 2) + (oR == 2))
}
function units(cost) { return int(cost / UNIT - 1e-9) + 1 }

# Exact DP. Fills FR[B] (best value for budget B units) and the plan for budget BU in
# PL_A[], PL_B[], PL_L[], PL_R[] (PLN fences). Uses current prefix sums.
function dp_plan(budget_units, keep,    j, a, B, oL, oR, v, cst, src, o, F, CH, nl, nr, ol, or_, i, t, best) {
    for (B = 0; B <= budget_units; B++) F[0, B] = 0
    for (j = 1; j <= NC; j++) {
        for (B = 0; B <= budget_units; B++) { F[j, B] = F[j - 1, B]; CH[j, B] = 0 }
        for (a = j; a >= 1 && j - a + 1 <= LMAX; a--) {
            src = a - 1 - KD; if (src < 0) src = 0
            nl = ANC_L[a] ? 1 : 2; nr = ANC_R[j] ? 1 : 2
            for (ol = 0; ol <= 2; ol++) {
                if (ol == 1 && !ANC_L[a]) continue
                if (ol == 2 && ANC_L[a]) continue
                for (or_ = 0; or_ <= 2; or_++) {
                    if (or_ == 1 && !ANC_R[j]) continue
                    if (or_ == 2 && ANC_R[j]) continue
                    v = fval(a, j, ol, or_)
                    if (v <= 0) continue
                    cst = units(fcost(a, j, ol, or_))
                    for (B = cst; B <= budget_units; B++) {
                        t = F[src, B - cst] + v
                        if (t > F[j, B] + 1e-12) { F[j, B] = t; CH[j, B] = a * 9 + ol * 3 + or_ + 1 }
                    }
                }
            }
        }
    }
    for (B = 0; B <= budget_units; B++) FR[B] = (B > 0 && FR_MONO && F[NC, B] < FR[B - 1]) ? FR[B - 1] : F[NC, B]
    PLN = 0
    if (keep) {
        j = NC; B = budget_units
        while (j > 0) {
            if (CH[j, B] == 0) { j--; continue }
            o = CH[j, B] - 1; a = int(o / 9); ol = int((o % 9) / 3); or_ = o % 3
            PLN++; PL_A[PLN] = a; PL_B[PLN] = j; PL_L[PLN] = ol; PL_R[PLN] = or_
            B -= units(fcost(a, j, ol, or_)); j = a - 1 - KD
        }
        # reverse to road order
        for (i = 1; i <= int(PLN / 2); i++) {
            swap_pl(i, PLN + 1 - i)
        }
    }
    return F[NC, budget_units]
}
function swap_pl(i, j,    t) {
    t = PL_A[i]; PL_A[i] = PL_A[j]; PL_A[j] = t; t = PL_B[i]; PL_B[i] = PL_B[j]; PL_B[j] = t
    t = PL_L[i]; PL_L[i] = PL_L[j]; PL_L[j] = t; t = PL_R[i]; PL_R[i] = PL_R[j]; PL_R[j] = t
}

# Copy the current plan PL_* into a named slot (PS_*[slot, i]).
function save_plan(slot,    i) {
    PSN[slot] = PLN
    for (i = 1; i <= PLN; i++) { PS_A[slot, i] = PL_A[i]; PS_B[slot, i] = PL_B[i]; PS_L[slot, i] = PL_L[i]; PS_R[slot, i] = PL_R[i] }
}
# Value of a saved plan under the current prefix sums (with the end effect switched on).
function plan_value(slot,    i, v) {
    v = 0
    for (i = 1; i <= PSN[slot]; i++) v += fval(PS_A[slot, i], PS_B[slot, i], PS_L[slot, i], PS_R[slot, i])
    return v
}
function plan_cost(slot,    i, v) {
    v = 0
    for (i = 1; i <= PSN[slot]; i++) v += fcost(PS_A[slot, i], PS_B[slot, i], PS_L[slot, i], PS_R[slot, i])
    return v
}
function plan_km(slot,    i, v) {
    v = 0
    for (i = 1; i <= PSN[slot]; i++) v += (PS_B[slot, i] - PS_A[slot, i] + 1) * P["cell_m"] / 1000
    return v
}

# Brute force over every set of non-overlapping fences with the same spacing rule (tests only).
function brute_plan(budget, a0, best,    a, b, ol, or_, v, c, r) {
    best = 0
    for (a = a0; a <= NC; a++) for (b = a; b <= NC && b - a + 1 <= LMAX; b++)
        for (ol = 0; ol <= 2; ol++) for (or_ = 0; or_ <= 2; or_++) {
            if (ol == 1 && !ANC_L[a]) continue
            if (or_ == 1 && !ANC_R[b]) continue
            if (ol == 2 && ANC_L[a]) continue
            if (or_ == 2 && ANC_R[b]) continue
            c = units(fcost(a, b, ol, or_)) * UNIT
            if (c > budget + 1e-9) continue
            v = fval(a, b, ol, or_)
            if (v <= 0) continue
            r = v + brute_plan(budget - c, b + 1 + KD)
            if (r > best) best = r
        }
    return best
}

# ---------- baselines ----------
# Current practice: fence the stretches with the most carcasses found (a kernel density of the
# raw finds, bandwidth 300 m, as in hotspot tools), growing fences from the hottest cell until
# the money runs out. No detection correction, no end effect, no anchoring.
function hotspot_plan(    c, d, h, bw, used, order, n, i, j, a, b, cst, sel, budget, spent, ok, t) {
    bw = max(1, int(300 / P["cell_m"] + 0.5))
    for (c = 1; c <= NC; c++) {
        h = 0
        for (d = -3 * bw; d <= 3 * bw; d++) if (c + d >= 1 && c + d <= NC) h += Y[c + d] * exp(-0.5 * (d / bw) ^ 2)
        HOT[c] = h + 1e-9 * (NC - c)
        order[c] = c
    }
    # order cells by HOT, descending (selection sort is fine for NC <= 2000)
    for (i = 1; i <= NC; i++) for (j = i + 1; j <= NC; j++) if (HOT[order[j]] > HOT[order[i]]) { t = order[i]; order[i] = order[j]; order[j] = t }
    for (c = 1; c <= NC; c++) sel[c] = 0
    budget = P["budget"]
    for (i = 1; i <= NC; i++) {
        c = order[i]; if (HOT[c] <= 1e-6) break
        sel[c] = 1
        if (hot_cost(sel) > budget) { sel[c] = 0 }
    }
    PLN = 0; c = 1
    while (c <= NC) {
        if (!sel[c]) { c++; continue }
        a = c; while (c <= NC && sel[c] && c - a < LMAX) c++
        PLN++; PL_A[PLN] = a; PL_B[PLN] = c - 1; PL_L[PLN] = 0; PL_R[PLN] = 0
    }
}
function hot_cost(sel,    c, cst, run) {
    cst = 0; run = 0
    for (c = 1; c <= NC; c++) {
        if (sel[c]) { cst += P["fence_cost_per_km"] * P["cell_m"] / 1000; if (!run || run >= LMAX) { cst += 2 * P["end_cost"]; run = 0 }; run++ }
        else run = 0
    }
    return cst
}

# Evaluate saved plans over the posterior draws: kills avoided per draw -> PV[slot, s].
function eval_plans(nslots, slots,    s, c, k, i, sl) {
    for (s = 1; s <= NS; s++) {
        for (c = 1; c <= NC; c++) k[c] = KS[s, c]
        prefix(k, 1)
        for (i = 1; i <= nslots; i++) { sl = slots[i]; PV[sl, s] = plan_value(sl) }
    }
}
function summ_slot(sl,    s, a, t) {
    for (s = 1; s <= NS; s++) a[s] = PV[sl, s]
    hsort(a, NS)
    SM[sl] = sum_arr(a, NS) / NS; S05[sl] = quant(a, NS, 0.05); S95[sl] = quant(a, NS, 0.95)
}
function prob_better(s1, s2,    s, n) { n = 0; for (s = 1; s <= NS; s++) n += (PV[s1, s] > PV[s2, s]); return n / NS }

# The whole planning step on the fitted model: posterior-mean plan, frontier, three baselines.
function run_plan(    c, k, slots, B) {
    crossing_setup()
    for (c = 1; c <= NC; c++) k[c] = KM[c]
    prefix(k, 1); FR_MONO = 1
    BEST = dp_plan(BU, 1); save_plan("vw")
    for (B = 0; B <= BU; B++) FRONT[B] = FR[B]
    prefix(k, 0); dp_plan(BU, 1); save_plan("blind")        # optimal, but blind to fence ends
    for (c = 1; c <= NC; c++) k[c] = NAIVE[c]
    prefix(k, 1); dp_plan(BU, 1); save_plan("raw")          # optimal on raw finds, no correction
    hotspot_plan(); save_plan("hot")                         # current practice
    slots[1] = "vw"; slots[2] = "blind"; slots[3] = "raw"; slots[4] = "hot"
    eval_plans(4, slots)
    summ_slot("vw"); summ_slot("blind"); summ_slot("raw"); summ_slot("hot")
}

# Regret: re-optimise on nd posterior draws; how much better each draw's own optimum is than
# the chosen plan, and how often each cell is fenced in those optima.
function run_regret(nd,    d, s, c, k, opt, i, a, r, sumr, n) {
    for (c = 1; c <= NC; c++) FENCED[c] = 0
    n = 0; sumr = 0
    for (d = 1; d <= nd; d++) {
        s = int((d - 0.5) * NS / nd) + 1
        for (c = 1; c <= NC; c++) k[c] = KS[s, c]
        prefix(k, 1)
        opt = dp_plan(BU, 1)
        for (i = 1; i <= PLN; i++) for (c = PL_A[i]; c <= PL_B[i]; c++) FENCED[c]++
        r = opt - plan_value("vw")
        if (r < 0) r = 0
        n++; REG[n] = r; RELREG[n] = (opt > 0) ? r / opt : 0; sumr += r
    }
    NREG = n
    for (c = 1; c <= NC; c++) FENCED[c] /= nd
    hsort(RELREG, n)
    REG_MEAN = sumr / n; REG_REL50 = quant(RELREG, n, 0.5); REG_REL90 = quant(RELREG, n, 0.9)
}

# Sensitivity to the least certain input, the share of turned-back animals that cross at fence
# ends: for each assumed share, the chosen plan's value and the value of the plan re-optimised for
# that share (posterior-mean kills).
function run_sensitivity(    keep, i, c, k, v) {
    keep = P["end_share"]; split("0 0.3 0.6 0.9", SENS_RHO, " "); NSENS = 4
    for (c = 1; c <= NC; c++) k[c] = KM[c]
    for (i = 1; i <= NSENS; i++) {
        P["end_share"] = SENS_RHO[i]
        prefix(k, 1)
        SENS_CHOSEN[i] = plan_value("vw")
        SENS_BEST[i] = dp_plan(BU, 0)
    }
    P["end_share"] = keep
}
