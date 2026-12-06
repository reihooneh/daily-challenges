#include "ukf.hpp"

#include <algorithm>
#include <cmath>
#include <random>
#include <stdexcept>

namespace wc {

Unscented::Unscented(std::size_t n, UnscentedParams p) : n_(n) {
    lambda_ = p.alpha * p.alpha * (static_cast<double>(n) + p.kappa) - static_cast<double>(n);
    const double c = static_cast<double>(n) + lambda_;
    if (!(c > 0)) throw std::invalid_argument("unscented: n + lambda must be positive");
    const bool centre = std::fabs(lambda_) > 1e-12 || p.beta != 0.0;
    const std::size_t count = centre ? 2 * n + 1 : 2 * n;
    wm_.assign(count, 1.0 / (2.0 * c));
    wc_.assign(count, 1.0 / (2.0 * c));
    if (centre) {
        wm_[2 * n] = lambda_ / c;
        wc_[2 * n] = lambda_ / c + (1.0 - p.alpha * p.alpha + p.beta);
    }
}

std::vector<Vec> Unscented::sigma_points(const Gaussian& g) const {
    const double c = static_cast<double>(n_) + lambda_;
    Mat P = g.P;
    for (double& v : P.a) v *= c;
    const Mat L = cholesky(P);
    std::vector<Vec> pts;
    pts.reserve(wm_.size());
    for (std::size_t j = 0; j < n_; ++j) {
        Vec a = g.m, b = g.m;
        for (std::size_t i = 0; i < n_; ++i) {
            a[i] += L(i, j);
            b[i] -= L(i, j);
        }
        pts.push_back(std::move(a));
        pts.push_back(std::move(b));
    }
    if (wm_.size() == 2 * n_ + 1) pts.push_back(g.m);
    return pts;
}

PredictResult ukf_predict(const Unscented& ut, const Gaussian& g, const Transition& f, const Mat& Q) {
    const auto pts = ut.sigma_points(g);
    const std::size_t n = g.m.size();
    std::vector<Vec> prop;
    prop.reserve(pts.size());
    for (const Vec& p : pts) prop.push_back(f(p));
    Vec m(n, 0.0);
    for (std::size_t s = 0; s < prop.size(); ++s)
        for (std::size_t i = 0; i < n; ++i) m[i] += ut.wm()[s] * prop[s][i];
    Mat P = Q;
    Mat C(n, n);
    for (std::size_t s = 0; s < prop.size(); ++s) {
        const double w = ut.wc()[s];
        for (std::size_t i = 0; i < n; ++i) {
            const double di = prop[s][i] - m[i];
            const double ei = pts[s][i] - g.m[i];
            for (std::size_t j = 0; j < n; ++j) {
                P(i, j) += w * di * (prop[s][j] - m[j]);
                C(i, j) += w * ei * (prop[s][j] - m[j]);
            }
        }
    }
    symmetrize(P);
    return {{m, P}, C};
}

UpdateResult ukf_update(const Unscented& ut, const Gaussian& g, double z, const Observation& h,
                        double r, double gate) {
    const auto pts = ut.sigma_points(g);
    const std::size_t n = g.m.size();
    Vec zs(pts.size());
    double zm = 0.0;
    for (std::size_t s = 0; s < pts.size(); ++s) {
        zs[s] = h(pts[s]);
        zm += ut.wm()[s] * zs[s];
    }
    double szz = r;
    Vec pxz(n, 0.0);
    for (std::size_t s = 0; s < pts.size(); ++s) {
        const double dz = zs[s] - zm;
        szz += ut.wc()[s] * dz * dz;
        for (std::size_t i = 0; i < n; ++i) pxz[i] += ut.wc()[s] * (pts[s][i] - g.m[i]) * dz;
    }
    UpdateResult out;
    out.innovation = z - zm;
    out.innovation_var = szz;
    out.nis = out.innovation * out.innovation / szz;
    if (gate > 0.0 && out.nis > gate) {
        out.rejected = true;
        out.post = g;
        return out;
    }
    Gaussian post = g;
    for (std::size_t i = 0; i < n; ++i) post.m[i] += pxz[i] / szz * out.innovation;
    // Joseph-free form P - K S K^T with K = pxz / szz.
    for (std::size_t i = 0; i < n; ++i)
        for (std::size_t j = 0; j < n; ++j) post.P(i, j) -= pxz[i] * pxz[j] / szz;
    symmetrize(post.P);
    out.post = post;
    return out;
}

std::vector<Gaussian> urts_smooth(const std::vector<SmootherStep>& steps, const Gaussian& last) {
    std::vector<Gaussian> out(steps.size() + 1);
    out.back() = last;
    for (std::size_t k = steps.size(); k-- > 0;) {
        const SmootherStep& s = steps[k];
        const Mat G = s.cross * spd_inverse(s.predicted.P);
        const Gaussian& next = out[k + 1];
        Vec dm(next.m.size());
        for (std::size_t i = 0; i < dm.size(); ++i) dm[i] = next.m[i] - s.predicted.m[i];
        Gaussian g;
        g.m = s.filtered.m;
        const Vec corr = G * dm;
        for (std::size_t i = 0; i < g.m.size(); ++i) g.m[i] += corr[i];
        g.P = s.filtered.P + G * (next.P - s.predicted.P) * transpose(G);
        symmetrize(g.P);
        out[k] = g;
    }
    return out;
}

ParticleResult particle_filter(const Gaussian& prior, std::size_t np,
                               const std::vector<Transition>& steps, const Vec& q_diag,
                               const std::vector<double>& z, const Observation& h,
                               const std::vector<double>& r, std::uint64_t seed,
                               const std::function<void(Vec&)>& constrain) {
    if (steps.size() != z.size() || z.size() != r.size())
        throw std::invalid_argument("particle_filter: length mismatch");
    std::mt19937_64 rng(seed);
    std::normal_distribution<double> nd(0.0, 1.0);
    std::uniform_real_distribution<double> ud(0.0, 1.0);
    const std::size_t n = prior.m.size();
    const Mat L = cholesky(prior.P);
    std::vector<Vec> parts(np, Vec(n));
    for (auto& p : parts) {
        Vec e(n);
        for (double& v : e) v = nd(rng);
        const Vec d = L * e;
        for (std::size_t i = 0; i < n; ++i) p[i] = prior.m[i] + d[i];
        constrain(p);
    }
    Vec w(np, 1.0 / static_cast<double>(np));
    double ess_min = static_cast<double>(np);
    for (std::size_t k = 0; k < steps.size(); ++k) {
        for (auto& p : parts) {
            p = steps[k](p);
            for (std::size_t i = 0; i < n; ++i) p[i] += std::sqrt(q_diag[i]) * nd(rng);
            constrain(p);
        }
        double maxlog = -1e300;
        Vec lw(np);
        for (std::size_t i = 0; i < np; ++i) {
            const double d = z[k] - h(parts[i]);
            lw[i] = std::log(w[i]) - 0.5 * d * d / r[k];
            maxlog = std::max(maxlog, lw[i]);
        }
        double sum = 0.0;
        for (std::size_t i = 0; i < np; ++i) sum += (w[i] = std::exp(lw[i] - maxlog));
        double sq = 0.0;
        for (double& v : w) {
            v /= sum;
            sq += v * v;
        }
        const double ess = 1.0 / sq;
        ess_min = std::min(ess_min, ess);
        if (ess < 0.5 * static_cast<double>(np)) {  // systematic resampling
            std::vector<Vec> next;
            next.reserve(np);
            const double step = 1.0 / static_cast<double>(np);
            double u = ud(rng) * step, c = w[0];
            std::size_t j = 0;
            for (std::size_t i = 0; i < np; ++i) {
                while (u > c && j + 1 < np) c += w[++j];
                next.push_back(parts[j]);
                u += step;
            }
            parts.swap(next);
            std::fill(w.begin(), w.end(), step);
        }
    }
    ParticleResult res;
    res.mean.assign(n, 0.0);
    res.sd.assign(n, 0.0);
    for (std::size_t i = 0; i < np; ++i)
        for (std::size_t j = 0; j < n; ++j) res.mean[j] += w[i] * parts[i][j];
    for (std::size_t i = 0; i < np; ++i)
        for (std::size_t j = 0; j < n; ++j) res.sd[j] += w[i] * std::pow(parts[i][j] - res.mean[j], 2);
    for (double& v : res.sd) v = std::sqrt(v);
    res.ess_min = ess_min;
    return res;
}

}  // namespace wc
