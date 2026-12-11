//! Scalable inference for large wards.
//!
//! * [`adf`] — an assumed-density filter (Boyen & Koller 1998): the belief
//!   about who is colonised is kept as a product of per-patient
//!   probabilities. Under that product the expected chance of escaping
//!   infection has a closed form, because E[e^{-beta P}] factorises over
//!   independent Bernoulli patients:
//!   `P(no acquisition) = e^{-alpha} * prod_{j != i} (1 - m_j (1 - e^{-beta w_j}))`.
//!   Each day costs O(n) and gives an approximate log-likelihood.
//! * [`attribute`] — a mean-field smoother: each patient's onset
//!   (imported, acquired on day d, never) is computed exactly given the
//!   pressure from everyone else, and the sweeps repeat until the
//!   per-day colonisation probabilities stop changing (a coordinate-ascent
//!   fixed point, as in variational mean-field inference).

use crate::data::Ward;
use crate::model::{beta_on, weight, BetaMod, Params};
use crate::numeric::ln_bern_laplace;

#[derive(Debug, Clone)]
pub struct FilterOut {
    pub loglik: f64,
    /// marg[i][d] = P(patient i colonised on day admit+d | swabs up to that day).
    pub marg: Vec<Vec<f64>>,
}

/// Assumed-density (fully factorised) forward filter.
pub fn adf(ward: &Ward, p: &Params, rho: f64, bmod: Option<BetaMod>, keep_marginals: bool) -> FilterOut {
    let np = ward.patients.len();
    let mut m = vec![0.0f64; np];
    let mut marg: Vec<Vec<f64>> = if keep_marginals {
        ward.patients.iter().map(|pt| Vec::with_capacity(pt.los() + 1)).collect()
    } else {
        Vec::new()
    };
    let mut ll = 0.0;
    let ln_s = p.sens.ln();
    let mut g = Vec::new();
    for (t, day) in ward.days.iter().enumerate() {
        for &i in &day.admitted {
            m[i] = p.phi;
        }
        for &(i, pos) in &day.tests {
            if pos {
                if m[i] <= 0.0 {
                    return FilterOut {
                        loglik: f64::NEG_INFINITY,
                        marg,
                    };
                }
                ll += m[i].ln() + ln_s;
                m[i] = 1.0;
            } else {
                let z = 1.0 - m[i] * p.sens;
                ll += z.ln();
                m[i] = m[i] * (1.0 - p.sens) / z;
            }
        }
        if keep_marginals {
            for &i in &day.present {
                marg[i].push(m[i]);
            }
        }
        let b = beta_on(p, bmod, t);
        g.clear();
        let mut total = 0.0;
        for &j in &day.present {
            let gj = ln_bern_laplace(m[j], b * weight(ward.detected(j, t), rho));
            g.push(gj);
            total += gj;
        }
        for (k, &i) in day.present.iter().enumerate() {
            if ward.patients[i].discharge > t {
                let escape = (-p.alpha + total - g[k]).exp();
                m[i] += (1.0 - m[i]) * (1.0 - escape);
            }
        }
    }
    FilterOut { loglik: ll, marg }
}

/// Per-patient verdict from the mean-field smoother.
#[derive(Debug, Clone, PartialEq)]
pub struct Verdict {
    pub patient: usize,
    pub p_imported: f64,
    pub p_acquired: f64,
    pub p_never: f64,
    /// Share of P(acquired) attributable to other ward patients (vs background).
    pub p_cross: f64,
    /// Most probable acquisition day, if acquisition is the likeliest story.
    pub likely_day: Option<usize>,
    /// What the usual "positive after 48 hours = hospital-onset" rule says.
    pub rule48: Rule48,
    /// P(colonised) on each day of the stay.
    pub marg: Vec<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Rule48 {
    NeverPositive,
    Imported,
    HospitalOnset,
}

pub fn rule48(ward: &Ward, i: usize) -> Rule48 {
    let pt = &ward.patients[i];
    match pt.first_positive() {
        None => Rule48::NeverPositive,
        Some(d) if d >= pt.admit + 2 => Rule48::HospitalOnset,
        Some(_) => Rule48::Imported,
    }
}

/// Mean-field smoothing of every patient's onset.
pub fn attribute(ward: &Ward, p: &Params, rho: f64, max_sweeps: usize) -> (Vec<Verdict>, usize) {
    let np = ward.patients.len();
    let nd = ward.n_days();
    let init = adf(ward, p, rho, None, true);
    let mut mu = init.marg; // mu[i][d]
                            // Per-day sum of ln(1 - mu_j (1 - e^{-beta w_j})) over everyone present.
    let term = |mu: &Vec<Vec<f64>>, j: usize, t: usize| -> f64 {
        let pt = &ward.patients[j];
        ln_bern_laplace(mu[j][t - pt.admit], p.beta * weight(ward.detected(j, t), rho))
    };
    let mut total = vec![0.0; nd];
    for (t, day) in ward.days.iter().enumerate() {
        total[t] = day.present.iter().map(|&j| term(&mu, j, t)).sum();
    }
    let ln_s = p.sens.ln();
    let ln_1s = (1.0 - p.sens).ln();
    let ln_phi = p.phi.max(1e-300).ln();
    let ln_1phi = (1.0 - p.phi).ln();
    let mut post: Vec<Vec<f64>> = vec![Vec::new(); np];
    let mut sweeps = 0;
    for sweep in 0..max_sweeps.max(1) {
        sweeps = sweep + 1;
        let mut delta: f64 = 0.0;
        for i in 0..np {
            let pt = &ward.patients[i];
            let los = pt.los();
            // Log escape probability on each transmission day, others only.
            let ln_r: Vec<f64> = (pt.admit..pt.discharge).map(|t| -p.alpha + total[t] - term(&mu, i, t)).collect();
            // Swab log-likelihood when colonised from day c (c = admit .. discharge+1).
            let tests = &pt.tests;
            let swab_ll = |col_from: usize| -> f64 {
                tests
                    .iter()
                    .map(|&(d, pos)| match (d >= col_from, pos) {
                        (true, true) => ln_s,
                        (true, false) => ln_1s,
                        (false, true) => f64::NEG_INFINITY,
                        (false, false) => 0.0,
                    })
                    .sum()
            };
            // Options: 0 imported, 1..=los acquired on admit+k-1, los+1 never.
            let mut lp = Vec::with_capacity(los + 2);
            lp.push(ln_phi + swab_ll(pt.admit));
            let mut cum = 0.0;
            for (k, &lr) in ln_r.iter().enumerate() {
                let ln_q = (-(lr.exp_m1())).max(1e-300).ln(); // ln(1 - r)
                lp.push(ln_1phi + cum + ln_q + swab_ll(pt.admit + k + 1));
                cum += lr;
            }
            lp.push(ln_1phi + cum + swab_ll(usize::MAX));
            let mx = lp.iter().cloned().fold(f64::NEG_INFINITY, f64::max);
            let w: Vec<f64> = lp.iter().map(|v| (v - mx).exp()).collect();
            let z: f64 = w.iter().sum();
            let probs: Vec<f64> = w.iter().map(|v| v / z).collect();
            // New daily colonisation probabilities.
            let mut new_mu = Vec::with_capacity(los + 1);
            let mut acc = probs[0];
            for k in 0..=los {
                new_mu.push(acc.min(1.0));
                if k < los {
                    acc += probs[k + 1];
                }
            }
            for (k, t) in (pt.admit..=pt.discharge).enumerate() {
                let old = term(&mu, i, t);
                delta = delta.max((new_mu[k] - mu[i][k]).abs());
                mu[i][k] = new_mu[k];
                total[t] += term(&mu, i, t) - old;
            }
            post[i] = probs;
        }
        if delta < 1e-7 {
            break;
        }
    }
    let verdicts = (0..np)
        .map(|i| {
            let pt = &ward.patients[i];
            let los = pt.los();
            let probs = &post[i];
            let p_imp = probs[0];
            let p_never = probs[los + 1];
            let p_acq = 1.0 - p_imp - p_never;
            let mut p_cross = 0.0;
            let mut best = (0.0, None);
            for k in 0..los {
                let t = pt.admit + k;
                let h_total = p.alpha - (total[t] - term(&mu, i, t));
                let share = if h_total > 0.0 { (h_total - p.alpha) / h_total } else { 0.0 };
                p_cross += probs[k + 1] * share;
                if probs[k + 1] > best.0 {
                    best = (probs[k + 1], Some(t));
                }
            }
            let likely_day = if p_acq > p_imp.max(p_never) { best.1 } else { None };
            Verdict {
                patient: i,
                p_imported: p_imp,
                p_acquired: p_acq.max(0.0),
                p_never,
                p_cross: p_cross.max(0.0),
                likely_day,
                rule48: rule48(ward, i),
                marg: mu[i].clone(),
            }
        })
        .collect();
    (verdicts, sweeps)
}

/// Expected acquisitions on the ward and the share caused by other patients.
pub fn acquisition_summary(v: &[Verdict]) -> (f64, f64) {
    let acq: f64 = v.iter().map(|x| x.p_acquired).sum();
    let cross: f64 = v.iter().map(|x| x.p_cross).sum();
    (acq, if acq > 0.0 { cross / acq } else { 0.0 })
}

/// Exact attribution for small wards, from forward–backward smoothing:
/// P(imported) is the smoothed chance of carriage on the admission day,
/// and the day-to-day increases are the acquisition-day distribution.
pub fn attribute_exact(ward: &Ward, p: &Params, rho: f64) -> Result<Vec<Verdict>, String> {
    let mu = crate::exact::smooth(ward, p, rho)?;
    let nd = ward.n_days();
    let mut total = vec![0.0; nd];
    for (t, day) in ward.days.iter().enumerate() {
        total[t] = day
            .present
            .iter()
            .map(|&j| ln_bern_laplace(mu[j][t - ward.patients[j].admit], p.beta * weight(ward.detected(j, t), rho)))
            .sum();
    }
    Ok((0..ward.patients.len())
        .map(|i| {
            let pt = &ward.patients[i];
            let m = &mu[i];
            let los = pt.los();
            let p_imp = m[0].clamp(0.0, 1.0);
            let p_end = m[los].clamp(p_imp, 1.0);
            let mut p_cross = 0.0;
            let mut best = (0.0, None);
            for k in 0..los {
                let t = pt.admit + k;
                let inc = (m[k + 1] - m[k]).max(0.0);
                let own = ln_bern_laplace(m[k], p.beta * weight(ward.detected(i, t), rho));
                let h_total = p.alpha - (total[t] - own);
                let share = if h_total > 0.0 { (h_total - p.alpha) / h_total } else { 0.0 };
                p_cross += inc * share;
                if inc > best.0 {
                    best = (inc, Some(t));
                }
            }
            let p_acq = p_end - p_imp;
            let p_never = 1.0 - p_end;
            Verdict {
                patient: i,
                p_imported: p_imp,
                p_acquired: p_acq,
                p_never,
                p_cross,
                likely_day: if p_acq > p_imp.max(p_never) { best.1 } else { None },
                rule48: rule48(ward, i),
                marg: m.clone(),
            }
        })
        .collect())
}
