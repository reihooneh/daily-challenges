# simulate.awk - synthetic roads where the truth is known, for the example and the validation.
#
# A generated study has the same shape as a real one: segments with traffic and habitat,
# structures, persistence and searcher trials, a year of driving surveys plus monthly walks, and
# carcasses produced one by one (Poisson arrivals, Weibull persistence, a detection draw at each
# later search, removal when found). The truth (TK[c] = animals killed per year in cell c) is kept.

function gen_study(Lkm,    nh, c, km, seg, t, lv, x, u, i, j, h, hc, hw, ha, s, eta, z, tot, scale, d, nd, day, n, a, T, p, found, chk, nchk, lo, hi, b, wantT, sc) {
    P["name"] = "Ridge Creek Road (synthetic)"; P["species"] = "koala"
    P["cell_m"] = 100
    # segments
    NSEG = 0; km = 0; SEEN["segments"] = 1; split("900 2200 4500 9000 15000", lv, " ")
    h = 0.4
    while (km < Lkm - 1e-9) {
        seg = int((0.6 + 1.4 * urand()) * 10 + 0.5) / 10; if (km + seg > Lkm - 0.3) seg = Lkm - km
        NSEG++; SG_A[NSEG] = km; SG_B[NSEG] = km + seg; km += seg
        SG_T[NSEG] = int(lv[int(urand() * 5) + 1] * (0.8 + 0.4 * urand()))
        SG_V[NSEG] = (SG_T[NSEG] > 5000) ? 100 : (urand() < 0.5 ? 80 : 60)
        h = clamp(h + 0.35 * rnorm(), 0, 1); SG_H[NSEG] = int(h * 100 + 0.5) / 100
        SG_C[NSEG] = int((0.15 + 0.6 * urand()) * 100 + 0.5) / 100
    }
    SG_B[NSEG] = Lkm
    NSTR = 0; n = 3 + int(urand() * 3)
    for (i = 1; i <= n; i++) { NSTR++; STR_KM[NSTR] = int(urand() * Lkm * 10) / 10; STR_TY[NSTR] = (urand() < 0.7) ? "culvert" : "bridge" }
    # cells (no surveys yet) so that covariates exist
    NSV = 2; SV_D[1] = 0; SV_D[2] = 1; SV_A[1] = SV_A[2] = 0; SV_B[1] = SV_B[2] = Lkm; NCK = 0; NPT = 0; NST = 0
    build_cells(); set_traffic_scale()
    # true kill rate
    u = 0; hc[1] = 0
    nh = 3 + int(urand() * 2)
    for (j = 1; j <= nh; j++) { hc[j] = 1 + int(urand() * NC); hw[j] = 1.5 + 2.5 * urand(); ha[j] = 0.8 + 0.8 * urand() }
    tot = 0
    for (c = 1; c <= NC; c++) {
        u = 0.97 * u + 0.1 * rnorm()
        z = traffic_z(C_T[c])
        eta = 1.6 * C_H[c] + 0.5 * z - 0.35 * (z * z - 1) + u
        for (j = 1; j <= nh; j++) eta += ha[j] * exp(-0.5 * ((c - hc[j]) / hw[j]) ^ 2)
        TL[c] = exp(eta); tot += TL[c]
    }
    wantT = (6 + 6 * urand()) * Lkm                      # animals killed per year on the whole road
    for (c = 1; c <= NC; c++) { TL[c] *= wantT / 365 / tot; TK[c] = 365 * TL[c] }
    TRUE_K = 0.75; TRUE_A0 = log(5); TRUE_A1 = -0.35
    TRUE_B[1] = 1.6; TRUE_B[2] = -1.5; TRUE_B[3] = -1.0
    # persistence trials
    split("1 2 3 4 6 8 11 15 21", chk, " "); nchk = 9
    NPT = (GEN_TRIALS > 0) ? GEN_TRIALS : 40
    for (i = 1; i <= NPT; i++) {
        PT_KM[i] = int(urand() * Lkm * 100) / 100
        sc = exp(TRUE_A0 + TRUE_A1 * traffic_z(C_T[km_cell(PT_KM[i])]))
        T = rweib(TRUE_K, sc); lo = 0; hi = -1
        for (j = 1; j <= nchk; j++) { if (chk[j] < T) lo = chk[j]; else { hi = chk[j]; break } }
        PT_LO[i] = lo; PT_HI[i] = hi
    }
    NST = 70
    for (i = 1; i <= NST; i++) {
        ST_KM[i] = int(urand() * Lkm * 100) / 100; ST_DR[i] = (i % 2)
        ST_F[i] = rbern(logistic(TRUE_B[1] + TRUE_B[2] * ST_DR[i] + TRUE_B[3] * C_C[km_cell(ST_KM[i])]))
    }
    # surveys: drive the whole road weekly, walk the two most wooded 3 km stretches monthly
    NSV = 0
    for (day = 0; day <= 364; day++) {
        if (day % 7 == 0) { NSV++; SV_D[NSV] = day; SV_A[NSV] = 0; SV_B[NSV] = Lkm; SV_DR[NSV] = 1 }
        if (day % 28 == 3) {
            NSV++; SV_D[NSV] = day; SV_A[NSV] = WALK_A1; SV_B[NSV] = WALK_A1 + 3; SV_DR[NSV] = 0
            NSV++; SV_D[NSV] = day; SV_A[NSV] = WALK_A2; SV_B[NSV] = WALK_A2 + 3; SV_DR[NSV] = 0
        }
    }
    build_cells(); set_traffic_scale(); build_cell_surveys()
    # carcasses
    NCK = 0
    for (c = 1; c <= NC; c++) {
        sc = exp(TRUE_A0 + TRUE_A1 * traffic_z(C_T[c]))
        n = rpois(TL[c] * 424)
        for (i = 1; i <= n; i++) {
            a = -60 + 424 * urand(); T = rweib(TRUE_K, sc)
            for (j = 1; j <= CS_N[c]; j++) {
                s = CS[c, j]
                if (SV_D[s] < a) continue
                if (SV_D[s] > a + T) break
                p = logistic(TRUE_B[1] + TRUE_B[2] * SV_DR[s] + TRUE_B[3] * C_C[c])
                if (urand() < p) {
                    if (NCK >= 50000) break
                    NCK++; CK_D[NCK] = SV_D[s]; CK_KM[NCK] = int(((c - 1) + 0.05 + 0.9 * urand()) * P["cell_m"] / 10) / 100
                    break
                }
            }
        }
    }
    sort_carcasses()
    link_carcasses()
    build_cell_surveys()
}

# Pick walk stretches before generating surveys: the most wooded 3 km windows.
function gen_walk_stretches(Lkm,    c, w, best1, best2, s, i, n, bs1, bs2) {
    WALK_A1 = 0; WALK_A2 = (Lkm >= 6) ? Lkm - 3 : 0
}

function sort_carcasses(    i, j, n) {
    n = NCK
    for (i = 1; i <= n; i++) TMPK[i] = CK_D[i] * 100000 + i
    hsort(TMPK, n)
    for (i = 1; i <= n; i++) { j = TMPK[i] % 100000; D2[i] = CK_D[j]; K2[i] = CK_KM[j] }
    for (i = 1; i <= n; i++) { CK_D[i] = D2[i]; CK_KM[i] = K2[i] }
}

function print_study(    i, s) {
    printf "# Vergeward study file: synthetic road, invented for testing (not a real place).\n"
    printf "[study]\nname = %s\nspecies = %s\ncell_m = %d\n", P["name"], P["species"], P["cell_m"]
    printf "night_share = 0.2\nkill_width_m = 3.0\nanimal_speed_ms = 0.6\n"
    printf "fence_effect = 0.9\nend_share = 0.6\nend_reach_m = 400\nanchor_funnel = 0.8\n"
    printf "fence_cost_per_km = 120000\nend_cost = 15000\nunderpass_cost = 250000\n"
    printf "budget = 1500000\nbudget_step = 25000\nmax_fence_km = 4\n\n"
    printf "[segments]   # from_km to_km traffic_vpd speed_kmh habitat cover\n"
    for (i = 1; i <= NSEG; i++) printf "%.1f %.1f %d %d %.2f %.2f\n", SG_A[i], SG_B[i], SG_T[i], SG_V[i], SG_H[i], SG_C[i]
    printf "\n[structures] # km type\n"
    for (i = 1; i <= NSTR; i++) printf "%.1f %s\n", STR_KM[i], STR_TY[i]
    printf "\n[persistence] # km placed_day last_seen_day first_gone_day (- = still there at the last check)\n"
    for (i = 1; i <= NPT; i++) {
        s = 10 + (i * 7) % 300
        printf "%.2f %d %d %s\n", PT_KM[i], s, s + PT_LO[i], (PT_HI[i] < 0 ? "-" : s + PT_HI[i])
    }
    printf "\n[searcher]   # km method found\n"
    for (i = 1; i <= NST; i++) printf "%.2f %s %d\n", ST_KM[i], (ST_DR[i] ? "drive" : "walk"), ST_F[i]
    printf "\n[surveys]    # day from_km to_km method\n"
    for (i = 1; i <= NSV; i++) printf "%d %.1f %.1f %s\n", SV_D[i], SV_A[i], SV_B[i], (SV_DR[i] ? "drive" : "walk")
    printf "\n[carcasses]  # day km\n"
    for (i = 1; i <= NCK; i++) printf "%d %.2f\n", CK_D[i], CK_KM[i]
}

function set_example_params() {
    P["night_share"] = 0.2; P["kill_width_m"] = 3.0; P["animal_speed_ms"] = 0.6
    P["fence_effect"] = 0.9; P["end_share"] = 0.6; P["end_reach_m"] = 400; P["anchor_funnel"] = 0.8
    P["fence_cost_per_km"] = 120000; P["end_cost"] = 15000; P["underpass_cost"] = 250000
    P["budget"] = 1500000; P["budget_step"] = 25000; P["max_fence_km"] = 4
}

# ---------- validation study ----------
function validate(reps, Lkm, nsamp,    r, c, inn, cov, ncell, tt, slots, opt, vv, k, a, b, i, top, rk, est, nt, hit, m) {
    printf "Validation: %d synthetic roads of %g km, %d persistence trials, %d posterior draws each. Truth known; nothing tuned on it.\n\n", reps, Lkm, (GEN_TRIALS > 0 ? GEN_TRIALS : 40), nsamp
    printf "%4s %6s %7s %7s %7s %6s %6s %6s %6s %6s %6s\n", "rep", "found", "true/y", "naive", "model", "inCI", "cell90", "top10", "vw%", "blind%", "hot%"
    for (r = 1; r <= reps; r++) {
        study_defaults(); set_example_params()
        gen_walk_stretches(Lkm); gen_study(Lkm)
        run_model(nsamp, 25)
        inn = 0; ncell = 0; tt = 0
        for (c = 1; c <= NC; c++) { tt += TK[c]; if (TK[c] >= K05[c] && TK[c] <= K95[c]) inn++ }
        V_COV[r] = inn / NC; V_TOT[r] = tt; V_EST[r] = TOTM; V_NAIVE[r] = NAIVE_TOT
        V_TIN[r] = (tt >= TOT05 && tt <= TOT95)
        # top 10 % of 1 km blocks
        V_TOP[r] = top_recall()
        run_plan()
        prefix(TK, 1)
        opt = dp_plan(BU, 0)
        V_VW[r] = (opt > 0) ? plan_value("vw") / opt : 1
        V_BL[r] = (opt > 0) ? plan_value("blind") / opt : 1
        V_RAW[r] = (opt > 0) ? plan_value("raw") / opt : 1
        V_HOT[r] = (opt > 0) ? plan_value("hot") / opt : 1
        V_PM[r] = pers_mean_at(4500) / (exp(TRUE_A0 + TRUE_A1 * traffic_z(4500)) * exp(lgamma(1 + 1 / TRUE_K)))
        V_PD[r] = detect_p(1, 0.45) / logistic(TRUE_B[1] + TRUE_B[2] + TRUE_B[3] * 0.45)
        printf "%4d %6d %7.0f %7.0f %7.0f %6s %5.0f%% %5.0f%% %5.0f%% %5.0f%% %5.0f%%\n", r, NY, tt, NAIVE_TOT, TOTM, (V_TIN[r] ? "yes" : "no"), 100 * V_COV[r], 100 * V_TOP[r], 100 * V_VW[r], 100 * V_BL[r], 100 * V_HOT[r]
    }
    printf "\nSummary over %d roads (mean +- standard error):\n", reps
    vsum("Total kills: naive finds / truth", V_NAIVE, V_TOT, reps)
    vsum("Total kills: Vergeward / truth", V_EST, V_TOT, reps)
    vline("Truth inside the 90% interval for the road total", V_TIN, reps, 100, "%")
    vline("Cells whose truth lies in their 90% interval", V_COV, reps, 100, "%")
    vline("Top-10% 1 km blocks recovered", V_TOP, reps, 100, "%")
    vline("Persistence mean, estimate / truth", V_PM, reps, 1, "")
    vline("Searcher efficiency (driving), estimate / truth", V_PD, reps, 1, "")
    vline("Vergeward plan, share of the best possible", V_VW, reps, 100, "%")
    vline("Plan optimal but blind to fence ends", V_BL, reps, 100, "%")
    vline("Plan optimal on raw finds (no correction)", V_RAW, reps, 100, "%")
    vline("Hotspot practice (fence where most carcasses were found)", V_HOT, reps, 100, "%")
}
function vline(lbl, a, n, mult, unit,    i, m, s2, se) {
    m = 0; for (i = 1; i <= n; i++) m += a[i]; m /= n
    s2 = 0; for (i = 1; i <= n; i++) s2 += (a[i] - m) ^ 2
    se = (n > 1) ? sqrt(s2 / (n - 1) / n) : 0
    printf "  %-58s %7.2f +- %.2f%s\n", lbl, m * mult, se * mult, unit
    VL[lbl] = m * mult; VLSE[lbl] = se * mult
}
function vsum(lbl, a, b, n,    i, r) {
    for (i = 1; i <= n; i++) r[i] = a[i] / b[i]
    vline(lbl, r, n, 1, "")
    hsort(r, n); printf "  %-58s %7.2f   (median; quartiles %.2f-%.2f)\n", "", quant(r, n, 0.5), quant(r, n, 0.25), quant(r, n, 0.75)
}

function top_recall(    per, nb, bt, be, i, c, b, ord1, ord2, k, hit, j, t) {
    per = int(1000 / P["cell_m"] + 0.5); nb = int(NC / per)
    if (nb < 5) return 1
    for (b = 1; b <= nb; b++) { bt[b] = 0; be[b] = 0; for (c = (b - 1) * per + 1; c <= b * per; c++) { bt[b] += TK[c]; be[b] += KM[c] } }
    k = int(nb / 10 + 0.5); if (k < 1) k = 1
    for (b = 1; b <= nb; b++) { ord1[b] = bt[b] * 1e6 + b; ord2[b] = be[b] * 1e6 + b }
    for (b = 1; b <= nb; b++) { TA1[b] = bt[b]; TA2[b] = be[b] }
    hsort(TA1, nb); hsort(TA2, nb)
    hit = 0
    for (b = 1; b <= nb; b++) if (bt[b] >= TA1[nb - k + 1] && be[b] >= TA2[nb - k + 1]) hit++
    return hit / k
}
