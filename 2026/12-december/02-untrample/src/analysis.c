/* Trackway measurements and speeds.
 * Speed: Alexander (1976) v = 0.25 g^0.5 SL^1.67 h^-1.17 and the
 * recalibration of Ruiz & Torices (2013) with 0.226 in place of 0.25.
 * Hip height h from foot length with Thulborn's (1990) ratios.
 * Gait from relative stride SL/h (Thulborn & Wade 1984). */
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "untrample.h"

#define G 9.81

int tracks_from_succ(int n, const int *succ, const int *pred, Track *t, int maxt) {
    int nt = 0;
    for (int i = 0; i < n && nt < maxt; i++) {
        if (pred[i] >= 0) continue;
        Track *tr = &t[nt++];
        tr->m = 0;
        for (int v = i; v >= 0 && tr->m < UT_MAX_PRINTS; v = succ[v]) tr->idx[tr->m++] = v;
    }
    return nt;
}

/* Trackways longest first, so every report and the map share labels. */
int tracks_sorted(int n, const int *succ, const int *pred, Track *t, int maxt) {
    int nt = tracks_from_succ(n, succ, pred, t, maxt);
    for (int a = 1; a < nt; a++) {
        Track tmp = t[a];
        int b = a;
        while (b > 0 && t[b - 1].m < tmp.m) {
            t[b] = t[b - 1];
            b--;
        }
        t[b] = tmp;
    }
    return nt;
}

static double dist(const Print *a, const Print *b) { return hypot(b->x - a->x, b->y - a->y); }

/* Flag the links of a chain that span a missing print: more than 1.5
 * times the median link of the chain. flag has m - 1 entries. */
static int cmpd(const void *x, const void *y);
static void chain_gaps(const Site *s, const int *idx, int m, char *flag) {
    if (m < 2) return;
    double L[UT_MAX_PRINTS], sorted[UT_MAX_PRINTS];
    for (int k = 0; k + 1 < m; k++) {
        L[k] = dist(&s->p[idx[k]], &s->p[idx[k + 1]]);
        sorted[k] = L[k];
    }
    qsort(sorted, (size_t)(m - 1), sizeof(double), cmpd);
    double med = sorted[(m - 1) / 2];
    for (int k = 0; k + 1 < m; k++) flag[k] = (char)(m - 1 >= 3 && L[k] > 1.5 * med);
}

/* Mean stride (same foot to same foot) over a chain of prints. Strides
 * that span a missing print count as two paces. */
static double chain_stride(const Site *s, const int *idx, int m, int *nstr) {
    char flag[UT_MAX_PRINTS];
    chain_gaps(s, idx, m, flag);
    double tot = 0;
    int cnt = 0;
    for (int k = 1; k + 1 < m; k++) {
        int a = idx[k - 1], v = idx[k], c = idx[k + 1];
        if (!flag[k - 1] && !flag[k]) tot += dist(&s->p[a], &s->p[c]);
        else tot += dist(&s->p[a], &s->p[v]) / (flag[k - 1] ? 2 : 1) +
                    dist(&s->p[v], &s->p[c]) / (flag[k] ? 2 : 1);
        cnt++;
    }
    *nstr = cnt;
    return cnt ? tot / cnt : NAN;
}

Metrics track_metrics(const Site *s, Track *t) {
    Metrics M;
    memset(&M, 0, sizeof M);
    M.m = t->m;
    if (t->m == 0) return M;
    /* direction: prints point the way the animal walked */
    double agree = 0;
    int nh = 0;
    for (int k = 0; k + 1 < t->m; k++) {
        const Print *a = &s->p[t->idx[k]], *b = &s->p[t->idx[k + 1]];
        double phi = atan2(b->x - a->x, b->y - a->y);
        if (a->has_heading) { agree += cos(a->heading - phi); nh++; }
        if (b->has_heading) { agree += cos(b->heading - phi); nh++; }
    }
    M.direction_known = nh > 0;
    if (nh > 0 && agree < 0) {
        for (int a = 0, b = t->m - 1; a < b; a++, b--) {
            int tmp = t->idx[a];
            t->idx[a] = t->idx[b];
            t->idx[b] = tmp;
        }
    }
    double fl = 0;
    for (int k = 0; k < t->m; k++) fl += s->p[t->idx[k]].len;
    M.fl = fl / t->m;
    if (t->m < 2) return M;
    char flag[UT_MAX_PRINTS];
    chain_gaps(s, t->idx, t->m, flag);
    double pace = 0;
    for (int k = 0; k + 1 < t->m; k++) {
        pace += dist(&s->p[t->idx[k]], &s->p[t->idx[k + 1]]) / (flag[k] ? 2 : 1);
        M.gaps += flag[k];
    }
    M.pace = pace / (t->m - 1);
    const Print *f = &s->p[t->idx[0]], *l = &s->p[t->idx[t->m - 1]];
    double b = atan2(l->x - f->x, l->y - f->y) * 180.0 / M_PI;
    M.bearing = b < 0 ? b + 360.0 : b;
    int nstr;
    M.stride = chain_stride(s, t->idx, t->m, &nstr);
    if (t->m < 3) return M;
    double ang = 0, gauge = 0;
    int nang = 0;
    for (int k = 1; k + 1 < t->m; k++) {
        int ia = t->idx[k - 1], iv = t->idx[k], ic = t->idx[k + 1];
        if (flag[k - 1] || flag[k]) continue;
        const Print *a = &s->p[ia], *v = &s->p[iv], *c = &s->p[ic];
        double sl = dist(a, c);
        double ax = a->x - v->x, ay = a->y - v->y, cx = c->x - v->x, cy = c->y - v->y;
        double cosang = (ax * cx + ay * cy) / (hypot(ax, ay) * hypot(cx, cy));
        ang += acos(fmax(-1.0, fmin(1.0, cosang))) * 180.0 / M_PI;
        /* distance of the print from the stride line of the other foot */
        double cross = fabs((c->x - a->x) * (v->y - a->y) - (c->y - a->y) * (v->x - a->x));
        gauge += sl > 0 ? cross / sl : 0;
        nang++;
    }
    M.angulation = nang ? ang / nang : NAN;
    M.gauge = nang ? gauge / nang : NAN;
    /* sinuosity of the midline through pace midpoints */
    double path = 0, mx0 = 0, my0 = 0, mx = 0, my = 0;
    for (int k = 0; k + 1 < t->m; k++) {
        const Print *a = &s->p[t->idx[k]], *c = &s->p[t->idx[k + 1]];
        double x = 0.5 * (a->x + c->x), y = 0.5 * (a->y + c->y);
        if (k == 0) { mx0 = x; my0 = y; }
        else path += hypot(x - mx, y - my);
        mx = x;
        my = y;
    }
    double chord = hypot(mx - mx0, my - my0);
    M.sinuosity = chord > 0 ? path / chord : 1.0;
    return M;
}

static const Group groups[] = {
    {"theropod-small", 4.5, "Thulborn 1990, foot under 25 cm"},
    {"theropod-large", 4.9, "Thulborn 1990, foot 25 cm and over"},
    {"ornithopod-small", 4.8, "Thulborn 1990, foot under 25 cm"},
    {"ornithopod-large", 5.9, "Thulborn 1990, foot 25 cm and over"},
    {"generic", 4.0, "Alexander 1976, any biped"},
    {"human", 3.5, "leg about 0.53 and foot about 0.15 of stature"},
};

const Group *group_list(int *n) {
    *n = (int)(sizeof groups / sizeof groups[0]);
    return groups;
}

const Group *group_find(const char *name) {
    int n;
    const Group *g = group_list(&n);
    for (int i = 0; i < n; i++)
        if (!strcmp(g[i].name, name)) return &g[i];
    return NULL;
}

double alexander_speed(double sl, double h) { return 0.25 * sqrt(G) * pow(sl, 1.67) * pow(h, -1.17); }
double ruiz_torices_speed(double sl, double h) { return 0.226 * sqrt(G) * pow(sl, 1.67) * pow(h, -1.17); }
double stride_for_speed(double v, double h) { return pow(v * pow(h, 1.17) / (0.25 * sqrt(G)), 1.0 / 1.67); }

static int cmpd(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static double quant(const double *v, int n, double q) {
    double pos = q * (n - 1);
    int lo = (int)pos;
    if (lo >= n - 1) return v[n - 1];
    double f = pos - lo;
    return v[lo] * (1 - f) + v[lo + 1] * f;
}

/* Mean stride of the trackway that holds print `mid` in one sampled cover. */
static double stride_in_snapshot(const Site *s, const int *succ, int *pred,
                                 int *chain, int mid, int *nstr) {
    int n = s->n;
    for (int i = 0; i < n; i++) pred[i] = -1;
    for (int i = 0; i < n; i++)
        if (succ[i] >= 0) pred[succ[i]] = i;
    int start = mid, steps = 0;
    while (pred[start] >= 0 && steps++ <= n) start = pred[start];
    int m = 0;
    for (int v = start; v >= 0 && m < n; v = succ[v]) chain[m++] = v;
    return chain_stride(s, chain, m, nstr);
}

Speed track_speed(const Site *s, const Result *r, const Track *t, const Group *g,
                  double pos_noise, uint64_t seed) {
    Speed S;
    memset(&S, 0, sizeof S);
    S.v_med = S.rt_med = S.rel_med = NAN;
    if (t->m < 2 || !g) return S;
    int n = s->n;
    int *pred = malloc((size_t)n * sizeof(int)), *chain = malloc((size_t)n * sizeof(int));
    double sls[UT_MAX_SNAP + 1];
    int nstrs[UT_MAX_SNAP + 1], ns = 0;
    int mid = t->idx[t->m / 2];
    if (!pred || !chain) {
        free(pred);
        free(chain);
        return S;
    }
    for (int k = 0; k < r->nsnap; k++) {
        int nstr;
        double sl = stride_in_snapshot(s, r->snap + (size_t)k * (size_t)n, pred, chain,
                                       mid, &nstr);
        if (nstr > 0 && isfinite(sl)) {
            sls[ns] = sl;
            nstrs[ns++] = nstr;
        }
    }
    if (ns == 0) {
        int nstr;
        double sl = stride_in_snapshot(s, r->map.succ, pred, chain, mid, &nstr);
        if (nstr > 0) {
            sls[ns] = sl;
            nstrs[ns++] = nstr;
        }
    }
    free(pred);
    free(chain);
    S.nsamples_assoc = ns;
    if (ns == 0) return S;
    double fl = 0;
    for (int k = 0; k < t->m; k++) fl += s->p[t->idx[k]].len;
    fl /= t->m;
    enum { N = 4000 };
    double *va = malloc(N * sizeof(double)), *vr = malloc(N * sizeof(double));
    double *rel = malloc(N * sizeof(double)), *fr = malloc(N * sizeof(double));
    if (!va || !vr || !rel || !fr) {
        free(va); free(vr); free(rel); free(fr);
        return S;
    }
    Rng rng;
    rng_seed(&rng, seed);
    int walk = 0, trot = 0, run = 0;
    for (int d = 0; d < N; d++) {
        int k = rng_int(&rng, ns);
        double sd = pos_noise * sqrt(2.0 / nstrs[k]);
        double sl = fmax(1e-3, sls[k] + sd * rng_norm(&rng));
        double f = fl * (1.0 + 0.03 / sqrt((double)t->m) * rng_norm(&rng));
        double h = g->hip_ratio * exp(0.08 * rng_norm(&rng)) * f;
        va[d] = alexander_speed(sl, h);
        vr[d] = ruiz_torices_speed(sl, h);
        rel[d] = sl / h;
        fr[d] = va[d] * va[d] / (G * h);
        if (rel[d] < 2.0) walk++;
        else if (rel[d] <= 2.9) trot++;
        else run++;
    }
    qsort(va, N, sizeof(double), cmpd);
    qsort(vr, N, sizeof(double), cmpd);
    qsort(rel, N, sizeof(double), cmpd);
    qsort(fr, N, sizeof(double), cmpd);
    S.v_lo = quant(va, N, 0.05);
    S.v_med = quant(va, N, 0.5);
    S.v_hi = quant(va, N, 0.95);
    S.rt_lo = quant(vr, N, 0.05);
    S.rt_med = quant(vr, N, 0.5);
    S.rt_hi = quant(vr, N, 0.95);
    S.rel_med = quant(rel, N, 0.5);
    S.froude_med = quant(fr, N, 0.5);
    S.p_walk = (double)walk / N;
    S.p_trot = (double)trot / N;
    S.p_run = (double)run / N;
    free(va); free(vr); free(rel); free(fr);
    return S;
}

/* Posterior probability that prints i and j are consecutive in one
 * trackway, in either direction (j = -1: that i ends a trackway). */
double pair_probability(const Graph *g, const Result *r, int i, int j) {
    const size_t w = UT_MAX_CAND + 1;
    if (j < 0) return r->marg[(size_t)i * w + UT_MAX_CAND];
    int k = graph_find(g, i, j), b = graph_find(g, j, i);
    double p = 0;
    if (k >= 0) p += r->marg[(size_t)i * w + (size_t)k];
    if (b >= 0) p += r->marg[(size_t)j * w + (size_t)b];
    return p;
}

/* Posterior probability of print i's MAP link to its successor. */
double link_confidence(const Graph *g, const Result *r, int i) {
    int j = r->map.succ[i];
    if (j < 0) return pair_probability(g, r, i, -1);
    return pair_probability(g, r, i, j);
}

/* Pairwise co-membership scores against the simulated truth. */
void pair_scores(const Site *s, const int *succ, double *precision, double *recall) {
    int n = s->n;
    int *lab = malloc((size_t)n * sizeof(int)), *pred = malloc((size_t)n * sizeof(int));
    *precision = *recall = 0;
    if (!lab || !pred) {
        free(lab);
        free(pred);
        return;
    }
    for (int i = 0; i < n; i++) pred[i] = -1;
    for (int i = 0; i < n; i++)
        if (succ[i] >= 0) pred[succ[i]] = i;
    for (int i = 0; i < n; i++) {
        int v = i, steps = 0;
        while (pred[v] >= 0 && steps++ <= n) v = pred[v];
        lab[i] = v;
    }
    long tp = 0, fp = 0, fn = 0;
    for (int i = 0; i < n; i++)
        for (int j = i + 1; j < n; j++) {
            int same_pred = lab[i] == lab[j];
            int same_true = s->p[i].truth >= 0 && s->p[i].truth == s->p[j].truth;
            if (same_pred && same_true) tp++;
            else if (same_pred) fp++;
            else if (same_true) fn++;
        }
    *precision = tp + fp ? (double)tp / (double)(tp + fp) : 1.0;
    *recall = tp + fn ? (double)tp / (double)(tp + fn) : 1.0;
    free(lab);
    free(pred);
}
