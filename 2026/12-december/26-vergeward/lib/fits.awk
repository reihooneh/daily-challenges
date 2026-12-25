# fits.awk - the two field-trial models that turn found carcasses into killed animals.
#
# 1. Carcass persistence: how long a carcass stays on the road before scavengers, traffic or
#    road crews remove it. Trials are checked on a few days only, so each one says "gone
#    somewhere between day lo and day hi" (interval-censored) or "still there on day lo"
#    (right-censored). Model: Weibull accelerated failure time, shape k, scale
#    s = exp(a0 + a1 * z) with z the standardised log traffic (busier roads clear faster).
#    Fitted by maximum likelihood with Nelder-Mead; standard errors from a finite-difference
#    Hessian. Compared with the exponential (k = 1) model by a likelihood-ratio test.
#    (Huso 2011; Korner-Nievergelt et al. 2015; Dalthorp et al. 2018, GenEst.)
#
# 2. Searcher efficiency: the chance that a survey finds a carcass that is there. Logistic
#    regression on method (driving vs walking) and verge cover, by Newton-Raphson (IRLS),
#    standard errors from the observed information. (Teixeira et al. 2013; Collinson et al. 2014.)

# ---------- persistence ----------
function pers_ll(lk, a0, a1,    k, i, s, A, B, ll, z) {
    k = exp(lk); ll = 0
    if (k < 0.05 || k > 20) return -1e100
    for (i = 1; i <= NPT; i++) {
        z = PT_Z[i]; s = exp(a0 + a1 * z)
        A = (PT_LO[i] > 0) ? (PT_LO[i] / s) ^ k : 0
        if (PT_HI[i] < 0) ll += -A
        else {
            B = (PT_HI[i] / s) ^ k
            if (B - A < 1e-300) return -1e100
            ll += -A + log(-expm1_(-(B - A)))
        }
    }
    return ll
}

# Objective: minus log-likelihood, plus a weakly informative N(0, 1) prior on the traffic slope a1
# (a change of e-fold in persistence per sd of log traffic is already a large effect). With 30-60
# trials the slope is poorly identified, and an unpenalised wild slope inflates kills on busy
# stretches through 1/exposure (a Jensen effect the validation study exposed).
function pobj(x, which) {
    if (which == "weib") return -pers_ll(x[1], x[2], x[3]) + 0.5 * x[3] * x[3]
    if (which == "exp") return -pers_ll(0, x[1], x[2])
    if (which == "weib0") return -pers_ll(x[1], x[2], 0)
    return 1e100
}

# Nelder-Mead simplex minimiser (Nelder and Mead 1965, standard coefficients 1, 2, 0.5, 0.5).
# x[1..d] holds the start on entry and the minimum on exit. Returns the minimum value.
function nmin(x, d, which, step, maxit,    S, F, i, j, it, c, xr, xe, xc, fr, fe, fc, best, worst, nw, t, ord) {
    for (i = 0; i <= d; i++) {
        for (j = 1; j <= d; j++) S[i, j] = x[j] + (i == j ? step : 0)
        for (j = 1; j <= d; j++) t[j] = S[i, j]
        F[i] = pobj(t, which)
    }
    for (it = 1; it <= maxit; it++) {
        best = 0; worst = 0
        for (i = 1; i <= d; i++) { if (F[i] < F[best]) best = i; if (F[i] > F[worst]) worst = i }
        nw = (worst == 0) ? 1 : 0
        for (i = 0; i <= d; i++) if (i != worst && F[i] > F[nw]) nw = i
        if (abs(F[worst] - F[best]) < 1e-10 * (1 + abs(F[best])) && it > 20) break
        for (j = 1; j <= d; j++) {
            c[j] = 0
            for (i = 0; i <= d; i++) if (i != worst) c[j] += S[i, j]
            c[j] /= d
            xr[j] = c[j] + (c[j] - S[worst, j])
        }
        fr = pobj(xr, which)
        if (fr < F[best]) {
            for (j = 1; j <= d; j++) xe[j] = c[j] + 2 * (c[j] - S[worst, j])
            fe = pobj(xe, which)
            if (fe < fr) { for (j = 1; j <= d; j++) S[worst, j] = xe[j]; F[worst] = fe }
            else { for (j = 1; j <= d; j++) S[worst, j] = xr[j]; F[worst] = fr }
        } else if (fr < F[nw]) {
            for (j = 1; j <= d; j++) S[worst, j] = xr[j]; F[worst] = fr
        } else {
            for (j = 1; j <= d; j++) xc[j] = c[j] + 0.5 * (S[worst, j] - c[j])
            fc = pobj(xc, which)
            if (fc < F[worst]) { for (j = 1; j <= d; j++) S[worst, j] = xc[j]; F[worst] = fc }
            else {
                for (i = 0; i <= d; i++) if (i != best) {
                    for (j = 1; j <= d; j++) { S[i, j] = S[best, j] + 0.5 * (S[i, j] - S[best, j]); t[j] = S[i, j] }
                    F[i] = pobj(t, which)
                }
            }
        }
    }
    best = 0
    for (i = 1; i <= d; i++) if (F[i] < F[best]) best = i
    for (j = 1; j <= d; j++) x[j] = S[best, j]
    return F[best]
}

# Finite-difference Hessian of pobj at x (d dims) into H.
function nhess(x, d, which, H,    i, j, h, xp, f0, fpp, fpm, fmp, fmm, fp, fm) {
    h = 1e-4
    for (i = 1; i <= d; i++) xp[i] = x[i]
    f0 = pobj(xp, which)
    for (i = 1; i <= d; i++) {
        xp[i] = x[i] + h; fp = pobj(xp, which); xp[i] = x[i] - h; fm = pobj(xp, which); xp[i] = x[i]
        H[i, i] = (fp - 2 * f0 + fm) / (h * h)
        for (j = i + 1; j <= d; j++) {
            xp[i] = x[i] + h; xp[j] = x[j] + h; fpp = pobj(xp, which)
            xp[j] = x[j] - h; fpm = pobj(xp, which)
            xp[i] = x[i] - h; fmm = pobj(xp, which)
            xp[j] = x[j] + h; fmp = pobj(xp, which)
            xp[i] = x[i]; xp[j] = x[j]
            H[i, j] = (fpp - fpm - fmp + fmm) / (4 * h * h); H[j, i] = H[i, j]
        }
    }
}

# Fit persistence. Sets PK (shape), PA0, PA1, the covariance PCOV[1..3,1..3] of
# (log k, a0, a1), PLL, PLL_EXP and the likelihood-ratio p-value PLRT_P.
function fit_persistence(    i, x, H, m, s, n, d, lr) {
    if (NPT < 5) die("at least 5 persistence trials are needed, found " NPT)
    m = 0; n = 0
    for (i = 1; i <= NPT; i++) {
        PT_Z[i] = traffic_z(C_T[km_cell(PT_KM[i])])
        m += (PT_HI[i] < 0) ? PT_LO[i] + 1 : (PT_LO[i] + PT_HI[i]) / 2
    }
    m = max(m / NPT, 0.2)
    x[1] = 0; x[2] = log(m); x[3] = 0
    nmin(x, 3, "weib", 0.4, 3000); nmin(x, 3, "weib", 0.1, 3000)
    PLK = x[1]; PK = exp(x[1]); PA0 = x[2]; PA1 = x[3]; PLL = -pobj(x, "weib")
    nhess(x, 3, "weib", H)
    if (!dinv(H, PCOV, 3) || PCOV[1, 1] <= 0 || PCOV[2, 2] <= 0 || PCOV[3, 3] <= 0) {
        warn("persistence information matrix is not positive definite; standard errors are rough")
        PCOV[1, 1] = 0.05; PCOV[2, 2] = 0.05; PCOV[3, 3] = 0.05
        PCOV[1, 2] = PCOV[2, 1] = PCOV[1, 3] = PCOV[3, 1] = PCOV[2, 3] = PCOV[3, 2] = 0
    }
    d[1] = x[2]; d[2] = x[3]
    nmin(d, 2, "exp", 0.4, 2000)
    PLL_EXP = -pobj(d, "exp")
    lr = 2 * (PLL - PLL_EXP); if (lr < 0) lr = 0
    PLRT = lr; PLRT_P = 1 - gammp(0.5, lr / 2)      # chi-square, 1 df
    # Turnbull-style check data: share of trials gone by day t, against the model, for the report.
}

function pers_scale_at(vpd) { return exp(PA0 + PA1 * traffic_z(vpd)) }
function pers_mean_at(vpd) { return pers_scale_at(vpd) * exp(lgamma(1 + 1 / PK)) }

# ---------- searcher efficiency ----------
# Design: x1 = 1, x2 = driving survey, x3 = verge cover at the trial's km.
function fit_searcher(    pr, it, i, j, k, b, X, eta, mu, w, g, H, step, ll, llnew, Hn, bn, t, ok, half) {
    if (NST < 10) die("at least 10 searcher-efficiency trials are needed, found " NST)
    for (i = 1; i <= NST; i++) { X[i, 1] = 1; X[i, 2] = ST_DR[i]; X[i, 3] = C_C[km_cell(ST_KM[i])] }
    b[1] = 0; b[2] = 0; b[3] = 0
    ll = srch_ll(b, X)
    for (it = 1; it <= 100; it++) {
        split(SPRIOR == "" ? "0.01 0.16 1" : SPRIOR, pr, " ")
        for (j = 1; j <= 3; j++) { g[j] = -pr[j] * b[j]; for (k = 1; k <= 3; k++) H[j, k] = (j == k) * pr[j] }
        for (i = 1; i <= NST; i++) {
            eta = b[1] * X[i, 1] + b[2] * X[i, 2] + b[3] * X[i, 3]; mu = logistic(eta); w = mu * (1 - mu)
            for (j = 1; j <= 3; j++) {
                g[j] += (ST_F[i] - mu) * X[i, j]
                for (k = 1; k <= 3; k++) H[j, k] += w * X[i, j] * X[i, k]
            }
        }
        if (!dsolve(H, g, step, 3)) die("searcher-efficiency model could not be fitted")
        half = 1
        for (t = 0; t < 30; t++) {
            for (j = 1; j <= 3; j++) bn[j] = b[j] + half * step[j]
            llnew = srch_ll(bn, X)
            if (llnew >= ll - 1e-12) break
            half /= 2
        }
        for (j = 1; j <= 3; j++) b[j] = bn[j]
        if (abs(llnew - ll) < 1e-12) { ll = llnew; break }
        ll = llnew
    }
    for (j = 1; j <= 3; j++) SB[j] = b[j]
    SLL = ll
    if (!dinv(H, SCOV, 3)) die("searcher-efficiency information matrix is singular")
}

# Log-likelihood with priors: N(0, 10^2) on the intercept, N(0, 2.5^2) on driving and N(0, 1) on
# verge cover (cover only spans part of [0, 1] in most trials, so its slope is weakly identified).
function srch_ll(b, X,    i, eta, ll, pr) {
    split(SPRIOR == "" ? "0.01 0.16 1" : SPRIOR, pr, " ")
    ll = 0
    for (i = 1; i <= NST; i++) {
        eta = b[1] * X[i, 1] + b[2] * X[i, 2] + b[3] * X[i, 3]
        ll += ST_F[i] ? -log1p_(sexp(-eta)) : -log1p_(sexp(eta))
        if (eta > 700 || eta < -700) ll -= 1e6
    }
    return ll - 0.5 * (pr[1] * b[1] * b[1] + pr[2] * b[2] * b[2] + pr[3] * b[3] * b[3])
}

function detect_p(drive, cover) { return logistic(SB[1] + SB[2] * drive + SB[3] * cover) }

# Correlated normal draw of a 3-vector: mean m, covariance V -> out.
function mvn3(m, V, out,    L, z, i, j, ok) {
    ok = dchol(V, L, 3)
    for (i = 1; i <= 3; i++) z[i] = rnorm()
    for (i = 1; i <= 3; i++) {
        out[i] = m[i]
        if (ok) for (j = 1; j <= i; j++) out[i] += L[i, j] * z[j]
        else out[i] += sqrt(max(V[i, i], 0)) * z[i]
    }
}
