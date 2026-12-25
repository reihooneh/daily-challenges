# main.awk - command dispatch and the terminal reports. Settings arrive through the environment
# (VW_CMD, VW_FILE, VW_SEED, VW_SAMPLES, VW_DRAWS, VW_REPS, VW_KM, VW_BUDGET), which the shell
# wrapper has already checked; they are checked again here.

BEGIN {
    cmd = ENVIRON["VW_CMD"]
    seed = (ENVIRON["VW_SEED"] == "") ? 7 : int_in(ENVIRON["VW_SEED"], 0, 2147483647, "seed")
    useed(seed)
    nsamp = (ENVIRON["VW_SAMPLES"] == "") ? 400 : int_in(ENVIRON["VW_SAMPLES"], 50, 4000, "samples")
    if (cmd == "generate") {
        L = (ENVIRON["VW_KM"] == "") ? 20 : num_in(ENVIRON["VW_KM"], 3, 60, "km")
        study_defaults(); set_example_params(); gen_walk_stretches(L); gen_study(L); print_study(); exit 0
    }
    if (cmd == "simulate") {
        reps = (ENVIRON["VW_REPS"] == "") ? 20 : int_in(ENVIRON["VW_REPS"], 1, 500, "reps")
        L = (ENVIRON["VW_KM"] == "") ? 20 : num_in(ENVIRON["VW_KM"], 6, 60, "km")
        GEN_TRIALS = (ENVIRON["VW_TRIALS"] == "") ? 40 : int_in(ENVIRON["VW_TRIALS"], 5, 2000, "trials")
        validate(reps, L, nsamp); exit 0
    }
    if (cmd == "selftest") { exit selftest() }
    file = ENVIRON["VW_FILE"]
    if (file == "") die("no study file given")
    read_study(file)
    if (ENVIRON["VW_BUDGET"] != "") P["budget"] = num_in(ENVIRON["VW_BUDGET"], 0, 1e10, "budget")
    if (cmd == "check") { set_traffic_scale(); build_cell_surveys(); show_check(); exit 0 }
    if (cmd == "persist") { set_traffic_scale(); build_cell_surveys(); fit_persistence(); show_persist(); exit 0 }
    if (cmd == "searcher") { set_traffic_scale(); build_cell_surveys(); fit_searcher(); show_searcher(); exit 0 }
    run_model(nsamp, 20)
    if (cmd == "rates") { show_rates(); exit 0 }
    run_plan()
    if (cmd == "plan") { show_plan(); exit 0 }
    draws = (ENVIRON["VW_DRAWS"] == "") ? 24 : int_in(ENVIRON["VW_DRAWS"], 2, 400, "draws")
    run_regret(draws)
    if (cmd == "robust") { show_robust(); exit 0 }
    if (cmd == "report") { html_report(); exit 0 }
    if (cmd == "summary") { show_rates(); print ""; show_plan(); print ""; show_robust(); exit 0 }
    die("unknown command '" substr(cmd, 1, 20) "'")
}

function money(x,    s, neg, out) {
    neg = x < 0; x = int(abs(x) + 0.5); s = x ""
    out = ""
    while (length(s) > 3) { out = "," substr(s, length(s) - 2) out; s = substr(s, 1, length(s) - 3) }
    return (neg ? "-" : "") "$" s out
}
function kmof(c) { return (c - 1) * P["cell_m"] / 1000 }
function bar(v, vmax, w,    n, f, s) {
    if (vmax <= 0) return ""
    n = v / vmax * w; f = int(n); s = rep("#", f)
    if (n - f >= 0.5) s = s "+"
    return s
}

function show_check(    s, nd, nw, i) {
    nd = 0; nw = 0; for (s = 1; s <= NSV; s++) if (SV_DR[s]) nd++; else nw++
    printf "Study: %s   species: %s\n", P["name"], P["species"]
    printf "Road: %.1f km in %d cells of %d m, %d segments, %d crossing structures\n", ROAD_KM, NC, P["cell_m"], NSEG, NSTR
    printf "Surveys: %d (%d driving, %d walking) from day %d to day %d\n", NSV, nd, nw, SV_D[1], SV_D[NSV]
    printf "Carcasses: %d found, %d of them on clearance searches (not counted), %d used\n", NCK, NCLEAR, NY
    printf "Trials: %d persistence, %d searcher efficiency\n", NPT, NST
    printf "Cells never searched twice (no data, the model borrows from neighbours): %d\n", NUNS
    printf "Budget: %s in steps of %s; fences up to %.1f km\n", money(P["budget"]), money(P["budget_step"]), P["max_fence_km"]
    print "OK: the study file is valid."
}

function show_persist(    v, lo, hi, se, pm, i) {
    printf "Carcass persistence (Weibull, interval-censored, %d trials)\n", NPT
    printf "  shape k            %.3f   (95%% CI %.3f-%.3f)   k < 1: removal is fastest at first\n", PK, exp(PLK - 1.96 * sqrt(PCOV[1, 1])), exp(PLK + 1.96 * sqrt(PCOV[1, 1]))
    printf "  log scale a0       %.3f +- %.3f\n", PA0, sqrt(PCOV[2, 2])
    printf "  traffic effect a1  %.3f +- %.3f   (per sd of log traffic; negative = busier roads clear faster)\n", PA1, sqrt(PCOV[3, 3])
    printf "  log-likelihood %.2f; exponential model %.2f; LRT chi2 = %.2f, p = %.4f\n", PLL, PLL_EXP, PLRT, PLRT_P
    print ""
    printf "  %-10s %12s %12s %12s\n", "traffic", "mean (days)", "median", "P(>7 days)"
    split("1000 3000 6000 12000", v, " ")
    for (i = 1; i <= 4; i++) printf "  %-10s %12.2f %12.2f %12.3f\n", v[i] " vpd", pers_mean_at(v[i]), pers_scale_at(v[i]) * log(2) ^ (1 / PK), wsurv(7, PK, pers_scale_at(v[i]))
}

function show_searcher(    m, cv, i) {
    printf "Searcher efficiency (logistic regression, %d trials)\n", NST
    printf "  intercept %.3f +- %.3f   driving %.3f +- %.3f   verge cover %.3f +- %.3f\n", SB[1], sqrt(SCOV[1, 1]), SB[2], sqrt(SCOV[2, 2]), SB[3], sqrt(SCOV[3, 3])
    print ""
    printf "  %-10s %14s %14s\n", "cover", "walking finds", "driving finds"
    split("0.1 0.3 0.5 0.7", cv, " ")
    for (i = 1; i <= 4; i++) printf "  %-10s %13.0f%% %13.0f%%\n", cv[i], 100 * detect_p(0, cv[i]), 100 * detect_p(1, cv[i])
}

function show_rates(    per, b, c, nb, sm, s05, s95, ny, nv, mx, hab, tr, i, ex, nshow, km0) {
    show_persist(); print ""; show_searcher(); print ""
    printf "Animals killed per year (posterior from %d draws; tau mode %.3g; Laplace proposal kept %.0f%% effective sample size)\n", NS, TAU_MODE, 100 * ESS_SUM
    printf "  Whole road: %.0f (90%% interval %.0f-%.0f); carcasses found would suggest %.0f per year\n", TOTM, TOT05, TOT95, NAIVE_TOT
    printf "  so roughly %.1f animals die for each one found.\n", (NAIVE_TOT > 0) ? TOTM / NAIVE_TOT : 0
    printf "  Regression (posterior means): habitat %+.2f, log traffic %+.2f, curvature %+.2f\n", bmean(2), bmean(3), bmean(4)
    print ""
    per = int(500 / P["cell_m"] + 0.5); if (per < 1) per = 1
    nb = int((NC + per - 1) / per)
    mx = 0
    for (b = 1; b <= nb; b++) { BK[b] = 0; for (c = (b - 1) * per + 1; c <= min(b * per, NC); c++) BK[b] += K95[c]; if (BK[b] > mx) mx = BK[b] }
    printf "  %-11s %6s %6s %5s %7s %13s  %s\n", "km", "traffic", "habitat", "found", "kills/y", "90% interval", "kills per year (# mean, | upper 90%)"
    for (b = 1; b <= nb; b++) {
        sm = 0; s05 = 0; s95 = 0; ny = 0; hab = 0; tr = 0; i = 0
        for (c = (b - 1) * per + 1; c <= min(b * per, NC); c++) { sm += KM[c]; s05 += K05[c]; s95 += K95[c]; ny += Y[c]; hab += C_H[c]; tr += C_T[c]; i++ }
        ex = bar(sm, mx, 30); km0 = kmof((b - 1) * per + 1)
        printf "  %4.1f-%-6.1f %6d %6.2f %5d %7.1f %5.1f-%-7.1f  %s%s|\n", km0, km0 + i * P["cell_m"] / 1000, tr / i, hab / i, ny, sm, s05, s95, ex, rep(" ", int(s95 / mx * 30) - length(ex))
    }
    print "  (sums of cell intervals are shown for each block, so they are wider than the block's own interval)"
}
function bmean(j,    s, t) { t = 0; for (s = 1; s <= NS; s++) t += BS[s, j]; return t / NS }

function anchor_word(o) { return o == 0 ? "bare end" : (o == 1 ? "tied to structure" : "new underpass") }
function show_plan(    i, sl, B, step, nm, lbl, a, b) {
    printf "Fencing plan for %s (budget %s)\n", P["name"], money(P["budget"])
    printf "  fence effect %.0f%%, %.0f%% of blocked animals walk to an end (reach %d m), structures take %.0f%% of them\n", 100 * P["fence_effect"], 100 * P["end_share"], P["end_reach_m"], 100 * P["anchor_funnel"]
    print ""
    printf "  %-3s %-14s %6s %-18s %-18s %12s %10s\n", "#", "km", "length", "west end", "east end", "cost", "saves/yr"
    prefix(KM, 1)
    for (i = 1; i <= PSN["vw"]; i++) {
        a = PS_A["vw", i]; b = PS_B["vw", i]
        printf "  %-3d %5.1f - %-6.1f %5.1fkm %-18s %-18s %12s %10.1f\n", i, kmof(a), kmof(b + 1), (b - a + 1) * P["cell_m"] / 1000, anchor_word(PS_L["vw", i]), anchor_word(PS_R["vw", i]), money(fcost(a, b, PS_L["vw", i], PS_R["vw", i])), fval(a, b, PS_L["vw", i], PS_R["vw", i])
    }
    printf "  Total: %.1f km, %s; saves %.1f animals a year (90%% interval %.1f-%.1f) of %.0f killed\n", plan_km("vw"), money(plan_cost("vw")), SM["vw"], S05["vw"], S95["vw"], TOTM
    print ""
    print "  Against other ways to spend the same budget (all scored on the same posterior):"
    printf "  %-52s %8s %14s %8s %10s\n", "plan", "km", "saves/yr", "90% lo", "P(VW better)"
    split("vw blind raw hot", nm, " ")
    lbl["vw"] = "Vergeward (corrected rates, ends, anchors)"
    lbl["blind"] = "Optimal but blind to fence ends"
    lbl["raw"] = "Optimal on raw finds (no detection correction)"
    lbl["hot"] = "Hotspot practice (fence where most were found)"
    for (i = 1; i <= 4; i++) {
        sl = nm[i]
        printf "  %-52s %8.1f %14.1f %8.1f %10s\n", lbl[sl], plan_km(sl), SM[sl], S05[sl], (sl == "vw" ? "-" : sprintf("%.0f%%", 100 * prob_better("vw", sl)))
    }
    print ""
    run_sensitivity()
    print "  If the end share is not what you assumed (animals saved per year):"
    printf "  %-34s", "share crossing at fence ends"; for (i = 1; i <= NSENS; i++) printf " %8s", SENS_RHO[i]; print ""
    printf "  %-34s", "this plan"; for (i = 1; i <= NSENS; i++) printf " %8.1f", SENS_CHOSEN[i]; print ""
    printf "  %-34s", "best plan for that share"; for (i = 1; i <= NSENS; i++) printf " %8.1f", SENS_BEST[i]; print ""
    print ""
    print "  Cost-benefit frontier (exact optimum for every budget; animals saved per year):"
    step = int(BU / 12); if (step < 1) step = 1
    for (B = step; B <= BU; B += step) printf "  %12s  %6.1f  %s\n", money(B * UNIT), FRONT[B], bar(FRONT[B], FRONT[BU], 40)
}

function show_robust(    c, i, per, b, nb, pf, km0) {
    printf "Robustness: the plan re-optimised on %d posterior draws\n", NREG
    printf "  expected regret %.2f animals/yr; median %.1f%%, 90th percentile %.1f%% of what each draw's own best plan saves\n", REG_MEAN, 100 * REG_REL50, 100 * REG_REL90
    print "  How often each 500 m block is fenced in those optima (the plan's fences marked F):"
    per = int(500 / P["cell_m"] + 0.5); if (per < 1) per = 1
    nb = int((NC + per - 1) / per)
    for (c = 1; c <= NC; c++) INPLAN[c] = 0
    for (i = 1; i <= PSN["vw"]; i++) for (c = PS_A["vw", i]; c <= PS_B["vw", i]; c++) INPLAN[c] = 1
    for (b = 1; b <= nb; b++) {
        pf = 0; i = 0; km0 = kmof((b - 1) * per + 1)
        for (c = (b - 1) * per + 1; c <= min(b * per, NC); c++) { pf += FENCED[c]; i += INPLAN[c] }
        if (pf == 0 && i == 0) continue
        printf "  %5.1f km  %3.0f%%  %s %s\n", km0, 100 * pf / per, (i > 0 ? "F" : " "), bar(pf / per, 1, 30)
    }
}
