# cmd_eig.awk: checks the Lanczos Fiedler solver against cyclic Jacobi on random connected graphs,
# and against the exact Fiedler pair of a path graph: lambda_2 = 2 - 2 cos(pi/n),
# v_i proportional to cos(pi (i - 1/2) / n).  Variables: n, reps, seed; lanczos_only=1 checks only
# the path graph (used for chains too long for the dense reference).

BEGIN {
    rng_seed(seed)
    if (lanczos_only) {
        # timing aid: the Lanczos solver alone on a path graph (its hardest, slowest-converging case)
        for (i = 1; i < n; i++) add_edge(i, i + 1, 1)
        lam = fiedler(n, v, seed)
        exact = 2 - 2 * cos(3.141592653589793 / n)
        printf "path graph n=%d (Lanczos + envelope inverse iteration only)  lambda=%.10e exact=%.10e  residual=%.1e\n", n, lam, exact, FIEDLER_RES
        ok = abs(lam - exact) <= 1e-8 * exact
        print (ok ? "PASS" : "FAIL")
        exit ok ? 0 : 1
    }
    worst_l = 0; worst_v = 0; worst_r = 0
    for (rp = 1; rp <= reps; rp++) {
        random_graph(n)
        lam = fiedler(n, v, seed + rp)
        res = FIEDLER_RES
        lap_dense(n, L); jacobi(n, L, ev, V)
        dl = abs(lam - ev[2]) / (1 + ev[2])
        dot = 0; for (i = 1; i <= n; i++) dot += v[i] * V[(i - 1) * n + 2]
        dv = 1 - abs(dot)
        # an exactly repeated lambda_2 has no unique vector; only the value is compared then
        if (ev[3] - ev[2] < 1e-6) dv = 0
        if (dl > worst_l) worst_l = dl
        if (dv > worst_v) worst_v = dv
        if (res > worst_r) worst_r = res
    }
    printf "random graphs: n=%d reps=%d  max |dlambda|/(1+lambda)=%.2e  max 1-|<v,v_ref>|=%.2e  max residual=%.2e\n", n, reps, worst_l, worst_v, worst_r
    # path graph
    for (i = 1; i <= n; i++) { G_NBN[i] = 0; G_DEG[i] = 0 }
    for (i = 1; i < n; i++) { add_edge(i, i + 1, 1) }
    lam = fiedler(n, v, seed)
    exact = 2 - 2 * cos(3.141592653589793 / n)
    nrm = 0; for (i = 1; i <= n; i++) { w[i] = cos(3.141592653589793 * (i - 0.5) / n); nrm += w[i] * w[i] }
    dot = 0; for (i = 1; i <= n; i++) dot += v[i] * w[i] / sqrt(nrm)
    printf "path graph: n=%d  lambda=%.12f exact=%.12f  |error|=%.2e  1-|<v,exact>|=%.2e\n", n, lam, exact, abs(lam - exact), 1 - abs(dot)
    ok = (worst_l < 1e-7 && worst_v < 1e-5 && abs(lam - exact) < 1e-9 && 1 - abs(dot) < 1e-6)
    print (ok ? "PASS" : "FAIL")
    exit ok ? 0 : 1
}

function add_edge(a, b, w) {
    G_NB[a, ++G_NBN[a]] = b; G_W[a, G_NBN[a]] = w; G_DEG[a] += w
    G_NB[b, ++G_NBN[b]] = a; G_W[b, G_NBN[b]] = w; G_DEG[b] += w
}

# a random spanning tree (always connected) plus extra random edges with weights 1-3
function random_graph(n,    i, j, k, e, key, has) {
    split("", G_NB); split("", G_W)
    for (i = 1; i <= n; i++) { G_NBN[i] = 0; G_DEG[i] = 0 }
    for (i = 2; i <= n; i++) { j = rint(i - 1); add_edge(i, j, rint(3)); has[i, j] = has[j, i] = 1 }
    e = int(n / 2)
    for (k = 1; k <= e; k++) {
        i = rint(n); j = rint(n)
        if (i == j || ((i SUBSEP j) in has)) continue
        has[i, j] = has[j, i] = 1
        add_edge(i, j, rint(3))
    }
}
