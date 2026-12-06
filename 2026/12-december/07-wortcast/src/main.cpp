// wortcast: track, forecast and plan a beer fermentation from hydrometer readings.
#include <chrono>
#include <cmath>
#include <cstdio>
#include <iostream>
#include <map>
#include <sstream>
#include <string>

#include "analysis.hpp"
#include "chart.hpp"
#include "io.hpp"
#include "model.hpp"
#include "plan.hpp"
#include "ukf.hpp"

using namespace wc;

namespace {

const char* kUsage = R"(wortcast - follow a beer fermentation from hydrometer readings

usage: wortcast <command> [options]

commands
  simulate  --recipe R [--temp C | --profile P.csv] [--days N]
            run the fermentation model forward and print a timeline
  synth     --recipe R --out LOG.csv [--hours H] [--every H] [--vigour V]
            [--bias SG] [--attenuation A] [--spikes P] [--temp C] [--seed N]
            write a realistic synthetic Tilt log (for demos and tests)
  track     --recipe R --log LOG.csv
            filter and smooth the log: where the beer really is, which
            readings are spikes, how vigorous this yeast is
  forecast  --recipe R --log LOG.csv [--temp C | --profile P.csv]
            [--deadline-days D] [--runs N] [--seed N]
            Monte Carlo fan charts: final gravity, when it is done, when
            diacetyl is clean, and the chance it is ready by a deadline
  plan      --recipe R [--log LOG.csv] [--out PROFILE.csv] [--check]
            robust temperature schedule that is ready soonest with esters
            kept under the limit at 95 %; --check compares with brute force
  chamber   --recipe R --profile P.csv [--log LOG.csv] [--out PROFILE.csv]
            chamber air setpoints that hold the beer on profile despite the
            heat the yeast gives off
  calibrate --points CAL.csv
            fit a correction for a floating hydrometer, chosen by
            leave-one-out error, ready to paste into the recipe
  refract   --og SG --brix B [--brix-original B]
            refractometer reading during fermentation -> gravity and ABV
  bench     timings and accuracy checks against reference methods
)";

using Args = std::map<std::string, std::string>;

Args parse_args(int argc, char** argv, int first) {
    if (argc > 40) throw InputError("too many arguments");
    Args a;
    for (int i = first; i < argc; ++i) {
        std::string k = argv[i];
        if (k.size() > 64 || k.rfind("--", 0) != 0) throw InputError("unexpected argument: " + k.substr(0, 64));
        k = k.substr(2);
        if (k == "check") {
            a[k] = "1";
            continue;
        }
        if (i + 1 >= argc) throw InputError("--" + k + " needs a value");
        std::string v = argv[++i];
        if (v.size() > 1024) throw InputError("--" + k + ": value too long");
        if (a.count(k)) throw InputError("--" + k + " given twice");
        a[k] = v;
    }
    return a;
}

void allow_only(const Args& a, std::initializer_list<const char*> keys) {
    for (const auto& [k, v] : a) {
        bool ok = false;
        for (const char* key : keys) ok = ok || k == key;
        if (!ok) throw InputError("unknown option --" + k);
    }
}

std::string need(const Args& a, const std::string& k) {
    const auto it = a.find(k);
    if (it == a.end()) throw InputError("missing --" + k);
    return it->second;
}

double num(const Args& a, const std::string& k, double def, double lo, double hi) {
    const auto it = a.find(k);
    return it == a.end() ? def : parse_number(it->second, lo, hi, "--" + k);
}

Recipe load_recipe(const Args& a) { return parse_recipe(read_text_file(need(a, "recipe"))); }

TempFn temperature_from(const Args& a, double fallback) {
    if (a.count("profile")) return profile_function(parse_profile(read_text_file(a.at("profile"))));
    const double t = num(a, "temp", fallback, 0.0, 40.0);
    return [t](double) { return t; };
}

std::string days(double h) { return format("%.1f", h / 24.0); }

std::string q_line(const char* label, const Quantiles& q, const char* fmt) {
    std::ostringstream os;
    os << "  " << label;
    for (std::size_t i = std::string(label).size(); i < 22; ++i) os << ' ';
    os << format(fmt, q.q50) << "   (50 %: " << format(fmt, q.q25) << " – " << format(fmt, q.q75)
       << ",  90 %: " << format(fmt, q.q05) << " – " << format(fmt, q.q95) << ")\n";
    return os.str();
}

// ------------------------------------------------------------------ commands
int cmd_simulate(const Args& a) {
    allow_only(a, {"recipe", "temp", "profile", "days"});
    const Recipe r = load_recipe(a);
    const TempFn temp = temperature_from(a, 19.0);
    const double h = num(a, "days", 14, 1, 60) * 24.0;
    const Trajectory tr = simulate(initial_state(r), temp, 0.0, h, r.k, 1.0, 0.25);
    std::cout << "  day   beer C   gravity   ABV %   yeast g/L   VDK mg/L   ester mg/L\n";
    for (std::size_t i = 0; i < tr.t.size(); i += 12) {
        const Vec& x = tr.x[i];
        const double sg = apparent_sg(x, r.og);
        std::printf("  %4.1f   %5.1f    %.4f    %4.2f      %4.2f       %5.3f      %5.1f\n", tr.t[i] / 24.0,
                    temp(tr.t[i]), sg, abv_from_gravities(r.og, sg), x[XA], total_vdk(x), x[ES]);
    }
    const Readiness rd = readiness(tr, r);
    std::cout << "\n  fermented out: " << (rd.t_done >= 0 ? "day " + days(rd.t_done) : "not within horizon")
              << "    diacetyl clean: " << (rd.t_ready >= 0 ? "day " + days(rd.t_ready) : "not within horizon")
              << "\n  final gravity " << format("%.4f", rd.fg) << ", ester " << format("%.1f", rd.ester)
              << " mg/L (limit " << format("%.0f", r.ester_max) << ")\n";
    return 0;
}

int cmd_synth(const Args& a) {
    allow_only(a, {"recipe", "out", "hours", "every", "vigour", "bias", "attenuation", "spikes", "temp",
                   "profile", "seed"});
    Recipe r = load_recipe(a);
    r.attenuation = num(a, "attenuation", r.attenuation, 0.4, 0.95);
    const TempFn temp = temperature_from(a, 19.0);
    const auto log = synthesise_log(r, temp, num(a, "hours", 96, 1, Limits::kMaxHours),
                                    num(a, "every", 0.25, 0.05, 48), std::log(num(a, "vigour", 1.0, 0.1, 10)),
                                    num(a, "bias", 0.0, -0.02, 0.02), num(a, "spikes", 0.02, 0, 0.5),
                                    static_cast<std::uint64_t>(num(a, "seed", 7, 0, 1e15)));
    if (log.size() > Limits::kMaxRows) throw InputError("too many rows: use a larger --every");
    write_text_file(need(a, "out"), log_to_csv(log));
    std::cout << "wrote " << log.size() << " readings to " << need(a, "out") << '\n';
    return 0;
}

void print_track(const Recipe& r, const TrackResult& tr) {
    const Gaussian& g = tr.final_state;
    const double sg = tr.sg_smooth.empty() ? tr.sg_filt.back() : tr.sg_smooth.back();
    const double sd = tr.sg_filt_sd.back();
    std::cout << "Batch status at day " << days(tr.t_end) << " (" << tr.t.size() << " readings)\n\n";
    std::cout << "  apparent gravity     " << format("%.4f", sg) << " ± " << format("%.4f", 2 * sd) << " (95 %)\n";
    std::cout << "  ABV so far           " << format("%.2f", abv_from_gravities(r.og, sg)) << " %\n";
    const double att = (r.og - sg) / (r.og - 1.0);
    std::cout << "  apparent attenuation " << format("%.0f", 100 * att) << " %\n";
    std::cout << "  sugar left           " << format("%.1f", g.m[S]) << " ± " << format("%.1f", 2 * std::sqrt(g.P(S, S)))
              << " g/L\n";
    std::cout << "  yeast vigour         " << format("%.2f", std::exp(g.m[LTH])) << " × typical (95 %: "
              << format("%.2f", std::exp(g.m[LTH] - 2 * std::sqrt(g.P(LTH, LTH)))) << " – "
              << format("%.2f", std::exp(g.m[LTH] + 2 * std::sqrt(g.P(LTH, LTH)))) << ")\n";
    std::cout << "  Tilt offset          " << format("%+.4f", g.m[BIAS]) << " ± " << format("%.4f", 2 * std::sqrt(g.P(BIAS, BIAS)))
              << "\n";
    std::cout << "  diacetyl + precursor " << format("%.2f", total_vdk(g.m)) << " mg/L (clean below "
              << format("%.2f", r.vdk_max) << ")\n";
    std::cout << "  filter consistency   mean NIS " << format("%.2f", tr.mean_nis) << " (≈1 when the noise model fits)\n";
    std::cout << "  rejected as spikes   " << tr.outliers.size() << " reading(s)";
    for (std::size_t i = 0; i < tr.outliers.size() && i < 6; ++i)
        std::cout << (i ? ", " : ": ") << "row " << tr.outliers[i].row << " (day " << days(tr.outliers[i].hours) << ")";
    if (tr.outliers.size() > 6) std::cout << ", …";
    std::cout << "\n\n";

    double lo = 1e9, hi = -1e9;
    for (std::size_t i = 0; i < tr.t.size(); ++i) {
        lo = std::min(lo, tr.observed[i]);
        hi = std::max(hi, tr.observed[i]);
    }
    Canvas c(72, 16, 0.0, std::max(24.0, tr.t_end), lo - 0.002, hi + 0.002);
    for (std::size_t i = 0; i < tr.t.size(); ++i) {
        const double m = tr.sg_smooth.empty() ? tr.sg_filt[i] : tr.sg_smooth[i];
        const double s = tr.sg_smooth.empty() ? tr.sg_filt_sd[i] : tr.sg_smooth_sd[i];
        c.band(tr.t[i], m - 2 * s, m + 2 * s, "░");
    }
    for (std::size_t i = 0; i < tr.t.size(); ++i) c.point(tr.t[i], tr.observed[i], "·");
    for (const auto& o : tr.outliers) {
        const std::size_t i = o.row - 1;
        if (i < tr.observed.size()) c.point(tr.t[i], tr.observed[i], "×");
    }
    for (std::size_t i = 0; i < tr.t.size(); ++i)
        c.point(tr.t[i], tr.sg_smooth.empty() ? tr.sg_filt[i] : tr.sg_smooth[i], "━");
    std::cout << c.render("Apparent gravity: readings and smoothed estimate", "%.3f",
                          "· reading (offset removed)   × rejected spike   ━ smoothed   ░ 95 % band");
}

int cmd_track(const Args& a) {
    allow_only(a, {"recipe", "log"});
    const Recipe r = load_recipe(a);
    const auto log = parse_log(read_text_file(need(a, "log")));
    print_track(r, track(r, log));
    return 0;
}

std::string fan(const ForecastResult& f, bool vdk, double y0, double y1, const char* fmt, const char* title,
                double limit) {
    Canvas c(72, 14, f.t.front(), f.t.back(), y0, y1);
    if (limit > 0) c.hline(limit, "┄");
    for (std::size_t i = 0; i < f.t.size(); ++i) {
        const Quantiles& q = vdk ? f.vdk[i] : f.sg[i];
        c.band(f.t[i], q.q05, q.q95, "░");
        c.band(f.t[i], q.q25, q.q75, "▓");
        c.point(f.t[i], q.q50, "━");
    }
    return c.render(title, fmt, "━ median   ▓ 50 % of futures   ░ 90 %" + std::string(limit > 0 ? "   ┄ limit" : ""));
}

int cmd_forecast(const Args& a) {
    allow_only(a, {"recipe", "log", "temp", "profile", "deadline-days", "runs", "seed", "days"});
    const Recipe r = load_recipe(a);
    const auto log = parse_log(read_text_file(need(a, "log")));
    const TrackResult tr = track(r, log, false);
    const TempFn temp = temperature_from(a, tr.last_temp);
    const double deadline = a.count("deadline-days") ? 24.0 * num(a, "deadline-days", 0, 0, 120) : -1.0;
    const double horizon = num(a, "days", 14, 1, 60) * 24.0;
    const auto t0 = std::chrono::steady_clock::now();
    const ForecastResult f = forecast(r, tr.final_state, tr.t_end, temp, horizon,
                                      static_cast<std::size_t>(num(a, "runs", 400, 20, 5000)),
                                      static_cast<std::uint64_t>(num(a, "seed", 1, 0, 1e15)), deadline);
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    std::cout << "Forecast from day " << days(tr.t_end) << ", " << f.runs << " futures drawn from the filter's posterior ("
              << format("%.0f", ms) << " ms)\n\n";
    std::cout << q_line("fermented out (day)", f.days_done, "%.1f");
    std::cout << q_line("diacetyl clean (day)", f.days_ready, "%.1f");
    std::cout << q_line("final gravity", f.fg, "%.4f");
    std::cout << q_line("ABV %", f.abv, "%.2f");
    std::cout << q_line("ester mg/L", f.ester, "%.1f");
    if (f.never_ready > 0)
        std::cout << "  " << format("%.0f", 100 * f.never_ready) << " % of futures are not clean within "
                  << days(horizon) << " days\n";
    if (deadline >= 0)
        std::cout << "  chance it is ready by day " << days(deadline) << ": " << format("%.0f", 100 * f.p_ready_by_deadline)
                  << " %\n";
    std::cout << '\n';
    double lo = 1e9, hi = -1e9, vmax = 0;
    for (std::size_t i = 0; i < f.t.size(); ++i) {
        lo = std::min(lo, f.sg[i].q05);
        hi = std::max(hi, f.sg[i].q95);
        vmax = std::max(vmax, f.vdk[i].q95);
    }
    std::cout << fan(f, false, lo - 0.001, hi + 0.001, "%.3f", "Apparent gravity, fan chart", -1) << '\n';
    std::cout << fan(f, true, 0.0, std::max(vmax, 2 * r.vdk_max) * 1.05, "%.2f",
                     "Diacetyl + precursor (mg/L), fan chart", r.vdk_max);
    return 0;
}

std::string profile_csv(const ChamberPlan& cp) {
    std::ostringstream os;
    os << "hours,beer_c,chamber_c\n";
    for (const auto& row : cp.rows)
        os << format("%.1f", row.hours) << ',' << format("%.2f", row.beer_c) << ',' << format("%.2f", row.chamber_c) << '\n';
    return os.str();
}

void print_chamber(const ChamberPlan& cp, const Recipe& r) {
    std::cout << "  peak heat from the yeast " << format("%.1f", cp.peak_heat_w) << " W at day " << days(cp.peak_hours)
              << "; the chamber must run up to " << format("%.1f", cp.max_lift_c) << " C below the beer\n";
    if (cp.clipped)
        std::cout << "  ! " << cp.clipped << " hour(s) need a chamber outside " << format("%.0f", r.chamber_min) << "–"
                  << format("%.0f", r.chamber_max) << " C: the beer will drift off profile there\n";
    double lo = 1e9, hi = -1e9;
    for (const auto& row : cp.rows) {
        lo = std::min({lo, row.beer_c, row.chamber_c});
        hi = std::max({hi, row.beer_c, row.chamber_c});
    }
    Canvas c(72, 12, cp.rows.front().hours, cp.rows.back().hours, std::floor(lo - 0.5), std::ceil(hi + 0.5));
    for (const auto& row : cp.rows) c.point(row.hours, row.chamber_c, "▪");
    for (const auto& row : cp.rows) c.point(row.hours, row.beer_c, "━");
    std::cout << '\n' << c.render("Beer target and chamber setpoint (C)", "%.0f", "━ beer   ▪ chamber air");
}

int cmd_plan(const Args& a) {
    allow_only(a, {"recipe", "log", "out", "check"});
    const Recipe r = load_recipe(a);
    PlanProblem p;
    p.r = r;
    Gaussian start{initial_state(r), initial_covariance(r)};
    if (a.count("log")) {
        const TrackResult tr = track(r, parse_log(read_text_file(a.at("log"))), false);
        start = tr.final_state;
        p.t0 = tr.t_end;
    }
    p.scen = scenarios_from(start);
    const auto t0 = std::chrono::steady_clock::now();
    const PlanResult best = optimise_plan(p);
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    std::cout << "Robust temperature plan from day " << days(p.t0) << " (" << p.scen.size() << " posterior scenarios, "
              << best.evaluations << " simulations of each, " << format("%.0f", ms) << " ms)\n\n";
    std::cout << "  block   days          beer C\n";
    for (std::size_t i = 0; i < best.temps.size(); ++i) {
        const double s = p.t0 + static_cast<double>(i) * r.block_hours;
        const std::string end = i + 1 == best.temps.size() ? "on" : days(s + r.block_hours);
        std::cout << "  " << i + 1 << "       " << days(s) << " – " << end << (end.size() < 4 ? "  " : " ")
                  << "    " << format("%.1f", best.temps[i]) << "  "
                  << std::string(static_cast<std::size_t>(std::max(0.0, 2 * (best.temps[i] - r.temp_min + 1))), '#');
        if (s - p.t0 >= best.eval.ready_mean + 2 * best.eval.ready_sd)
            std::cout << "   (beer already clean: hold or cold-crash)";
        std::cout << '\n';
    }
    const PlanEval& e = best.eval;
    std::cout << "\n  ready in " << format("%.1f", e.ready_mean / 24) << " ± " << format("%.1f", e.ready_sd / 24)
              << " days" << (e.all_ready ? "" : " (some scenarios not ready within the horizon)") << '\n';
    std::cout << "  ester " << format("%.1f", e.ester_mean) << " ± " << format("%.1f", e.ester_sd) << " mg/L, 95 % bound "
              << format("%.1f", e.ester_mean + 1.645 * e.ester_sd) << " vs limit " << format("%.0f", r.ester_max)
              << (best.feasible ? "  ✓" : "  ✗ cannot be met in this temperature range") << '\n';

    // Best single temperature: esters rise with temperature, so bisect for the
    // warmest flat setting that still meets the ester bound.
    auto flat_eval = [&](double t) { return evaluate_plan(p, Vec(static_cast<std::size_t>(r.blocks), t)); };
    double lo = r.temp_min, hi = r.temp_max;
    if (flat_eval(hi).g[0] <= 0) lo = hi;
    for (int it = 0; it < 30 && hi - lo > 0.01; ++it) {
        const double mid = 0.5 * (lo + hi);
        (flat_eval(mid).g[0] <= 0 ? lo : hi) = mid;
    }
    const PlanEval fe = flat_eval(lo);
    if (fe.g[0] <= 0)
        std::cout << "  best single temperature: " << format("%.1f", lo) << " C, ready in "
                  << format("%.1f", fe.ready_mean / 24) << " ± " << format("%.1f", fe.ready_sd / 24) << " days  → the profile saves "
                  << format("%.1f", (fe.ready_mean - e.ready_mean) / 24) << " days\n";
    else
        std::cout << "  no single temperature in range meets the ester limit\n";
    if (a.count("check")) {
        const auto b0 = std::chrono::steady_clock::now();
        const PlanResult bf = brute_force_plan(p, 1.0);
        const double bms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - b0).count();
        std::cout << "\n  brute force on a 1 C grid: " << bf.evaluations << " plans, " << format("%.0f", bms) << " ms\n";
        if (bf.feasible)
            std::cout << "    grid best " << format("%.3f", bf.eval.objective) << " d vs optimiser "
                      << format("%.3f", e.objective) << " d (objective = mean + 1 sd of days to ready)\n";
        else
            std::cout << "    no feasible grid plan\n";
    }
    const TempFn prof = block_profile(best.temps, p.t0, r.block_hours, r.ramp_c_per_h);
    const double t1 = p.t0 + std::min(r.horizon_h, std::max(48.0, e.ready_mean + 24.0));
    const ChamberPlan cp = chamber_plan(r, start.m, prof, p.t0, t1, 1.0);
    std::cout << '\n';
    print_chamber(cp, r);
    if (a.count("out")) {
        write_text_file(a.at("out"), profile_csv(cp));
        std::cout << "\nController profile written to " << a.at("out") << '\n';
    }
    return 0;
}

int cmd_chamber(const Args& a) {
    allow_only(a, {"recipe", "profile", "out", "log"});
    const Recipe r = load_recipe(a);
    const auto prof = parse_profile(read_text_file(need(a, "profile")));
    const TempFn beer = profile_function(prof);
    // Start from the tracked batch if a log is given, else from pitching (run
    // forward to the profile's first hour if it starts later).
    Vec x0 = initial_state(r);
    double t0 = 0.0;
    if (a.count("log")) {
        const TrackResult tr = track(r, parse_log(read_text_file(a.at("log"))), false);
        x0 = tr.final_state.m;
        t0 = tr.t_end;
    }
    const double start = std::max(t0, prof.front().hours);
    if (prof.back().hours <= start) throw InputError("profile ends before the batch's current time");
    x0 = integrate(x0, beer, t0, start, r.k, 0.5);
    const ChamberPlan cp = chamber_plan(r, x0, beer, start, prof.back().hours, 1.0);
    print_chamber(cp, r);
    if (a.count("out")) write_text_file(a.at("out"), profile_csv(cp));
    return 0;
}

int cmd_calibrate(const Args& a) {
    allow_only(a, {"points"});
    const auto pts = parse_calibration(read_text_file(need(a, "points")));
    const CalibrationFit f = calibrate(pts);
    std::cout << "Hydrometer calibration from " << pts.size() << " paired readings\n\n";
    std::cout << "  model            leave-one-out RMS error (gravity points)\n";
    const char* names[] = {"offset only", "straight line", "quadratic"};
    for (std::size_t d = 0; d < f.press_by_degree.size(); ++d)
        std::cout << "  " << names[d] << std::string(17 - std::string(names[d]).size(), ' ')
                  << (f.press_by_degree[d] < 0 ? "too few points" : format("%.3f", f.press_by_degree[d]))
                  << (static_cast<int>(d) == f.degree ? "   ← chosen" : "") << '\n';
    std::cout << "\n  fit RMS " << format("%.3f", f.rmse_points) << " points, expected error on a new reading "
              << format("%.3f", f.loocv_points) << " points\n";
    std::cout << "  paste into the recipe:  tilt_cal = " << format("%.5g", f.coef[0]) << ' ' << format("%.5g", f.coef[1])
              << ' ' << format("%.5g", f.coef[2]) << '\n';
    std::cout << "\n  reading   truth    corrected   residual\n";
    for (const auto& p : pts) {
        const double c = apply_calibration(f.coef, p.reading);
        std::cout << "  " << format("%.4f", p.reading) << "    " << format("%.4f", p.truth) << "   " << format("%.4f", c)
                  << "      " << format("%+.1f", (c - p.truth) * 1000) << '\n';
    }
    return 0;
}

int cmd_refract(const Args& a) {
    allow_only(a, {"og", "brix", "brix-original"});
    const double og = num(a, "og", 1.050, 1.010, 1.150);
    const double b0 = num(a, "brix-original", plato_from_sg(og) * 1.04, 2, 40);
    const double b = num(a, "brix", 0, 0, 40);
    const double fg = fg_from_refractometer(b0, b);
    std::cout << "  original " << format("%.1f", b0) << " Brix, now " << format("%.1f", b) << " Brix\n";
    std::cout << "  corrected gravity " << format("%.4f", fg) << ", ABV " << format("%.2f", abv_from_gravities(og, fg))
              << " %, apparent attenuation " << format("%.0f", 100 * (og - fg) / (og - 1)) << " %\n";
    std::cout << "  (Terrill's cubic, wort correction factor 1.04; good to about ±0.002)\n";
    return 0;
}

int cmd_bench() {
    using clk = std::chrono::steady_clock;
    auto ms_since = [](clk::time_point t) { return std::chrono::duration<double, std::milli>(clk::now() - t).count(); };
    Recipe r;
    const TempFn t19 = [](double) { return 19.0; };
    std::cout << "wortcast benchmark (single thread)\n\n";

    // 1. Integrator accuracy against a fine-step reference.
    auto t = clk::now();
    const Trajectory ref = simulate(initial_state(r), t19, 0, 14 * 24, r.k, 1.0, 0.01);
    const double ref_ms = ms_since(t);
    for (double h : {1.0, 0.5, 0.25}) {
        t = clk::now();
        const Trajectory tr = simulate(initial_state(r), t19, 0, 14 * 24, r.k, 1.0, h);
        const double ms = ms_since(t);
        double err = 0;
        for (std::size_t i = 0; i < tr.t.size(); ++i)
            err = std::max(err, std::fabs(apparent_sg(tr.x[i], r.og) - apparent_sg(ref.x[i], r.og)));
        std::cout << "  RK4 step " << format("%.2f", h) << " h   14 days in " << format("%6.2f", ms)
                  << " ms   max gravity error " << format("%.1e", err) << '\n';
    }
    std::cout << "  (reference step 0.01 h took " << format("%.1f", ref_ms) << " ms)\n\n";

    // 2. UKF + smoother on a synthetic log; particle filter as the reference.
    Recipe truth = r;
    truth.attenuation = 0.80;
    const auto log = synthesise_log(truth, t19, 96, 0.25, std::log(1.3), 0.002, 0.02, 11);
    t = clk::now();
    const TrackResult tr = track(r, log, true);
    std::cout << "  UKF + RTS smoother, " << log.size() << " readings: " << format("%.1f", ms_since(t)) << " ms, "
              << tr.outliers.size() << " spikes rejected, mean NIS " << format("%.2f", tr.mean_nis) << '\n';

    std::vector<Reading> hourly;
    for (std::size_t i = 0; i < log.size(); i += 4) hourly.push_back(log[i]);
    t = clk::now();
    const TrackResult tu = track(r, hourly, false, 0.0);
    const double ukf_ms = ms_since(t);
    std::vector<Transition> steps;
    std::vector<double> z, rv;
    double prev = 0.0;
    for (const auto& rd : hourly) {
        const double a0 = prev, a1 = rd.hours;
        steps.push_back([&r, t19, a0, a1](const Vec& x) { return integrate(x, t19, a0, a1, r.k, 0.5); });
        const Measurement m = to_measurement(rd, r);
        z.push_back(m.z);
        rv.push_back(m.var);
        prev = rd.hours;
    }
    Vec q = process_noise_per_hour();
    const Observation h = [&r](const Vec& x) { return apparent_sg(x, r.og) + x[BIAS]; };
    t = clk::now();
    const ParticleResult pf = particle_filter({initial_state(r), initial_covariance(r)}, 4000, steps, q, z, h, rv, 5,
                                              [](Vec& x) {
                                                  for (std::size_t i = 0; i < kPhysical; ++i) x[i] = std::max(0.0, x[i]);
                                              });
    std::cout << "  particle filter reference, 4000 particles, " << hourly.size() << " hourly readings: "
              << format("%.0f", ms_since(t)) << " ms (UKF on the same data: " << format("%.1f", ukf_ms) << " ms)\n";
    const Gaussian& gu = tu.final_state;
    for (auto [idx, name] : {std::pair<std::size_t, const char*>{S, "sugar g/L"}, {U, "dextrins g/L"}, {LTH, "log vigour"},
                             {BIAS, "Tilt offset"}}) {
        std::cout << "    " << name << std::string(14 - std::string(name).size(), ' ') << "UKF " << format("%9.4f", gu.m[idx])
                  << " ± " << format("%.4f", std::sqrt(gu.P(idx, idx))) << "   PF " << format("%9.4f", pf.mean[idx]) << " ± "
                  << format("%.4f", pf.sd[idx]) << "   gap " << format("%.2f", std::fabs(gu.m[idx] - pf.mean[idx]) / pf.sd[idx])
                  << " PF sd\n";
    }
    std::cout << "    truth: log vigour " << format("%.4f", std::log(1.3)) << ", Tilt offset 0.0020\n\n";

    // 3. Forecast.
    t = clk::now();
    const ForecastResult f = forecast(r, tr.final_state, tr.t_end, t19, 14 * 24, 400, 3);
    std::cout << "  forecast, 400 futures × 14 days: " << format("%.0f", ms_since(t)) << " ms; ready day "
              << format("%.1f", f.days_ready.q50) << " (90 %: " << format("%.1f", f.days_ready.q05) << "–"
              << format("%.1f", f.days_ready.q95) << ")\n";

    // 4. Planner against brute force (3 blocks, 1 C grid).
    PlanProblem p;
    p.r = r;
    p.r.blocks = 3;
    p.r.block_hours = 72;
    p.scen = scenarios_from({initial_state(r), initial_covariance(r)});
    t = clk::now();
    const PlanResult opt = optimise_plan(p);
    const double opt_ms = ms_since(t);
    t = clk::now();
    const PlanResult bf = brute_force_plan(p, 1.0);
    const double bf_ms = ms_since(t);
    std::cout << "  planner (augmented Lagrangian + SPG): " << format("%.0f", opt_ms) << " ms, " << opt.evaluations
              << " evaluations, objective " << format("%.3f", opt.eval.objective) << " d\n";
    std::cout << "  brute force 1 C grid:                 " << format("%.0f", bf_ms) << " ms, " << bf.evaluations
              << " evaluations, objective " << format("%.3f", bf.eval.objective) << " d\n";
    std::cout << "  optimiser minus grid best: " << format("%+.3f", opt.eval.objective - bf.eval.objective) << " d\n";
    return 0;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        std::cout << kUsage;
        return 2;
    }
    const std::string cmd = argv[1];
    try {
        if (cmd == "help" || cmd == "--help" || cmd == "-h") {
            std::cout << kUsage;
            return 0;
        }
        if (cmd == "bench") return cmd_bench();
        const Args a = parse_args(argc, argv, 2);
        if (cmd == "simulate") return cmd_simulate(a);
        if (cmd == "synth") return cmd_synth(a);
        if (cmd == "track") return cmd_track(a);
        if (cmd == "forecast") return cmd_forecast(a);
        if (cmd == "plan") return cmd_plan(a);
        if (cmd == "chamber") return cmd_chamber(a);
        if (cmd == "calibrate") return cmd_calibrate(a);
        if (cmd == "refract") return cmd_refract(a);
        std::cerr << "unknown command '" << cmd.substr(0, 32) << "'\n" << kUsage;
        return 2;
    } catch (const InputError& e) {
        std::cerr << "error: " << e.what() << '\n';
        return 1;
    } catch (const std::exception& e) {
        std::cerr << "internal error: " << e.what() << '\n';
        return 3;
    }
}
