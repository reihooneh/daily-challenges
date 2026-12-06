#include "model.hpp"

#include <algorithm>
#include <cmath>

namespace wc {

namespace {
constexpr double kGas = 8.314462618;  // J/mol/K
constexpr double kT20 = 293.15;

double pos(double v) { return v > 0.0 ? v : 0.0; }
}  // namespace

// ---------------------------------------------------------------- conversions
double sg_from_plato(double p) { return 1.0 + p / (258.6 - (p / 258.2) * 227.1); }

double plato_from_sg(double sg) {
    // ASBC cubic.
    return -616.868 + 1111.14 * sg - 630.272 * sg * sg + 135.997 * sg * sg * sg;
}

double real_extract(double oe, double ae) { return 0.1808 * oe + 0.8192 * ae; }
double apparent_extract(double oe, double re) { return (re - 0.1808 * oe) / 0.8192; }

double abv_from_gravities(double og, double app_sg) {
    const double oe = plato_from_sg(og);
    const double ae = plato_from_sg(app_sg);
    const double re = real_extract(oe, ae);
    const double abw = (oe - re) / (2.0665 - 0.010665 * oe);
    return std::max(0.0, abw * app_sg / 0.794);
}

double fg_from_refractometer(double bi, double bf, double wcf) {
    const double i = bi / wcf, f = bf / wcf;
    return 1.0 - 0.0044993 * i + 0.011774 * f + 0.00027581 * i * i - 0.0012717 * f * f -
           0.0000072800 * i * i * i + 0.000063293 * f * f * f;
}

// ------------------------------------------------------------------- kinetics
double arrhenius(double k20, double ea, double temp_c) {
    const double tk = std::clamp(temp_c, -20.0, 80.0) + 273.15;
    return k20 * std::exp(ea / kGas * (1.0 / kT20 - 1.0 / tk));
}

namespace {
struct Rates {
    double lag, grow, uptake, settle;
};
Rates rates(const Vec& x, double t, const Kinetics& k) {
    const double vig = std::exp(std::clamp(x[LTH], -3.0, 3.0));
    const double s = pos(x[S]), e = pos(x[E]);
    const double biomass = pos(x[XL]) + pos(x[XA]) + pos(x[XS]);
    Rates r{};
    r.lag = vig * arrhenius(k.mu_lag, k.ea_lag, t);
    r.grow = vig * arrhenius(k.mu_grow, k.ea_grow, t) * s / (k.kx_sugar + s) *
             pos(1.0 - biomass / k.x_max);
    r.uptake = vig * arrhenius(k.q_sugar, k.ea_sugar, t) * s / (k.ks_sugar + s) /
               (1.0 + e / k.ki_ethanol);
    r.settle = arrhenius(k.k_settle, k.ea_settle, t) * k.kf_settle / (k.kf_settle + s);
    return r;
}
}  // namespace

double sugar_rate(const Vec& x, double t, const Kinetics& k) {
    return rates(x, t, k).uptake * (pos(x[XA]) + k.settled_activity * pos(x[XS]));
}

Vec derivative(const Vec& x, double t, const Kinetics& k) {
    const Rates r = rates(x, t, k);
    const double xl = pos(x[XL]), xa = pos(x[XA]), xs = pos(x[XS]);
    const double uptake = r.uptake * (xa + k.settled_activity * xs);
    const double growth = r.grow * xa;
    const double conv = arrhenius(k.k_conv, k.ea_conv, t) * pos(x[AL]);
    const double red = arrhenius(k.k_red, k.ea_red, t) * pos(x[D]) * (xa + k.settled_activity * xs);
    const double ester_yield = k.y_ester20 * std::exp(k.ester_temp_slope * (t - 20.0));

    Vec d(NSTATE, 0.0);
    d[XL] = -r.lag * xl;
    d[XA] = r.lag * xl + growth - r.settle * xa;
    d[XS] = r.settle * xa;
    d[S] = -uptake;
    d[E] = k.yield_ethanol * uptake;
    d[AL] = k.y_acetolactate * growth - conv;
    d[D] = conv - red;
    d[ES] = ester_yield * uptake;
    return d;  // U, LTH and BIAS are constant
}

namespace {
void clip(Vec& x) {
    for (std::size_t i = 0; i < kPhysical; ++i) x[i] = pos(x[i]);
}
}  // namespace

Vec integrate(Vec x, const TempFn& temp, double t0, double t1, const Kinetics& k, double h) {
    if (!(t1 > t0)) return x;
    const int n = std::max(1, static_cast<int>(std::ceil((t1 - t0) / h - 1e-9)));
    const double dt = (t1 - t0) / n;
    Vec tmp(NSTATE);
    for (int s = 0; s < n; ++s) {
        const double t = t0 + s * dt;
        const double ta = temp(t), tm = temp(t + 0.5 * dt), tb = temp(t + dt);
        const Vec k1 = derivative(x, ta, k);
        for (std::size_t i = 0; i < NSTATE; ++i) tmp[i] = x[i] + 0.5 * dt * k1[i];
        const Vec k2 = derivative(tmp, tm, k);
        for (std::size_t i = 0; i < NSTATE; ++i) tmp[i] = x[i] + 0.5 * dt * k2[i];
        const Vec k3 = derivative(tmp, tm, k);
        for (std::size_t i = 0; i < NSTATE; ++i) tmp[i] = x[i] + dt * k3[i];
        const Vec k4 = derivative(tmp, tb, k);
        for (std::size_t i = 0; i < NSTATE; ++i)
            x[i] += dt / 6.0 * (k1[i] + 2.0 * k2[i] + 2.0 * k3[i] + k4[i]);
        clip(x);
    }
    return x;
}

double apparent_sg(const Vec& x, double og) {
    const double oe = plato_from_sg(og);
    const double extract_gpl = pos(x[S]) + pos(x[U]);
    // g/L -> degrees Plato needs the density, which depends on Plato: two fixed-point passes.
    double re = extract_gpl / 10.0;
    for (int i = 0; i < 3; ++i) re = extract_gpl / (10.0 * sg_from_plato(re));
    return sg_from_plato(apparent_extract(oe, re));
}

double total_vdk(const Vec& x) { return pos(x[AL]) + pos(x[D]); }

namespace {
// Unfermentable extract (g/L) that leaves the given apparent attenuation.
double dextrins_for(double og, double att) {
    const double oe = plato_from_sg(og);
    const double ae = oe * (1.0 - att);
    const double re = real_extract(oe, ae);
    return re * 10.0 * sg_from_plato(re);
}
}  // namespace

Vec initial_state(const Recipe& r) {
    const double oe = plato_from_sg(r.og);
    const double extract = oe * 10.0 * r.og;
    const double u = dextrins_for(r.og, r.attenuation);
    Vec x(NSTATE, 0.0);
    x[XL] = r.pitch_gpl;
    x[S] = std::max(0.0, extract - u);
    x[U] = u;
    return x;
}

Mat initial_covariance(const Recipe& r) {
    const double du = std::fabs(dextrins_for(r.og, r.attenuation + r.attenuation_sd) -
                                dextrins_for(r.og, r.attenuation - r.attenuation_sd)) / 2.0;
    Mat p(NSTATE, NSTATE);
    p(XL, XL) = std::pow(0.3 * r.pitch_gpl, 2);
    p(XA, XA) = 1e-4;
    p(XS, XS) = 1e-6;
    // Extract is known from the OG; the split between sugar and dextrins is not.
    p(S, S) = du * du + 1.0;
    p(U, U) = du * du;
    p(S, U) = p(U, S) = -du * du;
    p(E, E) = 1e-4;
    p(AL, AL) = 1e-4;
    p(D, D) = 1e-4;
    p(ES, ES) = 1e-2;
    p(LTH, LTH) = 0.35 * 0.35;
    p(BIAS, BIAS) = 0.002 * 0.002;
    return p;
}

Trajectory simulate(const Vec& x0, const TempFn& temp, double t0, double t1, const Kinetics& k,
                    double sample_h, double step_h, const std::function<bool(const Vec&)>& stop) {
    Trajectory tr;
    Vec x = x0;
    double t = t0;
    tr.t.push_back(t);
    tr.x.push_back(x);
    while (t < t1 - 1e-9) {
        const double tn = std::min(t1, t + sample_h);
        x = integrate(x, temp, t, tn, k, step_h);
        t = tn;
        tr.t.push_back(t);
        tr.x.push_back(x);
        if (stop && stop(x)) break;
    }
    return tr;
}

Readiness readiness(const Trajectory& tr, const Recipe& r) {
    Readiness out;
    auto cond_time = [&](std::size_t i, auto value, double limit) {
        // linear interpolation of the crossing between samples i-1 and i
        const double a = value(tr.x[i - 1]), b = value(tr.x[i]);
        if (a <= limit || a == b) return tr.t[i];
        const double f = std::clamp((a - limit) / (a - b), 0.0, 1.0);
        return tr.t[i - 1] + f * (tr.t[i] - tr.t[i - 1]);
    };
    auto sugar = [](const Vec& x) { return x[S]; };
    auto vdk = [](const Vec& x) { return total_vdk(x); };
    for (std::size_t i = 1; i < tr.t.size(); ++i) {
        const Vec& x = tr.x[i];
        if (out.t_done < 0 && x[S] <= r.sugar_done) out.t_done = cond_time(i, sugar, r.sugar_done);
        if (out.t_done >= 0 && total_vdk(x) <= r.vdk_max) {
            const double tv = cond_time(i, vdk, r.vdk_max);
            out.t_ready = std::max(out.t_done, tv);
            out.ester = x[ES];
            out.fg = apparent_sg(x, r.og);
            return out;
        }
    }
    out.ester = tr.x.back()[ES];
    out.fg = apparent_sg(tr.x.back(), r.og);
    return out;
}

}  // namespace wc
