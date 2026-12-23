// main.cpp - the voltfair command line.
#include <chrono>
#include <cmath>
#include <iostream>
#include <map>
#include <set>
#include <sstream>

#include "data.hpp"
#include "envelope.hpp"
#include "feeder.hpp"
#include "learn.hpp"
#include "report.hpp"
#include "simulate.hpp"
#include "util.hpp"
#include "validate.hpp"
#include "watch.hpp"

using namespace vf;

namespace {

const char* kUsage = R"(voltfair - fair rooftop-solar export limits learned from smart meters

usage: voltfair <command> [arguments] [options]

  simulate  --out data.csv [--truth truth.feeder] [--customers 20] [--days 28] [--seed 1]
            [--fault M07 --fault-ohm 0.12 --fault-day 14]
                                 synthetic street with known truth
  topology  data.csv [--candidates 8]
                                 learn who is fed from whom, with confidence
  fit       data.csv --out model.feeder
                                 learn the tree and every span's impedance posterior
  envelope  model.feeder data.csv [--slot 24] [--eps 0.05] [--vmax 253] [--cap 10]
            [--pf 1] [--tx-limit kW] [--policy proportional|equal] [--draws 2000]
            [--ref-sd 0.3] [--no-uncertainty] [--no-calibrate]
                                 fair chance-constrained export limits
  hosting   model.feeder data.csv [--slot 24] [--max 10] [--steps 10] [--draws 1000]
                                 chance of over-voltage against equal export
  watch     data.csv [--model model.feeder] [--alpha 0.01] [--bootstrap 500]
                                 find services whose loop impedance stepped up
  report    data.csv --out report.html [--slot 24] [--eps 0.05] [--fonts assets/fonts]
                                 everything above as one Art Deco HTML page
  validate  [--feeders 20] [--seed 1000] [--draws 1000]
                                 calibration study on synthetic feeders
  bench                          timings
)";

struct Args {
    std::vector<std::string> pos;
    std::map<std::string, std::string> opt;
    std::set<std::string> flags;
};

Args parse_args(int argc, char** argv, const std::set<std::string>& with_value, const std::set<std::string>& flags) {
    Args a;
    for (int i = 2; i < argc; ++i) {
        std::string s = argv[i];
        if (s.size() > 4096) throw Error("argument too long");
        if (s.rfind("--", 0) == 0) {
            std::string k = s.substr(2);
            if (flags.count(k)) { a.flags.insert(k); continue; }
            if (!with_value.count(k)) throw Error("unknown option --" + k.substr(0, 40));
            if (i + 1 >= argc) throw Error("--" + k + " needs a value");
            if (a.opt.count(k)) throw Error("--" + k + " given twice");
            a.opt[k] = argv[++i];
        } else {
            a.pos.push_back(s);
        }
    }
    return a;
}

double optd(const Args& a, const std::string& k, double def) { return a.opt.count(k) ? parse_double(a.opt.at(k), "--" + k) : def; }
long optl(const Args& a, const std::string& k, long def, long lo, long hi) {
    return a.opt.count(k) ? parse_long(a.opt.at(k), "--" + k, lo, hi) : def;
}
std::string opts(const Args& a, const std::string& k, const std::string& def) { return a.opt.count(k) ? a.opt.at(k) : def; }

void need_pos(const Args& a, std::size_t n, const std::string& what) {
    if (a.pos.size() != n) throw Error("expected " + what);
}

MeterData load_data(const std::string& path) { return parse_meter_csv(read_file_bounded(path), 48); }

EnvOptions env_options(const Args& a) {
    EnvOptions e;
    e.eps = optd(a, "eps", 0.05);
    e.vmax = optd(a, "vmax", 253);
    e.cap_kw = optd(a, "cap", 10);
    e.pf = optd(a, "pf", 1.0);
    e.tx_limit_kw = optd(a, "tx-limit", 1e9);
    e.use_uncertainty = !a.flags.count("no-uncertainty");
    e.calibrate = !a.flags.count("no-calibrate");
    std::string pol = opts(a, "policy", "proportional");
    if (pol == "equal") e.policy = Policy::Equal;
    else if (pol == "proportional") e.policy = Policy::Proportional;
    else throw Error("--policy must be equal or proportional");
    return e;
}

int slot_of(const Args& a) { return static_cast<int>(optl(a, "slot", 24, 0, 47)); }

std::string hhmm(int slot) {
    char b[16];
    (void)std::snprintf(b, sizeof b, "%02d:%02d", slot / 2, (slot % 2) * 30);
    return b;
}

int cmd_simulate(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"out", "truth", "customers", "days", "seed", "fault", "fault-ohm", "fault-day", "meter-sd", "offset-sd"}, {});
    need_pos(a, 0, "no positional arguments");
    if (!a.opt.count("out")) throw Error("simulate needs --out data.csv");
    SimOptions so;
    so.customers = static_cast<int>(optl(a, "customers", 20, 1, 60));
    so.days = static_cast<int>(optl(a, "days", 28, 2, 365));
    so.seed = static_cast<unsigned long long>(optl(a, "seed", 1, 0, 1000000000L));
    so.meter_sd = optd(a, "meter-sd", 0.1);
    so.offset_sd = optd(a, "offset-sd", 0.3);
    so.fault_meter = opts(a, "fault", "");
    so.fault_ohm = optd(a, "fault-ohm", so.fault_meter.empty() ? 0.0 : 0.12);
    so.fault_day = static_cast<int>(optl(a, "fault-day", so.days / 2, 0, so.days - 1));
    SimResult s = simulate(so);
    write_file_safe(a.opt["out"], meter_csv(s.data));
    if (a.opt.count("truth")) write_file_safe(a.opt["truth"], feeder_to_text(s.truth, "true network (synthetic)"));
    std::cout << "wrote " << s.data.T() << " intervals x " << s.data.n() << " meters to " << a.opt["out"] << "\n";
    return 0;
}

int cmd_topology(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"candidates", "truth"}, {});
    need_pos(a, 1, "one data file");
    MeterData d = load_data(a.pos[0]);
    LearnOptions lo;
    lo.candidates = static_cast<int>(optl(a, "candidates", 8, 1, kMaxMeters));
    LearnWatch lw = learn_and_watch(d, 230.0, lo, WatchOptions{});
    const LearnResult& L = lw.learned;
    std::vector<std::string> note(static_cast<std::size_t>(d.n()));
    for (int i = 1; i < d.n(); ++i) {
        auto ii = static_cast<std::size_t>(i);
        note[ii] = fmt(100 * L.confidence[ii], 1) + "% sure";
        if (L.confidence[ii] < 0.9 && L.runner_up[ii] >= 0) note[ii] += " (else from " + d.meters[static_cast<std::size_t>(L.runner_up[ii])] + ")";
        if (L.mst_parent[ii] != L.parent[ii]) note[ii] += "  [moved by search]";
        for (const auto& st : L.steps)
            if (st.edge == i) note[ii] += "  [resistance step from day " + std::to_string(st.first_day) + "]";
    }
    std::cout << "Learned feeder (" << d.n() - 1 << " meters, " << d.T() << " intervals";
    if (d.dropped_intervals) std::cout << ", " << d.dropped_intervals << " incomplete intervals skipped";
    std::cout << ")\n\n" << draw_tree(L.model, note) << "\n";
    std::cout << "stage 1  spanning tree of voltage-difference variance\n"
              << "stage 2  per-span Bayesian search: " << L.moves << " moves, log evidence " << fmt(L.mst_score, 1) << " -> "
              << fmt(L.score, 1) << "\n";
    if (L.refined)
        std::cout << "stage 3  joint-model search: " << L.refine_moves << " moves, joint log evidence " << fmt(L.joint_score, 1)
                  << (lw.rounds > 1 ? " (" + std::to_string(lw.rounds) + " rounds with the step test)" : std::string()) << "\n";
    else
        std::cout << "stage 3  skipped (more than " << lo.refine_max_meters << " meters)\n";
    if (a.opt.count("truth")) {
        Feeder t = parse_feeder(read_file_bounded(a.opt["truth"], 1 << 20));
        int ok = 0;
        for (int i = 1; i < t.n(); ++i) {
            int li = L.model.index_of(t.names[static_cast<std::size_t>(i)]);
            if (li < 0) throw Error("truth has a meter the data lacks");
            int tp = t.parent[static_cast<std::size_t>(i)];
            ok += L.model.names[static_cast<std::size_t>(L.parent[static_cast<std::size_t>(li)])] == t.names[static_cast<std::size_t>(tp)];
        }
        std::vector<int> tp(static_cast<std::size_t>(d.n()), -1);
        for (int i = 1; i < t.n(); ++i)
            tp[static_cast<std::size_t>(d.index_of(t.names[static_cast<std::size_t>(i)]))] =
                d.index_of(t.names[static_cast<std::size_t>(t.parent[static_cast<std::size_t>(i)])]);
        std::cout << "against the truth: " << ok << "/" << t.n() - 1 << " parents right; joint log evidence of the true tree "
                  << fmt(joint_fit(d, tp, lo.joint, false, L.steps).log_evidence, 1) << "\n";
    }
    return 0;
}

int cmd_fit(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"out", "candidates"}, {});
    need_pos(a, 1, "one data file");
    if (!a.opt.count("out")) throw Error("fit needs --out model.feeder");
    MeterData d = load_data(a.pos[0]);
    LearnOptions lo;
    lo.candidates = static_cast<int>(optl(a, "candidates", 8, 1, kMaxMeters));
    LearnWatch lw = learn_and_watch(d, 230.0, lo, WatchOptions{});
    const LearnResult& L = lw.learned;
    for (const auto& st : L.steps)
        std::cout << "note: " << d.meters[static_cast<std::size_t>(st.edge)] << "'s loop resistance stepped up on day " << st.first_day
                  << "; the model describes the network as it is now (see 'voltfair watch')\n";
    if (!L.steps.empty()) std::cout << "\n";
    std::vector<std::vector<std::string>> rows;
    for (int v : topo_order(L.parent)) {
        if (v == 0) continue;
        auto i = static_cast<std::size_t>(v);
        const auto& f = L.fits[i];
        const Feeder& M = L.model;
        const double sr = std::sqrt(M.var_r[i]), sx = std::sqrt(M.var_x[i]);
        rows.push_back({d.meters[i], d.meters[static_cast<std::size_t>(L.parent[i])], fmt(100 * L.confidence[i], 1) + "%", fmt(M.r[i], 4),
                        fmt(M.r[i] - 1.645 * sr, 4) + " - " + fmt(M.r[i] + 1.645 * sr, 4), fmt(M.x[i], 4),
                        fmt(M.x[i] - 1.645 * sx, 4) + " - " + fmt(M.x[i] + 1.645 * sx, 4), fmt(f.mean[0], 2)});
    }
    std::cout << text_table({"meter", "fed from", "sure", "R ohm", "90% interval", "X ohm", "90% interval", "offset V"}, rows,
                            {false, false, true, true, true, true, true, true});
    std::cout << "meter noise " << fmt(L.fits.size() > 1 ? L.fits[1].sigma : 0.0, 3) << " V; offsets are relative to the transformer meter\n";
    write_file_safe(a.opt["out"], feeder_to_text(L.model, "learned from " + std::to_string(d.T()) + " intervals; sd and corr are posterior"));
    std::cout << "\nwrote " << a.opt["out"] << "\n";
    return 0;
}

struct Loaded { Feeder model; MeterData data; SlotStats v0; };

Loaded load_model_and_data(const Args& a, int slot) {
    need_pos(a, 2, "a model file and a data file");
    Loaded l{parse_feeder(read_file_bounded(a.pos[0], 1 << 20)), load_data(a.pos[1]), {}};
    l.data = align_to(l.data, l.model);
    l.v0 = tx_voltage_at_slot(l.data, slot);
    return l;
}

int cmd_envelope(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"slot", "eps", "vmax", "cap", "pf", "tx-limit", "draws", "seed", "csv", "policy", "ref-sd"}, {"no-uncertainty", "no-calibrate"});
    int slot = slot_of(a);
    Loaded l = load_model_and_data(a, slot);
    EnvOptions eo = env_options(a);
    V0Dist v0 = predictive_v0(l.v0.mean, l.v0.sd, l.v0.count, optd(a, "ref-sd", 0.3));
    Envelope E = compute_envelope(l.model, v0, eo);
    int draws = static_cast<int>(optl(a, "draws", 2000, 50, 200000));
    Rng rng(static_cast<unsigned long long>(optl(a, "seed", 11, 0, 1000000000L)));
    std::cout << "Export limits for " << hhmm(slot) << " (transformer " << fmt(v0.mean, 1) << " ± " << fmt(std::sqrt(v0.variance()), 2) << " V over "
              << l.v0.count << " days; limit " << fmt(eo.vmax, 0) << " V; at most " << fmt(100 * eo.eps, 1)
              << "% chance any meter goes over)\n";
    std::cout << "policy " << (eo.policy == Policy::Equal ? "equal (max-min fair)" : "proportional (max sum of log export)")
              << "; z " << fmt(E.z, 2) << (E.calibrated ? " (tuned from Bonferroni " + fmt(E.z_bonferroni, 2) + " by a joint Monte Carlo check)" : "")
              << "; equal share would be " << fmt(E.equal_kw, 2) << " kW each";
    if (E.newton_steps > 0) std::cout << "; " << E.newton_steps << " interior-point Newton steps";
    std::cout << "\n\n";
    if (E.no_headroom) std::cout << "No headroom: the voltage is already too close to the limit before anyone exports.\n\n";
    std::vector<std::string> labels;
    std::vector<double> vals;
    std::vector<std::vector<std::string>> rows;
    for (int v : topo_order(l.model.parent)) {
        if (v == 0) continue;
        auto i = static_cast<std::size_t>(v);
        labels.push_back(l.model.names[i]);
        vals.push_back(E.limit_kw[i]);
        rows.push_back({l.model.names[i], fmt(E.limit_kw[i], 2), fmt(E.mean_v[i], 2), fmt(E.sd_v[i], 2), fmt(E.correction[i], 3),
                        E.binding[i] ? "limit" : ""});
    }
    std::cout << text_bars(labels, vals, eo.cap_kw, 40, 5.0, "kW") << "\n";
    std::cout << text_table({"meter", "limit kW", "mean V", "sd V", "AC corr V", "binds"}, rows, {false, true, true, true, true, false});
    std::vector<double> fixed(static_cast<std::size_t>(l.model.n()), 5.0);
    fixed[0] = 0;
    ViolationEstimate vf_ = violation_probability(l.model, v0, E.limit_kw, eo.pf, eo.vmax, draws, rng);
    ViolationEstimate vs = violation_probability(l.model, v0, fixed, eo.pf, eo.vmax, draws, rng);
    const double n = l.model.n() - 1;
    std::cout << "\n"
              << text_table({"rule", "total kW", "smallest kW", "Jain", "P(over-voltage)", "95% interval"},
                            {{"fixed 5 kW", fmt(5 * n, 1), "5.00", "1.000", fmt(100 * vs.p, 1) + "%",
                              fmt(100 * vs.lo, 1) + "-" + fmt(100 * vs.hi, 1) + "%"},
                             {"Voltfair", fmt(E.total_kw, 1), fmt(E.min_kw, 2), fmt(jain_index(E.limit_kw), 3), fmt(100 * vf_.p, 1) + "%",
                              fmt(100 * vf_.lo, 1) + "-" + fmt(100 * vf_.hi, 1) + "%"}},
                            {false, true, true, true, true, true});
    std::cout << "(" << draws << " Monte Carlo draws of impedances and transformer voltage, exact AC power flow)\n";
    if (a.opt.count("csv")) {
        std::ostringstream o;
        o << "meter,limit_kw\n";
        for (int i = 1; i < l.model.n(); ++i) o << l.model.names[static_cast<std::size_t>(i)] << "," << fmt(E.limit_kw[static_cast<std::size_t>(i)], 3) << "\n";
        write_file_safe(a.opt["csv"], o.str());
    }
    return 0;
}

int cmd_hosting(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"slot", "max", "steps", "draws", "vmax", "pf", "seed", "eps", "ref-sd"}, {});
    int slot = slot_of(a);
    Loaded l = load_model_and_data(a, slot);
    double vmax = optd(a, "vmax", 253), pf = optd(a, "pf", 1.0), eps = optd(a, "eps", 0.05);
    if (pf < 0.8 || pf > 1) throw Error("--pf must be 0.8-1");
    Rng rng(static_cast<unsigned long long>(optl(a, "seed", 5, 0, 1000000000L)));
    auto hp = hosting_curve(l.model, predictive_v0(l.v0.mean, l.v0.sd, l.v0.count, optd(a, "ref-sd", 0.3)), pf, vmax, optd(a, "max", 10), static_cast<int>(optl(a, "steps", 10, 2, 200)),
                            static_cast<int>(optl(a, "draws", 1000, 50, 100000)), rng);
    std::vector<double> x, y;
    std::vector<std::vector<std::string>> rows;
    double first_over = -1;
    for (const auto& p : hp) {
        x.push_back(p.kw);
        y.push_back(p.v.p);
        rows.push_back({fmt(p.kw, 1), fmt(100 * p.v.p, 1) + "%", fmt(100 * p.v.lo, 1) + "-" + fmt(100 * p.v.hi, 1) + "%", fmt(p.v.worst_v, 1)});
        if (first_over < 0 && p.v.p > eps) first_over = p.kw;
    }
    std::cout << "Equal export for everyone at " << hhmm(slot) << ": chance that any meter exceeds " << fmt(vmax, 0) << " V\n\n";
    std::cout << text_curve(x, y, eps, "kW each", "P(over-voltage)") << "\n";
    std::cout << text_table({"kW each", "P(over)", "95% interval", "worst V seen"}, rows, {true, true, true, true});
    if (first_over >= 0) std::cout << "\nThe " << fmt(100 * eps, 0) << "% target is first exceeded at " << fmt(first_over, 1) << " kW each.\n";
    return 0;
}

int cmd_watch(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"model", "alpha", "bootstrap", "seed"}, {});
    need_pos(a, 1, "one data file");
    MeterData d = load_data(a.pos[0]);
    Feeder model;
    if (a.opt.count("model")) model = parse_feeder(read_file_bounded(a.opt["model"], 1 << 20));
    else model = learn_and_watch(d, 230.0, LearnOptions{}, WatchOptions{}).learned.model;
    WatchOptions wo;
    wo.alpha = optd(a, "alpha", 0.01);
    wo.bootstrap = static_cast<int>(optl(a, "bootstrap", 500, 20, 20000));
    wo.seed = static_cast<unsigned long long>(optl(a, "seed", 7, 0, 1000000000L));
    WatchResult w = watch_neutrals(d, model, wo);
    std::vector<std::vector<std::string>> rows;
    for (int v : topo_order(model.parent)) {
        if (v == 0) continue;
        const auto& e = w.edges[static_cast<std::size_t>(v)];
        rows.push_back({model.names[static_cast<std::size_t>(v)], fmt(e.stat, 1), e.day >= 0 ? std::to_string(e.day) : "-", fmt(e.r_before, 4),
                        fmt(e.r_after, 4), e.alarm ? "ALARM" : ""});
    }
    std::cout << "Step-increase test on every span over " << w.days << " days (threshold " << fmt(w.threshold, 1)
              << ", family-wise false-alarm rate " << fmt(100 * wo.alpha, 1) << "%)\n\n";
    std::cout << text_table({"meter", "GLR", "from day", "R before", "R after", ""}, rows, {false, true, true, true, true, false});
    int alarms = 0;
    for (const auto& e : w.edges)
        if (e.alarm) {
            ++alarms;
            std::cout << "\n" << model.names[static_cast<std::size_t>(e.node)] << ": loop resistance rose by about "
                      << fmt(e.r_after - e.r_before, 3) << " ohm from day " << e.day
                      << ". Check this service's neutral connection.";
        }
    if (alarms) std::cout << "\n";
    else std::cout << "\nNo span shows a step increase.\n";
    return alarms ? 3 : 0;
}

int cmd_report(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"out", "slot", "eps", "vmax", "cap", "pf", "tx-limit", "fonts", "title", "draws", "policy", "ref-sd"}, {});
    need_pos(a, 1, "one data file");
    if (!a.opt.count("out")) throw Error("report needs --out report.html");
    int slot = slot_of(a);
    MeterData d = load_data(a.pos[0]);
    LearnOptions lo;
    LearnWatch lw = learn_and_watch(d, 230.0, lo, WatchOptions{});
    const LearnResult& L = lw.learned;
    const WatchResult& w = lw.watch;
    MeterData da = align_to(d, L.model);
    SlotStats s = tx_voltage_at_slot(da, slot);
    V0Dist v0 = predictive_v0(s.mean, s.sd, s.count, optd(a, "ref-sd", 0.3));
    EnvOptions eo = env_options(a);
    Envelope fair = compute_envelope(L.model, v0, eo);
    EnvOptions ep = eo;
    ep.use_uncertainty = false;
    Envelope plug = compute_envelope(L.model, v0, ep);
    Rng rng(42);
    int draws = static_cast<int>(optl(a, "draws", 2000, 50, 100000));
    ReportInput in;
    in.title = opts(a, "title", "Feeder report");
    if (in.title.size() > 120) throw Error("--title is too long");
    in.data = &da;
    in.learned = &L;
    in.fair = &fair;
    in.plugin = &plug;
    in.watch = &w;
    in.env = eo;
    in.v0 = s;
    in.slot = slot;
    std::vector<double> fixed(static_cast<std::size_t>(L.model.n()), 5.0);
    fixed[0] = 0;
    in.fair_check = violation_probability(L.model, v0, fair.limit_kw, eo.pf, eo.vmax, draws, rng);
    in.plugin_check = violation_probability(L.model, v0, plug.limit_kw, eo.pf, eo.vmax, draws, rng);
    in.static_check = violation_probability(L.model, v0, fixed, eo.pf, eo.vmax, draws, rng);
    in.hosting = hosting_curve(L.model, v0, eo.pf, eo.vmax, std::min(eo.cap_kw, std::max(2.0, 4.0 * fair.equal_kw)), 20, draws / 2, rng);
    std::string fonts = opts(a, "fonts", "assets/fonts");
    try {
        in.font_display = read_file_bounded(fonts + "/anton.woff2", 1 << 20);
        in.font_body = read_file_bounded(fonts + "/montserrat.woff2", 1 << 20);
    } catch (const Error& e) {
        std::cerr << "note: fonts not embedded (" << e.what() << "); the page falls back to system fonts\n";
        in.font_display.clear();
        in.font_body.clear();
    }
    write_file_safe(a.opt["out"], html_report(in));
    std::cout << "wrote " << a.opt["out"] << "\n";
    return 0;
}

int cmd_validate(int argc, char** argv) {
    Args a = parse_args(argc, argv, {"feeders", "seed", "draws", "days"}, {"quiet"});
    need_pos(a, 0, "no positional arguments");
    ValidateOptions vo;
    vo.feeders = static_cast<int>(optl(a, "feeders", 20, 1, 500));
    vo.seed = static_cast<unsigned long long>(optl(a, "seed", 1000, 0, 1000000000L));
    vo.draws = static_cast<int>(optl(a, "draws", 1000, 50, 100000));
    vo.days = static_cast<int>(optl(a, "days", 28, 8, 120));
    vo.quiet = a.flags.count("quiet") > 0;
    std::cout << run_validation(vo);
    return 0;
}

int cmd_bench(int argc, char** argv) {
    Args a = parse_args(argc, argv, {}, {});
    need_pos(a, 0, "no positional arguments");
    using clk = std::chrono::steady_clock;
    auto ms = [](clk::time_point t0) { return std::chrono::duration<double, std::milli>(clk::now() - t0).count(); };
    std::vector<std::vector<std::string>> rows;
    for (int n : {10, 20, 40, 60}) {
        SimOptions so;
        so.customers = n;
        so.seed = 77;
        auto t0 = clk::now();
        SimResult s = simulate(so);
        double t_sim = ms(t0);
        t0 = clk::now();
        LearnResult L = learn_feeder(s.data, 230, LearnOptions{});
        double t_learn = ms(t0);
        SlotStats st = tx_voltage_at_slot(s.data, 24);
        t0 = clk::now();
        V0Dist bv = predictive_v0(st.mean, st.sd, st.count, 0.3);
        Envelope E = compute_envelope(L.model, bv, EnvOptions{});
        double t_env = ms(t0);
        t0 = clk::now();
        Rng rng(1);
        violation_probability(L.model, bv, E.limit_kw, 1.0, 253, 1000, rng);
        double t_mc = ms(t0);
        t0 = clk::now();
        watch_neutrals(s.data, L.model, WatchOptions{});
        double t_watch = ms(t0);
        rows.push_back({std::to_string(n), std::to_string(s.data.T()), fmt(t_sim, 0), fmt(t_learn, 0), fmt(t_env, 1), fmt(t_mc, 0), fmt(t_watch, 0)});
    }
    std::cout << text_table({"meters", "intervals", "simulate ms", "learn ms", "envelope ms", "1000 AC checks ms", "watch ms"}, rows,
                            {true, true, true, true, true, true, true});
    return 0;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2) { std::cerr << kUsage; return 2; }
    const std::string cmd = argv[1];
    try {
        if (cmd == "simulate") return cmd_simulate(argc, argv);
        if (cmd == "topology") return cmd_topology(argc, argv);
        if (cmd == "fit") return cmd_fit(argc, argv);
        if (cmd == "envelope") return cmd_envelope(argc, argv);
        if (cmd == "hosting") return cmd_hosting(argc, argv);
        if (cmd == "watch") return cmd_watch(argc, argv);
        if (cmd == "report") return cmd_report(argc, argv);
        if (cmd == "validate") return cmd_validate(argc, argv);
        if (cmd == "bench") return cmd_bench(argc, argv);
        if (cmd == "-h" || cmd == "--help" || cmd == "help") { std::cout << kUsage; return 0; }
        std::cerr << "unknown command '" << cmd.substr(0, 40) << "'\n\n" << kUsage;
        return 2;
    } catch (const Error& e) {
        std::cerr << "voltfair: " << e.what() << "\n";
        return 1;
    } catch (const std::bad_alloc&) {
        std::cerr << "voltfair: out of memory\n";
        return 1;
    } catch (const std::exception& e) {
        std::cerr << "voltfair: internal error: " << e.what() << "\n";
        return 1;
    }
}
