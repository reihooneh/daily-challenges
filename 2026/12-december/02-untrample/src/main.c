/* Untrample command line: link, measure, speed, simulate, check, exact,
 * bench and groups. */
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "untrample.h"

typedef struct {
    const char *site, *png, *group;
    uint64_t seed;
    double birth, noise, drop, effort;
    int tracks, clutter, sites, eb;
} Opts;

static void usage(void) {
    fputs(
        "untrample - sort a trampled surface of footprints into trackways\n\n"
        "usage: untrample COMMAND [options]\n\n"
        "  link SITE.csv      which print follows which, with a confidence on every link\n"
        "  measure SITE.csv   pace, stride, pace angulation, gauge and sinuosity per trackway\n"
        "  speed SITE.csv     speed and gait per trackway with 90% intervals\n"
        "  simulate           write a synthetic tracksite (with the truth) as CSV\n"
        "  check              score the linker on simulated sites against the truth\n"
        "  exact SITE.csv     compare the sampler with exact enumeration (up to 9 prints)\n"
        "  bench              timings on simulated sites of growing size\n"
        "  groups             trackmaker groups and their hip-height ratios\n\n"
        "options:\n"
        "  --group NAME       trackmaker group for speeds (default generic)\n"
        "  --png FILE.png     also draw the tracksite map (link, speed)\n"
        "  --seed N           random seed (default 1)\n"
        "  --birth X          cost of starting a trackway, 1-30 (default 6)\n"
        "  --noise M          print position error in metres, 0-0.5 (default 0.02)\n"
        "  --effort X         sampler length multiplier, 0.1-10 (default 1)\n"
        "  --no-learn         keep the prior model, skip the empirical-Bayes refit\n"
        "  --tracks N --clutter N --drop P   simulate settings\n"
        "  --sites N          sites for check (default 20)\n",
        stderr);
}

static int num(const char *s, double lo, double hi, double *out) {
    if (!*s || strspn(s, "0123456789+-.eE") != strlen(s)) return -1;
    char *end;
    errno = 0;
    double v = strtod(s, &end);
    if (errno || end == s || *end || !isfinite(v) || v < lo || v > hi) return -1;
    *out = v;
    return 0;
}

static int parse_opts(int argc, char **argv, int first, Opts *o) {
    o->site = o->png = NULL;
    o->group = "generic";
    o->seed = 1;
    o->birth = 6.0;
    o->noise = 0.02;
    o->drop = 0.05;
    o->effort = 1.0;
    o->tracks = 4;
    o->clutter = 4;
    o->sites = 20;
    o->eb = 1;
    for (int i = first; i < argc; i++) {
        const char *a = argv[i];
        double v;
        int has_val = i + 1 < argc;
#define NEED(lo, hi)                                                        \
    if (!has_val || num(argv[++i], lo, hi, &v)) {                           \
        fprintf(stderr, "untrample: %s needs a number in [%g, %g]\n", a, (double)(lo), (double)(hi)); \
        return -1;                                                          \
    }
        if (!strcmp(a, "--png")) {
            if (!has_val) return -1;
            o->png = argv[++i];
        } else if (!strcmp(a, "--group")) {
            if (!has_val) return -1;
            o->group = argv[++i];
            if (!group_find(o->group)) {
                fprintf(stderr, "untrample: unknown group '%s' (see: untrample groups)\n", o->group);
                return -1;
            }
        } else if (!strcmp(a, "--seed")) {
            NEED(0, 4294967295.0);
            o->seed = (uint64_t)v;
        } else if (!strcmp(a, "--birth")) {
            NEED(1, 30);
            o->birth = v;
        } else if (!strcmp(a, "--noise")) {
            NEED(0, 0.5);
            o->noise = v;
        } else if (!strcmp(a, "--drop")) {
            NEED(0, 0.5);
            o->drop = v;
        } else if (!strcmp(a, "--effort")) {
            NEED(0.1, 10);
            o->effort = v;
        } else if (!strcmp(a, "--tracks")) {
            NEED(0, 40);
            o->tracks = (int)v;
        } else if (!strcmp(a, "--clutter")) {
            NEED(0, 200);
            o->clutter = (int)v;
        } else if (!strcmp(a, "--sites")) {
            NEED(1, 500);
            o->sites = (int)v;
        } else if (!strcmp(a, "--no-learn")) {
            o->eb = 0;
        } else if (a[0] == '-') {
            fprintf(stderr, "untrample: unknown option %s\n", a);
            return -1;
        } else if (!o->site) {
            o->site = a;
        } else {
            fprintf(stderr, "untrample: unexpected argument %s\n", a);
            return -1;
        }
#undef NEED
    }
    return 0;
}

static RunOpts make_run(const Opts *o) {
    RunOpts r = runopts_default();
    r.seed = o->seed;
    r.eb_rounds = o->eb;
    r.sweeps_anneal = (int)ceil(r.sweeps_anneal * o->effort);
    r.sweeps_burn = (int)ceil(r.sweeps_burn * o->effort);
    r.sweeps_sample = (int)ceil(r.sweeps_sample * o->effort);
    r.sweeps_cool = (int)ceil(r.sweeps_cool * o->effort);
    return r;
}

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + 1e-9 * (double)ts.tv_nsec;
}

static char track_label(int k) { return k < 26 ? (char)('A' + k) : '#'; }

/* Shared front half of link/measure/speed. */
typedef struct {
    Site s;
    Params P;
    Result r;
    Graph g;
    Track *t;
    int nt;
} Work;

static int work_run(const Opts *o, Work *w) {
    char err[256];
    memset(w, 0, sizeof *w);
    if (!o->site) {
        fprintf(stderr, "untrample: name a site CSV file\n");
        return -1;
    }
    if (site_load(o->site, &w->s, err, sizeof err)) {
        fprintf(stderr, "untrample: %s\n", err);
        return -1;
    }
    w->P = params_default();
    w->P.birth = o->birth;
    RunOpts ro = make_run(o);
    if (assoc_run(&w->s, &w->P, &ro, &w->r) || graph_build(&w->s, &w->r.learned, &w->g)) {
        fprintf(stderr, "untrample: out of memory\n");
        site_free(&w->s);
        return -1;
    }
    w->t = malloc((size_t)w->s.n * sizeof(Track));
    if (!w->t) return -1;
    w->nt = tracks_sorted(w->s.n, w->r.map.succ, w->r.map.pred, w->t, w->s.n);
    return 0;
}

static void work_free(Work *w) {
    free(w->t);
    graph_free(&w->g);
    result_free(&w->r);
    site_free(&w->s);
}

static int maybe_png(const Opts *o, Work *w) {
    if (!o->png) return 0;
    char err[256];
    if (render_site(&w->s, &w->r, &w->g, o->png, o->group, err, sizeof err)) {
        fprintf(stderr, "untrample: %s\n", err);
        return -1;
    }
    printf("\nMap written to %s\n", o->png);
    return 0;
}

static int cmd_link(const Opts *o) {
    Work w;
    if (work_run(o, &w)) return 1;
    const Site *s = &w.s;
    int nlong = 0;
    for (int t = 0; t < w.nt; t++) nlong += w.t[t].m >= 2;
    printf("Untrample: %d prints -> %d trackways and %d lone prints\n", s->n, nlong, w.nt - nlong);
    printf("Energy %.1f (assignment start %.1f), sampler acceptance %.1f%%\n", w.r.map_energy,
           w.r.init_energy, 100 * w.r.accept_rate);
    printf("Model %s: pace %.1f foot lengths (log spread %.2f), turn spread %.0f deg, "
           "pace change spread %.0f%%\n\n",
           o->eb ? "learned from this site" : "prior", exp(w.r.learned.mu_r), w.r.learned.sig_r,
           w.r.learned.sig_turn * 180 / M_PI, 100 * w.r.learned.sig_q);
    printf("%-3s %6s %5s  %-10s %-10s %8s  %13s  %12s\n", "", "prints", "gaps", "first", "last",
           "bearing", "weakest link", "mean link");
    int label = 0;
    for (int t = 0; t < w.nt; t++) {
        Track *tr = &w.t[t];
        if (tr->m < 2) continue;
        Metrics M = track_metrics(s, tr);
        double lo = 1, mean = 0;
        for (int k = 0; k + 1 < tr->m; k++) {
            int i = tr->idx[k];
            int j = tr->idx[k + 1];
            /* confidence of the link in the stored (successor) direction */
            int from = w.r.map.succ[i] == j ? i : j;
            double c = link_confidence(&w.g, &w.r, from);
            lo = fmin(lo, c);
            mean += c;
        }
        mean /= tr->m - 1;
        printf("%-3c %6d %5d  %-10s %-10s %6.0f%s  %12.0f%%  %11.0f%%\n", track_label(label),
               tr->m, M.gaps, s->p[tr->idx[0]].id, s->p[tr->idx[tr->m - 1]].id, M.bearing,
               M.direction_known ? "  " : " ?", 100 * lo, 100 * mean);
        label++;
    }
    printf("\nUncertain links (posterior below 60%%):\n");
    int shown = 0;
    for (int i = 0; i < s->n && shown < 30; i++) {
        double c = link_confidence(&w.g, &w.r, i);
        if (c >= 0.6) continue;
        int j = w.r.map.succ[i];
        printf("  %-10s -- %-10s %3.0f%%  or:", s->p[i].id, j >= 0 ? s->p[j].id : "(ends)",
               100 * c);
        /* other prints i could pair with instead (either direction) */
        int alt[2] = {-2, -2};
        double ap[2] = {0.05, 0.05};
        for (int k = 0; k < w.g.ncand[i]; k++) {
            int jj = w.g.cand[(size_t)i * UT_MAX_CAND + (size_t)k];
            if (jj == j || jj == w.r.map.pred[i]) continue;
            double pk = pair_probability(&w.g, &w.r, i, jj);
            if (pk > ap[0]) {
                ap[1] = ap[0];
                alt[1] = alt[0];
                ap[0] = pk;
                alt[0] = jj;
            } else if (pk > ap[1]) {
                ap[1] = pk;
                alt[1] = jj;
            }
        }
        if (alt[0] == -2) printf(" no single alternative above 5%%");
        for (int q = 0; q < 2; q++)
            if (alt[q] != -2) printf("%s %s %.0f%%", q ? "," : "", s->p[alt[q]].id, 100 * ap[q]);
        printf("\n");
        shown++;
    }
    if (!shown) printf("  none\n");
    printf("\nLone prints:");
    int nl = 0;
    for (int t = 0; t < w.nt; t++)
        if (w.t[t].m == 1 && nl++ < 40) printf(" %s", s->p[w.t[t].idx[0]].id);
    printf("%s\n", nl ? "" : " none");
    int rc = maybe_png(o, &w);
    work_free(&w);
    return rc ? 1 : 0;
}

static int cmd_measure(const Opts *o) {
    Work w;
    if (work_run(o, &w)) return 1;
    printf("%-3s %6s %5s %8s %8s %8s %11s %8s %10s %8s\n", "", "prints", "gaps", "foot m",
           "pace m", "stride m", "pace angle", "gauge m", "sinuosity", "bearing");
    int label = 0;
    for (int t = 0; t < w.nt; t++) {
        if (w.t[t].m < 2) continue;
        Metrics M = track_metrics(&w.s, &w.t[t]);
        char st[16] = "-", an[16] = "-", ga[16] = "-", si[16] = "-";
        if (isfinite(M.stride)) snprintf(st, sizeof st, "%.3f", M.stride);
        if (M.m >= 3 && isfinite(M.angulation)) {
            snprintf(an, sizeof an, "%.0f deg", M.angulation);
            snprintf(ga, sizeof ga, "%.3f", M.gauge);
        }
        if (M.m >= 3) snprintf(si, sizeof si, "%.2f", M.sinuosity);
        printf("%-3c %6d %5d %8.3f %8.3f %8s %11s %8s %10s %6.0f%s\n", track_label(label), M.m,
               M.gaps, M.fl, M.pace, st, an, ga, si, M.bearing, M.direction_known ? "  " : " ?");
        label++;
    }
    printf("\nPace angle: angle at each print between the prints either side (180° = in line).\n"
           "Gauge: distance of each print from the stride line of the other foot.\n"
           "Gaps: missing prints the trackway was bridged across (pace counted as half).\n"
           "Bearing marked ? when no print heading shows which way the animal walked.\n");
    work_free(&w);
    return 0;
}

static int cmd_speed(const Opts *o) {
    Work w;
    if (work_run(o, &w)) return 1;
    const Group *g = group_find(o->group);
    printf("Trackmaker group: %s, hip height = %.1f x foot length (%s)\n\n", g->name,
           g->hip_ratio, g->source);
    printf("%-3s %6s %8s %6s %22s %22s %18s %7s\n", "", "prints", "stride", "SL/h",
           "Alexander m/s (90%)", "Ruiz-Torices (90%)", "walk/trot/run %", "Froude");
    int label = 0;
    for (int t = 0; t < w.nt; t++) {
        if (w.t[t].m < 2) continue;
        Metrics M = track_metrics(&w.s, &w.t[t]);
        Speed S = track_speed(&w.s, &w.r, &w.t[t], g, o->noise, o->seed + (uint64_t)t);
        if (isfinite(S.v_med) && isfinite(M.stride))
            printf("%-3c %6d %8.2f %6.2f %8.2f (%4.2f-%5.2f) %8.2f (%4.2f-%5.2f) %6.0f/%3.0f/%3.0f %10.2f\n",
                   track_label(label), w.t[t].m, M.stride, S.rel_med, S.v_med, S.v_lo, S.v_hi,
                   S.rt_med, S.rt_lo, S.rt_hi, 100 * S.p_walk, 100 * S.p_trot, 100 * S.p_run,
                   S.froude_med);
        else
            printf("%-3c %6d   too short for a stride\n", track_label(label), w.t[t].m);
        label++;
    }
    printf("\nIntervals combine which prints belong together (sampled), position error\n"
           "%.3f m, foot length error and a 8%% spread on the hip-height ratio.\n"
           "Gait bands: walk SL/h < 2.0, trot 2.0-2.9, run > 2.9 (Thulborn & Wade 1984).\n"
           "These formulas were fitted on firm ground; soft mud shortens strides.\n",
           o->noise);
    int rc = maybe_png(o, &w);
    work_free(&w);
    return rc ? 1 : 0;
}

static int cmd_simulate(const Opts *o) {
    Site s;
    if (site_simulate(&s, o->tracks, o->clutter, o->noise, o->drop, o->seed)) {
        fprintf(stderr, "untrample: could not simulate with those settings\n");
        return 1;
    }
    site_write_csv(&s, stdout);
    site_free(&s);
    return 0;
}

/* The MAP trackway holding most prints of true trackway `tt`. */
static int best_match(const Site *s, const Track *t, int nt, int tt) {
    int best = -1, bc = 0;
    for (int k = 0; k < nt; k++) {
        int c = 0;
        for (int q = 0; q < t[k].m; q++) c += s->p[t[k].idx[q]].truth == tt;
        if (c > bc) {
            bc = c;
            best = k;
        }
    }
    return best;
}

static int cmd_check(const Opts *o) {
    const Group *g = group_find("theropod-large");
    double f1a = 0, f1b = 0, f1c = 0, cover = 0, tsec = 0;
    int ncov = 0;
    printf("%5s %6s %6s %14s %14s %14s %10s\n", "site", "prints", "tracks", "assignment F1",
           "MCMC F1", "MCMC+learn F1", "speed in 90%");
    for (int k = 0; k < o->sites; k++) {
        Site s;
        uint64_t seed = o->seed * 1000003u + (uint64_t)k;
        int ntr = 2 + k % 5;
        if (site_simulate(&s, ntr, o->clutter, o->noise, o->drop, seed)) return 1;
        Params P = params_default();
        P.birth = o->birth;
        Graph gr;
        Cover c0;
        if (graph_build(&s, &P, &gr) || cover_alloc(&c0, s.n) || assoc_initial(&s, &P, &gr, &c0))
            return 1;
        double pa, ra, pb, rb, pc, rc;
        pair_scores(&s, c0.succ, &pa, &ra);
        RunOpts ro = make_run(o);
        ro.seed = seed;
        ro.eb_rounds = 0;
        Result r0, r1;
        double t0 = now();
        if (assoc_run(&s, &P, &ro, &r0)) return 1;
        ro.eb_rounds = 1;
        if (assoc_run(&s, &P, &ro, &r1)) return 1;
        tsec += now() - t0;
        pair_scores(&s, r0.map.succ, &pb, &rb);
        pair_scores(&s, r1.map.succ, &pc, &rc);
        double fa = 2 * pa * ra / fmax(pa + ra, 1e-12), fb = 2 * pb * rb / fmax(pb + rb, 1e-12),
               fc = 2 * pc * rc / fmax(pc + rc, 1e-12);
        f1a += fa;
        f1b += fb;
        f1c += fc;
        Track *t = malloc((size_t)s.n * sizeof(Track));
        if (!t) return 1;
        int nt = tracks_sorted(s.n, r1.map.succ, r1.map.pred, t, s.n);
        int hit = 0, tot = 0;
        for (int tt = 0; tt < s.ntrue; tt++) {
            int bm = best_match(&s, t, nt, tt);
            if (bm < 0 || t[bm].m < 4) continue;
            Speed S = track_speed(&s, &r1, &t[bm], g, o->noise > 0 ? o->noise : 0.01, seed + (uint64_t)tt);
            if (!isfinite(S.v_med)) continue;
            tot++;
            hit += s.true_speed[tt] >= S.v_lo && s.true_speed[tt] <= S.v_hi;
        }
        cover += hit;
        ncov += tot;
        printf("%5d %6d %6d %13.1f%% %13.1f%% %13.1f%% %7d/%d\n", k + 1, s.n, s.ntrue, 100 * fa,
               100 * fb, 100 * fc, hit, tot);
        free(t);
        result_free(&r0);
        result_free(&r1);
        cover_free(&c0);
        graph_free(&gr);
        site_free(&s);
    }
    int n = o->sites;
    printf("\nMean pairwise F1: assignment only %.1f%%, MCMC %.1f%%, MCMC with learned model %.1f%%\n",
           100 * f1a / n, 100 * f1b / n, 100 * f1c / n);
    printf("True speed inside the 90%% interval: %d of %d trackways (%.0f%%)\n", (int)cover, ncov,
           ncov ? 100.0 * cover / ncov : 0.0);
    printf("Sampler time: %.2f s for %d sites\n", tsec, n);
    return 0;
}

static int cmd_exact(const Opts *o) {
    char err[256];
    Site s;
    if (!o->site) {
        fprintf(stderr, "untrample: name a site CSV file\n");
        return 1;
    }
    if (site_load(o->site, &s, err, sizeof err)) {
        fprintf(stderr, "untrample: %s\n", err);
        return 1;
    }
    if (s.n > UT_EXACT_MAX) {
        fprintf(stderr, "untrample: exact enumeration is limited to %d prints (this site has %d)\n",
                UT_EXACT_MAX, s.n);
        site_free(&s);
        return 1;
    }
    Params P = params_default();
    P.birth = o->birth;
    Graph g;
    Cover best;
    double *marg = calloc((size_t)s.n * (UT_MAX_CAND + 1), sizeof(double));
    if (!marg || graph_build(&s, &P, &g) || cover_alloc(&best, s.n)) {
        free(marg);
        site_free(&s);
        return 1;
    }
    double be;
    long nst;
    double t0 = now();
    exact_enumerate(&s, &P, &g, marg, &best, &be, &nst);
    double t1 = now();
    RunOpts ro = make_run(o);
    ro.eb_rounds = 0;
    ro.sweeps_sample *= 20;
    Result r;
    if (assoc_run(&s, &P, &ro, &r)) {
        free(marg);
        cover_free(&best);
        graph_free(&g);
        site_free(&s);
        return 1;
    }
    double t2 = now();
    printf("Exact: %ld path covers in %.3f s, minimum energy %.4f\n", nst, t1 - t0, be);
    printf("MCMC : best energy %.4f in %.3f s (%s)\n\n", r.map_energy, t2 - t1,
           fabs(r.map_energy - be) < 1e-9 ? "same optimum" : "DIFFERENT optimum");
    printf("%-10s %-10s %10s %10s\n", "print", "next", "exact P", "MCMC P");
    double worst = 0;
    for (int i = 0; i < s.n; i++)
        for (int k = 0; k <= g.ncand[i]; k++) {
            int kk = k == g.ncand[i] ? UT_MAX_CAND : k;
            double pe = marg[(size_t)i * (UT_MAX_CAND + 1) + (size_t)kk];
            double pm = r.marg[(size_t)i * (UT_MAX_CAND + 1) + (size_t)kk];
            worst = fmax(worst, fabs(pe - pm));
            if (pe < 0.02 && pm < 0.02) continue;
            int j = kk == UT_MAX_CAND ? -1 : g.cand[(size_t)i * UT_MAX_CAND + (size_t)k];
            printf("%-10s %-10s %9.1f%% %9.1f%%\n", s.p[i].id, j >= 0 ? s.p[j].id : "(ends)",
                   100 * pe, 100 * pm);
        }
    printf("\nLargest difference in any link probability: %.1f points\n", 100 * worst);
    result_free(&r);
    cover_free(&best);
    graph_free(&g);
    free(marg);
    site_free(&s);
    return 0;
}

static int cmd_bench(const Opts *o) {
    int sizes[] = {3, 8, 16, 30};
    printf("%7s %7s %12s %14s %14s %14s\n", "tracks", "prints", "graph ms", "assignment ms",
           "sampler ms", "moves/s");
    for (int k = 0; k < 4; k++) {
        Site s;
        if (site_simulate(&s, sizes[k], sizes[k] * 2, 0.02, 0.05, o->seed + (uint64_t)k)) return 1;
        Params P = params_default();
        Graph g;
        Cover c;
        double t0 = now();
        if (graph_build(&s, &P, &g)) return 1;
        double t1 = now();
        if (cover_alloc(&c, s.n) || assoc_initial(&s, &P, &g, &c)) return 1;
        double t2 = now();
        RunOpts ro = make_run(o);
        ro.eb_rounds = 0;
        Result r;
        if (assoc_run(&s, &P, &ro, &r)) return 1;
        double t3 = now();
        double moves = (double)s.n * (ro.sweeps_anneal + ro.sweeps_burn + ro.sweeps_sample + ro.sweeps_cool);
        printf("%7d %7d %12.1f %14.1f %14.1f %14.2e\n", sizes[k], s.n, 1e3 * (t1 - t0),
               1e3 * (t2 - t1), 1e3 * (t3 - t2), moves / (t3 - t2 - (t2 - t1)));
        result_free(&r);
        cover_free(&c);
        graph_free(&g);
        site_free(&s);
    }
    return 0;
}

static int cmd_groups(void) {
    int n;
    const Group *g = group_list(&n);
    printf("%-18s %10s  %s\n", "group", "hip/foot", "source");
    for (int i = 0; i < n; i++) printf("%-18s %10.1f  %s\n", g[i].name, g[i].hip_ratio, g[i].source);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        usage();
        return 2;
    }
    Opts o;
    if (parse_opts(argc, argv, 2, &o)) {
        usage();
        return 2;
    }
    const char *c = argv[1];
    if (!strcmp(c, "link")) return cmd_link(&o);
    if (!strcmp(c, "measure")) return cmd_measure(&o);
    if (!strcmp(c, "speed")) return cmd_speed(&o);
    if (!strcmp(c, "simulate")) return cmd_simulate(&o);
    if (!strcmp(c, "check")) return cmd_check(&o);
    if (!strcmp(c, "exact")) return cmd_exact(&o);
    if (!strcmp(c, "bench")) return cmd_bench(&o);
    if (!strcmp(c, "groups")) return cmd_groups();
    usage();
    return 2;
}
