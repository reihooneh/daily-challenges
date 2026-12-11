//! Maximum likelihood: Nelder–Mead on transformed parameters, observed
//! information from a finite-difference Hessian (Wald intervals) and
//! profile-likelihood intervals for the transmission rate.

use crate::data::Ward;
use crate::exact;
use crate::filter;
use crate::model::{BetaMod, Params};
use crate::numeric::{expit, invert, logit};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Engine {
    /// Exact forward algorithm (small wards).
    Exact,
    /// Assumed-density filter (any size).
    Adf,
}

impl Engine {
    pub fn name(&self) -> &'static str {
        match self {
            Engine::Exact => "exact forward algorithm",
            Engine::Adf => "assumed-density filter",
        }
    }
}

/// Log-likelihood with the chosen engine.
pub fn loglik(engine: Engine, ward: &Ward, p: &Params, rho: f64, bmod: Option<BetaMod>) -> f64 {
    match engine {
        Engine::Exact => exact::loglik(ward, p, rho, bmod).unwrap_or(f64::NEG_INFINITY),
        Engine::Adf => filter::adf(ward, p, rho, bmod, false).loglik,
    }
}

/// Box (in transformed coordinates) inside which parameters are searched.
pub const LO: [f64; 4] = [-12.0, -16.0, -16.0, -3.0];
pub const HI: [f64; 4] = [6.0, 0.0, 1.0, 7.0];
pub const NAMES: [&str; 4] = ["phi", "alpha", "beta", "sens"];

/// Transformed coordinates: logit(phi), ln(alpha), ln(beta), logit(sens).
pub fn to_x(p: &Params) -> [f64; 4] {
    [logit(p.phi), p.alpha.ln(), p.beta.ln(), logit(p.sens)]
}

pub fn from_x(x: &[f64; 4]) -> Params {
    let c: Vec<f64> = (0..4).map(|k| x[k].clamp(LO[k], HI[k])).collect();
    Params {
        phi: expit(c[0]),
        alpha: c[1].exp(),
        beta: c[2].exp(),
        sens: expit(c[3]),
    }
}

/// Which parameters are estimated; the rest stay at `base`.
#[derive(Debug, Clone, Copy)]
pub struct Spec {
    pub free: [bool; 4],
    pub base: Params,
    pub rho: f64,
    pub engine: Engine,
}

impl Spec {
    fn full(&self, y: &[f64]) -> [f64; 4] {
        let mut x = to_x(&self.base);
        let mut k = 0;
        for (j, f) in self.free.iter().enumerate() {
            if *f {
                x[j] = y[k];
                k += 1;
            }
        }
        x
    }
    fn reduce(&self, x: &[f64; 4]) -> Vec<f64> {
        (0..4).filter(|&j| self.free[j]).map(|j| x[j]).collect()
    }
    pub fn n_free(&self) -> usize {
        self.free.iter().filter(|f| **f).count()
    }
}

/// Negative log-likelihood with a quadratic wall outside the box.
pub fn nll(spec: &Spec, ward: &Ward, x: &[f64; 4], bmod: Option<BetaMod>) -> f64 {
    let mut pen = 0.0;
    for k in 0..4 {
        let e = (x[k] - HI[k]).max(0.0) + (LO[k] - x[k]).max(0.0);
        pen += 1e3 * e * e;
    }
    let v = -loglik(spec.engine, ward, &from_x(x), spec.rho, bmod);
    if v.is_finite() {
        v + pen
    } else {
        1e300
    }
}

/// Nelder–Mead simplex minimiser (Nelder & Mead 1965; Lagarias et al. 1998
/// coefficients). Returns (argmin, min, evaluations).
pub fn nelder_mead<F: FnMut(&[f64]) -> f64>(mut f: F, x0: &[f64], step: f64, tol: f64, max_eval: usize) -> (Vec<f64>, f64, usize) {
    let n = x0.len();
    if n == 0 {
        let v = f(x0);
        return (Vec::new(), v, 1);
    }
    let mut pts: Vec<Vec<f64>> = vec![x0.to_vec()];
    for k in 0..n {
        let mut p = x0.to_vec();
        p[k] += step;
        pts.push(p);
    }
    let mut vals: Vec<f64> = pts.iter().map(|p| f(p)).collect();
    let mut evals = n + 1;
    while evals < max_eval {
        let mut idx: Vec<usize> = (0..=n).collect();
        idx.sort_by(|&a, &b| vals[a].total_cmp(&vals[b]));
        pts = idx.iter().map(|&i| pts[i].clone()).collect();
        vals = idx.iter().map(|&i| vals[i]).collect();
        if (vals[n] - vals[0]).abs() <= tol * (1.0 + vals[0].abs()) {
            let spread = (0..n).map(|k| (pts[n][k] - pts[0][k]).abs()).fold(0.0, f64::max);
            if spread < 1e-6 {
                break;
            }
        }
        let centroid: Vec<f64> = (0..n).map(|k| pts[..n].iter().map(|p| p[k]).sum::<f64>() / n as f64).collect();
        let along = |t: f64| -> Vec<f64> { (0..n).map(|k| centroid[k] + t * (pts[n][k] - centroid[k])).collect() };
        let xr = along(-1.0);
        let fr = f(&xr);
        evals += 1;
        if fr < vals[0] {
            let xe = along(-2.0);
            let fe = f(&xe);
            evals += 1;
            if fe < fr {
                pts[n] = xe;
                vals[n] = fe;
            } else {
                pts[n] = xr;
                vals[n] = fr;
            }
        } else if fr < vals[n - 1] {
            pts[n] = xr;
            vals[n] = fr;
        } else {
            let (xc, fc) = if fr < vals[n] {
                let xc = along(-0.5);
                let fc = f(&xc);
                (xc, fc)
            } else {
                let xc = along(0.5);
                let fc = f(&xc);
                (xc, fc)
            };
            evals += 1;
            if fc < vals[n].min(fr) {
                pts[n] = xc;
                vals[n] = fc;
            } else {
                for i in 1..=n {
                    let p: Vec<f64> = (0..n).map(|k| pts[0][k] + 0.5 * (pts[i][k] - pts[0][k])).collect();
                    vals[i] = f(&p);
                    pts[i] = p;
                }
                evals += n;
            }
        }
    }
    let best = (0..=n).min_by(|&a, &b| vals[a].total_cmp(&vals[b])).unwrap_or(0);
    (pts[best].clone(), vals[best], evals)
}

#[derive(Debug, Clone)]
pub struct Interval {
    pub lo: f64,
    pub hi: f64,
    /// True when an end runs into the search box (the bound is open).
    pub lo_open: bool,
    pub hi_open: bool,
}

#[derive(Debug, Clone)]
pub struct FitResult {
    pub params: Params,
    pub loglik: f64,
    pub evals: usize,
    pub spec: Spec,
    /// Covariance of the transformed parameters flagged in `cov_free`
    /// (inverse observed information).
    pub cov: Option<Vec<Vec<f64>>>,
    pub cov_free: [bool; 4],
    /// 95% Wald intervals on the natural scale, per parameter (None if fixed
    /// or at the edge of the search box, where Wald intervals mean nothing).
    pub wald: [Option<(f64, f64)>; 4],
    /// Estimate sits at the edge of the search box (e.g. alpha ~ 0).
    pub at_bound: [bool; 4],
}

/// Crude starting values from the record itself.
pub fn starting_point(ward: &Ward, sens: f64) -> Params {
    let adm_swabs: Vec<bool> = ward
        .patients
        .iter()
        .filter_map(|p| p.tests.iter().find(|t| t.0 <= p.admit + 1).map(|t| t.1))
        .collect();
    let pos = adm_swabs.iter().filter(|b| **b).count() as f64;
    let phi = ((pos + 0.5) / (adm_swabs.len() as f64 + 1.0) / sens).clamp(0.005, 0.6);
    Params {
        phi,
        alpha: 0.002,
        beta: 0.01,
        sens,
    }
}

/// Maximum-likelihood fit with a few Nelder–Mead restarts.
pub fn fit(ward: &Ward, spec: Spec) -> FitResult {
    let start = starting_point(ward, spec.base.sens);
    let mut best: Option<(Vec<f64>, f64)> = None;
    let mut evals = 0;
    for (b0, a0) in [(0.01, 0.002), (0.05, 0.0005), (0.002, 0.01)] {
        let base = Params {
            beta: b0,
            alpha: a0,
            phi: if spec.free[0] { start.phi } else { spec.base.phi },
            ..spec.base
        };
        let s2 = Spec { base, ..spec };
        let y0 = s2.reduce(&to_x(&base));
        let (y, v, e) = nelder_mead(|y| nll(&s2, ward, &s2.full(y), None), &y0, 0.7, 1e-10, 1500);
        evals += e;
        if best.as_ref().is_none_or(|b| v < b.1) {
            best = Some((y, v));
        }
    }
    let (mut y, _) = best.expect("at least one start");
    // Polish with a restart from the best point.
    let (y2, v2, e2) = nelder_mead(|z| nll(&spec, ward, &spec.full(z), None), &y, 0.2, 1e-12, 2000);
    evals += e2;
    y = y2;
    let x = spec.full(&y);
    let params = from_x(&x);
    let mut at_bound = [false; 4];
    let mut inner = spec;
    inner.base = params;
    for k in 0..4 {
        if spec.free[k] && (x[k] - LO[k] < 0.5 || HI[k] - x[k] < 0.5) {
            at_bound[k] = true;
            inner.free[k] = false; // no curvature to speak of at the edge
        }
    }
    let y_inner = inner.reduce(&x);
    let (cov, wald) = information(&inner, ward, &y_inner);
    FitResult {
        params,
        loglik: -v2,
        evals,
        spec,
        cov,
        cov_free: inner.free,
        wald,
        at_bound,
    }
}

/// A single warm-started Nelder–Mead run from `spec.base` (no restarts, no
/// information matrix): used inside bootstrap loops.
pub fn refit_warm(ward: &Ward, spec: Spec) -> Params {
    let y0 = spec.reduce(&to_x(&spec.base));
    let (y, _, _) = nelder_mead(|y| nll(&spec, ward, &spec.full(y), None), &y0, 0.4, 1e-9, 900);
    from_x(&spec.full(&y))
}

/// Observed information by central differences; Wald intervals.
type Information = (Option<Vec<Vec<f64>>>, [Option<(f64, f64)>; 4]);

fn information(spec: &Spec, ward: &Ward, y: &[f64]) -> Information {
    let n = y.len();
    let h = 1e-3;
    let f = |z: &[f64]| nll(spec, ward, &spec.full(z), None);
    let f0 = f(y);
    let mut hess = vec![vec![0.0; n]; n];
    for i in 0..n {
        for j in i..n {
            let v = if i == j {
                let mut a = y.to_vec();
                a[i] += h;
                let mut b = y.to_vec();
                b[i] -= h;
                (f(&a) - 2.0 * f0 + f(&b)) / (h * h)
            } else {
                let mut pp = y.to_vec();
                pp[i] += h;
                pp[j] += h;
                let mut pm = y.to_vec();
                pm[i] += h;
                pm[j] -= h;
                let mut mp = y.to_vec();
                mp[i] -= h;
                mp[j] += h;
                let mut mm = y.to_vec();
                mm[i] -= h;
                mm[j] -= h;
                (f(&pp) - f(&pm) - f(&mp) + f(&mm)) / (4.0 * h * h)
            };
            hess[i][j] = v;
            hess[j][i] = v;
        }
    }
    let mut wald = [None; 4];
    let cov = invert(&hess);
    if let Some(c) = &cov {
        if (0..n).all(|k| c[k][k] > 0.0 && c[k][k].is_finite()) {
            let x = spec.full(y);
            let mut k = 0;
            for (j, w) in wald.iter_mut().enumerate() {
                if spec.free[j] {
                    let se = c[k][k].sqrt();
                    let mut lo = x;
                    lo[j] -= 1.959_964 * se;
                    let mut hi = x;
                    hi[j] += 1.959_964 * se;
                    let pick = |p: Params| [p.phi, p.alpha, p.beta, p.sens][j];
                    *w = Some((pick(from_x(&lo)), pick(from_x(&hi))));
                    k += 1;
                }
            }
            return (cov, wald);
        }
    }
    (None, wald)
}

/// Profile log-likelihood with transformed parameter `k` fixed at `xk`
/// (the other free parameters re-optimised).
pub fn profile_at(ward: &Ward, fit: &FitResult, k: usize, xk: f64) -> f64 {
    let mut spec = fit.spec;
    spec.free[k] = false;
    let mut x = to_x(&fit.params);
    x[k] = xk;
    spec.base = from_x(&x);
    let y0 = spec.reduce(&x);
    let (_, v, _) = nelder_mead(|y| nll(&spec, ward, &spec.full(y), None), &y0, 0.3, 1e-11, 1200);
    -v
}

/// 95% profile-likelihood interval for parameter `k` (Wilks: a drop of
/// 1.92 in log-likelihood), on the natural scale, plus the traced curve
/// as (value, drop) pairs.
pub fn profile(ward: &Ward, fit: &FitResult, k: usize) -> (Interval, Vec<(f64, f64)>) {
    let crit = 0.5 * 3.841_459;
    let x0 = to_x(&fit.params)[k].clamp(LO[k], HI[k]);
    let lmax = fit.loglik;
    let nat = |xk: f64| -> f64 {
        let mut x = to_x(&fit.params);
        x[k] = xk;
        let p = from_x(&x);
        [p.phi, p.alpha, p.beta, p.sens][k]
    };
    let mut curve = vec![(nat(x0), 0.0)];
    let mut side = |dir: f64| -> (f64, bool) {
        let mut inner = x0;
        let mut step = 0.25;
        let mut outer = None;
        for _ in 0..80 {
            let cand = (inner + dir * step).clamp(LO[k], HI[k]);
            if (cand - inner).abs() < 1e-12 {
                return (inner, true); // already at the edge
            }
            let drop = lmax - profile_at(ward, fit, k, cand);
            curve.push((nat(cand), drop));
            if drop > crit {
                outer = Some(cand);
                break;
            }
            inner = cand;
            step *= 1.6;
        }
        let Some(mut out) = outer else {
            return (inner, true);
        };
        for _ in 0..30 {
            let mid = 0.5 * (inner + out);
            let drop = lmax - profile_at(ward, fit, k, mid);
            if drop > crit {
                out = mid;
            } else {
                inner = mid;
            }
            if (out - inner).abs() < 1e-4 {
                break;
            }
        }
        (0.5 * (inner + out), false)
    };
    let (lo, lo_open) = side(-1.0);
    let (hi, hi_open) = side(1.0);
    curve.sort_by(|a, b| a.0.total_cmp(&b.0));
    (
        Interval {
            lo: nat(lo),
            hi: nat(hi),
            lo_open,
            hi_open,
        },
        curve,
    )
}

/// The profile curve for parameter `k` on an even grid (in transformed
/// coordinates) spanning the interval and half its width again each side.
pub fn profile_curve(ward: &Ward, fit: &FitResult, k: usize, iv: &Interval, points: usize) -> Vec<(f64, f64)> {
    let tr = |v: f64| -> f64 {
        let mut p = fit.params;
        match k {
            0 => p.phi = v,
            1 => p.alpha = v,
            2 => p.beta = v,
            _ => p.sens = v,
        }
        to_x(&p)[k]
    };
    let (a, b) = (tr(iv.lo), tr(iv.hi));
    let pad = 0.5 * (b - a).max(0.05);
    let (lo, hi) = ((a - pad).max(LO[k]), (b + pad).min(HI[k]));
    let points = points.clamp(3, 200);
    (0..points)
        .map(|i| {
            let xk = lo + (hi - lo) * i as f64 / (points - 1) as f64;
            let mut x = to_x(&fit.params);
            x[k] = xk;
            let p = from_x(&x);
            (
                [p.phi, p.alpha, p.beta, p.sens][k],
                (fit.loglik - profile_at(ward, fit, k, xk)).max(0.0),
            )
        })
        .collect()
}

/// Profile interval for the transmission rate beta.
pub fn profile_beta(ward: &Ward, fit: &FitResult) -> (Interval, Vec<(f64, f64)>) {
    profile(ward, fit, 2)
}

/// The default specification: estimate phi, alpha, beta; sensitivity fixed
/// unless asked (it is only identified when patients are swabbed repeatedly).
pub fn default_spec(engine: Engine, rho: f64, sens: f64, estimate_sens: bool) -> Spec {
    Spec {
        free: [true, true, true, estimate_sens],
        base: Params {
            phi: 0.05,
            alpha: 0.002,
            beta: 0.01,
            sens,
        },
        rho,
        engine,
    }
}
