/* Unit, reference and brute-force tests. Every random test is seeded. */
#include "../src/oxreach.h"
#include "check.h"

#include <stdlib.h>
#include <string.h>

int checks, failures;

static Model *parse_ok(const char *text)
{
    Model *m = xcalloc(1, sizeof *m);
    Err e = {0};
    if (!model_parse(text, strlen(text), m, &e)) {
        printf("  unexpected parse error, line %d: %s\n", e.line, e.msg);
        failures++;
    }
    return m;
}

static Model *synth(uint64_t seed, int wards, bool loops)
{
    Rng r;
    Model *m = xcalloc(1, sizeof *m);
    rng_seed(&r, seed);
    synth_hospital(&r, wards, loops, m);
    return m;
}

/* ---- util, linalg ------------------------------------------------------ */

static void test_distributions(void)
{
    CLOSE(normal_cdf(-1.959963985), 0.025, 1e-9);
    CLOSE(chi2_sf(3.841458821, 1), 0.05, 1e-9);
    CLOSE(chi2_sf(18.30703805, 10), 0.05, 1e-9);
    CLOSE(chi2_sf(4.0, 2), exp(-2.0), 1e-12);
    Rng r;
    rng_seed(&r, 1);
    double s = 0;
    double s2 = 0;
    for (int i = 0; i < 200000; i++) {
        double z = rng_normal(&r);
        s += z;
        s2 += z * z;
    }
    CLOSE(s / 200000, 0.0, 0.01);
    CLOSE(s2 / 200000, 1.0, 0.015);
}

static void test_skyline_matches_dense(void)
{
    Rng r;
    rng_seed(&r, 2);
    for (int trial = 0; trial < 60; trial++) {
        int n = 2 + rng_below(&r, 40);
        int extra = rng_below(&r, 12);
        int m = n - 1 + extra;
        int ea[80];
        int eb[80];
        double *dense = xcalloc((size_t)(n * n), sizeof *dense);
        double b[40 + 2];
        double x[42];
        double y[42];
        for (int k = 0; k < m; k++) {
            eb[k] = k < n - 1 ? k + 1 : rng_below(&r, n);
            ea[k] = k < n - 1 ? rng_below(&r, k + 1) : rng_below(&r, n);
            if (ea[k] == eb[k])
                ea[k] = (eb[k] + 1) % n;
        }
        Skyline s;
        sky_init(&s, n, m, ea, eb);
        sky_clear(&s);
        for (int i = 0; i < n; i++) {
            double v = 0.1 + rng_uniform(&r);
            sky_add(&s, i, i, v);
            dense[i * n + i] += v;
            b[i] = rng_normal(&r);
        }
        for (int k = 0; k < m; k++) {
            double v = exp(6 * rng_normal(&r));
            sky_add(&s, ea[k], ea[k], v);
            sky_add(&s, eb[k], eb[k], v);
            sky_add(&s, ea[k], eb[k], -v);
            dense[ea[k] * n + ea[k]] += v;
            dense[eb[k] * n + eb[k]] += v;
            dense[ea[k] * n + eb[k]] -= v;
            dense[eb[k] * n + ea[k]] -= v;
        }
        CHECK(sky_factor(&s));
        sky_solve(&s, b, x);
        CHECK(chol_dense(dense, n));
        chol_solve(dense, n, b, y);
        for (int i = 0; i < n; i++)
            CLOSE(x[i], y[i], 1e-5 * (1 + fabs(y[i])));
        sky_free(&s);
        free(dense);
    }
}

/* ---- gas law ----------------------------------------------------------- */

static void test_pipe_law(void)
{
    PipeLaw l = pipe_law(&gas_oxygen, 20.0, 30.0, 1.5, 0, 0);
    /* laminar: Hagen-Poiseuille written for mass flow of an isothermal gas */
    double q = 2.0;
    double mdot = q / 60000.0 * gas_oxygen.normal_density;
    double want = 256.0 * gas_oxygen.viscosity * 30.0 * gas_oxygen.molar_gas_const * GAS_TEMP_K *
                  mdot / (M_PI * pow(0.02, 4)) * 1e-6;
    CLOSE(pipe_drop(&l, q, NULL), want, 1e-12);
    /* inverse, slope and convexity over nine decades */
    double last_slope = 0.0;
    for (double f = 1e-3; f < 1e5; f *= 1.07) {
        double s;
        double si;
        double d = pipe_drop(&l, f, &s);
        CLOSE(pipe_flow(&l, d, &si) / f, 1.0, 1e-11);
        CLOSE(s * si, 1.0, 1e-9);
        CHECK(s >= last_slope * (1 - 1e-12));
        double h = f * 1e-5;
        double re = f * l.re_per_q;
        if (fabs(re / l.re_switch - 1) > 1e-3)
            CLOSE((pipe_drop(&l, f + h, NULL) - pipe_drop(&l, f - h, NULL)) / (2 * h) / s, 1.0,
                  1e-6);
        last_slope = s;
    }
    CLOSE(pipe_drop(&l, -50, NULL), -pipe_drop(&l, 50, NULL), 0);
    /* a rougher pipe still gives a convex law */
    for (double rough = 0.1; rough < 500; rough *= 1.5) {
        PipeLaw k = pipe_law(&gas_oxygen, 8.0, 1.0, rough, 0, 0);
        double prev = 0;
        for (double re = 100; re < 1e7; re *= 1.05) {
            double d;
            phi_of_re(&k, re, &d);
            CHECK(d >= prev * (1 - 1e-12));
            prev = d;
        }
    }
}

/* Published air pressure-loss table, Type L copper, 55 psi gauge, 68 F, psi per
 * 100 ft (ASHE, "How to size a medical gas system for Covid 19", 2020). The 1/2"
 * column is a steady 15 % above the Type L bore (13.84 mm) at every flow, and fits
 * the 1/2" Type K bore (13.39 mm) as well as the other columns fit theirs, so it is
 * checked against that bore. */
static const struct {
    double lpm, bore, psi;
} ashe[] = {{100, 13.39, .182},  {200, 13.39, .612},  {300, 13.39, 1.253}, {400, 13.39, 2.091},
            {500, 13.39, 3.117}, {100, 19.94, .028},  {200, 19.94, .092},  {300, 19.94, .187},
            {400, 19.94, .310},  {500, 19.94, .461},  {750, 19.94, .949},  {1000, 19.94, 1.589},
            {1500, 19.94, 3.3},  {200, 26.04, .026},  {300, 26.04, .052},  {400, 26.04, .087},
            {500, 26.04, .129},  {750, 26.04, .264},  {1000, 26.04, .441}, {1500, 26.04, .912},
            {2000, 26.04, 1.532}, {3000, 26.04, 3.193}, {500, 32.13, .047}, {750, 32.13, .097},
            {1000, 32.13, .161}, {1500, 32.13, .332}, {2000, 32.13, .556}, {3000, 32.13, 1.155},
            {5000, 32.13, 2.922}, {1000, 38.23, .070}, {1500, 38.23, .144}, {2000, 38.23, .241},
            {3000, 38.23, .5},   {5000, 38.23, 1.26}};

static void test_published_table(void)
{
    double sum = 0;
    double worst = 0;
    int n = (int)(sizeof ashe / sizeof ashe[0]);
    for (int i = 0; i < n; i++) {
        PipeLaw l = pipe_law(&gas_air, ashe[i].bore, 30.48, 1.5, 0, 0);
        double p1 = 55 * 6.894757 + ATM_KPA;
        double p2 = sqrt(p1 * p1 - pipe_drop(&l, ashe[i].lpm, NULL));
        double err = (p1 - p2) / 6.894757 / ashe[i].psi - 1;
        sum += fabs(err);
        worst = fmax(worst, fabs(err));
    }
    printf("  ASHE table: %d cells, mean error %.1f %%, worst %.1f %%\n", n, 100 * sum / n,
           100 * worst);
    CHECK(sum / n < 0.015);
    CHECK(worst < 0.025);
}

static void test_height(void)
{
    /* no flow: pressure follows the barometric formula, whatever the route */
    Model *m = parse_ok("node a height 0\nnode b height 30\nnode c height 12\n"
                        "source s at a set 415 capacity 1000\n"
                        "pipe p a c bore 20 length 12\npipe q c b bore 10 length 18\n"
                        "ward w \"W\" at b beds 4\n");
    Net *net = xcalloc(1, sizeof *net);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    net_init(net, m, NULL);
    CHECK(net_solve(net, d, DEMAND_FIXED, f));
    double want = (415 + ATM_KPA) * exp(-9.80665 * 30 / (259.84 * GAS_TEMP_K)) - ambient_kpa(30);
    CLOSE(f->gauge[1], want, 1e-6);
    /* with flow: integrate dp/dz by RK4 and compare */
    d[1] = 150;
    CHECK(net_solve(net, d, DEMAND_FIXED, f));
    PipeLaw l = pipe_law(&gas_oxygen, 20.0, 12.0, 1.5, 0, 0);
    double per_m = pipe_drop(&l, 150, NULL) / 12.0;
    double p = f->gauge[0] + ATM_KPA;
    double h = 12.0 / 2000;
    for (int i = 0; i < 2000; i++) {
        double k[4];
        double at = p;
        for (int j = 0; j < 4; j++) {
            k[j] = -per_m / (2 * at) - at * 9.80665 / (259.84 * GAS_TEMP_K);
            at = p + (j < 2 ? h / 2 : h) * k[j];
        }
        p += h / 6 * (k[0] + 2 * k[1] + 2 * k[2] + k[3]);
    }
    CLOSE(f->gauge[2] + ambient_kpa(12), p, 1e-6);
    net_free(net);
    free(net);
    free(f);
    free(m);
}

/* ---- network ----------------------------------------------------------- */

static void test_balance_and_uniqueness(void)
{
    for (uint64_t seed = 0; seed < 150; seed++) {
        Model *m = synth(seed, 3 + (int)(seed % 30), seed % 2);
        Net *net = xcalloc(1, sizeof *net);
        Flow *f = xcalloc(1, sizeof *f);
        double d[MAX_NODES];
        net_init(net, m, NULL);
        net_demand(m, d);
        for (int mode = 0; mode < 2; mode++) {
            if (mode)
                for (int i = 0; i < m->n_nodes; i++)
                    d[i] *= 12; /* far beyond capacity */
            DemandMode dm = mode ? DEMAND_PRESSURE : DEMAND_FIXED;
            CHECK(net_solve(net, d, dm, f));
            CHECK(f->iterations < 60);
            double bal[MAX_NODES] = {0};
            for (int e = 0; e < m->n_pipes; e++) {
                bal[m->pipes[e].a] -= f->q[e];
                bal[m->pipes[e].b] += f->q[e];
                double drop = f->psi[m->pipes[e].a] - f->psi[m->pipes[e].b];
                CLOSE(pipe_drop(&net->law[e], f->q[e], NULL), drop, 1e-5 + 1e-7 * fabs(drop));
            }
            bal[m->sources[0].node] += f->q[m->n_pipes];
            for (int i = 0; i < m->n_nodes; i++)
                CLOSE(bal[i], f->served[i], 2e-4);
            if (mode)
                CHECK(f->gauge[0] > 0);
        }
        net_free(net);
        free(net);
        free(f);
        free(m);
    }
}

static void test_parallel_pipes(void)
{
    /* two equal pipes in parallel carry half each; same drop as one at half flow */
    Model *m = parse_ok("node a\nnode b\nsource s at a set 415 capacity 1000\n"
                        "pipe p a b bore 20 length 40\npipe q b a bore 20 length 40\n"
                        "ward w \"W\" at b beds 4\n");
    Net *net = xcalloc(1, sizeof *net);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0, 300};
    net_init(net, m, NULL);
    CHECK(net_solve(net, d, DEMAND_FIXED, f));
    CLOSE(f->q[0], 150, 1e-6);
    CLOSE(f->q[1], -150, 1e-6);
    CLOSE(f->psi[0] - f->psi[1], pipe_drop(&net->law[0], 150, NULL), 1e-6);
    CHECK(!net_is_tree(net));
    /* source curve: droop in psi is linear and hits `droop` exactly at capacity */
    d[1] = 1000;
    net_solve(net, d, DEMAND_FIXED, f);
    CLOSE(f->gauge[0], 415 - 8, 1e-6);
    net_free(net);
    free(net);
    free(f);
    free(m);
}

static void test_adjoint(void)
{
    for (uint64_t seed = 0; seed < 12; seed++) {
        Model *m = synth(seed, 8, seed % 2);
        Net *net = xcalloc(1, sizeof *net);
        Flow *f = xcalloc(1, sizeof *f);
        double d[MAX_NODES];
        double dd[MAX_NODES];
        double dt[MAX_EDGES];
        double theta[MAX_EDGES] = {0};
        theta[2] = 0.3;
        theta[m->n_pipes] = 2.0;
        net_init(net, m, theta);
        net_demand(m, d);
        for (int i = 0; i < m->n_nodes; i++)
            d[i] += 5;
        net_solve(net, d, DEMAND_FIXED, f);
        int k = m->wards[5].node;
        net_adjoint(net, f, k, dd);
        net_adjoint_theta(net, f, dd, dt);
        for (int i = 0; i < m->n_nodes; i++) {
            double save = d[i];
            d[i] = save + 0.02;
            net_solve(net, d, DEMAND_FIXED, f);
            double up = f->gauge[k];
            d[i] = save - 0.02;
            net_solve(net, d, DEMAND_FIXED, f);
            d[i] = save;
            CLOSE((up - f->gauge[k]) / 0.04, dd[i], 1e-4 * (0.02 + fabs(dd[i])));
            CHECK(dd[i] <= 1e-15); /* more demand never helps */
        }
        for (int e = 0; e < m->n_pipes + 1; e++) {
            double h = e < m->n_pipes ? 1e-3 : 0.01;
            double save = theta[e];
            theta[e] = save + h;
            net_set_theta(net, theta);
            net_solve(net, d, DEMAND_FIXED, f);
            double up = f->gauge[k];
            theta[e] = save - h;
            net_set_theta(net, theta);
            net_solve(net, d, DEMAND_FIXED, f);
            theta[e] = save;
            CLOSE((up - f->gauge[k]) / (2 * h), dt[e], 1e-3 * (0.02 + fabs(dt[e])));
        }
        net_free(net);
        free(net);
        free(f);
        free(m);
    }
}

/* ---- surge optimiser against exhaustive search -------------------------- */

typedef struct {
    Net *net;
    const Model *m;
    int therapy;
    Flow *f;
    int top[MAX_WARDS], x[MAX_WARDS];
    int best;
    double best_margin[200];
} Brute;

static double brute_margin(Brute *b)
{
    double d[MAX_NODES] = {0};
    net_demand(b->m, d);
    for (int w = 0; w < b->m->n_wards; w++)
        d[b->m->wards[w].node] += b->x[w] * b->m->therapy_flow[b->therapy];
    net_solve(b->net, d, DEMAND_FIXED, b->f);
    if (b->f->q[b->m->n_pipes] > b->m->sources[0].sustained + 1e-6)
        return -1e9;
    double margin;
    worst_ward(b->m, b->net, b->f, &margin);
    return margin;
}

static void brute(Brute *b, int w, int sum)
{
    if (w == b->m->n_wards) {
        double g = brute_margin(b);
        if (g >= 0 && sum > b->best)
            b->best = sum;
        if (g > b->best_margin[sum])
            b->best_margin[sum] = g;
        return;
    }
    for (b->x[w] = 0; b->x[w] <= b->top[w]; b->x[w]++)
        brute(b, w + 1, sum + b->x[w]);
    b->x[w] = 0;
}

static void test_surge_against_brute_force(void)
{
    int proven = 0;
    int rings = 0;
    double ring_gap = 0;
    for (uint64_t seed = 0; seed < 120; seed++) {
        Model *m = synth(seed + 500, 3 + (int)(seed % 3), seed % 2);
        for (int w = 0; w < m->n_wards; w++)
            m->wards[w].beds = (int)ward_patients(m, w) + 5 + (int)(seed % 4);
        /* squeeze the limit so pressure, not beds, usually decides */
        m->line_min = 385 + (double)(seed % 5) * 3;
        Brute b = {.net = xcalloc(1, sizeof(Net)), .m = m, .therapy = TH_HFNO,
                   .f = xcalloc(1, sizeof(Flow)), .best = -1};
        net_init(b.net, m, NULL);
        for (int i = 0; i < 200; i++)
            b.best_margin[i] = -1e9;
        for (int w = 0; w < m->n_wards; w++)
            b.top[w] = room_headroom(m, w, TH_HFNO);
        brute(&b, 0, 0);
        Surge s;
        surge_max(b.net, TH_HFNO, &s);
        if (b.best < 0) {
            CHECK(!s.base_ok);
        } else {
            CHECK(s.base_ok && s.total == b.best && s.bound == b.best);
            CHECK(s.margin >= -1e-3);
            proven += s.proven;
            rings += !net_is_tree(b.net);
            if (b.best >= 2) {
                int n = b.best / 2 + 1;
                CHECK(surge_place(b.net, TH_HFNO, n, &s));
                CHECK(s.total == n);
                /* exact on trees; rings are not convex, so allow the search a little */
                bool tree = net_is_tree(b.net);
                CLOSE(s.margin, b.best_margin[n], tree ? 0.002 : 0.1);
                if (!tree)
                    ring_gap = fmax(ring_gap, b.best_margin[n] - s.margin);
            }
        }
        net_free(b.net);
        free(b.net);
        free(b.f);
        free(m);
    }
    printf("  %d trees proven, %d rings; worst placement gap on a ring %.3f kPa\n", proven, rings,
           ring_gap);
}

/* ---- calibration ------------------------------------------------------- */

static void add_tests(Model *m, const double *truth, Rng *r, int n, double sd)
{
    Net *net = xcalloc(1, sizeof *net);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    net_init(net, m, truth);
    for (int k = 0; k < n; k++) {
        LoadTest *t = &m->tests[m->n_tests++];
        t->flow_ward = k % m->n_wards;
        t->read_ward = k % 3 == 2 ? rng_below(r, m->n_wards) : t->flow_ward;
        t->flow = k % 2 ? 275 : 100;
        t->sd = sd;
        t->background = 1;
        net_demand(m, d);
        d[m->wards[t->flow_ward].node] += t->flow;
        net_solve(net, d, DEMAND_FIXED, f);
        t->reading = f->gauge[m->wards[t->read_ward].node] + sd * rng_normal(r);
    }
    net_free(net);
    free(net);
    free(f);
}

static void test_calibration(void)
{
    int inside = 0;
    int total = 0;
    double chi = 0;
    for (uint64_t seed = 0; seed < 80; seed++) {
        Rng r;
        Model *m = synth(seed + 900, 8, seed % 2);
        double truth[MAX_EDGES] = {0};
        rng_seed(&r, seed);
        for (int i = 0; i < m->n_pipes + 1; i++)
            truth[i] = (i < m->n_pipes ? m->sd_pipe : m->sd_set) * rng_normal(&r);
        add_tests(m, truth, &r, 16, 1.0);
        Calib c;
        calibrate(m, &c);
        CHECK(c.converged);
        chi += c.chi2;
        for (int i = 0; i < c.n; i++) {
            double sd = sqrt(c.cov[i * c.n + i]);
            CHECK(sd <= (i < m->n_pipes ? m->sd_pipe : m->sd_set) * (1 + 1e-9));
            inside += fabs(c.theta[i] - truth[i]) < 1.959964 * sd;
            total++;
        }
        calib_free(&c);
        free(m);
    }
    printf("  95 %% intervals cover %.1f %% of %d true values; mean misfit %.1f (expect 16)\n",
           100.0 * inside / total, total, chi / 80);
    CLOSE((double)inside / total, 0.95, 0.025);
    CLOSE(chi / 80, 16, 2.0);
}

static void test_bad_reading_is_named(void)
{
    int named = 0;
    for (uint64_t seed = 0; seed < 20; seed++) {
        Rng r;
        Model *m = synth(seed + 40, 6, false);
        double truth[MAX_EDGES] = {0};
        rng_seed(&r, seed);
        add_tests(m, truth, &r, 18, 0.5);
        m->tests[5].reading -= 12; /* a misread gauge */
        Calib c;
        calibrate(m, &c);
        int top = 0;
        for (int k = 1; k < 18; k++)
            if (fabs(c.residual_z[k]) > fabs(c.residual_z[top]))
                top = k;
        named += top == 5 && c.p_value < 0.01;
        calib_free(&c);
        free(m);
    }
    printf("  misread gauge named %d of 20 times\n", named);
    CHECK(named >= 16);
}

static void test_next_test_prediction(void)
{
    /* the promised error bar is what recalibrating with that test delivers */
    Rng r;
    Model *m = synth(77, 8, false);
    double truth[MAX_EDGES] = {0};
    rng_seed(&r, 5);
    add_tests(m, truth, &r, 2, 1.0);
    Calib c;
    calibrate(m, &c);
    TestPlan plan[10];
    int n = next_tests(m, &c, 1.0, plan, 10);
    CHECK(n == 10);
    CHECK(plan[0].sd_after < 0.8 * plan[0].sd_before);
    for (int i = 1; i < n; i++)
        CHECK(!plan[i].safe || plan[i].sd_after >= plan[i - 1].sd_after);
    /* add it with the reading the model expects, so the linearisation barely moves */
    Net *net = xcalloc(1, sizeof *net);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    net_init(net, m, c.theta);
    net_demand(m, d);
    d[m->wards[plan[0].flow_ward].node] += plan[0].flow;
    net_solve(net, d, DEMAND_FIXED, f);
    m->tests[m->n_tests++] =
        (LoadTest){plan[0].flow_ward, plan[0].read_ward, plan[0].flow,
                   f->gauge[m->wards[plan[0].read_ward].node], 1.0, 1.0};
    Calib c2;
    calibrate(m, &c2);
    TestPlan again[1];
    next_tests(m, &c2, 1.0, again, 1);
    CLOSE(again[0].sd_before, plan[0].sd_after, 0.02 * plan[0].sd_after);
    calib_free(&c);
    calib_free(&c2);
    net_free(net);
    free(net);
    free(f);
    free(m);
}

/* ---- subset simulation ------------------------------------------------- */

static double plane(void *ctx, const double *u)
{
    double s = 0;
    int n = 20;
    for (int i = 0; i < n; i++)
        s += u[i];
    return *(double *)ctx - s / sqrt(n);
}

static void test_subset_closed_form(void)
{
    for (double beta = 2; beta <= 5; beta += 1) {
        Subset s;
        subset_simulation(plane, &beta, 20, 1000, 12, 42 + (uint64_t)beta, &s);
        double exact = normal_cdf(-beta);
        printf("  beta %.0f: exact %.3g, subset %.3g [%.2g, %.2g] in %ld calls\n", beta, exact,
               s.p, s.lo, s.hi, s.evals);
        /* a 95 % interval misses one time in twenty, so allow a little more */
        CHECK(s.lo / 1.15 < exact && exact < s.hi * 1.15);
        CLOSE(s.p / exact, 1, 0.35);
        /* failures sit around the design point beta/sqrt(20) in every input */
        CHECK(s.mean_u[3] > 0.7 * beta / sqrt(20));
        free(s.mean_u);
    }
}

/* Many repeats, to see the bias that a single error bar would hide. An earlier version
 * processed chains deepest first while adapting the step, and ran 13 % high here. */
static void test_subset_bias(void)
{
    double beta = 4;
    Subset s;
    subset_simulation(plane, &beta, 20, 1000, 300, 99, &s);
    double ratio = s.p / normal_cdf(-beta);
    printf("  mean of 300 runs over exact: %.3f\n", ratio);
    CHECK(ratio > 0.92 && ratio < 1.09);
    free(s.mean_u);
}

static void test_risk_against_crude(void)
{
    Model *m = synth(503, 6, false);
    Calib c;
    calibrate(m, &c);
    m->line_min = 392;
    Risk r;
    risk_assess(m, &c, 1.0, 1000, 8, 9, &r);
    double crude = risk_crude(m, &c, 1.0, 60000, 10);
    printf("  risk: subset %.4g [%.3g, %.3g] with %ld solves, crude %.4g with 60000\n", r.sub.p,
           r.sub.lo, r.sub.hi, r.sub.evals, crude);
    double se = sqrt(crude / 60000);
    CHECK(crude > 0 && r.sub.lo < crude + 3 * se && r.sub.hi > crude - 3 * se);
    risk_free(&r);
    calib_free(&c);
    free(m);
}

/* ---- frost, rooms, plans ----------------------------------------------- */

static Source plant(void)
{
    return (Source){.capacity = 1500, .sustained = 1500, .set_kpa = 415, .has_vap = true,
                    .fin_area = 30, .gap_mm = 60, .changeover_h = 8, .air_c = 12, .rh = 85,
                    .tank_l = 5000, .level = 0.8};
}

static void test_frost(void)
{
    Source s = plant();
    /* dry air: boiling length and then one exponential, in closed form */
    double q = 900;
    double mdot = q / 60000 * gas_oxygen.normal_density;
    double u = 1 / (1 / 9.0 + 1 / 60.0);
    double ta = 12 + 273.15;
    double boil = 220e3 * mdot / (u * (ta - 122));
    s.fin_area = 7;
    double want = ta - (ta - 122) * exp(-u * (7 - boil) / (mdot * 950)) - 273.15;
    CHECK(want > -60 && want < 0);
    CLOSE(frost_dry_outlet_c(&s, q), want, 1e-9);
    s = plant();
    Frost f;
    frost_run(&s, 900, 200, &f);
    CHECK(f.reached && f.hours > 1 && f.hours < 200);
    /* five times finer in space and time changes the answer by under 3 % */
    Frost fine;
    frost_march(&s, 900, 200, 200, 60, &fine);
    printf("  frost: %.2f h to trip, %.2f h on a 25x finer grid\n", f.hours, fine.hours);
    CLOSE(f.hours / fine.hours, 1, 0.03);
    /* harder, wetter: sooner */
    double last = 1e9;
    for (double flow = 300; flow <= 1500; flow += 100) {
        frost_run(&s, flow, 400, &f);
        CHECK(f.hours <= last);
        last = f.hours;
    }
    double cap = frost_capacity(&s, 8);
    frost_run(&s, cap, 8, &f);
    CHECK(!f.reached);
    frost_run(&s, cap * 1.01, 8, &f);
    CHECK(f.reached || cap > 1495);
    Source dry = s;
    dry.rh = 20;
    CHECK(frost_capacity(&dry, 8) >= cap);
    CLOSE(tank_hours(&s, 1000, 0.25), 0.55 * 5000 * 857 / 1000 / 60, 1e-9);
    CHECK(isinf(tank_hours(&s, 0, 0.25)));
}

static void test_rooms(void)
{
    Ward w = {.beds = 6, .volume = 180, .ach = 6, .mixing = 0.5};
    double q = 360;
    double air = 180 * 1000 * 6 / 60.0 * 0.5;
    double c = room_o2(&w, q);
    CLOSE(c * (air + q), 0.2095 * air + q, 1e-9);
    double t = room_minutes_to(&w, q, 0.23);
    /* integrate the mixing equation to the same moment */
    double x = 0.2095;
    int n = 200000;
    for (int i = 0; i < n; i++) {
        double h = t / n;
        double mid = x + 0.5 * h * (0.2095 * air + q - x * (air + q)) / 180000;
        x += h * (0.2095 * air + q - mid * (air + q)) / 180000;
    }
    CLOSE(x, 0.23, 1e-8);
    w.ach = room_ach_needed(&w, q, 0.235);
    CLOSE(room_o2(&w, q), 0.235, 1e-12);
    CHECK(isinf(room_minutes_to(&w, q, 0.2351)));
    CHECK(room_o2(&w, 0) == 0.2095);
}

static const char *two_wards =
    "node a\nnode b\nnode c\nsource s at a set 415 capacity 1000\n"
    "pipe ab a b bore 20 length 60\npipe bc b c bore 10 length 60\n"
    "ward wb \"B\" at b beds 10\nward wc \"C\" at c beds 8\npatients wc hfno 1\n"
    "option ring cost 9000 newpipe a c bore 20 length 90\n"
    "option fat cost 4000 rebore bc 20\noption fat2 cost 5000 rebore bc 26\n"
    "option big cost 20000 capacity s 2000\n";

static void test_plans(void)
{
    Model *m = parse_ok(two_wards);
    Outage o[MAX_EDGES];
    int n = contingency(m, NULL, o);
    CHECK(n == 3);
    CHECK(o[0].beds_dark == 18 && o[1].beds_dark == 18);
    CHECK(o[2].beds_dark == 8 && o[2].index == 1);
    CLOSE(o[2].short_flow, 60, 1e-9);
    Upgrade u[16];
    int tried;
    int k = upgrade_front(m, NULL, TH_HFNO, 30000, u, 16, &tried);
    /* 16 subsets less the four with both rebores, less the ones over budget */
    CHECK(tried > 8 && tried <= 12);
    CHECK(u[0].mask == 0 && u[0].cost == 0);
    for (int i = 1; i < k; i++)
        CHECK(u[i].cost > u[i - 1].cost && u[i].capacity > u[i - 1].capacity);
    Model *with = xcalloc(1, sizeof *with);
    double th[4] = {0.1, 0.2, 5.0, 0};
    double out[MAX_EDGES];
    model_apply(m, 1, th, with, out);
    CHECK(with->n_pipes == 3 && out[2] == 0.0 && out[3] == 5.0 && out[1] == 0.2);
    model_apply(m, 2, th, with, out);
    CHECK(with->pipes[1].bore == 20 && out[1] == 0.0);
    free(with);
    free(m);
}

/* ---- input handling ---------------------------------------------------- */

static void expect_error(const char *text, const char *part, int line)
{
    Model *m = xcalloc(1, sizeof *m);
    Err e = {0};
    bool ok = model_parse(text, strlen(text), m, &e);
    CHECK(!ok);
    if (ok || !strstr(e.msg, part) || e.line != line) {
        printf("  for %.40s... got line %d: %s\n", text, e.line, e.msg);
        failures++;
    }
    free(m);
}

static void test_bad_input(void)
{
#define HEAD "node a\nnode b\nsource s at a set 415 capacity 1000\n"
    expect_error("", "no oxygen source", 0);
    expect_error(HEAD, "no wards", 0);
    expect_error("node a\nnode a\n", "twice", 2);
    expect_error("node a b\n", "unknown setting", 1);
    expect_error("node a height nan\n", "not a number", 1);
    expect_error("node a height 1e999\n", "not a number", 1);
    expect_error("node a height 0x10\n", "not a number", 1);
    expect_error("node a height 9999\n", "between", 1);
    expect_error("node a height\n", "needs a value", 1);
    expect_error("node a height 1 height 2\n", "given twice", 1);
    expect_error("node ../x\n", "letters", 1);
    expect_error("node aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n", "1 to 31", 1);
    expect_error("launch missiles\n", "unknown statement", 1);
    expect_error("node \x01\n", "ASCII", 1);
    expect_error("node \xc3\xa9\n", "ASCII", 1);
    expect_error("hospital \"open\n", "closing quote", 1);
    expect_error("hospital a\"b\"\n", "quote", 1);
    expect_error(HEAD "pipe p a a bore 20 length 3\n", "different", 4);
    expect_error(HEAD "pipe p a z bore 20 length 3\n", "no node", 4);
    expect_error(HEAD "pipe p a b bore 20\n", "required", 4);
    expect_error(HEAD "pipe p a b bore -20 length 4\n", "between", 4);
    expect_error(HEAD "ward w \"W\" at b beds 2.5\n", "whole", 4);
    expect_error(HEAD "ward w \"W\" at b beds 2 volume 50\n", "together", 4);
    expect_error(HEAD "ward w \"W\" at b beds 2\nward v \"V\" at b beds 2\n", "already at", 5);
    expect_error(HEAD "ward w \"W\" at b beds 2\npatients w hfno 3\n", "but 3 patients", 5);
    expect_error(HEAD "ward w \"W\" at b beds 2\npatients w aspirin 3\n", "unknown therapy", 5);
    expect_error(HEAD "ward w \"W\" at b beds 2\nloadtest draw w 9999 read w 400\n", "between", 5);
    expect_error(HEAD "vaporiser s area 1 gap 10 changeover 168 air -20 humidity 100\n",
                 "cannot sustain", 4);
    expect_error(HEAD "option o cost 5 rebore zz 20\n", "no pipe", 4);
    expect_error("a b c d e f g h i j k l m n o p q r s t u v w x y z a b c d e f g h i j k l m n o p\n",
                 "too many words", 1);
    char *big = xcalloc(2000, 1);
    memset(big, 'x', 1500);
    expect_error(big, "longer than", 1);
    free(big);
    /* limits on counts */
    char *many = xcalloc(40000, 1);
    size_t at = 0;
    for (int i = 0; i < MAX_NODES + 1; i++)
        at += (size_t)snprintf(many + at, 40000 - at, "node n%d\n", i);
    expect_error(many, "too many nodes", MAX_NODES + 1);
    free(many);
    /* things that are fine */
    Model *m = parse_ok("# hi\r\n\r\nhospital \"A # b\" # c\r\n" HEAD
                        "pipe p a b bore 20 length 3 closed#x\nward w \"W\" at b beds 2");
    CHECK(strcmp(m->name, "A # b") == 0);
    CHECK(!m->pipes[0].open);
    Err e;
    CHECK(!model_load("/dev/zero", m, &e) && strstr(e.msg, "regular"));
    CHECK(!model_load("/", m, &e) && strstr(e.msg, "regular"));
    CHECK(!model_load("/no/such", m, &e) && strstr(e.msg, "cannot open"));
    free(m);
}

/* Mutation fuzzing: the parser must never crash, and whatever it accepts must be
 * solvable without a crash, a hang or a NaN. Run under ASan and UBSan. */
static void test_fuzz(void)
{
    static const char *words[] = {"node",  "pipe", "source", "ward", "at",  "bore",  "length",
                                  "nan",   "-1",   "1e9",    "0",    "a",   "b",     "\"",
                                  "#",     "\n",   "closed", "beds", "300", "0.1",   "patients",
                                  "hfno",  "wc",   "option", "cost", "set", "height 400"};
    Rng r;
    rng_seed(&r, 123);
    int accepted = 0;
    Model *m = xcalloc(1, sizeof *m);
    Net *net = xcalloc(1, sizeof *net);
    Flow *f = xcalloc(1, sizeof *f);
    for (int trial = 0; trial < 20000; trial++) {
        char buf[2048];
        size_t len = strlen(two_wards);
        memcpy(buf, two_wards, len + 1);
        int edits = 1 + rng_below(&r, 4);
        for (int i = 0; i < edits; i++) {
            size_t at = (size_t)rng_below(&r, (int)len);
            int kind = rng_below(&r, 4);
            if (kind == 0) {
                buf[at] = (char)rng_below(&r, 256);
            } else if (kind == 1) {
                size_t cut = (size_t)rng_below(&r, 12);
                if (at + cut > len)
                    cut = len - at;
                memmove(buf + at, buf + at + cut, len - at - cut + 1);
                len -= cut;
            } else if (kind == 2) {
                buf[at] = (char)('0' + rng_below(&r, 10));
            } else {
                const char *w = words[rng_below(&r, (int)(sizeof words / sizeof words[0]))];
                size_t n = strlen(w);
                memmove(buf + at + n, buf + at, len - at + 1);
                memcpy(buf + at, w, n);
                len += n;
            }
        }
        Err e = {0};
        if (!model_parse(buf, len, m, &e)) {
            if (!e.msg[0])
                CHECK(!"error without a message");
            continue;
        }
        accepted++;
        double d[MAX_NODES];
        net_init(net, m, NULL);
        net_demand(m, d);
        bool ok = net_solve(net, d, DEMAND_PRESSURE, f);
        for (int i = 0; i < m->n_nodes; i++)
            ok = ok && isfinite(f->gauge[i]);
        if (!ok)
            CHECK(!"fuzzed model did not solve");
        if (accepted % 20 == 0) {
            Surge s;
            surge_max(net, TH_CPAP, &s);
            CHECK(s.total >= 0);
        }
        net_free(net);
    }
    printf("  fuzz: 20000 mutated files, %d accepted and solved\n", accepted);
    CHECK(accepted > 500);
    free(m);
    free(net);
    free(f);
}

int main(void)
{
    static const struct {
        const char *name;
        void (*fn)(void);
    } tests[] = {{"distributions", test_distributions},
                 {"skyline solver", test_skyline_matches_dense},
                 {"pipe law", test_pipe_law},
                 {"published table", test_published_table},
                 {"height", test_height},
                 {"network balance", test_balance_and_uniqueness},
                 {"parallel pipes, plant curve", test_parallel_pipes},
                 {"adjoints", test_adjoint},
                 {"surge against brute force", test_surge_against_brute_force},
                 {"calibration", test_calibration},
                 {"bad reading", test_bad_reading_is_named},
                 {"next test", test_next_test_prediction},
                 {"subset simulation", test_subset_closed_form},
                 {"subset bias", test_subset_bias},
                 {"risk against crude", test_risk_against_crude},
                 {"frost", test_frost},
                 {"rooms", test_rooms},
                 {"plans", test_plans},
                 {"bad input", test_bad_input},
                 {"fuzz", test_fuzz}};
    for (size_t i = 0; i < sizeof tests / sizeof tests[0]; i++) {
        printf("%s\n", tests[i].name);
        fflush(stdout);
        tests[i].fn();
    }
    printf("%d checks, %d failures\n", checks, failures);
    return failures != 0;
}
