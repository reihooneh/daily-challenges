/* Learn the real pipes from load tests.
 *
 * Old pipe is rarely as drawn. Each pipe gets a log friction multiplier and each
 * plant a set-point error, with normal priors. A load test (draw so many litres a
 * minute here, read the gauge there) is one nonlinear measurement of them. The
 * posterior mode comes from damped Gauss-Newton in measurement space: there are
 * far fewer tests than pipes, so each step only factors a tests x tests matrix.
 * Jacobian rows are adjoint solves. The posterior is the Laplace approximation.
 */
#include "oxreach.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

static void test_demand(const Model *m, const LoadTest *t, double *d)
{
    net_demand(m, d);
    for (int i = 0; i < m->n_nodes; i++)
        d[i] *= t->background;
    d[m->wards[t->flow_ward].node] += t->flow;
}

/* Predictions h(theta) and, if jac is given, the rows dh/dtheta. */
static void predict(const Model *m, Net *net, const double *theta, double *h, double *jac)
{
    int n = m->n_pipes + m->n_sources;
    double d[MAX_NODES] = {0};
    double dd[MAX_NODES];
    Flow *f = xcalloc(1, sizeof *f);
    net_set_theta(net, theta);
    for (int k = 0; k < m->n_tests; k++) {
        test_demand(m, &m->tests[k], d);
        net_solve(net, d, DEMAND_FIXED, f);
        int node = m->wards[m->tests[k].read_ward].node;
        h[k] = f->gauge[node];
        if (jac) {
            net_adjoint(net, f, node, dd);
            net_adjoint_theta(net, f, dd, jac + (size_t)k * (size_t)n);
        }
    }
    free(f);
}

static double prior_var(const Model *m, int i)
{
    double sd = i < m->n_pipes ? m->sd_pipe : m->sd_set;
    return sd * sd;
}

static double objective(const Model *m, const double *theta, const double *h)
{
    double sum = 0.0;
    for (int k = 0; k < m->n_tests; k++) {
        double z = (m->tests[k].reading - h[k]) / m->tests[k].sd;
        sum += z * z;
    }
    for (int i = 0; i < m->n_pipes + m->n_sources; i++)
        sum += theta[i] * theta[i] / prior_var(m, i);
    return sum;
}

/* S = J P J' + R, factored in place. */
static void innovation(const Model *m, const double *jac, double *s)
{
    int t = m->n_tests;
    int n = m->n_pipes + m->n_sources;
    for (int a = 0; a < t; a++)
        for (int b = 0; b <= a; b++) {
            double v = a == b ? m->tests[a].sd * m->tests[a].sd : 0.0;
            for (int i = 0; i < n; i++)
                v += jac[a * n + i] * prior_var(m, i) * jac[b * n + i];
            s[a * t + b] = s[b * t + a] = v;
        }
    chol_dense(s, t);
}

void calibrate(const Model *m, Calib *c)
{
    int n = m->n_pipes + m->n_sources;
    int t = m->n_tests;
    size_t nn = (size_t)n * (size_t)n;
    memset(c, 0, sizeof *c);
    c->n = n;
    c->theta = xcalloc((size_t)n, sizeof *c->theta);
    c->cov = xcalloc(nn, sizeof *c->cov);
    c->chol = xcalloc(nn, sizeof *c->chol);
    c->p_value = 1.0;
    c->converged = true;
    for (int i = 0; i < n; i++)
        c->cov[i * n + i] = prior_var(m, i);

    if (t > 0) {
        Net *net = xcalloc(1, sizeof *net);
        net_init(net, m, NULL);
        double *jac = xcalloc((size_t)t * (size_t)n, sizeof *jac);
        double *s = xcalloc((size_t)t * (size_t)t, sizeof *s);
        double *next = xcalloc((size_t)n, sizeof *next);
        double *trial = xcalloc((size_t)n, sizeof *trial);
        double h[MAX_TESTS];
        double rhs[MAX_TESTS];
        double v[MAX_TESTS];
        predict(m, net, c->theta, h, jac);
        double cost = objective(m, c->theta, h);
        c->converged = false;
        for (c->iterations = 1; c->iterations <= 50 && !c->converged; c->iterations++) {
            innovation(m, jac, s);
            for (int k = 0; k < t; k++) {
                rhs[k] = m->tests[k].reading - h[k];
                for (int i = 0; i < n; i++)
                    rhs[k] += jac[k * n + i] * c->theta[i];
            }
            chol_solve(s, t, rhs, v);
            for (int i = 0; i < n; i++) {
                next[i] = 0.0;
                for (int k = 0; k < t; k++)
                    next[i] += prior_var(m, i) * jac[k * n + i] * v[k];
            }
            double size = 1.0;
            double now = cost;
            for (int half = 0; half < 30; half++, size *= 0.5) {
                for (int i = 0; i < n; i++)
                    trial[i] = c->theta[i] + size * (next[i] - c->theta[i]);
                predict(m, net, trial, h, NULL);
                now = objective(m, trial, h);
                if (now <= cost)
                    break;
            }
            /* at the bottom, rounding can make every trial a hair worse: stay put */
            c->converged = now > cost || cost - now < 1e-10 * (1.0 + cost);
            if (now <= cost) {
                memcpy(c->theta, trial, (size_t)n * sizeof *trial);
                cost = now;
            }
            predict(m, net, c->theta, h, jac);
        }
        c->iterations--;
        /* posterior covariance P - P J' S^-1 J P, one test at a time through S's factor */
        innovation(m, jac, s);
        double *u = xcalloc((size_t)t * (size_t)n, sizeof *u);
        for (int k = 0; k < t; k++)
            for (int i = 0; i < n; i++) {
                double x = jac[k * n + i] * prior_var(m, i);
                for (int j = 0; j < k; j++)
                    x -= s[k * t + j] * u[j * n + i];
                u[k * n + i] = x / s[k * t + k];
            }
        for (int a = 0; a < n; a++)
            for (int b = 0; b < n; b++)
                for (int k = 0; k < t; k++)
                    c->cov[a * n + b] -= u[k * n + a] * u[k * n + b];
        /* largest normalised residual: each misfit over the spread it should have */
        double *inv = xcalloc((size_t)t * (size_t)t, sizeof *inv);
        chol_inverse(s, t, inv);
        for (int k = 0; k < t; k++) {
            c->predicted[k] = h[k];
            double r = m->tests[k].sd * m->tests[k].sd;
            c->residual_z[k] = (m->tests[k].reading - h[k]) / (r * sqrt(inv[k * t + k]));
        }
        c->chi2 = cost;
        c->p_value = chi2_sf(cost, t);
        free(inv);
        free(u);
        free(jac);
        free(s);
        free(next);
        free(trial);
        net_free(net);
        free(net);
    }
    memcpy(c->chol, c->cov, nn * sizeof *c->cov);
    if (!chol_dense(c->chol, n)) {
        memcpy(c->chol, c->cov, nn * sizeof *c->cov);
        for (int i = 0; i < n; i++)
            c->chol[i * n + i] += 1e-9 * prior_var(m, i);
        if (!chol_dense(c->chol, n))
            c->converged = false;
    }
}

void calib_free(Calib *c)
{
    free(c->theta);
    free(c->cov);
    free(c->chol);
    memset(c, 0, sizeof *c);
}

static double quad(const Calib *c, const double *a, const double *b)
{
    double sum = 0.0;
    for (int i = 0; i < c->n; i++) {
        double row = 0.0;
        for (int j = 0; j < c->n; j++)
            row += c->cov[i * c->n + j] * b[j];
        sum += a[i] * row;
    }
    return sum;
}

static int by_gain(const void *pa, const void *pb)
{
    const TestPlan *a = pa;
    const TestPlan *b = pb;
    if (a->safe != b->safe)
        return a->safe ? -1 : 1;
    return (a->sd_after > b->sd_after) - (a->sd_after < b->sd_after);
}

int next_tests(const Model *m, const Calib *c, double gauge_sd, TestPlan *out, int max_out)
{
    static const double flows[] = {40, 100, 275}; /* usual load-test orifices, L/min */
    Net *net = xcalloc(1, sizeof *net);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    double dd[MAX_NODES];
    double *goal = xcalloc((size_t)c->n, sizeof *goal);
    double *goal_cov = xcalloc((size_t)c->n, sizeof *goal_cov);
    double *row = xcalloc((size_t)c->n, sizeof *row);
    TestPlan *all = xcalloc((size_t)m->n_wards * 3, sizeof *all);
    int n_all = 0;

    net_init(net, m, c->theta);
    net_demand(m, d);
    net_solve(net, d, DEMAND_FIXED, f);
    int weak = worst_ward(m, net, f, NULL);
    net_adjoint(net, f, m->wards[weak].node, dd);
    net_adjoint_theta(net, f, dd, goal);
    double before = quad(c, goal, goal);
    for (int i = 0; i < c->n; i++)
        for (int j = 0; j < c->n; j++)
            goal_cov[i] += c->cov[i * c->n + j] * goal[j];

    for (int w = 0; w < m->n_wards; w++)
        for (int q = 0; q < 3; q++) {
            if (!net->live[m->wards[w].node])
                continue;
            TestPlan t = {.flow_ward = w, .read_ward = w, .flow = flows[q],
                          .sd_before = sqrt(before), .sd_after = INFINITY};
            net_demand(m, d);
            d[m->wards[w].node] += flows[q];
            net_solve(net, d, DEMAND_FIXED, f);
            double margin;
            worst_ward(m, net, f, &margin);
            t.lowest = margin + m->line_min;
            t.safe = margin >= 0.0;
            for (int s = 0; s < m->n_sources; s++)
                t.safe = t.safe && f->q[m->n_pipes + s] <= m->sources[s].sustained;
            for (int r = 0; r < m->n_wards; r++) {
                if (!net->live[m->wards[r].node])
                    continue;
                net_adjoint(net, f, m->wards[r].node, dd);
                net_adjoint_theta(net, f, dd, row);
                double cross = 0.0;
                for (int i = 0; i < c->n; i++)
                    cross += row[i] * goal_cov[i];
                double after = before - cross * cross /
                                            (quad(c, row, row) + gauge_sd * gauge_sd);
                after = sqrt(fmax(after, 0.0));
                if (after < t.sd_after) {
                    t.sd_after = after;
                    t.read_ward = r;
                }
            }
            all[n_all++] = t;
        }
    qsort(all, (size_t)n_all, sizeof *all, by_gain);
    int n = n_all < max_out ? n_all : max_out;
    memcpy(out, all, (size_t)n * sizeof *out);
    free(all);
    free(row);
    free(goal_cov);
    free(goal);
    net_free(net);
    free(net);
    free(f);
    return n;
}
