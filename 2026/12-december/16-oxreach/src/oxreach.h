/* Oxreach: shared types and module interfaces.
 *
 * Units used everywhere inside the program unless a name says otherwise:
 *   flow      normal litres per minute (L/min at 101.325 kPa and 20 C)
 *   pressure  kPa; "gauge" is relative to the air outside the pipe at that height
 *   psi       squared absolute pressure, referred to height zero, kPa^2
 *   length    m (bores in mm, roughness in um)
 */
#ifndef OXREACH_H
#define OXREACH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#define OXR_VERSION "1.0.0"

enum {
    MAX_NODES = 400,
    MAX_PIPES = 600,
    MAX_WARDS = 40,
    MAX_SOURCES = 6,
    MAX_OPTIONS = 10,
    MAX_TESTS = 64,
    MAX_EDGES = MAX_PIPES + MAX_SOURCES,
    MAX_ID = 32,
    MAX_LABEL = 64,
    MAX_FILE_BYTES = 1 << 20,
    MAX_LINE_BYTES = 1024
};

typedef enum { TH_NASAL, TH_MASK, TH_VENT, TH_CPAP, TH_HFNO, TH_COUNT } Therapy;
extern const char *const therapy_name[TH_COUNT];  /* as typed */
extern const char *const therapy_title[TH_COUNT]; /* as printed */

/* ---- util.c ------------------------------------------------------------ */

typedef struct {
    char msg[256];
    int line; /* 1-based input line, or 0 */
} Err;

bool fail(Err *e, int line, const char *fmt, ...) __attribute__((format(printf, 3, 4)));
void *xcalloc(size_t n, size_t size);

typedef struct {
    uint64_t s[4];
} Rng;
void rng_seed(Rng *r, uint64_t seed);
double rng_uniform(Rng *r); /* open interval (0,1) */
double rng_normal(Rng *r);
int rng_below(Rng *r, int n);

double normal_cdf(double z);
double chi2_sf(double x, double k); /* upper tail probability */

/* ---- linalg.c ---------------------------------------------------------- */

/* Symmetric positive definite matrix in skyline (envelope) storage after a
 * reverse Cuthill-McKee renumbering. The envelope is fixed by the graph, so the
 * symbolic work is done once per network and reused by every Newton step. */
typedef struct {
    int n;
    int *perm;   /* perm[node] = position in the factor */
    int *first;  /* first stored column of each row */
    size_t *row; /* offset such that entry (i,j) is at row[i] + j */
    size_t size;
    double *a;   /* current values, then the LDL^T factor */
} Skyline;

void sky_init(Skyline *s, int n, int m, const int *ea, const int *eb);
void sky_free(Skyline *s);
void sky_clear(Skyline *s);
void sky_add(Skyline *s, int i, int j, double v); /* i,j are node numbers */
bool sky_factor(Skyline *s);                      /* false if not positive definite */
void sky_solve(const Skyline *s, const double *b, double *x);

bool chol_dense(double *a, int n); /* lower factor in place, row major */
void chol_solve(const double *l, int n, const double *b, double *x);
void chol_inverse(const double *l, int n, double *inv);

/* ---- gas.c ------------------------------------------------------------- */

typedef struct {
    double molar_gas_const; /* J/(kg K) */
    double viscosity;       /* Pa s */
    double normal_density;  /* kg/m^3 at 101.325 kPa, 20 C */
} Gas;
extern const Gas gas_oxygen, gas_air;

#define GAS_TEMP_K 293.15
#define ATM_KPA 101.325

/* Everything about one pipe that does not change with flow. */
typedef struct {
    double c;      /* psi drop = c * phi(Re), kPa^2 */
    double re_per_q;
    double rel_rough;
    double re_switch; /* where the turbulent branch overtakes the laminar one */
} PipeLaw;

PipeLaw pipe_law(const Gas *g, double bore_mm, double length_m, double rough_um,
                 double z_from, double z_to);
double phi_of_re(const PipeLaw *l, double re, double *dphi);
double pipe_drop(const PipeLaw *l, double q, double *slope); /* psi drop, d(drop)/dq */
double pipe_flow(const PipeLaw *l, double drop, double *slope); /* q, dq/d(drop) */
double height_factor(const Gas *g, double z); /* exp(2 g z / (R T)) */
double ambient_kpa(double z);

/* ---- model.h part: the hospital as described by the user ---------------- */

typedef struct {
    char id[MAX_ID];
    double z;
} Node;

typedef struct {
    char id[MAX_ID];
    int a, b;
    double bore, length, fittings, rough;
    bool open;
} Pipe;

typedef struct {
    char id[MAX_ID];
    int node;
    double set_kpa, capacity, droop;
    /* optional liquid-oxygen plant details */
    double tank_l, level;
    bool has_vap;
    double fin_area, gap_mm, changeover_h, air_c, rh;
    double sustained; /* capacity, or less if ice limits it */
} Source;

typedef struct {
    char id[MAX_ID];
    char label[MAX_LABEL];
    int node;
    int beds;
    int accepts; /* most extra patients the ward can staff */
    double patients[TH_COUNT];
    double volume, ach, mixing; /* volume 0 = room data not given */
} Ward;

typedef enum { OPT_PIPE, OPT_BORE, OPT_SOURCE } OptionKind;
typedef struct {
    char id[MAX_ID];
    OptionKind kind;
    double cost;
    Pipe pipe;        /* OPT_PIPE: a new pipe */
    int target;       /* OPT_BORE: pipe index; OPT_SOURCE: source index */
    double value;     /* new bore, or new capacity */
} Option;

typedef struct {
    int flow_ward;   /* where the test flow is drawn */
    int read_ward;   /* where the gauge is */
    double flow, reading, sd, background;
} LoadTest;

typedef struct {
    char name[MAX_LABEL];
    double line_min; /* lowest acceptable terminal pressure, kPa gauge */
    double therapy_flow[TH_COUNT];
    double o2_limit; /* room oxygen fraction */
    double sd_common, sd_ward, sd_pipe, sd_set;
    int n_nodes, n_pipes, n_sources, n_wards, n_options, n_tests;
    Node nodes[MAX_NODES];
    Pipe pipes[MAX_PIPES];
    Source sources[MAX_SOURCES];
    Ward wards[MAX_WARDS];
    Option options[MAX_OPTIONS];
    LoadTest tests[MAX_TESTS];
} Model;

/* ---- parse.c ----------------------------------------------------------- */
bool model_parse(const char *text, size_t len, Model *m, Err *e);
bool model_load(const char *path, Model *m, Err *e);
double ward_demand(const Model *m, int w);
double ward_patients(const Model *m, int w);

/* ---- network.c --------------------------------------------------------- */

typedef struct {
    const Model *m;
    int n, n_edges;      /* edges: pipes then sources */
    PipeLaw law[MAX_PIPES];
    double hf[MAX_NODES];
    double pamb[MAX_NODES];
    double src_psi[MAX_SOURCES], src_lin[MAX_SOURCES], src_set[MAX_SOURCES];
    bool live[MAX_NODES]; /* connected to an open source */
    bool pipe_on[MAX_PIPES], src_on[MAX_SOURCES];
    Skyline sky;
} Net;

typedef struct {
    double psi[MAX_NODES];
    double gauge[MAX_NODES];  /* kPa gauge, 0 at dead nodes */
    double q[MAX_EDGES];
    double served[MAX_NODES]; /* flow actually delivered */
    double slope[MAX_EDGES];  /* dq/d(psi drop) at the solution */
    int iterations;
    bool converged;
} Flow;

typedef enum {
    DEMAND_FIXED,    /* every litre is drawn whatever the pressure: used for limits */
    DEMAND_PRESSURE  /* devices starve below 280 kPa: used for what happens */
} DemandMode;

#define DEVICE_FULL_KPA 280.0

/* theta: natural-log friction multiplier per pipe, then set-point shift (kPa)
 * per source; NULL for the pipes as drawn. */
void net_init(Net *net, const Model *m, const double *theta);
void net_set_theta(Net *net, const double *theta);
void net_free(Net *net);
bool net_solve(Net *net, const double *demand, DemandMode mode, Flow *f);
void net_refresh(Net *net); /* call after switching a pipe or source on or off */
/* Influence row: -d psi[node] / d demand[i] >= 0, from the factor left by the last
 * net_solve in DEMAND_FIXED mode. */
void net_influence(const Net *net, int node, double *lambda);
/* Adjoint row: d gauge[node] / d demand[i] for every i (all <= 0). */
void net_adjoint(const Net *net, const Flow *f, int node, double *ddemand);
/* Same, turned into derivatives with respect to theta. */
void net_adjoint_theta(const Net *net, const Flow *f, const double *ddemand, double *dtheta);
void net_demand(const Model *m, double *demand);
bool net_is_tree(const Net *net);
int worst_ward(const Model *m, const Net *net, const Flow *f, double *margin);

/* ---- calib.c ----------------------------------------------------------- */

typedef struct {
    int n;          /* pipes + sources */
    double *theta;  /* posterior mode */
    double *cov;    /* n x n */
    double *chol;   /* lower factor of cov */
    double predicted[MAX_TESTS], residual_z[MAX_TESTS];
    double chi2;
    double p_value;
    int iterations;
    bool converged;
} Calib;

void calibrate(const Model *m, Calib *c);
void calib_free(Calib *c);

typedef struct {
    int flow_ward, read_ward;
    double flow;
    double sd_before, sd_after; /* of the weakest bed's predicted pressure */
    double lowest;              /* lowest terminal pressure during the test */
    bool safe;
} TestPlan;
/* Ranks candidate load tests by how much each is expected to shrink the error
 * bar on the weakest bed at today's demand. Returns the number written. */
int next_tests(const Model *m, const Calib *c, double gauge_sd, TestPlan *out, int max_out);

/* ---- surge.c ----------------------------------------------------------- */

typedef struct {
    int therapy;
    int total;                 /* most extra patients */
    int bound;                 /* proven upper bound; == total when finished */
    bool proven;               /* cuts are rigorous: tree network, one source */
    bool base_ok;              /* today's demand is already within limits */
    int alone[MAX_WARDS];      /* most extra if only this ward takes any */
    int alloc[MAX_WARDS];
    const char *limit[MAX_WARDS]; /* what stops the ward on its own */
    double margin;             /* kPa above line_min at the allocation */
    int tail_ward;             /* ward with the lowest pressure there */
    int cuts, solves;
} Surge;

void surge_max(Net *net, int therapy, Surge *s);
/* Best split of exactly n extra patients: the largest worst-bed pressure. */
bool surge_place(Net *net, int therapy, int n, Surge *s);
int room_headroom(const Model *m, int w, int therapy);

/* ---- risk.c ------------------------------------------------------------ */

typedef double (*LimitFn)(void *ctx, const double *u);
typedef struct {
    double p;       /* failure probability */
    double lo, hi;  /* 95 % interval from independent runs, log scale */
    int levels;
    long evals;
    double *mean_u; /* average standardised input among failures */
} Subset;
void subset_simulation(LimitFn g, void *ctx, int dim, int per_level, int runs, uint64_t seed,
                       Subset *out);

typedef struct {
    Subset sub;
    double z_common;
    double z_ward[MAX_WARDS];
    double z_pipe[MAX_PIPES];
    double median_margin;
} Risk;
void risk_assess(const Model *m, const Calib *c, double factor, int per_level, int runs,
                 uint64_t seed, Risk *r);
void risk_free(Risk *r);
double risk_crude(const Model *m, const Calib *c, double factor, long n, uint64_t seed);

/* ---- frost.c ----------------------------------------------------------- */

typedef struct {
    double hours;          /* until the outlet reaches the trip temperature */
    bool reached;
    double outlet_c_start; /* clean vaporiser */
    double frost_mm;       /* mean frost at the end */
} Frost;
enum { FROST_MAX_SEGMENTS = 400 };
#define FROST_TRIP_C (-20.0)
void frost_march(const Source *s, double flow, double max_hours, int segments, double dt,
                 Frost *out);
void frost_run(const Source *s, double flow, double max_hours, Frost *out);
double frost_dry_outlet_c(const Source *s, double flow); /* steady, no frost, marched */
double frost_capacity(const Source *s, double hours);    /* most flow sustained for hours */
double tank_hours(const Source *s, double flow, double down_to);

/* ---- plan.c ------------------------------------------------------------ */

double room_o2(const Ward *w, double flow);
double room_minutes_to(const Ward *w, double flow, double limit); /* INFINITY if never */
double room_ach_needed(const Ward *w, double flow, double limit);

typedef struct {
    bool is_source;
    int index;
    int beds_dark;    /* beds in wards cut off completely */
    int wards_low;    /* wards fed but under line_min */
    double short_flow;/* L/min of demand not delivered */
    double worst;     /* lowest gauge among fed wards */
} Outage;
int contingency(const Model *m, const double *theta, Outage *out); /* sorted, worst first */

typedef struct {
    unsigned mask;
    double cost;
    int capacity;
    double margin;
    bool proven;
} Upgrade;
/* Every subset within budget; returns the cost/capacity Pareto front. Gives up after
 * UPGRADE_SECONDS of processor time and then reports *tried as a negative number. */
enum { UPGRADE_SECONDS = 120 };
int upgrade_front(const Model *m, const double *theta, int therapy, double budget, Upgrade *out,
                  int max_out, int *tried);
void model_apply(const Model *m, unsigned mask, const double *theta, Model *out,
                 double *theta_out);

/* ---- synth.c ----------------------------------------------------------- */
void synth_hospital(Rng *r, int wards, bool loops, Model *m);

/* ---- report.c ---------------------------------------------------------- */
bool report_write(const char *path, const Model *m, const Calib *c, int therapy, uint64_t seed,
                  Err *e);

#endif
