/* Data association: which print follows which.
 *  1. An assignment start (Hungarian algorithm on pairwise link costs).
 *  2. Markov chain Monte Carlo data association (Oh, Russell & Sastry 2009)
 *     with simulated annealing: samples whole partitions into trackways in
 *     proportion to exp(-energy / T), giving link probabilities and a MAP.
 *  3. Exact enumeration of every path cover for small sites (the reference). */
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "untrample.h"

#define HUNGARIAN_MAX 600

/* Minimum-cost perfect assignment, O(n^3), potentials form (Kuhn-Munkres
 * with Jonker-Volgenant style shortest augmenting paths). a is n x n,
 * row-major. match[i] = column assigned to row i. */
int hungarian(int n, const double *a, int *match) {
    if (n <= 0) return 0;
    size_t m = (size_t)n + 1;
    double *u = calloc(m, sizeof(double)), *v = calloc(m, sizeof(double));
    double *minv = malloc(m * sizeof(double));
    int *p = calloc(m, sizeof(int)), *way = calloc(m, sizeof(int));
    char *used = malloc(m);
    if (!u || !v || !minv || !p || !way || !used) {
        free(u); free(v); free(minv); free(p); free(way); free(used);
        return -1;
    }
    for (int i = 1; i <= n; i++) {
        p[0] = i;
        int j0 = 0;
        for (int j = 0; j <= n; j++) {
            minv[j] = INFINITY;
            used[j] = 0;
        }
        do {
            used[j0] = 1;
            int i0 = p[j0], j1 = 0;
            double delta = INFINITY;
            for (int j = 1; j <= n; j++) {
                if (used[j]) continue;
                double cur = a[(size_t)(i0 - 1) * (size_t)n + (size_t)(j - 1)] - u[i0] - v[j];
                if (cur < minv[j]) {
                    minv[j] = cur;
                    way[j] = j0;
                }
                if (minv[j] < delta) {
                    delta = minv[j];
                    j1 = j;
                }
            }
            for (int j = 0; j <= n; j++) {
                if (used[j]) {
                    u[p[j]] += delta;
                    v[j] -= delta;
                } else {
                    minv[j] -= delta;
                }
            }
            j0 = j1;
        } while (p[j0] != 0);
        do {
            int j1 = way[j0];
            p[j0] = p[j1];
            j0 = j1;
        } while (j0);
    }
    for (int j = 1; j <= n; j++) match[p[j] - 1] = j - 1;
    free(u); free(v); free(minv); free(p); free(way); free(used);
    return 0;
}

static int reaches(const int *succ, int from, int target, int n) {
    int steps = 0;
    for (int v = from; v >= 0; v = succ[v]) {
        if (v == target) return 1;
        if (++steps > n) return 1;
    }
    return 0;
}

/* Start from the best set of pairwise links (ignoring how paces change
 * through a print), then cut the dearest link of any loop. */
int assoc_initial(const Site *s, const Params *P, const Graph *g, Cover *c) {
    int n = s->n;
    for (int i = 0; i < n; i++) c->succ[i] = c->pred[i] = -1;
    if (n <= HUNGARIAN_MAX) {
        double *a = calloc((size_t)n * (size_t)n, sizeof(double));
        int *match = malloc((size_t)n * sizeof(int));
        if (!a || !match) {
            free(a);
            free(match);
            return -1;
        }
        for (int i = 0; i < n; i++)
            for (int k = 0; k < g->ncand[i]; k++) {
                double val = g->cost[(size_t)i * UT_MAX_CAND + (size_t)k] - P->birth;
                if (val < 0) a[(size_t)i * (size_t)n + (size_t)g->cand[(size_t)i * UT_MAX_CAND + (size_t)k]] = val;
            }
        if (hungarian(n, a, match)) {
            free(a);
            free(match);
            return -1;
        }
        for (int i = 0; i < n; i++) {
            int j = match[i];
            if (j != i && a[(size_t)i * (size_t)n + (size_t)j] < 0) {
                c->succ[i] = j;
                c->pred[j] = i;
            }
        }
        free(a);
        free(match);
        /* break loops at their most expensive link */
        if (n <= 0) return 0;
        char *seen = calloc((size_t)n, 1);
        if (!seen) return -1;
        for (int i = 0; i < n; i++) {
            if (seen[i]) continue;
            int v = i, steps = 0;
            while (v >= 0 && !seen[v] && steps <= n) {
                seen[v] = 1;
                v = c->succ[v];
                steps++;
            }
            if (v >= 0 && reaches(c->succ, c->succ[v], v, n)) {
                int worst = v, w = v;
                double wc = -INFINITY;
                do {
                    double cc = graph_cost(g, w, c->succ[w]);
                    if (cc > wc) {
                        wc = cc;
                        worst = w;
                    }
                    w = c->succ[w];
                } while (w != v);
                c->pred[c->succ[worst]] = -1;
                c->succ[worst] = -1;
            }
        }
        free(seen);
    } else {
        /* large sites: greedy cheapest links first, no loops */
        int total = 0;
        for (int i = 0; i < n; i++) total += g->ncand[i];
        int *ord = malloc((size_t)total * sizeof(int) * 2);
        double *key = malloc((size_t)total * sizeof(double));
        if (!ord || !key) {
            free(ord);
            free(key);
            return -1;
        }
        int t = 0;
        for (int i = 0; i < n; i++)
            for (int k = 0; k < g->ncand[i]; k++) {
                ord[2 * t] = i;
                ord[2 * t + 1] = k;
                key[t++] = g->cost[(size_t)i * UT_MAX_CAND + (size_t)k];
            }
        /* insertion into a sorted order via simple shell sort */
        for (int gap = total / 2; gap > 0; gap /= 2)
            for (int x = gap; x < total; x++)
                for (int y = x; y >= gap && key[y - gap] > key[y]; y -= gap) {
                    double tk = key[y]; key[y] = key[y - gap]; key[y - gap] = tk;
                    int a0 = ord[2 * y], a1 = ord[2 * y + 1];
                    ord[2 * y] = ord[2 * (y - gap)];
                    ord[2 * y + 1] = ord[2 * (y - gap) + 1];
                    ord[2 * (y - gap)] = a0;
                    ord[2 * (y - gap) + 1] = a1;
                }
        for (int x = 0; x < total && key[x] < P->birth; x++) {
            int i = ord[2 * x], j = g->cand[(size_t)i * UT_MAX_CAND + (size_t)ord[2 * x + 1]];
            if (c->succ[i] >= 0 || c->pred[j] >= 0 || reaches(c->succ, j, i, n)) continue;
            c->succ[i] = j;
            c->pred[j] = i;
        }
        free(ord);
        free(key);
    }
    return 0;
}

RunOpts runopts_default(void) {
    RunOpts o;
    o.sweeps_anneal = 200;
    o.sweeps_burn = 60;
    o.sweeps_sample = 300;
    o.sweeps_cool = 150;
    o.t_hot = 4.0;
    o.t_cold = 0.05;
    o.seed = 1;
    o.eb_rounds = 1;
    return o;
}

typedef struct {
    const Site *s;
    const Params *P;
    const Graph *g;
    Cover c;
    double e;
    Rng rng;
    long tried, accepted;
} Chain;

static double local_terms(Chain *ch, const int *nodes, int m) {
    double t = 0;
    for (int k = 0; k < m; k++) t += node_term(ch->s, ch->P, ch->c.succ, ch->c.pred, nodes[k]);
    return t;
}

/* One Metropolis-Hastings move. Pick print i and a new successor j (or
 * none). If j already had a predecessor k, k takes i's old successor, so
 * the move is a swap of two tails; the proposal ratio corrects for the
 * different candidate counts of i and k. */
static int mcmc_step(Chain *ch, double T) {
    const Graph *g = ch->g;
    int *succ = ch->c.succ, *pred = ch->c.pred;
    int n = ch->c.n;
    int i = rng_int(&ch->rng, n);
    int nc = g->ncand[i];
    int pick = rng_int(&ch->rng, nc + 1);
    int j = pick < nc ? g->cand[(size_t)i * UT_MAX_CAND + (size_t)pick] : -1;
    int oi = succ[i];
    ch->tried++;
    if (j == oi) return 0;
    int k = j >= 0 ? pred[j] : -1;
    double logq = 0, dlink = 0;
    if (oi >= 0) dlink -= g->cost[(size_t)i * UT_MAX_CAND + (size_t)graph_find(g, i, oi)];
    if (j >= 0) dlink += g->cost[(size_t)i * UT_MAX_CAND + (size_t)pick];
    if (k >= 0) {
        dlink -= graph_cost(g, k, j);
        if (oi >= 0) {
            double c2 = graph_cost(g, k, oi);
            if (!isfinite(c2)) return 0;
            dlink += c2;
        }
        logq = log((double)(nc + 1)) - log((double)(g->ncand[k] + 1));
    }
    int nodes[4], m = 0;
    int cand4[4] = {i, j, k, oi};
    for (int a = 0; a < 4; a++) {
        if (cand4[a] < 0) continue;
        int dup = 0;
        for (int b = 0; b < m; b++) dup |= nodes[b] == cand4[a];
        if (!dup) nodes[m++] = cand4[a];
    }
    int ssave[4], psave[4];
    for (int a = 0; a < m; a++) {
        ssave[a] = succ[nodes[a]];
        psave[a] = pred[nodes[a]];
    }
    double before = local_terms(ch, nodes, m);
    /* apply */
    if (oi >= 0) pred[oi] = -1;
    if (j >= 0) {
        if (k >= 0) succ[k] = -1;
        succ[i] = j;
        pred[j] = i;
        if (k >= 0 && oi >= 0) {
            succ[k] = oi;
            pred[oi] = k;
        }
    } else {
        succ[i] = -1;
    }
    int loop = (j >= 0 && reaches(succ, j, i, n)) ||
               (k >= 0 && oi >= 0 && reaches(succ, oi, k, n));
    double dE = INFINITY;
    if (!loop) dE = dlink + local_terms(ch, nodes, m) - before;
    if (!loop && log(rng_unif(&ch->rng) + 1e-300) < -dE / T + logq) {
        ch->e += dE;
        ch->accepted++;
        return 1;
    }
    for (int a = 0; a < m; a++) {
        succ[nodes[a]] = ssave[a];
        pred[nodes[a]] = psave[a];
    }
    return 0;
}

/* Second move: reverse a whole trackway. Without print headings a chain
 * and its reverse cost the same, and the link-by-link move can only get
 * from one to the other through a long run of broken states. Choosing any
 * print of the chain picks the same chain, and reversing twice is the
 * identity, so the proposal is symmetric. */
static int reverse_step(Chain *ch, double T, int *buf) {
    const Graph *g = ch->g;
    int *succ = ch->c.succ, *pred = ch->c.pred;
    int n = ch->c.n;
    int i = rng_int(&ch->rng, n);
    int start = i, steps = 0;
    while (pred[start] >= 0 && steps++ <= n) start = pred[start];
    int m = 0;
    for (int v = start; v >= 0 && m < n; v = succ[v]) buf[m++] = v;
    ch->tried++;
    if (m < 2) return 0;
    double before = 0, after = 0;
    for (int k = 0; k < m; k++) {
        if (k + 1 < m) {
            before += graph_cost(g, buf[k], buf[k + 1]);
            double c = graph_cost(g, buf[k + 1], buf[k]);
            if (!isfinite(c)) return 0;
            after += c;
        }
        before += node_term(ch->s, ch->P, succ, pred, buf[k]);
    }
    for (int k = 0; k < m; k++) {
        succ[buf[k]] = k > 0 ? buf[k - 1] : -1;
        pred[buf[k]] = k + 1 < m ? buf[k + 1] : -1;
    }
    for (int k = 0; k < m; k++) after += node_term(ch->s, ch->P, succ, pred, buf[k]);
    double dE = after - before;
    if (log(rng_unif(&ch->rng) + 1e-300) < -dE / T) {
        ch->e += dE;
        ch->accepted++;
        return 1;
    }
    for (int k = 0; k < m; k++) {
        succ[buf[k]] = k + 1 < m ? buf[k + 1] : -1;
        pred[buf[k]] = k > 0 ? buf[k - 1] : -1;
    }
    return 0;
}

void result_free(Result *r) {
    cover_free(&r->map);
    free(r->marg);
    free(r->snap);
    r->marg = NULL;
    r->snap = NULL;
}

static int run_chain(const Site *s, const Params *P, const Graph *g, const RunOpts *o,
                     uint64_t seed, Result *res) {
    int n = s->n;
    Chain ch;
    memset(&ch, 0, sizeof ch);
    ch.s = s;
    ch.P = P;
    ch.g = g;
    if (cover_alloc(&ch.c, n) || cover_alloc(&res->map, n)) {
        cover_free(&ch.c);
        return -1;
    }
    int *buf = malloc((size_t)n * sizeof(int));
    if (!buf) {
        cover_free(&ch.c);
        return -1;
    }
    res->marg = calloc((size_t)n * (UT_MAX_CAND + 1), sizeof(double));
    res->snap = malloc((size_t)UT_MAX_SNAP * (size_t)n * sizeof(int));
    if (!res->marg || !res->snap || assoc_initial(s, P, g, &ch.c)) {
        free(buf);
        cover_free(&ch.c);
        return -1;
    }
    rng_seed(&ch.rng, seed);
    ch.e = cover_energy(s, P, g, &ch.c);
    res->init_energy = ch.e;
    cover_copy(&res->map, &ch.c);
    res->map_energy = ch.e;
    res->nsnap = 0;
    int total = o->sweeps_anneal + o->sweeps_burn + o->sweeps_sample + o->sweeps_cool;
    int snap_every = o->sweeps_sample / UT_MAX_SNAP;
    if (snap_every < 1) snap_every = 1;
    long counted = 0;
    for (int sw = 0; sw < total; sw++) {
        double T;
        int sampling = 0;
        if (sw < o->sweeps_anneal) {
            T = o->t_hot * pow(1.0 / o->t_hot, (double)sw / o->sweeps_anneal);
        } else if (sw < o->sweeps_anneal + o->sweeps_burn) {
            T = 1.0;
        } else if (sw < o->sweeps_anneal + o->sweeps_burn + o->sweeps_sample) {
            T = 1.0;
            sampling = 1;
        } else {
            int c = sw - (o->sweeps_anneal + o->sweeps_burn + o->sweeps_sample);
            T = pow(o->t_cold, (double)(c + 1) / o->sweeps_cool);
        }
        for (int mv = 0; mv < n; mv++) {
            if (rng_unif(&ch.rng) < 0.05) reverse_step(&ch, T, buf);
            else mcmc_step(&ch, T);
            if (ch.e < res->map_energy - 1e-12) {
                res->map_energy = ch.e;
                cover_copy(&res->map, &ch.c);
            }
        }
        if (sampling) {
            for (int i = 0; i < n; i++) {
                int j = ch.c.succ[i];
                int k = j < 0 ? UT_MAX_CAND : graph_find(g, i, j);
                res->marg[(size_t)i * (UT_MAX_CAND + 1) + (size_t)k] += 1.0;
            }
            counted++;
            int ps = sw - (o->sweeps_anneal + o->sweeps_burn);
            if (ps % snap_every == 0 && res->nsnap < UT_MAX_SNAP) {
                memcpy(res->snap + (size_t)res->nsnap * (size_t)n, ch.c.succ,
                       (size_t)n * sizeof(int));
                res->nsnap++;
            }
        }
    }
    if (counted > 0)
        for (size_t x = 0; x < (size_t)n * (UT_MAX_CAND + 1); x++) res->marg[x] /= (double)counted;
    res->map_energy = cover_energy(s, P, g, &res->map); /* exact, no drift */
    res->accept_rate = ch.tried ? (double)ch.accepted / (double)ch.tried : 0;
    free(buf);
    cover_free(&ch.c);
    return 0;
}

int assoc_run(const Site *s, const Params *P0, const RunOpts *o, Result *res) {
    memset(res, 0, sizeof *res);
    if (s->n <= 0 || s->n > UT_MAX_PRINTS) return -1;
    Params P = *P0;
    for (int round = 0; round <= o->eb_rounds; round++) {
        Graph g;
        if (graph_build(s, &P, &g)) return -1;
        result_free(res);
        memset(res, 0, sizeof *res);
        int rc = run_chain(s, &P, &g, o, o->seed + (uint64_t)round * 7919u, res);
        graph_free(&g);
        if (rc) {
            result_free(res);
            return -1;
        }
        res->learned = P;
        if (round < o->eb_rounds) params_refit(s, &res->map, P0, &P);
    }
    return 0;
}

/* ---------------- exact enumeration (reference) ---------------- */

typedef struct {
    const Site *s;
    const Params *P;
    const Graph *g;
    Cover c;
    int pass;
    double emin, z;
    double *marg;
    Cover *best;
    long count;
} Enum;

static void enum_rec(Enum *E, int i) {
    int n = E->c.n;
    if (i == n) {
        double e = cover_energy(E->s, E->P, E->g, &E->c);
        if (E->pass == 0) {
            E->count++;
            if (e < E->emin) {
                E->emin = e;
                cover_copy(E->best, &E->c);
            }
        } else {
            double w = exp(-(e - E->emin));
            E->z += w;
            for (int v = 0; v < n; v++) {
                int j = E->c.succ[v];
                int k = j < 0 ? UT_MAX_CAND : graph_find(E->g, v, j);
                E->marg[(size_t)v * (UT_MAX_CAND + 1) + (size_t)k] += w;
            }
        }
        return;
    }
    E->c.succ[i] = -1;
    enum_rec(E, i + 1);
    for (int k = 0; k < E->g->ncand[i]; k++) {
        int j = E->g->cand[(size_t)i * UT_MAX_CAND + (size_t)k];
        if (E->c.pred[j] >= 0 || reaches(E->c.succ, j, i, n)) continue;
        E->c.succ[i] = j;
        E->c.pred[j] = i;
        enum_rec(E, i + 1);
        E->c.pred[j] = -1;
        E->c.succ[i] = -1;
    }
}

int exact_enumerate(const Site *s, const Params *P, const Graph *g, double *marg,
                    Cover *best, double *best_e, long *nstates) {
    if (s->n > UT_EXACT_MAX) return -1;
    Enum E;
    memset(&E, 0, sizeof E);
    E.s = s;
    E.P = P;
    E.g = g;
    E.best = best;
    E.marg = marg;
    if (cover_alloc(&E.c, s->n)) return -1;
    E.emin = INFINITY;
    enum_rec(&E, 0);
    E.pass = 1;
    for (int i = 0; i < s->n; i++) E.c.succ[i] = E.c.pred[i] = -1;
    memset(marg, 0, (size_t)s->n * (UT_MAX_CAND + 1) * sizeof(double));
    enum_rec(&E, 0);
    for (size_t x = 0; x < (size_t)s->n * (UT_MAX_CAND + 1); x++) marg[x] /= E.z;
    for (int v = 0; v < s->n; v++) best->pred[v] = -1;
    for (int v = 0; v < s->n; v++)
        if (best->succ[v] >= 0) best->pred[best->succ[v]] = v;
    *best_e = E.emin;
    *nstates = E.count;
    cover_free(&E.c);
    return 0;
}
