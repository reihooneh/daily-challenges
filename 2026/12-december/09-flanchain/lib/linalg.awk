# linalg.awk: the eigenvalue machinery behind spectral seriation.
#
#   fiedler()   Lanczos with full reorthogonalisation and restarts on a sparse graph Laplacian,
#               returning the second-smallest eigenpair (the Fiedler value and vector).  The small
#               tridiagonal problem is solved by Sturm-sequence bisection plus inverse iteration;
#               long chains are finished by inverse iteration with an envelope Cholesky factor.
#   jacobi()    cyclic Jacobi rotations for a small dense symmetric matrix: the reference method
#               the tests compare fiedler() against.
#
# Matrices are flat arrays, M[(i-1)*n + j]: awk turns a[i,j] into a string key, which is slow,
# while whole-number keys stay fast.
#
# Sparse graph (set up by the caller): nodes 1..G_N, G_DEG[i] = weighted degree,
# G_NBN[i] = neighbour count, G_NB[i,k] = k-th neighbour, G_W[i,k] = edge weight.

# Copies the graph into compressed rows (G_OFF, G_ADJ, G_WT): whole-number keys only, for speed.
function g_compile(n,    i, k, e) {
    e = 0
    for (i = 1; i <= n; i++) {
        G_OFF[i] = e
        for (k = 1; k <= G_NBN[i]; k++) { e++; G_ADJ[e] = G_NB[i, k]; G_WT[e] = G_W[i, k] }
    }
    G_OFF[n + 1] = e
}

function lap_mul(n, x, y,    i, e, s, e1) {
    for (i = 1; i <= n; i++) {
        s = G_DEG[i] * x[i]; e1 = G_OFF[i + 1]
        for (e = G_OFF[i] + 1; e <= e1; e++) s -= G_WT[e] * x[G_ADJ[e]]
        y[i] = s
    }
}

# Dense Laplacian into flat L (reference solver and tests only).
function lap_dense(n, L,    i, j, k) {
    for (i = 1; i <= n * n; i++) L[i] = 0
    for (i = 1; i <= n; i++) {
        L[(i - 1) * n + i] = G_DEG[i]
        for (k = 1; k <= G_NBN[i]; k++) L[(i - 1) * n + G_NB[i, k]] -= G_W[i, k]
    }
}

# Cyclic Jacobi eigen-decomposition of the symmetric flat matrix A (destroyed).
# On return ev[1..n] ascending and V[(i-1)*n + k] = i-th entry of the k-th unit eigenvector.
function jacobi(n, A, ev, V,    i, j, k, p, q, sweep, off, fro, th, t, c, s, app, aqq, apq, akp, akq, ord, key, W, ip, iq) {
    fro = 0
    for (i = 1; i <= n; i++) for (j = 1; j <= n; j++) { W[(i - 1) * n + j] = (i == j); fro += A[(i - 1) * n + j] ^ 2 }
    for (sweep = 1; sweep <= 100; sweep++) {
        off = 0
        for (p = 1; p < n; p++) for (q = p + 1; q <= n; q++) off += A[(p - 1) * n + q] ^ 2
        if (off <= 1e-26 * (fro + 1e-300)) break
        for (p = 1; p < n; p++) for (q = p + 1; q <= n; q++) {
            apq = A[(p - 1) * n + q]
            if (apq == 0) continue
            app = A[(p - 1) * n + p]; aqq = A[(q - 1) * n + q]
            th = (aqq - app) / (2 * apq)
            if (abs(th) > 1e150) t = 1 / (2 * th)
            else t = (th >= 0 ? 1 : -1) / (abs(th) + sqrt(th * th + 1))
            c = 1 / sqrt(t * t + 1); s = t * c
            for (k = 1; k <= n; k++) {
                if (k == p || k == q) continue
                ip = (k - 1) * n + p; iq = (k - 1) * n + q
                akp = A[ip]; akq = A[iq]
                A[ip] = A[(p - 1) * n + k] = c * akp - s * akq
                A[iq] = A[(q - 1) * n + k] = s * akp + c * akq
            }
            A[(p - 1) * n + p] = app - t * apq; A[(q - 1) * n + q] = aqq + t * apq
            A[(p - 1) * n + q] = A[(q - 1) * n + p] = 0
            for (k = 1; k <= n; k++) {
                ip = (k - 1) * n + p; iq = (k - 1) * n + q
                akp = W[ip]; akq = W[iq]
                W[ip] = c * akp - s * akq; W[iq] = s * akp + c * akq
            }
        }
    }
    JACOBI_SWEEPS = sweep
    for (i = 1; i <= n; i++) { ord[i] = i; key[i] = A[(i - 1) * n + i] }
    sort_idx(n, ord, key)
    for (k = 1; k <= n; k++) { ev[k] = key[ord[k]]; for (i = 1; i <= n; i++) V[(i - 1) * n + k] = W[(i - 1) * n + ord[k]] }
}

# Envelope (profile) Cholesky of A = L + delta*I with the nodes renumbered in the order of the
# vector y (George and Liu 1981).  Sorting by an approximate Fiedler vector makes a die-link chain
# nearly banded, so the factor stays small.  Returns 0 if the envelope would be too large.
function env_factor(n, y, delta,    i, k, j, e, ord, key, fi, s, kk, size, a, ii) {
    for (i = 1; i <= n; i++) { ord[i] = i; key[i] = y[i] }
    sort_idx(n, ord, key)
    for (i = 1; i <= n; i++) { EV_NEW[ord[i]] = i; EV_OLD[i] = ord[i] }
    size = 0
    for (i = 1; i <= n; i++) {
        fi = i; j = EV_OLD[i]
        for (e = G_OFF[j] + 1; e <= G_OFF[j + 1]; e++) if (EV_NEW[G_ADJ[e]] < fi) fi = EV_NEW[G_ADJ[e]]
        EV_F[i] = fi; EV_S[i] = size - fi + 1; size += i - fi + 1
    }
    if (size > 400000) return 0
    for (k = 1; k <= size; k++) EV_L[k] = 0
    for (i = 1; i <= n; i++) {
        j = EV_OLD[i]
        EV_L[EV_S[i] + i] = G_DEG[j] + delta
        for (e = G_OFF[j] + 1; e <= G_OFF[j + 1]; e++) { k = EV_NEW[G_ADJ[e]]; if (k < i) EV_L[EV_S[i] + k] -= G_WT[e] }
    }
    for (i = 1; i <= n; i++) {
        for (j = EV_F[i]; j <= i; j++) {
            s = EV_L[EV_S[i] + j]
            kk = (EV_F[i] > EV_F[j]) ? EV_F[i] : EV_F[j]
            for (k = kk; k < j; k++) s -= EV_L[EV_S[i] + k] * EV_L[EV_S[j] + k]
            if (j < i) EV_L[EV_S[i] + j] = s / EV_L[EV_S[j] + j]
            else { if (s <= 0) return 0; EV_L[EV_S[i] + i] = sqrt(s) }
        }
    }
    return 1
}

# x = (L + delta I)^-1 b using the envelope factor (forward then back substitution).
function env_solve(n, b, x,    i, k, s, z) {
    for (i = 1; i <= n; i++) {
        s = b[EV_OLD[i]]
        for (k = EV_F[i]; k < i; k++) s -= EV_L[EV_S[i] + k] * z[k]
        z[i] = s / EV_L[EV_S[i] + i]
    }
    for (i = n; i >= 1; i--) {
        z[i] = z[i] / EV_L[EV_S[i] + i]
        for (k = EV_F[i]; k < i; k++) z[k] -= EV_L[EV_S[i] + k] * z[i]
    }
    for (i = 1; i <= n; i++) x[EV_OLD[i]] = z[i]
}

function vnorm(n, x,    i, s) { s = 0; for (i = 1; i <= n; i++) s += x[i] * x[i]; return sqrt(s) }

# Number of eigenvalues below x of the symmetric tridiagonal (a[1..k] diagonal, b[1..k-1] off).
function sturm(k, a, b, x,    i, q, cnt) {
    cnt = 0; q = a[1] - x
    if (q < 0) cnt++
    for (i = 2; i <= k; i++) {
        if (q == 0) q = 1e-300
        q = a[i] - x - b[i - 1] * b[i - 1] / q
        if (q < 0) cnt++
    }
    return cnt
}

# Smallest eigenpair of the tridiagonal: bisection on the Sturm count, then inverse iteration.
function tri_smallest(k, a, b, s,    lo, hi, i, r, mid, it, sh, d, u, z, piv, nrm, scale) {
    lo = 1e300; hi = -1e300
    for (i = 1; i <= k; i++) {
        r = (i > 1 ? abs(b[i - 1]) : 0) + (i < k ? abs(b[i]) : 0)
        if (a[i] - r < lo) lo = a[i] - r
        if (a[i] + r > hi) hi = a[i] + r
    }
    scale = max(abs(lo), abs(hi)) + 1e-300
    for (it = 0; it < 300 && hi - lo > 1e-15 * scale; it++) {
        mid = (lo + hi) / 2
        if (sturm(k, a, b, mid) >= 1) hi = mid; else lo = mid
    }
    mid = (lo + hi) / 2
    if (k == 1) { s[1] = 1; return mid }
    sh = mid - 1e-13 * scale
    for (i = 1; i <= k; i++) z[i] = 1 + 0.001 * i
    for (it = 1; it <= 4; it++) {
        # (T - sh I) x = z by elimination; the near-singular shift is what makes this converge
        d[1] = a[1] - sh; u[1] = z[1]
        for (i = 2; i <= k; i++) {
            piv = (d[i - 1] == 0) ? 1e-300 : d[i - 1]
            d[i] = a[i] - sh - b[i - 1] * b[i - 1] / piv
            u[i] = z[i] - b[i - 1] * u[i - 1] / piv
        }
        if (d[k] == 0) d[k] = 1e-300
        z[k] = u[k] / d[k]
        for (i = k - 1; i >= 1; i--) { piv = (d[i] == 0) ? 1e-300 : d[i]; z[i] = (u[i] - b[i] * z[i + 1]) / piv }
        nrm = vnorm(k, z); for (i = 1; i <= k; i++) z[i] /= nrm
    }
    for (i = 1; i <= k; i++) s[i] = z[i]
    return mid
}

# Second-smallest eigenpair of the Laplacian of a CONNECTED graph.  Returns lambda_2 and fills vec[].
# The Krylov space is kept orthogonal to the all-ones vector (the lambda = 0 eigenvector), so the
# smallest Ritz value converges to lambda_2.  FIEDLER_RES is the final residual |L y - theta y|.
function fiedler(n, vec, seed,    m, j, i, k, restart, Q, al, be, w, x, dot, s, theta, y, r, nrm, mean, tol, kk, saved, base) {
    if (n == 1) { vec[1] = 0; FIEDLER_RES = 0; return 0 }
    g_compile(n)
    saved = RNG_X
    rng_seed(seed)
    for (i = 1; i <= n; i++) y[i] = rng() - 0.5 + 0.01 * i / n
    RNG_X = saved
    tol = 1e-10
    for (restart = 1; restart <= 2; restart++) {
        m = n - 1; if (m > 160) m = 100
        mean = 0; for (i = 1; i <= n; i++) mean += y[i]; mean /= n
        for (i = 1; i <= n; i++) y[i] -= mean
        nrm = vnorm(n, y); if (nrm == 0) { for (i = 1; i <= n; i++) y[i] = (i == 1) - 1 / n; nrm = vnorm(n, y) }
        for (i = 1; i <= n; i++) Q[i] = y[i] / nrm
        kk = m
        for (j = 1; j <= m; j++) {
            base = (j - 1) * n
            for (i = 1; i <= n; i++) x[i] = Q[base + i]
            lap_mul(n, x, w)
            al[j] = 0; for (i = 1; i <= n; i++) al[j] += x[i] * w[i]
            # Full reorthogonalisation, done twice ("twice is enough", Parlett), against the ones
            # vector and every Lanczos vector so far.
            for (r = 1; r <= 2; r++) {
                mean = 0; for (i = 1; i <= n; i++) mean += w[i]; mean /= n
                for (i = 1; i <= n; i++) w[i] -= mean
                for (k = 1; k <= j; k++) {
                    base = (k - 1) * n
                    dot = 0; for (i = 1; i <= n; i++) dot += Q[base + i] * w[i]
                    for (i = 1; i <= n; i++) w[i] -= dot * Q[base + i]
                }
            }
            be[j] = vnorm(n, w)
            if (j == m || be[j] < 1e-12) { kk = j; break }
            base = j * n
            for (i = 1; i <= n; i++) Q[base + i] = w[i] / be[j]
        }
        theta = tri_smallest(kk, al, be, s)
        for (i = 1; i <= n; i++) y[i] = 0
        for (k = 1; k <= kk; k++) { base = (k - 1) * n; for (i = 1; i <= n; i++) y[i] += s[k] * Q[base + i] }
        nrm = vnorm(n, y); for (i = 1; i <= n; i++) y[i] /= nrm
        lap_mul(n, y, w)
        r = 0; for (i = 1; i <= n; i++) r += (w[i] - theta * y[i]) ^ 2
        r = sqrt(r)
        FIEDLER_RES = r; FIEDLER_RESTARTS = restart
        # When the Krylov space reaches the full dimension n-1 the answer is exact.
        if (r <= tol * (1 + abs(theta)) || kk == n - 1) break
    }
    # Long path-like chains have a tiny, crowded lambda_2 that restarted Lanczos approaches slowly.
    # Finish those with inverse iteration: x = (L + delta I)^-1 y by envelope Cholesky, project out
    # the ones vector, normalise, repeat.  Each step shrinks the error by about lambda_2 / lambda_3.
    if (r > tol * (1 + abs(theta)) && env_factor(n, y, 1e-10 * (1 + theta))) {
        for (k = 1; k <= 40 && r > tol * (1 + abs(theta)); k++) {
            env_solve(n, y, x)
            mean = 0; for (i = 1; i <= n; i++) mean += x[i]; mean /= n
            for (i = 1; i <= n; i++) x[i] -= mean
            nrm = vnorm(n, x); for (i = 1; i <= n; i++) y[i] = x[i] / nrm
            lap_mul(n, y, w)
            theta = 0; for (i = 1; i <= n; i++) theta += y[i] * w[i]
            r = 0; for (i = 1; i <= n; i++) r += (w[i] - theta * y[i]) ^ 2
            r = sqrt(r)
            FIEDLER_RES = r; FIEDLER_INV = k
        }
    }
    # Fix the sign so the result is reproducible: the first clearly non-zero entry is negative.
    for (i = 1; i <= n; i++) if (abs(y[i]) > 1e-9) { if (y[i] > 0) for (k = 1; k <= n; k++) y[k] = -y[k]; break }
    for (i = 1; i <= n; i++) vec[i] = y[i]
    return theta
}
