# linalg.awk - small dense algebra and the "arrowhead" sparse Cholesky used by the GMRF.
#
# The kill-rate model's posterior precision is tridiagonal in the n road cells (a first-order
# random walk) plus p dense rows and columns for the regression coefficients:
#
#     [ T   B ]      T: n x n tridiagonal (TD diagonal, TO[i] = T[i,i+1])
#     [ B'  C ]      B: n x p (TB[i,j]),  C: p x p (TC[j,k])
#
# Its Cholesky factor keeps the same shape (Rue and Held 2005, ch. 2): a lower bidiagonal block
# (LD, LO) and p dense bottom rows (LB[j,i], LC[j,k]). Factor, solve, sample and log-determinant
# all cost O(n p^2).

# ----- dense helpers (m <= 10) -----
# Solve A x = b for dense A[i,j] (copied), with partial pivoting. Returns 0 if singular.
function dsolve(A, b, x, m,    M, r, i, j, k, piv, t, f) {
    for (i = 1; i <= m; i++) { for (j = 1; j <= m; j++) M[i, j] = A[i, j]; r[i] = b[i] }
    for (k = 1; k <= m; k++) {
        piv = k
        for (i = k + 1; i <= m; i++) if (abs(M[i, k]) > abs(M[piv, k])) piv = i
        if (abs(M[piv, k]) < 1e-300) return 0
        if (piv != k) {
            for (j = 1; j <= m; j++) { t = M[k, j]; M[k, j] = M[piv, j]; M[piv, j] = t }
            t = r[k]; r[k] = r[piv]; r[piv] = t
        }
        for (i = k + 1; i <= m; i++) {
            f = M[i, k] / M[k, k]
            for (j = k; j <= m; j++) M[i, j] -= f * M[k, j]
            r[i] -= f * r[k]
        }
    }
    for (i = m; i >= 1; i--) {
        t = r[i]
        for (j = i + 1; j <= m; j++) t -= M[i, j] * x[j]
        x[i] = t / M[i, i]
    }
    return 1
}

# Inverse of dense A into Ainv. Returns 0 if singular.
function dinv(A, Ainv, m,    e, x, i, j) {
    for (j = 1; j <= m; j++) {
        for (i = 1; i <= m; i++) e[i] = (i == j)
        if (!dsolve(A, e, x, m)) return 0
        for (i = 1; i <= m; i++) Ainv[i, j] = x[i]
    }
    return 1
}

# Dense Cholesky A = L L' (lower). Returns 0 if A is not positive definite.
function dchol(A, L, m,    i, j, k, s) {
    for (j = 1; j <= m; j++) {
        s = A[j, j]
        for (k = 1; k < j; k++) s -= L[j, k] * L[j, k]
        if (s <= 0) return 0
        L[j, j] = sqrt(s)
        for (i = j + 1; i <= m; i++) {
            s = A[i, j]
            for (k = 1; k < j; k++) s -= L[i, k] * L[j, k]
            L[i, j] = s / L[j, j]
        }
        for (i = 1; i < j; i++) L[i, j] = 0
    }
    return 1
}

# ----- arrowhead Cholesky -----
# Inputs: TD[1..n], TO[1..n-1], TB[i,j], TC[j,k]. Output: LD, LO, LB, LC; returns 0 if not PD.
function achol(n, p, TD, TO, TB, TC, LD, LO, LB, LC,    i, j, k, l, d, s, S) {
    for (i = 1; i <= n; i++) {
        d = TD[i] - (i > 1 ? LO[i - 1] * LO[i - 1] : 0)
        if (d <= 0) return 0
        LD[i] = sqrt(d)
        if (i < n) LO[i] = TO[i] / LD[i]
        for (j = 1; j <= p; j++)
            LB[j, i] = (TB[i, j] - (i > 1 ? LB[j, i - 1] * LO[i - 1] : 0)) / LD[i]
    }
    for (j = 1; j <= p; j++) for (k = 1; k <= p; k++) {
        s = TC[j, k]
        for (i = 1; i <= n; i++) s -= LB[j, i] * LB[k, i]
        S[j, k] = s
    }
    if (!dchol(S, LC, p)) return 0
    return 1
}

# Solve L z = b (forward), b and z of length n + p.
function afwd(n, p, LD, LO, LB, LC, b, z,    i, j, k, s) {
    for (i = 1; i <= n; i++) z[i] = (b[i] - (i > 1 ? LO[i - 1] * z[i - 1] : 0)) / LD[i]
    for (j = 1; j <= p; j++) {
        s = b[n + j]
        for (i = 1; i <= n; i++) s -= LB[j, i] * z[i]
        for (k = 1; k < j; k++) s -= LC[j, k] * z[n + k]
        z[n + j] = s / LC[j, j]
    }
}

# Solve L' x = z (backward).
function abwd(n, p, LD, LO, LB, LC, z, x,    i, j, k, s) {
    for (j = p; j >= 1; j--) {
        s = z[n + j]
        for (k = j + 1; k <= p; k++) s -= LC[k, j] * x[n + k]
        x[n + j] = s / LC[j, j]
    }
    for (i = n; i >= 1; i--) {
        s = z[i] - (i < n ? LO[i] * x[i + 1] : 0)
        for (j = 1; j <= p; j++) s -= LB[j, i] * x[n + j]
        x[i] = s / LD[i]
    }
}

function asolve(n, p, LD, LO, LB, LC, b, x,    z) { afwd(n, p, LD, LO, LB, LC, b, z); abwd(n, p, LD, LO, LB, LC, z, x) }

function alogdet(n, p, LD, LC,    i, s) {
    s = 0
    for (i = 1; i <= n; i++) s += log(LD[i])
    for (i = 1; i <= p; i++) s += log(LC[i, i])
    return 2 * s
}
