/* Sparse symmetric solves for the network, small dense ones for calibration. */
#include "oxreach.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

/* Reverse Cuthill-McKee: number the graph breadth first from a far-away node,
 * visiting low-degree neighbours first, then reverse. Pipe networks are nearly
 * trees, so this keeps the factor's envelope very thin. */
static void rcm(int n, const int *start, const int *adj, int *perm)
{
    int *order = xcalloc((size_t)n, sizeof *order);
    int *level = xcalloc((size_t)n, sizeof *level);
    bool *done = xcalloc((size_t)n, sizeof *done);
    int filled = 0;
    for (int seed = 0; seed < n; seed++) {
        if (done[seed])
            continue;
        int root = seed;
        /* two sweeps: the last node reached from anywhere is a good far end */
        for (int sweep = 0; sweep < 2; sweep++) {
            int head = filled;
            int tail = filled;
            for (int i = 0; i < n; i++)
                level[i] = -1;
            order[tail++] = root;
            level[root] = 0;
            while (head < tail) {
                int v = order[head++];
                for (int k = start[v]; k < start[v + 1]; k++)
                    if (level[adj[k]] < 0) {
                        level[adj[k]] = level[v] + 1;
                        order[tail++] = adj[k];
                    }
            }
            root = order[tail - 1];
        }
        int head = filled;
        order[filled++] = root;
        done[root] = true;
        while (head < filled) {
            int v = order[head++];
            int first = filled;
            for (int k = start[v]; k < start[v + 1]; k++)
                if (!done[adj[k]]) {
                    done[adj[k]] = true;
                    order[filled++] = adj[k];
                }
            for (int i = first + 1; i < filled; i++) { /* insertion sort by degree */
                int x = order[i];
                int dx = start[x + 1] - start[x];
                int j = i - 1;
                while (j >= first && start[order[j] + 1] - start[order[j]] > dx) {
                    order[j + 1] = order[j];
                    j--;
                }
                order[j + 1] = x;
            }
        }
    }
    for (int i = 0; i < n; i++)
        perm[order[i]] = n - 1 - i;
    free(order);
    free(level);
    free(done);
}

void sky_init(Skyline *s, int n, int m, const int *ea, const int *eb)
{
    memset(s, 0, sizeof *s);
    s->n = n;
    int *start = xcalloc((size_t)n + 2, sizeof *start);
    int *adj = xcalloc((size_t)m * 2, sizeof *adj);
    for (int k = 0; k < m; k++) {
        start[ea[k] + 2]++;
        start[eb[k] + 2]++;
    }
    for (int i = 2; i <= n + 1; i++)
        start[i] += start[i - 1];
    for (int k = 0; k < m; k++) {
        adj[start[ea[k] + 1]++] = eb[k];
        adj[start[eb[k] + 1]++] = ea[k];
    }
    s->perm = xcalloc((size_t)n, sizeof *s->perm);
    rcm(n, start, adj, s->perm);
    free(start);
    free(adj);

    s->first = xcalloc((size_t)n, sizeof *s->first);
    s->row = xcalloc((size_t)n, sizeof *s->row);
    for (int i = 0; i < n; i++)
        s->first[i] = i;
    for (int k = 0; k < m; k++) {
        int i = s->perm[ea[k]];
        int j = s->perm[eb[k]];
        int hi = i > j ? i : j;
        int lo = i > j ? j : i;
        if (lo < s->first[hi])
            s->first[hi] = lo;
    }
    size_t used = 0;
    for (int i = 0; i < n; i++) {
        /* used >= i >= first[i], because every earlier row stored at least one entry */
        s->row[i] = used - (size_t)s->first[i];
        used += (size_t)(i - s->first[i] + 1);
    }
    s->size = used;
    s->a = xcalloc(used, sizeof *s->a);
}

void sky_free(Skyline *s)
{
    free(s->perm);
    free(s->first);
    free(s->row);
    free(s->a);
    memset(s, 0, sizeof *s);
}

void sky_clear(Skyline *s)
{
    memset(s->a, 0, s->size * sizeof *s->a);
}

void sky_add(Skyline *s, int i, int j, double v)
{
    int p = s->perm[i];
    int q = s->perm[j];
    if (p < q) {
        int t = p;
        p = q;
        q = t;
    }
    s->a[s->row[p] + (size_t)q] += v;
}

/* LDL^T, row by row (Jennings' active-column method). */
bool sky_factor(Skyline *s)
{
    for (int i = 0; i < s->n; i++) {
        double *ri = s->a + s->row[i] + s->first[i];
        int fi = s->first[i];
        for (int j = fi; j < i; j++) {
            const double *rj = s->a + s->row[j] + s->first[j];
            int fj = s->first[j];
            double sum = ri[j - fi];
            for (int k = fi > fj ? fi : fj; k < j; k++)
                sum -= ri[k - fi] * rj[k - fj];
            ri[j - fi] = sum;
        }
        double d = ri[i - fi];
        for (int j = fi; j < i; j++) {
            double dj = s->a[s->row[j] + (size_t)j];
            double l = ri[j - fi] / dj;
            d -= l * ri[j - fi];
            ri[j - fi] = l;
        }
        if (!(d > 0.0) || !isfinite(d))
            return false;
        ri[i - fi] = d;
    }
    return true;
}

void sky_solve(const Skyline *s, const double *b, double *x)
{
    int n = s->n;
    double y[MAX_NODES] = {0};
    for (int i = 0; i < n; i++)
        y[s->perm[i]] = b[i];
    for (int i = 0; i < n; i++)
        for (int j = s->first[i]; j < i; j++)
            y[i] -= s->a[s->row[i] + (size_t)j] * y[j];
    for (int i = 0; i < n; i++)
        y[i] /= s->a[s->row[i] + (size_t)i];
    for (int i = n - 1; i >= 0; i--)
        for (int j = s->first[i]; j < i; j++)
            y[j] -= s->a[s->row[i] + (size_t)j] * y[i];
    for (int i = 0; i < n; i++)
        x[i] = y[s->perm[i]];
}

bool chol_dense(double *a, int n)
{
#define A(i, j) a[(size_t)(i) * (size_t)n + (size_t)(j)]
    for (int j = 0; j < n; j++) {
        double d = A(j, j);
        for (int k = 0; k < j; k++)
            d -= A(j, k) * A(j, k);
        if (!(d > 0.0) || !isfinite(d))
            return false;
        d = sqrt(d);
        A(j, j) = d;
        for (int i = j + 1; i < n; i++) {
            double v = A(i, j);
            for (int k = 0; k < j; k++)
                v -= A(i, k) * A(j, k);
            A(i, j) = v / d;
        }
        for (int i = 0; i < j; i++)
            A(i, j) = 0.0;
    }
    return true;
#undef A
}

void chol_solve(const double *l, int n, const double *b, double *x)
{
#define L(i, j) l[(size_t)(i) * (size_t)n + (size_t)(j)]
    for (int i = 0; i < n; i++) {
        double v = b[i];
        for (int k = 0; k < i; k++)
            v -= L(i, k) * x[k];
        x[i] = v / L(i, i);
    }
    for (int i = n - 1; i >= 0; i--) {
        double v = x[i];
        for (int k = i + 1; k < n; k++)
            v -= L(k, i) * x[k];
        x[i] = v / L(i, i);
    }
#undef L
}

void chol_inverse(const double *l, int n, double *inv)
{
    double *e = xcalloc((size_t)n, sizeof *e);
    double *x = xcalloc((size_t)n, sizeof *x);
    for (int j = 0; j < n; j++) {
        e[j] = 1.0;
        chol_solve(l, n, e, x);
        e[j] = 0.0;
        for (int i = 0; i < n; i++)
            inv[(size_t)i * (size_t)n + (size_t)j] = x[i];
    }
    free(e);
    free(x);
}
