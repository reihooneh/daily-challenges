// envelope.cpp - see envelope.hpp.
//
// Max-min fairness by progressive filling: Bertsekas & Gallager, Data
// Networks (2nd ed.), sec. 6.5.2. Gaussian chance constraints as
// second-order-cone constraints: Calafiore & El Ghaoui (2006), "On
// distributionally robust chance-constrained linear programs", JOTA 130.
// Operating envelopes: Petrou et al. (2021), "Ensuring distribution network
// integrity using dynamic operating limits for prosumers", IEEE Trans.
// Smart Grid 12(5).
#include "envelope.hpp"

#include <algorithm>
#include <cmath>
#include <numeric>

namespace vf {

namespace {

struct Context {
    const Feeder& f;
    std::vector<int> order;
    std::vector<std::vector<int>> path;  // edges (child nodes) from root to j
    double mu0, var0, z, vmax, tanphi;
    bool unc;
    std::vector<double> corr;            // per-node correction added to the mean
    std::vector<double> lin;             // d mean / d (export through edge e), V per kW
    std::vector<double> W;               // n x n: variance weight between nested edges e, f
};

// Fills lin and W. With q = -tan(phi) p, the voltage at j is linear in the
// export through each edge above it, with random coefficient
// k (r_e - tan x_e), so Var = sum_e sum_f A_e A_f k^2 (1,-tan) B_ef (1,-tan)'.
void prepare(Context& c) {
    const std::size_t n = static_cast<std::size_t>(c.f.n());
    const double k = 1000.0 / c.f.vnom, t = c.tanphi;
    c.lin.assign(n, 0.0);
    c.W.assign(n * n, 0.0);
    for (std::size_t e = 1; e < n; ++e) c.lin[e] = (c.f.r[e] - t * c.f.x[e]) * k;
    if (!c.unc) return;
    for (std::size_t e = 1; e < n; ++e)
        for (int fa = static_cast<int>(e); fa != 0; fa = c.f.parent[static_cast<std::size_t>(fa)]) {
            auto b = c.f.cov_block(static_cast<int>(e), fa);
            double w = k * k * (b[0] - t * b[1] - t * b[2] + t * t * b[3]);
            c.W[e * n + static_cast<std::size_t>(fa)] = w;
            c.W[static_cast<std::size_t>(fa) * n + e] = w;
        }
}

// Mean and variance of every meter's voltage for exports E.
void predict(const Context& c, const std::vector<double>& E, std::vector<double>& mean, std::vector<double>& var) {
    const std::size_t n = static_cast<std::size_t>(c.f.n());
    std::vector<double> A = subtree_sums(c.f.parent, c.order, E);
    mean.assign(n, c.mu0);
    var.assign(n, c.var0);
    for (int o : c.order) {
        auto j = static_cast<std::size_t>(o);
        if (j == 0) continue;
        auto p = static_cast<std::size_t>(c.f.parent[j]);
        mean[j] = mean[p] + c.lin[j] * A[j];
        var[j] = var[p];
        if (c.unc) {
            double cross = 0;
            for (int f : c.path[p]) cross += c.W[j * n + static_cast<std::size_t>(f)] * A[static_cast<std::size_t>(f)];
            var[j] += A[j] * A[j] * c.W[j * n + j] + 2 * A[j] * cross;
        }
    }
    for (std::size_t j = 1; j < n; ++j) mean[j] += c.corr[j];
}

double worst_margin(const Context& c, const std::vector<double>& E, std::vector<double>* g = nullptr) {
    std::vector<double> m, v;
    predict(c, E, m, v);
    double worst = -1e300;
    if (g) g->assign(m.size(), -1e300);
    for (std::size_t j = 1; j < m.size(); ++j) {
        double gj = m[j] + c.z * std::sqrt(std::max(0.0, v[j])) - c.vmax;
        if (g) (*g)[j] = gj;
        worst = std::max(worst, gj);
    }
    return worst;
}

// d g_j / d E_i, exactly: only edges above both i and j count.
double gradient(const Context& c, const std::vector<double>& A, int j, int i) {
    const std::size_t n = static_cast<std::size_t>(c.f.n());
    const auto& path = c.path[static_cast<std::size_t>(j)];
    double dmean = 0, var = c.var0, dvar = 0;
    for (int e : path) {
        auto ei = static_cast<std::size_t>(e);
        double we = 0;
        if (c.unc)
            for (int f : path) we += c.W[ei * n + static_cast<std::size_t>(f)] * A[static_cast<std::size_t>(f)];
        var += A[ei] * we;
        if (!in_subtree(c.f.parent, i, e)) continue;
        dmean += c.lin[ei];
        dvar += 2 * we;
    }
    return dmean + (var > 0 ? c.z * dvar / (2 * std::sqrt(var)) : 0.0);
}

std::vector<double> progressive_fill(const Context& c, double cap, double tx_limit, int& rounds, std::vector<char>& binding) {
    const std::size_t n = static_cast<std::size_t>(c.f.n());
    std::vector<double> E(n, 0.0);
    binding.assign(n, 0);
    rounds = 0;
    if (worst_margin(c, E) > 0) return E;  // no headroom at all
    std::vector<char> active(n, 1);
    active[0] = 0;
    auto count_active = [&] { return std::count(active.begin(), active.end(), 1); };
    while (count_active() > 0 && rounds < static_cast<int>(n) + 5) {
        ++rounds;
        const double na = static_cast<double>(count_active());
        double total = std::accumulate(E.begin(), E.end(), 0.0);
        double tmax = (tx_limit - total) / na;
        for (std::size_t i = 1; i < n; ++i)
            if (active[i]) tmax = std::min(tmax, cap - E[i]);
        tmax = std::max(0.0, tmax);
        auto step = [&](double t) {
            std::vector<double> F = E;
            for (std::size_t i = 1; i < n; ++i)
                if (active[i]) F[i] += t;
            return F;
        };
        double t = tmax;
        if (worst_margin(c, step(tmax)) > 0) {
            // Each constraint is convex along the ray and holds at t = 0, so
            // the feasible steps form an interval [0, t*]: bisection is exact.
            double lo = 0, hi = tmax;
            for (int it = 0; it < 80 && hi - lo > 1e-10; ++it) {
                double mid = 0.5 * (lo + hi);
                (worst_margin(c, step(mid)) <= 0 ? lo : hi) = mid;
            }
            t = lo;
        }
        E = step(t);
        // Freeze whoever can no longer grow.
        std::vector<double> g;
        worst_margin(c, E, &g);
        bool froze = false;
        total = std::accumulate(E.begin(), E.end(), 0.0);
        bool tx_bound = total >= tx_limit - 1e-9;
        const std::vector<double> P = subtree_sums(c.f.parent, c.order, E);
        for (std::size_t i = 1; i < n; ++i) {
            if (!active[i]) continue;
            bool stop = tx_bound || E[i] >= cap - 1e-9;
            for (std::size_t j = 1; j < n && !stop; ++j)
                if (g[j] > -1e-6 && gradient(c, P, static_cast<int>(j), static_cast<int>(i)) > 1e-12) stop = true;
            if (stop) { active[i] = 0; froze = true; }
        }
        for (std::size_t j = 1; j < n; ++j)
            if (g[j] > -1e-6) binding[j] = 1;
        if (!froze) {
            // Numerical stall: freeze everyone left rather than loop forever.
            for (std::size_t i = 1; i < n; ++i) active[i] = 0;
        }
    }
    return E;
}

// ---------------------------------------------------------------- proportional fairness
//
// maximise sum_i log E_i  subject to  g_j(E) <= 0, 0 < E_i <= cap, sum E <= tx,
// by the log-barrier interior-point method with Newton steps (Boyd &
// Vandenberghe, Convex Optimization, sec. 11.3). Each g_j is
//   c_j'E + const + z sqrt(var0 + sum_e kappa_e (1_{S(e)}'E)^2),
// a second-order-cone function, so its gradient and Hessian are exact.

struct ConeData {
    std::vector<std::vector<char>> in_sub;  // in_sub[e][i]: customer i below edge e
};

ConeData cone_data(const Context& c) {
    const std::size_t n = static_cast<std::size_t>(c.f.n());
    ConeData d;
    d.in_sub.assign(n, std::vector<char>(n, 0));
    for (std::size_t e = 1; e < n; ++e)
        for (std::size_t i = 1; i < n; ++i) d.in_sub[e][i] = in_subtree(c.f.parent, static_cast<int>(i), static_cast<int>(e));
    return d;
}

// Value, gradient and Hessian (over customers 1..n-1) of
//   g_j = mu0 + corr_j - vmax + sum_e lin_e A_e + z sqrt(var0 + sum_{e,f} W_ef A_e A_f).
// The edges on the path to j are nested (each subtree contains the next),
// so customer i lies below exactly the first depth(i) of them, and every
// sum over "edges above i" is a prefix sum: O(L^2 + m^2) per meter.
double cone_eval(const Context& c, const ConeData& d, const std::vector<double>& E, int j, std::vector<double>* grad,
                 std::vector<double>* hess) {
    const std::size_t n = E.size(), m = n - 1;
    const auto& path = c.path[static_cast<std::size_t>(j)];
    const std::size_t L = path.size();
    double val = c.mu0 + c.corr[static_cast<std::size_t>(j)] - c.vmax, var = c.var0;
    std::vector<std::size_t> depth(n, 0);
    std::vector<double> A(L, 0.0), WA(L, 0.0);
    for (std::size_t q = 0; q < L; ++q) {
        auto e = static_cast<std::size_t>(path[q]);
        for (std::size_t i = 1; i < n; ++i)
            if (d.in_sub[e][i]) { A[q] += E[i]; depth[i] = q + 1; }
        val += c.lin[e] * A[q];
    }
    if (c.unc)
        for (std::size_t q = 0; q < L; ++q) {
            auto e = static_cast<std::size_t>(path[q]);
            for (std::size_t r = 0; r < L; ++r) WA[q] += c.W[e * n + static_cast<std::size_t>(path[r])] * A[r];
            var += A[q] * WA[q];
        }
    const double sd = std::sqrt(std::max(var, 1e-300));
    val += c.z * sd;
    if (!grad) return val;
    // Prefix sums over the path.
    std::vector<double> plin(L + 1, 0.0), pwa(L + 1, 0.0);
    for (std::size_t q = 0; q < L; ++q) {
        plin[q + 1] = plin[q] + c.lin[static_cast<std::size_t>(path[q])];
        pwa[q + 1] = pwa[q] + WA[q];
    }
    grad->assign(m, 0.0);
    std::vector<double> u(m, 0.0);  // half of d var / d E_i
    for (std::size_t i = 1; i < n; ++i) {
        u[i - 1] = pwa[depth[i]];
        (*grad)[i - 1] = plin[depth[i]] + c.z * u[i - 1] / sd;
    }
    if (!hess) return val;
    hess->assign(m * m, 0.0);
    if (!c.unc) return val;
    // C[a][b] = sum_{q<a, r<b} W(path q, path r): 2-D prefix sums.
    std::vector<double> C((L + 1) * (L + 1), 0.0);
    for (std::size_t a = 1; a <= L; ++a)
        for (std::size_t bb = 1; bb <= L; ++bb)
            C[a * (L + 1) + bb] = c.W[static_cast<std::size_t>(path[a - 1]) * n + static_cast<std::size_t>(path[bb - 1])] +
                                  C[(a - 1) * (L + 1) + bb] + C[a * (L + 1) + bb - 1] - C[(a - 1) * (L + 1) + bb - 1];
    const double s3 = sd * sd * sd;
    for (std::size_t i = 1; i < n; ++i)
        for (std::size_t l = 1; l < n; ++l)
            (*hess)[(i - 1) * m + (l - 1)] = c.z * (C[depth[i] * (L + 1) + depth[l]] / sd - u[i - 1] * u[l - 1] / s3);
    return val;
}

bool cholesky_solve(std::vector<double> H, std::size_t m, const std::vector<double>& b, std::vector<double>& x) {
    double tr = 0;
    for (std::size_t i = 0; i < m; ++i) tr += std::fabs(H[i * m + i]);
    for (int attempt = 0; attempt < 6; ++attempt) {
        std::vector<double> L = H;
        bool ok = true;
        for (std::size_t j = 0; j < m && ok; ++j) {
            double s = L[j * m + j];
            for (std::size_t k = 0; k < j; ++k) s -= L[j * m + k] * L[j * m + k];
            if (!(s > 0)) { ok = false; break; }
            L[j * m + j] = std::sqrt(s);
            for (std::size_t i = j + 1; i < m; ++i) {
                double t = L[i * m + j];
                for (std::size_t k = 0; k < j; ++k) t -= L[i * m + k] * L[j * m + k];
                L[i * m + j] = t / L[j * m + j];
            }
        }
        if (ok) {
            std::vector<double> y(m);
            for (std::size_t i = 0; i < m; ++i) {
                double s = b[i];
                for (std::size_t k = 0; k < i; ++k) s -= L[i * m + k] * y[k];
                y[i] = s / L[i * m + i];
            }
            x.assign(m, 0);
            for (std::size_t i = m; i-- > 0;) {
                double s = y[i];
                for (std::size_t k = i + 1; k < m; ++k) s -= L[k * m + i] * x[k];
                x[i] = s / L[i * m + i];
            }
            return true;
        }
        double jitter = (tr > 0 ? tr / static_cast<double>(m) : 1.0) * std::pow(10.0, -12 + 2 * attempt);
        for (std::size_t i = 0; i < m; ++i) H[i * m + i] += jitter;
    }
    return false;
}

std::vector<double> proportional_fair(const Context& c, const std::vector<double>& start, double cap, double tx_limit, int& newton) {
    const std::size_t n = start.size(), m = n - 1;
    const ConeData d = cone_data(c);
    const bool use_tx = tx_limit < 1e8;
    std::vector<double> E = start;
    // A strictly feasible start: shrink the equal allocation.
    for (std::size_t i = 1; i < n; ++i) E[i] = std::min(0.9 * start[i], 0.95 * cap);
    auto strictly_ok = [&](const std::vector<double>& F) {
        double tot = 0;
        for (std::size_t i = 1; i < n; ++i) {
            if (!(F[i] > 0) || !(F[i] < cap)) return false;
            tot += F[i];
        }
        if (use_tx && tot >= tx_limit) return false;
        return worst_margin(c, F) < 0;  // all meters at once, O(n depth)
    };
    int shrink = 0;
    while (!strictly_ok(E) && shrink++ < 60)
        for (std::size_t i = 1; i < n; ++i) E[i] *= 0.5;
    if (!strictly_ok(E)) return start;  // no interior: keep the equal allocation
    auto phi = [&](const std::vector<double>& F, double t) {
        double v = 0, tot = 0;
        for (std::size_t i = 1; i < n; ++i) { v -= t * std::log(F[i]) + std::log(cap - F[i]); tot += F[i]; }
        if (use_tx) v -= std::log(tx_limit - tot);
        std::vector<double> gv;
        worst_margin(c, F, &gv);
        for (std::size_t j = 1; j < n; ++j) v -= std::log(-gv[j]);
        return v;
    };
    const double ncons = static_cast<double>(2 * m + (use_tx ? 1 : 0) + m);
    newton = 0;
    for (int outer = 0; outer < 40; ++outer) {
        const double t = std::pow(20.0, outer);  // barrier weight, raised 20x per round
        if (ncons / t <= 1e-6) break;  // duality gap below a milliwatt-scale log-utility
        for (int it = 0; it < 100; ++it) {
            std::vector<double> g(m, 0.0), H(m * m, 0.0), gj, Hj;
            double tot = 0;
            for (std::size_t i = 1; i < n; ++i) tot += E[i];
            for (std::size_t i = 0; i < m; ++i) {
                double e = E[i + 1], s = cap - e;
                g[i] += -t / e + 1.0 / s;
                H[i * m + i] += t / (e * e) + 1.0 / (s * s);
            }
            if (use_tx) {
                double s = tx_limit - tot;
                for (std::size_t i = 0; i < m; ++i) {
                    g[i] += 1.0 / s;
                    for (std::size_t l = 0; l < m; ++l) H[i * m + l] += 1.0 / (s * s);
                }
            }
            for (std::size_t j = 1; j < n; ++j) {
                double gv = cone_eval(c, d, E, static_cast<int>(j), &gj, &Hj);
                double w = -1.0 / gv;  // > 0
                for (std::size_t i = 0; i < m; ++i) {
                    g[i] += w * gj[i];
                    for (std::size_t l = 0; l < m; ++l) H[i * m + l] += w * Hj[i * m + l] + w * w * gj[i] * gj[l];
                }
            }
            std::vector<double> neg(m), dx;
            for (std::size_t i = 0; i < m; ++i) neg[i] = -g[i];
            if (!cholesky_solve(H, m, neg, dx)) break;
            double lambda2 = 0;
            for (std::size_t i = 0; i < m; ++i) lambda2 += g[i] * -dx[i];
            ++newton;
            if (lambda2 / 2 < 1e-9) break;  // Newton decrement: centred enough
            // Fraction-to-the-boundary for the box and transformer bounds,
            // so the backtracking only ever has to handle the voltage cones.
            double smax = 1.0, dtot = 0, tot0 = 0;
            for (std::size_t i = 0; i < m; ++i) {
                double e = E[i + 1];
                if (dx[i] < 0) smax = std::min(smax, 0.99 * e / -dx[i]);
                if (dx[i] > 0) smax = std::min(smax, 0.99 * (cap - e) / dx[i]);
                dtot += dx[i];
                tot0 += e;
            }
            if (use_tx && dtot > 0) smax = std::min(smax, 0.99 * (tx_limit - tot0) / dtot);
            double step = smax, f0 = phi(E, t);
            std::vector<double> F(n, 0.0);
            bool moved = false;
            for (int ls = 0; ls < 60; ++ls, step *= 0.5) {  // NOLINT(cert-flp30-c): bounded by ls
                for (std::size_t i = 1; i < n; ++i) F[i] = E[i] + step * dx[i - 1];
                if (!strictly_ok(F)) continue;
                if (phi(F, t) <= f0 - 0.25 * step * lambda2) { moved = true; break; }
            }
            if (!moved) break;
            E = F;
        }
    }
    return E;
}

Envelope solve_at_z(Context c, const EnvOptions& opt, double z, const std::vector<double>* warm_corr = nullptr) {
    c.z = z;
    const std::size_t n = static_cast<std::size_t>(c.f.n());
    // Start from a previous solution's correction when there is one: the
    // correction barely moves with z, so the loop below then stops sooner.
    if (warm_corr && warm_corr->size() == n) c.corr = *warm_corr;
    else std::fill(c.corr.begin(), c.corr.end(), 0.0);
    Envelope env;
    std::vector<char> binding;
    auto solve = [&]() {
        std::vector<double> eq = progressive_fill(c, opt.cap_kw, opt.tx_limit_kw, env.rounds, binding);
        env.equal_kw = eq.size() > 1 ? *std::min_element(eq.begin() + 1, eq.end()) : 0.0;
        if (opt.policy == Policy::Proportional && worst_margin(c, std::vector<double>(n, 0.0)) < 0)
            return proportional_fair(c, eq, opt.cap_kw, opt.tx_limit_kw, env.newton_steps);
        return eq;
    };
    std::vector<double> E = solve();
    // Exact power-flow correction (sequential linearisation): the linear
    // model misses the curvature of |V|, so measure that gap at the current
    // limits and tighten each meter's budget by it.
    for (int pass = 0; pass < opt.corrections; ++pass) {
        std::vector<double> p(E), q(n);
        for (std::size_t i = 0; i < n; ++i) q[i] = -c.tanphi * E[i];
        PowerFlow pf = power_flow(c.f, c.mu0, p, q);
        if (!pf.converged) throw Error("power flow did not converge at these limits");
        std::vector<double> lin = lin_voltages(c.f, c.mu0, p, q);
        double change = 0;
        for (std::size_t j = 1; j < n; ++j) {
            double nc = pf.vmag[j] - lin[j];
            change = std::max(change, std::fabs(nc - c.corr[j]));
            c.corr[j] = nc;
        }
        if (change < 1e-3) break;  // below a millivolt: the limits are settled
        E = solve();
    }
    env.limit_kw = E;
    env.correction = c.corr;
    env.z = z;
    std::vector<double> var, g;
    predict(c, E, env.mean_v, var);
    worst_margin(c, E, &g);
    env.binding.assign(n, 0);
    for (std::size_t j = 1; j < n; ++j) env.binding[j] = g[j] > -1e-3;
    env.sd_v.resize(n);
    for (std::size_t j = 0; j < n; ++j) env.sd_v[j] = std::sqrt(std::max(0.0, var[j]));
    env.total_kw = std::accumulate(E.begin() + 1, E.end(), 0.0);
    env.min_kw = *std::min_element(E.begin() + 1, E.end());
    env.no_headroom = env.total_kw <= 0;
    return env;
}

}  // namespace

double V0Dist::variance() const {
    double t = dof > 2 ? dof / (dof - 2) : (dof > 0 ? 3.0 : 1.0);
    return sd * sd * t + ref_sd * ref_sd;
}

V0Dist predictive_v0(double mean, double sd, int n, double ref_sd) {
    if (n < 2) throw Error("need at least two days for the transformer voltage");
    if (ref_sd < 0 || ref_sd > 5) throw Error("reference uncertainty must be 0-5 V");
    V0Dist v;
    v.mean = mean;
    v.sd = sd * std::sqrt(1.0 + 1.0 / n);
    v.dof = n - 1;
    v.ref_sd = ref_sd;
    return v;
}

Envelope compute_envelope(const Feeder& model, const V0Dist& v0, const EnvOptions& opt) {
    if (!(opt.eps > 0 && opt.eps < 0.5)) throw Error("eps must be between 0 and 0.5");
    if (opt.vmax < 200 || opt.vmax > 300) throw Error("vmax must be 200-300 V");
    if (opt.cap_kw <= 0 || opt.cap_kw > 100) throw Error("cap must be 0-100 kW");
    if (opt.pf < 0.8 || opt.pf > 1.0) throw Error("power factor must be 0.8-1.0");
    if (opt.tx_limit_kw <= 0) throw Error("transformer limit must be positive");
    if (opt.corrections < 0 || opt.corrections > 20) throw Error("corrections must be 0-20");
    if (opt.calib_draws < 100 || opt.calib_draws > 200000) throw Error("calibration draws must be 100-200000");
    if (!(v0.sd >= 0) || v0.sd > 50 || v0.mean < 150 || v0.mean > 300 || v0.dof < 0 || v0.ref_sd < 0)
        throw Error("bad transformer voltage statistics");
    validate_tree(model.parent);
    const std::size_t n = static_cast<std::size_t>(model.n());
    Context c{model, topo_order(model.parent), {}, v0.mean, v0.variance(), 0, opt.vmax,
              std::tan(std::acos(opt.pf)), opt.use_uncertainty && model.has_uncertainty(), std::vector<double>(n, 0.0), {}, {}};
    prepare(c);
    c.path.assign(n, {});
    for (int o : c.order) {
        auto j = static_cast<std::size_t>(o);
        if (j == 0) continue;
        c.path[j] = c.path[static_cast<std::size_t>(model.parent[j])];
        c.path[j].push_back(o);
    }
    const double meters = static_cast<double>(n - 1);
    const double z_bonf = normal_quantile(1.0 - opt.eps / meters);
    Envelope env = solve_at_z(c, opt, z_bonf);
    env.z_bonferroni = z_bonf;
    if (!opt.calibrate || env.no_headroom) return env;
    // Bonferroni over meters is conservative because neighbouring voltages
    // move together. Tighten z toward the single-meter quantile as long as a
    // Monte Carlo check of the JOINT chance (exact power flow, the same draws
    // for every z: common random numbers) stays within eps at the upper end
    // of a one-sided 90% Wilson interval.
    Feeder belief = model;
    if (!c.unc) {
        std::fill(belief.var_r.begin(), belief.var_r.end(), 0.0);
        std::fill(belief.var_x.begin(), belief.var_x.end(), 0.0);
        std::fill(belief.cov_rx.begin(), belief.cov_rx.end(), 0.0);
        belief.cross.clear();
    }
    auto joint_ok = [&](const Envelope& e, double& p) {
        Rng rng(opt.seed);
        ViolationEstimate ve = violation_probability(belief, v0, e.limit_kw, opt.pf, opt.vmax, opt.calib_draws, rng);
        double lo, hi;
        wilson(static_cast<int>(std::lround(ve.p * ve.draws)), ve.draws, 1.2816, lo, hi);
        p = ve.p;
        return hi <= opt.eps;
    };
    double p_b = 0;
    if (!joint_ok(env, p_b)) { env.joint_p = p_b; return env; }  // keep Bonferroni if even it fails the check
    double lo = normal_quantile(1.0 - opt.eps), hi = z_bonf;
    Envelope best = env;
    best.joint_p = p_b;
    double p_lo = 0;
    Envelope e_lo = solve_at_z(c, opt, lo, &env.correction);
    if (joint_ok(e_lo, p_lo)) { best = e_lo; best.joint_p = p_lo; hi = lo; }
    for (int it = 0; it < 10 && hi - lo > 0.01; ++it) {
        double mid = 0.5 * (lo + hi), p = 0;
        Envelope e = solve_at_z(c, opt, mid, &env.correction);
        if (joint_ok(e, p)) { best = e; best.joint_p = p; hi = mid; }
        else lo = mid;
    }
    best.z_bonferroni = z_bonf;
    best.calibrated = true;
    return best;
}

ViolationEstimate violation_probability(const Feeder& model, const V0Dist& v0, const std::vector<double>& export_kw,
                                        double pf, double vmax, int draws, Rng& rng) {
    if (draws < 1 || draws > 1000000) throw Error("draws must be 1-1000000");
    if (export_kw.size() != static_cast<std::size_t>(model.n())) throw Error("export vector size mismatch");
    std::normal_distribution<double> N(0, 1);
    std::student_t_distribution<double> tdist(v0.dof > 0 ? v0.dof : 1.0);
    const double tanphi = std::tan(std::acos(pf));
    const std::size_t n = static_cast<std::size_t>(model.n());
    std::vector<double> q(n);
    for (std::size_t i = 0; i < n; ++i) q[i] = -tanphi * export_kw[i];
    const bool unc = model.has_uncertainty();
    Feeder draw = model;
    // Joint Gaussian over all (r_e, x_e): Cholesky factor of the posterior
    // covariance assembled from its 2x2 blocks (jitter if not quite PD).
    const std::size_t m = n - 1, D = 2 * m;
    std::vector<double> Lc;
    if (unc) {
        std::vector<double> S(D * D, 0.0);
        for (std::size_t e = 1; e < n; ++e)
            for (std::size_t f = 1; f < n; ++f) {
                auto b = model.cov_block(static_cast<int>(e), static_cast<int>(f));
                S[(e - 1) * D + (f - 1)] = b[0];
                S[(e - 1) * D + (m + f - 1)] = b[1];
                S[(m + e - 1) * D + (f - 1)] = b[2];
                S[(m + e - 1) * D + (m + f - 1)] = b[3];
            }
        double tr = 0;
        for (std::size_t i = 0; i < D; ++i) tr += S[i * D + i];
        for (int attempt = 0; attempt < 8 && Lc.empty(); ++attempt) {
            std::vector<double> L = S;
            if (attempt > 0)
                for (std::size_t i = 0; i < D; ++i) L[i * D + i] += tr / static_cast<double>(D) * std::pow(10.0, -10 + attempt);
            bool ok = true;
            for (std::size_t j = 0; j < D && ok; ++j) {
                double sjj = L[j * D + j];
                for (std::size_t k = 0; k < j; ++k) sjj -= L[j * D + k] * L[j * D + k];
                if (!(sjj > 0)) { ok = false; break; }
                L[j * D + j] = std::sqrt(sjj);
                for (std::size_t i = j + 1; i < D; ++i) {
                    double t = L[i * D + j];
                    for (std::size_t k = 0; k < j; ++k) t -= L[i * D + k] * L[j * D + k];
                    L[i * D + j] = t / L[j * D + j];
                }
            }
            if (ok) Lc = std::move(L);
        }
        if (Lc.empty()) throw Error("posterior covariance is not positive semi-definite");
    }
    ViolationEstimate ve;
    int bad = 0;
    std::vector<double> zz(D), dlt(D);
    for (int k = 0; k < draws; ++k) {
        if (unc) {
            for (auto& zi : zz) zi = N(rng);
            for (std::size_t i = 0; i < D; ++i) {
                double s = 0;
                for (std::size_t j = 0; j <= i; ++j) s += Lc[i * D + j] * zz[j];
                dlt[i] = s;
            }
            for (std::size_t i = 1; i < n; ++i) {
                draw.r[i] = model.r[i] + dlt[i - 1];
                draw.x[i] = model.x[i] + dlt[m + i - 1];
            }
        }
        double v = v0.mean + v0.sd * (v0.dof > 0 ? tdist(rng) : N(rng)) + (v0.ref_sd > 0 ? v0.ref_sd * N(rng) : 0.0);
        PowerFlow res = power_flow(draw, v, export_kw, q);
        double worst = *std::max_element(res.vmag.begin() + 1, res.vmag.end());
        ve.worst_v = std::max(ve.worst_v, worst);
        if (!res.converged || worst > vmax) ++bad;
    }
    ve.draws = draws;
    ve.p = static_cast<double>(bad) / draws;
    wilson(bad, draws, 1.959964, ve.lo, ve.hi);
    return ve;
}

std::vector<HostingPoint> hosting_curve(const Feeder& model, const V0Dist& v0, double pf, double vmax, double max_kw,
                                        int steps, int draws, Rng& rng) {
    if (steps < 2 || steps > 200) throw Error("steps must be 2-200");
    if (max_kw <= 0 || max_kw > 100) throw Error("max export must be 0-100 kW");
    std::vector<HostingPoint> out;
    for (int s = 0; s <= steps; ++s) {
        double kw = max_kw * s / steps;
        std::vector<double> E(static_cast<std::size_t>(model.n()), kw);
        E[0] = 0;
        out.push_back({kw, violation_probability(model, v0, E, pf, vmax, draws, rng)});
    }
    return out;
}

double jain_index(const std::vector<double>& x) {
    double s = 0, s2 = 0;
    int k = 0;
    for (std::size_t i = 1; i < x.size(); ++i) { s += x[i]; s2 += x[i] * x[i]; ++k; }
    return s2 > 0 ? s * s / (k * s2) : 1.0;
}

}  // namespace vf
