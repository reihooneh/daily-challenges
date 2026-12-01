/* The trackway model: a negative log-likelihood over "path covers" of the
 * prints, where every print has at most one successor and one predecessor
 * and following successors never loops. Each chain is one trackway. */
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "untrample.h"

Params params_default(void) {
    Params P;
    P.mu_r = log(3.5);
    P.sig_r = 0.50;
    P.sig_size = 0.08;
    P.sig_head = 0.40;
    P.sig_q = 0.20;
    P.sig_turn = 0.60;
    P.side_pen = 8.0;
    P.birth = 6.0;
    P.max_pace = 12.0;
    P.gap_pen = 2.0;
    P.skip_pen = 2.5;
    return P;
}

double wrap_angle(double a) {
    if (!isfinite(a)) return 0;
    a = fmod(a, 2.0 * M_PI);
    if (a > M_PI) a -= 2.0 * M_PI;
    if (a < -M_PI) a += 2.0 * M_PI;
    return a;
}

static double sq(double x) { return x * x; }

/* Cost of print j directly following print i in one trackway: the pace
 * length in foot lengths (or a stride across one missing print, at a
 * price), matching print sizes, toes pointing along the step, and
 * opposite feet when sides are known. */
double link_cost(const Site *s, const Params *P, int i, int j) {
    if (i == j) return INFINITY;
    const Print *a = &s->p[i], *b = &s->p[j];
    double dx = b->x - a->x, dy = b->y - a->y;
    double L = hypot(dx, dy);
    double fl = 0.5 * (a->len + b->len);
    if (L < 0.6 * fl || L > P->max_pace * fl) return INFINITY;
    /* read as one pace, or as two or three paces with prints missing */
    double c = INFINITY;
    for (int k = 0; k < 3; k++)
        c = fmin(c, sq(log(L / ((k + 1) * fl)) - P->mu_r) / (2 * sq(P->sig_r)) + k * P->gap_pen);
    c += sq(log(b->len / a->len)) / (2 * sq(P->sig_size));
    double phi = atan2(dx, dy); /* bearing of the step */
    if (a->has_heading) c += sq(wrap_angle(a->heading - phi)) / (2 * sq(P->sig_head));
    if (b->has_heading) c += sq(wrap_angle(b->heading - phi)) / (2 * sq(P->sig_head));
    int stride_like = L / fl > 1.6 * exp(P->mu_r);
    if (a->side != SIDE_UNKNOWN && a->side == b->side && !stride_like) c += P->side_pen;
    return c;
}

/* Terms that depend on a print's neighbours: a new trackway starts here,
 * or the pace length and direction change through this print. */
double node_term(const Site *s, const Params *P, const int *succ, const int *pred, int v) {
    int a = pred[v], b = succ[v];
    if (a < 0) return P->birth;
    if (b < 0) return 0;
    const Print *pa = &s->p[a], *pv = &s->p[v], *pb = &s->p[b];
    double x1 = pv->x - pa->x, y1 = pv->y - pa->y;
    double x2 = pb->x - pv->x, y2 = pb->y - pv->y;
    double l1 = hypot(x1, y1), l2 = hypot(x2, y2);
    if (l1 <= 0 || l2 <= 0) return 1e6;
    double q = log(l2 / l1);
    double turn = wrap_angle(atan2(x2, y2) - atan2(x1, y1));
    /* either link may span missing prints: ratios 1, 2, 3, 3/2 and inverses */
    static const double ratios[4] = {0.0, 0.69314718055994531, 1.0986122886681098,
                                     0.40546510810816438};
    double best = INFINITY;
    for (int k = 0; k < 4; k++)
        best = fmin(best, sq(fabs(q) - ratios[k]) / (2 * sq(P->sig_q)) + (k ? 0.5 : 0.0));
    return best + sq(turn) / (2 * sq(P->sig_turn));
}

int skips_print(const Site *s, int i, int j) {
    const Print *a = &s->p[i], *b = &s->p[j];
    double mx = 0.5 * (a->x + b->x), my = 0.5 * (a->y + b->y);
    double L = hypot(b->x - a->x, b->y - a->y);
    double phi = atan2(b->x - a->x, b->y - a->y);
    for (int k = 0; k < s->n; k++) {
        if (k == i || k == j) continue;
        const Print *c = &s->p[k];
        if (hypot(c->x - mx, c->y - my) > 0.2 * L) continue;
        if (fabs(log(c->len / a->len)) > 0.12) continue;
        if (c->has_heading && fabs(wrap_angle(c->heading - phi)) > 0.35) continue;
        return 1;
    }
    return 0;
}

void graph_free(Graph *g) {
    free(g->ncand);
    free(g->cand);
    free(g->cost);
    memset(g, 0, sizeof *g);
}

int graph_build(const Site *s, const Params *P, Graph *g) {
    memset(g, 0, sizeof *g);
    int n = s->n;
    if (n <= 0 || n > UT_MAX_PRINTS) return -1;
    g->n = n;
    g->ncand = calloc((size_t)n, sizeof(int));
    g->cand = calloc((size_t)n * UT_MAX_CAND, sizeof(int));
    g->cost = calloc((size_t)n * UT_MAX_CAND, sizeof(double));
    if (!g->ncand || !g->cand || !g->cost) {
        graph_free(g);
        return -1;
    }
    for (int i = 0; i < n; i++) {
        int *cj = g->cand + (size_t)i * UT_MAX_CAND;
        double *cc = g->cost + (size_t)i * UT_MAX_CAND;
        int k = 0;
        for (int j = 0; j < n; j++) {
            double c = link_cost(s, P, i, j);
            if (!isfinite(c)) continue;
            if (k == UT_MAX_CAND && c >= cc[k - 1]) continue;
            int m = k < UT_MAX_CAND ? k++ : k - 1;
            while (m > 0 && cc[m - 1] > c) {
                cc[m] = cc[m - 1];
                cj[m] = cj[m - 1];
                m--;
            }
            cc[m] = c;
            cj[m] = j;
        }
        g->ncand[i] = k;
    }
    /* A link that jumps over a print which would fit between (similar
     * size, pointing the same way, near the midpoint) is probably a stride
     * of one foot with the other foot's print skipped. */
    for (int i = 0; i < n; i++) {
        int *cj = g->cand + (size_t)i * UT_MAX_CAND;
        double *cc = g->cost + (size_t)i * UT_MAX_CAND;
        for (int k = 0; k < g->ncand[i]; k++)
            if (skips_print(s, i, cj[k])) cc[k] += P->skip_pen;
        for (int a = 1; a < g->ncand[i]; a++)
            for (int b = a; b > 0 && cc[b - 1] > cc[b]; b--) {
                double tc = cc[b]; cc[b] = cc[b - 1]; cc[b - 1] = tc;
                int tj = cj[b]; cj[b] = cj[b - 1]; cj[b - 1] = tj;
            }
    }
    return 0;
}

int graph_find(const Graph *g, int i, int j) {
    const int *cj = g->cand + (size_t)i * UT_MAX_CAND;
    for (int k = 0; k < g->ncand[i]; k++)
        if (cj[k] == j) return k;
    return -1;
}

double graph_cost(const Graph *g, int i, int j) {
    int k = graph_find(g, i, j);
    return k < 0 ? INFINITY : g->cost[(size_t)i * UT_MAX_CAND + (size_t)k];
}

int cover_alloc(Cover *c, int n) {
    c->n = n;
    c->succ = malloc((size_t)n * sizeof(int));
    c->pred = malloc((size_t)n * sizeof(int));
    if (!c->succ || !c->pred) {
        cover_free(c);
        return -1;
    }
    for (int i = 0; i < n; i++) c->succ[i] = c->pred[i] = -1;
    return 0;
}

void cover_free(Cover *c) {
    free(c->succ);
    free(c->pred);
    c->succ = c->pred = NULL;
    c->n = 0;
}

void cover_copy(Cover *dst, const Cover *src) {
    memcpy(dst->succ, src->succ, (size_t)src->n * sizeof(int));
    memcpy(dst->pred, src->pred, (size_t)src->n * sizeof(int));
}

double cover_energy(const Site *s, const Params *P, const Graph *g, const Cover *c) {
    double e = 0;
    for (int i = 0; i < c->n; i++) {
        if (c->succ[i] >= 0) e += graph_cost(g, i, c->succ[i]);
        e += node_term(s, P, c->succ, c->pred, i);
    }
    return e;
}

/* Every successor is a candidate, links are mutual and no chain loops. */
int cover_valid(const Graph *g, const Cover *c) {
    int n = c->n;
    for (int i = 0; i < n; i++) {
        int j = c->succ[i];
        if (j >= n || j < -1) return 0;
        if (j >= 0 && (c->pred[j] != i || graph_find(g, i, j) < 0)) return 0;
        int p = c->pred[i];
        if (p >= n || p < -1) return 0;
        if (p >= 0 && c->succ[p] != i) return 0;
    }
    for (int i = 0; i < n; i++) {
        if (c->pred[i] >= 0) continue;
        int steps = 0;
        for (int v = i; v >= 0; v = c->succ[v])
            if (++steps > n) return 0;
    }
    /* a cycle has no start, so its prints were never visited above */
    int visited = 0;
    for (int i = 0; i < n; i++) {
        if (c->pred[i] >= 0) continue;
        for (int v = i; v >= 0; v = c->succ[v]) visited++;
    }
    return visited == n;
}

/* Empirical Bayes: re-estimate the pace and turning spreads from the
 * trackways found, shrunk toward the prior with ten pseudo-observations. */
void params_refit(const Site *s, const Cover *c, const Params *prior, Params *out) {
    const double n0 = 10.0;
    *out = *prior;
    double sr = 0, srr = 0, sq_ = 0, st = 0;
    int nr = 0, nt = 0;
    for (int i = 0; i < c->n; i++) {
        int j = c->succ[i];
        if (j < 0) continue;
        double r = log(hypot(s->p[j].x - s->p[i].x, s->p[j].y - s->p[i].y) /
                       (0.5 * (s->p[i].len + s->p[j].len)));
        sr += r;
        srr += r * r;
        nr++;
        int a = c->pred[i];
        if (a >= 0) {
            double x1 = s->p[i].x - s->p[a].x, y1 = s->p[i].y - s->p[a].y;
            double x2 = s->p[j].x - s->p[i].x, y2 = s->p[j].y - s->p[i].y;
            double q = log(hypot(x2, y2) / hypot(x1, y1));
            if (fabs(q) > 0.3) continue; /* across a missing print */
            double t = wrap_angle(atan2(x2, y2) - atan2(x1, y1));
            sq_ += q * q;
            st += t * t;
            nt++;
        }
    }
    if (nr > 0) {
        double mu = (n0 * prior->mu_r + sr) / (n0 + nr);
        double var = (n0 * sq(prior->sig_r) + srr - 2 * mu * sr + nr * mu * mu) / (n0 + nr);
        out->mu_r = mu;
        out->sig_r = fmin(1.0, fmax(0.15, sqrt(fmax(var, 0))));
    }
    if (nt > 0) {
        out->sig_q = fmin(0.6, fmax(0.06, sqrt((n0 * sq(prior->sig_q) + sq_) / (n0 + nt))));
        out->sig_turn = fmin(1.2, fmax(0.15, sqrt((n0 * sq(prior->sig_turn) + st) / (n0 + nt))));
    }
}
