//! Outbreak alarm: has transmission stepped up recently?
//!
//! A likelihood-ratio scan statistic over "recent windows": for each start
//! day w the alternative multiplies beta by gamma >= 1 from w to the end.
//! The statistic is the largest log-likelihood-ratio over all windows
//! (Kulldorff 1997 style), so its null distribution is not chi-squared; the
//! p-value comes from a parametric bootstrap that simulates the same census
//! and the same swab days under the fitted no-outbreak model and refits it.

use crate::data::Ward;
use crate::fit::{loglik, refit_warm, FitResult, Spec};
use crate::model::{simulate, BetaMod, Params, Swabbing};

#[derive(Debug, Clone)]
pub struct Window {
    pub start: usize,
    pub gamma: f64,
    pub llr: f64,
}

#[derive(Debug, Clone)]
pub struct AlarmResult {
    pub stat: f64,
    pub best: Option<Window>,
    pub windows: Vec<Window>,
    pub p_value: f64,
    pub boot: usize,
    pub null_stats: Vec<f64>,
}

/// Candidate window starts: every `step` days, leaving at least
/// `min_base` days before and `min_len` days after.
pub fn window_starts(n_days: usize, min_base: usize, min_len: usize, step: usize) -> Vec<usize> {
    let mut v = Vec::new();
    if n_days < min_base + min_len {
        return v;
    }
    let mut w = n_days - min_len;
    loop {
        v.push(w);
        if w < min_base + step {
            break;
        }
        w -= step;
    }
    v.reverse();
    v
}

/// Golden-section maximisation of the window log-likelihood over ln(gamma) in [0, ln 50].
fn best_gamma(spec: &Spec, ward: &Ward, p: &Params, start: usize, ll0: f64) -> Window {
    let f = |lg: f64| {
        loglik(
            spec.engine,
            ward,
            p,
            spec.rho,
            Some(BetaMod {
                from: start,
                gamma: lg.exp(),
            }),
        )
    };
    let (mut a, mut b) = (0.0f64, 50f64.ln());
    let gr = 0.618_033_988_75;
    let mut c = b - gr * (b - a);
    let mut d = a + gr * (b - a);
    let (mut fc, mut fd) = (f(c), f(d));
    for _ in 0..40 {
        if fc > fd {
            b = d;
            d = c;
            fd = fc;
            c = b - gr * (b - a);
            fc = f(c);
        } else {
            a = c;
            c = d;
            fc = fd;
            d = a + gr * (b - a);
            fd = f(d);
        }
        if b - a < 1e-4 {
            break;
        }
    }
    let lg = 0.5 * (a + b);
    let l = f(lg).max(ll0);
    Window {
        start,
        gamma: lg.exp(),
        llr: 2.0 * (l - ll0).max(0.0),
    }
}

/// Scan statistic for a fitted null model.
pub fn scan_stat(spec: &Spec, ward: &Ward, null: &Params, starts: &[usize]) -> (f64, Vec<Window>) {
    let ll0 = loglik(spec.engine, ward, null, spec.rho, None);
    let windows: Vec<Window> = starts.iter().map(|&w| best_gamma(spec, ward, null, w, ll0)).collect();
    let stat = windows.iter().map(|w| w.llr).fold(0.0, f64::max);
    (stat, windows)
}

/// Full alarm with a parametric-bootstrap p-value.
pub fn alarm(ward: &Ward, null_fit: &FitResult, boot: usize, seed: u64) -> AlarmResult {
    let spec = null_fit.spec;
    let starts = window_starts(ward.n_days(), 21, 14, 7);
    let (stat, windows) = scan_stat(&spec, ward, &null_fit.params, &starts);
    let best = windows.iter().max_by(|a, b| a.llr.total_cmp(&b.llr)).cloned();
    let census = ward.census_only();
    let mut null_stats = Vec::with_capacity(boot);
    for b in 0..boot {
        let (sim, _, _) = simulate(
            &census,
            &null_fit.params,
            spec.rho,
            &Swabbing::Replay(ward),
            None,
            seed.wrapping_add(1 + b as u64),
        );
        let mut s = spec;
        s.base = null_fit.params;
        let refit = refit_warm(&sim, s);
        let (st, _) = scan_stat(&spec, &sim, &refit, &starts);
        null_stats.push(st);
    }
    let exceed = null_stats.iter().filter(|&&s| s >= stat - 1e-9).count();
    AlarmResult {
        stat,
        best,
        windows,
        p_value: (1 + exceed) as f64 / (boot + 1) as f64,
        boot,
        null_stats,
    }
}
