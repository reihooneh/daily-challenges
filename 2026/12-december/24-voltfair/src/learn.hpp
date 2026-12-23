// learn.hpp - learning the feeder from smart-meter data alone:
// a Chow-Liu-style spanning tree of voltage differences as the start,
// then Bayesian structure search with a decomposable conjugate score,
// and the posterior of every span's resistance and reactance.
#pragma once

#include <array>
#include <vector>

#include "data.hpp"
#include "feeder.hpp"

namespace vf {

// Normal-inverse-gamma prior for one span's regression
//   v_child - v_parent = c + r * P/v_parent + x * Q/v_parent + noise,
// with coefficients (c, r, x) | s2 ~ N(m, s2 * diag(vdiag)) and s2 ~ IG(a0, b0).
// c absorbs the two meters' calibration offsets.
struct NIGPrior {
    std::array<double, 3> m{0.0, 0.05, 0.02};
    std::array<double, 3> vdiag{25.0, 0.25, 0.25};
    double a0 = 2.0, b0 = 0.04;
};

// Sufficient statistics of one regression.
struct Stats3 {
    double S[3][3] = {{0, 0, 0}, {0, 0, 0}, {0, 0, 0}};
    double b[3] = {0, 0, 0};
    double yy = 0, n = 0;
    void add(const double f[3], double y);
};

struct EdgeFit {
    std::array<double, 3> mean{};                   // c, r, x
    std::array<std::array<double, 3>, 3> cov{};     // marginal (Student-t) covariance
    double dof = 0, log_evidence = 0, sigma = 0;    // sigma: posterior mean noise sd, V
};

EdgeFit nig_posterior(const Stats3& s, const NIGPrior& pr);

// Prior for the joint model of all meters at once:
//   v_i(t) = u_0(t) + o_i + sum over spans e above i of (r_e a_e(t) + x_e b_e(t)) + noise_i(t)
// with the transformer's true voltage u_0(t) integrated out (projection onto
// the space orthogonal to the all-ones vector at every interval), meter
// offsets o_i, and independent meter noise of one common variance s2.
struct JointPrior {
    double offset_v = 100.0;  // prior variance of offsets, in units of s2 (sd ~ 1 V)
    double rx_v = 1.0;        // prior variance of r and x, in units of s2 (sd ~ 0.1 ohm)
    double m_r = 0.05, m_x = 0.02;
    double a0 = 2.0, b0 = 0.0108; // s2 prior mean = (0.1 V)^2 + rounding
};

// A step increase in one span's resistance from a given day on (found by
// watch_neutrals), estimated jointly with everything else.
struct Step { int edge = 0; int first_day = 0; };

struct JointFit {
    double log_evidence = 0, sigma = 0;
    int m = 0;                    // customer meters; parameters: m offsets, m r's, m x's, then steps
    std::vector<Step> steps;
    std::vector<double> mean;     // 3m + steps
    std::vector<double> cov;      // row-major (empty unless asked)
};

JointFit joint_fit(const MeterData& d, const std::vector<int>& parent, const JointPrior& pr, bool want_cov,
                   const std::vector<Step>& steps = {});

struct LearnOptions {
    int candidates = 8;    // parents tried per node (nearest by voltage-difference variance)
    int max_sweeps = 100;
    NIGPrior prior;
    JointPrior joint;
    bool refine = true;           // stage 3: search again with the exact joint evidence
    int refine_candidates = 6;
    int refine_max_meters = 80;   // above this the joint search is skipped (cost)
    double refine_seconds = 30.0; // time budget for stage 3
};

struct LearnResult {
    std::vector<int> parent, mst_parent;
    double score = 0, mst_score = 0;  // log marginal likelihood of the tree
    std::vector<double> confidence;   // P(this parent | rest of tree, data)
    std::vector<int> runner_up;       // next most likely parent (-1 if none)
    std::vector<EdgeFit> fits;        // index = child node
    int sweeps = 0, moves = 0;
    std::vector<int> fast_parent;     // after stage 2 (decomposable score)
    double joint_score = 0;           // log evidence of the final tree, joint model
    int refine_moves = 0;
    bool refined = false;
    std::vector<Step> steps;          // resistance steps built into `model`
    Feeder model;
};

// Incremental scorer: the tree's log evidence is a sum over edges, and moving
// one node only changes the edges on the two paths to the root.
class TreeScorer {
public:
    TreeScorer(const MeterData& d, std::vector<int> parent, const NIGPrior& pr);
    double total() const { return total_; }
    const std::vector<int>& parent() const { return parent_; }
    double edge_score(int a) const { return score_[static_cast<std::size_t>(a)]; }
    // Change in total if node u is re-attached under w (w must not be in u's subtree).
    double delta_move(int u, int w) const;
    void apply_move(int u, int w);
    Stats3 stats(int a, int par, int u, double sign) const;

private:
    void rebuild();
    const MeterData* d_;
    std::vector<int> parent_;
    NIGPrior pr_;
    std::vector<std::vector<double>> P_, Q_;  // subtree sums [node][t]
    std::vector<double> score_;
    double total_ = 0;
};

// Maximum-weight spanning tree on -Var(diff(v_i - v_j)) rooted at TX (Prim).
std::vector<int> spanning_tree_init(const MeterData& d, std::vector<std::vector<double>>* w_out = nullptr);

double score_tree(const MeterData& d, const std::vector<int>& parent, const NIGPrior& pr);

// Steps, if given, are part of the joint model in stage 3 and the final fit;
// init, if given, is where stage 3 starts instead of the stage-2 tree.
LearnResult learn_feeder(const MeterData& d, double vnom, const LearnOptions& opt, const std::vector<Step>& steps = {},
                         const std::vector<int>& init = {});

// Refits the learned tree with resistance steps (e.g. from watch_neutrals),
// so `model` describes the network as it is now.
void apply_steps(const MeterData& d, LearnResult& res, const std::vector<Step>& steps, const LearnOptions& opt, double vnom);

// Posterior fit for a fixed, known tree.
std::vector<EdgeFit> fit_known_tree(const MeterData& d, const std::vector<int>& parent, const NIGPrior& pr);

// Builds a Feeder from the joint posterior for the network as it is now
// (resistance steps included): mean impedances, per-span variances and the
// covariances between every pair of spans.
Feeder model_from_joint(const MeterData& d, const std::vector<int>& parent, const JointFit& jf, double vnom);

// Builds a Feeder (mean impedances plus posterior variances) from fits.
Feeder model_from_fits(const MeterData& d, const std::vector<int>& parent, const std::vector<EdgeFit>& fits, double vnom);

}  // namespace vf
