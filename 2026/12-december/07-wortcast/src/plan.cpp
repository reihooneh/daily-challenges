#include "plan.hpp"

#include <algorithm>
#include <cmath>
#include <deque>
#include <limits>

namespace wc {

TempFn block_profile(const Vec& temps, double t0, double block_h, double ramp) {
    return [temps, t0, block_h, ramp](double t) {
        if (t <= t0 || temps.size() == 1) return temps.front();
        const double rel = (t - t0) / block_h;
        std::size_t i = static_cast<std::size_t>(rel);
        if (i >= temps.size()) return temps.back();
        if (i == 0) return temps[0];
        const double prev = temps[i - 1], target = temps[i];
        const double moved = ramp * (t - (t0 + static_cast<double>(i) * block_h));
        const double diff = target - prev;
        if (std::fabs(diff) <= moved) return target;
        return prev + (diff > 0 ? moved : -moved);
    };
}

std::vector<Scenario> scenarios_from(const Gaussian& g) {
    const std::size_t keep[] = {XL, XA, S, U, LTH};
    const std::size_t m = sizeof(keep) / sizeof(keep[0]);
    Gaussian sub;
    sub.m.assign(m, 0.0);
    sub.P = Mat(m, m);
    for (std::size_t i = 0; i < m; ++i) {
        sub.m[i] = g.m[keep[i]];
        for (std::size_t j = 0; j < m; ++j) sub.P(i, j) = g.P(keep[i], keep[j]);
    }
    const Unscented ut(m);
    const auto pts = ut.sigma_points(sub);
    std::vector<Scenario> out;
    for (std::size_t s = 0; s < pts.size(); ++s) {
        Vec x = g.m;
        for (std::size_t i = 0; i < m; ++i) x[keep[i]] = pts[s][i];
        for (std::size_t i = 0; i < kPhysical; ++i) x[i] = std::max(0.0, x[i]);
        out.push_back({x, ut.wm()[s]});
    }
    return out;
}

PlanEval evaluate_plan(const PlanProblem& p, const Vec& temps) {
    const Recipe& r = p.r;
    const TempFn prof = block_profile(temps, p.t0, r.block_hours, r.ramp_c_per_h);
    const double t1 = p.t0 + r.horizon_h;
    PlanEval ev;
    double sw = 0, rm = 0, rs = 0, em = 0, es = 0;
    for (const Scenario& sc : p.scen) {
        const Trajectory tr = simulate(sc.x, prof, p.t0, t1, r.k, 1.0, p.step_h, [&r](const Vec& x) {
            return x[S] <= r.sugar_done && total_vdk(x) <= r.vdk_max;
        });
        const Readiness rd = readiness(tr, r);
        double tready = rd.t_ready;
        if (tready < 0) {
            // Not ready by the horizon: keep the objective continuous-ish by
            // charging for what is left.
            ev.all_ready = false;
            const Vec& xe = tr.x.back();
            tready = t1 + 24.0 * (std::max(0.0, xe[S] - r.sugar_done) / 5.0 +
                                  std::max(0.0, total_vdk(xe) - r.vdk_max) / 0.05);
        }
        tready -= p.t0;
        sw += sc.w;
        rm += sc.w * tready;
        rs += sc.w * tready * tready;
        em += sc.w * rd.ester;
        es += sc.w * rd.ester * rd.ester;
    }
    rm /= sw;
    em /= sw;
    ev.ready_mean = rm;
    ev.ready_sd = std::sqrt(std::max(0.0, rs / sw - rm * rm));
    ev.ester_mean = em;
    ev.ester_sd = std::sqrt(std::max(0.0, es / sw - em * em));
    ev.objective = (ev.ready_mean + p.z_time * ev.ready_sd) / 24.0;
    ev.g.push_back((ev.ester_mean + p.z_ester * ev.ester_sd - r.ester_max) / r.ester_max);
    for (std::size_t i = 0; i + 1 < temps.size(); ++i) {
        const double d = temps[i + 1] - temps[i];
        ev.g.push_back((d - r.max_step_c) / r.max_step_c);
        ev.g.push_back((-d - r.max_step_c) / r.max_step_c);
    }
    return ev;
}

namespace {

double max_violation(const Vec& g) {
    double v = 0.0;
    for (double x : g) v = std::max(v, x);
    return v;
}

struct Solver {
    const PlanProblem& p;
    int evals = 0;
    Vec lambda;
    double mu = 10.0;

    double lagrangian(const Vec& x) {
        ++evals;
        const PlanEval ev = evaluate_plan(p, x);
        double f = ev.objective;
        for (std::size_t j = 0; j < ev.g.size(); ++j) {
            const double t = std::max(0.0, lambda[j] + mu * ev.g[j]);
            f += (t * t - lambda[j] * lambda[j]) / (2.0 * mu);
        }
        return f;
    }

    Vec project(Vec x) const {
        for (double& v : x) v = std::clamp(v, p.r.temp_min, p.r.temp_max);
        return x;
    }

    Vec gradient(const Vec& x, double fx) {
        // Central differences where the box allows, one-sided at the bounds.
        const double h = 0.05;
        Vec g(x.size());
        for (std::size_t i = 0; i < x.size(); ++i) {
            Vec a = x, b = x;
            const bool up = x[i] + h <= p.r.temp_max, down = x[i] - h >= p.r.temp_min;
            if (up) a[i] += h;
            if (down) b[i] -= h;
            const double fa = up ? lagrangian(a) : fx;
            const double fb = down ? lagrangian(b) : fx;
            g[i] = (fa - fb) / ((up ? h : 0.0) + (down ? h : 0.0));
        }
        return g;
    }

    // Spectral projected gradient with the non-monotone line search of
    // Grippo, Lampariello & Lucidi (memory 8).
    Vec spg(Vec x, int max_iter) {
        x = project(x);
        double fx = lagrangian(x);
        Vec g = gradient(x, fx);
        std::deque<double> hist{fx};
        double alpha = 1.0;
        for (int it = 0; it < max_iter; ++it) {
            Vec d(x.size());
            double dmax = 0.0, gtd = 0.0;
            const Vec xp = project([&] {
                Vec y = x;
                for (std::size_t i = 0; i < y.size(); ++i) y[i] -= alpha * g[i];
                return y;
            }());
            for (std::size_t i = 0; i < x.size(); ++i) {
                d[i] = xp[i] - x[i];
                dmax = std::max(dmax, std::fabs(d[i]));
                gtd += g[i] * d[i];
            }
            if (dmax < 0.02 || gtd >= 0.0) break;  // 0.02 C: finer than any controller
            const double fref = *std::max_element(hist.begin(), hist.end());
            double step = 1.0, fn = 0.0;
            Vec xn(x.size());
            for (int ls = 0; ls < 20; ++ls) {
                for (std::size_t i = 0; i < x.size(); ++i) xn[i] = x[i] + step * d[i];
                fn = lagrangian(xn);
                if (fn <= fref + 1e-4 * step * gtd) break;
                step *= 0.5;
            }
            const Vec gn = gradient(xn, fn);
            double ss = 0.0, sy = 0.0;
            for (std::size_t i = 0; i < x.size(); ++i) {
                const double s = xn[i] - x[i], y = gn[i] - g[i];
                ss += s * s;
                sy += s * y;
            }
            alpha = sy > 1e-12 ? std::clamp(ss / sy, 1e-3, 1e3) : 1e3;
            x = xn;
            fx = fn;
            g = gn;
            hist.push_back(fx);
            if (hist.size() > 8) hist.pop_front();
        }
        return x;
    }
};

// Compass search (Kolda, Lewis & Torczon 2003) on the true constrained problem:
// a derivative-free polish that copes with the kinks the readiness time has
// where the binding condition switches (sugar versus diacetyl).
Vec compass_polish(const PlanProblem& p, Vec x, PlanEval& ev, int& evals) {
    auto clampx = [&](Vec v) {
        for (double& t : v) t = std::clamp(t, p.r.temp_min, p.r.temp_max);
        return v;
    };
    x = clampx(x);
    ev = evaluate_plan(p, x);
    ++evals;
    // If the AL point is slightly infeasible, first walk the ester constraint in by cooling.
    for (int k = 0; k < 40 && max_violation(ev.g) > 0.0; ++k) {
        for (double& t : x) t -= 0.1;
        x = clampx(x);
        ev = evaluate_plan(p, x);
        ++evals;
    }
    if (max_violation(ev.g) > 0.0) return x;
    for (int level = 0; level < 5; ++level) {  // steps 1, 1/2, ..., 1/16 C
        const double step = std::ldexp(1.0, -level);
        bool improved = true;
        int sweeps = 0;
        while (improved && sweeps++ < 20) {
            improved = false;
            for (std::size_t i = 0; i < x.size(); ++i)
                for (double dir : {1.0, -1.0}) {
                    Vec y = x;
                    y[i] = std::clamp(y[i] + dir * step, p.r.temp_min, p.r.temp_max);
                    if (y[i] == x[i]) continue;
                    const PlanEval ey = evaluate_plan(p, y);
                    ++evals;
                    if (max_violation(ey.g) <= 0.0 && ey.objective < ev.objective - 1e-6) {
                        x = y;
                        ev = ey;
                        improved = true;
                    }
                }
        }
    }
    return x;
}

}  // namespace

PlanResult optimise_plan(const PlanProblem& p) {
    const Recipe& r = p.r;
    const std::size_t n = static_cast<std::size_t>(r.blocks);
    std::vector<Vec> starts;
    const double mid = 0.5 * (r.temp_min + r.temp_max);
    starts.push_back(Vec(n, mid));
    Vec ramp(n);
    for (std::size_t i = 0; i < n; ++i)
        ramp[i] = r.temp_min + 1.0 + (r.temp_max - r.temp_min - 1.0) * static_cast<double>(i) /
                                         std::max<double>(1.0, static_cast<double>(n - 1));
    starts.push_back(ramp);
    starts.push_back(Vec(n, r.temp_min + 0.25 * (r.temp_max - r.temp_min)));
    // Cool-then-warm: the shape brewers use for a diacetyl rest.
    Vec rest(n, r.temp_min + 1.0);
    for (std::size_t i = n / 2; i < n; ++i) rest[i] = std::min(r.temp_max, rest[0] + r.max_step_c);
    starts.push_back(rest);

    PlanResult best;
    best.eval.objective = std::numeric_limits<double>::infinity();
    int total_evals = 0;
    for (const Vec& s0 : starts) {
        Solver sol{p, 0, {}, 10.0};
        Vec x = s0;
        PlanEval ev = evaluate_plan(p, x);
        sol.lambda.assign(ev.g.size(), 0.0);
        double prev_v = 1e300;
        int outer = 0;
        for (; outer < 10; ++outer) {
            x = sol.spg(x, 40);
            ev = evaluate_plan(p, x);
            const double v = max_violation(ev.g);
            for (std::size_t j = 0; j < ev.g.size(); ++j)
                sol.lambda[j] = std::max(0.0, sol.lambda[j] + sol.mu * ev.g[j]);
            if (v < 1e-4 && outer > 0) break;
            if (v > 0.25 * prev_v) sol.mu = std::min(1e5, sol.mu * 5.0);
            prev_v = v;
        }
        total_evals += sol.evals;
        x = compass_polish(p, x, ev, total_evals);
        const bool feas = max_violation(ev.g) <= 1e-3;
        const bool better = (feas && !best.feasible) ||
                            (feas == best.feasible && ev.objective < best.eval.objective);
        if (better) {
            best.temps = x;
            best.eval = ev;
            best.feasible = feas;
            best.outer_iterations = outer + 1;
        }
    }
    best.evaluations = total_evals;
    return best;
}

PlanResult brute_force_plan(const PlanProblem& p, double grid_step) {
    const Recipe& r = p.r;
    const std::size_t n = static_cast<std::size_t>(r.blocks);
    std::vector<double> levels;
    const auto count = static_cast<long>(std::floor((r.temp_max - r.temp_min) / grid_step + 1e-9));
    for (long i = 0; i <= count; ++i) levels.push_back(r.temp_min + static_cast<double>(i) * grid_step);
    PlanResult best;
    best.eval.objective = std::numeric_limits<double>::infinity();
    std::vector<std::size_t> idx(n, 0);
    int evals = 0;
    while (true) {
        Vec x(n);
        for (std::size_t i = 0; i < n; ++i) x[i] = levels[idx[i]];
        ++evals;
        const PlanEval ev = evaluate_plan(p, x);
        if (max_violation(ev.g) <= 1e-9 && ev.objective < best.eval.objective) {
            best.temps = x;
            best.eval = ev;
            best.feasible = true;
        }
        std::size_t k = 0;
        while (k < n && ++idx[k] == levels.size()) idx[k++] = 0;
        if (k == n) break;
    }
    best.evaluations = evals;
    return best;
}

}  // namespace wc
