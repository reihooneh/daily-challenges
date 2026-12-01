/* Untrample: sorts a trampled surface of footprints into trackways,
 * with a confidence on every link, and reads each trackway's speed.
 *
 * Coordinates are metres, x east and y north. Headings are compass
 * bearings (degrees clockwise from north) in files and radians inside. */
#ifndef UNTRAMPLE_H
#define UNTRAMPLE_H

#include <stddef.h>
#include <stdint.h>

#define UT_MAX_PRINTS 1500
#define UT_MAX_CAND 24
#define UT_ID_LEN 32
#define UT_MAX_FILE (1u << 20) /* 1 MiB */
#define UT_MAX_LINE 1024
#define UT_MAX_SNAP 100
#define UT_EXACT_MAX 9

enum { SIDE_UNKNOWN = 0, SIDE_LEFT = 1, SIDE_RIGHT = 2 };

typedef struct {
    char id[UT_ID_LEN];
    double x, y;      /* centre of the print, metres */
    double len;       /* footprint length, metres */
    double width;     /* footprint width, metres (0 = not measured) */
    double heading;   /* bearing the toes point, radians */
    int has_heading;
    int side;         /* SIDE_* */
    int truth;        /* true trackway in simulated sites, -1 otherwise */
} Print;

typedef struct {
    Print *p;
    int n;
    double true_speed[64]; /* simulated sites only, per true trackway */
    int ntrue;
} Site;

/* Negative log-likelihood model of a trackway (see HOW-IT-WORKS.md). */
typedef struct {
    double mu_r, sig_r; /* log(pace / foot length) */
    double sig_size;    /* log ratio of linked print lengths */
    double sig_head;    /* print heading against step bearing, radians */
    double sig_q;       /* log ratio of consecutive paces */
    double sig_turn;    /* deflection between consecutive paces, radians */
    double side_pen;    /* linking two prints of the same known foot */
    double birth;       /* cost of starting another trackway */
    double max_pace;    /* longest link considered, in foot lengths */
    double gap_pen;     /* bridging one missing print */
    double skip_pen;    /* jumping over a print that would fit between */
} Params;

typedef struct {
    int n;
    int *ncand;    /* n */
    int *cand;     /* n * UT_MAX_CAND, cheapest first */
    double *cost;  /* matching link costs */
} Graph;

typedef struct {
    int n;
    int *succ, *pred;
} Cover;

typedef struct {
    int sweeps_anneal, sweeps_burn, sweeps_sample, sweeps_cool;
    double t_hot, t_cold;
    uint64_t seed;
    int eb_rounds; /* empirical-Bayes refits of the model */
} RunOpts;

typedef struct {
    Cover map;           /* best (lowest energy) cover found */
    double map_energy;
    double *marg;        /* n * (UT_MAX_CAND + 1): P(succ = cand k), last = P(no succ) */
    int nsnap;
    int *snap;           /* UT_MAX_SNAP * n successor arrays sampled at T = 1 */
    double accept_rate;
    double init_energy;  /* energy of the assignment-only start */
    Params learned;
} Result;

typedef struct {
    int idx[UT_MAX_PRINTS];
    int m;
} Track;

typedef struct {
    int m;
    double fl, pace, stride, angulation, gauge, sinuosity, bearing;
    int direction_known;
    int gaps; /* missing prints bridged */
} Metrics;

typedef struct {
    const char *name;
    double hip_ratio; /* hip height / foot length */
    const char *source;
} Group;

typedef struct {
    double v_lo, v_med, v_hi;         /* Alexander (1976), m/s, 5/50/95 % */
    double rt_lo, rt_med, rt_hi;      /* Ruiz & Torices (2013) */
    double rel_med;                   /* relative stride SL/h */
    double p_walk, p_trot, p_run;     /* Thulborn & Wade (1984) bands */
    double froude_med;
    int nsamples_assoc;
} Speed;

/* rng.c */
typedef struct { uint64_t s[4]; } Rng;
void rng_seed(Rng *r, uint64_t seed);
uint64_t rng_next(Rng *r);
double rng_unif(Rng *r);
double rng_norm(Rng *r);
int rng_int(Rng *r, int n);

/* site.c */
int site_parse(const char *text, size_t len, Site *out, char *err, size_t errlen);
int site_load(const char *path, Site *out, char *err, size_t errlen);
void site_free(Site *s);
int site_simulate(Site *out, int ntracks, int nclutter, double noise, double drop,
                  uint64_t seed);
void site_write_csv(const Site *s, void *fp);

/* model.c */
Params params_default(void);
double wrap_angle(double a);
double link_cost(const Site *s, const Params *P, int i, int j);
double node_term(const Site *s, const Params *P, const int *succ, const int *pred, int v);
int skips_print(const Site *s, int i, int j);
int graph_build(const Site *s, const Params *P, Graph *g);
void graph_free(Graph *g);
int graph_find(const Graph *g, int i, int j);
double graph_cost(const Graph *g, int i, int j);
double cover_energy(const Site *s, const Params *P, const Graph *g, const Cover *c);
int cover_alloc(Cover *c, int n);
void cover_free(Cover *c);
void cover_copy(Cover *dst, const Cover *src);
int cover_valid(const Graph *g, const Cover *c);
void params_refit(const Site *s, const Cover *c, const Params *prior, Params *out);

/* assoc.c */
int hungarian(int n, const double *a, int *match);
int assoc_initial(const Site *s, const Params *P, const Graph *g, Cover *c);
RunOpts runopts_default(void);
int assoc_run(const Site *s, const Params *P0, const RunOpts *o, Result *res);
void result_free(Result *r);
int exact_enumerate(const Site *s, const Params *P, const Graph *g, double *marg,
                    Cover *best, double *best_e, long *nstates);

/* analysis.c */
int tracks_from_succ(int n, const int *succ, const int *pred, Track *t, int maxt);
int tracks_sorted(int n, const int *succ, const int *pred, Track *t, int maxt);
Metrics track_metrics(const Site *s, Track *t);
const Group *group_find(const char *name);
const Group *group_list(int *n);
double alexander_speed(double sl, double h);
double ruiz_torices_speed(double sl, double h);
double stride_for_speed(double v, double h);
Speed track_speed(const Site *s, const Result *r, const Track *t, const Group *g,
                  double pos_noise, uint64_t seed);
double link_confidence(const Graph *g, const Result *r, int i);
double pair_probability(const Graph *g, const Result *r, int i, int j);
void pair_scores(const Site *s, const int *succ, double *precision, double *recall);

/* png.c */
typedef struct {
    int w, h;
    uint8_t *px; /* palette indices */
} Canvas;
int canvas_init(Canvas *c, int w, int h, uint8_t bg);
void canvas_free(Canvas *c);
void draw_line(Canvas *c, double x0, double y0, double x1, double y1, double thick,
               uint8_t col, int dashed);
void draw_ellipse(Canvas *c, double cx, double cy, double a, double b, double ang,
                  uint8_t col);
void draw_text(Canvas *c, int x, int y, const char *s, int scale, uint8_t col);
size_t deflate_fixed(const uint8_t *in, size_t n, size_t window_hint, uint8_t **out);
uint32_t crc32_buf(uint32_t crc, const uint8_t *b, size_t n);
int png_write(const Canvas *c, const uint8_t (*pal)[3], int npal, const char *path,
              char *err, size_t errlen);
int render_site(const Site *s, const Result *r, const Graph *g, const char *path,
                const char *group, char *err, size_t errlen);

#endif
