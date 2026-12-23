// envelope.hpp - fair export limits ("dynamic operating envelopes") that keep
// every customer's voltage under the limit with a chosen probability, given
// what is and is not known about the network.
#pragma once

#include <string>
#include <vector>

#include "feeder.hpp"
#include "util.hpp"

namespace vf {

enum class Policy { Equal, Proportional };

struct EnvOptions {
    Policy policy = Policy::Proportional;  // equal = max-min fair; proportional = max sum log
    double eps = 0.05;          // allowed chance that any meter exceeds vmax
    double vmax = 253.0;        // AS 61000.3.100: 230 V +10 %
    double cap_kw = 10.0;       // largest export any customer may be offered
    double pf = 1.0;            // inverter power factor (below 1 = absorbing vars)
    double tx_limit_kw = 1e9;   // total export the transformer can take
    int corrections = 4;        // exact power-flow correction passes
    bool use_uncertainty = true;
    bool calibrate = true;      // tune z so the JOINT chance meets eps (Monte Carlo)
    int calib_draws = 2000;
    unsigned long long seed = 99;
};

// What the transformer's true voltage will be at this time of day:
// mean + sd * T(dof) + ref_sd * N(0,1). dof = 0 means Gaussian; ref_sd is the
// transformer meter's own calibration uncertainty.
struct V0Dist {
    double mean = 240, sd = 1;
    double dof = 0, ref_sd = 0;
    double variance() const;
};

// Bayesian predictive for a new day from n past days at this slot (flat
// prior): Student-t with n-1 degrees of freedom, scale s * sqrt(1 + 1/n).
V0Dist predictive_v0(double mean, double sd, int n, double ref_sd);

struct Envelope {
    std::vector<double> limit_kw;     // per node (node 0 unused)
    std::vector<double> mean_v, sd_v; // predicted voltage at the limits
    std::vector<double> correction;   // exact minus linear voltage, V
    std::vector<char> binding;        // node whose voltage limit binds
    double total_kw = 0, min_kw = 0, z = 0, z_bonferroni = 0;
    double equal_kw = 0;              // the max-min fair (equal) level
    double joint_p = -1;              // Monte Carlo joint over-voltage chance at the limits
    int rounds = 0, newton_steps = 0;
    bool calibrated = false;
    bool no_headroom = false;
};

// Export limits under per-meter chance constraints
//   mean_j(E) + z * sd_j(E) <= vmax
// starting from z = Phi^-1(1 - eps/N) (Bonferroni over the N meters).
// Equal policy: lexicographic max-min fairness by progressive filling with
// exact bisection. Proportional policy: maximise sum log E_i by a
// log-barrier interior-point method. Both are corrected for the
// linearisation by re-solving against the exact power flow, and z is then
// tightened by bisection while a Monte Carlo check of the joint chance holds.
Envelope compute_envelope(const Feeder& model, const V0Dist& v0, const EnvOptions& opt);

// The chance of at least one meter above vmax when everyone exports at
// their limit, by Monte Carlo over impedances (if `model` is uncertain)
// and transformer voltage, with the exact power flow.
struct ViolationEstimate { double p = 0, lo = 0, hi = 0; int draws = 0; double worst_v = 0; };
ViolationEstimate violation_probability(const Feeder& model, const V0Dist& v0, const std::vector<double>& export_kw,
                                        double pf, double vmax, int draws, Rng& rng);

// A hosting-capacity curve: uniform export per customer against the chance
// of over-voltage.
struct HostingPoint { double kw; ViolationEstimate v; };
std::vector<HostingPoint> hosting_curve(const Feeder& model, const V0Dist& v0, double pf, double vmax,
                                        double max_kw, int steps, int draws, Rng& rng);

// Jain's fairness index of the limits (1 = all equal).
double jain_index(const std::vector<double>& limit_kw);

}  // namespace vf
