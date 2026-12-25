# model.awk - from found carcasses to the number of animals killed per cell per year.
#
# Exposure (GenEst-style, Dalthorp et al. 2018; Huso 2011; Korner-Nievergelt et al. 2011):
#   Carcasses arrive in cell c as a Poisson process with rate lambda_c per day. A carcass that
#   arrives at time t survives on the road for a Weibull time and, at every later search l of
#   that cell, is found with probability p_l (method, verge cover). A missed carcass can still be
#   found later. The first search of each cell is a clearance search. Poisson thinning makes the
#   number found in cell c Poisson with mean lambda_c * E_c, where
#     E_c = sum_s p_s sum_{j<=s} prod_{l=j}^{s-1}(1-p_l) [G(d_s - d_{j-1}) - G(d_s - d_j)],
#   G(x) = integral_0^x S(u) du in closed form through the incomplete gamma function.
#
# Kill rate (latent Gaussian model, Rue, Martino and Chopin 2009):
#   y_c ~ Poisson(E_c exp(eta_c)),  eta_c = u_c + b1 + b2 habitat_c + b3 z_c + b4 z_c^2,
#   u ~ first-order random walk along the road with precision tau (Rue and Held 2005),
#   b ~ N(0, 10^2) intercept, N(0, 5^2) slopes, tau ~ PC prior with P(sd > U) = alpha
#   (Simpson et al. 2017). For each tau on a grid the posterior of (u, b) is approximated by the
#   Gaussian at its mode (Newton on an arrowhead sparse precision), the Laplace approximation
#   gives p(tau | y), and joint draws mix over the grid.

# ---------- per-cell survey lists ----------
function build_cell_surveys(    s, c, lo, hi) {
    for (c = 1; c <= NC; c++) { CS_N[c] = 0; Y[c] = 0 }
    for (s = 1; s <= NSV; s++) {
        lo = km_cell(SV_A[s] + 1e-9); hi = km_cell(SV_B[s] - 1e-9)
        for (c = lo; c <= hi; c++) { CS_N[c]++; CS[c, CS_N[c]] = s }
    }
    # cells with the same traffic, cover and survey list have the same exposure: one signature
    for (c = 1; c <= NC; c++) {
        CS_SIG[c] = C_T[c] ":" C_C[c] ":"
        for (s = 1; s <= CS_N[c]; s++) CS_SIG[c] = CS_SIG[c] CS[c, s] ","
    }
    for (s = 1; s <= NCK; s++) if (!CK_CLEAR[s]) Y[CK_C[s]]++
    NY = 0; NUNS = 0
    for (c = 1; c <= NC; c++) { NY += Y[c]; if (CS_N[c] < 2) NUNS++ }
}

# Exposure of every cell for persistence (lk, a0, a1) and searcher coefficients b[1..3] -> Eo[c].
function exposure(lk, a0, a1, b, Eo,    c, k, sc, m, s, j, ds, carry, pj, tot, es, g1, g0, ix, p, gamk, memo) {
    k = exp(lk)
    gamk = exp(lgamma(1 + 1 / k))
    for (c = 1; c <= NC; c++) {
        if (CS_SIG[c] in memo) { Eo[c] = memo[CS_SIG[c]]; continue }
        m = CS_N[c]; tot = 0
        sc = exp(a0 + a1 * traffic_z(C_T[c]))
        for (s = 1; s <= m; s++) { ix = CS[c, s]; p[s] = logistic(b[1] + b[2] * SV_DR[ix] + b[3] * C_C[c]) }
        for (s = 2; s <= m; s++) {
            ds = SV_D[CS[c, s]]; carry = 1; es = 0
            for (j = s; j >= 2; j--) {
                g1 = ds - SV_D[CS[c, j - 1]]; g0 = ds - SV_D[CS[c, j]]
                es += carry * (G_int(g1, k, sc, gamk) - G_int(g0, k, sc, gamk))
                carry *= (1 - p[j - 1])
                if (carry * wsurv(g1, k, sc) < 1e-9) break
            }
            tot += p[s] * es
        }
        Eo[c] = tot; memo[CS_SIG[c]] = tot
    }
}
function G_int(x, k, s, gamk) { return x <= 0 ? 0 : s * gamk * gammp(1 / k, (x / s) ^ k) }

# ---------- Laplace approximation for one tau ----------
# Covariates for cell c: XC[c, 1..NP].
function set_design(    c, z) {
    NP = 4
    for (c = 1; c <= NC; c++) {
        z = traffic_z(C_T[c])
        XC[c, 1] = 1; XC[c, 2] = C_H[c]; XC[c, 3] = z; XC[c, 4] = z * z - 1
    }
    QB[1] = 0.01; QB[2] = 0.04; QB[3] = 0.04; QB[4] = 0.04
    RW_EPS = 1e-4
}

function lp_obj(x, tau, E,    c, j, eta, f, du) {
    f = 0
    for (c = 1; c <= NC; c++) {
        eta = x[c]; for (j = 1; j <= NP; j++) eta += XC[c, j] * x[NC + j]
        if (eta > 50) return -1e100
        f += Y[c] * eta - E[c] * exp(eta) - 0.5 * RW_EPS * x[c] * x[c]
        if (c > 1) { du = x[c] - x[c - 1]; f -= 0.5 * tau * du * du }
    }
    for (j = 1; j <= NP; j++) f -= 0.5 * QB[j] * x[NC + j] * x[NC + j]
    return f
}

# Precision at x (into TD, TO, TB, TC) and the gradient g. Returns nothing.
function lp_hess(x, tau, E, TD, TO, TB, TC, g,    c, j, k, eta, mu, r) {
    for (j = 1; j <= NP; j++) { g[NC + j] = -QB[j] * x[NC + j]; for (k = 1; k <= NP; k++) TC[j, k] = (j == k) ? QB[j] : 0 }
    for (c = 1; c <= NC; c++) {
        eta = x[c]; for (j = 1; j <= NP; j++) eta += XC[c, j] * x[NC + j]
        mu = E[c] * exp(eta); r = Y[c] - mu
        TD[c] = tau * ((c == 1 || c == NC) ? 1 : 2) + RW_EPS + mu
        if (c < NC) TO[c] = -tau
        g[c] = r - RW_EPS * x[c] - tau * ((c > 1 ? x[c] - x[c - 1] : 0) - (c < NC ? x[c + 1] - x[c] : 0))
        for (j = 1; j <= NP; j++) {
            TB[c, j] = mu * XC[c, j]; g[NC + j] += r * XC[c, j]
            for (k = 1; k <= NP; k++) TC[j, k] += mu * XC[c, j] * XC[c, k]
        }
    }
}

# Newton iterations from x (updated in place). Returns the log of the Laplace marginal
# likelihood p(y | tau) up to a constant, and leaves the factor in LD, LO, LB, LC.
function laplace(x, tau, E, LD, LO, LB, LC,    it, TD, TO, TB, TC, g, d, xn, f, fn, h, i, t, n, mx, ldq, k) {
    n = NC + NP
    f = lp_obj(x, tau, E)
    for (it = 1; it <= 60; it++) {
        lp_hess(x, tau, E, TD, TO, TB, TC, g)
        if (!achol(NC, NP, TD, TO, TB, TC, LD, LO, LB, LC)) die("posterior precision is not positive definite")
        asolve(NC, NP, LD, LO, LB, LC, g, d)
        h = 1
        for (t = 0; t < 40; t++) {
            for (i = 1; i <= n; i++) xn[i] = x[i] + h * d[i]
            fn = lp_obj(xn, tau, E)
            if (fn >= f - 1e-9) break
            h /= 2
        }
        mx = 0
        for (i = 1; i <= n; i++) { mx = max(mx, abs(xn[i] - x[i])); x[i] = xn[i] }
        f = fn
        if (mx < 1e-7) break
    }
    lp_hess(x, tau, E, TD, TO, TB, TC, g)
    achol(NC, NP, TD, TO, TB, TC, LD, LO, LB, LC)
    LAP_ITERS = it
    # log|Q_prior|: eigenvalues of the path-graph Laplacian are 2 - 2 cos(pi k / n).
    ldq = 0
    for (k = 0; k < NC; k++) ldq += log(tau * (2 - 2 * cos(PI_() * k / NC)) + RW_EPS)
    for (k = 1; k <= NP; k++) ldq += log(QB[k])
    return f + 0.5 * ldq - 0.5 * alogdet(NC, NP, LD, LC)
}

# ---------- the full fit ----------
# Uses E (exposure at the fitted trial parameters). Fills the tau grid (TG_*), the posterior
# draws KS[s, c] (animals killed per year in cell c, draw s), and per-cell summaries.
function fit_rates(nsamp, ndraw_exp,    xs, M, m, mxl, ww, f0, uj, u0, acc2, g, th, tau, x, LD, LO, LB, LC, lml, lp, lam, mxw, sw, i, c, s, cnt, z, v, eta, j, d, bd, pd, Ed, pr, sorted, acc, n, best) {
    set_design()
    for (i = 1; i <= NC + NP; i++) x[i] = 0
    x[NC + 1] = (NY > 0) ? log(NY / max(sum_arr(E, NC), 1e-9)) : -8
    lam = -log(P["pc_alpha"]) / P["pc_u"]
    NG = 0; mxw = -1e300
    for (th = -2; th <= 10.001; th += 0.5) {
        tau = exp(th)
        lml = laplace(x, tau, E, LD, LO, LB, LC)
        lp = log(lam / 2) - th / 2 - lam * exp(-th / 2)
        NG++; TG_TH[NG] = th; TG_W[NG] = lml + lp
        for (i = 1; i <= NC + NP; i++) TG_X[NG, i] = x[i]
        if (TG_W[NG] > mxw) { mxw = TG_W[NG]; best = NG }
    }
    sw = 0
    for (g = 1; g <= NG; g++) { TG_W[g] = exp(TG_W[g] - mxw); sw += TG_W[g] }
    for (g = 1; g <= NG; g++) TG_W[g] /= sw
    TAU_MODE = exp(TG_TH[best])
    # exposure draws for the trial-parameter uncertainty
    NEXD = ndraw_exp
    for (d = 1; d <= NEXD; d++) {
        pr[1] = PLK; pr[2] = PA0; pr[3] = PA1; mvn3(pr, PCOV, pd)
        pr[1] = SB[1]; pr[2] = SB[2]; pr[3] = SB[3]; mvn3(pr, SCOV, bd)
        exposure(pd[1], pd[2], pd[3], bd, Ed)
        for (c = 1; c <= NC; c++) EXR[d, c] = (Ed[c] > 0 && E[c] > 0) ? E[c] / Ed[c] : 1
    }
    # posterior draws: allocate draws to grid points by their weights (systematic), then sample
    NS = nsamp; s = 0; acc = 0; z = urand() / NS; ESS_SUM = 0
    for (g = 1; g <= NG; g++) {
        acc += TG_W[g]; cnt = 0
        while (z < acc && s + cnt < NS) { cnt++; z += 1 / NS }
        if (g == NG) cnt = NS - s
        if (cnt <= 0) continue
        for (i = 1; i <= NC + NP; i++) x[i] = TG_X[g, i]
        laplace(x, exp(TG_TH[g]), E, LD, LO, LB, LC)
        # Laplace proposal, corrected by importance sampling: draw M proposals x = mode + L^-T w,
        # weight each by p(y, x | tau) / q(x) (log q = -w'w/2 + const), resample cnt of them.
        tau = exp(TG_TH[g]); M = 4 * cnt; if (M < 40) M = 40
        f0 = lp_obj(x, tau, E); mxl = -1e300
        for (m = 1; m <= M; m++) {
            ww = 0
            for (i = 1; i <= NC + NP; i++) { v[i] = rnorm(); ww += v[i] * v[i] }
            abwd(NC, NP, LD, LO, LB, LC, v, v)
            for (i = 1; i <= NC + NP; i++) { xs[i] = x[i] + v[i]; PX[m, i] = xs[i] }
            LW[m] = lp_obj(xs, tau, E) - f0 + 0.5 * ww
            if (LW[m] > mxl) mxl = LW[m]
        }
        sw = 0; sw2 = 0
        for (m = 1; m <= M; m++) { LW[m] = exp(LW[m] - mxl); sw += LW[m] }
        for (m = 1; m <= M; m++) { LW[m] /= sw; sw2 += LW[m] * LW[m] }
        ESS_SUM += TG_W[g] * (1 / sw2) / M
        # systematic resampling
        u0 = urand() / cnt; acc2 = 0; m = 0
        for (j = 1; j <= cnt; j++) {
            uj = u0 + (j - 1) / cnt
            while (acc2 < uj && m < M) { m++; acc2 += LW[m] }
            if (m < 1) m = 1
            s++
            d = ((s - 1) % max(NEXD, 1)) + 1
            for (i = 1; i <= NP; i++) BS[s, i] = PX[m, NC + i]
            for (c = 1; c <= NC; c++) {
                eta = PX[m, c]; for (i = 1; i <= NP; i++) eta += XC[c, i] * BS[s, i]
                KS[s, c] = 365 * exp(min(eta, 40)) * (NEXD > 0 ? EXR[d, c] : 1)
            }
            TS[s] = tau
        }
    }
    summarise_rates()
}

function sum_arr(a, n,    i, s) { s = 0; for (i = 1; i <= n; i++) s += a[i]; return s }

function summarise_rates(    c, s, a, tot, ta, days) {
    for (s = 1; s <= NS; s++) TOT[s] = 0
    for (c = 1; c <= NC; c++) {
        tot = 0
        for (s = 1; s <= NS; s++) { a[s] = KS[s, c]; tot += a[s]; TOT[s] += a[s] }
        hsort(a, NS)
        KM[c] = tot / NS; K05[c] = quant(a, NS, 0.05); K95[c] = quant(a, NS, 0.95); K50[c] = quant(a, NS, 0.5)
        days = (CS_N[c] >= 2) ? SV_D[CS[c, CS_N[c]]] - SV_D[CS[c, 1]] : 0
        NAIVE[c] = (days > 0) ? 365 * Y[c] / days : 0
    }
    for (s = 1; s <= NS; s++) ta[s] = TOT[s]
    hsort(ta, NS)
    TOTM = sum_arr(ta, NS) / NS; TOT05 = quant(ta, NS, 0.05); TOT95 = quant(ta, NS, 0.95)
    NAIVE_TOT = sum_arr(NAIVE, NC)
    for (c = 1; c <= NC; c++) if (CS_N[c] >= 2) { STUDY_DAYS = max(STUDY_DAYS, SV_D[CS[c, CS_N[c]]] - SV_D[CS[c, 1]]) }
}

# Run the whole chain on the loaded study: trials, exposure, kill rates.
function run_model(nsamp, ndraw,    pb) {
    set_traffic_scale()
    build_cell_surveys()
    fit_persistence()
    fit_searcher()
    exposure(PLK, PA0, PA1, SB, E)
    fit_rates(nsamp, ndraw)
}
