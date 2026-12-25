# selftest.awk - every numerical building block checked against a closed form, a dense
# reference, a Monte Carlo experiment or brute force. Returns the number of failures.

function ok(name, cond, detail) {
    ST_N++
    if (cond) { ST_PASS++; printf "  ok    %-62s %s\n", name, detail }
    else { printf "  FAIL  %-62s %s\n", name, detail }
}
function rel(a, b) { return abs(a - b) / max(abs(b), 1e-300) }

function selftest(    x, i, j, v, ref, h, s, n, k, sc, mx, got) {
    ST_N = 0; ST_PASS = 0
    print "Special functions"
    ok("lgamma(5) = log 24", abs(lgamma(5) - log(24)) < 1e-12, sprintf("%.15f", lgamma(5)))
    ok("lgamma(0.5) = log sqrt(pi)", abs(lgamma(0.5) - 0.5 * log(PI_())) < 1e-12, "")
    ok("P(2, 3) = 1 - e^-3 (1 + 3)", abs(gammp(2, 3) - (1 - exp(-3) * 4)) < 1e-12, sprintf("%.12f", gammp(2, 3)))
    ok("P(1, 30) = 1 - e^-30 (continued fraction branch)", abs(gammp(1, 30) - (1 - exp(-30))) < 1e-12, "")
    ok("qnorm(0.975) = 1.959964", abs(qnorm(0.975) - 1.959963985) < 1e-8, sprintf("%.9f", qnorm(0.975)))
    # integral of a Weibull survival curve: closed form vs Simpson's rule
    k = 0.7; sc = 5; n = 20000; h = 12 / n; s = wsurv(0, k, sc) + wsurv(12, k, sc)
    for (i = 1; i < n; i++) s += (i % 2 ? 4 : 2) * wsurv(i * h, k, sc)
    s *= h / 3
    ok("Weibull survival integral (k 0.7) vs Simpson", rel(wsurvint(12, k, sc), s) < 1e-6, sprintf("%.8f vs %.8f", wsurvint(12, k, sc), s))
    ok("Weibull survival integral (k 1) = mu (1 - e^(-x/mu))", rel(wsurvint(9, 1, 4), 4 * (1 - exp(-9 / 4))) < 1e-12, "")

    useed(42); v = 0; h = 0; for (i = 1; i <= 100000; i++) { x[1] = urand(); v += x[1]; h += x[1] * x[1] }
    useed(42); got = urand(); useed(42)
    ok("random numbers: mean 1/2, variance 1/12, same seed same stream", abs(v / 1e5 - 0.5) < 0.004 && abs(h / 1e5 - (v / 1e5) ^ 2 - 1 / 12) < 0.002 && got == urand(), sprintf("mean %.4f", v / 1e5))
    print "Dense and arrowhead linear algebra"
    st_arrow()

    print "Field-trial models"
    st_persist()
    st_logistic()

    print "Exposure (found per carcass-per-day) against a Monte Carlo of the carcass process"
    st_exposure()

    print "Kill-rate model"
    st_rwdet()
    st_laplace()

    print "Fence plans: exact DP against brute force"
    st_dp()

    printf "\n%d of %d checks passed\n", ST_PASS, ST_N
    return (ST_PASS == ST_N) ? 0 : 1
}

function st_arrow(    n, p, i, j, k, D, TD, TO, TB, TC, LD, LO, LB, LC, A, b, x1, x2, L, ld, mx, m, t) {
    useed(11); n = 9; p = 3; m = n + p
    for (i = 1; i <= m; i++) for (j = 1; j <= m; j++) A[i, j] = 0
    for (i = 1; i <= n; i++) { TD[i] = 3 + urand(); A[i, i] = TD[i]; if (i < n) { TO[i] = -1 + 0.5 * urand(); A[i, i + 1] = A[i + 1, i] = TO[i] } }
    for (i = 1; i <= n; i++) for (j = 1; j <= p; j++) { TB[i, j] = 0.3 * (urand() - 0.5); A[i, n + j] = A[n + j, i] = TB[i, j] }
    for (j = 1; j <= p; j++) for (k = 1; k <= p; k++) { TC[j, k] = (j == k) ? 4 : 0.2; A[n + j, n + k] = TC[j, k] }
    for (i = 1; i <= m; i++) b[i] = urand() - 0.5
    achol(n, p, TD, TO, TB, TC, LD, LO, LB, LC)
    asolve(n, p, LD, LO, LB, LC, b, x1)
    dsolve(A, b, x2, m)
    mx = 0; for (i = 1; i <= m; i++) mx = max(mx, abs(x1[i] - x2[i]))
    ok("arrowhead solve = dense Gaussian elimination", mx < 1e-12, sprintf("max diff %.1e", mx))
    dchol(A, L, m); ld = 0; for (i = 1; i <= m; i++) ld += 2 * log(L[i, i])
    ok("arrowhead log-determinant = dense Cholesky", abs(ld - alogdet(n, p, LD, LC)) < 1e-11, sprintf("%.10f", ld))
    t = 0; for (i = 1; i <= m; i++) t += (urand() < 2)
    ok("dense inverse times matrix = identity", st_inv_ok(A, m), "")
}
function st_inv_ok(A, m,    B, i, j, k, s, mx) {
    dinv(A, B, m); mx = 0
    for (i = 1; i <= m; i++) for (j = 1; j <= m; j++) { s = 0; for (k = 1; k <= m; k++) s += A[i, k] * B[k, j]; mx = max(mx, abs(s - (i == j))) }
    return mx < 1e-12
}

# Weibull interval-censored MLE: Nelder-Mead against a fine grid search of the likelihood.
function st_persist(    i, x, g1, g2, best, bl, ba, v, f, tk, ts, n, chk, lo, hi, j) {
    useed(5); NPT = 60; tk = 0.8; ts = 6
    split("1 2 3 5 8 12 18", chk, " ")
    for (i = 1; i <= NPT; i++) {
        PT_Z[i] = 0; v = rweib(tk, ts); lo = 0; hi = -1
        for (j = 1; j <= 7; j++) { if (chk[j] < v) lo = chk[j]; else { hi = chk[j]; break } }
        PT_LO[i] = lo; PT_HI[i] = hi
    }
    x[1] = 0; x[2] = log(5); f = nmin(x, 2, "weib0", 0.4, 4000); nmin(x, 2, "weib0", 0.05, 4000); f = pobj(x, "weib0")
    best = 1e100
    for (g1 = -1; g1 <= 0.6; g1 += 0.005) for (g2 = 1; g2 <= 2.6; g2 += 0.005) {
        x[3] = g1; x[4] = g2
        v = -pers_ll(g1, g2, 0)
        if (v < best) { best = v; bl = g1; ba = g2 }
    }
    ok("Weibull MLE (Nelder-Mead) = grid search optimum", f <= best + 1e-6 && abs(exp(x[1]) - exp(bl)) < 0.01, sprintf("k %.3f vs %.3f, -ll %.4f vs %.4f", exp(x[1]), exp(bl), f, best))
    ok("Weibull MLE recovers a sensible shape (truth 0.8)", abs(exp(x[1]) - tk) < 0.3, sprintf("k = %.3f", exp(x[1])))
}

# Logistic regression with a binary covariate: the MLE is the logit of each group's proportion.
function st_logistic(    i, nd, fd, nw, fw, ld, lw) {
    NC = 3; P["cell_m"] = 100; C_C[1] = C_C[2] = C_C[3] = 0
    NST = 0; nd = 0; fd = 0; nw = 0; fw = 0
    for (i = 1; i <= 120; i++) {
        NST++; ST_KM[NST] = 0.05; ST_DR[NST] = (i % 3 != 0)
        ST_F[NST] = ST_DR[NST] ? (i % 7 < 3) : (i % 5 != 0)
        if (ST_DR[NST]) { nd++; fd += ST_F[NST] } else { nw++; fw += ST_F[NST] }
    }
    # cover is all zero, so its coefficient is held by the ridge at 0 and does not matter
    SPRIOR = "1e-8 1e-8 0.01"; fit_searcher(); SPRIOR = ""
    ld = log(fd / (nd - fd)); lw = log(fw / (nw - fw))
    ok("logistic IRLS = logit of group proportions", abs(SB[1] - lw) < 0.02 && abs(SB[1] + SB[2] - ld) < 0.02, sprintf("walk %.3f vs %.3f, drive %.3f vs %.3f", SB[1], lw, SB[1] + SB[2], ld))
}

# One cell with an irregular survey schedule; carcasses simulated one at a time.
function st_exposure(    i, s, days, lam, E1, b, n, found, a, T, j, p, tot, k, sc, mc, se, nsim) {
    useed(3)
    NC = 1; P["cell_m"] = 100; C_T[1] = 3000; C_C[1] = 0.4; TZ_MU = log(3001); TZ_SD = 1
    split("0 6 13 15 27 34 41 55 62 63 70", days, " "); NSV = 11
    for (s = 1; s <= NSV; s++) { SV_D[s] = days[s]; SV_DR[s] = (s % 3 != 0); CS[1, s] = s }
    CS_N[1] = NSV; CS_SIG[1] = "t"
    b[1] = 1.2; b[2] = -1.3; b[3] = -0.8; k = 0.75; sc = 4
    exposure(log(k), log(sc), 0, b, E1)
    nsim = 400000; found = 0
    for (i = 1; i <= nsim; i++) {
        a = 70 * urand(); T = rweib(k, sc)
        for (j = 2; j <= NSV; j++) {
            if (SV_D[j] < a) continue
            if (SV_D[j] > a + T) break
            p = logistic(b[1] + b[2] * SV_DR[j] + b[3] * C_C[1])
            if (urand() < p) { found++; break }
        }
    }
    mc = found / nsim * 70; se = sqrt(found) / nsim * 70
    ok("exposure E (closed form) = Monte Carlo (400k carcasses)", abs(E1[1] - mc) < 3 * se + 1e-9, sprintf("%.4f vs %.4f +- %.4f", E1[1], mc, se))
    # one interval, exponential persistence: E = p * mu * (1 - exp(-I / mu))
    NSV = 2; SV_D[1] = 0; SV_D[2] = 10; SV_DR[1] = SV_DR[2] = 0; CS_N[1] = 2; CS_SIG[1] = "u"
    exposure(0, log(3), 0, b, E1)
    p = logistic(b[1] + b[3] * C_C[1])
    ok("exposure, one interval, exponential = p mu (1 - e^(-I/mu))", rel(E1[1], p * 3 * (1 - exp(-10 / 3))) < 1e-10, sprintf("%.6f", E1[1]))
}

# log|tau R + eps I| from the closed-form eigenvalues = dense Cholesky.
function st_rwdet(    n, tau, A, L, i, j, ld, cf, k) {
    n = 7; tau = 2.5
    for (i = 1; i <= n; i++) for (j = 1; j <= n; j++) A[i, j] = 0
    for (i = 1; i <= n; i++) { A[i, i] = tau * ((i == 1 || i == n) ? 1 : 2) + 1e-4; if (i < n) A[i, i + 1] = A[i + 1, i] = -tau }
    dchol(A, L, n); ld = 0; for (i = 1; i <= n; i++) ld += 2 * log(L[i, i])
    cf = 0; for (k = 0; k < n; k++) cf += log(tau * (2 - 2 * cos(PI_() * k / n)) + 1e-4)
    ok("random-walk prior log-determinant: eigenvalues = dense", abs(ld - cf) < 1e-9, sprintf("%.10f vs %.10f", cf, ld))
}

# Laplace mode: the gradient vanishes, and with all cells alike the rate is sum y / sum E.
function st_laplace(    c, x, LD, LO, LB, LC, TD, TO, TB, TC, g, mx, i, Ex, rate, sy, se) {
    NC = 30; P["cell_m"] = 100; sy = 0; se = 0
    for (c = 1; c <= NC; c++) { C_H[c] = 0.5; C_T[c] = 3000; Ex[c] = 20 + c; Y[c] = (c * 7) % 5; sy += Y[c]; se += Ex[c] }
    TZ_MU = log(3001); TZ_SD = 1
    set_design()
    for (i = 1; i <= NC + NP; i++) x[i] = 0
    laplace(x, 1e6, Ex, LD, LO, LB, LC)
    lp_hess(x, 1e6, Ex, TD, TO, TB, TC, g)
    mx = 0; for (i = 1; i <= NC + NP; i++) mx = max(mx, abs(g[i]))
    ok("Laplace mode: gradient is zero", mx < 1e-6, sprintf("max |g| %.1e after %d Newton steps", mx, LAP_ITERS))
    rate = exp(x[1] + x[NC + 1] + 0.5 * x[NC + 2] + 0 * x[NC + 3] - x[NC + 4])
    ok("Laplace, flat road, stiff walk: rate = sum y / sum E", rel(rate, sy / se) < 0.01, sprintf("%.5f vs %.5f", rate, sy / se))
}

# Random small roads: exact DP value equals exhaustive enumeration of all fence sets.
function st_dp(    t, c, k, bad, dpv, bv, worst, nt, ne) {
    useed(17); bad = 0; worst = 0; nt = 40; ne = 0
    for (t = 1; t <= nt; t++) {
        NC = 10 + int(urand() * 5)
        P["cell_m"] = 100; P["night_share"] = 0.2; P["kill_width_m"] = 3; P["animal_speed_ms"] = 0.6
        P["fence_effect"] = 0.9; P["end_share"] = 0.3 + 0.5 * urand(); P["end_reach_m"] = 100 + 200 * urand(); P["anchor_funnel"] = 0.8
        P["fence_cost_per_km"] = 100000; P["end_cost"] = 10000 * urand(); P["underpass_cost"] = 60000 * urand()
        P["budget"] = 200000 + 300000 * urand(); P["budget_step"] = 10000; P["max_fence_km"] = 0.6
        for (c = 1; c <= NC; c++) { C_T[c] = 500 + 15000 * urand(); C_ST[c] = (urand() < 0.15); k[c] = urand() ^ 3 * 4 }
        crossing_setup(); prefix(k, 1)
        dpv = dp_plan(BU, 1)
        bv = brute_plan(BU * UNIT, 1)
        if (abs(dpv - bv) > 1e-9) bad++
        worst = max(worst, abs(dpv - bv))
        if (PLN > 0) ne++
    }
    ok("DP optimum = brute force on 40 random roads", bad == 0, sprintf("worst gap %.1e; %d with fences", worst, ne))
    ok("DP plan read back from the table has the optimal value", st_dp_trace(), "")
}
function st_dp_trace(    v, s, i) {
    v = dp_plan(BU, 1); s = 0
    for (i = 1; i <= PLN; i++) s += fval(PL_A[i], PL_B[i], PL_L[i], PL_R[i])
    return abs(s - v) < 1e-9
}
