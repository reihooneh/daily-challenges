// wortcast test suite: physics checks, exact references, brute-force
// comparisons, statistical calibration and hostile input.
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <random>
#include <string>
#include <vector>

#include "analysis.hpp"
#include "chart.hpp"
#include "io.hpp"
#include "model.hpp"
#include "plan.hpp"
#include "ukf.hpp"

using namespace wc;
namespace fs = std::filesystem;

namespace {
int g_fail = 0, g_pass = 0;
std::string g_current;

void check(bool ok, const std::string& what) {
    if (ok) {
        ++g_pass;
    } else {
        ++g_fail;
        std::printf("  FAIL [%s] %s\n", g_current.c_str(), what.c_str());
    }
}
void near(double a, double b, double tol, const std::string& what) {
    const bool ok = std::fabs(a - b) <= tol;
    if (!ok) {
        char buf[160];
        std::snprintf(buf, sizeof buf, " (got %.10g, want %.10g ± %.3g)", a, b, tol);
        check(false, what + buf);
    } else {
        check(true, what);
    }
}
template <typename F>
void throws(F f, const std::string& what) {
    bool threw = false;
    try {
        f();
    } catch (const InputError&) {
        threw = true;
    }
    check(threw, "should reject: " + what);
}

void run(const char* name, const std::function<void()>& f) {
    g_current = name;
    const auto t0 = std::chrono::steady_clock::now();
    const int before = g_fail;
    try {
        f();
    } catch (const std::exception& e) {
        check(false, std::string("unexpected exception: ") + e.what());
    }
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    std::printf("%s %-58s %7.0f ms\n", g_fail == before ? "ok  " : "FAIL", name, ms);
}

const TempFn kFlat19 = [](double) { return 19.0; };
TempFn flat(double t) {
    return [t](double) { return t; };
}

fs::path scratch() {
    const fs::path p = fs::temp_directory_path() / "wortcast-tests";
    fs::create_directories(p);
    return p;
}
std::string write_tmp(const std::string& name, const std::string& text) {
    const fs::path p = scratch() / name;
    std::ofstream(p, std::ios::binary) << text;
    return p.string();
}

// ---------------------------------------------------------------- brewing maths
void test_conversions() {
    for (double sg = 1.000; sg <= 1.120; sg += 0.005) near(sg_from_plato(plato_from_sg(sg)), sg, 2e-4, "SG round trip");
    near(plato_from_sg(1.040), 10.0, 0.05, "1.040 is about 10 Plato");
    // The common homebrew rule (OG-FG)*131.25 gives 5.25 % for 1.050 -> 1.010.
    near(abv_from_gravities(1.050, 1.010), 5.25, 0.15, "ABV agrees with the 131.25 rule");
    near(abv_from_gravities(1.050, 1.050), 0.0, 1e-9, "no fermentation, no alcohol");
    // Terrill's cubic: worked value and monotone in the current reading.
    near(fg_from_refractometer(12.0 * 1.04, 6.0 * 1.04), 1.0117, 5e-4, "Terrill worked example");
    check(fg_from_refractometer(13, 7) > fg_from_refractometer(13, 6), "higher Brix means higher gravity");
}

// ---------------------------------------------------------------- kinetics
void test_conservation() {
    Recipe r;
    const Vec x0 = initial_state(r);
    near(apparent_sg(x0, r.og), r.og, 2e-4, "the model starts at the original gravity");
    const Trajectory tr = simulate(x0, kFlat19, 0, 14 * 24, r.k, 1.0, 0.25);
    const double inv0 = x0[E] + r.k.yield_ethanol * x0[S];
    double min_state = 0;
    for (const Vec& x : tr.x) {
        near(x[E] + r.k.yield_ethanol * x[S], inv0, 1e-6, "ethanol + yield x sugar is conserved");
        for (std::size_t i = 0; i < kPhysical; ++i) min_state = std::min(min_state, x[i]);
        near(x[U], x0[U], 1e-12, "dextrins are not fermented");
    }
    check(min_state >= 0.0, "no state goes negative");
    const double fg = apparent_sg(tr.x.back(), r.og);
    near((r.og - fg) / (r.og - 1.0), r.attenuation, 0.01, "the beer finishes at the yeast's attenuation");
}

void test_exact_vdk_decay() {
    // No yeast: acetolactate decays at the Arrhenius rate and becomes diacetyl,
    // which nothing reduces. Exact: AL = AL0 e^{-kt}, D = AL0 (1 - e^{-kt}).
    Recipe r;
    Vec x(NSTATE, 0.0);
    x[AL] = 1.0;
    const double k = arrhenius(r.k.k_conv, r.k.ea_conv, 14.0);
    const Trajectory tr = simulate(x, flat(14.0), 0, 200, r.k, 10.0, 0.5);
    for (std::size_t i = 0; i < tr.t.size(); ++i) {
        near(tr.x[i][AL], std::exp(-k * tr.t[i]), 1e-8, "acetolactate decay matches the exact solution");
        near(tr.x[i][D], 1.0 - std::exp(-k * tr.t[i]), 1e-8, "diacetyl formation matches the exact solution");
    }
}

void test_rk4_order() {
    Recipe r;
    const Vec x0 = initial_state(r);
    const TempFn wavy = [](double t) { return 18.0 + 2.0 * std::sin(t / 30.0); };
    const Vec ref = integrate(x0, wavy, 0, 60, r.k, 0.005);
    auto err = [&](double h) {
        const Vec v = integrate(x0, wavy, 0, 60, r.k, h);
        double e = 0;
        for (std::size_t i = 0; i < kPhysical; ++i) e = std::max(e, std::fabs(v[i] - ref[i]));
        return e;
    };
    const double e1 = err(2.0), e2 = err(1.0);
    const double order = std::log2(e1 / e2);
    check(order > 3.3 && order < 4.7, "RK4 converges at fourth order (observed " + format("%.2f", order) + ")");
}

void test_temperature_trends() {
    Recipe r;
    double last_done = 1e9, last_ester = -1;
    for (double t : {12.0, 15.0, 18.0, 21.0, 24.0}) {
        const Readiness rd = readiness(simulate(initial_state(r), flat(t), 0, 40 * 24, r.k), r);
        check(rd.t_done > 0 && rd.t_done < last_done, "warmer ferments faster");
        check(rd.ester > last_ester, "warmer makes more ester");
        last_done = rd.t_done;
        last_ester = rd.ester;
    }
}

// ---------------------------------------------------------------- filters
void test_ukf_equals_kalman_on_linear() {
    // Constant-velocity model: the unscented transform is exact for linear maps,
    // so UKF + URTS must reproduce the Kalman filter + RTS smoother to rounding.
    const double dt = 1.0;
    Mat A = Mat::identity(2);
    A(0, 1) = dt;
    const Mat Q = Mat::diag({0.01, 0.02});
    const double R = 0.25;
    const Transition f = [&](const Vec& x) { return A * x; };
    const Observation h = [](const Vec& x) { return x[0]; };
    Gaussian u{{0.0, 1.0}, Mat::diag({1.0, 0.5})}, k = u;
    const Unscented ut(2);
    std::vector<SmootherStep> steps;
    std::vector<Gaussian> kf_filt, kf_pred;
    std::mt19937_64 rng(3);
    std::normal_distribution<double> nd;
    for (int i = 0; i < 25; ++i) {
        const double z = 0.9 * i + nd(rng) * 0.5;
        const PredictResult pr = ukf_predict(ut, u, f, Q);
        steps.push_back({u, pr.pred, pr.cross});
        u = ukf_update(ut, pr.pred, z, h, R, 0.0).post;
        // reference Kalman filter
        kf_filt.push_back(k);
        Gaussian kp{A * k.m, A * k.P * transpose(A) + Q};
        kf_pred.push_back(kp);
        const double s = kp.P(0, 0) + R;
        const Vec K{kp.P(0, 0) / s, kp.P(1, 0) / s};
        const double inn = z - kp.m[0];
        Gaussian kn = kp;
        for (int a = 0; a < 2; ++a) {
            kn.m[a] += K[a] * inn;
            for (int b = 0; b < 2; ++b) kn.P(a, b) -= K[a] * s * K[b];
        }
        k = kn;
        for (int a = 0; a < 2; ++a) near(u.m[a], k.m[a], 1e-9, "UKF mean equals Kalman mean");
        for (std::size_t a = 0; a < 4; ++a) near(u.P.a[a], k.P.a[a], 1e-9, "UKF covariance equals Kalman covariance");
    }
    const auto sm = urts_smooth(steps, u);
    // reference RTS
    std::vector<Gaussian> rts(kf_filt.size() + 1);
    rts.back() = k;
    for (std::size_t i = kf_filt.size(); i-- > 0;) {
        const Mat G = kf_filt[i].P * transpose(A) * spd_inverse(kf_pred[i].P);
        Vec dm{rts[i + 1].m[0] - kf_pred[i].m[0], rts[i + 1].m[1] - kf_pred[i].m[1]};
        const Vec c = G * dm;
        rts[i].m = {kf_filt[i].m[0] + c[0], kf_filt[i].m[1] + c[1]};
        rts[i].P = kf_filt[i].P + G * (rts[i + 1].P - kf_pred[i].P) * transpose(G);
    }
    for (std::size_t i = 0; i < sm.size(); ++i) {
        near(sm[i].m[0], rts[i].m[0], 1e-8, "URTS mean equals RTS mean");
        near(sm[i].P(1, 1), rts[i].P(1, 1), 1e-8, "URTS variance equals RTS variance");
    }
}

void test_outlier_gate() {
    const Unscented ut(1);
    const Gaussian g{{1.0}, Mat::diag({1e-6})};
    const Observation h = [](const Vec& x) { return x[0]; };
    const UpdateResult ok = ukf_update(ut, g, 1.001, h, 1e-6, 10.83);
    check(!ok.rejected, "a plausible reading passes the gate");
    const UpdateResult bad = ukf_update(ut, g, 1.010, h, 1e-6, 10.83);
    check(bad.rejected && bad.post.m[0] == 1.0, "a 7-sigma spike is rejected and leaves the state alone");
}

std::vector<Reading> spiked_log(const Recipe& truth, double vig, double bias, std::uint64_t seed,
                                std::vector<std::size_t>& spike_rows) {
    auto log = synthesise_log(truth, kFlat19, 96, 0.5, std::log(vig), bias, 0.0, seed);
    std::mt19937_64 rng(seed + 99);
    std::uniform_int_distribution<std::size_t> pick(20, log.size() - 1);
    for (int i = 0; i < 6; ++i) {
        const std::size_t row = pick(rng);
        log[row].value += 0.008;
        spike_rows.push_back(row + 1);
    }
    return log;
}

void test_tracking_recovers_truth() {
    Recipe r, truth;
    truth.attenuation = 0.80;
    std::vector<std::size_t> spikes;
    const auto log = spiked_log(truth, 1.4, 0.0025, 21, spikes);
    const TrackResult tr = track(r, log, true);
    const Gaussian& g = tr.final_state;
    const double sv = std::sqrt(g.P(LTH, LTH)), sb = std::sqrt(g.P(BIAS, BIAS));
    check(std::fabs(g.m[LTH] - std::log(1.4)) < 3 * sv, "vigour recovered within 3 sd");
    check(std::fabs(g.m[BIAS] - 0.0025) < 3 * sb, "Tilt offset recovered within 3 sd");
    std::size_t caught = 0;
    for (std::size_t row : spikes)
        for (const auto& o : tr.outliers) caught += (o.row == row);
    check(caught >= 5, "at least 5 of 6 injected spikes rejected (" + std::to_string(caught) + ")");
    check(tr.outliers.size() <= caught + 2, "few false alarms");
    check(tr.mean_nis > 0.5 && tr.mean_nis < 1.6, "innovations consistent with the noise model");
    check(tr.sg_smooth.size() == log.size(), "a smoothed estimate for every reading");
    // Smoothing never makes the band wider than filtering.
    std::size_t wider = 0;
    for (std::size_t i = 0; i < log.size(); ++i) wider += tr.sg_smooth_sd[i] > tr.sg_filt_sd[i] * 1.05 + 1e-6;
    check(wider == 0, "smoothed band no wider than the filtered band");
}

void test_ukf_against_particle_filter() {
    Recipe r, truth;
    truth.attenuation = 0.79;
    const auto log = synthesise_log(truth, kFlat19, 60, 1.0, std::log(1.25), 0.0015, 0.0, 8);
    const TrackResult tu = track(r, log, false, 0.0);
    std::vector<Transition> steps;
    std::vector<double> z, rv;
    double prev = 0;
    for (const auto& rd : log) {
        const double a = prev, b = rd.hours;
        steps.push_back([&r, a, b](const Vec& x) { return integrate(x, kFlat19, a, b, r.k, 0.5); });
        const Measurement m = to_measurement(rd, r);
        z.push_back(m.z);
        rv.push_back(m.var);
        prev = rd.hours;
    }
    const Observation h = [&r](const Vec& x) { return apparent_sg(x, r.og) + x[BIAS]; };
    const ParticleResult pf =
        particle_filter({initial_state(r), initial_covariance(r)}, 3000, steps, process_noise_per_hour(), z, h, rv, 2,
                        [](Vec& x) {
                            for (std::size_t i = 0; i < kPhysical; ++i) x[i] = std::max(0.0, x[i]);
                        });
    for (std::size_t idx : {std::size_t(S), std::size_t(LTH), std::size_t(BIAS)}) {
        const double gap = std::fabs(tu.final_state.m[idx] - pf.mean[idx]) / pf.sd[idx];
        check(gap < 1.0, "UKF mean within 1 PF sd of the particle filter (state " + std::to_string(idx) + ", gap " +
                             format("%.2f", gap) + ")");
        const double ratio = std::sqrt(tu.final_state.P(idx, idx)) / pf.sd[idx];
        check(ratio > 0.4 && ratio < 2.5, "UKF spread comparable to the particle filter (ratio " + format("%.2f", ratio) + ")");
    }
}

void test_interval_coverage() {
    // Calibration of the filter's 95 % interval for vigour across many batches.
    Recipe r;
    std::mt19937_64 rng(1234);
    std::normal_distribution<double> nd;
    int covered = 0;
    const int trials = 24;
    for (int i = 0; i < trials; ++i) {
        Recipe truth = r;
        truth.attenuation = std::clamp(r.attenuation + 0.03 * nd(rng), 0.6, 0.9);
        const double lv = 0.3 * nd(rng);
        const double bias = 0.0015 * nd(rng);
        const auto log = synthesise_log(truth, kFlat19, 72, 1.0, lv, bias, 0.0, 100 + static_cast<std::uint64_t>(i));
        const Gaussian g = track(r, log, false).final_state;
        covered += std::fabs(g.m[LTH] - lv) <= 1.96 * std::sqrt(g.P(LTH, LTH));
    }
    check(covered >= 19, "95 % vigour interval covers the truth in >= 19 of 24 batches (" + std::to_string(covered) + ")");
}

// ---------------------------------------------------------------- forecast
void test_quantiles_and_forecast() {
    const Quantiles q = quantiles({5, 1, 4, 2, 3});
    near(q.q50, 3, 1e-12, "median");
    near(q.q25, 2, 1e-12, "lower quartile");
    near(q.q05, 1.2, 1e-12, "5th percentile interpolates");

    Recipe r, truth;
    truth.attenuation = 0.78;
    const double lv = std::log(1.2);
    const auto log = synthesise_log(truth, kFlat19, 60, 0.5, lv, 0.001, 0.0, 77);
    const TrackResult tr = track(r, log, false);
    const ForecastResult f = forecast(r, tr.final_state, tr.t_end, kFlat19, 12 * 24, 300, 5, 10 * 24);
    // Truth continued from the same point.
    Vec x = initial_state(truth);
    x[LTH] = lv;
    const Readiness rd = readiness(simulate(x, kFlat19, 0, 20 * 24, r.k), r);
    check(rd.t_ready / 24 >= f.days_ready.q05 - 0.3 && rd.t_ready / 24 <= f.days_ready.q95 + 0.3,
          "true ready day inside the forecast's 90 % band");
    check(rd.fg >= f.fg.q05 - 0.001 && rd.fg <= f.fg.q95 + 0.001, "true final gravity inside the 90 % band");
    check(f.p_ready_by_deadline >= 0.0 && f.p_ready_by_deadline <= 1.0, "deadline probability is a probability");
    for (const auto& qq : f.sg) check(qq.q05 <= qq.q25 && qq.q25 <= qq.q50 && qq.q50 <= qq.q75 && qq.q75 <= qq.q95,
                                      "fan chart bands are nested");
}

// ---------------------------------------------------------------- planner
void test_block_profile() {
    const TempFn p = block_profile({16, 20, 18}, 0, 48, 0.25);
    near(p(10), 16, 1e-12, "first block holds");
    near(p(48 + 4), 17, 1e-12, "ramps at 0.25 C/h");
    near(p(48 + 20), 20, 1e-12, "reaches the setpoint");
    near(p(96 + 4), 19, 1e-12, "ramps down too");
    near(p(1000), 18, 1e-12, "last block holds forever");
}

void test_planner_against_brute_force() {
    PlanProblem p;
    p.r.blocks = 3;
    p.r.block_hours = 72;
    p.r.temp_min = 16;
    p.r.temp_max = 21;
    p.r.horizon_h = 20 * 24;
    p.scen = scenarios_from({initial_state(p.r), initial_covariance(p.r)});
    const PlanResult opt = optimise_plan(p);
    const PlanResult bf = brute_force_plan(p, 1.0);
    check(opt.feasible && bf.feasible, "both find feasible plans");
    check(opt.eval.objective <= bf.eval.objective + 0.02,
          "optimiser at least as good as the 1 C grid (" + format("%.3f", opt.eval.objective) + " vs " +
              format("%.3f", bf.eval.objective) + ")");
    check(opt.eval.ester_mean + 1.645 * opt.eval.ester_sd <= p.r.ester_max + 1e-6, "ester chance constraint holds");
    for (std::size_t i = 0; i + 1 < opt.temps.size(); ++i)
        check(std::fabs(opt.temps[i + 1] - opt.temps[i]) <= p.r.max_step_c + 1e-6, "step limit holds");
    // Best flat feasible temperature is no better.
    double best_flat = 1e9;
    for (double t = 16; t <= 21; t += 0.25) {
        const PlanEval e = evaluate_plan(p, Vec(3, t));
        if (e.g[0] <= 0) best_flat = std::min(best_flat, e.objective);
    }
    check(opt.eval.objective <= best_flat + 1e-9, "a profile beats any single temperature");
}

// ---------------------------------------------------------------- calibration & chamber
void test_calibration() {
    std::vector<CalPoint> pts;
    for (double s = 1.000; s <= 1.070; s += 0.01) pts.push_back({s, 1.0 + (0.6 + 0.97 * (s - 1.0) * 1000) / 1000});
    const CalibrationFit f = calibrate(pts);
    near(f.coef[0], 0.6, 1e-6, "offset recovered exactly");
    near(f.coef[1], 0.97, 1e-6, "slope recovered exactly");
    check(f.degree == 1, "straight line chosen for straight-line data");

    // Leave-one-out from the hat matrix equals actually leaving each point out.
    std::mt19937_64 rng(4);
    std::normal_distribution<double> nd;
    std::vector<CalPoint> noisy;
    for (double s = 1.000; s <= 1.080; s += 0.008)
        noisy.push_back({s, 1.0 + (1.0 + 0.95 * (s - 1) * 1000 + 0.002 * std::pow((s - 1) * 1000, 2) + 0.3 * nd(rng)) / 1000});
    const CalibrationFit g = calibrate(noisy);
    check(g.degree == 2, "quadratic chosen for curved data");
    double press = 0;
    for (std::size_t i = 0; i < noisy.size(); ++i) {
        // refit without point i at the chosen degree (normal equations, 3x3)
        Mat XtX(3, 3);
        Vec Xty(3, 0.0);
        for (std::size_t j = 0; j < noisy.size(); ++j) {
            if (j == i) continue;
            const double p = (noisy[j].reading - 1) * 1000, y = (noisy[j].truth - 1) * 1000;
            const double v[3] = {1, p, p * p};
            for (int a = 0; a < 3; ++a) {
                Xty[static_cast<std::size_t>(a)] += v[a] * y;
                for (int b = 0; b < 3; ++b) XtX(static_cast<std::size_t>(a), static_cast<std::size_t>(b)) += v[a] * v[b];
            }
        }
        const Vec beta = chol_solve(cholesky(XtX), Xty);
        const double p = (noisy[i].reading - 1) * 1000;
        const double e = (noisy[i].truth - 1) * 1000 - (beta[0] + beta[1] * p + beta[2] * p * p);
        press += e * e;
    }
    near(g.loocv_points, std::sqrt(press / static_cast<double>(noisy.size())), 1e-5,
         "closed-form PRESS equals brute-force leave-one-out");
}

void test_chamber_energy_balance() {
    Recipe r;
    Vec x(NSTATE, 0.0);  // nothing fermenting
    const ChamberPlan quiet = chamber_plan(r, x, flat(18), 0, 24);
    for (const auto& row : quiet.rows) near(row.chamber_c, 18, 1e-9, "no heat, no ramp: chamber equals beer");
    const Vec x0 = initial_state(r);
    const ChamberPlan busy = chamber_plan(r, x0, flat(18), 0, 5 * 24);
    check(busy.peak_heat_w > 1.0 && busy.peak_heat_w < 20.0, "peak heat for 20 L is a few watts");
    for (const auto& row : busy.rows)
        if (!row.clipped) near(row.beer_c - row.chamber_c, row.heat_w / r.ua_w_per_k, 1e-9, "Tc = Tb - Q/UA when holding");
    // Total heat equals heat_per_gram x sugar fermented x volume (energy books close).
    double joules = 0;
    for (std::size_t i = 0; i + 1 < busy.rows.size(); ++i)
        joules += 0.5 * (busy.rows[i].heat_w + busy.rows[i + 1].heat_w) * 3600.0;
    const Vec x5 = integrate(x0, flat(18), 0, 5 * 24, r.k, 0.5);
    const double expect = r.k.heat_per_gram * (x0[S] - x5[S]) * r.volume_l;
    near(joules / expect, 1.0, 0.02, "integrated heat matches sugar fermented");
}

// ---------------------------------------------------------------- hostile input
void test_numbers() {
    for (const char* bad : {"", "nan", "NaN", "inf", "-inf", "1e999", "12abc", "0x10", " ", "1,0",
                            "99999999999999999999999999999999999"})
        throws([&] { parse_number(bad, -1e9, 1e9, "x"); }, std::string("number '") + bad + "'");
    throws([] { parse_number("5", 0, 1, "x"); }, "out of range");
    near(parse_number(" 1.05 ", 1, 2, "x"), 1.05, 0, "spaces trimmed");
}

void test_recipe_parsing() {
    const Recipe r = parse_recipe("og = 1.060 # big\nvolume_l=40\ntilt_cal = 0.5 0.98\n");
    near(r.og, 1.060, 0, "og parsed");
    near(r.tilt_cal[1], 0.98, 0, "calibration parsed");
    throws([] { parse_recipe("og = 1.06\nog = 1.05\n"); }, "duplicate key");
    throws([] { parse_recipe("colour = 12\n"); }, "unknown key");
    throws([] { parse_recipe("og 1.050\n"); }, "missing '='");
    throws([] { parse_recipe("temp_min = 20\ntemp_max = 18\n"); }, "temp_min above temp_max");
    throws([] { parse_recipe("og = 3\n"); }, "absurd gravity");
    throws([] { parse_recipe("og = 1.05\x01\n"); }, "control characters");
    throws([] { parse_recipe(std::string(600, 'a') + "\n"); }, "over-long line");
    throws([] { parse_recipe("tilt_cal = 1 2 3 4\n"); }, "too many calibration terms");
    throws([] { parse_recipe("blocks = 1e9\n"); }, "huge block count");
}

void test_log_parsing() {
    const auto ok = parse_log("hours,kind,value,temp_c\n0,tilt,1.050,19\n1,brix,12.5,19\n2,hydrometer,1.040,19.5\n");
    check(ok.size() == 3 && ok[1].kind == ReadingKind::Brix, "mixed log parsed");
    throws([] { parse_log("time,sg\n0,1.05\n"); }, "wrong header");
    throws([] { parse_log("hours,kind,value,temp_c\n5,tilt,1.05,19\n4,tilt,1.05,19\n"); }, "time going backwards");
    throws([] { parse_log("hours,kind,value,temp_c\n0,spoon,1.05,19\n"); }, "unknown kind");
    throws([] { parse_log("hours,kind,value,temp_c\n0,tilt,1.05,99\n"); }, "boiling temperature");
    throws([] { parse_log("hours,kind,value,temp_c\n0,tilt,1.05\n"); }, "missing column");
    throws([] { parse_log("hours,kind,value,temp_c\n"); }, "no readings");
    throws([] { parse_log("hours,kind,value,temp_c\n0,tilt,=cmd|' /C calc'!A0,19\n"); }, "spreadsheet formula");
    std::string big = "hours,kind,value,temp_c\n";
    for (int i = 0; i < 20005; ++i) big += "1,tilt,1.05,19\n";
    throws([&] { parse_log(big); }, "too many rows");
    throws([] { parse_log(std::string("hours,kind,value,temp_c\n0,tilt,1.05,19\n\0\n", 41)); }, "NUL byte");
    throws([] { parse_profile("hours,beer_c\n0,18\n0,19\n"); }, "profile hours not increasing");
    throws([] { parse_calibration("reading,truth\n1.0,1.0\n1.01,1.01\n"); }, "too few calibration points");
}

void test_files() {
    const std::string good = write_tmp("ok.recipe", "og = 1.050\n");
    check(!read_text_file(good).empty(), "regular file read");
    throws([] { read_text_file((scratch() / "missing.csv").string()); }, "missing file");
    throws([] { read_text_file(scratch().string()); }, "a directory");
    const fs::path link = scratch() / "link.recipe";
    fs::remove(link);
    fs::create_symlink(good, link);
    throws([&] { read_text_file(link.string()); }, "a symlink");
    throws([&] { write_text_file(link.string(), "x"); }, "writing through a symlink");
    throws([] { write_text_file(scratch().string(), "x"); }, "writing over a directory");
    const std::string big = write_tmp("big.csv", std::string(5u << 20, 'a'));
    throws([&] { read_text_file(big); }, "oversized file");
    throws([] { read_text_file("/dev/zero"); }, "a device file");
    write_text_file((scratch() / "out.csv").string(), "hello");
    check(read_text_file((scratch() / "out.csv").string()) == "hello", "write then read back");
}

void test_chart_bounds() {
    Canvas c(20, 6, 0, 24, 0, 1);
    c.point(-5, 0.5, "x");                 // off the left
    c.point(5, 1e300, "x");                // off the top
    c.point(std::nan(""), 0.5, "x");      // NaN
    c.band(5, -1e9, 1e9, "#");             // clipped band
    const std::string s = c.render("t", "%.1f", "");
    check(s.find("#") != std::string::npos && s.find('x') == std::string::npos, "chart clips safely");
}

}  // namespace

int main() {
    std::printf("wortcast tests\n");
    run("brewing conversions (Plato, Balling ABV, Terrill)", test_conversions);
    run("mass balance and attenuation", test_conservation);
    run("diacetyl chemistry vs exact solution", test_exact_vdk_decay);
    run("RK4 observed order of convergence", test_rk4_order);
    run("temperature trends (speed and esters)", test_temperature_trends);
    run("UKF + URTS == Kalman + RTS on a linear system", test_ukf_equals_kalman_on_linear);
    run("innovation gate", test_outlier_gate);
    run("tracking recovers vigour, offset and spikes", test_tracking_recovers_truth);
    run("UKF vs particle filter (brute-force reference)", test_ukf_against_particle_filter);
    run("95 % interval coverage over 24 batches", test_interval_coverage);
    run("quantiles and forecast covers the truth", test_quantiles_and_forecast);
    run("block profile ramps", test_block_profile);
    run("planner vs brute-force grid", test_planner_against_brute_force);
    run("calibration and PRESS vs brute-force LOO", test_calibration);
    run("chamber energy balance", test_chamber_energy_balance);
    run("hostile numbers", test_numbers);
    run("hostile recipes", test_recipe_parsing);
    run("hostile logs", test_log_parsing);
    run("file safety", test_files);
    run("chart bounds", test_chart_bounds);
    std::printf("\n%d checks passed, %d failed\n", g_pass, g_fail);
    std::error_code ec;
    fs::remove_all(scratch(), ec);
    return g_fail == 0 ? 0 : 1;
}
