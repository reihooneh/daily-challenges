/* How many more patients can the pipes carry, and where should they go?
 *
 * Whole patients are placed in wards, n_w each. The constraints come from a
 * nonlinear network, but the set of safe placements has two useful properties:
 * adding a patient never helps anyone's pressure, and on a tree network the
 * region is convex (see gas.c). So it can be wrapped in straight cuts:
 *
 *   1. solve a linear programme for the best fractional plan under the cuts so far;
 *   2. solve the real network there. If a bed is below the limit, walk from today's
 *      demand towards the plan until the first bed fails, and add the tangent at that
 *      point (the extended supporting hyperplane method of Kronqvist, Lundell and
 *      Westerlund, 2016). Adjoint solves give each tangent for one back-substitution;
 *   3. repeat until the fractional optimum is pinned down, then branch on wards whose
 *      share is not whole, adding cuts whenever a whole plan fails the real network.
 *
 * Plans are only ever accepted after a full network solve, so an answer is always
 * safe. Every linear programme is an upper bound, so when the two meet the plan is
 * the best there is. On ringed networks convexity is not guaranteed, and the result
 * is reported as "best found" rather than proven.
 */
#include "oxreach.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { MAX_CUTS = 400, NODE_LIMIT = 1500, ANY = 1 << 20 };

typedef struct {
    double a[MAX_WARDS];
    double b;
} Cut;

typedef struct {
    Net *net;
    const Model *m;
    double flow;        /* per extra patient */
    double base[MAX_NODES];
    double lim_psi[MAX_WARDS];
    double limit_kpa;
    int upper[MAX_WARDS];
    Cut *cuts;
    int n_cuts;
    int solves;
    Flow f;
} Problem;

typedef struct {
    double lo[MAX_WARDS], hi[MAX_WARDS];
} Box;

typedef struct {
    Problem *p;
    int target; /* stop once this many are placed */
    int best;
    int best_x[MAX_WARDS];
    int nodes;
    bool gave_up;
} Search;

int room_headroom(const Model *m, int w, int therapy)
{
    const Ward *wd = &m->wards[w];
    int free_beds = wd->beds - (int)ceil(ward_patients(m, w));
    if (free_beds > wd->accepts)
        free_beds = wd->accepts;
    if (wd->volume <= 0.0)
        return free_beds;
    int n = 0;
    while (n < free_beds &&
           room_o2(wd, ward_demand(m, w) + (n + 1) * m->therapy_flow[therapy]) <= m->o2_limit)
        n++;
    return n;
}

static void solve_at(Problem *p, const double *x)
{
    double d[MAX_NODES] = {0};
    memcpy(d, p->base, sizeof d);
    for (int w = 0; w < p->m->n_wards; w++)
        d[p->m->wards[w].node] += x[w] * p->flow;
    net_solve(p->net, d, DEMAND_FIXED, &p->f);
    p->solves++;
}

/* Violation of ward w's limit in psi units, positive when too low. */
static double ward_gap(const Problem *p, int w)
{
    int i = p->m->wards[w].node;
    return p->net->live[i] ? p->lim_psi[w] - p->f.psi[i] : -INFINITY;
}

static double source_gap(const Problem *p, int s)
{
    return p->f.q[p->m->n_pipes + s] - p->m->sources[s].sustained;
}

static bool violated(const Problem *p, bool *by_plant)
{
    bool bad = !p->f.converged;
    if (by_plant)
        *by_plant = false;
    for (int s = 0; s < p->m->n_sources; s++)
        if (source_gap(p, s) > 1e-6) {
            bad = true;
            if (by_plant)
                *by_plant = true;
        }
    for (int w = 0; w < p->m->n_wards; w++)
        if (ward_gap(p, w) > 1e-6 * p->lim_psi[w])
            bad = true;
    return bad;
}

static bool push_cut(Problem *p, const double *a, double b)
{
    if (p->n_cuts == MAX_CUTS)
        return false;
    Cut *c = &p->cuts[p->n_cuts];
    double top = 0.0;
    for (int w = 0; w < p->m->n_wards; w++)
        top = fmax(top, a[w]);
    if (top <= 0.0)
        return false;
    for (int w = 0; w < p->m->n_wards; w++)
        c->a[w] = fmax(a[w] / top, 0.0);
    c->b = b / top;
    p->n_cuts++;
    return true;
}

/* Tangents of every violated limit at the point just solved. */
static void add_tangents(Problem *p, const double *x)
{
    const Model *m = p->m;
    double lambda[MAX_NODES];
    double a[MAX_WARDS];
    for (int w = 0; w < m->n_wards; w++) {
        double gap = ward_gap(p, w);
        if (gap <= 0.0)
            continue;
        net_influence(p->net, m->wards[w].node, lambda);
        double b = -gap;
        for (int v = 0; v < m->n_wards; v++) {
            a[v] = p->flow * lambda[m->wards[v].node];
            b += a[v] * x[v];
        }
        push_cut(p, a, b);
    }
    for (int s = 0; s < m->n_sources; s++) {
        double gap = source_gap(p, s);
        if (gap <= 0.0)
            continue;
        net_influence(p->net, m->sources[s].node, lambda);
        double b = -gap;
        for (int v = 0; v < m->n_wards; v++) {
            a[v] = p->flow * p->f.slope[m->n_pipes + s] * lambda[m->wards[v].node];
            b += a[v] * x[v];
        }
        push_cut(p, a, b);
    }
}

/* The best fractional plan inside a box under every cut at once. Primal simplex on a
 * dictionary. Cuts have no negative coefficients, so the box's lower corner is either
 * a starting vertex or proof that the box is empty. Returns the total, or -1. */
static double fractional(const Problem *p, const Box *box, double *x)
{
    int n = p->m->n_wards;
    int rows = p->n_cuts + n;
    int wide = n + 1;
    double base = 0.0;
    double *t = xcalloc((size_t)(rows + 1) * (size_t)wide, sizeof *t);
    int *basic = xcalloc((size_t)rows, sizeof *basic); /* who sits in each row */
    int *loose = xcalloc((size_t)n, sizeof *loose);    /* who sits in each column */
    bool empty = false;
#define T(r, c) t[(r) * wide + (c)]
    for (int r = 0; r < rows; r++) {
        basic[r] = n + r;
        if (r >= p->n_cuts) {
            int w = r - p->n_cuts;
            T(r, w) = 1.0;
            T(r, n) = box->hi[w] - box->lo[w];
            continue;
        }
        double left = p->cuts[r].b;
        for (int w = 0; w < n; w++) {
            T(r, w) = p->cuts[r].a[w];
            left -= p->cuts[r].a[w] * box->lo[w];
        }
        empty |= left < -1e-7;
        T(r, n) = fmax(left, 0.0);
    }
    for (int w = 0; w < n; w++) {
        loose[w] = w;
        base += box->lo[w];
        T(rows, w) = 1.0; /* value of each column */
    }
    for (int iter = 0; iter < 5000 && !empty; iter++) {
        int c = -1;
        for (int w = 0; w < n; w++) {
            if (T(rows, w) <= 1e-9)
                continue;
            /* steepest first, then Bland's rule so it cannot cycle */
            if (c < 0 || (iter < 500 ? T(rows, w) > T(rows, c) : loose[w] < loose[c]))
                c = w;
        }
        if (c < 0)
            break;
        int r = -1;
        double best = INFINITY;
        for (int i = 0; i < rows; i++) {
            if (T(i, c) <= 1e-10)
                continue;
            double ratio = T(i, n) / T(i, c);
            if (ratio < best - 1e-12 || (ratio <= best + 1e-12 && r >= 0 && basic[i] < basic[r])) {
                best = ratio;
                r = i;
            }
        }
        if (r < 0)
            break;
        double pivot = 1.0 / T(r, c);
        for (int j = 0; j < wide; j++)
            if (j != c)
                T(r, j) *= pivot;
        T(r, c) = pivot;
        for (int i = 0; i <= rows; i++) {
            double f = T(i, c);
            if (i == r || f == 0.0)
                continue;
            for (int j = 0; j < wide; j++)
                if (j != c)
                    T(i, j) -= f * T(r, j);
            T(i, c) = -f * pivot;
        }
        int swap = basic[r];
        basic[r] = loose[c];
        loose[c] = swap;
    }
    memcpy(x, box->lo, (size_t)n * sizeof *x);
    for (int r = 0; r < rows; r++)
        if (basic[r] < n)
            x[basic[r]] += T(r, n);
    double total = empty ? -1.0 : base - T(rows, n);
#undef T
    free(t);
    free(basic);
    free(loose);
    return total;
}

/* Adds cuts that rule out the failing plan x. False if none could be added. */
static bool cut_at(Problem *p, const double *x)
{
    const Model *m = p->m;
    double z[MAX_WARDS] = {0};
    double lo = 0.0;
    double hi = 1.0;
    if (p->n_cuts + m->n_wards + m->n_sources > MAX_CUTS)
        return false;
    for (int i = 0; i < 12; i++) {
        double t = 0.5 * (lo + hi);
        for (int w = 0; w < m->n_wards; w++)
            z[w] = t * x[w];
        solve_at(p, z);
        if (violated(p, NULL))
            hi = t;
        else
            lo = t;
    }
    int before = p->n_cuts;
    for (int w = 0; w < m->n_wards; w++)
        z[w] = hi * x[w];
    solve_at(p, z);
    add_tangents(p, z);
    for (int c = before; c < p->n_cuts; c++) {
        double v = -p->cuts[c].b;
        for (int w = 0; w < m->n_wards; w++)
            v += p->cuts[c].a[w] * x[w];
        if (v > 1e-9)
            return true;
    }
    solve_at(p, x); /* only on rings: cut at the plan itself */
    before = p->n_cuts;
    if (p->n_cuts + m->n_wards + m->n_sources <= MAX_CUTS)
        add_tangents(p, x);
    return p->n_cuts > before;
}

static bool plan_works(Problem *p, const int *plan)
{
    double x[MAX_WARDS] = {0};
    for (int w = 0; w < p->m->n_wards; w++)
        x[w] = plan[w];
    solve_at(p, x);
    return !violated(p, NULL);
}

/* Turn a fractional plan into whole patients: round down, step back if that still
 * fails, then add single patients wherever the real network allows. */
static void try_plan(Search *s, const double *x)
{
    Problem *p = s->p;
    int n = p->m->n_wards;
    int plan[MAX_WARDS] = {0};
    int sum = 0;
    for (int w = 0; w < n; w++) {
        plan[w] = (int)floor(x[w] + 1e-6);
        sum += plan[w];
    }
    while (sum > 0 && !plan_works(p, plan)) {
        int top = 0;
        for (int w = 1; w < n; w++)
            if (plan[w] > plan[top])
                top = w;
        plan[top]--;
        sum--;
    }
    bool full[MAX_WARDS] = {false};
    while (sum < s->target) {
        int pick = -1; /* the ward that lost most to rounding goes first */
        for (int w = 0; w < n; w++)
            if (!full[w] && plan[w] < p->upper[w] &&
                (pick < 0 || x[w] - plan[w] > x[pick] - plan[pick]))
                pick = w;
        if (pick < 0)
            break;
        plan[pick]++;
        if (plan_works(p, plan)) {
            sum++;
        } else {
            plan[pick]--;
            full[pick] = true; /* monotone: it will not fit later either */
        }
    }
    if (sum > s->best) {
        s->best = sum;
        memcpy(s->best_x, plan, (size_t)n * sizeof *plan);
    }
}

static void branch(Search *s, Box box)
{
    Problem *p = s->p;
    double x[MAX_WARDS] = {0};
    for (;;) {
        if (s->best >= s->target)
            return;
        if (s->nodes++ >= NODE_LIMIT) {
            s->gave_up = true;
            return;
        }
        double value = fractional(p, &box, x);
        if ((int)floor(value + 1e-6) <= s->best)
            return;
        int split = -1;
        double most = 1e-6;
        for (int w = 0; w < p->m->n_wards; w++) {
            double off = fabs(x[w] - round(x[w]));
            if (off > most) {
                most = off;
                split = w;
            }
        }
        if (split >= 0) {
            if (s->nodes % 8 == 1)
                try_plan(s, x);
            Box up = box;
            box.hi[split] = floor(x[split]);
            up.lo[split] = box.hi[split] + 1.0;
            branch(s, up);
            continue; /* then the lower half, here */
        }
        for (int w = 0; w < p->m->n_wards; w++)
            x[w] = round(x[w]);
        solve_at(p, x);
        if (!violated(p, NULL)) {
            s->best = (int)lround(value);
            for (int w = 0; w < p->m->n_wards; w++)
                s->best_x[w] = (int)x[w];
            return;
        }
        if (!cut_at(p, x)) {
            s->gave_up = true;
            return;
        }
    }
}

static void problem_init(Problem *p, Net *net, int therapy, double margin, int most)
{
    const Model *m = net->m;
    p->net = net;
    p->m = m;
    p->flow = m->therapy_flow[therapy];
    p->n_cuts = 0;
    net_demand(m, p->base);
    p->limit_kpa = m->line_min + margin;
    for (int w = 0; w < m->n_wards; w++) {
        int i = m->wards[w].node;
        double abs_kpa = p->limit_kpa + net->pamb[i];
        p->lim_psi[w] = abs_kpa * abs_kpa * net->hf[i];
    }
    /* Everything drawn comes out of some plant, so total flow is one exact cut. */
    double cap = 0.0;
    double total = 0.0;
    double a[MAX_WARDS] = {0};
    for (int s = 0; s < m->n_sources; s++)
        cap += net->src_on[s] ? m->sources[s].sustained : 0.0;
    for (int i = 0; i < m->n_nodes; i++)
        total += net->live[i] ? p->base[i] : 0.0;
    for (int w = 0; w < m->n_wards; w++)
        a[w] = p->flow;
    push_cut(p, a, cap - total);
    for (int w = 0; w < m->n_wards; w++)
        a[w] = 1.0;
    push_cut(p, a, most);
}

/* Extra patients ward w could take on its own, and what stops it there. */
static int alone(Problem *p, int w, int most, const char **why)
{
    double x[MAX_WARDS] = {0};
    int lo = 0;
    int hi = most + 1;
    bool plant = false;
    while (hi - lo > 1) {
        int mid = hi == most + 1 ? most : (lo + hi) / 2;
        bool by_plant;
        x[w] = mid;
        solve_at(p, x);
        if (violated(p, &by_plant)) {
            hi = mid;
            plant = by_plant;
        } else {
            lo = mid;
        }
    }
    if (lo < most && why)
        *why = plant ? "plant" : "pressure";
    return lo;
}

/* Fills alloc, the total and a bound nothing can beat; true if the two met. */
static bool optimise(Problem *p, int target, int *alloc, int *total, int *bound)
{
    int n = p->m->n_wards;
    double x[MAX_WARDS] = {0};
    Box box = {{0}, {0}};
    Search *s = xcalloc(1, sizeof *s);
    s->p = p;
    s->best = -1;
    for (int w = 0; w < n; w++)
        box.hi[w] = p->upper[w];
    double value = 0.0;
    for (int round = 0; round < 60; round++) { /* pin down the fractional optimum */
        value = fractional(p, &box, x);
        solve_at(p, x);
        if (!violated(p, NULL) || !cut_at(p, x))
            break;
    }
    *bound = (int)floor(fmax(value, 0.0) + 1e-6);
    s->target = *bound < target ? *bound : target;
    try_plan(s, x);
    branch(s, box);
    if (!s->gave_up && s->best < s->target)
        *bound = s->best;
    memcpy(alloc, s->best_x, (size_t)n * sizeof *alloc);
    *total = s->best;
    free(s);
    return *total >= target || *total == *bound;
}

static void finish(Problem *p, Surge *s)
{
    double x[MAX_WARDS] = {0};
    for (int w = 0; w < p->m->n_wards; w++)
        x[w] = s->alloc[w];
    solve_at(p, x);
    s->margin = INFINITY;
    for (int w = 0; w < p->m->n_wards; w++) {
        int i = p->m->wards[w].node;
        if (p->net->live[i] && p->f.gauge[i] - p->m->line_min < s->margin) {
            s->margin = p->f.gauge[i] - p->m->line_min;
            s->tail_ward = w;
        }
    }
    s->cuts += p->n_cuts;
    s->solves += p->solves;
}

static bool prepare(Problem *p, Net *net, int therapy, int most, Surge *s)
{
    const Model *m = net->m;
    memset(s, 0, sizeof *s);
    s->therapy = therapy;
    p->solves = 0;
    problem_init(p, net, therapy, 0.0, most);
    double zero[MAX_WARDS] = {0};
    solve_at(p, zero);
    s->base_ok = !violated(p, NULL);
    for (int w = 0; w < m->n_wards; w++) {
        int beds = m->wards[w].beds - (int)ceil(ward_patients(m, w));
        int room = room_headroom(m, w, therapy);
        s->limit[w] = room == beds ? "beds" : room == m->wards[w].accepts ? "staff" : "room air";
        if (!net->live[m->wards[w].node]) {
            s->limit[w] = "cut off";
            room = 0;
        } else if (s->base_ok) {
            room = alone(p, w, room, &s->limit[w]);
        } else {
            s->limit[w] = "already low";
            room = 0;
        }
        s->alone[w] = p->upper[w] = room;
    }
    return s->base_ok;
}

void surge_max(Net *net, int therapy, Surge *s)
{
    Problem *p = xcalloc(1, sizeof *p);
    p->cuts = xcalloc(MAX_CUTS, sizeof *p->cuts);
    if (prepare(p, net, therapy, ANY, s)) {
        bool closed = optimise(p, ANY, s->alloc, &s->total, &s->bound);
        s->proven = closed && net_is_tree(net);
    }
    finish(p, s);
    free(p->cuts);
    free(p);
}

/* Worst-bed margin of a plan, or -INFINITY if it breaks a limit. */
static double plan_margin(Problem *p, const int *alloc)
{
    if (!plan_works(p, alloc))
        return -INFINITY;
    double low = INFINITY;
    for (int w = 0; w < p->m->n_wards; w++) {
        int i = p->m->wards[w].node;
        if (p->net->live[i])
            low = fmin(low, p->f.gauge[i] - p->m->line_min);
    }
    return low;
}

/* Move one patient at a time while that raises the worst bed. This mops up the
 * bisection tolerance, and any cut that went too deep on a ringed network. */
static void polish(Problem *p, int *alloc)
{
    int n = p->m->n_wards;
    double best = plan_margin(p, alloc);
    for (bool better = true; better;) {
        better = false;
        for (int a = 0; a < n; a++)
            for (int b = 0; b < n; b++) {
                if (a == b || alloc[a] == 0 || alloc[b] == p->upper[b])
                    continue;
                alloc[a]--;
                alloc[b]++;
                double g = plan_margin(p, alloc);
                if (g > best + 1e-6) {
                    best = g;
                    better = true;
                } else {
                    alloc[a]++;
                    alloc[b]--;
                }
            }
    }
}

bool surge_place(Net *net, int therapy, int n, Surge *s)
{
    Problem *p = xcalloc(1, sizeof *p);
    p->cuts = xcalloc(MAX_CUTS, sizeof *p->cuts);
    bool ok = prepare(p, net, therapy, n, s);
    if (ok) {
        bool closed = optimise(p, n, s->alloc, &s->total, &s->bound);
        ok = s->total >= n;
        double zero[MAX_WARDS] = {0};
        solve_at(p, zero);
        double hi = INFINITY;
        for (int w = 0; w < net->m->n_wards; w++)
            if (net->live[net->m->wards[w].node])
                hi = fmin(hi, p->f.gauge[net->m->wards[w].node] - net->m->line_min);
        double lo = 0.0;
        /* raise the pressure everyone must keep until n patients no longer fit */
        while (ok && hi - lo > 0.02) {
            double mid = 0.5 * (lo + hi);
            int x[MAX_WARDS] = {0};
            int total;
            int bound;
            problem_init(p, net, therapy, mid, n);
            bool c = optimise(p, n, x, &total, &bound);
            closed = closed && (c || total >= n);
            if (total >= n) {
                lo = mid;
                memcpy(s->alloc, x, sizeof s->alloc);
            } else {
                hi = mid;
            }
        }
        problem_init(p, net, therapy, 0.0, n);
        if (ok)
            polish(p, s->alloc);
        s->proven = ok && closed && net_is_tree(net);
    }
    finish(p, s);
    free(p->cuts);
    free(p);
    return ok;
}
