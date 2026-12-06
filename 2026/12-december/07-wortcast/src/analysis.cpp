#include "analysis.hpp"

#include <algorithm>
#include <cmath>
#include <random>
#include <sstream>

namespace wc {

Vec process_noise_per_hour() {
    Vec q(NSTATE, 0.0);
    q[XL] = 1e-5;
    q[XA] = 1e-4;
    q[XS] = 1e-5;
    q[S] = 0.05;
    q[U] = 1e-4;
    q[E] = 0.01;
    q[AL] = 1e-4;
    q[D] = 1e-5;
    q[ES] = 0.01;
    q[LTH] = 1e-4;
    q[BIAS] = 1e-10;
    return q;
}

double apply_calibration(const std::array<double, 3>& c, double reading) {
    const double p = (reading - 1.0) * 1000.0;
    return 1.0 + (c[0] + c[1] * p + c[2] * p * p) / 1000.0;
}

Measurement to_measurement(const Reading& rd, const Recipe& r) {
    Measurement m;
    switch (rd.kind) {
        case ReadingKind::Tilt:
            m.z = apply_calibration(r.tilt_cal, rd.value);
            m.var = r.tilt_sd * r.tilt_sd;
            m.biased = true;
            break;
        case ReadingKind::Hydrometer:
            m.z = rd.value;
            m.var = r.hydrometer_sd * r.hydrometer_sd;
            break;
        case ReadingKind::Brix: {
            // Original Brix is what the refractometer read on the wort.
            const double brix0 = plato_from_sg(r.og) * 1.04;
            m.z = fg_from_refractometer(brix0, rd.value);
            m.var = r.brix_sd * r.brix_sd;
            break;
        }
    }
    return m;
}

TempFn reading_temperature(const std::vector<Reading>& log) {
    std::vector<double> t, v;
    for (const auto& rd : log) {
        if (!t.empty() && rd.hours == t.back()) {
            v.back() = rd.temp_c;
            continue;
        }
        t.push_back(rd.hours);
        v.push_back(rd.temp_c);
    }
    return [t, v](double h) {
        if (h <= t.front()) return v.front();
        if (h >= t.back()) return v.back();
        const auto it = std::upper_bound(t.begin(), t.end(), h);
        const std::size_t i = static_cast<std::size_t>(it - t.begin());
        const double f = (h - t[i - 1]) / (t[i] - t[i - 1]);
        return v[i - 1] + f * (v[i] - v[i - 1]);
    };
}

namespace {
void constrain(Vec& x) {
    for (std::size_t i = 0; i < kPhysical; ++i) x[i] = std::max(0.0, x[i]);
    x[LTH] = std::clamp(x[LTH], -3.0, 3.0);
}
}  // namespace

TrackResult track(const Recipe& r, const std::vector<Reading>& log, bool smooth, double gate) {
    const Unscented ut(NSTATE);
    const Vec qh = process_noise_per_hour();
    const TempFn temp = reading_temperature(log);
    Gaussian g{initial_state(r), initial_covariance(r)};
    double t = 0.0;
    TrackResult res;
    std::vector<SmootherStep> steps;
    std::vector<std::size_t> step_index;  // which smoother entry each reading maps to
    double nis_sum = 0.0;
    std::size_t nis_n = 0;

    auto sg_moments = [&](const Gaussian& gg, double& mean, double& sd) {
        const auto pts = ut.sigma_points(gg);
        mean = 0.0;
        double sq = 0.0;
        for (std::size_t s = 0; s < pts.size(); ++s) mean += ut.wm()[s] * apparent_sg(pts[s], r.og);
        for (std::size_t s = 0; s < pts.size(); ++s)
            sq += ut.wc()[s] * std::pow(apparent_sg(pts[s], r.og) - mean, 2);
        sd = std::sqrt(std::max(0.0, sq));
    };

    for (std::size_t i = 0; i < log.size(); ++i) {
        const Reading& rd = log[i];
        const double dt = rd.hours - t;
        if (dt > 0.0) {
            const double t0 = t, t1 = rd.hours;
            const Transition f = [&, t0, t1](const Vec& x) {
                Vec y = integrate(x, temp, t0, t1, r.k, 0.5);
                constrain(y);
                return y;
            };
            Vec qd = qh;
            for (double& v : qd) v *= dt;
            const PredictResult pr = ukf_predict(ut, g, f, Mat::diag(qd));
            if (smooth) steps.push_back({g, pr.pred, pr.cross});
            g = pr.pred;
            t = rd.hours;
        }
        const Measurement m = to_measurement(rd, r);
        const Observation h = [&, m](const Vec& x) {
            return apparent_sg(x, r.og) + (m.biased ? x[BIAS] : 0.0);
        };
        const UpdateResult up = ukf_update(ut, g, m.z, h, m.var, gate);
        if (up.rejected) {
            res.outliers.push_back({i + 1, rd.hours, rd.value, up.nis});
        } else {
            nis_sum += up.nis;
            ++nis_n;
        }
        g = up.post;
        constrain(g.m);
        double mean = 0, sd = 0;
        sg_moments(g, mean, sd);
        step_index.push_back(steps.size());
        res.t.push_back(t);
        res.sg_filt.push_back(mean);
        res.sg_filt_sd.push_back(sd);
        res.observed.push_back(m.z - (m.biased ? g.m[BIAS] : 0.0));
    }
    res.final_state = g;
    res.t_end = t;
    res.last_temp = log.back().temp_c;
    res.mean_nis = nis_n ? nis_sum / static_cast<double>(nis_n) : 0.0;

    if (smooth) {
        // sm[k] is the smoothed state at the instant of steps[k]; sm.back() is the end.
        const auto sm = urts_smooth(steps, g);
        for (std::size_t i = 0; i < res.t.size(); ++i) {
            const Gaussian& gg = sm[std::min(step_index[i], sm.size() - 1)];
            double mean = 0, sd = 0;
            sg_moments(gg, mean, sd);
            res.sg_smooth.push_back(mean);
            res.sg_smooth_sd.push_back(sd);
            res.vdk_smooth.push_back(total_vdk(gg.m));
            res.vigour_smooth.push_back(std::exp(gg.m[LTH]));
        }
    }
    return res;
}

Quantiles quantiles(std::vector<double> v) {
    Quantiles q;
    if (v.empty()) return q;
    std::sort(v.begin(), v.end());
    auto at = [&](double p) {
        const double pos = p * static_cast<double>(v.size() - 1);
        const std::size_t i = static_cast<std::size_t>(pos);
        const double f = pos - static_cast<double>(i);
        return i + 1 < v.size() ? v[i] * (1 - f) + v[i + 1] * f : v[i];
    };
    q.q05 = at(0.05);
    q.q25 = at(0.25);
    q.q50 = at(0.50);
    q.q75 = at(0.75);
    q.q95 = at(0.95);
    return q;
}

ForecastResult forecast(const Recipe& r, const Gaussian& now, double t_now, const TempFn& temp,
                        double horizon_h, std::size_t runs, std::uint64_t seed, double deadline_h) {
    ForecastResult out;
    out.runs = runs;
    const double t_end = t_now + horizon_h;
    std::mt19937_64 rng(seed);
    std::normal_distribution<double> nd(0.0, 1.0);
    const Mat L = cholesky(now.P);
    std::vector<std::vector<double>> sg_cols, vdk_cols;
    std::vector<double> done, ready, fg, abv, ester;
    std::size_t never = 0, by_deadline = 0;
    for (std::size_t k = 0; k < runs; ++k) {
        Vec e(NSTATE);
        for (double& v : e) v = nd(rng);
        Vec x = now.m;
        const Vec d = L * e;
        for (std::size_t i = 0; i < NSTATE; ++i) x[i] += d[i];
        constrain(x);
        const Trajectory tr = simulate(x, temp, t_now, t_end, r.k, 1.0, 0.5);
        if (sg_cols.empty()) {
            sg_cols.resize(tr.t.size());
            vdk_cols.resize(tr.t.size());
            out.t = tr.t;
        }
        for (std::size_t i = 0; i < tr.t.size() && i < sg_cols.size(); ++i) {
            sg_cols[i].push_back(apparent_sg(tr.x[i], r.og));
            vdk_cols[i].push_back(total_vdk(tr.x[i]));
        }
        Readiness rd = readiness(tr, r);
        if (x[S] <= r.sugar_done && rd.t_done >= 0) rd.t_done = std::min(rd.t_done, t_now);
        done.push_back((rd.t_done >= 0 ? rd.t_done : t_end) / 24.0);
        if (rd.t_ready < 0) ++never;
        ready.push_back((rd.t_ready >= 0 ? rd.t_ready : t_end) / 24.0);
        if (deadline_h >= 0 && rd.t_ready >= 0 && rd.t_ready <= deadline_h) ++by_deadline;
        fg.push_back(rd.fg);
        abv.push_back(abv_from_gravities(r.og, rd.fg));
        ester.push_back(rd.ester);
    }
    for (std::size_t i = 0; i < sg_cols.size(); ++i) {
        out.sg.push_back(quantiles(sg_cols[i]));
        out.vdk.push_back(quantiles(vdk_cols[i]));
    }
    out.days_done = quantiles(done);
    out.days_ready = quantiles(ready);
    out.fg = quantiles(fg);
    out.abv = quantiles(abv);
    out.ester = quantiles(ester);
    out.never_ready = runs ? static_cast<double>(never) / static_cast<double>(runs) : 0.0;
    if (deadline_h >= 0 && runs)
        out.p_ready_by_deadline = static_cast<double>(by_deadline) / static_cast<double>(runs);
    return out;
}

CalibrationFit calibrate(const std::vector<CalPoint>& pts) {
    CalibrationFit best;
    double best_press = 1e300;
    const std::size_t n = pts.size();
    for (int deg = 0; deg <= 2; ++deg) {
        const std::size_t m = static_cast<std::size_t>(deg) + 1;
        if (n < m + 2) {
            best.press_by_degree.push_back(-1.0);
            continue;
        }
        // Design matrix in gravity points (conditioning: values ~ 0..100).
        Mat X(n, m);
        Vec y(n);
        for (std::size_t i = 0; i < n; ++i) {
            const double p = (pts[i].reading - 1.0) * 1000.0;
            for (std::size_t j = 0; j < m; ++j) X(i, j) = std::pow(p, static_cast<double>(j));
            y[i] = (pts[i].truth - 1.0) * 1000.0;
        }
        const Mat Xt = transpose(X);
        Mat XtX = Xt * X;
        // Hat-matrix diagonal needs (X^T X)^-1; a tiny ridge guards duplicate readings.
        for (std::size_t j = 0; j < m; ++j) XtX(j, j) += 1e-9;
        Mat inv;
        try {
            inv = spd_inverse(XtX);
        } catch (const std::exception&) {
            best.press_by_degree.push_back(-1.0);
            continue;
        }
        const Vec beta = inv * (Xt * y);
        double sse = 0.0, press = 0.0;
        for (std::size_t i = 0; i < n; ++i) {
            double fit = 0.0, h = 0.0;
            for (std::size_t j = 0; j < m; ++j) fit += X(i, j) * beta[j];
            for (std::size_t a = 0; a < m; ++a)
                for (std::size_t b = 0; b < m; ++b) h += X(i, a) * inv(a, b) * X(i, b);
            const double e = y[i] - fit;
            sse += e * e;
            const double loo = e / std::max(1e-9, 1.0 - h);
            press += loo * loo;
        }
        best.press_by_degree.push_back(std::sqrt(press / static_cast<double>(n)));
        if (press < best_press * 0.97 || deg == 0) {  // prefer the simpler model on near-ties
            best_press = press;
            best.degree = deg;
            best.coef = {0.0, 0.0, 0.0};
            for (std::size_t j = 0; j < m; ++j) best.coef[j] = beta[j];
            if (deg == 0) best.coef[1] = 1.0, best.coef[0] = beta[0] - 0.0;
            best.rmse_points = std::sqrt(sse / static_cast<double>(n));
            best.loocv_points = std::sqrt(press / static_cast<double>(n));
        }
    }
    return best;
}

TempFn profile_function(const std::vector<ProfilePoint>& p) {
    std::vector<Reading> fake;
    fake.reserve(p.size());
    for (const auto& q : p) fake.push_back({q.hours, ReadingKind::Tilt, 1.0, q.beer_c});
    return reading_temperature(fake);
}

ChamberPlan chamber_plan(const Recipe& r, const Vec& x0, const TempFn& beer, double t0, double t1,
                         double step_h) {
    ChamberPlan out;
    const double mass_kg = r.volume_l * r.og;
    const double c_j_per_kg_k = 4000.0;
    Vec x = x0;
    if (!(step_h > 0.0)) step_h = 1.0;
    const auto steps = static_cast<long>(std::floor((t1 - t0) / step_h + 1e-9));
    for (long n = 0; n <= steps; ++n) {
        const double t = t0 + static_cast<double>(n) * step_h;
        const double tb = beer(t);
        const double rate = sugar_rate(x, tb, r.k);                  // g/L/h
        const double heat = r.k.heat_per_gram * rate * r.volume_l / 3600.0;  // W
        const double h = std::min(0.25, step_h);
        const double dtb = (beer(t + h) - beer(t - h)) / (2.0 * h) / 3600.0;  // K/s
        // Energy balance: m c dTb/dt = Q + UA (Tc - Tb)  =>  Tc = Tb + (m c dTb/dt - Q)/UA
        double tc = tb + (mass_kg * c_j_per_kg_k * dtb - heat) / r.ua_w_per_k;
        ChamberRow row{t, tb, heat, tc, false};
        if (tc < r.chamber_min || tc > r.chamber_max) {
            row.clipped = true;
            row.chamber_c = std::clamp(tc, r.chamber_min, r.chamber_max);
            ++out.clipped;
        }
        if (heat > out.peak_heat_w) {
            out.peak_heat_w = heat;
            out.peak_hours = t;
        }
        out.max_lift_c = std::max(out.max_lift_c, tb - row.chamber_c);
        out.rows.push_back(row);
        x = integrate(x, beer, t, t + step_h, r.k, 0.5);
    }
    return out;
}

std::vector<Reading> synthesise_log(const Recipe& truth, const TempFn& temp, double hours,
                                    double every_h, double log_vigour, double bias,
                                    double spike_rate, std::uint64_t seed) {
    std::mt19937_64 rng(seed);
    std::normal_distribution<double> nd(0.0, 1.0);
    std::uniform_real_distribution<double> ud(0.0, 1.0);
    Vec x = initial_state(truth);
    x[LTH] = log_vigour;
    std::vector<Reading> out;
    double t = 0.0;
    while (t <= hours + 1e-9) {
        const double app = apparent_sg(x, truth.og);
        double z = app + bias + truth.tilt_sd * nd(rng);
        if (ud(rng) < spike_rate) z += 0.004 + 0.006 * ud(rng);  // krausen / bubbles lift the float
        out.push_back({t, ReadingKind::Tilt, std::round(z * 10000.0) / 10000.0,
                       std::round((temp(t) + 0.1 * nd(rng)) * 10.0) / 10.0});
        const double tn = t + every_h;
        x = integrate(x, temp, t, tn, truth.k, 0.25);
        t = tn;
    }
    return out;
}

std::string log_to_csv(const std::vector<Reading>& log) {
    std::ostringstream os;
    os << "hours,kind,value,temp_c\n";
    os.setf(std::ios::fixed);
    for (const auto& r : log) {
        os.precision(2);
        os << r.hours << ',';
        os << (r.kind == ReadingKind::Tilt ? "tilt" : r.kind == ReadingKind::Hydrometer ? "hydrometer" : "brix")
           << ',';
        os.precision(r.kind == ReadingKind::Brix ? 1 : 4);
        os << r.value << ',';
        os.precision(1);
        os << r.temp_c << '\n';
    }
    return os.str();
}

}  // namespace wc
