// validate.cpp - see validate.hpp.
#include "validate.hpp"

#include <algorithm>
#include <cmath>
#include <iostream>
#include <sstream>

#include "envelope.hpp"
#include "learn.hpp"
#include "report.hpp"
#include "simulate.hpp"
#include "watch.hpp"

namespace vf {

namespace {
struct MethodTally {
    std::vector<double> p, total, minkw, jain;
    int over = 0;  // feeders whose true over-voltage chance exceeds 2 * eps
};
}  // namespace

std::string run_validation(const ValidateOptions& opt) {
    if (opt.feeders < 1 || opt.feeders > 500) throw Error("feeders must be 1-500");
    if (opt.draws < 50 || opt.draws > 100000) throw Error("draws must be 50-100000");
    const int slot = 24;  // noon, when rooftop solar peaks
    int nodes = 0, nodes_ok = 0, mst_ok = 0, trees_ok = 0, mst_trees_ok = 0;
    int cov_r = 0, cov_x = 0, cov_n = 0, cov_fault_n = 0;
    std::vector<double> rel_err;
    MethodTally st, plug, fair, orac;
    int faulty = 0, detected = 0, dated = 0, clean = 0, false_alarm = 0, spans_clean = 0, span_false = 0;
    std::vector<double> fault_err, p_tree_ok, p_tree_bad;
    Rng mc(opt.seed ^ 0x9e3779b97f4a7c15ULL);
    for (int k = 0; k < opt.feeders; ++k) {
        SimOptions so;
        so.seed = opt.seed + static_cast<unsigned long long>(k);
        so.customers = 10 + (k * 7) % 21;
        so.days = opt.days;
        // Every second feeder gets a degrading connection on a random span halfway through.
        bool fault = k % 2 == 1;
        Rng pick(so.seed * 31 + 7);
        SimResult sim0 = simulate(so);
        int fault_node = -1;
        if (fault) {
            fault_node = 1 + static_cast<int>(pick() % static_cast<unsigned long long>(sim0.truth.n() - 1));
            so.fault_meter = sim0.truth.names[static_cast<std::size_t>(fault_node)];
            so.fault_ohm = opt.fault_ohm;
            so.fault_day = opt.days / 2;
        }
        SimResult sim = fault ? simulate(so) : sim0;
        Feeder now = sim.truth;
        if (fault) now.r[static_cast<std::size_t>(fault_node)] += opt.fault_ohm;

        LearnOptions lo;
        WatchOptions wo;
        wo.seed = so.seed;
        LearnWatch lw = learn_and_watch(sim.data, 230.0, lo, wo);
        LearnResult& L = lw.learned;
        const WatchResult& w = lw.watch;
        int ok = 0, mok = 0;
        for (int i = 1; i < sim.truth.n(); ++i) {
            ok += L.parent[static_cast<std::size_t>(i)] == sim.truth.parent[static_cast<std::size_t>(i)];
            mok += L.mst_parent[static_cast<std::size_t>(i)] == sim.truth.parent[static_cast<std::size_t>(i)];
        }
        nodes += sim.truth.n() - 1;
        nodes_ok += ok;
        mst_ok += mok;
        trees_ok += ok == sim.truth.n() - 1;
        mst_trees_ok += mok == sim.truth.n() - 1;
        // Neutral watch.
        int learned_fault = fault ? L.model.index_of(so.fault_meter) : -1;
        for (int i = 1; i < L.model.n(); ++i) {
            const auto& e = w.edges[static_cast<std::size_t>(i)];
            if (i == learned_fault) {
                ++faulty;
                detected += e.alarm;
                if (e.alarm && std::abs(e.day - so.fault_day) <= 1) ++dated;
                if (e.alarm) fault_err.push_back(e.r_after - e.r_before - opt.fault_ohm);
            } else {
                ++spans_clean;
                span_false += e.alarm;
            }
        }
        if (!fault) {
            ++clean;
            bool any = false;
            for (const auto& e : w.edges) any = any || e.alarm;
            false_alarm += any;
        }

        for (int i = 1; i < sim.truth.n(); ++i) {
            auto ii = static_cast<std::size_t>(i);
            if (L.parent[ii] != sim.truth.parent[ii]) continue;
            // Only spans whose whole subtree was learned right have a defined truth.
            bool sub_ok = true;
            for (int j = 1; j < sim.truth.n(); ++j)
                if (in_subtree(sim.truth.parent, j, i) != in_subtree(L.parent, j, i)) sub_ok = false;
            if (!sub_ok) continue;
            const Feeder& m = L.model;
            cov_n++;
            if (fault) ++cov_fault_n;
            cov_r += std::fabs(m.r[ii] - now.r[ii]) <= 1.645 * std::sqrt(m.var_r[ii]);
            cov_x += std::fabs(m.x[ii] - now.x[ii]) <= 1.645 * std::sqrt(m.var_x[ii]);
            rel_err.push_back(std::fabs(m.r[ii] - now.r[ii]) / now.r[ii]);
        }

        // Envelopes at noon; truth judged with the exact power flow on the real network.
        SlotStats s = tx_voltage_at_slot(sim.data, slot);
        V0Dist emp = predictive_v0(s.mean, s.sd, s.count, 0.3);
        V0Dist truth_v0{tx_voltage_base(slot, 48), std::sqrt(1.2 * 1.2 + 0.4 * 0.4)};
        EnvOptions eo;
        eo.eps = opt.eps;
        Envelope ef = compute_envelope(L.model, emp, eo);
        EnvOptions ep = eo;
        ep.use_uncertainty = false;
        Envelope eplug = compute_envelope(L.model, emp, ep);
        Envelope eor = compute_envelope(now, truth_v0, eo);
        // The learned model names nodes in data order; map limits onto the true network by name.
        auto to_truth = [&](const std::vector<double>& lim) {
            std::vector<double> out(static_cast<std::size_t>(now.n()), 0.0);
            for (int i = 1; i < now.n(); ++i) out[static_cast<std::size_t>(i)] = lim[static_cast<std::size_t>(L.model.index_of(now.names[static_cast<std::size_t>(i)]))];
            return out;
        };
        std::vector<double> fixed(static_cast<std::size_t>(now.n()), 5.0);
        fixed[0] = 0;
        auto tally = [&](MethodTally& t, const std::vector<double>& lim) {
            ViolationEstimate v = violation_probability(now, truth_v0, lim, 1.0, eo.vmax, opt.draws, mc);
            t.p.push_back(v.p);
            double tot = 0, mn = 1e300;
            for (std::size_t i = 1; i < lim.size(); ++i) { tot += lim[i]; mn = std::min(mn, lim[i]); }
            t.total.push_back(tot);
            t.minkw.push_back(mn);
            t.jain.push_back(jain_index(lim));
            t.over += v.p > 2 * opt.eps;
        };
        tally(st, fixed);
        tally(plug, to_truth(eplug.limit_kw));
        tally(fair, to_truth(ef.limit_kw));
        (ok == sim.truth.n() - 1 ? p_tree_ok : p_tree_bad).push_back(fair.p.back());
        tally(orac, eor.limit_kw);

        if (!opt.quiet)
            std::cerr << "feeder " << (k + 1) << "/" << opt.feeders << ": " << sim.truth.n() - 1 << " meters, " << ok
                      << " parents right (spanning tree " << mok << "), P(over) fixed " << fmt(st.p.back(), 3) << " voltfair "
                      << fmt(fair.p.back(), 3) << " oracle " << fmt(orac.p.back(), 3) << ", v0 " << fmt(emp.mean, 2) << "/"
                      << fmt(truth_v0.mean, 2) << " sd " << fmt(emp.sd, 2) << (fault ? " fault" : "") << "\n";
    }
    auto avg = [](const std::vector<double>& v) { return mean(v); };
    std::ostringstream o;
    double lo, hi;
    o << "Validation on " << opt.feeders << " synthetic feeders (" << nodes << " meters, " << opt.days
      << " days of half-hour data each, exact AC power flow, 0.1 V meter rounding, calibration offsets)\n\n";
    o << "Topology (which meter is fed from which)\n";
    o << text_table({"method", "parents right", "whole tree right"},
                    {{"spanning tree of voltage-difference variance", fmt(100.0 * mst_ok / nodes, 1) + "%",
                      std::to_string(mst_trees_ok) + "/" + std::to_string(opt.feeders)},
                     {"+ Bayesian structure search (Voltfair)", fmt(100.0 * nodes_ok / nodes, 1) + "%",
                      std::to_string(trees_ok) + "/" + std::to_string(opt.feeders)}},
                    {false, true, true});
    std::sort(rel_err.begin(), rel_err.end());
    o << "\nImpedance posterior (" << cov_n << " spans with the right subtree, " << cov_fault_n
      << " of them on feeders with a fault, judged against the network as it is after the fault)\n";
    wilson(cov_r, cov_n, 1.96, lo, hi);
    o << "  90% intervals for R contain the truth: " << fmt(100.0 * cov_r / std::max(1, cov_n), 1) << "% (95% CI " << fmt(100 * lo, 1)
      << "-" << fmt(100 * hi, 1) << "%)\n";
    wilson(cov_x, cov_n, 1.96, lo, hi);
    o << "  90% intervals for X contain the truth: " << fmt(100.0 * cov_x / std::max(1, cov_n), 1) << "% (95% CI " << fmt(100 * lo, 1)
      << "-" << fmt(100 * hi, 1) << "%)\n";
    o << "  median relative error of R: " << fmt(100 * quantile_sorted(rel_err, 0.5), 1) << "%, 90th percentile "
      << fmt(100 * quantile_sorted(rel_err, 0.9), 1) << "%\n";
    o << "\nExport limits at noon, judged on the TRUE network (target: chance of any meter above 253 V <= " << fmt(100 * opt.eps, 0)
      << "%)\n";
    auto line = [&](const std::string& name, const MethodTally& t) {
        return std::vector<std::string>{name, fmt(100 * avg(t.p), 1) + "%", std::to_string(t.over) + "/" + std::to_string(opt.feeders),
                                        fmt(avg(t.total), 1), fmt(avg(t.minkw), 2), fmt(avg(t.jain), 3)};
    };
    o << text_table({"method", "mean P(over-voltage)", "feeders > 2x target", "total kW", "smallest kW", "Jain fairness"},
                    {line("fixed 5 kW per customer", st), line("best guess, no uncertainty", plug), line("Voltfair", fair),
                     line("oracle (true network)", orac)},
                    {false, true, true, true, true, true});
    double ratio = 0;
    for (std::size_t i = 0; i < fair.total.size(); ++i) ratio += orac.total[i] > 0 ? fair.total[i] / orac.total[i] : 1.0;
    auto se = [](const std::vector<double>& v) { return v.size() > 1 ? stdev(v) / std::sqrt(static_cast<double>(v.size())) : 0.0; };
    o << "  Voltfair mean P(over-voltage) " << fmt(100 * avg(fair.p), 1) << "% +/- " << fmt(196 * se(fair.p), 1)
      << " (95% CI over feeders); " << fmt(100 * avg(p_tree_ok), 1) << "% on the " << p_tree_ok.size()
      << " feeders whose tree was learned exactly, " << (p_tree_bad.empty() ? std::string("n/a") : fmt(100 * avg(p_tree_bad), 1) + "%")
      << " on the other " << p_tree_bad.size() << ".\n";
    o << "  Voltfair gives " << fmt(100 * ratio / static_cast<double>(fair.total.size()), 1)
      << "% of the oracle's total export on average.\n";
    o << "\nNeutral watch (loop resistance +" << fmt(opt.fault_ohm, 2) << " ohm on one random span from day " << opt.days / 2
      << " in every second feeder)\n";
    wilson(detected, faulty, 1.96, lo, hi);
    o << "  detected: " << detected << "/" << faulty << " (95% CI " << fmt(100 * lo, 0) << "-" << fmt(100 * hi, 0)
      << "%), dated within one day: " << dated << "/" << faulty << "\n";
    std::sort(fault_err.begin(), fault_err.end());
    if (!fault_err.empty())
        o << "  size of the step, estimate minus truth: median " << fmt(quantile_sorted(fault_err, 0.5), 4) << " ohm\n";
    o << "  feeders with any false alarm: " << false_alarm << "/" << clean << "; false alarms per healthy span: " << span_false << "/"
      << spans_clean << "\n";
    return o.str();
}

}  // namespace vf
