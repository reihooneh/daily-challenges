/* Unit tests: parser hardening, the assignment solver against brute force,
 * the sampler against exact enumeration, metrics against geometry worked
 * by hand, speed formulas, the PNG encoder against an independent
 * decoder, and recovery of simulated trackways. */
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "../src/untrample.h"

static int fails = 0, checks = 0;
#define CHECK(cond, ...)                                                   \
    do {                                                                   \
        checks++;                                                          \
        if (!(cond)) {                                                     \
            fails++;                                                       \
            printf("FAIL %s:%d: ", __FILE__, __LINE__);                    \
            printf(__VA_ARGS__);                                           \
            printf("\n");                                                  \
        }                                                                  \
    } while (0)

static int parse(const char *txt, Site *s, char *err) {
    return site_parse(txt, strlen(txt), s, err, 256);
}

static void test_parser(void) {
    Site s;
    char err[256];
    const char *ok = "# comment\nid,x,y,length,width,heading,side\n"
                     "p1, 0, 0, 0.3, 0.2, 10, L\np2,0.1,1,0.3,,370,r\np3,0,2,0.3,,,?\n";
    CHECK(parse(ok, &s, err) == 0, "valid file rejected: %s", err);
    CHECK(s.n == 3, "n = %d", s.n);
    CHECK(s.p[0].side == SIDE_LEFT && s.p[1].side == SIDE_RIGHT && s.p[2].side == SIDE_UNKNOWN, "sides");
    CHECK(fabs(s.p[1].heading - 10 * M_PI / 180) < 1e-9, "heading 370 wraps to 10 deg");
    CHECK(!s.p[2].has_heading && s.p[0].has_heading, "blank heading");
    site_free(&s);

    const char *bad[] = {
        "",                                                  /* empty */
        "x,y,length\n1,2,0.3\n",                             /* no id column */
        "id,x,y,length\n",                                   /* no prints */
        "id,x,y,length\na,0,0,0.3\na,1,1,0.3\n",             /* duplicate id */
        "id,x,y,length\na,nan,0,0.3\n",                      /* NaN */
        "id,x,y,length\na,inf,0,0.3\n",                      /* infinity */
        "id,x,y,length\na,1e9,0,0.3\n",                      /* out of range */
        "id,x,y,length\na,0,0,0\n",                          /* zero length */
        "id,x,y,length\na,0,0,5\n",                          /* huge length */
        "id,x,y,length\na,0,0,0.3,9\n",                      /* extra field */
        "id,x,y,length\na;rm -rf,0,0,0.3\n",                 /* hostile id */
        "id,x,y,length\n../etc,0,0,0.3\n",                   /* path-like id */
        "id,x,y,length\na,0x10,0,0.3\n",                     /* hex float */
        "id,x,y,length,side\na,0,0,0.3,left\n",              /* bad side */
        "id,id,x,y,length\na,a,0,0,0.3\n",                   /* repeated column */
        "id,x,y,length,track\na,0,0,0.3,2.5\n",              /* fractional track */
        "id,x,y,length\n,0,0,0.3\n",                         /* empty id */
        "id,x,y,length\na,1 2,0,0.3\n",                      /* junk after number */
    };
    for (size_t k = 0; k < sizeof bad / sizeof bad[0]; k++) {
        int rc = parse(bad[k], &s, err);
        CHECK(rc != 0, "bad input %zu accepted", k);
        if (rc == 0) site_free(&s);
    }
    /* hex floats are rejected only if out of form; "0x10" parses to 16 with strtod,
       which is in range, so check the case above was handled consistently */

    /* a NUL byte inside the buffer */
    const char nul[] = "id,x,y,length\na,0,0,0.3\0\nb,1,1,0.3\n";
    CHECK(site_parse(nul, sizeof nul - 1, &s, err, sizeof err) != 0, "NUL accepted");

    /* an over-long line */
    char *longl = malloc(4000);
    snprintf(longl, 4000, "%s", "id,x,y,length\na,0,0,0.3");
    memset(longl + strlen(longl), ' ', 2000);
    longl[strlen("id,x,y,length\na,0,0,0.3") + 2000] = 0;
    CHECK(parse(longl, &s, err) != 0, "long line accepted");
    free(longl);

    /* too many columns */
    CHECK(parse("id,x,y,length,a,b,c,d,e,f,g,h,i\n", &s, err) != 0, "13 columns accepted");

    /* too many prints */
    size_t cap = 64u * (UT_MAX_PRINTS + 5);
    char *many = malloc(cap);
    size_t len = (size_t)snprintf(many, cap, "id,x,y,length\n");
    for (int i = 0; i < UT_MAX_PRINTS + 1; i++)
        len += (size_t)snprintf(many + len, cap - len, "p%d,%d,0,0.3\n", i, i);
    CHECK(site_parse(many, len, &s, err, sizeof err) != 0, "too many prints accepted");
    CHECK(strstr(err, "more than") != NULL, "message: %s", err);
    free(many);
}

static void test_load(void) {
    Site s;
    char err[256];
    CHECK(site_load("/", &s, err, sizeof err) != 0, "directory accepted");
    CHECK(site_load("/nonexistent/x.csv", &s, err, sizeof err) != 0, "missing file accepted");
    const char *tmp = "tests/tmp_site.csv", *lnk = "tests/tmp_link.csv";
    FILE *f = fopen(tmp, "w");
    fputs("id,x,y,length\na,0,0,0.3\n", f);
    fclose(f);
    CHECK(site_load(tmp, &s, err, sizeof err) == 0, "regular file rejected: %s", err);
    site_free(&s);
    unlink(lnk);
    if (symlink(tmp, lnk) == 0) {
        CHECK(site_load(lnk, &s, err, sizeof err) != 0, "symlink followed");
        unlink(lnk);
    }
    f = fopen(tmp, "w");
    for (int i = 0; i < 70000; i++) fputs("################", f);
    fclose(f);
    CHECK(site_load(tmp, &s, err, sizeof err) != 0, "oversized file accepted");
    unlink(tmp);
}

/* Brute-force minimum assignment over all permutations. */
static double brute_assign(int n, const double *a, int *perm, int k, int *used, double acc) {
    if (k == n) return acc;
    double best = INFINITY;
    for (int j = 0; j < n; j++) {
        if (used[j]) continue;
        used[j] = 1;
        perm[k] = j;
        double v = brute_assign(n, a, perm, k + 1, used, acc + a[k * n + j]);
        if (v < best) best = v;
        used[j] = 0;
    }
    return best;
}

static void test_hungarian(void) {
    Rng r;
    rng_seed(&r, 42);
    for (int trial = 0; trial < 200; trial++) {
        int n = 1 + trial % 7;
        double a[49];
        for (int i = 0; i < n * n; i++) a[i] = trial % 3 ? floor(rng_unif(&r) * 10) - 5 : rng_norm(&r);
        int match[7], perm[7], used[7] = {0};
        CHECK(hungarian(n, a, match) == 0, "hungarian failed");
        double h = 0;
        int seen[7] = {0};
        for (int i = 0; i < n; i++) {
            h += a[i * n + match[i]];
            seen[match[i]]++;
        }
        for (int j = 0; j < n; j++) CHECK(seen[j] == 1, "not a permutation");
        double b = brute_assign(n, a, perm, 0, used, 0);
        CHECK(fabs(h - b) < 1e-9, "trial %d: hungarian %g brute %g", trial, h, b);
    }
}

static void test_cover_valid(void) {
    Site s;
    char err[256];
    CHECK(parse("id,x,y,length\na,0,0,0.3\nb,0,1,0.3\nc,0,2,0.3\n", &s, err) == 0, "%s", err);
    Params P = params_default();
    Graph g;
    Cover c;
    graph_build(&s, &P, &g);
    cover_alloc(&c, 3);
    CHECK(cover_valid(&g, &c), "empty cover invalid");
    c.succ[0] = 1; c.pred[1] = 0; c.succ[1] = 2; c.pred[2] = 1;
    CHECK(cover_valid(&g, &c), "chain invalid");
    c.succ[2] = 0; c.pred[0] = 2;
    CHECK(!cover_valid(&g, &c), "loop accepted");
    c.succ[2] = -1; c.pred[0] = -1; c.pred[2] = 0;
    CHECK(!cover_valid(&g, &c), "inconsistent pred accepted");
    cover_free(&c);
    graph_free(&g);
    site_free(&s);
}

static void test_exact_vs_mcmc(void) {
    Site s;
    char err[256];
    CHECK(site_load("examples/crossing.csv", &s, err, sizeof err) == 0, "%s", err);
    Params P = params_default();
    Graph g;
    graph_build(&s, &P, &g);
    double *marg = calloc((size_t)s.n * (UT_MAX_CAND + 1), sizeof(double));
    Cover best;
    cover_alloc(&best, s.n);
    double be;
    long nst;
    CHECK(exact_enumerate(&s, &P, &g, marg, &best, &be, &nst) == 0, "exact failed");
    CHECK(nst > 1000, "states %ld", nst);
    CHECK(cover_valid(&g, &best), "exact optimum invalid");
    RunOpts o = runopts_default();
    o.eb_rounds = 0;
    o.sweeps_sample *= 20;
    Result r;
    CHECK(assoc_run(&s, &P, &o, &r) == 0, "run failed");
    CHECK(fabs(r.map_energy - be) < 1e-9, "MCMC optimum %g, exact %g", r.map_energy, be);
    CHECK(cover_valid(&g, &r.map), "MAP invalid");
    double worst = 0;
    for (size_t x = 0; x < (size_t)s.n * (UT_MAX_CAND + 1); x++)
        worst = fmax(worst, fabs(marg[x] - r.marg[x]));
    CHECK(worst < 0.06, "largest marginal error %.3f", worst);
    /* each print's marginals sum to one */
    for (int i = 0; i < s.n; i++) {
        double sum = 0, sum2 = 0;
        for (int k = 0; k <= UT_MAX_CAND; k++) {
            sum += marg[(size_t)i * (UT_MAX_CAND + 1) + (size_t)k];
            sum2 += r.marg[(size_t)i * (UT_MAX_CAND + 1) + (size_t)k];
        }
        CHECK(fabs(sum - 1) < 1e-9 && fabs(sum2 - 1) < 1e-9, "marginals sum %g %g", sum, sum2);
    }
    /* the exact optimum is no worse than the assignment start */
    Cover c0;
    cover_alloc(&c0, s.n);
    assoc_initial(&s, &P, &g, &c0);
    CHECK(be <= cover_energy(&s, &P, &g, &c0) + 1e-9, "assignment beat exact");
    CHECK(exact_enumerate(&s, &P, &g, marg, &best, &be, &nst) == 0, "repeat");
    cover_free(&c0);
    result_free(&r);
    cover_free(&best);
    free(marg);
    graph_free(&g);
    site_free(&s);
}

static void test_energy_bookkeeping(void) {
    Site s;
    CHECK(site_simulate(&s, 5, 6, 0.03, 0.1, 99) == 0, "simulate");
    Params P = params_default();
    RunOpts o = runopts_default();
    o.eb_rounds = 0;
    Result r;
    CHECK(assoc_run(&s, &P, &o, &r) == 0, "run");
    Graph g;
    graph_build(&s, &P, &g);
    CHECK(cover_valid(&g, &r.map), "MAP invalid");
    CHECK(fabs(cover_energy(&s, &P, &g, &r.map) - r.map_energy) < 1e-6, "energy drift");
    CHECK(r.map_energy <= r.init_energy + 1e-9, "sampler lost the start");
    CHECK(r.nsnap == UT_MAX_SNAP, "snapshots %d", r.nsnap);
    /* same seed, same answer */
    Result r2;
    assoc_run(&s, &P, &o, &r2);
    CHECK(memcmp(r.map.succ, r2.map.succ, (size_t)s.n * sizeof(int)) == 0, "not deterministic");
    result_free(&r);
    result_free(&r2);
    graph_free(&g);
    site_free(&s);
}

static void test_recovery(void) {
    double f1 = 0;
    int nsite = 8, covered = 0, total = 0;
    for (int k = 0; k < nsite; k++) {
        Site s;
        site_simulate(&s, 2 + k % 4, 4, 0.02, 0.05, 500 + (uint64_t)k);
        Params P = params_default();
        RunOpts o = runopts_default();
        o.seed = (uint64_t)k + 1;
        Result r;
        assoc_run(&s, &P, &o, &r);
        double p, rc;
        pair_scores(&s, r.map.succ, &p, &rc);
        f1 += 2 * p * rc / (p + rc);
        Track *t = malloc((size_t)s.n * sizeof(Track));
        int nt = tracks_sorted(s.n, r.map.succ, r.map.pred, t, s.n);
        const Group *g = group_find("theropod-large");
        for (int q = 0; q < nt; q++) {
            if (t[q].m < 6) continue;
            int tt = s.p[t[q].idx[0]].truth;
            if (tt < 0) continue;
            Speed S = track_speed(&s, &r, &t[q], g, 0.02, 3);
            total++;
            covered += s.true_speed[tt] >= S.v_lo && s.true_speed[tt] <= S.v_hi;
        }
        free(t);
        result_free(&r);
        site_free(&s);
    }
    CHECK(f1 / nsite > 0.95, "mean F1 %.3f", f1 / nsite);
    CHECK(total > 10 && covered >= total * 85 / 100, "speed coverage %d/%d", covered, total);
}

static void test_metrics(void) {
    /* zigzag: pace 1.0 along y, prints 0.1 m either side of the midline */
    char buf[512];
    int len = snprintf(buf, sizeof buf, "id,x,y,length,heading\n");
    for (int k = 0; k < 7; k++)
        len += snprintf(buf + len, sizeof buf - (size_t)len, "p%d,%.3f,%d,0.25,0\n", k,
                        k % 2 ? 0.1 : -0.1, k);
    Site s;
    char err[256];
    CHECK(parse(buf, &s, err) == 0, "%s", err);
    Track t;
    t.m = 7;
    for (int k = 0; k < 7; k++) t.idx[k] = 6 - k; /* given backwards */
    Metrics M = track_metrics(&s, &t);
    CHECK(t.idx[0] == 0, "direction not fixed from headings");
    CHECK(fabs(M.pace - sqrt(1.04)) < 1e-9, "pace %g", M.pace);
    CHECK(fabs(M.stride - 2.0) < 1e-9, "stride %g", M.stride);
    double ang = 2 * atan(1.0 / 0.2) * 180 / M_PI; /* angle at a print */
    CHECK(fabs(M.angulation - ang) < 1e-6, "angulation %g vs %g", M.angulation, ang);
    CHECK(fabs(M.gauge - 0.2) < 1e-9, "gauge %g", M.gauge);
    CHECK(fabs(M.bearing - 0) < 1e-9 || fabs(M.bearing - 360) < 1e-9, "bearing %g", M.bearing);
    CHECK(fabs(M.sinuosity - 1) < 1e-9, "sinuosity %g", M.sinuosity);
    CHECK(M.gaps == 0, "gaps %d", M.gaps);
    /* drop print 3: the chain bridges one missing print */
    Track t2;
    t2.m = 6;
    int keep[6] = {0, 1, 2, 4, 5, 6};
    memcpy(t2.idx, keep, sizeof keep);
    M = track_metrics(&s, &t2);
    CHECK(M.gaps == 1, "gaps %d", M.gaps);
    CHECK(fabs(M.stride - 2.0) < 0.05, "stride across gap %g", M.stride);
    site_free(&s);
}

static void test_speed_formulas(void) {
    CHECK(fabs(alexander_speed(2.0, 1.0) - 0.25 * sqrt(9.81) * pow(2.0, 1.67)) < 1e-12, "alexander");
    CHECK(fabs(ruiz_torices_speed(2.0, 1.0) / alexander_speed(2.0, 1.0) - 0.904) < 1e-12, "ratio");
    for (int a = 0; a < 17; a++)
        for (int b = 0; b < 7; b++) {
            double v = 0.5 + 0.7 * a, h = 0.3 + 0.4 * b;
            CHECK(fabs(alexander_speed(stride_for_speed(v, h), h) - v) < 1e-9, "inverse at %g %g", v, h);
        }
    CHECK(group_find("theropod-large") && !group_find("t-rex; drop"), "group lookup");
}

static void test_angles_rng(void) {
    CHECK(fabs(wrap_angle(3 * M_PI) - M_PI) < 1e-12 || fabs(wrap_angle(3 * M_PI) + M_PI) < 1e-12, "wrap");
    CHECK(fabs(wrap_angle(-0.5)) - 0.5 < 1e-12, "wrap small");
    CHECK(wrap_angle(NAN) == 0, "wrap NaN");
    Rng a, b;
    rng_seed(&a, 5);
    rng_seed(&b, 5);
    double mean = 0, var = 0;
    for (int i = 0; i < 20000; i++) {
        CHECK(rng_next(&a) == rng_next(&b), "rng not deterministic");
        double x = rng_norm(&a);
        rng_norm(&b);
        mean += x;
        var += x * x;
    }
    mean /= 20000;
    var = var / 20000 - mean * mean;
    CHECK(fabs(mean) < 0.03 && fabs(var - 1) < 0.05, "normal mean %g var %g", mean, var);
    for (int i = 0; i < 1000; i++) {
        int k = rng_int(&a, 7);
        CHECK(k >= 0 && k < 7, "rng_int %d", k);
    }
}

/* ---- an independent inflater for fixed-Huffman zlib streams ---- */
typedef struct { const uint8_t *b; size_t n, pos; int bit; } BitR;
static int getbit(BitR *r) {
    if (r->pos >= r->n) return -1;
    int v = (r->b[r->pos] >> r->bit) & 1;
    if (++r->bit == 8) { r->bit = 0; r->pos++; }
    return v;
}
static int getbits(BitR *r, int n) {
    int v = 0;
    for (int i = 0; i < n; i++) {
        int b = getbit(r);
        if (b < 0) return -1;
        v |= b << i;
    }
    return v;
}
static int fixed_sym(BitR *r) {
    int code = 0;
    for (int i = 0; i < 7; i++) code = code << 1 | getbit(r);
    if (code <= 0x17) return 256 + code;
    code = code << 1 | getbit(r);
    if (code >= 0x30 && code <= 0xBF) return code - 0x30;
    if (code >= 0xC0 && code <= 0xC7) return 280 + code - 0xC0;
    code = code << 1 | getbit(r);
    return 144 + code - 0x190;
}
static long inflate_fixed(const uint8_t *z, size_t zn, uint8_t *out, size_t cap) {
    static const int lb[29] = {3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258};
    static const int le[29] = {0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0};
    static const int db[30] = {1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577};
    static const int de[30] = {0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13};
    if (zn < 6 || z[0] != 0x78 || ((z[0] << 8) | z[1]) % 31) return -1;
    BitR r = {z + 2, zn - 6, 0, 0};
    if (getbits(&r, 1) != 1 || getbits(&r, 2) != 1) return -1;
    size_t o = 0;
    for (;;) {
        int s = fixed_sym(&r);
        if (s < 0 || s > 285) return -1;
        if (s < 256) {
            if (o >= cap) return -1;
            out[o++] = (uint8_t)s;
        } else if (s == 256) {
            break;
        } else {
            int L = lb[s - 257] + getbits(&r, le[s - 257]);
            int dc = 0;
            for (int i = 0; i < 5; i++) dc = dc << 1 | getbit(&r);
            if (dc > 29) return -1;
            int D = db[dc] + getbits(&r, de[dc]);
            if ((size_t)D > o || o + (size_t)L > cap) return -1;
            for (int i = 0; i < L; i++, o++) out[o] = out[o - (size_t)D];
        }
    }
    uint32_t a = 1, b = 0;
    for (size_t i = 0; i < o; i++) { a = (a + out[i]) % 65521u; b = (b + a) % 65521u; }
    const uint8_t *t = z + zn - 4;
    uint32_t ad = (uint32_t)t[0] << 24 | (uint32_t)t[1] << 16 | (uint32_t)t[2] << 8 | t[3];
    return ad == ((b << 16) | a) ? (long)o : -2;
}

static void test_deflate(void) {
    CHECK(crc32_buf(0, (const uint8_t *)"123456789", 9) == 0xCBF43926u, "crc32 check value");
    Rng r;
    rng_seed(&r, 9);
    for (int trial = 0; trial < 30; trial++) {
        size_t n = 1 + (size_t)rng_int(&r, 50000);
        uint8_t *in = malloc(n), *back = malloc(n + 16), *z = NULL;
        int mode = trial % 3;
        for (size_t i = 0; i < n; i++)
            in[i] = mode == 0 ? (uint8_t)rng_next(&r)
                  : mode == 1 ? (uint8_t)((i / 97) % 3)
                              : (uint8_t)(rng_unif(&r) < 0.02 ? rng_next(&r) : (i % 301 < 150 ? 7 : 9));
        size_t zn = deflate_fixed(in, n, 301, &z);
        CHECK(zn > 0, "deflate failed");
        long got = inflate_fixed(z, zn, back, n + 16);
        CHECK(got == (long)n && memcmp(in, back, n) == 0, "round trip trial %d mode %d (%ld)", trial, mode, got);
        if (mode == 1) CHECK(zn < n / 10 + 64, "runs should compress: %zu -> %zu", n, zn);
        free(in);
        free(back);
        free(z);
    }
}

static void test_png(void) {
    Canvas c;
    CHECK(canvas_init(&c, 0, 10, 0) != 0, "zero width accepted");
    CHECK(canvas_init(&c, 5000, 10, 0) != 0, "huge canvas accepted");
    CHECK(canvas_init(&c, 64, 48, 0) == 0, "canvas");
    draw_line(&c, -1e9, -1e9, 1e9, 1e9, 3, 1, 0);   /* clipped, bounded */
    draw_line(&c, NAN, 0, 5, 5, 3, 1, 0);
    draw_ellipse(&c, 30, 20, 10, 4, 0.5, 2);
    draw_ellipse(&c, 30, 20, NAN, 4, 0.5, 2);
    draw_text(&c, 2, 2, "AB 12.5 M/S ~\x7f", 1, 1);
    draw_text(&c, -100, -100, "OFF", 9, 1);
    static const uint8_t pal[3][3] = {{0, 0, 0}, {255, 0, 0}, {0, 255, 0}};
    char err[256];
    CHECK(png_write(&c, pal, 3, "tests/out.txt", err, sizeof err) != 0, "non-png name accepted");
    unlink("tests/link.png");
    if (symlink("out_target.png", "tests/link.png") == 0) {
        CHECK(png_write(&c, pal, 3, "tests/link.png", err, sizeof err) != 0, "symlink followed");
        unlink("tests/link.png");
    }
    CHECK(png_write(&c, pal, 3, "tests/unit.png", err, sizeof err) == 0, "png write: %s", err);
    FILE *f = fopen("tests/unit.png", "rb");
    uint8_t sig[8] = {0};
    CHECK(f && fread(sig, 1, 8, f) == 8 && sig[0] == 137 && sig[1] == 'P', "png signature");
    if (f) fclose(f);
    unlink("tests/unit.png");
    canvas_free(&c);
}

static void test_simulate_bounds(void) {
    Site s;
    CHECK(site_simulate(&s, -1, 0, 0, 0, 1) != 0, "negative tracks");
    CHECK(site_simulate(&s, 41, 0, 0, 0, 1) != 0, "too many tracks");
    CHECK(site_simulate(&s, 2, 0, 0.9, 0, 1) != 0, "huge noise");
    CHECK(site_simulate(&s, 0, 0, 0, 0, 1) != 0, "empty site");
    CHECK(site_simulate(&s, 40, 200, 0.1, 0.5, 1) == 0 && s.n <= UT_MAX_PRINTS, "big site");
    site_free(&s);
}

static void test_degenerate_sites(void) {
    Site s;
    char err[256];
    /* all prints on one spot, one print alone, identical sizes */
    const char *cases[] = {
        "id,x,y,length\na,0,0,0.3\n",
        "id,x,y,length\na,0,0,0.3\nb,0,0,0.3\nc,0,0,0.3\n",
        "id,x,y,length\na,0,0,0.3\nb,9000,9000,0.3\n",
    };
    for (size_t k = 0; k < 3; k++) {
        CHECK(parse(cases[k], &s, err) == 0, "%s", err);
        Params P = params_default();
        RunOpts o = runopts_default();
        Result r;
        CHECK(assoc_run(&s, &P, &o, &r) == 0, "run on degenerate site %zu", k);
        Graph g;
        graph_build(&s, &r.learned, &g);
        CHECK(cover_valid(&g, &r.map), "degenerate MAP invalid");
        CHECK(isfinite(r.map_energy), "energy %g", r.map_energy);
        Track t[3];
        int nt = tracks_sorted(s.n, r.map.succ, r.map.pred, t, 3);
        CHECK(nt == s.n, "every print should stand alone (%d tracks)", nt);
        Speed S = track_speed(&s, &r, &t[0], group_find("generic"), 0.02, 1);
        CHECK(!isfinite(S.v_med), "speed from a single print");
        graph_free(&g);
        result_free(&r);
        site_free(&s);
    }
}

int main(void) {
    test_parser();
    test_load();
    test_hungarian();
    test_cover_valid();
    test_exact_vs_mcmc();
    test_energy_bookkeeping();
    test_recovery();
    test_metrics();
    test_speed_formulas();
    test_angles_rng();
    test_deflate();
    test_png();
    test_simulate_bounds();
    test_degenerate_sites();
    printf("%d checks, %d failed\n", checks, fails);
    return fails ? 1 : 0;
}
