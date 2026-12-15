/* The one-page HTML report, laid out as a bento grid. It has no script and loads
 * nothing: fonts are embedded, charts are inline SVG, and the policy in the header
 * allows only the one stylesheet whose hash it carries. */
#include "assets.h"
#include "oxreach.h"
#include "sha256.h"

#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static void esc(FILE *f, const char *s)
{
    for (; *s; s++) {
        switch (*s) {
        case '&': fputs("&amp;", f); break;
        case '<': fputs("&lt;", f); break;
        case '>': fputs("&gt;", f); break;
        case '"': fputs("&quot;", f); break;
        case '\'': fputs("&#39;", f); break;
        default: putc(*s, f);
        }
    }
}

static void css_write(char **text, size_t *len)
{
    FILE *m = open_memstream(text, len);
    if (!m)
        return;
    fputs("@font-face{font-family:Manrope;font-weight:500;src:url(data:font/woff2;base64,", m);
    base64(m, font_500, sizeof font_500);
    fputs(") format(\"woff2\")}@font-face{font-family:Manrope;font-weight:800;"
          "src:url(data:font/woff2;base64,", m);
    base64(m, font_800, sizeof font_800);
    fputs(") format(\"woff2\")}", m);
    fwrite(report_css, 1, sizeof report_css, m);
    fclose(m);
}

static void chance(FILE *f, double p)
{
    if (p < 1e-9)
        fputs("under 1 in a billion", f);
    else if (p >= 0.1)
        fprintf(f, "%.0f%%", 100 * p);
    else if (p >= 0.01)
        fprintf(f, "%.1f%%", 100 * p);
    else {
        double n = 1 / p;
        double unit = pow(10, floor(log10(n)) - 1); /* two figures is all it is good for */
        n = round(n / unit) * unit;
        if (n >= 1e6)
            fprintf(f, "1 in %g million", n / 1e6);
        else if (n >= 1e4)
            fprintf(f, "1 in %.0f,%03.0f", floor(n / 1e3), fmod(n, 1e3));
        else
            fprintf(f, "1 in %.0f", n);
    }
}

static void meter(FILE *f, double value, double full, bool bad)
{
    double w = 200 * fmin(fmax(value / full, 0), 1);
    fprintf(f, "<svg class=\"barsvg\" viewBox=\"0 0 200 10\" aria-hidden=\"true\"><rect "
               "class=\"track\" width=\"200\" height=\"10\" rx=\"4\"/><rect class=\"%s\" "
               "width=\"%.1f\" height=\"10\" rx=\"4\"/></svg>", bad ? "bad" : "fill", w);
}

/* ---- the pipe map ------------------------------------------------------ */

typedef struct {
    const Model *m;
    const Net *net;
    int depth[MAX_NODES], parent_edge[MAX_NODES], ward[MAX_NODES];
    double row[MAX_NODES];
    bool seen[MAX_NODES];
    int rows, deepest;
} Layout;

/* Depth-first rows: every ward gets a line of its own, so labels never collide. */
static double place_rows(Layout *l, int v)
{
    const Model *m = l->m;
    double first = -1;
    double last = -1;
    if (l->ward[v] >= 0)
        first = last = l->rows++;
    for (int e = 0; e < m->n_pipes; e++) {
        int to = m->pipes[e].a == v ? m->pipes[e].b : m->pipes[e].a;
        if (l->parent_edge[to] != e || to == v || (m->pipes[e].a != v && m->pipes[e].b != v))
            continue;
        if (l->depth[to] != l->depth[v] + 1)
            continue;
        double r = place_rows(l, to);
        if (first < 0)
            first = r;
        last = r;
    }
    if (first < 0)
        first = last = l->rows++;
    l->row[v] = l->ward[v] >= 0 ? first : 0.5 * (first + last);
    return l->row[v];
}

static void pipe_map(FILE *f, const Model *m, const Net *net, const Flow *fl)
{
    Layout *l = xcalloc(1, sizeof *l);
    int *queue = xcalloc(MAX_NODES, sizeof *queue);
    int head = 0;
    int tail = 0;
    l->m = m;
    l->net = net;
    for (int i = 0; i < m->n_nodes; i++)
        l->parent_edge[i] = l->ward[i] = -1;
    for (int w = 0; w < m->n_wards; w++)
        l->ward[m->wards[w].node] = w;
    int roots[MAX_SOURCES];
    int n_roots = 0;
    for (int s = 0; s < m->n_sources; s++) {
        int root = m->sources[s].node;
        if (l->seen[root])
            continue;
        l->seen[root] = true;
        queue[tail++] = root;
        roots[n_roots++] = root;
        if (s == 0) /* reserve plants hang off the first one's tree when they can */
            while (head < tail) {
                int v = queue[head++];
                for (int e = 0; e < m->n_pipes; e++) {
                    int a = m->pipes[e].a;
                    int b = m->pipes[e].b;
                    int to = a == v ? b : a;
                    if ((a != v && b != v) || l->seen[to] || !net->pipe_on[e])
                        continue;
                    l->seen[to] = true;
                    l->parent_edge[to] = e;
                    l->depth[to] = l->depth[v] + 1;
                    l->deepest = l->depth[to] > l->deepest ? l->depth[to] : l->deepest;
                    queue[tail++] = to;
                }
            }
    }
    while (head < tail) { /* parts only a second plant reaches */
        int v = queue[head++];
        for (int e = 0; e < m->n_pipes; e++) {
            int a = m->pipes[e].a;
            int b = m->pipes[e].b;
            int to = a == v ? b : a;
            if ((a != v && b != v) || l->seen[to] || !net->pipe_on[e])
                continue;
            l->seen[to] = true;
            l->parent_edge[to] = e;
            l->depth[to] = l->depth[v] + 1;
            l->deepest = l->depth[to] > l->deepest ? l->depth[to] : l->deepest;
            queue[tail++] = to;
        }
    }
    for (int r = 0; r < n_roots; r++)
        place_rows(l, roots[r]);
    for (int w = 0; w < m->n_wards; w++)
        if (!l->seen[m->wards[w].node])
            l->row[m->wards[w].node] = l->rows++;
    double dx = 560.0 / (l->deepest ? l->deepest : 1);
    double dy = 38;
    double height = 20 + dy * l->rows;
#define X(i) (28 + dx * l->depth[i])
#define Y(i) (36 + dy * l->row[i])
    fprintf(f, "<div class=\"scroll\" tabindex=\"0\"><svg class=\"map\" viewBox=\"0 0 920 %.0f\" role=\"img\" "
               "aria-label=\"Map of the oxygen pipes\">", height);
    for (int w = 0; w < m->n_wards; w++) {
        int i = m->wards[w].node;
        if (l->seen[i])
            fprintf(f, "<line class=\"lead\" x1=\"%.0f\" y1=\"%.0f\" x2=\"640\" y2=\"%.0f\"/>",
                    X(i) + 10, Y(i), Y(i));
    }
    for (int e = 0; e < m->n_pipes; e++) {
        const Pipe *p = &m->pipes[e];
        if (!l->seen[p->a] || !l->seen[p->b])
            continue;
        int from = l->depth[p->a] <= l->depth[p->b] ? p->a : p->b;
        int to = from == p->a ? p->b : p->a;
        double loss = fabs(fl->gauge[p->a] - fl->gauge[p->b]);
        int shade = loss < 1 ? 1 : loss < 3 ? 2 : loss < 10 ? 3 : 4;
        double mid = l->depth[from] == l->depth[to] ? X(from) + 46 : 0.5 * (X(from) + X(to));
        char cls[8] = "shut";
        if (net->pipe_on[e])
            snprintf(cls, sizeof cls, "p%d", shade);
        fprintf(f, "<path class=\"%s\" stroke-width=\"%.1f\" d=\"M%.0f %.0fC%.0f %.0f %.0f %.0f "
                   "%.0f %.0f\"><title>", cls, 2 + p->bore / 8, X(from), Y(from), mid, Y(from),
                mid, Y(to), X(to), Y(to));
        esc(f, p->id);
        fprintf(f, ": %.0f mm, %.0f L/min, loses %.1f kPa</title></path>", p->bore,
                fabs(fl->q[e]), loss);
    }
    for (int i = 0; i < m->n_nodes; i++) {
        if (!l->seen[i] && l->ward[i] < 0)
            continue;
        bool low = l->ward[i] >= 0 && (!net->live[i] || fl->gauge[i] < m->line_min);
        fprintf(f, "<circle class=\"%s\" cx=\"%.0f\" cy=\"%.0f\" r=\"%d\"><title>",
                low ? "wbad" : l->ward[i] >= 0 ? "ward" : "node", l->seen[i] ? X(i) : 28.0, Y(i),
                l->ward[i] >= 0 ? 6 : 4);
        esc(f, m->nodes[i].id);
        fprintf(f, ": %.1f kPa</title></circle>", fl->gauge[i]);
    }
    for (int s = 0; s < m->n_sources; s++) {
        int i = m->sources[s].node;
        fprintf(f, "<rect class=\"src\" x=\"%.0f\" y=\"%.0f\" width=\"20\" height=\"20\" "
                   "rx=\"6\"/><text class=\"b\" x=\"%.0f\" y=\"%.0f\">", X(i) - 10, Y(i) - 10,
                X(i) - 10, Y(i) - 16);
        esc(f, m->sources[s].id);
        fputs("</text>", f);
    }
    for (int w = 0; w < m->n_wards; w++) {
        int i = m->wards[w].node;
        bool low = !net->live[i] || fl->gauge[i] < m->line_min;
        fprintf(f, "<text x=\"650\" y=\"%.0f\">", Y(i) + 4);
        /* a long title would run into the number */
        char shown[MAX_LABEL];
        snprintf(shown, sizeof shown, "%.24s%s", m->wards[w].label,
                 strlen(m->wards[w].label) > 24 ? "..." : "");
        esc(f, shown);
        fprintf(f, "</text><text class=\"e %s\" x=\"915\" y=\"%.0f\">", low ? "x" : "b", Y(i) + 4);
        if (!net->live[i])
            fputs("cut off</text>", f);
        else
            fprintf(f, "%s%.0f kPa</text>", low ? "low, " : "", fl->gauge[i]);
    }
#undef X
#undef Y
    fputs("</svg></div>", f);
    free(queue);
    free(l);
}

/* ---- tiles ------------------------------------------------------------- */

static void tile_surge(FILE *f, const Model *m, const Surge *s)
{
    if (!s->base_ok) {
        fprintf(f, "<section class=\"alert w5 tall\"><h2>No room for more patients</h2><p class=\"mid\">"
                   "0</p><p>Today's demand already breaks a limit. Fix that first.</p></section>");
        return;
    }
    int sum = 0;
    int widest = 0;
    for (int w = 0; w < m->n_wards; w++) {
        sum += s->alone[w];
        widest += s->alloc[w] > 0;
    }
    fprintf(f, "<section class=\"deep w5 tall\"><h2>Extra %s patients the pipes can carry</h2>"
               "<p class=\"big\">%d</p><p>",
            therapy_title[s->therapy], s->total);
    if (s->proven)
        fputs("Proven: no other placement fits more.", f);
    else if (s->bound > s->total)
        fprintf(f, "Best found before the search limit. The cuts allow up to %d.", s->bound);
    else
        fputs("Best found. A ringed network rules out a proof.", f);
    if (sum > s->total)
        fprintf(f, " Adding up what each ward could take by itself gives %d, but they share the same "
                   "pipes.", sum);
    fputs("</p><ul>", f);
    for (int w = 0, shown = 0; w < m->n_wards && shown < 9; w++)
        if (s->alloc[w] > 0) {
            shown++;
            fputs("<li><span>", f);
            esc(f, m->wards[w].label);
            fprintf(f, "</span><b>+%d</b></li>", s->alloc[w]);
        }
    if (widest > 9)
        fprintf(f, "<li><span>and %d more wards</span></li>", widest - 9);
    fputs("</ul></section>", f);
}

static void tile_weakest(FILE *f, const Model *m, const Net *net, const Flow *fl)
{
    double margin;
    int w = worst_ward(m, net, fl, &margin);
    fprintf(f, "<section class=\"%s w7\"><h2>Weakest bed today</h2><div "
               "class=\"two\"><div><p class=\"mid\">%.0f<span "
               "class=\"unit\">kPa</span></p><p>",
            margin < 0 ? "alert" : "mint", margin + m->line_min);
    esc(f, m->wards[w].label);
    fprintf(f, ", %.0f kPa %s the %.0f kPa limit.</p></div><ul>", fabs(margin),
            margin < 0 ? "below" : "above", m->line_min);
    for (int s = 0; s < m->n_sources; s++) {
        double q = fl->q[m->n_pipes + s];
        fputs("<li><span>Plant ", f);
        esc(f, m->sources[s].id);
        fprintf(f, "</span><b>%.0f%% used</b></li>", 100 * q / m->sources[s].sustained);
    }
    for (int k = 0, used = -1; k < 2; k++) { /* the two pipes losing most */
        int top = -1;
        double most = 0.05;
        for (int e = 0; e < m->n_pipes; e++) {
            double loss = net->pipe_on[e] && net->live[m->pipes[e].a]
                              ? fabs(fl->gauge[m->pipes[e].a] - fl->gauge[m->pipes[e].b])
                              : 0.0;
            if (e != used && loss > most) {
                most = loss;
                top = e;
            }
        }
        if (top < 0)
            break;
        used = top;
        fputs("<li><span>Lost in pipe ", f);
        esc(f, m->pipes[top].id);
        fprintf(f, "</span><b>%.1f kPa</b></li>", most);
    }
    fputs("</ul></div></section>", f);
}

static void tile_risk(FILE *f, const Model *m, const Calib *c, uint64_t seed)
{
    static const double growth[] = {1.0, 1.5, 2.0};
    Risk r[3];
    for (int k = 0; k < 3; k++)
        risk_assess(m, c, growth[k], 1000, 6, seed + (uint64_t)k, &r[k]);
    bool bad = r[0].sub.p > 0.05;
    fprintf(f, "<section class=\"%s w7\"><h2>Chance a bed drops below the limit at peak</h2>"
               "<div class=\"two\"><div>"
               "<p class=\"mid\">", bad ? "alert" : "sun");
    chance(f, r[0].sub.p);
    if (r[0].sub.p >= 1e-9) {
        fputs("</p><p>95% interval ", f);
        chance(f, r[0].sub.lo);
        fputs(" to ", f);
        chance(f, r[0].sub.hi);
        fputs(", at today's patient numbers.", f);
    } else {
        fputs("</p><p>At today's patient numbers.", f);
    }
    fputs("</p></div><ul>", f);
    for (int k = 1; k < 3; k++) {
        fprintf(f, "<li><span>Demand up %.0f%%</span><b>", 100 * (growth[k] - 1));
        chance(f, r[k].sub.p);
        fputs("</b></li>", f);
    }
    int top = 0;
    for (int w = 1; w < m->n_wards; w++)
        if (r[0].z_ward[w] > r[0].z_ward[top])
            top = w;
    if (r[0].z_ward[top] > 0.3) {
        fputs("<li><span>Usual trigger: a heavy day on ", f);
        esc(f, m->wards[top].label);
        fputs("</span></li>", f);
    }
    fputs("</ul></div></section>", f);
    for (int k = 0; k < 3; k++)
        risk_free(&r[k]);
}

static void tile_wards(FILE *f, const Model *m, const Net *net, const Flow *fl, const Surge *s)
{
    fputs("<section class=\"w7\"><h2>Ward by ward</h2><p>\"Extra alone\" is what a ward could take "
          "if no other ward took any.</p><div class=\"scroll\" tabindex=\"0\"><table><thead><tr><th>Ward</th>"
          "<th class=\"n\">L/min</th><th class=\"n\">kPa</th><th class=\"n\">Extra alone</th>"
          "<th>Stopped by</th></tr></thead><tbody>", f);
    for (int w = 0; w < m->n_wards; w++) {
        int i = m->wards[w].node;
        bool low = !net->live[i] || fl->gauge[i] < m->line_min;
        fputs("<tr><td>", f);
        esc(f, m->wards[w].label);
        fprintf(f, "</td><td class=\"n\">%.0f</td><td class=\"n%s\">", ward_demand(m, w),
                low ? " low" : "");
        if (net->live[i])
            fprintf(f, "%.1f%s", fl->gauge[i], low ? " low" : "");
        else
            fputs("cut off", f);
        fprintf(f, "</td><td class=\"n\">%d</td><td>%s</td></tr>", s->alone[w], s->limit[w]);
    }
    fputs("</tbody></table></div></section>", f);
}

static void tile_rooms(FILE *f, const Model *m)
{
    bool any = false;
    for (int w = 0; w < m->n_wards; w++)
        any = any || m->wards[w].volume > 0;
    if (!any)
        return;
    fprintf(f, "<section class=\"w5\"><h2>Oxygen in the ward air</h2><p>Above %.1f%% cloth and hair "
               "burn far more easily. Normal air is 21%%.</p><div class=\"scroll\" tabindex=\"0\"><table><thead>"
               "<tr><th>Ward</th><th class=\"n\">O2</th><th>Share of the safe rise</th></tr></thead>"
               "<tbody>", 100 * m->o2_limit);
    for (int w = 0; w < m->n_wards; w++) {
        const Ward *wd = &m->wards[w];
        if (wd->volume <= 0)
            continue;
        double c = room_o2(wd, ward_demand(m, w));
        bool bad = c > m->o2_limit;
        fputs("<tr><td>", f);
        esc(f, wd->label);
        fprintf(f, "</td><td class=\"n%s\">%.1f%%%s</td><td>", bad ? " low" : "", 100 * c,
                bad ? " high" : "");
        meter(f, c - 0.2095, m->o2_limit - 0.2095, bad);
        fputs("</td></tr>", f);
    }
    fputs("</tbody></table></div></section>", f);
}

static void tile_ice(FILE *f, const Model *m, const Flow *fl)
{
    for (int s = 0; s < m->n_sources; s++) {
        const Source *src = &m->sources[s];
        if (!src->has_vap)
            continue;
        const double cap_h = 48;
        double q = fl->q[m->n_pipes + s];
        fputs("<section class=\"w6\"><h2>Hours before the vaporiser ices up</h2><p>", f);
        fprintf(f, "Air at %.0f C and %.0f%% humidity. Rated %.0f L/min, but only %.0f lasts the "
                   "%.0f hours between changeovers.</p><div class=\"scroll\" tabindex=\"0\"><svg class=\"plot\" "
                   "viewBox=\"0 0 560 270\" role=\"img\" aria-label=\"Hours to icing against "
                   "flow\">", src->air_c, src->rh, src->capacity, src->sustained,
                src->changeover_h);
#define PX(v) (44 + 496 * (v) / src->capacity)
#define PY(h) (224 - 196 * fmin(h, cap_h) / cap_h)
        for (int h = 0; h <= 48; h += 12)
            fprintf(f, "<line class=\"grid\" x1=\"44\" x2=\"540\" y1=\"%.0f\" y2=\"%.0f\"/>"
                       "<text class=\"s e\" x=\"36\" y=\"%.0f\">%d%s</text>", PY(h), PY(h),
                    PY(h) + 4, h, h == 48 ? "+" : "");
        double at[17];
        fputs("<polyline class=\"line\" points=\"", f);
        for (int k = 1; k <= 16; k++) {
            Frost r;
            frost_run(src, src->capacity * k / 16, cap_h, &r);
            at[k] = r.hours;
            fprintf(f, "%.1f,%.1f ", PX(src->capacity * k / 16), PY(r.hours));
        }
        fputs("\"/>", f);
        for (int k = 1; k <= 16; k++)
            fprintf(f, "<circle class=\"dot\" cx=\"%.1f\" cy=\"%.1f\" r=\"5\"><title>%.0f L/min: "
                       "%s%.1f hours</title></circle>", PX(src->capacity * k / 16), PY(at[k]),
                    src->capacity * k / 16, at[k] >= cap_h ? "over " : "", at[k]);
        fprintf(f, "<line class=\"mark\" x1=\"44\" x2=\"540\" y1=\"%.1f\" y2=\"%.1f\"/><text "
                   "x=\"50\" y=\"%.1f\">changeover every %.0f h</text>", PY(src->changeover_h),
                PY(src->changeover_h), PY(src->changeover_h) - 7, src->changeover_h);
        for (int k = 0; k <= 4; k++)
            fprintf(f, "<text class=\"s m\" x=\"%.0f\" y=\"244\">%.0f</text>",
                    PX(src->capacity * k / 4), src->capacity * k / 4);
        fprintf(f, "<text class=\"s e\" x=\"540\" y=\"264\">flow through one bank, L/min (now "
                   "%.0f)</text></svg></div>", q);
#undef PX
#undef PY
        double h = tank_hours(src, q, 0.25);
        if (src->tank_l > 0 && isfinite(h))
            fprintf(f, "<ul><li><span>Tank is %.0f%% full. Days to the 25%% refill mark at "
                       "today's use</span><b>%.1f</b></li></ul>", 100 * src->level, h / 24);
        fputs("</section>", f);
    }
}

static void tile_outages(FILE *f, const Model *m, const double *theta)
{
    Outage *o = xcalloc(MAX_EDGES, sizeof *o);
    int n = contingency(m, theta, o);
    int fine = 0;
    for (int i = 0; i < n; i++)
        fine += o[i].beds_dark == 0 && o[i].wards_low == 0;
    fprintf(f, "<section class=\"w6\"><h2>If one thing fails</h2><p>%d of %d single failures leave "
               "every ward above the limit.</p><div class=\"scroll\" tabindex=\"0\"><table><thead><tr><th>Lost"
               "</th><th class=\"n\">Beds with none</th><th class=\"n\">Wards low</th><th "
               "class=\"n\">Short by, L/min</th></tr></thead><tbody>", fine, n);
    for (int i = 0; i < n && i < 8; i++) {
        fprintf(f, "<tr><td>%s ", o[i].is_source ? "plant" : "pipe");
        esc(f, o[i].is_source ? m->sources[o[i].index].id : m->pipes[o[i].index].id);
        fprintf(f, "</td><td class=\"n\">%d</td><td class=\"n\">%d</td><td class=\"n\">%.0f</td>"
                   "</tr>", o[i].beds_dark, o[i].wards_low, o[i].short_flow);
    }
    fputs("</tbody></table></div></section>", f);
    free(o);
}

static void tile_calibration(FILE *f, const Model *m, const Calib *c)
{
    int shown[10];
    int n = 0;
    for (int e = 0; e < m->n_pipes; e++) { /* the ten best-measured pipes */
        double sd = sqrt(c->cov[e * c->n + e]);
        if (sd > 0.95 * m->sd_pipe)
            continue;
        int j = n < 10 ? n++ : 10;
        for (; j > 0; j--) {
            if (sqrt(c->cov[shown[j - 1] * c->n + shown[j - 1]]) <= sd)
                break;
            if (j < 10)
                shown[j] = shown[j - 1];
        }
        if (j < 10)
            shown[j] = e;
    }
    if (m->n_tests > 0) {
        fprintf(f, "<section class=\"w6\"><h2>What %d load tests say about the pipes</h2><p>"
                   "Friction compared with the drawing, with 95%% ranges. 1 is as drawn.</p>"
                   "<div class=\"scroll\" tabindex=\"0\"><svg class=\"plot\" viewBox=\"0 0 560 %d\" role=\"img\" "
                   "aria-label=\"Friction multiplier per pipe\">", m->n_tests, 34 * n + 34);
        double lo = 0.5;
        double hi = 2.0;
        for (int k = 0; k < n; k++) {
            double sd = sqrt(c->cov[shown[k] * c->n + shown[k]]);
            lo = fmin(lo, exp(c->theta[shown[k]] - 1.96 * sd));
            hi = fmax(hi, exp(c->theta[shown[k]] + 1.96 * sd));
        }
#define PX(v) (150 + 330 * log((v) / lo) / log(hi / lo))
        static const double ticks[] = {0.25, 0.5, 1, 2, 4, 8};
        for (int k = 0; k < 6; k++)
            if (ticks[k] >= lo * 0.999 && ticks[k] <= hi * 1.001)
                fprintf(f, "<line class=\"%s\" x1=\"%.0f\" x2=\"%.0f\" y1=\"6\" y2=\"%d\"/><text "
                           "class=\"s m\" x=\"%.0f\" y=\"%d\">%gx</text>",
                        ticks[k] == 1 ? "mark" : "grid", PX(ticks[k]), PX(ticks[k]), 34 * n + 8,
                        PX(ticks[k]), 34 * n + 26, ticks[k]);
        for (int k = 0; k < n; k++) {
            int e = shown[k];
            double sd = sqrt(c->cov[e * c->n + e]);
            int y = 34 * k + 22;
            fprintf(f, "<text x=\"0\" y=\"%d\">", y + 4);
            char id[24];
            snprintf(id, sizeof id, "%.18s%s", m->pipes[e].id,
                     strlen(m->pipes[e].id) > 18 ? "..." : "");
            esc(f, id);
            fprintf(f, "</text><line class=\"whisk\" x1=\"%.1f\" x2=\"%.1f\" y1=\"%d\" y2=\"%d\"/>"
                       "<circle class=\"dot\" cx=\"%.1f\" cy=\"%d\" r=\"6\"/><text class=\"e b\" "
                       "x=\"556\" y=\"%d\">%.2fx</text>",
                    PX(exp(c->theta[e] - 1.96 * sd)), PX(exp(c->theta[e] + 1.96 * sd)), y, y,
                    PX(exp(c->theta[e])), y, y + 4, exp(c->theta[e]));
        }
#undef PX
        fputs("</svg></div>", f);
        int flagged = 0;
        for (int k = 0; k < m->n_tests; k++)
            flagged += fabs(c->residual_z[k]) > 3;
        if (flagged)
            fprintf(f, "<p class=\"low\">%d reading%s the rest. Run 'oxreach calibrate' to see "
                       "which.</p>", flagged, flagged == 1 ? " doesn't fit" : "s don't fit");
        fputs("</section>", f);
    }
    int halves = 1 + (m->n_tests > 0); /* half-width tiles before this one */
    for (int i = 0; i < m->n_sources; i++)
        halves += m->sources[i].has_vap;
    TestPlan p[4];
    int k = next_tests(m, c, 1.0, p, 4);
    fprintf(f, "<section class=\"%s\"><h2>Load tests worth doing next</h2><p>Ranked by how far each "
               "one should shrink the error bar on the weakest bed, now &plusmn;%.1f kPa.</p><div "
               "class=\"scroll\" tabindex=\"0\"><table class=\"wide\"><thead><tr><th>Draw at</th><th class=\"n\">L/min</th><th>"
               "Read at</th><th class=\"n\">Error bar then</th></tr></thead><tbody>",
            halves % 2 ? "w6" : "w12", k ? 1.96 * p[0].sd_before : 0.0);
    for (int i = 0; i < k; i++) {
        fputs("<tr><td>", f);
        esc(f, m->wards[p[i].flow_ward].label);
        fprintf(f, "</td><td class=\"n\">%.0f</td><td>", p[i].flow);
        esc(f, m->wards[p[i].read_ward].label);
        fprintf(f, "</td><td class=\"n\">&plusmn;%.1f kPa%s</td></tr>", 1.96 * p[i].sd_after,
                p[i].safe ? "" : ", unsafe now");
    }
    fputs("</tbody></table></div></section>", f);
}

static void tile_upgrades(FILE *f, const Model *m, const double *theta, int therapy)
{
    if (m->n_options == 0)
        return;
    Upgrade u[40];
    int tried;
    int n = upgrade_front(m, theta, therapy, INFINITY, u, 40, &tried);
    fprintf(f, "<section class=\"w12\"><h2>What to build</h2><p>%d combinations checked%s. Each line "
               "is the cheapest way found to carry that many extra %s patients.</p><div class=\"scroll\" tabindex=\"0\">"
               "<table class=\"wide\"><thead><tr><th class=\"n\">Cost</th><th class=\"n\">Extra patients</th><th>"
               "Gain</th><th>Works</th></tr></thead><tbody>", abs(tried),
            tried < 0 ? ", then time ran out" : "", therapy_title[therapy]);
    int top = n ? u[n - 1].capacity : 1;
    for (int i = 0; i < n; i++) {
        int cap = u[i].capacity < 0 ? 0 : u[i].capacity;
        fprintf(f, "<tr><td class=\"n\">%.0f</td><td class=\"n\">%d</td><td>", u[i].cost, cap);
        meter(f, cap, top > 0 ? top : 1, false);
        fputs("</td><td>", f);
        if (!u[i].mask)
            fputs("as it is now", f);
        const char *sep = "";
        for (int o = 0; o < m->n_options; o++)
            if (u[i].mask >> o & 1u) {
                fputs(sep, f);
                esc(f, m->options[o].id);
                sep = ", ";
            }
        fputs("</td></tr>", f);
    }
    fputs("</tbody></table></div></section>", f);
}

bool report_write(const char *path, const Model *m, const Calib *c, int therapy, uint64_t seed,
                  Err *e)
{
    /* refuse symlinks, devices and FIFOs before touching the contents */
    int fd = open(path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
    struct stat st;
    if (fd < 0)
        return fail(e, 0, "cannot write %.150s: %s", path, strerror(errno));
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || ftruncate(fd, 0) != 0) {
        close(fd);
        return fail(e, 0, "%.150s is not a regular file", path);
    }
    FILE *f = fdopen(fd, "w");
    if (!f) {
        close(fd);
        return fail(e, 0, "cannot write %.150s", path);
    }
    const double *theta = m->n_tests ? c->theta : NULL;
    Net *net = xcalloc(1, sizeof *net);
    Flow *fl = xcalloc(1, sizeof *fl);
    double d[MAX_NODES] = {0};
    net_init(net, m, theta);
    net_demand(m, d);
    Surge s;
    surge_max(net, therapy, &s);
    net_solve(net, d, DEMAND_PRESSURE, fl);

    char *css = NULL;
    size_t css_len = 0;
    uint8_t hash[32];
    css_write(&css, &css_len);
    sha256(css, css_len, hash);
    fputs("<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><meta "
          "http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; font-src data:; "
          "style-src 'sha256-", f);
    base64(f, hash, sizeof hash);
    fputs("'; base-uri 'none'; form-action 'none'\"><meta name=\"viewport\" "
          "content=\"width=device-width,initial-scale=1\"><title>", f);
    esc(f, m->name);
    fputs(" oxygen report</title><style>", f);
    if (css)
        fwrite(css, 1, css_len, f);
    free(css);
    fputs("</style></head><body><main><header><h1>", f);
    esc(f, m->name);
    fprintf(f, "</h1><p>Piped oxygen: %d wards, %d pipes, %d plant%s. %s</p></header>\n",
            m->n_wards, m->n_pipes, m->n_sources, m->n_sources == 1 ? "" : "s",
            m->n_tests ? "Pipes calibrated from load tests." : "Pipes as drawn, not yet tested.");
    tile_surge(f, m, &s);
    tile_weakest(f, m, net, fl);
    tile_risk(f, m, c, seed);
    fputs("\n<section class=\"w12\"><h2>Where the pressure goes</h2><p>Thicker lines are wider "
          "pipes. Darker lines lose more pressure now: under 1 kPa, 1 to 3, 3 to 10, over 10."
          "</p>", f);
    pipe_map(f, m, net, fl);
    fputs("</section>\n", f);
    tile_wards(f, m, net, fl, &s);
    tile_rooms(f, m);
    tile_ice(f, m, fl);
    tile_outages(f, m, theta);
    tile_calibration(f, m, c);
    tile_upgrades(f, m, theta, therapy);
    fputs("\n<footer>Made by Oxreach " OXR_VERSION ", a planning aid. It does not replace load "
          "testing, pressure alarms or the judgement of the hospital's authorised medical gas "
          "staff.</footer></main></body></html>\n", f);
    net_free(net);
    free(net);
    free(fl);
    bool ok = !ferror(f);
    ok = fclose(f) == 0 && ok;
    return ok || fail(e, 0, "could not finish writing %.150s", path);
}
