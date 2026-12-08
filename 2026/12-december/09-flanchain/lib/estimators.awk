# estimators.awk: how many dies were cut, from how many were seen.
#
# Input: F[k] = number of dies seen on exactly k coins (k = 1..FMAX), n coins, d distinct dies.
# Output (global): EST[name], LO[name], HI[name] ("" when an estimator gives no interval,
# "inf" when the data cannot bound it) and COV (sample coverage).
#
#   carter    Carter (1983), the formula numismatists quote most (as restated by Esty 2011); it was
#             calibrated on unequal die output, and overshoots when every die struck alike
#   coverage  d / C with Good-Turing coverage C = 1 - f1/n (Good 1953; used for dies by Esty 2006)
#   chao1     bias-corrected Chao1 lower-bound estimator with Chao's log-normal 95% interval (Chao 1987)
#   ace       abundance-based coverage estimator, allows unequal die output (Chao and Lee 1992)
#   occupancy exact maximum likelihood when every die struck equally many coins (the classical
#             occupancy model), with a 95% profile-likelihood interval

function freq_from_counts(nd, cnt, F,    i, k) {
    FMAX = 0; split("", F)
    for (i = 1; i <= nd; i++) { k = cnt[i]; if (k > 0) { F[k]++; if (k > FMAX) FMAX = k } }
}

function est_all(n, d, F,    f1, f2, C, x, f0, v, K, k, srare, nrare, sabund, cace, g2, sumk) {
    split("", EST); split("", LO); split("", HI)
    f1 = (1 in F) ? F[1] : 0; f2 = (2 in F) ? F[2] : 0
    EST_F1 = f1; EST_F2 = f2
    COV = (n > 0) ? 1 - f1 / n : 0

    # Carter
    x = n / d
    if (x < 2) EST["carter"] = n * d / (1.214 * n - 1.197 * d)
    else if (x < 3) EST["carter"] = n * d / (1.124 * n - 1.016 * d)
    else EST["carter"] = n * d / (1.069 * n - 0.843 * d)
    LO["carter"] = ""; HI["carter"] = ""

    # Good-Turing coverage
    EST["coverage"] = (COV > 0) ? d / COV : "inf"
    LO["coverage"] = ""; HI["coverage"] = ""

    # Chao1, bias corrected, with the log-normal interval that never falls below d
    f0 = (n - 1) / n * f1 * (f1 - 1) / (2 * (f2 + 1))
    EST["chao1"] = d + f0
    v = f1 * (f1 - 1) / (2 * (f2 + 1)) + f1 * (2 * f1 - 1) ^ 2 / (4 * (f2 + 1) ^ 2) + f1 ^ 2 * f2 * (f1 - 1) ^ 2 / (4 * (f2 + 1) ^ 4)
    if (f0 > 1e-9) {
        K = exp(1.959964 * sqrt(log(1 + v / (f0 * f0))))
        LO["chao1"] = d + f0 / K; HI["chao1"] = d + f0 * K
    } else { LO["chao1"] = d; HI["chao1"] = d + 1.959964 * sqrt(v) }

    # ACE with the usual rare/abundant cut at 10 coins
    srare = 0; nrare = 0; sumk = 0
    for (k = 1; k <= 10; k++) if (k in F) { srare += F[k]; nrare += k * F[k]; sumk += k * (k - 1) * F[k] }
    sabund = d - srare
    cace = (nrare > 0) ? 1 - f1 / nrare : 0
    if (srare == 0) EST["ace"] = d
    else if (cace <= 0 || nrare < 2) EST["ace"] = "inf"
    else {
        g2 = srare / cace * sumk / (nrare * (nrare - 1)) - 1
        if (g2 < 0) g2 = 0
        EST["ace"] = sabund + srare / cace + f1 / cace * g2
    }
    LO["ace"] = ""; HI["ace"] = ""

    occupancy(n, d)
}

# l(D) = sum_{i<d} log(D-i) - n log D (+ a constant), walked one D at a time in O(1) per step.
# The likelihood is unimodal in D, so the scan stops once it has fallen 1.92 below its peak.
function occupancy(n, d,    D, l, best, bestD, lo, hi, cut, Dmax, step) {
    if (n <= d) { EST["occupancy"] = "inf"; LO["occupancy"] = d; HI["occupancy"] = "inf"; return }
    D = d; l = 0
    for (step = 0; step < d; step++) l += log(D - step)
    l -= n * log(D)
    best = l; bestD = D; lo = ""; hi = ""
    cut = 1.920729   # chi-square(1) 95% point / 2
    Dmax = 2000000
    while (D < Dmax) {
        l += log(D + 1) - log(D + 1 - d) - n * (log(D + 1) - log(D))
        D++
        if (l > best) { best = l; bestD = D }
        if (l < best - cut && D > bestD) break
    }
    # second pass for the interval ends (cheap: same walk)
    D = d; l = 0
    for (step = 0; step < d; step++) l += log(D - step)
    l -= n * log(D)
    if (l >= best - cut) { lo = D; hi = D }
    while (D < Dmax) {
        l += log(D + 1) - log(D + 1 - d) - n * (log(D + 1) - log(D))
        D++
        if (lo == "" && l >= best - cut) lo = D
        if (l >= best - cut) hi = D
        else if (D > bestD) break
    }
    EST["occupancy"] = bestD; LO["occupancy"] = lo
    HI["occupancy"] = (D >= Dmax) ? "inf" : hi
}

# Coins still to find before the sample covers a fraction g of the mint's output
# (coverage extrapolation of Chao and Jost 2012).  "" when it cannot be judged.
function coins_for_coverage(n, f1, f2, g,    A, m) {
    if (f1 == 0) return 0
    if (1 - f1 / n >= g) return 0
    A = (n - 1) * f1 / ((n - 1) * f1 + 2 * f2)
    if (A >= 1 || A <= 0) return ""
    m = log((1 - g) * n / f1) / log(A) - 1
    return (m < 0) ? 0 : ceil(m)
}

function est_names(arr) { return split("carter coverage chao1 ace occupancy", arr, " ") }
