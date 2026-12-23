// simulate.cpp - see simulate.hpp.
#include "simulate.hpp"

#include <algorithm>
#include <cmath>

namespace vf {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kDayOffsetSd = 1.2;  // V, day-to-day transformer voltage spread
constexpr double kFastSd = 0.4;       // V, interval-to-interval spread
}  // namespace

Feeder random_feeder(int customers, Rng& rng) {
    if (customers < 1 || customers > kMaxMeters) throw Error("customers must be 1-" + std::to_string(kMaxMeters));
    std::uniform_real_distribution<double> U(0, 1);
    Feeder f;
    f.vnom = 230;
    f.names.push_back("TX");
    f.parent.push_back(-1);
    f.r.push_back(0); f.x.push_back(0);
    // Customers mostly continue along the street from a recent one, now and
    // then branching from elsewhere: a backbone with laterals, at most six
    // spans deep as on a real 300-400 m street.
    std::vector<int> depth{0};
    for (int k = 1; k <= customers; ++k) {
        int par = 0;
        if (k > 1) {
            if (U(rng) < 0.45 && depth[static_cast<std::size_t>(k - 1)] < 6) {
                par = k - 1;
            } else {
                std::vector<int> ok;
                for (int j = 0; j < k; ++j)
                    if (depth[static_cast<std::size_t>(j)] < 6) ok.push_back(j);
                par = ok[static_cast<std::size_t>(U(rng) * static_cast<double>(ok.size())) % ok.size()];
            }
        }
        depth.push_back(depth[static_cast<std::size_t>(par)] + 1);
        char buf[16];
        (void)std::snprintf(buf, sizeof buf, "M%02d", k);
        f.names.push_back(buf);
        f.parent.push_back(par);
        double r = 0.006 + 0.018 * U(rng);          // ohm, one span or service
        f.r.push_back(r);
        f.x.push_back(r * (0.15 + 0.30 * U(rng)));  // aerial bundled cable x/r
    }
    const std::size_t n = f.names.size();
    f.var_r.assign(n, 0); f.var_x.assign(n, 0); f.cov_rx.assign(n, 0);
    validate_tree(f.parent);
    return f;
}

double tx_voltage_base(int slot, int slots_per_day) {
    // Higher around midday when upstream solar lifts the whole network.
    double h = 24.0 * slot / slots_per_day;
    return 243.0 + 2.0 * std::cos(2 * kPi * (h - 13.0) / 24.0);
}

double draw_tx_voltage(int slot, int slots_per_day, Rng& rng) {
    std::normal_distribution<double> N(0, 1);
    return tx_voltage_base(slot, slots_per_day) + kDayOffsetSd * N(rng) + kFastSd * N(rng);
}

SimResult simulate(const SimOptions& opt) {
    if (opt.days < 2 || opt.days > 365) throw Error("days must be 2-365");
    if (opt.slots_per_day < 24 || opt.slots_per_day > 288) throw Error("slots per day must be 24-288");
    if (static_cast<long>(opt.days) * opt.slots_per_day > kMaxIntervals) throw Error("too many intervals");
    if (opt.meter_sd < 0 || opt.meter_sd > 5 || opt.offset_sd < 0 || opt.offset_sd > 5) throw Error("meter noise must be 0-5 V");
    if (opt.fault_ohm < 0 || opt.fault_ohm > 5) throw Error("fault resistance must be 0-5 ohm");
    Rng rng(opt.seed);
    std::uniform_real_distribution<double> U(0, 1);
    std::normal_distribution<double> N(0, 1);
    SimResult s;
    s.truth = random_feeder(opt.customers, rng);
    Feeder& f = s.truth;
    const std::size_t n = static_cast<std::size_t>(f.n());
    int fault_node = -1;
    if (!opt.fault_meter.empty()) {
        fault_node = f.index_of(opt.fault_meter);
        if (fault_node <= 0) throw Error("fault meter '" + opt.fault_meter + "' is not on the feeder");
    }

    // Households: base load, evening and morning peaks, PV on about 60 %.
    std::vector<double> base(n), peak(n), pv(n, 0.0), offset(n), tanphi(n, 0.0);
    for (std::size_t i = 1; i < n; ++i) {
        base[i] = 0.25 + 0.5 * U(rng);
        peak[i] = 0.6 + 1.6 * U(rng);
        if (U(rng) < 0.6) pv[i] = 3.0 + 7.0 * U(rng);
        tanphi[i] = std::tan(std::acos(0.88 + 0.11 * U(rng)));  // each home's appliance mix
    }
    for (std::size_t i = 0; i < n; ++i) offset[i] = opt.offset_sd * N(rng);
    s.pv_kw = pv;

    MeterData& d = s.data;
    d.meters = f.names;
    d.slots_per_day = opt.slots_per_day;
    d.v.assign(n, {}); d.p.assign(n, {}); d.q.assign(n, {});
    double fast = 0.0, cloud_ar = 0.0;
    Feeder live = f;
    for (int day = 0; day < opt.days; ++day) {
        double day_off = kDayOffsetSd * N(rng);
        double clear = 0.3 + 0.7 * U(rng);  // how sunny the day is
        if (fault_node > 0 && opt.fault_day >= 0 && day == opt.fault_day)
            live.r[static_cast<std::size_t>(fault_node)] += opt.fault_ohm;
        for (int sl = 0; sl < opt.slots_per_day; ++sl) {
            double h = 24.0 * (sl + 0.5) / opt.slots_per_day;
            double sun = (h > 6 && h < 19) ? std::pow(std::sin(kPi * (h - 6) / 13.0), 1.3) : 0.0;
            cloud_ar = 0.8 * cloud_ar + 0.6 * N(rng) * (1 - clear);
            double shade = std::clamp(clear + cloud_ar, 0.05, 1.0);
            double evening = std::exp(-0.5 * std::pow((h - 19.0) / 1.8, 2));
            double morning = 0.6 * std::exp(-0.5 * std::pow((h - 7.5) / 1.0, 2));
            std::vector<double> pk(n, 0.0), qk(n, 0.0);
            for (std::size_t i = 1; i < n; ++i) {
                double load = (base[i] + peak[i] * (evening + morning)) * std::exp(0.35 * N(rng));
                double gen = std::min(pv[i], pv[i] * 0.85 * sun * shade * std::exp(0.05 * N(rng)));
                pk[i] = gen - load;
                qk[i] = -load * tanphi[i] * std::exp(0.4 * N(rng));  // motors come and go
            }
            fast = 0.9 * fast + std::sqrt(1 - 0.81) * kFastSd * N(rng);
            double v0 = tx_voltage_base(sl, opt.slots_per_day) + day_off + fast;
            PowerFlow pf = power_flow(live, v0, pk, qk);
            if (!pf.converged) throw Error("simulated power flow did not converge");
            d.interval.push_back(static_cast<long>(day) * opt.slots_per_day + sl);
            for (std::size_t i = 0; i < n; ++i) {
                double vm = pf.vmag[i] + offset[i] + opt.meter_sd * N(rng);
                d.v[i].push_back(std::round(vm * 10.0) / 10.0);  // meters report 0.1 V
                d.p[i].push_back(std::round(pk[i] * 1000.0) / 1000.0);
                d.q[i].push_back(std::round(qk[i] * 1000.0) / 1000.0);
            }
        }
    }
    return s;
}

}  // namespace vf
