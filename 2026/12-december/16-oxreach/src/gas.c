/* Isothermal compressible flow in one pipe.
 *
 * For steady isothermal flow of an ideal gas the pressure drop is linear in the
 * square of the absolute pressure:
 *
 *   p1^2 - p2^2 = (f L / D) (mdot / A)^2 R T
 *               = L R T mu^2 / D^3 * (f Re^2)          since mdot = pi D mu Re / 4
 *
 * so a pipe is one constant times phi(Re) = f Re^2. Height enters exactly by
 * working with psi = p^2 exp(2 g z / (R T)), which is constant in still gas.
 *
 * phi is the larger of the laminar line 64 Re and Haaland's turbulent curve.
 * Both are increasing and convex, so their maximum is too. That gives a unique
 * network solution and makes "pressure stays above the limit" a convex region
 * on a tree, which is what the surge optimiser relies on. The price is a
 * slightly pessimistic drop for Re between about 1200 and 4000.
 */
#include "oxreach.h"

#include <math.h>

const Gas gas_oxygen = {259.84, 2.04e-5, 1.3302};
const Gas gas_air = {287.05, 1.82e-5, 1.2041};

#define GRAVITY 9.80665

double height_factor(const Gas *g, double z)
{
    return exp(2.0 * GRAVITY * z / (g->molar_gas_const * GAS_TEMP_K));
}

double ambient_kpa(double z)
{
    return ATM_KPA * exp(-GRAVITY * z / (gas_air.molar_gas_const * GAS_TEMP_K));
}

/* Haaland (1983): 1/sqrt(f) = -1.8 log10[(e/3.7D)^1.11 + 6.9/Re]. */
static double phi_turbulent(double rel_rough, double re, double *dphi)
{
    double rough = pow(rel_rough / 3.7, 1.11);
    double arg = rough + 6.9 / re;
    double s = -1.8 * log10(arg);
    double ds = 1.8 / M_LN10 * (6.9 / (re * re)) / arg;
    double phi = re * re / (s * s);
    if (dphi)
        *dphi = 2.0 * re / (s * s) - 2.0 * re * re * ds / (s * s * s);
    return phi;
}

double phi_of_re(const PipeLaw *l, double re, double *dphi)
{
    if (re <= l->re_switch) {
        if (dphi)
            *dphi = 64.0;
        return 64.0 * re;
    }
    return phi_turbulent(l->rel_rough, re, dphi);
}

PipeLaw pipe_law(const Gas *g, double bore_mm, double length_m, double rough_um, double z_from,
                 double z_to)
{
    PipeLaw l;
    double d = bore_mm * 1e-3;
    double a = 2.0 * GRAVITY / (g->molar_gas_const * GAS_TEMP_K);
    double dz = z_to - z_from;
    /* mean of exp(a z) along the pipe */
    double lift = fabs(a * dz) < 1e-9 ? height_factor(g, z_from)
                                      : height_factor(g, z_from) * expm1(a * dz) / (a * dz);
    l.c = lift * length_m * g->molar_gas_const * GAS_TEMP_K * g->viscosity * g->viscosity /
          (d * d * d) * 1e-6; /* Pa^2 to kPa^2 */
    l.re_per_q = 4.0 * g->normal_density / (60000.0 * M_PI * d * g->viscosity);
    l.rel_rough = rough_um * 1e-6 / d;
    double lo = 300.0;
    double hi = 4000.0;
    for (int i = 0; i < 60; i++) {
        double mid = 0.5 * (lo + hi);
        if (phi_turbulent(l.rel_rough, mid, NULL) > 64.0 * mid)
            hi = mid;
        else
            lo = mid;
    }
    l.re_switch = hi;
    return l;
}

double pipe_drop(const PipeLaw *l, double q, double *slope)
{
    double d;
    double phi = phi_of_re(l, fabs(q) * l->re_per_q, &d);
    if (slope)
        *slope = l->c * d * l->re_per_q;
    return copysign(l->c * phi, q);
}

double pipe_flow(const PipeLaw *l, double drop, double *slope)
{
    double target = fabs(drop) / l->c;
    double lam = 64.0 * l->re_switch;
    double re;
    double d = 64.0;
    if (target <= lam) {
        re = target / 64.0;
    } else {
        /* phi grows about like Re^1.78; Newton on log-log is nearly straight */
        re = l->re_switch * pow(target / lam, 1.0 / 1.78);
        for (int i = 0; i < 40; i++) {
            double phi = phi_turbulent(l->rel_rough, re, &d);
            double step = log(target / phi) * phi / (re * d);
            re *= exp(step);
            if (fabs(step) < 1e-13)
                break;
        }
        if (re < l->re_switch)
            re = l->re_switch;
        phi_turbulent(l->rel_rough, re, &d);
    }
    if (slope)
        *slope = 1.0 / (l->c * d * l->re_per_q);
    return copysign(re / l->re_per_q, drop);
}
