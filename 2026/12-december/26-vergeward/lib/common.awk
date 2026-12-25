# common.awk - errors, number checks, special functions, random numbers, sorting.
# Shared by every Vergeward module. Written for POSIX awk (tested with mawk 1.3.4).

function die(msg) {
    printf "vergeward: error: %s\n", msg > "/dev/stderr"
    VW_FAILED = 1
    exit 2
}

function warn(msg) { printf "vergeward: warning: %s\n", msg > "/dev/stderr" }

# A plain decimal or scientific number, at most 32 characters. No hex, no inf, no nan.
function isnum(s) {
    if (length(s) == 0 || length(s) > 32) return 0
    return (s ~ /^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][-+]?[0-9]+)?$/)
}

# Parse a number and check it lies in [lo, hi]; `what` names it in the error.
function num_in(s, lo, hi, what,    v) {
    if (!isnum(s)) die(what " is not a number: '" substr(s, 1, 40) "'")
    v = s + 0
    if (v < lo || v > hi) die(what " = " s " is outside [" lo ", " hi "]")
    return v
}

function int_in(s, lo, hi, what,    v) {
    v = num_in(s, lo, hi, what)
    if (v != int(v)) die(what " must be a whole number, got " s)
    return v
}

function abs(x) { return x < 0 ? -x : x }
function max(a, b) { return a > b ? a : b }
function min(a, b) { return a < b ? a : b }
function clamp(x, lo, hi) { return x < lo ? lo : (x > hi ? hi : x) }
function PI_() { return 3.141592653589793 }
function log1p_(x) { return (abs(x) < 1e-5) ? x - x * x / 2 + x * x * x / 3 : log(1 + x) }
function expm1_(x) { return (abs(x) < 1e-5) ? x + x * x / 2 + x * x * x / 6 : exp(x) - 1 }
# exp that never overflows awk doubles
function sexp(x) { return x > 700 ? exp(700) : (x < -745 ? 0 : exp(x)) }

# log Gamma: shift x up to at least 12 by the recurrence, then Stirling's series to x^-9
# (truncation error below 1e-14 there). Reflection for x < 0.5.
function lgamma(x,    sh, z, z2) {
    if (x < 0.5) return log(PI_() / abs(sin(PI_() * x))) - lgamma(1 - x)
    sh = 0
    while (x < 12) { sh += log(x); x += 1 }
    z = 1 / x; z2 = z * z
    return (x - 0.5) * log(x) - x + 0.9189385332046728 + z * (1 / 12 - z2 * (1 / 360 - z2 * (1 / 1260 - z2 * (1 / 1680 - z2 / 1188)))) - sh
}

# Regularised lower incomplete gamma P(a, x) (Numerical Recipes 6.2: series / continued fraction).
function gammp(a, x,    gln, ap, sum, del, n, b, c, d, h, an, i) {
    if (x <= 0) return 0
    gln = lgamma(a)
    if (x < a + 1) {
        ap = a; sum = 1 / a; del = sum
        for (n = 1; n <= 500; n++) {
            ap += 1; del *= x / ap; sum += del
            if (abs(del) < abs(sum) * 1e-14) break
        }
        return sum * sexp(-x + a * log(x) - gln)
    }
    b = x + 1 - a; c = 1e300; d = 1 / b; h = d
    for (i = 1; i <= 500; i++) {
        an = -i * (i - a); b += 2
        d = an * d + b; if (abs(d) < 1e-300) d = 1e-300
        c = b + an / c; if (abs(c) < 1e-300) c = 1e-300
        d = 1 / d; del = d * c; h *= del
        if (abs(del - 1) < 1e-14) break
    }
    return 1 - sexp(-x + a * log(x) - gln) * h
}

# Weibull with shape k and scale s.
function wsurv(t, k, s) { return t <= 0 ? 1 : sexp(-((t / s) ^ k)) }
# Integral of the survival curve from 0 to x: s * Gamma(1+1/k) * P(1/k, (x/s)^k).
function wsurvint(x, k, s) {
    if (x <= 0) return 0
    return s * exp(lgamma(1 + 1 / k)) * gammp(1 / k, (x / s) ^ k)
}

function logistic(z) { return z >= 0 ? 1 / (1 + exp(-z)) : exp(z) / (1 + exp(z)) }

# ---------- random numbers ----------
# awk's own rand() cannot be relied on: mawk may ignore srand() and seed from the system, so the
# same seed would not give the same answer. This is L'Ecuyer's (1988) combined multiplicative
# congruential generator (period about 2.3e18). Every product stays below 2^47, so ordinary
# double-precision arithmetic computes it exactly.
function useed(s) {
    s = int(abs(s)) % 2147483562
    RG1 = s + 1; RG2 = (s * 7 + 12345) % 2147483398 + 1
    RN_HAVE = 0
    urand(); urand()
}
function urand(    z) {
    if (!RG1) useed(7)
    RG1 = (40014 * RG1) % 2147483563
    RG2 = (40692 * RG2) % 2147483399
    z = RG1 - RG2
    if (z < 1) z += 2147483562
    return z / 2147483563
}
function runif() { return urand() }
function rnorm(    u, v) {
    if (RN_HAVE) { RN_HAVE = 0; return RN_NEXT }
    do { u = urand() } while (u <= 1e-300)
    v = urand()
    RN_NEXT = sqrt(-2 * log(u)) * sin(2 * PI_() * v); RN_HAVE = 1
    return sqrt(-2 * log(u)) * cos(2 * PI_() * v)
}
function rexp(rate,    u) { do { u = urand() } while (u <= 1e-300); return -log(u) / rate }
function rweib(k, s,    u) { do { u = urand() } while (u <= 1e-300); return s * (-log(u)) ^ (1 / k) }
# Poisson: inversion for small means, normal approximation with continuity for large ones.
function rpois(mu,    L, k, p) {
    if (mu <= 0) return 0
    if (mu > 60) { k = int(mu + sqrt(mu) * rnorm() + 0.5); return k < 0 ? 0 : k }
    L = exp(-mu); k = 0; p = urand()
    while (p > L) { k++; p *= urand() }
    return k
}
function rbern(p) { return urand() < p ? 1 : 0 }

# Standard normal quantile (Acklam's rational approximation, |error| < 1.2e-9).
function qnorm(p,    q, r, a1, a2, a3, a4, a5, a6, b1, b2, b3, b4, b5, c1, c2, c3, c4, c5, c6, d1, d2, d3, d4) {
    if (p <= 0) return -1e10
    if (p >= 1) return 1e10
    a1 = -39.69683028665376; a2 = 220.9460984245205; a3 = -275.9285104469687
    a4 = 138.3577518672690; a5 = -30.66479806614716; a6 = 2.506628277459239
    b1 = -54.47609879822406; b2 = 161.5858368580409; b3 = -155.6989798598866
    b4 = 66.80131188771972; b5 = -13.28068155288572
    c1 = -7.784894002430293e-3; c2 = -0.3223964580411365; c3 = -2.400758277161838
    c4 = -2.549732539343734; c5 = 4.374664141464968; c6 = 2.938163982698783
    d1 = 7.784695709041462e-3; d2 = 0.3224671290700398; d3 = 2.445134137142996; d4 = 3.754408661907416
    if (p < 0.02425) {
        q = sqrt(-2 * log(p))
        return (((((c1*q+c2)*q+c3)*q+c4)*q+c5)*q+c6) / ((((d1*q+d2)*q+d3)*q+d4)*q+1)
    }
    if (p > 1 - 0.02425) {
        q = sqrt(-2 * log(1 - p))
        return -(((((c1*q+c2)*q+c3)*q+c4)*q+c5)*q+c6) / ((((d1*q+d2)*q+d3)*q+d4)*q+1)
    }
    q = p - 0.5; r = q * q
    return (((((a1*r+a2)*r+a3)*r+a4)*r+a5)*r+a6)*q / (((((b1*r+b2)*r+b3)*r+b4)*r+b5)*r+1)
}

# ---------- sorting and quantiles ----------
# Sort a[1..n] ascending in place (heapsort: O(n log n), no recursion).
function hsort(a, n,    i, t, end) {
    for (i = int(n / 2); i >= 1; i--) hs_sift(a, i, n)
    for (end = n; end > 1; end--) { t = a[1]; a[1] = a[end]; a[end] = t; hs_sift(a, 1, end - 1) }
}
function hs_sift(a, i, n,    c, t) {
    while ((c = 2 * i) <= n) {
        if (c < n && a[c + 1] > a[c]) c++
        if (a[i] >= a[c]) return
        t = a[i]; a[i] = a[c]; a[c] = t; i = c
    }
}
# Quantile of an already sorted a[1..n] (linear interpolation, type 7).
function quant(a, n, p,    h, lo) {
    if (n <= 0) return 0
    h = (n - 1) * p + 1; lo = int(h)
    if (lo >= n) return a[n]
    return a[lo] + (h - lo) * (a[lo + 1] - a[lo])
}

function rep(ch, n,    s) { s = ""; while (n-- > 0) s = s ch; return s }
function fmt(x, d) { return sprintf("%." d "f", x) }
# Escape text for HTML.
function hesc(s) {
    gsub(/&/, "\\&amp;", s); gsub(/</, "\\&lt;", s); gsub(/>/, "\\&gt;", s)
    gsub(/"/, "\\&quot;", s); gsub(/'/, "\\&#39;", s)
    return s
}
