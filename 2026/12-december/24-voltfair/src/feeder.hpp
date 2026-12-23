// feeder.hpp - a radial low-voltage feeder: the tree, line impedances with
// optional posterior uncertainty, the exact AC power flow and its
// linearisation (LinDistFlow).
#pragma once

#include <array>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace vf {

// Node 0 is always the distribution transformer's LV terminal ("TX").
// Every other node is a customer's smart meter. Edge i joins parent[i]
// to i and carries the loop impedance r[i] + j x[i] (ohms).
struct Feeder {
    double vnom = 230.0;                 // nominal voltage, V
    std::vector<std::string> names;      // names[0] == "TX"
    std::vector<int> parent;             // parent[0] == -1
    std::vector<double> r, x;            // ohms; index 0 unused
    std::vector<double> var_r, var_x, cov_rx;  // posterior (co)variances; zero for a known network
    // Posterior covariances between two different spans e and f:
    // {cov(r_e,r_f), cov(r_e,x_f), cov(x_e,r_f), cov(x_e,x_f)}, keyed (e, f).
    std::map<std::pair<int, int>, std::array<double, 4>> cross;

    int n() const { return static_cast<int>(names.size()); }
    bool has_uncertainty() const;
    int index_of(const std::string& name) const;  // -1 if absent
    // 2x2 posterior covariance block between spans e and f, as
    // {rr, rx, xr, xx} with the first index from e; zero if unrelated.
    std::array<double, 4> cov_block(int e, int f) const;
};

// Checks that `parent` describes a tree rooted at node 0. Throws vf::Error.
void validate_tree(const std::vector<int>& parent);

// Nodes in an order where every parent comes before its children.
std::vector<int> topo_order(const std::vector<int>& parent);
std::vector<std::vector<int>> children_of(const std::vector<int>& parent);
std::vector<int> depth_of(const std::vector<int>& parent);
// true if `node` lies in the subtree rooted at `root` (inclusive).
bool in_subtree(const std::vector<int>& parent, int node, int root);

Feeder parse_feeder(const std::string& text);
std::string feeder_to_text(const Feeder& f, const std::string& comment);

// Exact single-phase AC power flow by the backward/forward sweep
// (Kersting, Distribution System Modeling and Analysis, ch. 10).
// Injections are positive for export (kW, kvar) at each node; node 0 is
// the slack at voltage v0 (V). Returns voltage magnitudes.
struct PowerFlow {
    std::vector<double> vmag;
    int iterations = 0;
    bool converged = false;
};
PowerFlow power_flow(const Feeder& f, double v0, const std::vector<double>& p_kw,
                     const std::vector<double>& q_kvar, double tol = 1e-9, int max_iter = 100);

// Linearised voltages (LinDistFlow, Baran & Wu 1989, in magnitude form):
// v_j = v0 + sum over edges e on the path to j of (r_e P_e + x_e Q_e) / vnom,
// where P_e, Q_e are the total injections below edge e.
std::vector<double> lin_voltages(const Feeder& f, double v0, const std::vector<double>& p_kw,
                                 const std::vector<double>& q_kvar);

// Subtree sums of a per-node quantity (node itself included).
std::vector<double> subtree_sums(const std::vector<int>& parent, const std::vector<int>& order,
                                 const std::vector<double>& val);

// A text drawing of the tree, one node per line, with an annotation.
std::string draw_tree(const Feeder& f, const std::vector<std::string>& note);

}  // namespace vf
