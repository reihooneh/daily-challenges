/* Command line and terminal output. */
#include "oxreach.h"

#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    const char *file, *out;
    int therapy, count;
    double growth, budget;
    uint64_t seed;
    bool as_drawn;
} Args;

typedef struct {
    Model *m;
    Calib c;
    Args a;
} App;

static const char usage[] =
    "Oxreach " OXR_VERSION ": will the oxygen reach the last bed?\n"
    "\n"
    "usage: oxreach COMMAND FILE [options]\n"
    "\n"
    "  pressures   pressure at every ward now, and what the pipes are losing\n"
    "  surge       most extra patients each ward, and the whole hospital, can take\n"
    "  place N     where to put N extra patients so the weakest bed keeps most pressure\n"
    "  outages     every single pipe or plant failure, worst first\n"
    "  calibrate   learn the real pipes from load tests, flag readings that don't fit\n"
    "  nexttest    which load test would teach you most\n"
    "  risk        chance that a bed drops below the limit, and what causes it\n"
    "  ice         how long the vaporiser and tank last\n"
    "  rooms       oxygen building up in ward air (fire risk)\n"
    "  upgrade     which works buy the most patients for the money\n"
    "  report      everything, as one HTML page (-o FILE)\n"
    "  validate    accuracy checks on random hospitals (no FILE)\n"
    "  bench       timings (no FILE)\n"
    "\n"
    "options: --therapy nasal|mask|vent|cpap|hfno   (default hfno)\n"
    "         --growth X    scale today's demand for risk (default 1)\n"
    "         --budget N    for upgrade (default: no limit)\n"
    "         --seed N      for the simulations (default 1)\n"
    "         --as-drawn    ignore load tests, use the pipes as drawn\n"
    "         -o FILE       for report\n";

static const double *theta_of(const App *app)
{
    return app->a.as_drawn ? NULL : app->c.theta;
}

static void bar(double value, double full, int width)
{
    int n = (int)lround(fmin(fmax(value / full, 0.0), 1.0) * width);
    for (int i = 0; i < width; i++)
        putchar(i < n ? '#' : '.');
}

static Net *open_net(const App *app)
{
    Net *net = xcalloc(1, sizeof *net);
    net_init(net, app->m, theta_of(app));
    return net;
}

static void close_net(Net *net)
{
    net_free(net);
    free(net);
}

static void heading(const App *app, const char *what)
{
    printf("%s\n%s%s\n\n", app->m->name, what,
           app->m->n_tests && !app->a.as_drawn ? " (pipes as calibrated from load tests)" : "");
}

static int cmd_pressures(App *app)
{
    const Model *m = app->m;
    Net *net = open_net(app);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    net_demand(m, d);
    bool ok = net_solve(net, d, DEMAND_PRESSURE, f);
    heading(app, "Pressure at the beds now");
    printf("%-24s %7s %7s  room above %.0f kPa\n", "ward", "L/min", "kPa", m->line_min);
    for (int w = 0; w < m->n_wards; w++) {
        int i = m->wards[w].node;
        printf("%-24.24s %7.0f ", m->wards[w].label, d[i]);
        if (!net->live[i]) {
            printf("      -  CUT OFF\n");
            continue;
        }
        printf("%7.1f  ", f->gauge[i]);
        bar(f->gauge[i] - m->line_min, 50, 25);
        printf("%s\n", f->gauge[i] < m->line_min ? "  LOW" : "");
    }
    printf("\n%-24s %7s %7s %9s %7s\n", "plant", "L/min", "of cap.", "outlet", "");
    for (int s = 0; s < m->n_sources; s++) {
        const Source *src = &m->sources[s];
        double q = f->q[m->n_pipes + s];
        printf("%-24s %7.0f %6.0f%% %6.1f kPa%s\n", src->id, q, 100 * q / src->sustained,
               f->gauge[src->node], q > src->sustained ? "  OVERLOADED" : "");
    }
    /* the pipes that cost the weakest bed most */
    double margin;
    int worst = worst_ward(m, net, f, &margin);
    printf("\nWeakest bed: %s, %.1f kPa %s the limit. Pipes losing most pressure:\n",
           m->wards[worst].label, fabs(margin), margin >= 0 ? "above" : "below");
    bool used[MAX_PIPES] = {false};
    for (int k = 0; k < 4 && k < m->n_pipes; k++) {
        int top = -1;
        double most = -1;
        for (int e = 0; e < m->n_pipes; e++) {
            double loss = fabs(f->gauge[m->pipes[e].a] - f->gauge[m->pipes[e].b]);
            if (!used[e] && net->pipe_on[e] && net->live[m->pipes[e].a] && loss > most) {
                most = loss;
                top = e;
            }
        }
        if (top < 0)
            break;
        used[top] = true;
        printf("  %-20s %6.1f kPa at %.0f L/min\n", m->pipes[top].id, most, fabs(f->q[top]));
    }
    free(f);
    close_net(net);
    return ok ? (margin < 0 ? 1 : 0) : 3;
}

static void print_allocation(const Model *m, const Surge *s)
{
    for (int w = 0; w < m->n_wards; w++)
        if (s->alloc[w] > 0)
            printf("  %3d  %s\n", s->alloc[w], m->wards[w].label);
    printf("Weakest bed then: %s, %.1f kPa above the limit.\n", m->wards[s->tail_ward].label,
           s->margin);
}

static const char *certainty(const Surge *s)
{
    if (s->proven)
        return "proven best for this network";
    return s->bound > s->total ? "best found before the search limit"
                               : "best found; a ringed network rules out a proof";
}

static int cmd_surge(App *app)
{
    const Model *m = app->m;
    const char *t = therapy_title[app->a.therapy];
    Net *net = open_net(app);
    Surge s;
    surge_max(net, app->a.therapy, &s);
    heading(app, "Room for more patients");
    if (!s.base_ok) {
        printf("Today's demand already breaks a limit. Run 'pressures' first.\n");
        close_net(net);
        return 1;
    }
    printf("Extra %s patients (%.0f L/min each)\n\n", t, m->therapy_flow[app->a.therapy]);
    printf("%-24s %10s  %-11s %s\n", "ward", "free beds", "alone", "stopped by");
    for (int w = 0; w < m->n_wards; w++)
        printf("%-24.24s %10.0f  %-11d %s\n", m->wards[w].label,
               m->wards[w].beds - ward_patients(m, w), s.alone[w], s.limit[w]);
    int sum = 0;
    for (int w = 0; w < m->n_wards; w++)
        sum += s.alone[w];
    printf("\nWhole hospital: %d extra %s patients at once (%s).\n", s.total, t, certainty(&s));
    if (s.bound > s.total && net_is_tree(net))
        printf("No plan can place more than %d.\n", s.bound);
    if (sum > s.total)
        printf("The wards' own limits add up to %d. They can't all be used together.\n", sum);
    for (int i = 0; i < m->n_sources; i++)
        if (m->sources[i].sustained < 0.995 * m->sources[i].capacity)
            printf("Plant %s is counted at %.0f of its rated %.0f L/min, because ice limits it.\n",
                   m->sources[i].id, m->sources[i].sustained, m->sources[i].capacity);
    printf("One way to place them:\n");
    print_allocation(m, &s);
    close_net(net);
    return 0;
}

static int cmd_place(App *app)
{
    Net *net = open_net(app);
    Surge s;
    bool ok = surge_place(net, app->a.therapy, app->a.count, &s);
    heading(app, "Where to put them");
    if (!s.base_ok)
        printf("Today's demand already breaks a limit. Run 'pressures' first.\n");
    else if (!ok)
        printf("%d extra %s patients don't fit. The most is %d.\n", app->a.count,
               therapy_title[app->a.therapy], s.total);
    else {
        printf("%d extra %s patients (%s):\n", s.total, therapy_title[app->a.therapy],
               certainty(&s));
        print_allocation(app->m, &s);
    }
    close_net(net);
    return ok ? 0 : 1;
}

static int cmd_outages(App *app)
{
    const Model *m = app->m;
    Outage o[MAX_EDGES];
    int n = contingency(m, theta_of(app), o);
    heading(app, "If one thing fails");
    printf("%-22s %10s %10s %11s %12s\n", "lost", "beds dark", "wards low", "short L/min",
           "lowest kPa");
    for (int i = 0; i < n && i < 20; i++) {
        const char *id = o[i].is_source ? m->sources[o[i].index].id : m->pipes[o[i].index].id;
        printf("%-5s %-16.16s %10d %10d %11.0f ", o[i].is_source ? "plant" : "pipe", id,
               o[i].beds_dark, o[i].wards_low, o[i].short_flow);
        if (isfinite(o[i].worst))
            printf("%12.1f\n", o[i].worst);
        else
            printf("%12s\n", "-");
    }
    int harmless = 0;
    for (int i = 0; i < n; i++)
        harmless += o[i].beds_dark == 0 && o[i].wards_low == 0;
    printf("\n%d of %d single failures leave every ward above the limit.\n", harmless, n);
    return 0;
}

static int cmd_calibrate(App *app)
{
    const Model *m = app->m;
    const Calib *c = &app->c;
    if (m->n_tests == 0) {
        printf("No load tests in this file. Run 'nexttest' to see which to do first.\n");
        return 1;
    }
    printf("%s\nWhat the load tests say about the pipes\n\n", m->name);
    printf("%-22s %8s %9s %8s %6s\n", "test", "read", "fitted", "misfit", "sd's");
    int flagged = 0;
    for (int k = 0; k < m->n_tests; k++) {
        const LoadTest *t = &m->tests[k];
        bool bad = fabs(c->residual_z[k]) > 3;
        flagged += bad;
        printf("%-10.10s %4.0f L/min %8.1f %9.1f %8.1f %6.1f%s\n", m->wards[t->flow_ward].id,
               t->flow, t->reading, c->predicted[k], t->reading - c->predicted[k],
               c->residual_z[k], bad ? "  CHECK THIS READING" : "");
    }
    printf("\nOverall fit: misfit %.1f for %d readings (p = %.3f)%s\n", c->chi2, m->n_tests,
           c->p_value, c->p_value < 0.01 ? "  the drawing and the readings disagree" : "");
    printf("\n%-20s %9s   %-16s %s\n", "pipe", "friction", "95% range", "learned");
    for (int e = 0; e < m->n_pipes; e++) {
        double sd = sqrt(c->cov[e * c->n + e]);
        double learned = 1 - sd / m->sd_pipe;
        if (learned < 0.05)
            continue;
        printf("%-20.20s %8.2fx   %.2fx to %.2fx %6.0f%% ", m->pipes[e].id, exp(c->theta[e]),
               exp(c->theta[e] - 1.96 * sd), exp(c->theta[e] + 1.96 * sd), 100 * learned);
        bar(learned, 1, 12);
        putchar('\n');
    }
    for (int s = 0; s < m->n_sources; s++) {
        int i = m->n_pipes + s;
        printf("%-20.20s %+8.1f kPa set point, +- %.1f\n", m->sources[s].id, c->theta[i],
               1.96 * sqrt(c->cov[i * c->n + i]));
    }
    printf("\nPipes the tests say nothing about are left out.\n");
    return flagged || c->p_value < 0.01 ? 1 : 0;
}

static int cmd_nexttest(App *app)
{
    const Model *m = app->m;
    TestPlan p[6];
    int n = next_tests(m, &app->c, 1.0, p, 6);
    printf("%s\nLoad tests worth doing next (gauge good to 1 kPa)\n\n", m->name);
    printf("%-18s %8s  %-18s %22s %10s\n", "draw at", "L/min", "read at", "error bar, weakest bed",
           "lowest");
    for (int i = 0; i < n; i++)
        printf("%-18.18s %8.0f  %-18.18s %8.2f -> %5.2f kPa %9.1f%s\n",
               m->wards[p[i].flow_ward].id, p[i].flow, m->wards[p[i].read_ward].id,
               p[i].sd_before, p[i].sd_after, p[i].lowest, p[i].safe ? "" : "  UNSAFE NOW");
    printf("\n\"lowest\" is the weakest bed's predicted pressure during the test.\n");
    return 0;
}

static void chance(double p)
{
    if (p < 1e-9)
        printf("less than 1 in a billion");
    else if (p >= 0.01)
        printf("%.1f%%", 100 * p);
    else
        printf("1 in %.0f", 1 / p);
}

static int cmd_risk(App *app)
{
    const Model *m = app->m;
    Risk r;
    risk_assess(m, &app->c, app->a.growth, 1000, 8, app->a.seed, &r);
    heading(app, "Chance that a bed drops below the limit at peak demand");
    printf("Demand: %.0f%% of today's, +-%.0f%% hospital-wide and +-%.0f%% per ward\n",
           100 * app->a.growth, 100 * m->sd_common, 100 * m->sd_ward);
    printf("Typical margin at the weakest bed: %.1f kPa\n\n", r.median_margin);
    printf("Chance: ");
    chance(r.sub.p);
    if (r.sub.p < 1e-9) {
        printf(", too rare for this method to measure\n");
        risk_free(&r);
        return 0;
    }
    printf("   (95%% interval ");
    chance(r.sub.lo);
    printf(" to ");
    chance(r.sub.hi);
    printf(", %ld network solves)\n\nWhat the failures have in common (standard deviations "
           "from normal):\n", r.sub.evals);
    struct {
        const char *kind, *name;
        double z;
    } top[MAX_WARDS + MAX_PIPES + 1];
    int n = 0;
    top[n].kind = "demand";
    top[n].name = "whole hospital";
    top[n++].z = r.z_common;
    for (int w = 0; w < m->n_wards; w++, n++) {
        top[n].kind = "demand";
        top[n].name = m->wards[w].label;
        top[n].z = r.z_ward[w];
    }
    for (int e = 0; e < m->n_pipes; e++, n++) {
        top[n].kind = "friction";
        top[n].name = m->pipes[e].id;
        top[n].z = r.z_pipe[e];
    }
    for (int k = 0; k < 5 && k < n; k++) {
        int best = k;
        for (int i = k + 1; i < n; i++)
            if (fabs(top[i].z) > fabs(top[best].z))
                best = i;
        if (best != k) {
            const char *kind = top[k].kind;
            const char *name = top[k].name;
            double z = top[k].z;
            top[k] = top[best];
            top[best].kind = kind;
            top[best].name = name;
            top[best].z = z;
        }
        printf("  %-9s %-24.24s %+5.2f  ", top[k].kind, top[k].name, top[k].z);
        bar(fabs(top[k].z), 3, 24);
        putchar('\n');
    }
    risk_free(&r);
    return 0;
}

static int cmd_ice(App *app)
{
    const Model *m = app->m;
    Net *net = open_net(app);
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    net_demand(m, d);
    net_solve(net, d, DEMAND_PRESSURE, f);
    heading(app, "Vaporiser and tank");
    int shown = 0;
    for (int s = 0; s < m->n_sources; s++) {
        const Source *src = &m->sources[s];
        double q = f->q[m->n_pipes + s];
        if (src->has_vap) {
            shown++;
            printf("%s: %.0f m2 of fin per bank, air %.0f C at %.0f%% humidity, changeover every "
                   "%.0f h\n\n", src->id, src->fin_area, src->air_c, src->rh, src->changeover_h);
            printf("%12s  %s\n", "L/min", "hours until the outlet falls to -20 C");
            for (int k = 1; k <= 8; k++) {
                double flow = src->capacity * k / 8;
                Frost r;
                frost_run(src, flow, 72, &r);
                printf("%12.0f  ", flow);
                bar(r.hours, 72, 36);
                printf(" %s%.1f%s\n", r.reached ? "" : ">", r.hours,
                       r.hours < src->changeover_h ? "  ices before changeover" : "");
            }
            printf("\nRated %.0f L/min; ice allows %.0f L/min for a full %.0f h. Now %.0f L/min.\n",
                   src->capacity, frost_capacity(src, src->changeover_h), src->changeover_h, q);
        }
        if (src->tank_l > 0) {
            shown++;
            double h = tank_hours(src, q, 0.25);
            if (isfinite(h))
                printf("%s: tank %.0f%% full, %.1f days to the 25%% refill mark at today's use\n",
                       src->id, 100 * src->level, h / 24);
        }
    }
    if (!shown)
        printf("No vaporiser or tank details in this file.\n");
    free(f);
    close_net(net);
    return 0;
}

static int cmd_rooms(App *app)
{
    const Model *m = app->m;
    heading(app, "Oxygen building up in ward air");
    printf("%-24s %7s %7s %12s %9s %8s\n", "ward", "L/min", "O2 %", "minutes to", "air/h now",
           "needed");
    int over = 0;
    for (int w = 0; w < m->n_wards; w++) {
        const Ward *wd = &m->wards[w];
        double q = ward_demand(m, w);
        if (wd->volume <= 0) {
            printf("%-24.24s %7.0f       -  (no room data)\n", wd->label, q);
            continue;
        }
        double t = room_minutes_to(wd, q, m->o2_limit);
        bool bad = isfinite(t);
        over += bad;
        printf("%-24.24s %7.0f %7.2f ", wd->label, q, 100 * room_o2(wd, q));
        if (bad)
            printf("%12.0f", t);
        else
            printf("%12s", "never");
        printf(" %9.1f %8.1f%s\n", wd->ach, room_ach_needed(wd, q, m->o2_limit),
               bad ? "  FIRE RISK" : "");
    }
    printf("\nLimit %.1f%%. \"minutes to\" is from fresh air to the limit with doors closed.\n",
           100 * m->o2_limit);
    return over ? 1 : 0;
}

static void print_options(const Model *m, unsigned mask)
{
    const char *sep = "";
    if (!mask)
        printf("(as it is)");
    for (int i = 0; i < m->n_options; i++)
        if (mask >> i & 1u) {
            printf("%s%s", sep, m->options[i].id);
            sep = " + ";
        }
}

static int cmd_upgrade(App *app)
{
    const Model *m = app->m;
    if (m->n_options == 0) {
        printf("No options in this file.\n");
        return 1;
    }
    Upgrade u[64];
    int tried;
    int n = upgrade_front(m, theta_of(app), app->a.therapy, app->a.budget, u, 64, &tried);
    heading(app, "What to build");
    if (tried < 0)
        printf("Out of time after %d combinations, so cheaper ways may exist. Try a lower "
               "--budget.\n\n", -tried);
    else
        printf("%d combinations checked. Each line is the cheapest way to that many "
               "patients.\n\n", tried);
    printf("%10s %8s  %s\n", "cost", "extra", "works");
    for (int i = 0; i < n; i++) {
        printf("%10.0f %8d  ", u[i].cost, u[i].capacity < 0 ? 0 : u[i].capacity);
        print_options(m, u[i].mask);
        putchar('\n');
    }
    return 0;
}

static int cmd_report(App *app)
{
    Err e = {0};
    if (!app->a.out) {
        fprintf(stderr, "oxreach: report needs -o FILE\n");
        return 2;
    }
    if (!report_write(app->a.out, app->m, &app->c, app->a.therapy, app->a.seed, &e)) {
        fprintf(stderr, "oxreach: %s\n", e.msg);
        return 2;
    }
    printf("Wrote %s\n", app->a.out);
    return 0;
}

/* ---- checks that need no file ------------------------------------------ */

static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec;
}

static int by_value(const void *a, const void *b)
{
    double x = *(const double *)a;
    double y = *(const double *)b;
    return (x > y) - (x < y);
}

/* Adds one patient at a time, cycling round the wards that still have a bed. If
 * stop_at_first is set it ends at the first bed to go low, which is what happens when
 * nobody looks at the pipes. Otherwise it takes that patient back, skips the ward and
 * carries on: the best that trial and error with a pressure gauge could do. */
static int take_turns(Net *net, double flow, bool stop_at_first, bool *plant_fine)
{
    const Model *m = net->m;
    Flow *f = xcalloc(1, sizeof *f);
    double d[MAX_NODES] = {0};
    int room[MAX_WARDS];
    int n = 0;
    int open = 0;
    net_demand(m, d);
    for (int w = 0; w < m->n_wards; w++) {
        room[w] = room_headroom(m, w, TH_HFNO);
        open += room[w] > 0;
    }
    for (int w = 0; open > 0; w = (w + 1) % m->n_wards) {
        if (room[w] == 0)
            continue;
        d[m->wards[w].node] += flow;
        net_solve(net, d, DEMAND_FIXED, f);
        double margin;
        worst_ward(m, net, f, &margin);
        bool plant_ok = f->q[m->n_pipes] <= m->sources[0].sustained;
        if (margin >= 0 && plant_ok) {
            n++;
            open -= --room[w] == 0;
            continue;
        }
        if (stop_at_first) {
            *plant_fine = plant_ok;
            break;
        }
        d[m->wards[w].node] -= flow;
        room[w] = 0;
        open--;
    }
    free(f);
    return n;
}

static int cmd_validate(uint64_t seed)
{
    enum { HOSPITALS = 300 };
    double ratio[HOSPITALS];
    double careful[HOSPITALS];
    int n = 0;
    int starts_low = 0;
    int hidden = 0;
    int failed = 0;
    Rng rng;
    Model *m = xcalloc(1, sizeof *m);
    Net *net = xcalloc(1, sizeof *net);
    rng_seed(&rng, seed);
    for (int i = 0; i < HOSPITALS; i++) {
        synth_hospital(&rng, 6 + rng_below(&rng, 10), i % 2, m);
        net_init(net, m, NULL);
        Surge s;
        surge_max(net, TH_HFNO, &s);
        if (!s.base_ok) {
            starts_low++;
        } else if (s.total > 0) {
            bool plant_fine = false;
            int turns = take_turns(net, m->therapy_flow[TH_HFNO], true, &plant_fine);
            if (turns < s.total) {
                failed++;
                hidden += plant_fine;
            }
            int trial = take_turns(net, m->therapy_flow[TH_HFNO], false, &plant_fine);
            careful[n] = (double)trial / s.total;
            ratio[n++] = (double)turns / s.total;
        }
        net_free(net);
    }
    qsort(ratio, (size_t)n, sizeof *ratio, by_value);
    qsort(careful, (size_t)n, sizeof *careful, by_value);
    printf("%d random hospitals (seed %llu), extra high-flow patients\n\n", HOSPITALS,
           (unsigned long long)seed);
    printf("  already below the limit before the surge     %4d\n", starts_low);
    printf("  had room for more                            %4d\n", n);
    printf("\nBaseline: take turns round the wards with free beds until something fails\n\n");
    printf("  baseline stops before the true capacity      %4d of %d\n", failed, n);
    printf("  ... while the plant was still within rating   %4d of %d (the bed's pipe failed, "
           "not the plant)\n", hidden, failed);
    printf("  patients it fits, of the best plan's: median %.0f%%, quartiles %.0f%% to %.0f%%\n",
           100 * ratio[n / 2], 100 * ratio[n / 4], 100 * ratio[3 * n / 4]);

    printf("\nCareful baseline: undo each patient who makes a bed go low, and carry on\n\n");
    printf("  patients it fits, of the best plan's: median %.0f%%, quartiles %.0f%% to %.0f%%\n",
           100 * careful[n / 2], 100 * careful[n / 4], 100 * careful[3 * n / 4]);

    printf("\nRare-event estimate against plain simulation\n\n");
    rng_seed(&rng, 503);
    synth_hospital(&rng, 6, false, m);
    Calib c;
    calibrate(m, &c);
    printf("  %8s %26s %12s %26s %12s\n", "limit", "subset simulation", "solves",
           "plain simulation", "solves");
    for (double lim = 400; lim >= 388; lim -= 4) {
        Risk r;
        m->line_min = lim;
        risk_assess(m, &c, 1, 1000, 8, seed + (uint64_t)lim, &r);
        long crude_n = 200000;
        double p = risk_crude(m, &c, 1, crude_n, seed + 1);
        printf("  %8.0f %8.2e [%.1e, %.1e] %9ld %12.2e +- %.1e %9ld\n", lim, r.sub.p, r.sub.lo,
               r.sub.hi, r.sub.evals, p, 1.96 * sqrt(p / (double)crude_n), crude_n);
        risk_free(&r);
    }
    calib_free(&c);
    free(net);
    free(m);
    return 0;
}

static int cmd_bench(uint64_t seed)
{
    static const int sizes[] = {6, 12, 24, 40};
    printf("%8s %8s %8s %14s %12s %12s\n", "wards", "nodes", "pipes", "solve us", "surge ms",
           "outages ms");
    for (int k = 0; k < 4; k++) {
        Rng rng;
        Model *m = xcalloc(1, sizeof *m);
        Net *net = xcalloc(1, sizeof *net);
        Flow *f = xcalloc(1, sizeof *f);
        Outage *o = xcalloc(MAX_EDGES, sizeof *o);
        double d[MAX_NODES];
        rng_seed(&rng, seed + (uint64_t)k);
        synth_hospital(&rng, sizes[k], true, m);
        net_init(net, m, NULL);
        net_demand(m, d);
        double t0 = now();
        for (int i = 0; i < 2000; i++)
            net_solve(net, d, DEMAND_PRESSURE, f);
        double t1 = now();
        Surge s;
        for (int i = 0; i < 10; i++)
            surge_max(net, TH_HFNO, &s);
        double t2 = now();
        for (int i = 0; i < 10; i++)
            contingency(m, NULL, o);
        double t3 = now();
        printf("%8d %8d %8d %14.1f %12.2f %12.2f\n", sizes[k], m->n_nodes, m->n_pipes,
               (t1 - t0) / 2000 * 1e6, (t2 - t1) / 10 * 1e3, (t3 - t2) / 10 * 1e3);
        net_free(net);
        free(o);
        free(f);
        free(net);
        free(m);
    }
    return 0;
}

/* ---- arguments --------------------------------------------------------- */

static bool number(const char *s, double lo, double hi, double *out)
{
    char *end;
    errno = 0;
    double v = strtod(s, &end);
    if (end == s || *end || errno || !isfinite(v) || v < lo || v > hi)
        return false;
    *out = v;
    return true;
}

static const struct {
    const char *name;
    int (*fn)(App *);
} commands[] = {{"pressures", cmd_pressures}, {"surge", cmd_surge},
                {"place", cmd_place},         {"outages", cmd_outages},
                {"calibrate", cmd_calibrate}, {"nexttest", cmd_nexttest},
                {"risk", cmd_risk},           {"ice", cmd_ice},
                {"rooms", cmd_rooms},         {"upgrade", cmd_upgrade},
                {"report", cmd_report}};

static int bad_usage(const char *why, const char *what)
{
    fprintf(stderr, "oxreach: %s%s%s\nTry 'oxreach --help'.\n", why, what ? ": " : "",
            what ? what : "");
    return 2;
}

int main(int argc, char **argv)
{
    if (argc < 2)
        return bad_usage("no command given", NULL);
    if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "help") == 0) {
        fputs(usage, stdout);
        return 0;
    }
    if (strcmp(argv[1], "--version") == 0) {
        puts("oxreach " OXR_VERSION);
        return 0;
    }
    Args a = {.therapy = TH_HFNO, .growth = 1.0, .budget = INFINITY, .seed = 1};
    const char *words[3];
    int n = 0;
    for (int i = 2; i < argc; i++) {
        const char *s = argv[i];
        double v;
        if (strcmp(s, "--as-drawn") == 0) {
            a.as_drawn = true;
            continue;
        }
        if (s[0] != '-') {
            if (n == 2)
                return bad_usage("too many arguments", s);
            words[n++] = s;
            continue;
        }
        if (++i >= argc)
            return bad_usage("this option is unknown or needs a value", s);
        const char *val = argv[i];
        if (strcmp(s, "-o") == 0) {
            a.out = val;
        } else if (strcmp(s, "--therapy") == 0) {
            int t = 0;
            while (t < TH_COUNT && strcmp(therapy_name[t], val) != 0)
                t++;
            if (t == TH_COUNT)
                return bad_usage("unknown therapy", val);
            a.therapy = t;
        } else if (strcmp(s, "--growth") == 0) {
            if (!number(val, 0.1, 20, &a.growth))
                return bad_usage("--growth must be 0.1 to 20", val);
        } else if (strcmp(s, "--budget") == 0) {
            if (!number(val, 0, 1e12, &a.budget))
                return bad_usage("--budget must be 0 to 1e12", val);
        } else if (strcmp(s, "--seed") == 0) {
            if (!number(val, 0, 4294967295.0, &v) || v != floor(v))
                return bad_usage("--seed must be a whole number up to 4294967295", val);
            a.seed = (uint64_t)v;
        } else {
            return bad_usage("unknown option", s);
        }
    }
    if (strcmp(argv[1], "validate") == 0)
        return n ? bad_usage("validate takes no file", NULL) : cmd_validate(a.seed);
    if (strcmp(argv[1], "bench") == 0)
        return n ? bad_usage("bench takes no file", NULL) : cmd_bench(a.seed);
    size_t c = 0;
    while (c < sizeof commands / sizeof commands[0] && strcmp(commands[c].name, argv[1]) != 0)
        c++;
    if (c == sizeof commands / sizeof commands[0])
        return bad_usage("unknown command", argv[1]);
    bool place = strcmp(argv[1], "place") == 0;
    if (n != (place ? 2 : 1))
        return bad_usage(place ? "expected: place N FILE" : "expected one hospital file", NULL);
    if (place) {
        double v;
        if (!number(words[0], 1, 2000, &v) || v != floor(v))
            return bad_usage("the number of patients must be a whole number, 1 to 2000", words[0]);
        a.count = (int)v;
    }
    a.file = words[n - 1];

    App app = {.m = xcalloc(1, sizeof(Model)), .a = a};
    Err e = {0};
    if (!model_load(a.file, app.m, &e)) {
        if (e.line)
            fprintf(stderr, "oxreach: %s, line %d: %s\n", a.file, e.line, e.msg);
        else
            fprintf(stderr, "oxreach: %s\n", e.msg);
        free(app.m);
        return 2;
    }
    if (a.as_drawn)
        app.m->n_tests = 0;
    calibrate(app.m, &app.c);
    int status = commands[c].fn(&app);
    calib_free(&app.c);
    free(app.m);
    if (fflush(stdout) != 0 || ferror(stdout)) {
        perror("oxreach: writing output");
        return 3;
    }
    return status;
}
