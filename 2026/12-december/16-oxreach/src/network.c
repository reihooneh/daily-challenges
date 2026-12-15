/* The whole pipe network at once.
 *
 * Unknowns are psi (scaled squared pressure) at every node. Each pipe carries an
 * increasing function of the psi drop across it, so the flow balance at all nodes
 * is the gradient of one strictly convex function (Birkhoff and Diaz, 1956;
 * Collins et al., 1978). Newton's method on it therefore has a symmetric positive
 * definite matrix and one possible answer. The step is damped using only the sign
 * of the directional derivative, so the convex function itself is never needed.
 */
#include "oxreach.h"

#include <math.h>
#include <string.h>

/* Past its rating a plant's outlet pressure collapses: 10 % over costs a quarter
 * of the absolute pressure. Only DEMAND_PRESSURE solves ever go there. */
#define COLLAPSE ((1.0 - 0.75 * 0.75) / (0.1 * 0.1))

void net_refresh(Net *net)
{
    const Model *m = net->m;
    memset(net->live, 0, sizeof net->live);
    for (int s = 0; s < m->n_sources; s++)
        if (net->src_on[s])
            net->live[m->sources[s].node] = true;
    for (bool grew = true; grew;) {
        grew = false;
        for (int e = 0; e < m->n_pipes; e++) {
            int a = m->pipes[e].a;
            int b = m->pipes[e].b;
            if (net->pipe_on[e] && net->live[a] != net->live[b]) {
                net->live[a] = net->live[b] = true;
                grew = true;
            }
        }
    }
}

void net_set_theta(Net *net, const double *theta)
{
    const Model *m = net->m;
    for (int e = 0; e < m->n_pipes; e++) {
        const Pipe *p = &m->pipes[e];
        net->law[e] = pipe_law(&gas_oxygen, p->bore, p->length + p->fittings, p->rough,
                               m->nodes[p->a].z, m->nodes[p->b].z);
        if (theta)
            net->law[e].c *= exp(theta[e]);
    }
    for (int s = 0; s < m->n_sources; s++) {
        const Source *src = &m->sources[s];
        double set = src->set_kpa + (theta ? theta[m->n_pipes + s] : 0.0) + net->pamb[src->node];
        double low = set - src->droop;
        net->src_set[s] = set;
        net->src_psi[s] = set * set * net->hf[src->node];
        net->src_lin[s] = (set * set - low * low) * net->hf[src->node] / src->sustained;
    }
}

void net_init(Net *net, const Model *m, const double *theta)
{
    net->m = m;
    net->n = m->n_nodes;
    net->n_edges = m->n_pipes + m->n_sources;
    for (int i = 0; i < m->n_nodes; i++) {
        net->hf[i] = height_factor(&gas_oxygen, m->nodes[i].z);
        net->pamb[i] = ambient_kpa(m->nodes[i].z);
    }
    int ea[MAX_PIPES];
    int eb[MAX_PIPES];
    for (int e = 0; e < m->n_pipes; e++) {
        ea[e] = m->pipes[e].a;
        eb[e] = m->pipes[e].b;
        net->pipe_on[e] = m->pipes[e].open;
    }
    for (int s = 0; s < m->n_sources; s++)
        net->src_on[s] = true;
    sky_init(&net->sky, m->n_nodes, m->n_pipes, ea, eb);
    net_refresh(net);
    net_set_theta(net, theta);
}

void net_free(Net *net)
{
    sky_free(&net->sky);
}

void net_demand(const Model *m, double *demand)
{
    memset(demand, 0, (size_t)m->n_nodes * sizeof *demand);
    for (int w = 0; w < m->n_wards; w++)
        demand[m->wards[w].node] = ward_demand(m, w);
}

/* Flow out of a plant for a given psi drop; the non-return valve stops reverse
 * flow. With `collapse` the drop also grows quadratically above the rating. */
static double source_flow(const Net *net, int s, double drop, bool collapse, double *slope)
{
    double lin = net->src_lin[s];
    double cap = net->m->sources[s].sustained;
    if (drop <= 0.0) {
        *slope = 0.0;
        return 0.0;
    }
    double at_cap = lin * cap;
    if (!collapse || drop <= at_cap) {
        *slope = 1.0 / lin;
        return drop / lin;
    }
    double c = COLLAPSE * net->src_psi[s];
    double root = sqrt(at_cap * at_cap + 4.0 * c * (drop - at_cap));
    double t = (root - at_cap) / (2.0 * c);
    *slope = cap / root;
    return cap * (1.0 + t);
}

static double gauge_at(const Net *net, int i, double psi)
{
    return psi > 0.0 ? sqrt(psi / net->hf[i]) - net->pamb[i] : -net->pamb[i];
}

/* Evaluates every flow and the imbalance g (outflow + demand - inflow). */
static double evaluate(const Net *net, const double *x, double ref, const double *demand,
                       DemandMode mode, Flow *f, double *g, double *dserved)
{
    const Model *m = net->m;
    memset(g, 0, (size_t)net->n * sizeof *g);
    for (int e = 0; e < m->n_pipes; e++) {
        int a = m->pipes[e].a;
        int b = m->pipes[e].b;
        f->q[e] = f->slope[e] = 0.0;
        if (!net->pipe_on[e] || !net->live[a])
            continue;
        f->q[e] = pipe_flow(&net->law[e], x[a] - x[b], &f->slope[e]);
        g[a] += f->q[e];
        g[b] -= f->q[e];
    }
    for (int s = 0; s < m->n_sources; s++) {
        int e = m->n_pipes + s;
        int i = m->sources[s].node;
        f->q[e] = f->slope[e] = 0.0;
        if (!net->src_on[s])
            continue;
        f->q[e] = source_flow(net, s, net->src_psi[s] - ref - x[i], mode == DEMAND_PRESSURE,
                              &f->slope[e]);
        g[i] -= f->q[e];
    }
    double worst = 0.0;
    for (int i = 0; i < net->n; i++) {
        dserved[i] = 0.0;
        f->served[i] = 0.0;
        if (!net->live[i])
            continue;
        f->served[i] = demand[i];
        if (mode == DEMAND_PRESSURE && demand[i] > 0.0) {
            double psi = x[i] + ref;
            double p = gauge_at(net, i, psi);
            if (p <= 0.0) {
                f->served[i] = 0.0;
            } else if (p < DEVICE_FULL_KPA) {
                f->served[i] = demand[i] * p / DEVICE_FULL_KPA;
                dserved[i] = demand[i] / DEVICE_FULL_KPA / (2.0 * sqrt(psi * net->hf[i]));
            }
        }
        g[i] += f->served[i];
        if (fabs(g[i]) > worst)
            worst = fabs(g[i]);
    }
    return worst;
}

static bool factorise(Net *net, const Flow *f, const double *dserved)
{
    const Model *m = net->m;
    Skyline *k = &net->sky;
    sky_clear(k);
    for (int i = 0; i < net->n; i++)
        sky_add(k, i, i, net->live[i] ? dserved[i] + 1e-13 : 1.0);
    for (int e = 0; e < m->n_pipes; e++) {
        if (f->slope[e] == 0.0)
            continue;
        sky_add(k, m->pipes[e].a, m->pipes[e].a, f->slope[e]);
        sky_add(k, m->pipes[e].b, m->pipes[e].b, f->slope[e]);
        sky_add(k, m->pipes[e].a, m->pipes[e].b, -f->slope[e]);
    }
    for (int s = 0; s < m->n_sources; s++)
        sky_add(k, m->sources[s].node, m->sources[s].node, f->slope[m->n_pipes + s]);
    return sky_factor(k);
}

bool net_solve(Net *net, const double *demand, DemandMode mode, Flow *f)
{
    const Model *m = net->m;
    int n = net->n;
    double x[MAX_NODES] = {0};
    double trial[MAX_NODES] = {0};
    double g[MAX_NODES] = {0};
    double step[MAX_NODES] = {0};
    double ds[MAX_NODES] = {0};

    /* Work relative to the strongest source so that tiny drops keep their digits. */
    double ref = 0.0;
    double total = 0.0;
    for (int s = 0; s < m->n_sources; s++)
        if (net->src_on[s] && net->src_psi[s] > ref)
            ref = net->src_psi[s];
    for (int i = 0; i < n; i++)
        if (net->live[i])
            total += demand[i];
    for (int i = 0; i < n; i++)
        x[i] = net->live[i] ? -0.01 * ref : 0.0;

    double tol = 1e-7 + 1e-10 * total;
    double worst = evaluate(net, x, ref, demand, mode, f, g, ds);
    f->converged = false;
    for (f->iterations = 0; f->iterations < 200; f->iterations++) {
        if (worst <= tol) {
            f->converged = true;
            break;
        }
        if (!factorise(net, f, ds))
            break;
        sky_solve(&net->sky, g, step);
        double before = 0.0;
        for (int i = 0; i < n; i++)
            if (net->live[i])
                before += g[i] * step[i];
        double t = 1.0;
        double w = worst;
        for (int half = 0; half < 60; half++, t *= 0.5) {
            for (int i = 0; i < n; i++)
                trial[i] = net->live[i] ? x[i] - t * step[i] : 0.0;
            w = evaluate(net, trial, ref, demand, mode, f, g, ds);
            double after = 0.0;
            for (int i = 0; i < n; i++)
                if (net->live[i])
                    after += g[i] * step[i];
            /* convex: while the slope along the step has not turned, we only went down */
            if (w <= tol || after >= -0.1 * before)
                break;
        }
        memcpy(x, trial, (size_t)n * sizeof *x);
        /* rounding floor on very large bores */
        if (w < 1e-4 && w >= worst) {
            f->converged = true;
            break;
        }
        worst = w;
    }
    if (!factorise(net, f, ds))
        f->converged = false;
    for (int i = 0; i < n; i++) {
        f->psi[i] = net->live[i] ? x[i] + ref : 0.0;
        f->gauge[i] = net->live[i] ? gauge_at(net, i, f->psi[i]) : 0.0;
    }
    return f->converged;
}

void net_influence(const Net *net, int node, double *lambda)
{
    double b[MAX_NODES] = {0};
    b[node] = net->live[node] ? 1.0 : 0.0;
    sky_solve(&net->sky, b, lambda);
}

void net_adjoint(const Net *net, const Flow *f, int node, double *dd)
{
    double scale = f->psi[node] > 0.0 ? -0.5 / sqrt(f->psi[node] * net->hf[node]) : 0.0;
    net_influence(net, node, dd);
    for (int i = 0; i < net->n; i++)
        dd[i] *= scale;
}

void net_adjoint_theta(const Net *net, const Flow *f, const double *dd, double *dt)
{
    const Model *m = net->m;
    for (int e = 0; e < m->n_pipes; e++) {
        int a = m->pipes[e].a;
        int b = m->pipes[e].b;
        dt[e] = -(dd[a] - dd[b]) * (f->psi[a] - f->psi[b]) * f->slope[e];
    }
    for (int s = 0; s < m->n_sources; s++) {
        int e = m->n_pipes + s;
        const Source *src = &m->sources[s];
        double hf = net->hf[src->node];
        double dq = f->slope[e] * 2.0 * hf *
                    (net->src_set[s] - f->q[e] / src->sustained * src->droop);
        dt[e] = -dd[src->node] * dq;
    }
}

bool net_is_tree(const Net *net)
{
    const Model *m = net->m;
    int sources = 0;
    int nodes = 0;
    int pipes = 0;
    for (int s = 0; s < m->n_sources; s++)
        sources += net->src_on[s];
    for (int i = 0; i < net->n; i++)
        nodes += net->live[i];
    for (int e = 0; e < m->n_pipes; e++)
        pipes += net->pipe_on[e] && net->live[m->pipes[e].a];
    return sources == 1 && pipes == nodes - 1;
}

int worst_ward(const Model *m, const Net *net, const Flow *f, double *margin)
{
    int worst = 0;
    double low = INFINITY;
    for (int w = 0; w < m->n_wards; w++) {
        int i = m->wards[w].node;
        double p = net->live[i] ? f->gauge[i] : 0.0;
        if (p < low) {
            low = p;
            worst = w;
        }
    }
    if (margin)
        *margin = low - m->line_min;
    return worst;
}
