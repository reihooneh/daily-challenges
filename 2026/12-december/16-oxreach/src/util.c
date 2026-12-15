/* Errors, random numbers and the two distribution functions the rest needs. */
#include "oxreach.h"

#include <math.h>
#include <stdarg.h>
#include <stdlib.h>

const char *const therapy_name[TH_COUNT] = {"nasal", "mask", "vent", "cpap", "hfno"};
const char *const therapy_title[TH_COUNT] = {"nasal oxygen", "face mask", "ventilator", "CPAP",
                                              "high-flow"};

bool fail(Err *e, int line, const char *fmt, ...)
{
    if (e) {
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(e->msg, sizeof e->msg, fmt, ap); /* NOLINT(clang-analyzer-valist*) */
        va_end(ap);
        e->line = line;
    }
    return false;
}

void *xcalloc(size_t n, size_t size)
{
    void *p = calloc(n ? n : 1, size ? size : 1);
    if (!p) {
        fputs("oxreach: out of memory\n", stderr);
        exit(3);
    }
    return p;
}

/* xoshiro256** seeded through splitmix64 (Blackman and Vigna, 2018). */
static uint64_t rotl(uint64_t x, int k)
{
    return (x << k) | (x >> (64 - k));
}

void rng_seed(Rng *r, uint64_t seed)
{
    for (int i = 0; i < 4; i++) {
        seed += 0x9e3779b97f4a7c15ULL;
        uint64_t z = seed;
        z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
        z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
        r->s[i] = z ^ (z >> 31);
    }
}

static uint64_t rng_next(Rng *r)
{
    uint64_t *s = r->s;
    uint64_t out = rotl(s[1] * 5, 7) * 9;
    uint64_t t = s[1] << 17;
    s[2] ^= s[0];
    s[3] ^= s[1];
    s[1] ^= s[2];
    s[0] ^= s[3];
    s[2] ^= t;
    s[3] = rotl(s[3], 45);
    return out;
}

double rng_uniform(Rng *r)
{
    return ((double)(rng_next(r) >> 12) + 0.5) * 0x1.0p-52;
}

double rng_normal(Rng *r)
{
    return sqrt(-2.0 * log(rng_uniform(r))) * cos(2.0 * M_PI * rng_uniform(r));
}

int rng_below(Rng *r, int n)
{
    return (int)(rng_uniform(r) * n);
}

double normal_cdf(double z)
{
    return 0.5 * erfc(-z / M_SQRT2);
}

/* Regularised upper incomplete gamma Q(k/2, x/2): series below the mode,
 * Lentz's continued fraction above it. */
double chi2_sf(double x, double k)
{
    double a = 0.5 * k;
    double t = 0.5 * x;
    if (k <= 0.0 || t <= 0.0)
        return 1.0;
    double front = exp(-t + a * log(t) - lgamma(a));
    if (t < a + 1.0) {
        double term = 1.0 / a;
        double sum = term;
        for (int i = 1; i < 1000 && term > sum * 1e-16; i++) {
            term *= t / (a + i);
            sum += term;
        }
        return 1.0 - front * sum;
    }
    double b = t + 1.0 - a;
    double c = 1e300;
    double d = 1.0 / b;
    double h = d;
    for (int i = 1; i < 1000; i++) {
        double an = -i * (i - a);
        b += 2.0;
        d = an * d + b;
        d = fabs(d) < 1e-300 ? 1e300 : 1.0 / d;
        c = b + an / c;
        if (fabs(c) < 1e-300)
            c = 1e-300;
        double step = d * c;
        h *= step;
        if (fabs(step - 1.0) < 1e-15)
            break;
    }
    return front * h;
}
