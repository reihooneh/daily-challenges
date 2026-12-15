/* Room air, single failures and what to build. */
#include "oxreach.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* ---- oxygen building up in the room ------------------------------------ */

#define AIR_O2 0.2095

static double fresh_air(const Ward *w) /* useful fresh air, L/min */
{
    return w->volume * 1000.0 * w->ach / 60.0 * w->mixing;
}

/* Well-mixed steady state. Nearly all oxygen given ends up in the room; what
 * patients consume (about 0.25 L/min each) is ignored, which errs on the safe side. */
double room_o2(const Ward *w, double flow)
{
    double air = fresh_air(w);
    return air > 0.0 ? (AIR_O2 * air + flow) / (air + flow) : AIR_O2;
}

double room_minutes_to(const Ward *w, double flow, double limit)
{
    double end = room_o2(w, flow);
    if (end <= limit)
        return INFINITY;
    double tau = w->volume * 1000.0 / (fresh_air(w) + flow);
    return tau * log((end - AIR_O2) / (end - limit));
}

double room_ach_needed(const Ward *w, double flow, double limit)
{
    double air = flow * (1.0 - limit) / (limit - AIR_O2);
    return air * 60.0 / (w->volume * 1000.0 * w->mixing);
}

/* ---- every single failure ---------------------------------------------- */

static int by_harm(const void *pa, const void *pb)
{
    const Outage *a = pa;
    const Outage *b = pb;
    if (a->beds_dark != b->beds_dark)
        return b->beds_dark - a->beds_dark;
    if (fabs(a->short_flow - b->short_flow) > 1e-6)
        return a->short_flow < b->short_flow ? 1 : -1;
    if (a->wards_low != b->wards_low)
        return b->wards_low - a->wards_low;
    if (a->worst != b->worst)
        return a->worst < b->worst ? -1 : 1;
    if (a->is_source != b->is_source)
        return a->is_source ? -1 : 1;
    return a->index - b->index;
}

int contingency(const Model *m, const double *theta, Outage *out)
{
    Net *net = xcalloc(1, sizeof *net);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    net_init(net, m, theta);
    net_demand(m, d);
    int n = 0;
    for (int e = 0; e < m->n_pipes + m->n_sources; e++) {
        bool is_source = e >= m->n_pipes;
        int i = is_source ? e - m->n_pipes : e;
        bool *on = is_source ? &net->src_on[i] : &net->pipe_on[i];
        if (!*on)
            continue;
        *on = false;
        net_refresh(net);
        net_solve(net, d, DEMAND_PRESSURE, f);
        Outage o = {.is_source = is_source, .index = i, .worst = INFINITY};
        for (int w = 0; w < m->n_wards; w++) {
            int node = m->wards[w].node;
            o.short_flow += d[node] - f->served[node];
            if (!net->live[node]) {
                o.beds_dark += m->wards[w].beds;
                continue;
            }
            o.wards_low += f->gauge[node] < m->line_min;
            o.worst = fmin(o.worst, f->gauge[node]);
        }
        out[n++] = o;
        *on = true;
    }
    qsort(out, (size_t)n, sizeof *out, by_harm);
    net_free(net);
    free(net);
    free(f);
    return n;
}

/* ---- upgrades ---------------------------------------------------------- */

void model_apply(const Model *m, unsigned mask, const double *theta, Model *out,
                 double *theta_out)
{
    *out = *m;
    if (theta)
        memcpy(theta_out, theta, (size_t)m->n_pipes * sizeof *theta);
    for (int i = 0; i < m->n_options; i++) {
        const Option *o = &m->options[i];
        if (!(mask >> i & 1u))
            continue;
        if (o->kind == OPT_PIPE) {
            if (theta)
                theta_out[out->n_pipes] = 0.0;
            out->pipes[out->n_pipes++] = o->pipe;
        } else if (o->kind == OPT_BORE) {
            out->pipes[o->target].bore = o->value;
            if (theta)
                theta_out[o->target] = 0.0; /* new pipe, as drawn */
        } else {
            /* sold as a complete plant, vaporisers included */
            out->sources[o->target].capacity = o->value;
            out->sources[o->target].sustained = o->value;
        }
    }
    if (theta)
        memcpy(theta_out + out->n_pipes, theta + m->n_pipes,
               (size_t)m->n_sources * sizeof *theta);
}

static int by_cost(const void *pa, const void *pb)
{
    const Upgrade *a = pa;
    const Upgrade *b = pb;
    if (a->cost != b->cost)
        return a->cost < b->cost ? -1 : 1;
    if (a->capacity != b->capacity)
        return b->capacity - a->capacity;
    return (a->margin < b->margin) - (a->margin > b->margin);
}

int upgrade_front(const Model *m, const double *theta, int therapy, double budget, Upgrade *out,
                  int max_out, int *tried)
{
    Model *with = xcalloc(1, sizeof *with);
    Net *net = xcalloc(1, sizeof *net);
    double *th = xcalloc(MAX_EDGES, sizeof *th);
    Upgrade *all = xcalloc((size_t)1 << m->n_options, sizeof *all);
    int n = 0;
    bool late = false;
    clock_t start = clock();
    for (unsigned mask = 0; mask < 1u << m->n_options && !late; mask++) {
        double cost = 0.0;
        bool clash = false;
        for (int i = 0; i < m->n_options; i++) {
            if (!(mask >> i & 1u))
                continue;
            cost += m->options[i].cost;
            for (int j = 0; j < i; j++) /* two sizes for one pipe or plant */
                clash |= (mask >> j & 1u) && m->options[i].kind != OPT_PIPE &&
                         m->options[i].kind == m->options[j].kind &&
                         m->options[i].target == m->options[j].target;
        }
        if (clash || cost > budget)
            continue;
        model_apply(m, mask, theta, with, th);
        net_init(net, with, theta ? th : NULL);
        Surge s;
        surge_max(net, therapy, &s);
        net_free(net);
        late = (double)(clock() - start) / CLOCKS_PER_SEC > UPGRADE_SECONDS;
        all[n++] = (Upgrade){mask, cost, s.base_ok ? s.total : -1, s.margin, s.proven};
    }
    qsort(all, (size_t)n, sizeof *all, by_cost);
    int kept = 0;
    int best = -2;
    for (int i = 0; i < n && kept < max_out; i++)
        if (all[i].capacity > best) {
            best = all[i].capacity;
            out[kept++] = all[i];
        }
    if (tried)
        *tried = late ? -n : n;
    free(all);
    free(th);
    free(net);
    free(with);
    return kept;
}
