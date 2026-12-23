// watch.cpp - see watch.hpp.
//
// For each span, y_t = v_child - v_parent is regressed on F_t = (1, P_t/v, Q_t/v).
// A resistance step of size delta from day tau adds the regressor
// z_t = F_t[1] * [day(t) >= tau]. With M = I - F (F'F)^-1 F', the drop in the
// residual sum of squares from adding z is (z'My)^2 / z'Mz, so the generalised
// likelihood ratio (Hinkley 1970; Siegmund & Venkatraman 1995) is
//   max_tau  (z'My)^2 / (z'Mz * s2),   counting only increases (z'My > 0).
// All the z-sums are suffix sums, so each span costs O(T + days).
#include "watch.hpp"

#include <algorithm>
#include <array>
#include <cmath>

namespace vf {

namespace {

// Solves a small symmetric system by Gaussian elimination with partial pivoting.
bool solve_small(std::vector<std::vector<double>> A, std::vector<double> b, std::vector<double>& x) {
    const std::size_t n = b.size();
    for (std::size_t c = 0; c < n; ++c) {
        std::size_t piv = c;
        for (std::size_t r = c + 1; r < n; ++r)
            if (std::fabs(A[r][c]) > std::fabs(A[piv][c])) piv = r;
        if (std::fabs(A[piv][c]) < 1e-14) return false;
        std::swap(A[c], A[piv]);
        std::swap(b[c], b[piv]);
        for (std::size_t r = c + 1; r < n; ++r) {
            double f = A[r][c] / A[c][c];
            for (std::size_t k = c; k < n; ++k) A[r][k] -= f * A[c][k];
            b[r] -= f * b[c];
        }
    }
    x.assign(n, 0);
    for (std::size_t i = n; i-- > 0;) {
        double s = b[i];
        for (std::size_t k = i + 1; k < n; ++k) s -= A[i][k] * x[k];
        x[i] = s / A[i][i];
    }
    return true;
}

struct Design {
    std::vector<std::array<double, 3>> F;
    std::vector<int> day;
    int days = 0;
};

struct Glr { double stat = 0; int day = -1; double delta = 0; };

// The GLR for one response vector y over one design.
Glr glr(const Design& D, const std::vector<double>& y, int min_before) {
    const std::size_t T = y.size();
    std::vector<std::vector<double>> FtF(3, std::vector<double>(3, 0.0));
    std::vector<double> Fty(3, 0.0);
    for (std::size_t t = 0; t < T; ++t)
        for (int i = 0; i < 3; ++i) {
            for (int j = 0; j < 3; ++j) FtF[static_cast<std::size_t>(i)][static_cast<std::size_t>(j)] += D.F[t][static_cast<std::size_t>(i)] * D.F[t][static_cast<std::size_t>(j)];
            Fty[static_cast<std::size_t>(i)] += D.F[t][static_cast<std::size_t>(i)] * y[t];
        }
    for (int i = 0; i < 3; ++i) FtF[static_cast<std::size_t>(i)][static_cast<std::size_t>(i)] += 1e-9;
    std::vector<double> beta;
    if (!solve_small(FtF, Fty, beta)) return {};
    double rss = 0;
    for (std::size_t t = 0; t < T; ++t) {
        double e = y[t] - (D.F[t][0] * beta[0] + D.F[t][1] * beta[1] + D.F[t][2] * beta[2]);
        rss += e * e;
    }
    double s2 = rss / static_cast<double>(T - 3);
    if (!(s2 > 0)) return {};
    // Suffix sums by day.
    const std::size_t nd = static_cast<std::size_t>(D.days);
    std::vector<double> zz(nd + 1, 0), zy(nd + 1, 0);
    std::vector<std::array<double, 3>> zF(nd + 1, {0, 0, 0});
    for (std::size_t t = 0; t < T; ++t) {
        auto dd = static_cast<std::size_t>(D.day[t]);
        double z = D.F[t][1];
        zz[dd] += z * z;
        zy[dd] += z * y[t];
        for (int i = 0; i < 3; ++i) zF[dd][static_cast<std::size_t>(i)] += z * D.F[t][static_cast<std::size_t>(i)];
    }
    for (std::size_t dd = nd; dd-- > 0;) {
        zz[dd] += zz[dd + 1];
        zy[dd] += zy[dd + 1];
        for (int i = 0; i < 3; ++i) zF[dd][static_cast<std::size_t>(i)] += zF[dd + 1][static_cast<std::size_t>(i)];
    }
    Glr best;
    for (int tau = min_before; tau < D.days; ++tau) {
        auto ti = static_cast<std::size_t>(tau);
        if (zz[ti] <= 0) continue;
        std::vector<double> zFv(zF[ti].begin(), zF[ti].end()), w;
        if (!solve_small(FtF, zFv, w)) continue;
        double zMz = zz[ti];
        double zMy = zy[ti];
        for (int i = 0; i < 3; ++i) {
            zMz -= zFv[static_cast<std::size_t>(i)] * w[static_cast<std::size_t>(i)];
            zMy -= zFv[static_cast<std::size_t>(i)] * beta[static_cast<std::size_t>(i)];
        }
        if (zMz <= 1e-12 * zz[ti] || zMy <= 0) continue;
        double st = zMy * zMy / (zMz * s2);
        if (st > best.stat) { best.stat = st; best.day = tau; best.delta = zMy / zMz; }
    }
    return best;
}

}  // namespace

WatchResult watch_neutrals(const MeterData& d0, const Feeder& model, const WatchOptions& opt) {
    if (!(opt.alpha > 0 && opt.alpha < 0.5)) throw Error("alpha must be between 0 and 0.5");
    if (opt.bootstrap < 20 || opt.bootstrap > 20000) throw Error("bootstrap draws must be 20-20000");
    if (opt.min_days_before < 1 || opt.min_days_before > 60) throw Error("baseline days must be 1-60");
    const MeterData d = align_to(d0, model);
    const int n = model.n();
    const auto order = topo_order(model.parent);
    WatchResult res;
    res.days = d.day_of(d.T() - 1) - d.day_of(0) + 1;
    if (res.days < opt.min_days_before + 2) throw Error("not enough days to look for a change");
    const int day0 = d.day_of(0);
    // Subtree sums of the measured export.
    std::vector<std::vector<double>> P = d.p, Q = d.q;
    for (std::size_t i = 0; i < static_cast<std::size_t>(n); ++i)
        for (std::size_t t = 0; t < static_cast<std::size_t>(d.T()); ++t) {
            P[i][t] *= 1000.0 / d.v[i][t];  // amps, from each home's own voltage
            Q[i][t] *= 1000.0 / d.v[i][t];
        }
    for (auto it = order.rbegin(); it != order.rend(); ++it) {
        auto v = static_cast<std::size_t>(*it);
        if (v == 0) continue;
        auto p = static_cast<std::size_t>(model.parent[v]);
        if (p == 0) continue;
        for (std::size_t t = 0; t < static_cast<std::size_t>(d.T()); ++t) { P[p][t] += P[v][t]; Q[p][t] += Q[v][t]; }
    }
    Rng rng(opt.seed);
    std::vector<double> null_stats;
    std::vector<Design> designs(static_cast<std::size_t>(n));
    std::vector<std::vector<double>> ys(static_cast<std::size_t>(n));
    res.edges.assign(static_cast<std::size_t>(n), WatchEdge{});
    for (int a = 1; a < n; ++a) {
        auto ai = static_cast<std::size_t>(a), pi = static_cast<std::size_t>(model.parent[ai]);
        Design& D = designs[ai];
        D.days = res.days;
        std::vector<double>& y = ys[ai];
        for (int t = 0; t < d.T(); ++t) {
            auto ti = static_cast<std::size_t>(t);
            D.F.push_back({1.0, P[ai][ti], Q[ai][ti]});
            D.day.push_back(d.day_of(t) - day0);
            y.push_back(d.v[ai][ti] - d.v[pi][ti]);
        }
        Glr g = glr(D, y, opt.min_days_before);
        WatchEdge& e = res.edges[ai];
        e.node = a;
        e.stat = g.stat;
        e.day = g.day < 0 ? -1 : g.day + day0;
        // Resistance before and after, from the four-parameter fit at that day,
        // with the same weak prior as the fit (ridge) so spans with little
        // flow do not give wild numbers.
        std::vector<std::vector<double>> A(4, std::vector<double>(4, 0.0));
        std::vector<double> b(4, 0.0), beta;
        for (std::size_t t = 0; t < y.size(); ++t) {
            double f[4] = {D.F[t][0], D.F[t][1], D.F[t][2], (g.day >= 0 && D.day[t] >= g.day) ? D.F[t][1] : 0.0};
            for (int i = 0; i < 4; ++i) {
                for (int j = 0; j < 4; ++j) A[static_cast<std::size_t>(i)][static_cast<std::size_t>(j)] += f[i] * f[j];
                b[static_cast<std::size_t>(i)] += f[i] * y[t];
            }
        }
        const double s2p = 0.15 * 0.15;  // typical span noise variance, V^2
        const double pm[4] = {0.0, 0.05, 0.02, 0.0}, pv[4] = {25.0, 0.25, 0.25, 0.25};
        for (int i = 0; i < 4; ++i) {
            A[static_cast<std::size_t>(i)][static_cast<std::size_t>(i)] += s2p / (s2p * pv[i]);
            b[static_cast<std::size_t>(i)] += pm[i] / pv[i];
        }
        if (solve_small(A, b, beta)) { e.r_before = beta[1]; e.r_after = beta[1] + beta[3]; }
        // Bootstrap under "no change": the fitted no-change model plus its own
        // residuals with one random sign per day (a dependent wild bootstrap,
        // Wu 1986; Shao 2010), which keeps the within-day correlation and the
        // load-dependent spread of real residuals.
        std::vector<std::vector<double>> FtF(3, std::vector<double>(3, 0.0));
        std::vector<double> Fty(3, 0.0), b3;
        for (std::size_t t = 0; t < y.size(); ++t)
            for (int i = 0; i < 3; ++i) {
                for (int j = 0; j < 3; ++j) FtF[static_cast<std::size_t>(i)][static_cast<std::size_t>(j)] += D.F[t][static_cast<std::size_t>(i)] * D.F[t][static_cast<std::size_t>(j)];
                Fty[static_cast<std::size_t>(i)] += D.F[t][static_cast<std::size_t>(i)] * y[t];
            }
        for (int i = 0; i < 3; ++i) FtF[static_cast<std::size_t>(i)][static_cast<std::size_t>(i)] += 1e-9;
        if (!solve_small(FtF, Fty, b3)) continue;
        std::vector<double> fitted(y.size()), resid(y.size()), ystar(y.size());
        for (std::size_t t = 0; t < y.size(); ++t) {
            fitted[t] = D.F[t][0] * b3[0] + D.F[t][1] * b3[1] + D.F[t][2] * b3[2];
            resid[t] = y[t] - fitted[t];
        }
        std::vector<double> sign(static_cast<std::size_t>(D.days));
        for (int bdraw = 0; bdraw < opt.bootstrap; ++bdraw) {
            for (auto& sg : sign) sg = (rng() & 1u) ? 1.0 : -1.0;
            for (std::size_t t = 0; t < y.size(); ++t)
                ystar[t] = fitted[t] + resid[t] * sign[static_cast<std::size_t>(D.day[t])];
            null_stats.push_back(glr(D, ystar, opt.min_days_before).stat);
        }
    }
    // The null law of the GLR is close to pivotal across spans, so the draws
    // are pooled and the threshold is their 1 - alpha/(spans) quantile
    // (Bonferroni), which bounds the chance of any false alarm by alpha.
    std::sort(null_stats.begin(), null_stats.end());
    double level = 1.0 - opt.alpha / static_cast<double>(n - 1);
    res.threshold = quantile_sorted(null_stats, level);
    for (int a = 1; a < n; ++a) {
        WatchEdge& e = res.edges[static_cast<std::size_t>(a)];
        e.alarm = e.stat > res.threshold && e.day >= 0;
    }
    return res;
}

std::vector<Step> steps_from(const WatchResult& w) {
    std::vector<Step> out;
    for (const auto& e : w.edges)
        if (e.alarm && e.day >= 0) out.push_back({e.node, e.day});
    return out;
}

LearnWatch learn_and_watch(const MeterData& d, double vnom, const LearnOptions& lo, const WatchOptions& wo, int rounds) {
    if (rounds < 1 || rounds > 10) throw Error("rounds must be 1-10");
    LearnWatch out;
    out.learned = learn_feeder(d, vnom, lo);
    std::vector<Step> steps;
    for (out.rounds = 1; out.rounds <= rounds; ++out.rounds) {
        out.watch = watch_neutrals(d, out.learned.model, wo);
        std::vector<Step> next = steps_from(out.watch);
        bool same = next.size() == steps.size();
        for (std::size_t k = 0; same && k < next.size(); ++k)
            same = next[k].edge == steps[k].edge && next[k].first_day == steps[k].first_day;
        if (same) break;
        steps = next;
        out.learned = learn_feeder(d, vnom, lo, steps, out.learned.parent);
    }
    out.rounds = std::min(out.rounds, rounds);
    return out;
}

}  // namespace vf
