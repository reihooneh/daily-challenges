/* The chance that some bed drops below the limit.
 *
 * That chance is small, so plain simulation would need millions of network
 * solves. Subset simulation (Au and Beck, 2001) reaches it through a chain of
 * easier events: the worst tenth of samples becomes the starting point for the
 * next level, and the answer is a product of not-so-small probabilities. New
 * samples come from the preconditioned Crank-Nicolson step, which keeps the
 * standard normal distribution in any number of dimensions (Papaioannou et al.,
 * 2015). Independent repeats give the error bar.
 */
#include "oxreach.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { MAX_LEVELS = 10 };

typedef struct {
    double g;
    int i;
} Ranked;

static int by_g(const void *a, const void *b)
{
    double x = ((const Ranked *)a)->g;
    double y = ((const Ranked *)b)->g;
    return (x > y) - (x < y);
}

static double one_run(LimitFn fn, void *ctx, int dim, int n, Rng *rng, long *evals, int *levels,
                      double *sum_u, long *n_fail)
{
    size_t d = (size_t)dim;
    double *u = xcalloc((size_t)n * d, sizeof *u);
    double *v = xcalloc((size_t)n * d, sizeof *v);
    double *g = xcalloc((size_t)n, sizeof *g);
    double *h = xcalloc((size_t)n, sizeof *h);
    double *cand = xcalloc(d, sizeof *cand);
    Ranked *rank = xcalloc((size_t)n, sizeof *rank);
    int seeds = n / 10;
    int len = 10;
    double p = 1.0;
    double spread = 0.6;
    int level = 1;

    for (int i = 0; i < n; i++) {
        for (size_t k = 0; k < d; k++)
            u[(size_t)i * d + k] = rng_normal(rng);
        g[i] = fn(ctx, u + (size_t)i * d);
    }
    *evals += n;
    for (;; level++) {
        for (int i = 0; i < n; i++)
            rank[i] = (Ranked){g[i], i};
        qsort(rank, (size_t)n, sizeof *rank, by_g);
        double cut = 0.5 * (rank[seeds - 1].g + rank[seeds].g);
        if (cut <= 0.0 || level == MAX_LEVELS) {
            int fails = 0;
            for (int i = 0; i < n; i++) {
                if (g[i] > 0.0)
                    continue;
                fails++;
                for (size_t k = 0; k < d; k++)
                    sum_u[k] += u[(size_t)i * d + k];
            }
            *n_fail += fails;
            p *= fmax(fails, 0.5) / n;
            break;
        }
        p *= (double)seeds / n;
        /* The step size adapts as chains go by, so they must not come deepest first. */
        for (int i = seeds - 1; i > 0; i--) {
            int j = rng_below(rng, i + 1);
            Ranked t = rank[i];
            rank[i] = rank[j];
            rank[j] = t;
        }
        int accepted = 0;
        int tried = 0;
        int batch = 0;
        for (int c = 0; c < seeds; c++) {
            size_t at = (size_t)(c * len);
            memcpy(v + at * d, u + (size_t)rank[c].i * d, d * sizeof *v);
            h[at] = rank[c].g;
            for (int s = 1; s < len; s++) {
                const double *from = v + (at + (size_t)s - 1) * d;
                double *to = v + (at + (size_t)s) * d;
                double keep = sqrt(1.0 - spread * spread);
                for (size_t k = 0; k < d; k++)
                    cand[k] = keep * from[k] + spread * rng_normal(rng);
                double gc = fn(ctx, cand);
                bool ok = gc <= cut;
                memcpy(to, ok ? cand : from, d * sizeof *to);
                h[at + (size_t)s] = ok ? gc : h[at + (size_t)s - 1];
                accepted += ok;
                tried++;
            }
            if (tried >= n / 10) { /* steer the acceptance rate towards 0.44 */
                batch++;
                spread *= exp(((double)accepted / tried - 0.44) / sqrt(batch));
                spread = fmin(fmax(spread, 0.02), 0.99);
                accepted = tried = 0;
            }
        }
        *evals += n - seeds;
        double *t = u;
        u = v;
        v = t;
        t = g;
        g = h;
        h = t;
    }
    if (level > *levels)
        *levels = level;
    free(u);
    free(v);
    free(g);
    free(h);
    free(cand);
    free(rank);
    return p;
}

void subset_simulation(LimitFn fn, void *ctx, int dim, int per_level, int runs, uint64_t seed,
                       Subset *out)
{
    /* two-sided 95 % points of Student's t for 1..15 degrees of freedom */
    static const double t95[] = {12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306,
                                 2.262,  2.228, 2.201, 2.179, 2.160, 2.145, 2.131};
    Rng rng;
    memset(out, 0, sizeof *out);
    out->mean_u = xcalloc((size_t)dim, sizeof *out->mean_u);
    per_level = per_level < 100 ? 100 : per_level / 10 * 10;
    runs = runs < 2 ? 2 : runs;
    long fails = 0;
    double sum = 0.0;
    double sum2 = 0.0;
    for (int r = 0; r < runs; r++) {
        rng_seed(&rng, seed + 7919u * (uint64_t)r);
        double p = one_run(fn, ctx, dim, per_level, &rng, &out->evals, &out->levels, out->mean_u,
                           &fails);
        sum += p;
        sum2 += p * p;
    }
    out->p = sum / runs;
    double var = fmax(sum2 / runs - out->p * out->p, 0.0) / (runs - 1);
    double spread = t95[runs - 2 < 14 ? runs - 2 : 14] * sqrt(var) / out->p;
    out->lo = out->p * exp(-spread);
    out->hi = fmin(out->p * exp(spread), 1.0);
    for (int k = 0; k < dim && fails > 0; k++)
        out->mean_u[k] /= (double)fails;
}

typedef struct {
    const Model *m;
    const Calib *c;
    Net *net;
    Flow *f;
    double factor;
    double *theta;
} Hospital;

/* u = [hospital-wide demand, one per ward, one per pipe/plant parameter] */
static double hospital_margin(void *ctx, const double *u)
{
    Hospital *h = ctx;
    const Model *m = h->m;
    double d[MAX_NODES] = {0};
    double sc = m->sd_common;
    double sw = m->sd_ward;
    for (int w = 0; w < m->n_wards; w++)
        d[m->wards[w].node] =
            h->factor * ward_demand(m, w) *
            exp(sc * u[0] - 0.5 * sc * sc + sw * u[1 + w] - 0.5 * sw * sw);
    const double *z = u + 1 + m->n_wards;
    int n = h->c->n;
    for (int i = 0; i < n; i++) {
        double t = h->c->theta[i];
        for (int j = 0; j <= i; j++)
            t += h->c->chol[i * n + j] * z[j];
        h->theta[i] = t;
    }
    net_set_theta(h->net, h->theta);
    net_solve(h->net, d, DEMAND_PRESSURE, h->f);
    double margin;
    worst_ward(m, h->net, h->f, &margin);
    return margin;
}

static void hospital_open(Hospital *h, const Model *m, const Calib *c, double factor)
{
    *h = (Hospital){m, c, xcalloc(1, sizeof(Net)), xcalloc(1, sizeof(Flow)), factor,
                    xcalloc((size_t)c->n, sizeof(double))};
    net_init(h->net, m, c->theta);
}

static void hospital_close(Hospital *h)
{
    net_free(h->net);
    free(h->net);
    free(h->f);
    free(h->theta);
}

void risk_assess(const Model *m, const Calib *c, double factor, int per_level, int runs,
                 uint64_t seed, Risk *r)
{
    Hospital h;
    memset(r, 0, sizeof *r);
    hospital_open(&h, m, c, factor);
    int dim = 1 + m->n_wards + c->n;
    double *zero = xcalloc((size_t)dim, sizeof *zero);
    r->median_margin = hospital_margin(&h, zero);
    free(zero);
    subset_simulation(hospital_margin, &h, dim, per_level, runs, seed, &r->sub);
    r->z_common = r->sub.mean_u[0];
    for (int w = 0; w < m->n_wards; w++)
        r->z_ward[w] = r->sub.mean_u[1 + w];
    const double *z = r->sub.mean_u + 1 + m->n_wards;
    for (int e = 0; e < m->n_pipes; e++) {
        double t = 0.0;
        for (int j = 0; j <= e; j++)
            t += c->chol[e * c->n + j] * z[j];
        r->z_pipe[e] = t / sqrt(c->cov[e * c->n + e]);
    }
    hospital_close(&h);
}

void risk_free(Risk *r)
{
    free(r->sub.mean_u);
    r->sub.mean_u = NULL;
}

double risk_crude(const Model *m, const Calib *c, double factor, long n, uint64_t seed)
{
    Hospital h;
    Rng rng;
    rng_seed(&rng, seed);
    hospital_open(&h, m, c, factor);
    int dim = 1 + m->n_wards + c->n;
    double *u = xcalloc((size_t)dim, sizeof *u);
    long bad = 0;
    for (long i = 0; i < n; i++) {
        for (int k = 0; k < dim; k++)
            u[k] = rng_normal(&rng);
        bad += hospital_margin(&h, u) <= 0.0;
    }
    free(u);
    hospital_close(&h);
    return (double)bad / (double)n;
}
