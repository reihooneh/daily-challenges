// feeder.cpp - see feeder.hpp.
#include "feeder.hpp"

#include <algorithm>
#include <cmath>
#include <complex>
#include <map>
#include <sstream>

#include "util.hpp"

namespace vf {

bool Feeder::has_uncertainty() const {
    if (!cross.empty()) return true;
    for (std::size_t i = 1; i < var_r.size(); ++i)
        if (var_r[i] > 0 || var_x[i] > 0) return true;
    return false;
}

std::array<double, 4> Feeder::cov_block(int e, int f) const {
    if (e == f) {
        auto i = static_cast<std::size_t>(e);
        return {var_r[i], cov_rx[i], cov_rx[i], var_x[i]};
    }
    auto it = cross.find({e, f});
    if (it != cross.end()) return it->second;
    it = cross.find({f, e});
    if (it != cross.end()) return {it->second[0], it->second[2], it->second[1], it->second[3]};
    return {0, 0, 0, 0};
}

int Feeder::index_of(const std::string& name) const {
    for (int i = 0; i < n(); ++i)
        if (names[static_cast<std::size_t>(i)] == name) return i;
    return -1;
}

void validate_tree(const std::vector<int>& parent) {
    const int n = static_cast<int>(parent.size());
    if (n < 2) throw Error("a feeder needs the transformer and at least one meter");
    if (parent[0] != -1) throw Error("node 0 must be the root");
    for (int i = 1; i < n; ++i) {
        int p = parent[static_cast<std::size_t>(i)];
        if (p < 0 || p >= n || p == i) throw Error("node " + std::to_string(i) + " has an invalid parent");
    }
    // Walk up from every node; a path longer than n means a cycle.
    for (int i = 1; i < n; ++i) {
        int cur = i, steps = 0;
        while (cur != 0) {
            cur = parent[static_cast<std::size_t>(cur)];
            if (++steps > n) throw Error("the feeder description contains a loop; it must be radial");
        }
    }
}

std::vector<std::vector<int>> children_of(const std::vector<int>& parent) {
    std::vector<std::vector<int>> ch(parent.size());
    for (std::size_t i = 1; i < parent.size(); ++i) ch[static_cast<std::size_t>(parent[i])].push_back(static_cast<int>(i));
    return ch;
}

std::vector<int> topo_order(const std::vector<int>& parent) {
    auto ch = children_of(parent);
    std::vector<int> order{0};
    order.reserve(parent.size());
    for (std::size_t k = 0; k < order.size(); ++k)
        for (int c : ch[static_cast<std::size_t>(order[k])]) order.push_back(c);
    if (order.size() != parent.size()) throw Error("feeder tree is disconnected");
    return order;
}

std::vector<int> depth_of(const std::vector<int>& parent) {
    auto order = topo_order(parent);
    std::vector<int> d(parent.size(), 0);
    for (int v : order)
        if (v != 0) d[static_cast<std::size_t>(v)] = d[static_cast<std::size_t>(parent[static_cast<std::size_t>(v)])] + 1;
    return d;
}

bool in_subtree(const std::vector<int>& parent, int node, int root) {
    int cur = node, guard = 0;
    while (cur != -1 && guard++ <= static_cast<int>(parent.size())) {
        if (cur == root) return true;
        cur = parent[static_cast<std::size_t>(cur)];
    }
    return false;
}

Feeder parse_feeder(const std::string& text) {
    Feeder f;
    f.names.push_back("TX");
    struct Row { std::string p, c; double r, x, sr, sx, rho; bool unc; };
    std::vector<Row> rows;
    struct Cov { std::string e, f; std::array<double, 4> v; };
    std::vector<Cov> covs;
    std::istringstream is(text);
    std::string line;
    int lineno = 0;
    bool seen_vnom = false;
    while (std::getline(is, line)) {
        ++lineno;
        if (line.size() > kMaxLineBytes) throw Error("feeder line " + std::to_string(lineno) + " is too long");
        auto hash = line.find('#');
        if (hash != std::string::npos) line.erase(hash);
        auto t = split_ws(line);
        if (t.empty()) continue;
        const std::string where = "feeder line " + std::to_string(lineno);
        if (t[0] == "vnom") {
            if (t.size() != 2 || seen_vnom) throw Error(where + ": expected 'vnom <volts>' once");
            f.vnom = parse_double(t[1], "vnom");
            if (f.vnom < 100 || f.vnom > 500) throw Error(where + ": vnom must be 100-500 V");
            seen_vnom = true;
        } else if (t[0] == "edge") {
            if (t.size() != 5 && t.size() != 8) throw Error(where + ": expected 'edge <parent> <child> <r> <x> [sd_r sd_x corr]'");
            Row r{t[1], t[2], parse_double(t[3], "r"), parse_double(t[4], "x"), 0, 0, 0, t.size() == 8};
            if (!valid_id(r.p) || !valid_id(r.c)) throw Error(where + ": names must be 1-32 letters, digits, _ or -");
            if (r.c == "TX") throw Error(where + ": TX is the transformer and cannot be a child");
            if (r.r < -1 || r.r > 10 || r.x < -1 || r.x > 10) throw Error(where + ": impedance must be within -1..10 ohm");
            if (r.unc) {
                r.sr = parse_double(t[5], "sd_r");
                r.sx = parse_double(t[6], "sd_x");
                r.rho = parse_double(t[7], "corr");
                if (r.sr < 0 || r.sx < 0 || r.sr > 10 || r.sx > 10 || std::fabs(r.rho) > 1)
                    throw Error(where + ": standard deviations must be 0-10 and |corr| <= 1");
            }
            rows.push_back(r);
            if (rows.size() > static_cast<std::size_t>(kMaxMeters)) throw Error("too many edges (limit " + std::to_string(kMaxMeters) + ")");
        } else if (t[0] == "cov") {
            if (t.size() != 7) throw Error(where + ": expected 'cov <span> <span above> rr rx xr xx'");
            if (!valid_id(t[1]) || !valid_id(t[2])) throw Error(where + ": bad meter name");
            std::array<double, 4> v{};
            for (std::size_t k = 0; k < 4; ++k) {
                v[k] = parse_double(t[3 + k], "covariance");
                if (std::fabs(v[k]) > 100) throw Error(where + ": covariance out of range");
            }
            covs.push_back({t[1], t[2], v});
            if (covs.size() > static_cast<std::size_t>(kMaxMeters) * kMaxMeters / 2) throw Error("too many cov lines");
        } else {
            throw Error(where + ": unknown keyword '" + t[0].substr(0, 32) + "'");
        }
    }
    if (rows.empty()) throw Error("feeder has no edges");
    std::map<std::string, int> idx{{"TX", 0}};
    for (const auto& r : rows) {
        if (idx.count(r.c)) throw Error("meter '" + r.c + "' appears as a child twice");
        idx[r.c] = static_cast<int>(f.names.size());
        f.names.push_back(r.c);
    }
    const std::size_t n = f.names.size();
    f.parent.assign(n, -1);
    f.r.assign(n, 0); f.x.assign(n, 0); f.var_r.assign(n, 0); f.var_x.assign(n, 0); f.cov_rx.assign(n, 0);
    for (const auto& r : rows) {
        auto it = idx.find(r.p);
        if (it == idx.end()) throw Error("parent '" + r.p + "' of '" + r.c + "' is not defined");
        auto c = static_cast<std::size_t>(idx[r.c]);
        f.parent[c] = it->second;
        f.r[c] = r.r; f.x[c] = r.x;
        f.var_r[c] = r.sr * r.sr; f.var_x[c] = r.sx * r.sx; f.cov_rx[c] = r.rho * r.sr * r.sx;
    }
    validate_tree(f.parent);
    for (const auto& c : covs) {
        auto ie = idx.find(c.e), jf = idx.find(c.f);
        if (ie == idx.end() || jf == idx.end() || ie->second == 0 || jf->second == 0) throw Error("cov line names an unknown span");
        if (ie->second == jf->second) throw Error("cov " + c.e + " " + c.f + ": use the edge line for a span's own variance");
        f.cross[{ie->second, jf->second}] = c.v;
    }
    return f;
}

std::string feeder_to_text(const Feeder& f, const std::string& comment) {
    std::ostringstream o;
    o << "# Voltfair feeder model\n";
    if (!comment.empty()) o << "# " << comment << "\n";
    o << "vnom " << fmt(f.vnom, 1) << "\n";
    const bool unc = f.has_uncertainty();
    if (unc) o << "# edge parent child r_ohm x_ohm sd_r sd_x corr_rx\n";
    else o << "# edge parent child r_ohm x_ohm\n";
    for (int v : topo_order(f.parent)) {
        if (v == 0) continue;
        auto i = static_cast<std::size_t>(v);
        o << "edge " << f.names[static_cast<std::size_t>(f.parent[i])] << " " << f.names[i] << " " << fmt(f.r[i], 5) << " "
          << fmt(f.x[i], 5);
        if (unc) {
            double sr = std::sqrt(std::max(0.0, f.var_r[i])), sx = std::sqrt(std::max(0.0, f.var_x[i]));
            double rho = (sr > 0 && sx > 0) ? f.cov_rx[i] / (sr * sx) : 0.0;
            char buf[96];
            (void)std::snprintf(buf, sizeof buf, " %.4e %.4e %.4f", sr, sx, std::max(-1.0, std::min(1.0, rho)));
            o << buf;
        }
        o << "\n";
    }
    if (!f.cross.empty()) {
        o << "# cov span other_span cov(r,r') cov(r,x') cov(x,r') cov(x,x')\n";
        for (const auto& [k, v] : f.cross) {
            char buf[160];
            (void)std::snprintf(buf, sizeof buf, " %.4e %.4e %.4e %.4e", v[0], v[1], v[2], v[3]);
            o << "cov " << f.names[static_cast<std::size_t>(k.first)] << " " << f.names[static_cast<std::size_t>(k.second)] << buf << "\n";
        }
    }
    return o.str();
}

std::vector<double> subtree_sums(const std::vector<int>& parent, const std::vector<int>& order,
                                 const std::vector<double>& val) {
    std::vector<double> s = val;
    for (auto it = order.rbegin(); it != order.rend(); ++it) {
        int v = *it;
        if (v != 0) s[static_cast<std::size_t>(parent[static_cast<std::size_t>(v)])] += s[static_cast<std::size_t>(v)];
    }
    return s;
}

PowerFlow power_flow(const Feeder& f, double v0, const std::vector<double>& p_kw, const std::vector<double>& q_kvar,
                     double tol, int max_iter) {
    using C = std::complex<double>;
    const std::size_t n = static_cast<std::size_t>(f.n());
    const auto order = topo_order(f.parent);
    std::vector<C> V(n, C(v0, 0)), I(n), J(n);
    PowerFlow pf;
    for (int it = 1; it <= max_iter; ++it) {
        // Backward sweep: injected currents, summed up the tree.
        for (std::size_t i = 0; i < n; ++i) {
            C S(p_kw[i] * 1000.0, q_kvar[i] * 1000.0);
            I[i] = (i == 0 || std::abs(V[i]) < 1e-9) ? C(0, 0) : std::conj(S / V[i]);
            J[i] = I[i];
        }
        for (auto o = order.rbegin(); o != order.rend(); ++o) {
            auto v = static_cast<std::size_t>(*o);
            if (v != 0) J[static_cast<std::size_t>(f.parent[v])] += J[v];
        }
        // Forward sweep: an exporting subtree pushes current back toward the
        // transformer, so the child's voltage rises by z times that current.
        double change = 0;
        for (int o : order) {
            auto v = static_cast<std::size_t>(o);
            if (v == 0) continue;
            C nv = V[static_cast<std::size_t>(f.parent[v])] + C(f.r[v], f.x[v]) * J[v];
            change = std::max(change, std::abs(nv - V[v]));
            V[v] = nv;
        }
        pf.iterations = it;
        if (!std::isfinite(change)) break;
        if (change < tol) { pf.converged = true; break; }
    }
    pf.vmag.resize(n);
    for (std::size_t i = 0; i < n; ++i) pf.vmag[i] = std::abs(V[i]);
    return pf;
}

std::vector<double> lin_voltages(const Feeder& f, double v0, const std::vector<double>& p_kw,
                                 const std::vector<double>& q_kvar) {
    const auto order = topo_order(f.parent);
    auto P = subtree_sums(f.parent, order, p_kw);
    auto Q = subtree_sums(f.parent, order, q_kvar);
    std::vector<double> v(static_cast<std::size_t>(f.n()), v0);
    for (int o : order) {
        auto i = static_cast<std::size_t>(o);
        if (i == 0) continue;
        v[i] = v[static_cast<std::size_t>(f.parent[i])] + (f.r[i] * P[i] + f.x[i] * Q[i]) * 1000.0 / f.vnom;
    }
    return v;
}

std::string draw_tree(const Feeder& f, const std::vector<std::string>& note) {
    auto ch = children_of(f.parent);
    std::ostringstream o;
    // Depth-first with box-drawing prefixes; iterative to bound stack use.
    struct Item { int node; std::string prefix; bool last; };
    std::vector<Item> stack{{0, "", true}};
    while (!stack.empty()) {
        Item it = stack.back();
        stack.pop_back();
        auto i = static_cast<std::size_t>(it.node);
        if (it.node == 0) o << "TX";
        else o << it.prefix << (it.last ? "└─ " : "├─ ") << f.names[i];
        if (i < note.size() && !note[i].empty()) o << "  " << note[i];
        o << "\n";
        std::string next = it.node == 0 ? "" : it.prefix + (it.last ? "   " : "│  ");
        const auto& c = ch[i];
        for (std::size_t k = c.size(); k-- > 0;) stack.push_back({c[k], next, k + 1 == c.size()});
    }
    return o.str();
}

}  // namespace vf
