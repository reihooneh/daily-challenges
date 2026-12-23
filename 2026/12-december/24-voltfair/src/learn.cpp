// learn.cpp - see learn.hpp.
//
// The score is the exact log marginal likelihood of a Bayesian linear
// regression with a normal-inverse-gamma prior (e.g. Murphy 2007,
// "Conjugate Bayesian analysis of the Gaussian distribution", sec. 9;
// Bishop 2006 sec. 3.5). Because each meter's voltage is modelled given its
// parent's, the tree score decomposes over edges just like the BDe score of
// a Bayesian network (Heckerman, Geiger & Chickering 1995), which makes
// local search cheap.
#include "learn.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <numeric>

#include "util.hpp"

namespace vf {

namespace {

// 3x3 symmetric positive-definite helpers.
bool cholesky3(const double A[3][3], double L[3][3]) {
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j) L[i][j] = 0;
    for (int j = 0; j < 3; ++j) {
        double s = A[j][j];
        for (int k = 0; k < j; ++k) s -= L[j][k] * L[j][k];
        if (!(s > 0)) return false;
        L[j][j] = std::sqrt(s);
        for (int i = j + 1; i < 3; ++i) {
            double t = A[i][j];
            for (int k = 0; k < j; ++k) t -= L[i][k] * L[j][k];
            L[i][j] = t / L[j][j];
        }
    }
    return true;
}

void chol_solve3(const double L[3][3], const double b[3], double x[3]) {
    double y[3];
    for (int i = 0; i < 3; ++i) {
        double s = b[i];
        for (int k = 0; k < i; ++k) s -= L[i][k] * y[k];
        y[i] = s / L[i][i];
    }
    for (int i = 2; i >= 0; --i) {
        double s = y[i];
        for (int k = i + 1; k < 3; ++k) s -= L[k][i] * x[k];
        x[i] = s / L[i][i];
    }
}

}  // namespace

void Stats3::add(const double f[3], double y) {
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) S[i][j] += f[i] * f[j];
        b[i] += f[i] * y;
    }
    yy += y * y;
    n += 1;
}

EdgeFit nig_posterior(const Stats3& s, const NIGPrior& pr) {
    // Precision Lambda_n = V0^-1 + S ; mean m_n = Lambda_n^-1 (V0^-1 m0 + b).
    double Ln[3][3], rhs[3];
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) Ln[i][j] = s.S[i][j];
        Ln[i][i] += 1.0 / pr.vdiag[static_cast<std::size_t>(i)];
        rhs[i] = s.b[i] + pr.m[static_cast<std::size_t>(i)] / pr.vdiag[static_cast<std::size_t>(i)];
    }
    double L[3][3];
    if (!cholesky3(Ln, L)) throw Error("posterior precision is not positive definite (degenerate data?)");
    double mn[3];
    chol_solve3(L, rhs, mn);
    // Stable form of b_n: residual sum of squares plus prior penalty.
    double rss = s.yy;
    for (int i = 0; i < 3; ++i) {
        rss -= 2 * mn[i] * s.b[i];
        for (int j = 0; j < 3; ++j) rss += mn[i] * s.S[i][j] * mn[j];
    }
    double pen = 0;
    for (int i = 0; i < 3; ++i) {
        double dlt = mn[i] - pr.m[static_cast<std::size_t>(i)];
        pen += dlt * dlt / pr.vdiag[static_cast<std::size_t>(i)];
    }
    double an = pr.a0 + 0.5 * s.n;
    double bn = pr.b0 + 0.5 * std::max(0.0, rss + pen);
    bn = std::max(bn, 1e-300);
    // log|Vn| - log|V0| = -log|Lambda_n| - sum log vdiag
    double logdet_Ln = 0;
    for (int i = 0; i < 3; ++i) logdet_Ln += 2 * std::log(L[i][i]);
    double logdet_V0 = 0;
    for (double v : pr.vdiag) logdet_V0 += std::log(v);
    EdgeFit f;
    f.log_evidence = -0.5 * s.n * std::log(2 * 3.14159265358979323846) + 0.5 * (-logdet_Ln - logdet_V0) +
                     pr.a0 * std::log(pr.b0) - an * std::log(bn) + std::lgamma(an) - std::lgamma(pr.a0);
    // Vn = Lambda_n^-1, by solving against unit vectors.
    double scale = bn / (an - 1.0);
    for (int j = 0; j < 3; ++j) {
        double e[3] = {0, 0, 0}, col[3];
        e[j] = 1;
        chol_solve3(L, e, col);
        for (int i = 0; i < 3; ++i) f.cov[static_cast<std::size_t>(i)][static_cast<std::size_t>(j)] = scale * col[i];
    }
    for (int i = 0; i < 3; ++i) f.mean[static_cast<std::size_t>(i)] = mn[i];
    f.dof = 2 * an;
    f.sigma = std::sqrt(bn / (an - 1.0));
    return f;
}

// ---------------------------------------------------------------- scorer

TreeScorer::TreeScorer(const MeterData& d, std::vector<int> parent, const NIGPrior& pr)
    : d_(&d), parent_(std::move(parent)), pr_(pr) {
    validate_tree(parent_);
    if (static_cast<int>(parent_.size()) != d.n()) throw Error("tree and data disagree on the number of meters");
    rebuild();
}

void TreeScorer::rebuild() {
    const auto order = topo_order(parent_);
    const std::size_t n = parent_.size();
    // Each home's current from its own measured voltage, in amps.
    P_ = d_->p;
    Q_ = d_->q;
    for (std::size_t i = 0; i < n; ++i)
        for (int t = 0; t < d_->T(); ++t) {
            auto ti = static_cast<std::size_t>(t);
            P_[i][ti] *= 1000.0 / d_->v[i][ti];
            Q_[i][ti] *= 1000.0 / d_->v[i][ti];
        }
    for (auto it = order.rbegin(); it != order.rend(); ++it) {
        auto v = static_cast<std::size_t>(*it);
        if (v == 0) continue;
        auto p = static_cast<std::size_t>(parent_[v]);
        if (p == 0) continue;  // the transformer's own sums are never used
        for (int t = 0; t < d_->T(); ++t) {
            P_[p][static_cast<std::size_t>(t)] += P_[v][static_cast<std::size_t>(t)];
            Q_[p][static_cast<std::size_t>(t)] += Q_[v][static_cast<std::size_t>(t)];
        }
    }
    score_.assign(n, 0.0);
    total_ = 0;
    for (std::size_t a = 1; a < n; ++a) {
        score_[a] = nig_posterior(stats(static_cast<int>(a), parent_[a], -1, 0), pr_).log_evidence;
        total_ += score_[a];
    }
}

Stats3 TreeScorer::stats(int a, int par, int u, double sign) const {
    Stats3 s;
    const auto ai = static_cast<std::size_t>(a), pi = static_cast<std::size_t>(par);
    const auto& va = d_->v[ai];
    const auto& vp = d_->v[pi];
    const auto& Pa = P_[ai];
    const auto& Qa = Q_[ai];
    const bool mod = u >= 0;
    const auto ui = static_cast<std::size_t>(mod ? u : 0);
    for (int t = 0; t < d_->T(); ++t) {
        auto ti = static_cast<std::size_t>(t);
        double P = Pa[ti], Q = Qa[ti];
        if (mod) { P += sign * P_[ui][ti]; Q += sign * Q_[ui][ti]; }
        double f[3] = {1.0, P, Q};
        s.add(f, va[ti] - vp[ti]);
    }
    return s;
}

double TreeScorer::delta_move(int u, int w) const {
    const int p0 = parent_[static_cast<std::size_t>(u)];
    if (w == p0) return 0.0;
    std::vector<int> up_old, up_new;
    for (int a = p0; a != 0; a = parent_[static_cast<std::size_t>(a)]) up_old.push_back(a);
    for (int a = w; a != 0; a = parent_[static_cast<std::size_t>(a)]) up_new.push_back(a);
    // Drop the common part above the lowest common ancestor.
    while (!up_old.empty() && !up_new.empty() && up_old.back() == up_new.back()) {
        up_old.pop_back();
        up_new.pop_back();
    }
    double delta = 0;
    for (int a : up_old)
        delta += nig_posterior(stats(a, parent_[static_cast<std::size_t>(a)], u, -1.0), pr_).log_evidence - score_[static_cast<std::size_t>(a)];
    for (int a : up_new)
        delta += nig_posterior(stats(a, parent_[static_cast<std::size_t>(a)], u, +1.0), pr_).log_evidence - score_[static_cast<std::size_t>(a)];
    delta += nig_posterior(stats(u, w, -1, 0), pr_).log_evidence - score_[static_cast<std::size_t>(u)];
    return delta;
}

void TreeScorer::apply_move(int u, int w) {
    if (in_subtree(parent_, w, u)) throw Error("internal: move would create a loop");
    parent_[static_cast<std::size_t>(u)] = w;
    rebuild();
}

// ---------------------------------------------------------------- search

std::vector<int> spanning_tree_init(const MeterData& d, std::vector<std::vector<double>>* w_out) {
    const int n = d.n();
    const auto nn = static_cast<std::size_t>(n);
    // Time-differenced voltages remove slow common movements of the transformer.
    std::vector<std::vector<double>> dv(nn);
    for (std::size_t i = 0; i < nn; ++i)
        for (int t = 1; t < d.T(); ++t)
            if (d.interval[static_cast<std::size_t>(t)] == d.interval[static_cast<std::size_t>(t - 1)] + 1)
                dv[i].push_back(d.v[i][static_cast<std::size_t>(t)] - d.v[i][static_cast<std::size_t>(t - 1)]);
    const std::size_t m = dv[0].size();
    if (m < 10) throw Error("need consecutive intervals to learn the topology");
    std::vector<std::vector<double>> w(nn, std::vector<double>(nn, 0.0));
    for (std::size_t i = 0; i < nn; ++i)
        for (std::size_t j = i + 1; j < nn; ++j) {
            double s = 0, s2 = 0;
            for (std::size_t t = 0; t < m; ++t) {
                double z = dv[i][t] - dv[j][t];
                s += z;
                s2 += z * z;
            }
            double var = (s2 - s * s / static_cast<double>(m)) / static_cast<double>(m - 1);
            w[i][j] = w[j][i] = var;
        }
    // Prim's algorithm from the transformer (Deka, Backhaus & Chertkov 2018:
    // voltage-difference variance grows along paths, so the minimum spanning
    // tree is the feeder when injections are independent).
    std::vector<int> parent(nn, -1);
    std::vector<double> best(nn, 1e300);
    std::vector<char> in(nn, 0);
    in[0] = 1;
    for (std::size_t j = 1; j < nn; ++j) { best[j] = w[0][j]; parent[j] = 0; }
    for (int it = 1; it < n; ++it) {
        std::size_t pick = 0;
        double bv = 1e301;
        for (std::size_t j = 1; j < nn; ++j)
            if (!in[j] && best[j] < bv) { bv = best[j]; pick = j; }
        in[pick] = 1;
        for (std::size_t j = 1; j < nn; ++j)
            if (!in[j] && w[pick][j] < best[j]) { best[j] = w[pick][j]; parent[j] = static_cast<int>(pick); }
    }
    if (w_out) *w_out = std::move(w);
    return parent;
}


// ---------------------------------------------------------------- joint model

namespace {

// In-place Cholesky of a dense D x D matrix; returns log determinant.
bool chol_dense(std::vector<double>& A, std::size_t D, double& logdet) {
    logdet = 0;
    for (std::size_t j = 0; j < D; ++j) {
        double s = A[j * D + j];
        for (std::size_t k = 0; k < j; ++k) s -= A[j * D + k] * A[j * D + k];
        if (!(s > 0)) return false;
        double l = std::sqrt(s);
        A[j * D + j] = l;
        logdet += 2 * std::log(l);
        for (std::size_t i = j + 1; i < D; ++i) {
            double t = A[i * D + j];
            for (std::size_t k = 0; k < j; ++k) t -= A[i * D + k] * A[j * D + k];
            A[i * D + j] = t / l;
        }
    }
    return true;
}

void chol_dense_solve(const std::vector<double>& L, std::size_t D, std::vector<double>& b) {
    for (std::size_t i = 0; i < D; ++i) {
        double s = b[i];
        for (std::size_t k = 0; k < i; ++k) s -= L[i * D + k] * b[k];
        b[i] = s / L[i * D + i];
    }
    for (std::size_t i = D; i-- > 0;) {
        double s = b[i];
        for (std::size_t k = i + 1; k < D; ++k) s -= L[k * D + i] * b[k];
        b[i] = s / L[i * D + i];
    }
}

}  // namespace

JointFit joint_fit(const MeterData& d, const std::vector<int>& parent, const JointPrior& pr, bool want_cov,
                   const std::vector<Step>& steps) {
    validate_tree(parent);
    const std::size_t n = parent.size(), m = n - 1, K = steps.size();
    if (static_cast<int>(n) != d.n()) throw Error("tree and data disagree on the number of meters");
    if (K > m) throw Error("too many resistance steps");
    for (const auto& st : steps)
        if (st.edge < 1 || st.edge >= static_cast<int>(n)) throw Error("resistance step on an unknown span");
    // Parameters: m offsets, then one coefficient per feature column c >= 1:
    // r_e (column e), x_e (column m+e), step k (column 2m+1+k), each acting
    // through the subtree of its edge.
    const std::size_t F = 2 * m + 1 + K, D = m + (F - 1);
    std::vector<std::size_t> edge_of(F, 0);
    for (std::size_t e = 1; e <= m; ++e) { edge_of[e] = e; edge_of[m + e] = e; }
    for (std::size_t k = 0; k < K; ++k) edge_of[2 * m + 1 + k] = static_cast<std::size_t>(steps[k].edge);
    const auto order = topo_order(parent);
    std::vector<double> size(n, 1.0);
    size[0] = 0;
    for (auto it = order.rbegin(); it != order.rend(); ++it)
        if (*it != 0 && parent[static_cast<std::size_t>(*it)] != 0) size[static_cast<std::size_t>(parent[static_cast<std::size_t>(*it)])] += size[static_cast<std::size_t>(*it)];
    std::vector<char> below(n * n, 0);  // below[i*n+e]: node i lies in S(e)
    for (std::size_t i = 1; i < n; ++i)
        for (int a = static_cast<int>(i); a != 0; a = parent[static_cast<std::size_t>(a)]) below[i * n + static_cast<std::size_t>(a)] = 1;
    auto overlap = [&](std::size_t e, std::size_t f) {
        if (below[f * n + e]) return size[f];  // f inside S(e)
        if (below[e * n + f]) return size[e];
        return 0.0;
    };
    // One pass over time: Gram matrix of the feature columns, and y-side sums.
    std::vector<double> G(F * F, 0.0), xcy(D, 0.0), P(n), Q(n), V(n), g(F);
    double ycy = 0;
    const double nn = static_cast<double>(n);
    for (int t = 0; t < d.T(); ++t) {
        auto ti = static_cast<std::size_t>(t);
        double vbar = 0;
        for (std::size_t i = 0; i < n; ++i) {
            // Each home's current, from its own measured voltage (amps).
            P[i] = d.p[i][ti] * 1000.0 / d.v[i][ti];
            Q[i] = d.q[i][ti] * 1000.0 / d.v[i][ti];
            V[i] = d.v[i][ti];
            vbar += V[i];
        }
        vbar /= nn;
        for (std::size_t i = 0; i < n; ++i) ycy += (V[i] - vbar) * (V[i] - vbar);
        for (std::size_t i = 1; i < n; ++i) xcy[i - 1] += V[i] - vbar;
        V[0] = 0;
        for (auto it = order.rbegin(); it != order.rend(); ++it) {
            auto v = static_cast<std::size_t>(*it);
            if (v == 0) continue;
            auto p = static_cast<std::size_t>(parent[v]);
            if (p == 0) continue;
            P[p] += P[v]; Q[p] += Q[v]; V[p] += V[v];
        }
        g[0] = 1.0;
        for (std::size_t e = 1; e < n; ++e) {
            g[e] = P[e];
            g[m + e] = Q[e];
        }
        const int day = d.day_of(t);
        for (std::size_t k = 0; k < K; ++k) g[2 * m + 1 + k] = day >= steps[k].first_day ? g[static_cast<std::size_t>(steps[k].edge)] : 0.0;
        for (std::size_t c = 1; c < F; ++c) {
            std::size_t e = edge_of[c];
            xcy[m + c - 1] += g[c] * (V[e] - size[e] * vbar);
        }
        for (std::size_t i = 0; i < F; ++i) {
            double gi = g[i];
            if (gi == 0) continue;
            double* row = &G[i * F];
            for (std::size_t j = i; j < F; ++j) row[j] += gi * g[j];
        }
    }
    for (std::size_t i = 0; i < F; ++i)
        for (std::size_t j = 0; j < i; ++j) G[i * F + j] = G[j * F + i];
    // X'CX from the Gram matrix: C = I - 11'/n projects out the transformer's
    // unknown true voltage at every interval.
    const double T = static_cast<double>(d.T());
    std::vector<double> XCX(D * D, 0.0);
    auto at = [&](std::size_t i, std::size_t j) -> double& { return XCX[i * D + j]; };
    for (std::size_t i = 0; i < m; ++i)
        for (std::size_t k = 0; k < m; ++k) at(i, k) = T * ((i == k ? 1.0 : 0.0) - 1.0 / nn);
    for (std::size_t i = 1; i < n; ++i)
        for (std::size_t c = 1; c < F; ++c) {
            std::size_t e = edge_of[c];
            double w = (below[i * n + e] ? 1.0 : 0.0) - size[e] / nn;
            at(i - 1, m + c - 1) = at(m + c - 1, i - 1) = w * G[c];
        }
    for (std::size_t c1 = 1; c1 < F; ++c1)
        for (std::size_t c2 = 1; c2 < F; ++c2) {
            std::size_t e = edge_of[c1], f = edge_of[c2];
            at(m + c1 - 1, m + c2 - 1) = (overlap(e, f) - size[e] * size[f] / nn) * G[c1 * F + c2];
        }
    // Posterior.
    std::vector<double> v0(D), m0(D);
    for (std::size_t i = 0; i < D; ++i) {
        if (i < m) { v0[i] = pr.offset_v; m0[i] = 0.0; }
        else if (i < 2 * m) { v0[i] = pr.rx_v; m0[i] = pr.m_r; }
        else if (i < 3 * m) { v0[i] = pr.rx_v; m0[i] = pr.m_x; }
        else { v0[i] = pr.rx_v; m0[i] = 0.0; }
    }
    std::vector<double> L = XCX, mn(D);
    for (std::size_t i = 0; i < D; ++i) {
        L[i * D + i] += 1.0 / v0[i];
        mn[i] = xcy[i] + m0[i] / v0[i];
    }
    double logdet_L = 0;
    if (!chol_dense(L, D, logdet_L)) throw Error("joint posterior is not positive definite (degenerate data?)");
    chol_dense_solve(L, D, mn);
    double rss = ycy, pen = 0, logdet_V0 = 0;
    for (std::size_t i = 0; i < D; ++i) {
        rss -= 2 * mn[i] * xcy[i];
        double row = 0;
        for (std::size_t j = 0; j < D; ++j) row += XCX[i * D + j] * mn[j];
        rss += mn[i] * row;
        pen += (mn[i] - m0[i]) * (mn[i] - m0[i]) / v0[i];
        logdet_V0 += std::log(v0[i]);
    }
    const double N = T * static_cast<double>(m);
    const double an = pr.a0 + 0.5 * N;
    const double bn = std::max(pr.b0 + 0.5 * std::max(0.0, rss + pen), 1e-300);
    JointFit jf;
    jf.m = static_cast<int>(m);
    jf.steps = steps;
    jf.mean = mn;
    jf.sigma = std::sqrt(bn / (an - 1.0));
    jf.log_evidence = -0.5 * N * std::log(2 * 3.14159265358979323846) - 0.5 * logdet_L - 0.5 * logdet_V0 + pr.a0 * std::log(pr.b0) -
                      an * std::log(bn) + std::lgamma(an) - std::lgamma(pr.a0);
    if (want_cov) {
        const double scale = bn / (an - 1.0);
        jf.cov.assign(D * D, 0.0);
        std::vector<double> col(D);
        for (std::size_t j = 0; j < D; ++j) {
            std::fill(col.begin(), col.end(), 0.0);
            col[j] = 1.0;
            chol_dense_solve(L, D, col);
            for (std::size_t i = 0; i < D; ++i) jf.cov[i * D + j] = scale * col[i];
        }
    }
    return jf;
}

Feeder model_from_joint(const MeterData& d, const std::vector<int>& parent, const JointFit& jf, double vnom) {
    Feeder f;
    f.vnom = vnom;
    f.names = d.meters;
    f.parent = parent;
    const std::size_t n = parent.size(), m = n - 1, K = jf.steps.size(), D = 3 * m + K;
    if (jf.mean.size() != D || jf.cov.size() != D * D) throw Error("internal: joint fit without covariance");
    // The network as it is NOW: r_e plus any resistance step on it.
    // Map M (2m x D) from parameters to current (r_1..r_m, x_1..x_m).
    std::vector<std::vector<std::pair<std::size_t, double>>> M(2 * m);
    for (std::size_t e = 1; e <= m; ++e) {
        M[e - 1].push_back({m + e - 1, 1.0});
        M[m + e - 1].push_back({2 * m + e - 1, 1.0});
    }
    for (std::size_t k = 0; k < K; ++k) M[static_cast<std::size_t>(jf.steps[k].edge) - 1].push_back({3 * m + k, 1.0});
    auto mean_of = [&](std::size_t a) {
        double s = 0;
        for (auto [i, w] : M[a]) s += w * jf.mean[i];
        return s;
    };
    auto cov_of = [&](std::size_t a, std::size_t b) {
        double s = 0;
        for (auto [i, wi] : M[a])
            for (auto [j, wj] : M[b]) s += wi * wj * jf.cov[i * D + j];
        return s;
    };
    f.r.assign(n, 0); f.x.assign(n, 0); f.var_r.assign(n, 0); f.var_x.assign(n, 0); f.cov_rx.assign(n, 0);
    for (std::size_t e = 1; e < n; ++e) {
        std::size_t ir = e - 1, ix = m + e - 1;
        f.r[e] = mean_of(ir);
        f.x[e] = mean_of(ix);
        f.var_r[e] = cov_of(ir, ir);
        f.var_x[e] = cov_of(ix, ix);
        f.cov_rx[e] = cov_of(ir, ix);
        for (std::size_t fa = 1; fa < e; ++fa)
            f.cross[{static_cast<int>(e), static_cast<int>(fa)}] = {cov_of(ir, fa - 1), cov_of(ir, m + fa - 1), cov_of(ix, fa - 1),
                                                                     cov_of(ix, m + fa - 1)};
    }
    validate_tree(f.parent);
    return f;
}

void apply_steps(const MeterData& d, LearnResult& res, const std::vector<Step>& steps, const LearnOptions& opt, double vnom) {
    JointFit jf = joint_fit(d, res.parent, opt.joint, true, steps);
    res.model = model_from_joint(d, res.parent, jf, vnom);
    res.steps = steps;
}

double score_tree(const MeterData& d, const std::vector<int>& parent, const NIGPrior& pr) {
    return TreeScorer(d, parent, pr).total();
}

std::vector<EdgeFit> fit_known_tree(const MeterData& d, const std::vector<int>& parent, const NIGPrior& pr) {
    TreeScorer sc(d, parent, pr);
    std::vector<EdgeFit> fits(parent.size());
    for (std::size_t a = 1; a < parent.size(); ++a) fits[a] = nig_posterior(sc.stats(static_cast<int>(a), parent[a], -1, 0), pr);
    return fits;
}

Feeder model_from_fits(const MeterData& d, const std::vector<int>& parent, const std::vector<EdgeFit>& fits, double vnom) {
    Feeder f;
    f.vnom = vnom;
    f.names = d.meters;
    f.parent = parent;
    const std::size_t n = parent.size();
    f.r.assign(n, 0); f.x.assign(n, 0); f.var_r.assign(n, 0); f.var_x.assign(n, 0); f.cov_rx.assign(n, 0);
    for (std::size_t a = 1; a < n; ++a) {
        f.r[a] = fits[a].mean[1];
        f.x[a] = fits[a].mean[2];
        f.var_r[a] = fits[a].cov[1][1];
        f.var_x[a] = fits[a].cov[2][2];
        f.cov_rx[a] = fits[a].cov[1][2];
    }
    validate_tree(f.parent);
    return f;
}

LearnResult learn_feeder(const MeterData& d, double vnom, const LearnOptions& opt, const std::vector<Step>& steps,
                         const std::vector<int>& init) {
    if (opt.candidates < 1 || opt.candidates > kMaxMeters) throw Error("candidates must be 1-" + std::to_string(kMaxMeters));
    LearnResult res;
    std::vector<std::vector<double>> w;
    res.mst_parent = spanning_tree_init(d, &w);
    const int n = d.n();
    // Candidate parents: the nearest nodes in voltage-difference variance.
    std::vector<std::vector<int>> cand(static_cast<std::size_t>(n));
    for (int u = 1; u < n; ++u) {
        std::vector<int> others;
        for (int j = 0; j < n; ++j)
            if (j != u) others.push_back(j);
        const auto& wu = w[static_cast<std::size_t>(u)];
        std::sort(others.begin(), others.end(), [&](int a, int b) { return wu[static_cast<std::size_t>(a)] < wu[static_cast<std::size_t>(b)]; });
        others.resize(std::min<std::size_t>(others.size(), static_cast<std::size_t>(opt.candidates)));
        cand[static_cast<std::size_t>(u)] = others;
    }
    TreeScorer sc(d, res.mst_parent, opt.prior);
    res.mst_score = sc.total();
    // Moves tried for u: its nearest nodes, plus every node on the path from
    // its current parent to the transformer ("shortcut" moves, which the
    // nearest-neighbour list misses when a long branch hides the true parent).
    auto moves_for = [&](int u) {
        std::vector<int> c = cand[static_cast<std::size_t>(u)];
        for (int a = sc.parent()[static_cast<std::size_t>(u)]; a != -1; a = sc.parent()[static_cast<std::size_t>(a)]) c.push_back(a);
        std::sort(c.begin(), c.end());
        c.erase(std::unique(c.begin(), c.end()), c.end());
        return c;
    };
    for (res.sweeps = 1; res.sweeps <= opt.max_sweeps; ++res.sweeps) {
        bool improved = false;
        // Phase 1: re-attach one node (with its subtree) somewhere better.
        for (int u = 1; u < n; ++u) {
            double best = 1e-6;
            int bw = -1;
            for (int wv : moves_for(u)) {
                if (wv == sc.parent()[static_cast<std::size_t>(u)] || in_subtree(sc.parent(), wv, u)) continue;
                double dl = sc.delta_move(u, wv);
                if (dl > best) { best = dl; bw = wv; }
            }
            if (bw >= 0) {
                sc.apply_move(u, bw);
                ++res.moves;
                improved = true;
            }
        }
        if (improved) continue;
        // Phase 2: swap a node with its parent along a chain (u takes the
        // parent's place), which single re-attachments cannot do in one step.
        for (int u = 1; u < n; ++u) {
            int p = sc.parent()[static_cast<std::size_t>(u)];
            if (p == 0) continue;
            std::vector<int> np = sc.parent();
            np[static_cast<std::size_t>(u)] = np[static_cast<std::size_t>(p)];
            np[static_cast<std::size_t>(p)] = u;
            TreeScorer alt(d, np, opt.prior);
            if (alt.total() > sc.total() + 1e-6) {
                sc = std::move(alt);
                ++res.moves;
                improved = true;
            }
        }
        if (!improved) break;
    }
    res.sweeps = std::min(res.sweeps, opt.max_sweeps);
    res.parent = sc.parent();
    res.fast_parent = res.parent;
    res.score = sc.total();
    if (!init.empty()) {
        // Start the joint search from a given tree (e.g. the previous round).
        if (init.size() != res.parent.size()) throw Error("initial tree has the wrong size");
        validate_tree(init);
        res.parent = init;
    }

    // Stage 3: the per-span score treats each span's noise as independent,
    // but a meter's noise is shared by the span above and below it. The joint
    // model is exact about that, so re-search with it (bounded in time).
    const auto t_start = std::chrono::steady_clock::now();
    auto elapsed = [&] { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t_start).count(); };
    std::vector<int> cur = res.parent;
    std::vector<Step> cur_steps = steps;
    double cur_score = joint_fit(d, cur, opt.joint, false, cur_steps).log_evidence;
    auto near_moves = [&](int u, const std::vector<int>& par) {
        std::vector<int> c = cand[static_cast<std::size_t>(u)];
        if (c.size() > static_cast<std::size_t>(opt.refine_candidates)) c.resize(static_cast<std::size_t>(opt.refine_candidates));
        for (int a = par[static_cast<std::size_t>(u)]; a != -1; a = par[static_cast<std::size_t>(a)]) c.push_back(a);
        std::sort(c.begin(), c.end());
        c.erase(std::unique(c.begin(), c.end()), c.end());
        return c;
    };
    // A resistance step found on the wrong tree sits on the wrong span, so
    // steps may travel with a swap or move to a neighbouring span.
    auto moved_step = [](std::vector<Step> st, int from, int to) {
        for (auto& x : st)
            if (x.edge == from) x.edge = to;
            else if (x.edge == to) x.edge = from;
        return st;
    };
    res.refined = opt.refine && n - 1 <= opt.refine_max_meters;
    if (res.refined) {
        for (int sweep = 0; sweep < opt.max_sweeps && elapsed() < opt.refine_seconds; ++sweep) {
            bool improved = false;
            for (int u = 1; u < n && elapsed() < opt.refine_seconds; ++u) {
                double best = cur_score + 1e-6;
                std::vector<int> best_tree;
                std::vector<Step> best_steps;
                auto consider = [&](const std::vector<int>& np, const std::vector<Step>& ns) {
                    double sc2 = joint_fit(d, np, opt.joint, false, ns).log_evidence;
                    if (sc2 > best) { best = sc2; best_tree = np; best_steps = ns; }
                };
                for (int wv : near_moves(u, cur)) {
                    if (wv == cur[static_cast<std::size_t>(u)] || in_subtree(cur, wv, u)) continue;
                    std::vector<int> np = cur;
                    np[static_cast<std::size_t>(u)] = wv;
                    consider(np, cur_steps);
                }
                int p = cur[static_cast<std::size_t>(u)];
                if (p != 0) {
                    std::vector<int> np = cur;
                    np[static_cast<std::size_t>(u)] = np[static_cast<std::size_t>(p)];
                    np[static_cast<std::size_t>(p)] = u;
                    consider(np, cur_steps);
                    bool has = false;
                    for (const auto& x : cur_steps) has = has || x.edge == u || x.edge == p;
                    if (has) {
                        consider(np, moved_step(cur_steps, u, p));
                        consider(cur, moved_step(cur_steps, u, p));
                    }
                }
                if (!best_tree.empty()) {
                    cur = best_tree;
                    cur_steps = best_steps;
                    cur_score = best;
                    ++res.refine_moves;
                    improved = true;
                }
            }
            if (!improved) break;
        }
    }
    res.parent = cur;
    res.joint_score = cur_score;
    // Conditional posterior of each node's parent given the rest of the tree,
    // over the alternatives the search considers.
    res.confidence.assign(static_cast<std::size_t>(n), 1.0);
    res.runner_up.assign(static_cast<std::size_t>(n), -1);
    if (res.refined) {
        for (int u = 1; u < n; ++u) {
            double z = 1.0, best = -1e300;
            for (int wv : near_moves(u, cur)) {
                if (wv == cur[static_cast<std::size_t>(u)] || in_subtree(cur, wv, u)) continue;
                std::vector<int> np = cur;
                np[static_cast<std::size_t>(u)] = wv;
                double dl = joint_fit(d, np, opt.joint, false, cur_steps).log_evidence - cur_score;
                z += std::exp(std::min(dl, 700.0));
                if (dl > best) { best = dl; res.runner_up[static_cast<std::size_t>(u)] = wv; }
            }
            res.confidence[static_cast<std::size_t>(u)] = 1.0 / z;
        }
    } else {
        TreeScorer fin(d, cur, opt.prior);
        for (int u = 1; u < n; ++u) {
            double z = 1.0, best = -1e300;
            for (int wv : moves_for(u)) {
                if (wv == cur[static_cast<std::size_t>(u)] || in_subtree(cur, wv, u)) continue;
                double dl = fin.delta_move(u, wv);
                z += std::exp(std::min(dl, 700.0));
                if (dl > best) { best = dl; res.runner_up[static_cast<std::size_t>(u)] = wv; }
            }
            res.confidence[static_cast<std::size_t>(u)] = 1.0 / z;
        }
    }
    JointFit jf = joint_fit(d, cur, opt.joint, true, cur_steps);
    res.steps = cur_steps;
    res.model = model_from_joint(d, cur, jf, vnom);
    // Per-span summaries in the EdgeFit form (offset, r, x).
    const std::size_t m = static_cast<std::size_t>(n - 1), D = 3 * m;
    res.fits.assign(static_cast<std::size_t>(n), EdgeFit{});
    for (std::size_t e = 1; e < static_cast<std::size_t>(n); ++e) {
        std::size_t idx[3] = {e - 1, m + e - 1, 2 * m + e - 1};
        for (int i = 0; i < 3; ++i) {
            res.fits[e].mean[static_cast<std::size_t>(i)] = jf.mean[idx[i]];
            for (int j = 0; j < 3; ++j) res.fits[e].cov[static_cast<std::size_t>(i)][static_cast<std::size_t>(j)] = jf.cov[idx[i] * D + idx[j]];
        }
        res.fits[e].sigma = jf.sigma;
        res.fits[e].dof = 2 * opt.joint.a0 + static_cast<double>(d.T()) * static_cast<double>(m);
        res.fits[e].log_evidence = jf.log_evidence;
    }
    return res;
}

}  // namespace vf
