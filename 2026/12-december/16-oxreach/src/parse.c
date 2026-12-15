/* Reads a hospital file. The format is one statement per line, checked as it is
 * read: every number has a range, every name must already exist, every key may
 * appear once, and anything unknown is an error rather than a silent guess. */
#include "oxreach.h"

#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

enum { MAX_TOKENS = 40 };

typedef struct {
    char *tok[MAX_TOKENS];
    int n;
    int line;
    Err *err;
} Line;

typedef struct {
    const char *key;
    double lo, hi;
    double *out;
    bool required;
    bool seen;
} Field;

static bool is_id_char(char c)
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
           c == '_' || c == '-';
}

/* Splits a line in place. Double quotes group words; # starts a comment. */
static bool tokenise(char *s, Line *l)
{
    static char empty[1];
    for (int i = 0; i < MAX_TOKENS; i++)
        l->tok[i] = empty;
    l->n = 0;
    for (;;) {
        while (*s == ' ' || *s == '\t')
            s++;
        if (*s == '\0' || *s == '#')
            return true;
        if (l->n == MAX_TOKENS)
            return fail(l->err, l->line, "too many words on one line (limit %d)", MAX_TOKENS);
        if (*s == '"') {
            l->tok[l->n++] = ++s;
            while (*s && *s != '"')
                s++;
            if (!*s)
                return fail(l->err, l->line, "missing closing quote");
            *s++ = '\0';
            if (*s && *s != ' ' && *s != '\t' && *s != '#')
                return fail(l->err, l->line, "expected a space after the closing quote");
        } else {
            l->tok[l->n++] = s;
            while (*s && *s != ' ' && *s != '\t' && *s != '#' && *s != '"')
                s++;
            if (*s == '"')
                return fail(l->err, l->line, "a quote may only start a word");
            if (*s == '#') {
                *s = '\0';
                return true;
            }
            if (*s)
                *s++ = '\0';
        }
    }
}

static bool parse_number(const Line *l, const char *what, const char *s, double lo, double hi,
                         double *out)
{
    size_t len = strlen(s);
    if (len == 0 || len > 24 || strspn(s, "0123456789+-.eE") != len)
        return fail(l->err, l->line, "%s: \"%.30s\" is not a number", what, s);
    char *end;
    double v = strtod(s, &end);
    if (*end || !isfinite(v))
        return fail(l->err, l->line, "%s: \"%.30s\" is not a number", what, s);
    if (v < lo || v > hi)
        return fail(l->err, l->line, "%s must be between %g and %g, got %g", what, lo, hi, v);
    *out = v;
    return true;
}

static bool parse_whole(const Line *l, const char *what, const char *s, double lo, double hi,
                        double *out)
{
    if (!parse_number(l, what, s, lo, hi, out))
        return false;
    if (*out != floor(*out))
        return fail(l->err, l->line, "%s must be a whole number", what);
    return true;
}

static bool parse_fields(const Line *l, int from, Field *f, int nf)
{
    for (int i = from; i < l->n; i += 2) {
        int k = 0;
        while (k < nf && strcmp(f[k].key, l->tok[i]) != 0)
            k++;
        if (k == nf)
            return fail(l->err, l->line, "unknown setting \"%.30s\"", l->tok[i]);
        if (f[k].seen)
            return fail(l->err, l->line, "\"%s\" is given twice", f[k].key);
        if (i + 1 >= l->n)
            return fail(l->err, l->line, "\"%s\" needs a value", f[k].key);
        if (!parse_number(l, f[k].key, l->tok[i + 1], f[k].lo, f[k].hi, f[k].out))
            return false;
        f[k].seen = true;
    }
    for (int k = 0; k < nf; k++)
        if (f[k].required && !f[k].seen)
            return fail(l->err, l->line, "\"%s\" is required here", f[k].key);
    return true;
}
#define FIELDS(l, from, f) parse_fields(l, from, f, (int)(sizeof(f) / sizeof((f)[0])))

static bool copy_id(const Line *l, const char *s, char *out)
{
    size_t n = strlen(s);
    if (n == 0 || n >= MAX_ID)
        return fail(l->err, l->line, "names must have 1 to %d characters", MAX_ID - 1);
    for (size_t i = 0; i < n; i++)
        if (!is_id_char(s[i]))
            return fail(l->err, l->line, "names may only use letters, digits, - and _");
    memcpy(out, s, n + 1);
    return true;
}

static bool copy_label(const Line *l, const char *s, char *out)
{
    size_t n = strlen(s);
    if (n == 0 || n >= MAX_LABEL)
        return fail(l->err, l->line, "titles must have 1 to %d characters", MAX_LABEL - 1);
    memcpy(out, s, n + 1);
    return true;
}

#define FINDER(fn, field, count, what)                                                          \
    static int fn(const Line *l, const Model *m, const char *id, bool must)                     \
    {                                                                                           \
        for (int i = 0; i < m->count; i++)                                                      \
            if (strcmp(m->field[i].id, id) == 0)                                                \
                return i;                                                                       \
        if (must)                                                                               \
            fail(l->err, l->line, "there is no " what " called \"%.31s\" above this line", id); \
        return -1;                                                                              \
    }
FINDER(find_node, nodes, n_nodes, "node")
FINDER(find_pipe, pipes, n_pipes, "pipe")
FINDER(find_source, sources, n_sources, "source")
FINDER(find_ward, wards, n_wards, "ward")
FINDER(find_option, options, n_options, "option")

static bool need(const Line *l, int n, const char *usage)
{
    return l->n >= n || fail(l->err, l->line, "expected: %s", usage);
}

static bool expect(const Line *l, int i, const char *word)
{
    return strcmp(l->tok[i], word) == 0 ||
           fail(l->err, l->line, "expected \"%s\", found \"%.30s\"", word, l->tok[i]);
}

static bool add_pipe(const Line *l, const Model *m, int a, int b, int from, Pipe *p)
{
    p->a = find_node(l, m, l->tok[a], true);
    p->b = p->a < 0 ? -1 : find_node(l, m, l->tok[b], true);
    if (p->b < 0)
        return false;
    if (p->a == p->b)
        return fail(l->err, l->line, "a pipe must join two different nodes");
    p->rough = 1.5; /* drawn copper */
    p->open = true;
    Field f[] = {{"bore", 4, 300, &p->bore, true, false},
                 {"length", 0.1, 5000, &p->length, true, false},
                 {"fittings", 0, 2000, &p->fittings, false, false},
                 {"rough", 0.1, 500, &p->rough, false, false}};
    return FIELDS(l, from, f);
}

static bool do_node(const Line *l, Model *m)
{
    if (!need(l, 2, "node NAME [height METRES]"))
        return false;
    if (m->n_nodes == MAX_NODES)
        return fail(l->err, l->line, "too many nodes (limit %d)", MAX_NODES);
    Node *n = &m->nodes[m->n_nodes];
    if (!copy_id(l, l->tok[1], n->id))
        return false;
    if (find_node(l, m, n->id, false) >= 0)
        return fail(l->err, l->line, "node \"%s\" is defined twice", n->id);
    Field f[] = {{"height", -50, 400, &n->z, false, false}};
    if (!FIELDS(l, 2, f))
        return false;
    m->n_nodes++;
    return true;
}

static bool do_pipe(Line *l, Model *m)
{
    if (!need(l, 4, "pipe NAME NODE NODE bore MM length M [fittings M] [rough UM] [closed]"))
        return false;
    if (m->n_pipes == MAX_PIPES)
        return fail(l->err, l->line, "too many pipes (limit %d)", MAX_PIPES);
    Pipe *p = &m->pipes[m->n_pipes];
    if (!copy_id(l, l->tok[1], p->id))
        return false;
    if (find_pipe(l, m, p->id, false) >= 0)
        return fail(l->err, l->line, "pipe \"%s\" is defined twice", p->id);
    bool closed = strcmp(l->tok[l->n - 1], "closed") == 0;
    if (closed)
        l->n--;
    if (!add_pipe(l, m, 2, 3, 4, p))
        return false;
    p->open = !closed;
    m->n_pipes++;
    return true;
}

static bool do_source(const Line *l, Model *m)
{
    if (!need(l, 4, "source NAME at NODE set KPA capacity LPM [droop KPA] [tank L level 0-1]") ||
        !expect(l, 2, "at"))
        return false;
    if (m->n_sources == MAX_SOURCES)
        return fail(l->err, l->line, "too many sources (limit %d)", MAX_SOURCES);
    Source *s = &m->sources[m->n_sources];
    if (!copy_id(l, l->tok[1], s->id))
        return false;
    if (find_source(l, m, s->id, false) >= 0)
        return fail(l->err, l->line, "source \"%s\" is defined twice", s->id);
    if ((s->node = find_node(l, m, l->tok[3], true)) < 0)
        return false;
    s->droop = 8.0;
    s->level = 1.0;
    Field f[] = {{"set", 100, 1200, &s->set_kpa, true, false},
                 {"capacity", 10, 100000, &s->capacity, true, false},
                 {"droop", 0.5, 80, &s->droop, false, false},
                 {"tank", 50, 200000, &s->tank_l, false, false},
                 {"level", 0.01, 1, &s->level, false, false}};
    if (!FIELDS(l, 4, f))
        return false;
    s->sustained = s->capacity;
    m->n_sources++;
    return true;
}

static bool do_vaporiser(const Line *l, Model *m)
{
    if (!need(l, 2, "vaporiser SOURCE area M2 gap MM changeover H air C humidity PCT"))
        return false;
    int i = find_source(l, m, l->tok[1], true);
    if (i < 0)
        return false;
    Source *s = &m->sources[i];
    if (s->has_vap)
        return fail(l->err, l->line, "source \"%s\" already has a vaporiser", s->id);
    Field f[] = {{"area", 1, 5000, &s->fin_area, true, false},
                 {"gap", 10, 500, &s->gap_mm, true, false},
                 {"changeover", 0.5, 168, &s->changeover_h, true, false},
                 {"air", -20, 50, &s->air_c, true, false},
                 {"humidity", 0, 100, &s->rh, true, false}};
    if (!FIELDS(l, 2, f))
        return false;
    s->has_vap = true;
    double ice = frost_capacity(s, s->changeover_h);
    if (ice < s->sustained)
        s->sustained = ice;
    if (s->sustained < 10)
        return fail(l->err, l->line, "this vaporiser cannot sustain even 10 L/min");
    return true;
}

static bool do_ward(const Line *l, Model *m)
{
    if (!need(l, 5, "ward NAME \"Title\" at NODE beds N [accepts N] [volume M3 ach PER_H] [mixing]") ||
        !expect(l, 3, "at"))
        return false;
    if (m->n_wards == MAX_WARDS)
        return fail(l->err, l->line, "too many wards (limit %d)", MAX_WARDS);
    Ward *w = &m->wards[m->n_wards];
    if (!copy_id(l, l->tok[1], w->id) || !copy_label(l, l->tok[2], w->label))
        return false;
    if (find_ward(l, m, w->id, false) >= 0)
        return fail(l->err, l->line, "ward \"%s\" is defined twice", w->id);
    if ((w->node = find_node(l, m, l->tok[4], true)) < 0)
        return false;
    for (int i = 0; i < m->n_wards; i++)
        if (m->wards[i].node == w->node)
            return fail(l->err, l->line, "ward \"%s\" is already at that node", m->wards[i].id);
    double beds = 0;
    double accepts = 200;
    w->mixing = 0.7;
    Field f[] = {{"beds", 1, 200, &beds, true, false},
                 {"accepts", 0, 200, &accepts, false, false},
                 {"volume", 5, 50000, &w->volume, false, false},
                 {"ach", 0.1, 100, &w->ach, false, false},
                 {"mixing", 0.1, 1, &w->mixing, false, false}};
    if (!FIELDS(l, 5, f))
        return false;
    if (beds != floor(beds) || accepts != floor(accepts))
        return fail(l->err, l->line, "beds and accepts must be whole numbers");
    if ((w->volume > 0) != (w->ach > 0))
        return fail(l->err, l->line, "give volume and ach together, or neither");
    w->beds = (int)beds;
    w->accepts = (int)accepts;
    m->n_wards++;
    return true;
}

static int find_therapy(const Line *l, const char *s)
{
    for (int t = 0; t < TH_COUNT; t++)
        if (strcmp(therapy_name[t], s) == 0)
            return t;
    fail(l->err, l->line, "unknown therapy \"%.30s\" (nasal, mask, vent, cpap or hfno)", s);
    return -1;
}

static bool do_patients(const Line *l, Model *m)
{
    if (!need(l, 4, "patients WARD THERAPY N [THERAPY N ...]"))
        return false;
    int w = find_ward(l, m, l->tok[1], true);
    if (w < 0)
        return false;
    for (int i = 2; i < l->n; i += 2) {
        int t = find_therapy(l, l->tok[i]);
        if (t < 0)
            return false;
        if (i + 1 >= l->n)
            return fail(l->err, l->line, "\"%s\" needs a number of patients", l->tok[i]);
        if (m->wards[w].patients[t] > 0)
            return fail(l->err, l->line, "%s patients on this ward are given twice", l->tok[i]);
        if (!parse_whole(l, l->tok[i], l->tok[i + 1], 0, 200, &m->wards[w].patients[t]))
            return false;
    }
    if (ward_patients(m, w) > m->wards[w].beds)
        return fail(l->err, l->line, "ward \"%s\" has %d beds but %g patients on oxygen",
                    m->wards[w].id, m->wards[w].beds, ward_patients(m, w));
    return true;
}

static bool do_loadtest(const Line *l, Model *m)
{
    if (!need(l, 7, "loadtest draw WARD LPM read WARD KPA [sd KPA] [background 0-1]") ||
        !expect(l, 1, "draw") || !expect(l, 4, "read"))
        return false;
    if (m->n_tests == MAX_TESTS)
        return fail(l->err, l->line, "too many load tests (limit %d)", MAX_TESTS);
    LoadTest *t = &m->tests[m->n_tests];
    t->sd = 1.0;
    t->background = 1.0;
    if ((t->flow_ward = find_ward(l, m, l->tok[2], true)) < 0 ||
        (t->read_ward = find_ward(l, m, l->tok[5], true)) < 0 ||
        !parse_number(l, "test flow", l->tok[3], 0, 5000, &t->flow) ||
        !parse_number(l, "reading", l->tok[6], 50, 1200, &t->reading))
        return false;
    Field f[] = {{"sd", 0.05, 50, &t->sd, false, false},
                 {"background", 0, 1, &t->background, false, false}};
    if (!FIELDS(l, 7, f))
        return false;
    m->n_tests++;
    return true;
}

static bool do_option(const Line *l, Model *m)
{
    if (!need(l, 7,
              "option NAME cost N newpipe NODE NODE bore MM length M | rebore PIPE MM | "
              "capacity SOURCE LPM") ||
        !expect(l, 2, "cost"))
        return false;
    if (m->n_options == MAX_OPTIONS)
        return fail(l->err, l->line, "too many options (limit %d)", MAX_OPTIONS);
    Option *o = &m->options[m->n_options];
    if (!copy_id(l, l->tok[1], o->id) ||
        !parse_number(l, "cost", l->tok[3], 0, 1e9, &o->cost))
        return false;
    if (find_option(l, m, o->id, false) >= 0)
        return fail(l->err, l->line, "option \"%s\" is defined twice", o->id);
    if (strcmp(l->tok[4], "newpipe") == 0) {
        o->kind = OPT_PIPE;
        memcpy(o->pipe.id, o->id, MAX_ID);
        if (find_pipe(l, m, o->id, false) >= 0)
            return fail(l->err, l->line, "there is already a pipe called \"%s\"", o->id);
        if (!add_pipe(l, m, 5, 6, 7, &o->pipe))
            return false;
    } else {
        if (l->n != 7)
            return fail(l->err, l->line, "unexpected words after the option");
        if (strcmp(l->tok[4], "rebore") == 0) {
            o->kind = OPT_BORE;
            if ((o->target = find_pipe(l, m, l->tok[5], true)) < 0 ||
                !parse_number(l, "bore", l->tok[6], 4, 300, &o->value))
                return false;
        } else if (strcmp(l->tok[4], "capacity") == 0) {
            o->kind = OPT_SOURCE;
            if ((o->target = find_source(l, m, l->tok[5], true)) < 0 ||
                !parse_number(l, "capacity", l->tok[6], 10, 100000, &o->value))
                return false;
        } else {
            return fail(l->err, l->line, "unknown option kind \"%.30s\"", l->tok[4]);
        }
    }
    m->n_options++;
    return true;
}

static bool do_settings(const Line *l, Model *m)
{
    if (strcmp(l->tok[0], "hospital") == 0)
        return (l->n == 2 || fail(l->err, l->line, "expected: hospital \"Name\"")) &&
               copy_label(l, l->tok[1], m->name);
    if (strcmp(l->tok[0], "limit") == 0) {
        double pct = m->o2_limit * 100.0;
        Field f[] = {{"pressure", 100, 1000, &m->line_min, false, false},
                     {"oxygen", 21.5, 40, &pct, false, false}};
        bool ok = need(l, 3, "limit pressure KPA oxygen PERCENT") && FIELDS(l, 1, f);
        m->o2_limit = pct / 100.0;
        return ok;
    }
    if (strcmp(l->tok[0], "therapy") == 0) {
        if (!need(l, 3, "therapy NAME LPM"))
            return false;
        for (int i = 1; i < l->n; i += 2) {
            int t = find_therapy(l, l->tok[i]);
            if (t < 0)
                return false;
            if (i + 1 >= l->n)
                return fail(l->err, l->line, "\"%s\" needs a flow", l->tok[i]);
            if (!parse_number(l, l->tok[i], l->tok[i + 1], 0.5, 150, &m->therapy_flow[t]))
                return false;
        }
        return true;
    }
    Field f[] = {{"common", 0, 1, &m->sd_common, false, false},
                 {"ward", 0, 1, &m->sd_ward, false, false},
                 {"pipe", 0.01, 1, &m->sd_pipe, false, false},
                 {"set", 0.1, 50, &m->sd_set, false, false}};
    return FIELDS(l, 1, f);
}

static bool statement(Line *l, Model *m)
{
    static const struct {
        const char *word;
        bool (*fn)(const Line *, Model *);
    } table[] = {{"node", do_node},           {"source", do_source},
                 {"vaporiser", do_vaporiser}, {"ward", do_ward},
                 {"patients", do_patients},   {"loadtest", do_loadtest},
                 {"option", do_option},       {"hospital", do_settings},
                 {"limit", do_settings},      {"therapy", do_settings},
                 {"uncertainty", do_settings}};
    if (strcmp(l->tok[0], "pipe") == 0)
        return do_pipe(l, m);
    for (size_t i = 0; i < sizeof table / sizeof table[0]; i++)
        if (strcmp(l->tok[0], table[i].word) == 0)
            return table[i].fn(l, m);
    return fail(l->err, l->line, "unknown statement \"%.30s\"", l->tok[0]);
}

bool model_parse(const char *text, size_t len, Model *m, Err *e)
{
    memset(m, 0, sizeof *m);
    memcpy(m->name, "Unnamed hospital", sizeof "Unnamed hospital");
    m->line_min = 370.0;
    m->o2_limit = 0.235;
    const double flows[TH_COUNT] = {2, 10, 15, 75, 60};
    memcpy(m->therapy_flow, flows, sizeof flows);
    m->sd_common = 0.15;
    m->sd_ward = 0.25;
    m->sd_pipe = 0.25;
    m->sd_set = 3.0;

    char buf[MAX_LINE_BYTES];
    Line l = {.err = e};
    size_t pos = 0;
    while (pos < len) {
        size_t end = pos;
        while (end < len && text[end] != '\n')
            end++;
        l.line++;
        size_t n = end - pos;
        if (n >= MAX_LINE_BYTES)
            return fail(e, l.line, "line is longer than %d bytes", MAX_LINE_BYTES - 1);
        memcpy(buf, text + pos, n);
        if (n > 0 && buf[n - 1] == '\r')
            n--;
        buf[n] = '\0';
        for (size_t i = 0; i < n; i++)
            if ((buf[i] < 0x20 && buf[i] != '\t') || buf[i] > 0x7e)
                return fail(e, l.line, "only plain ASCII text is allowed (column %zu)", i + 1);
        if (!tokenise(buf, &l) || (l.n > 0 && !statement(&l, m)))
            return false;
        pos = end + 1;
    }
    if (m->n_sources == 0)
        return fail(e, 0, "the file has no oxygen source");
    if (m->n_wards == 0)
        return fail(e, 0, "the file has no wards");
    if (m->n_pipes + m->n_options > MAX_PIPES)
        return fail(e, 0, "too many pipes once the options are added (limit %d)", MAX_PIPES);
    return true;
}

bool model_load(const char *path, Model *m, Err *e)
{
    /* O_NONBLOCK so that a FIFO cannot hang us before fstat sees what it is */
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0)
        return fail(e, 0, "cannot open %.150s: %s", path, strerror(errno));
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return fail(e, 0, "%.150s is not a regular file", path);
    }
    char *text = xcalloc(MAX_FILE_BYTES + 1, 1);
    size_t len = 0;
    ssize_t got;
    while (len <= MAX_FILE_BYTES && (got = read(fd, text + len, MAX_FILE_BYTES + 1 - len)) > 0)
        len += (size_t)got;
    close(fd);
    bool ok = len <= MAX_FILE_BYTES ? model_parse(text, len, m, e)
                                    : fail(e, 0, "file is larger than 1 MB");
    free(text);
    return ok;
}

double ward_patients(const Model *m, int w)
{
    double n = 0;
    for (int t = 0; t < TH_COUNT; t++)
        n += m->wards[w].patients[t];
    return n;
}

double ward_demand(const Model *m, int w)
{
    double q = 0;
    for (int t = 0; t < TH_COUNT; t++)
        q += m->wards[w].patients[t] * m->therapy_flow[t];
    return q;
}
