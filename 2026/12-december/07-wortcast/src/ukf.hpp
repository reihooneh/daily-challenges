// Unscented Kalman filter, unscented Rauch-Tung-Striebel smoother and a
// bootstrap particle filter used as the brute-force reference.
#pragma once

#include <cstdint>
#include <functional>
#include <vector>

#include "linalg.hpp"

namespace wc {

struct Gaussian {
    Vec m;
    Mat P;
};

// Scaled unscented transform weights (Wan & van der Merwe). The defaults
// alpha=1, beta=0, kappa=0 give the spherical-radial cubature rule: 2n points,
// all weights equal and positive, which behaves well when states are clipped.
struct UnscentedParams {
    double alpha = 1.0, beta = 0.0, kappa = 0.0;
};

class Unscented {
public:
    explicit Unscented(std::size_t n, UnscentedParams p = {});
    std::vector<Vec> sigma_points(const Gaussian& g) const;
    std::size_t count() const { return wm_.size(); }
    const Vec& wm() const { return wm_; }
    const Vec& wc() const { return wc_; }

private:
    std::size_t n_;
    double lambda_;
    Vec wm_, wc_;
};

using Transition = std::function<Vec(const Vec&)>;  // one step x_k -> x_{k+1}
using Observation = std::function<double(const Vec&)>;

struct PredictResult {
    Gaussian pred;
    Mat cross;  // Cov(x_k, x_{k+1}) needed by the smoother
};

PredictResult ukf_predict(const Unscented& ut, const Gaussian& g, const Transition& f, const Mat& Q);

struct UpdateResult {
    Gaussian post;
    double innovation = 0.0;
    double innovation_var = 0.0;
    double nis = 0.0;     // normalised innovation squared
    bool rejected = false;
};

// Scalar measurement update. If gate > 0, readings whose NIS exceeds it are
// rejected (state passes through unchanged) and flagged.
UpdateResult ukf_update(const Unscented& ut, const Gaussian& g, double z, const Observation& h,
                        double r, double gate);

struct SmootherStep {
    Gaussian filtered;   // p(x_k | y_1..k)
    Gaussian predicted;  // p(x_{k+1} | y_1..k)
    Mat cross;           // Cov(x_k, x_{k+1} | y_1..k)
};

// Unscented RTS smoother (Sarkka 2008). steps[k] holds the filtered estimate at k
// and the prediction to k+1; `last` is the final filtered estimate.
std::vector<Gaussian> urts_smooth(const std::vector<SmootherStep>& steps, const Gaussian& last);

// Bootstrap particle filter (Gordon, Salmond & Smith 1993) with systematic
// resampling: slow but asymptotically exact, used to check the UKF.
struct ParticleResult {
    Vec mean;
    Vec sd;
    double ess_min = 0.0;
};
ParticleResult particle_filter(const Gaussian& prior, std::size_t n_particles,
                               const std::vector<Transition>& steps, const Vec& q_diag,
                               const std::vector<double>& z, const Observation& h,
                               const std::vector<double>& r, std::uint64_t seed,
                               const std::function<void(Vec&)>& constrain);

}  // namespace wc
