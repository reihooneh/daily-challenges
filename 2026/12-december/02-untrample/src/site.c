/* Reading tracksite CSV files (bounded and strict) and simulating sites. */
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "untrample.h"

#define MAX_COLS 12
#define COORD_LIMIT 10000.0

enum { C_ID, C_X, C_Y, C_LEN, C_WIDTH, C_HEADING, C_SIDE, C_TRACK, C_N };
static const char *col_names[C_N] = {"id", "x", "y", "length", "width",
                                     "heading", "side", "track"};

static char *trim(char *s) {
    while (*s == ' ' || *s == '\t') s++;
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == ' ' || s[n - 1] == '\t' || s[n - 1] == '\r')) s[--n] = 0;
    return s;
}

static int split(char *line, char **f, int max) {
    int n = 0;
    char *p = line;
    for (;;) {
        if (n == max) return -1;
        f[n++] = p;
        char *c = strchr(p, ',');
        if (!c) break;
        *c = 0;
        p = c + 1;
    }
    for (int i = 0; i < n; i++) f[i] = trim(f[i]);
    return n;
}

static int parse_num(const char *s, double lo, double hi, double *out) {
    if (!*s || strspn(s, "0123456789+-.eE") != strlen(s)) return -1;
    char *end;
    errno = 0;
    double v = strtod(s, &end);
    if (errno || *end || !isfinite(v) || v < lo || v > hi) return -1;
    *out = v;
    return 0;
}

static void lower(char *s) {
    for (; *s; s++) *s = (char)tolower((unsigned char)*s);
}

int site_parse(const char *text, size_t len, Site *out, char *err, size_t errlen) {
    memset(out, 0, sizeof *out);
    if (len > UT_MAX_FILE) {
        snprintf(err, errlen, "input larger than %u bytes", UT_MAX_FILE);
        return -1;
    }
    for (size_t i = 0; i < len; i++) {
        if (text[i] == 0) {
            snprintf(err, errlen, "input contains a NUL byte");
            return -1;
        }
    }
    out->p = calloc(UT_MAX_PRINTS, sizeof(Print));
    if (!out->p) {
        snprintf(err, errlen, "out of memory");
        return -1;
    }
    int colidx[C_N];
    for (int i = 0; i < C_N; i++) colidx[i] = -1;
    int have_header = 0, lineno = 0, ncols = 0;
    char line[UT_MAX_LINE + 1];
    size_t pos = 0;
    while (pos < len) {
        size_t e = pos;
        while (e < len && text[e] != '\n') e++;
        lineno++;
        if (e - pos > UT_MAX_LINE) {
            snprintf(err, errlen, "line %d is longer than %d characters", lineno, UT_MAX_LINE);
            goto fail;
        }
        memcpy(line, text + pos, e - pos);
        line[e - pos] = 0;
        pos = e + 1;
        char *l = trim(line);
        if (!*l || *l == '#') continue;
        char *f[MAX_COLS];
        int nf = split(l, f, MAX_COLS);
        if (nf < 0) {
            snprintf(err, errlen, "line %d has more than %d columns", lineno, MAX_COLS);
            goto fail;
        }
        if (!have_header) {
            for (int i = 0; i < nf; i++) {
                lower(f[i]);
                for (int c = 0; c < C_N; c++) {
                    if (strcmp(f[i], col_names[c]) == 0) {
                        if (colidx[c] >= 0) {
                            snprintf(err, errlen, "column '%s' appears twice", col_names[c]);
                            goto fail;
                        }
                        colidx[c] = i;
                    }
                }
            }
            for (int c = 0; c <= C_LEN; c++) {
                if (colidx[c] < 0) {
                    snprintf(err, errlen, "header must name id, x, y and length (missing '%s')",
                             col_names[c]);
                    goto fail;
                }
            }
            ncols = nf;
            have_header = 1;
            continue;
        }
        if (nf != ncols) {
            snprintf(err, errlen, "line %d has %d fields, header has %d", lineno, nf, ncols);
            goto fail;
        }
        if (out->n >= UT_MAX_PRINTS) {
            snprintf(err, errlen, "more than %d prints", UT_MAX_PRINTS);
            goto fail;
        }
        Print *p = &out->p[out->n];
        const char *id = f[colidx[C_ID]];
        size_t idl = strlen(id);
        if (idl == 0 || idl >= UT_ID_LEN) {
            snprintf(err, errlen, "line %d: id must be 1-%d characters", lineno, UT_ID_LEN - 1);
            goto fail;
        }
        for (size_t k = 0; k < idl; k++) {
            unsigned char ch = (unsigned char)id[k];
            if (!(isalnum(ch) || ch == '-' || ch == '_' || ch == '.')) {
                snprintf(err, errlen, "line %d: id may hold only letters, digits, - _ .", lineno);
                goto fail;
            }
        }
        memcpy(p->id, id, idl + 1);
        if (parse_num(f[colidx[C_X]], -COORD_LIMIT, COORD_LIMIT, &p->x) ||
            parse_num(f[colidx[C_Y]], -COORD_LIMIT, COORD_LIMIT, &p->y)) {
            snprintf(err, errlen, "line %d: x and y must be numbers within +-%g m", lineno,
                     COORD_LIMIT);
            goto fail;
        }
        if (parse_num(f[colidx[C_LEN]], 0.01, 2.0, &p->len)) {
            snprintf(err, errlen, "line %d: length must be 0.01-2 m", lineno);
            goto fail;
        }
        p->width = 0;
        if (colidx[C_WIDTH] >= 0 && *f[colidx[C_WIDTH]] &&
            parse_num(f[colidx[C_WIDTH]], 0.005, 2.0, &p->width)) {
            snprintf(err, errlen, "line %d: width must be 0.005-2 m or blank", lineno);
            goto fail;
        }
        p->has_heading = 0;
        if (colidx[C_HEADING] >= 0 && *f[colidx[C_HEADING]]) {
            double h;
            if (parse_num(f[colidx[C_HEADING]], -360.0, 720.0, &h)) {
                snprintf(err, errlen, "line %d: heading must be a bearing in degrees or blank",
                         lineno);
                goto fail;
            }
            p->heading = wrap_angle(h * M_PI / 180.0);
            p->has_heading = 1;
        }
        p->side = SIDE_UNKNOWN;
        if (colidx[C_SIDE] >= 0) {
            const char *sd = f[colidx[C_SIDE]];
            if (!strcmp(sd, "L") || !strcmp(sd, "l")) p->side = SIDE_LEFT;
            else if (!strcmp(sd, "R") || !strcmp(sd, "r")) p->side = SIDE_RIGHT;
            else if (*sd && strcmp(sd, "?")) {
                snprintf(err, errlen, "line %d: side must be L, R, ? or blank", lineno);
                goto fail;
            }
        }
        p->truth = -1;
        if (colidx[C_TRACK] >= 0 && *f[colidx[C_TRACK]]) {
            double t;
            if (parse_num(f[colidx[C_TRACK]], -1, 63, &t) || t != floor(t)) {
                snprintf(err, errlen, "line %d: track must be an integer -1..63", lineno);
                goto fail;
            }
            p->truth = (int)t;
        }
        for (int k = 0; k < out->n; k++) {
            if (!strcmp(out->p[k].id, p->id)) {
                snprintf(err, errlen, "line %d: duplicate id '%s'", lineno, p->id);
                goto fail;
            }
        }
        out->n++;
    }
    if (!have_header) {
        snprintf(err, errlen, "no header line");
        goto fail;
    }
    if (out->n == 0) {
        snprintf(err, errlen, "no prints");
        goto fail;
    }
    return 0;
fail:
    site_free(out);
    return -1;
}

int site_load(const char *path, Site *out, char *err, size_t errlen) {
    memset(out, 0, sizeof *out);
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        snprintf(err, errlen, "cannot open %s: %s", path, strerror(errno));
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        snprintf(err, errlen, "%s is not a regular file", path);
        close(fd);
        return -1;
    }
    if (st.st_size > (off_t)UT_MAX_FILE) {
        snprintf(err, errlen, "%s is larger than %u bytes", path, UT_MAX_FILE);
        close(fd);
        return -1;
    }
    size_t cap = (size_t)st.st_size;
    char *buf = malloc(cap + 1);
    if (!buf) {
        close(fd);
        snprintf(err, errlen, "out of memory");
        return -1;
    }
    size_t got = 0;
    while (got < cap) {
        ssize_t r = read(fd, buf + got, cap - got);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        got += (size_t)r;
    }
    close(fd);
    int rc = site_parse(buf, got, out, err, errlen);
    free(buf);
    return rc;
}

void site_free(Site *s) {
    free(s->p);
    s->p = NULL;
    s->n = 0;
}

/* A walker leaves alternating prints either side of a gently wandering
 * midline. Stride follows Alexander's formula inverted for a chosen speed. */
int site_simulate(Site *out, int ntracks, int nclutter, double noise, double drop,
                  uint64_t seed) {
    memset(out, 0, sizeof *out);
    if (ntracks < 0 || ntracks > 40 || nclutter < 0 || nclutter > 200 || noise < 0 ||
        noise > 0.5 || drop < 0 || drop > 0.5)
        return -1;
    out->p = calloc(UT_MAX_PRINTS, sizeof(Print));
    if (!out->p) return -1;
    Rng r;
    rng_seed(&r, seed);
    const double area = 6.0 + 2.0 * ntracks;
    for (int t = 0; t < ntracks; t++) {
        double fl = 0.18 + 0.30 * rng_unif(&r);
        double h = 4.9 * fl;
        double v = 0.8 + 2.4 * rng_unif(&r);
        double sl = stride_for_speed(v, h);
        double pace = sl / 2.0;
        double gauge = (0.05 + 0.20 * rng_unif(&r)) * fl;
        int m = 8 + rng_int(&r, 13);
        double th = 2.0 * M_PI * rng_unif(&r);
        /* start so the walk crosses the middle of the site */
        double cx = area * (0.3 + 0.4 * rng_unif(&r)), cy = area * (0.3 + 0.4 * rng_unif(&r));
        double x = cx - sin(th) * pace * m / 2.0, y = cy - cos(th) * pace * m / 2.0;
        int side = rng_int(&r, 2) ? 1 : -1;
        out->true_speed[out->ntrue] = v;
        for (int k = 0; k < m && out->n < UT_MAX_PRINTS; k++) {
            th += 0.04 * rng_norm(&r);
            x += sin(th) * pace;
            y += cos(th) * pace;
            if (rng_unif(&r) < drop) {
                side = -side;
                continue;
            }
            Print *p = &out->p[out->n];
            /* lateral offset: right of travel is (cos th, -sin th) */
            double off = side * gauge / 2.0;
            p->x = x + cos(th) * off + noise * rng_norm(&r);
            p->y = y - sin(th) * off + noise * rng_norm(&r);
            p->len = fl * (1.0 + 0.03 * rng_norm(&r));
            p->width = p->len * (0.75 + 0.05 * rng_norm(&r));
            p->heading = wrap_angle(th - side * 0.09 + 0.10 * rng_norm(&r));
            p->has_heading = 1;
            p->side = SIDE_UNKNOWN;
            p->truth = out->ntrue;
            snprintf(p->id, UT_ID_LEN, "T%dP%d", out->ntrue, k);
            out->n++;
            side = -side;
        }
        out->ntrue++;
    }
    for (int c = 0; c < nclutter && out->n < UT_MAX_PRINTS; c++) {
        Print *p = &out->p[out->n];
        p->x = area * rng_unif(&r);
        p->y = area * rng_unif(&r);
        p->len = 0.15 + 0.35 * rng_unif(&r);
        p->width = p->len * 0.8;
        p->heading = wrap_angle(2.0 * M_PI * rng_unif(&r));
        p->has_heading = 1;
        p->truth = -1;
        snprintf(p->id, UT_ID_LEN, "C%d", c);
        out->n++;
    }
    /* shuffle so the file order gives nothing away */
    for (int i = out->n - 1; i > 0; i--) {
        int j = rng_int(&r, i + 1);
        Print tmp = out->p[i];
        out->p[i] = out->p[j];
        out->p[j] = tmp;
    }
    if (out->n == 0) {
        site_free(out);
        return -1;
    }
    return 0;
}

void site_write_csv(const Site *s, void *fpv) {
    FILE *fp = fpv;
    fprintf(fp, "# simulated tracksite; true speeds (m/s):");
    for (int t = 0; t < s->ntrue; t++) fprintf(fp, " %d=%.2f", t, s->true_speed[t]);
    fprintf(fp, "\nid,x,y,length,width,heading,side,track\n");
    for (int i = 0; i < s->n; i++) {
        const Print *p = &s->p[i];
        double b = p->heading * 180.0 / M_PI;
        if (b < 0) b += 360.0;
        fprintf(fp, "%s,%.3f,%.3f,%.3f,%.3f,%.1f,%s,%d\n", p->id, p->x, p->y, p->len,
                p->width, b, p->side == SIDE_LEFT ? "L" : p->side == SIDE_RIGHT ? "R" : "",
                p->truth);
    }
}
