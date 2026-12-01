/* A dependency-free PNG map: palette raster, a 5x7 bitmap font, and a
 * DEFLATE encoder (RFC 1951) using the fixed Huffman code with run and
 * row-above matches, wrapped in zlib (RFC 1950) and PNG chunks. */
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "untrample.h"

int canvas_init(Canvas *c, int w, int h, uint8_t bg) {
    c->w = c->h = 0;
    c->px = NULL;
    if (w <= 0 || h <= 0 || w > 4000 || h > 4000) return -1;
    c->px = malloc((size_t)w * (size_t)h);
    if (!c->px) return -1;
    memset(c->px, bg, (size_t)w * (size_t)h);
    c->w = w;
    c->h = h;
    return 0;
}

void canvas_free(Canvas *c) {
    free(c->px);
    c->px = NULL;
}

static void put(Canvas *c, int x, int y, uint8_t col) {
    if (x >= 0 && y >= 0 && x < c->w && y < c->h) c->px[(size_t)y * (size_t)c->w + (size_t)x] = col;
}

static void disc(Canvas *c, double cx, double cy, double r, uint8_t col) {
    int x0 = (int)floor(cx - r), x1 = (int)ceil(cx + r);
    int y0 = (int)floor(cy - r), y1 = (int)ceil(cy + r);
    for (int y = y0; y <= y1; y++)
        for (int x = x0; x <= x1; x++)
            if ((x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r + 0.25) put(c, x, y, col);
}

void draw_line(Canvas *c, double x0, double y0, double x1, double y1, double thick,
               uint8_t col, int dashed) {
    double L = hypot(x1 - x0, y1 - y0);
    if (!isfinite(L) || L > 20000) return;
    int steps = (int)(L * 2) + 1;
    for (int k = 0; k <= steps; k++) {
        double t = (double)k / steps;
        if (dashed && fmod(t * L, 10.0) > 5.0) continue;
        disc(c, x0 + t * (x1 - x0), y0 + t * (y1 - y0), thick / 2, col);
    }
}

/* Ellipse with semi-axes a (along the bearing) and b, bearing ang (radians
 * clockwise from screen-up). */
void draw_ellipse(Canvas *c, double cx, double cy, double a, double b, double ang,
                  uint8_t col) {
    if (!(a > 0) || !(b > 0) || a > 2000 || b > 2000) return;
    double r = fmax(a, b);
    double sb = sin(ang), cb = cos(ang);
    for (int y = (int)floor(cy - r); y <= (int)ceil(cy + r); y++)
        for (int x = (int)floor(cx - r); x <= (int)ceil(cx + r); x++) {
            double dx = x - cx, dy = y - cy;
            double u = dx * sb - dy * cb, w = dx * cb + dy * sb;
            if ((u * u) / (a * a) + (w * w) / (b * b) <= 1.0) put(c, x, y, col);
        }
}

static const char font_chars[] = " 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ.,:/-%()=+?_";
static const uint8_t font[][7] = {
    {0, 0, 0, 0, 0, 0, 0},
    {0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E}, {0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E},
    {0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F}, {0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E},
    {0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02}, {0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E},
    {0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E}, {0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08},
    {0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E}, {0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C},
    {0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11}, {0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E},
    {0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E}, {0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C},
    {0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F}, {0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10},
    {0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F}, {0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11},
    {0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E}, {0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C},
    {0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11}, {0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F},
    {0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11}, {0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11},
    {0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E}, {0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10},
    {0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D}, {0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11},
    {0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E}, {0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04},
    {0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E}, {0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04},
    {0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0A}, {0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11},
    {0x11, 0x11, 0x11, 0x0A, 0x04, 0x04, 0x04}, {0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F},
    {0, 0, 0, 0, 0, 0x0C, 0x0C}, {0, 0, 0, 0, 0x0C, 0x04, 0x08},
    {0, 0x0C, 0x0C, 0, 0x0C, 0x0C, 0}, {0, 0x01, 0x02, 0x04, 0x08, 0x10, 0},
    {0, 0, 0, 0x1F, 0, 0, 0}, {0x18, 0x19, 0x02, 0x04, 0x08, 0x13, 0x03},
    {0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02}, {0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08},
    {0, 0, 0x1F, 0, 0x1F, 0, 0}, {0, 0x04, 0x04, 0x1F, 0x04, 0x04, 0},
    {0x0E, 0x11, 0x01, 0x02, 0x04, 0, 0x04}, {0, 0, 0, 0, 0, 0, 0x1F},
};

void draw_text(Canvas *c, int x, int y, const char *s, int scale, uint8_t col) {
    if (scale < 1 || scale > 8) return;
    for (; *s; s++, x += 6 * scale) {
        char ch = *s;
        if (ch >= 'a' && ch <= 'z') ch = (char)(ch - 'a' + 'A');
        const char *f = strchr(font_chars, ch);
        int gi = f && ch ? (int)(f - font_chars) : (int)(strchr(font_chars, '?') - font_chars);
        for (int r = 0; r < 7; r++)
            for (int b = 0; b < 5; b++)
                if (font[gi][r] & (0x10 >> b))
                    for (int dy = 0; dy < scale; dy++)
                        for (int dx = 0; dx < scale; dx++)
                            put(c, x + b * scale + dx, y + r * scale + dy, col);
    }
}

/* ---------------- DEFLATE, fixed Huffman ---------------- */

typedef struct {
    uint8_t *buf;
    size_t len, cap;
    uint32_t bits;
    int nbits;
} BitW;

static void bw_put(BitW *w, uint32_t v, int n) {
    w->bits |= v << w->nbits;
    w->nbits += n;
    while (w->nbits >= 8) {
        if (w->len < w->cap) w->buf[w->len] = (uint8_t)w->bits;
        w->len++;
        w->bits >>= 8;
        w->nbits -= 8;
    }
}

static uint32_t rev(uint32_t code, int n) {
    uint32_t r = 0;
    for (int i = 0; i < n; i++) r |= ((code >> i) & 1u) << (n - 1 - i);
    return r;
}

static void put_sym(BitW *w, int sym) {
    if (sym < 144) bw_put(w, rev((uint32_t)(0x30 + sym), 8), 8);
    else if (sym < 256) bw_put(w, rev((uint32_t)(0x190 + sym - 144), 9), 9);
    else if (sym < 280) bw_put(w, rev((uint32_t)(sym - 256), 7), 7);
    else bw_put(w, rev((uint32_t)(0xC0 + sym - 280), 8), 8);
}

static const int len_base[29] = {3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27,
                                 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
static const int len_extra[29] = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2,
                                  2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
static const int dist_base[30] = {1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129,
                                  193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
                                  6145, 8193, 12289, 16385, 24577};
static const int dist_extra[30] = {0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6,
                                   6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13};

static void put_match(BitW *w, int len, int dist) {
    int li = 28;
    while (len_base[li] > len) li--;
    put_sym(w, 257 + li);
    if (len_extra[li]) bw_put(w, (uint32_t)(len - len_base[li]), len_extra[li]);
    int di = 29;
    while (dist_base[di] > dist) di--;
    bw_put(w, rev((uint32_t)di, 5), 5);
    if (dist_extra[di]) bw_put(w, (uint32_t)(dist - dist_base[di]), dist_extra[di]);
}

static size_t match_len(const uint8_t *in, size_t n, size_t p, size_t d) {
    if (d == 0 || d > p || d > 32768) return 0;
    size_t L = 0;
    while (L < 258 && p + L < n && in[p + L] == in[p + L - d]) L++;
    return L;
}

/* Returns the zlib stream length (0 on failure); *out is malloc'd. */
size_t deflate_fixed(const uint8_t *in, size_t n, size_t window_hint, uint8_t **out) {
    BitW w = {0};
    w.cap = n + n / 8 + 64;
    w.buf = malloc(w.cap);
    if (!w.buf) return 0;
    w.buf[0] = 0x78;
    w.buf[1] = 0x01;
    w.len = 2;
    bw_put(&w, 1, 1); /* BFINAL */
    bw_put(&w, 1, 2); /* BTYPE = fixed Huffman */
    size_t p = 0;
    while (p < n) {
        size_t l1 = match_len(in, n, p, 1), l2 = match_len(in, n, p, window_hint);
        if (l1 >= 3 && l1 >= l2) {
            put_match(&w, (int)l1, 1);
            p += l1;
        } else if (l2 >= 3) {
            put_match(&w, (int)l2, (int)window_hint);
            p += l2;
        } else {
            put_sym(&w, in[p++]);
        }
    }
    put_sym(&w, 256);
    if (w.nbits) bw_put(&w, 0, 8 - w.nbits);
    uint32_t a = 1, b = 0;
    for (size_t i = 0; i < n; i++) {
        a = (a + in[i]) % 65521u;
        b = (b + a) % 65521u;
    }
    uint32_t ad = (b << 16) | a;
    for (int k = 3; k >= 0; k--) bw_put(&w, (ad >> (8 * k)) & 0xFF, 8);
    if (w.len > w.cap) {
        free(w.buf);
        return 0;
    }
    *out = w.buf;
    return w.len;
}

uint32_t crc32_buf(uint32_t crc, const uint8_t *b, size_t n) {
    static uint32_t table[256];
    static int ready = 0;
    if (!ready) {
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            table[i] = c;
        }
        ready = 1;
    }
    crc = ~crc;
    for (size_t i = 0; i < n; i++) crc = table[(crc ^ b[i]) & 0xFF] ^ (crc >> 8);
    return ~crc;
}

static int write_all(int fd, const uint8_t *b, size_t n) {
    while (n) {
        ssize_t r = write(fd, b, n);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return -1;
        b += r;
        n -= (size_t)r;
    }
    return 0;
}

static int chunk(int fd, const char *type, const uint8_t *data, size_t n) {
    uint8_t hdr[8] = {(uint8_t)(n >> 24), (uint8_t)(n >> 16), (uint8_t)(n >> 8), (uint8_t)n,
                      (uint8_t)type[0], (uint8_t)type[1], (uint8_t)type[2], (uint8_t)type[3]};
    uint32_t crc = crc32_buf(0, hdr + 4, 4);
    crc = crc32_buf(crc, data, n);
    uint8_t c4[4] = {(uint8_t)(crc >> 24), (uint8_t)(crc >> 16), (uint8_t)(crc >> 8), (uint8_t)crc};
    return write_all(fd, hdr, 8) || (n && write_all(fd, data, n)) || write_all(fd, c4, 4);
}

int png_write(const Canvas *c, const uint8_t (*pal)[3], int npal, const char *path,
              char *err, size_t errlen) {
    size_t pl = strlen(path);
    if (pl < 5 || strcmp(path + pl - 4, ".png") != 0) {
        snprintf(err, errlen, "map file name must end in .png");
        return -1;
    }
    if (npal < 1 || npal > 256) return -1;
    size_t stride = (size_t)c->w + 1;
    size_t rawn = stride * (size_t)c->h;
    uint8_t *raw = calloc(rawn, 1);
    if (!raw) return -1;
    for (int y = 0; y < c->h; y++) {
        raw[(size_t)y * stride] = 0;
        memcpy(raw + (size_t)y * stride + 1, c->px + (size_t)y * (size_t)c->w, (size_t)c->w);
    }
    uint8_t *z = NULL;
    size_t zn = deflate_fixed(raw, rawn, stride, &z);
    free(raw);
    if (!zn) {
        snprintf(err, errlen, "compression failed");
        return -1;
    }
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0644);
    if (fd < 0) {
        snprintf(err, errlen, "cannot write %s: %s", path, strerror(errno));
        free(z);
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        snprintf(err, errlen, "%s is not a regular file", path);
        close(fd);
        free(z);
        return -1;
    }
    static const uint8_t sig[8] = {137, 80, 78, 71, 13, 10, 26, 10};
    uint8_t ihdr[13] = {(uint8_t)(c->w >> 24), (uint8_t)(c->w >> 16), (uint8_t)(c->w >> 8),
                        (uint8_t)c->w, (uint8_t)(c->h >> 24), (uint8_t)(c->h >> 16),
                        (uint8_t)(c->h >> 8), (uint8_t)c->h, 8, 3, 0, 0, 0};
    int rc = write_all(fd, sig, 8) || chunk(fd, "IHDR", ihdr, 13) ||
             chunk(fd, "PLTE", &pal[0][0], (size_t)npal * 3) || chunk(fd, "IDAT", z, zn) ||
             chunk(fd, "IEND", NULL, 0);
    free(z);
    if (close(fd) || rc) {
        snprintf(err, errlen, "write to %s failed", path);
        return -1;
    }
    return 0;
}

/* ---------------- the tracksite map ---------------- */

enum { COL_BG, COL_GRID, COL_TEXT, COL_LONE, COL_TRACK0 };
#define NTRACKCOL 10
static const uint8_t palette[COL_TRACK0 + NTRACKCOL][3] = {
    {248, 244, 235}, {225, 218, 202}, {38, 38, 42}, {150, 146, 140},
    {0, 114, 178}, {213, 94, 0}, {0, 158, 115}, {204, 121, 167}, {86, 180, 233},
    {181, 140, 0}, {120, 72, 160}, {200, 40, 60}, {60, 120, 60}, {110, 90, 70},
};

int render_site(const Site *s, const Result *r, const Graph *g, const char *path,
                const char *group, char *err, size_t errlen) {
    int n = s->n;
    double x0 = INFINITY, x1 = -INFINITY, y0 = INFINITY, y1 = -INFINITY;
    for (int i = 0; i < n; i++) {
        x0 = fmin(x0, s->p[i].x - s->p[i].len);
        x1 = fmax(x1, s->p[i].x + s->p[i].len);
        y0 = fmin(y0, s->p[i].y - s->p[i].len);
        y1 = fmax(y1, s->p[i].y + s->p[i].len);
    }
    double W = fmax(x1 - x0, 0.5), H = fmax(y1 - y0, 0.5);
    double scale = fmin(fmin(900.0 / W, 700.0 / H), 400.0);
    Track *tr = malloc((size_t)n * sizeof(Track));
    if (!tr) return -1;
    int nt = tracks_sorted(n, r->map.succ, r->map.pred, tr, n);
    int nlong = 0;
    for (int t = 0; t < nt; t++) nlong += tr[t].m >= 2;
    int legend_rows = nlong < 16 ? nlong : 16;
    const int margin = 50, top = 60;
    int w = (int)(W * scale) + 2 * margin, h = (int)(H * scale) + top + margin + 24 * legend_rows + 20;
    if (w < 520) w = 520;
    Canvas c;
    if (canvas_init(&c, w, h, COL_BG)) {
        free(tr);
        snprintf(err, errlen, "map too large");
        return -1;
    }
#define SX(x) (margin + ((x) - x0) * scale)
#define SY(y) (top + (y1 - (y)) * scale)
    /* metre grid */
    double step = 1.0;
    while (W / step > 16) step *= 2;
    while (W / step < 4 && step > 0.25) step /= 2;
    for (int k = (int)ceil(x0 / step); k * step <= x1; k++)
        draw_line(&c, SX(k * step), SY(y1), SX(k * step), SY(y0), 1, COL_GRID, 0);
    for (int k = (int)ceil(y0 / step); k * step <= y1; k++)
        draw_line(&c, SX(x0), SY(k * step), SX(x1), SY(k * step), 1, COL_GRID, 0);
    char buf[128];
    int nlone = nt - nlong;
    snprintf(buf, sizeof buf, "UNTRAMPLE  %d PRINTS  %d TRACKWAYS  %d LONE", n, nlong, nlone);
    draw_text(&c, margin, 18, buf, 2, COL_TEXT);
    /* links */
    int label = 0;
    for (int t = 0; t < nt; t++) {
        if (tr[t].m < 2) continue;
        uint8_t col = (uint8_t)(COL_TRACK0 + label % NTRACKCOL);
        for (int k = 0; k + 1 < tr[t].m; k++) {
            int i = tr[t].idx[k], j = tr[t].idx[k + 1];
            double conf = link_confidence(g, r, i);
            double th = conf >= 0.9 ? 3.0 : conf >= 0.6 ? 2.0 : 1.2;
            draw_line(&c, SX(s->p[i].x), SY(s->p[i].y), SX(s->p[j].x), SY(s->p[j].y), th, col,
                      conf < 0.6);
        }
        label++;
    }
    /* prints */
    label = 0;
    for (int t = 0; t < nt; t++) {
        uint8_t col = (uint8_t)(tr[t].m >= 2 ? COL_TRACK0 + label % NTRACKCOL : COL_LONE);
        for (int k = 0; k < tr[t].m; k++) {
            const Print *p = &s->p[tr[t].idx[k]];
            double a = 0.5 * p->len * scale;
            double b = 0.5 * (p->width > 0 ? p->width : 0.7 * p->len) * scale;
            if (!p->has_heading) b = a = 0.4 * p->len * scale;
            draw_ellipse(&c, SX(p->x), SY(p->y), fmax(a, 2), fmax(b, 2), p->heading, col);
        }
        if (tr[t].m >= 2) {
            const Print *p = &s->p[tr[t].idx[0]];
            char lab[16];
            if (label < 26) snprintf(lab, sizeof lab, "%c", 'A' + label);
            else snprintf(lab, sizeof lab, "%d", label + 1);
            draw_text(&c, (int)(SX(p->x) + 0.6 * p->len * scale), (int)(SY(p->y) - 8), lab, 2,
                      COL_TEXT);
            label++;
        }
    }
    /* scale bar and north */
    int by = (int)(top + H * scale) + 18;
    draw_line(&c, margin, by, margin + step * scale, by, 3, COL_TEXT, 0);
    snprintf(buf, sizeof buf, "%g M", step);
    draw_text(&c, margin + (int)(step * scale) + 8, by - 7, buf, 2, COL_TEXT);
    draw_text(&c, w - margin - 10, by - 7, "N", 2, COL_TEXT);
    draw_line(&c, w - margin - 22, by + 8, w - margin - 22, by - 8, 2, COL_TEXT, 0);
    draw_line(&c, w - margin - 22, by - 8, w - margin - 27, by - 2, 2, COL_TEXT, 0);
    draw_line(&c, w - margin - 22, by - 8, w - margin - 17, by - 2, 2, COL_TEXT, 0);
    /* legend */
    const Group *gr = group_find(group ? group : "generic");
    label = 0;
    int row = 0;
    for (int t = 0; t < nt && row < legend_rows; t++) {
        if (tr[t].m < 2) continue;
        uint8_t col = (uint8_t)(COL_TRACK0 + label % NTRACKCOL);
        Speed S = track_speed(s, r, &tr[t], gr, 0.02, 7);
        int ly = by + 22 + 24 * row;
        draw_ellipse(&c, margin + 8, ly + 6, 7, 5, 0, col);
        if (isfinite(S.v_med)) {
            const char *gait = S.p_run > S.p_walk && S.p_run > S.p_trot ? "RUN"
                             : S.p_trot > S.p_walk ? "TROT" : "WALK";
            snprintf(buf, sizeof buf, "%c  %d PRINTS  %.1f M/S (%.1f-%.1f)  %s",
                     label < 26 ? 'A' + label : '#', tr[t].m, S.v_med, S.v_lo, S.v_hi, gait);
        } else {
            snprintf(buf, sizeof buf, "%c  %d PRINTS", label < 26 ? 'A' + label : '#', tr[t].m);
        }
        draw_text(&c, margin + 24, ly, buf, 2, COL_TEXT);
        label++;
        row++;
    }
#undef SX
#undef SY
    free(tr);
    int rc = png_write(&c, palette, COL_TRACK0 + NTRACKCOL, path, err, errlen);
    canvas_free(&c);
    return rc;
}
