/* An ambient vaporiser icing up.
 *
 * Liquid oxygen is boiled by nothing but the air around a bank of finned tubes.
 * The fins are far below freezing, so moisture in the air settles on them as
 * frost, which insulates the metal and closes the gaps the air falls through.
 * Run one bank too hard for too long and it passes cold gas, then liquid.
 *
 * The bank is cut into segments along the flow. In each, the frost surface
 * temperature balances heat arriving from the air (convection plus the latent
 * heat of the frost) with heat conducted to the oxygen:
 *
 *   h b (Ta - Ts) + h_m b L (rho_air - rho_sat(Ts)) = (Ts - Tf) / (1/h_in + d/k)
 *
 * where d is frost thickness and b = 1 - d/(gap/2) is the blockage. New frost has
 * the density of Hayashi et al. (1977), conductivity follows Yonko and Sepsy
 * (1967), and h_m comes from the Lewis relation. Coefficients are typical values,
 * not a maker's data sheet: see HOW-IT-WORKS for what that means for accuracy.
 */
#include "oxreach.h"

#include <math.h>

#define T_BOIL 122.0      /* K, oxygen near 12 bar absolute */
#define H_BOIL 220.0e3    /* J/kg, warm the cold liquid and boil it */
#define CP_GAS 950.0      /* J/(kg K), oxygen gas near 10 bar */
#define H_AIR 9.0         /* W/(m2 K), natural convection plus radiation on fins */
#define H_IN 60.0         /* W/(m2 K), inner side referred to the finned area */
#define L_SUB 2.834e6     /* J/kg, vapour to ice */
#define R_VAPOUR 461.5
#define GAS_PER_LITRE 857.0 /* normal litres of gas (20 C) in one litre of liquid */

/* Saturation vapour density over ice (Murphy and Koop, 2005) or water (Magnus). */
static double saturated(double t)
{
    double p = t < 273.15 ? exp(9.550426 - 5723.265 / t + 3.53068 * log(t) - 0.00728332 * t)
                          : 611.2 * exp(17.62 * (t - 273.15) / (t - 30.03));
    return p / (R_VAPOUR * t);
}

typedef struct {
    double flux;  /* W/m2 into the oxygen */
    double frost; /* kg/(m2 s) settling */
    double surface;
} Local;

static Local segment(double ta, double rho_air, double tf, double frost_m, double k, double block)
{
    double r = 1.0 / H_IN + frost_m / k;
    double h = H_AIR * block;
    double hm = h / (1.2 * 1006.0 * 0.90); /* Lewis number^(2/3) = 0.90 */
    double lo = tf;
    double hi = ta;
    double ts = lo;
    double f_lo = 1.0;
    double f_hi = -1.0;
    for (int i = 0; i < 60; i++) {
        /* Illinois false position, with a bisection every fourth step */
        ts = i % 4 == 3 || i == 0 ? 0.5 * (lo + hi) : (lo * f_hi - hi * f_lo) / (f_hi - f_lo);
        double wet = rho_air - saturated(ts);
        double f = h * (ta - ts) + hm * L_SUB * fmax(wet, 0.0) - (ts - tf) / r;
        if (f > 0.0) {
            lo = ts;
            f_lo = f;
        } else {
            hi = ts;
            f_hi = f;
        }
        if (fabs(f) < 1e-7 || hi - lo < 1e-10)
            break;
    }
    Local out = {(ts - tf) / r, hm * fmax(rho_air - saturated(ts), 0.0), ts};
    return out;
}

/* Carries the oxygen through one segment. The overall coefficient is frozen over
 * the segment, so with no frost this reproduces the textbook exponential. */
static double advance(double enthalpy, double ta, double u, double area, double mdot)
{
    double need = H_BOIL - enthalpy;
    if (need > 0.0) {
        double full = u * (ta - T_BOIL) * area / mdot;
        if (full <= need)
            return enthalpy + full;
        area *= 1.0 - need / full;
        enthalpy = H_BOIL;
    }
    double tf = T_BOIL + (enthalpy - H_BOIL) / CP_GAS;
    double out = ta - (ta - tf) * exp(-u * area / (mdot * CP_GAS));
    return H_BOIL + CP_GAS * (out - T_BOIL);
}

static double temperature(double enthalpy)
{
    return T_BOIL + fmax(enthalpy - H_BOIL, 0.0) / CP_GAS;
}

static double mass_flow(double flow)
{
    return flow / 60000.0 * gas_oxygen.normal_density;
}

void frost_march(const Source *s, double flow, double max_hours, int segments, double dt,
                 Frost *out)
{
    double thick[FROST_MAX_SEGMENTS] = {0};
    double mass[FROST_MAX_SEGMENTS] = {0};
    double ta = s->air_c + 273.15;
    double rho_air = s->rh / 100.0 * saturated(ta);
    double area = s->fin_area / segments;
    double mdot = mass_flow(flow);
    *out = (Frost){.hours = max_hours};
    long steps = (long)ceil(max_hours * 3600.0 / dt);
    for (long n = 0; n <= steps; n++) {
        double enthalpy = 0.0;
        for (int i = 0; i < segments; i++) {
            double rho = thick[i] > 0.0 ? mass[i] / thick[i] : 100.0;
            double k = 0.02422 + 7.214e-4 * rho + 1.1797e-6 * rho * rho;
            double block = fmax(1.0 - thick[i] / (0.5e-3 * s->gap_mm), 0.02);
            double tf = temperature(enthalpy);
            Local l = segment(ta, rho_air, tf, thick[i], k, block);
            double u = ta - tf > 1e-6 ? l.flux / (ta - tf) : 0.0;
            enthalpy = advance(enthalpy, ta, u, area, mdot);
            double ts_c = fmin(fmax(l.surface - 273.15, -25.0), 0.0);
            double fresh = fmin(fmax(650.0 * exp(0.227 * ts_c), 100.0), 500.0);
            if (block > 0.02) {
                mass[i] += l.frost * dt;
                thick[i] += l.frost * dt / fresh;
            }
        }
        double outlet = temperature(enthalpy) - 273.15;
        if (n == 0)
            out->outlet_c_start = outlet;
        if (outlet < FROST_TRIP_C) {
            out->reached = true;
            out->hours = (double)n * dt / 3600.0;
            break;
        }
    }
    for (int i = 0; i < segments; i++)
        out->frost_mm += thick[i] * 1000.0 / segments;
}

void frost_run(const Source *s, double flow, double max_hours, Frost *out)
{
    frost_march(s, flow, max_hours, 100, 120.0, out);
}

double frost_dry_outlet_c(const Source *s, double flow)
{
    Source dry = *s;
    dry.rh = 0.0;
    Frost f;
    frost_run(&dry, flow, 0.0, &f);
    return f.outlet_c_start;
}

double frost_capacity(const Source *s, double hours)
{
    double lo = 0.0;
    double hi = s->capacity;
    Frost f;
    frost_run(s, hi, hours, &f);
    if (!f.reached)
        return hi;
    while (hi - lo > 0.002 * s->capacity) {
        double mid = 0.5 * (lo + hi);
        frost_run(s, mid, hours, &f);
        if (f.reached)
            hi = mid;
        else
            lo = mid;
    }
    return lo;
}

double tank_hours(const Source *s, double flow, double down_to)
{
    if (flow <= 0.0)
        return INFINITY;
    return fmax(s->level - down_to, 0.0) * s->tank_l * GAS_PER_LITRE / flow / 60.0;
}
