//! Exact likelihood by the forward algorithm over every colonisation
//! pattern of the patients on the ward (a hidden Markov model whose state
//! is a subset of the current patients), plus a brute-force enumerator over
//! complete histories used only to check it.
//!
//! The transmission step branches only over the susceptible patients who
//! stay to tomorrow, and enumerates sub-masks, so a day costs O(3^n) for n
//! patients on the ward. That is exact and fast for small units (ICU,
//! HDU, neonatal, burns: up to [`MAX_EXACT`] beds) and is the reference the
//! scalable filter in `filter.rs` is checked against.

use crate::data::Ward;
use crate::model::{beta_on, weight, BetaMod, Params};

pub const MAX_EXACT: usize = 14;

/// One day's operators, shared by the forward and backward passes.
struct DayOps {
    /// Bit layout after admissions (patient indices).
    cur: Vec<usize>,
    /// Bits (in `cur`) kept after today's discharges.
    keep: Vec<usize>,
    /// Pressure weight of each bit today.
    w: Vec<f64>,
    stay_mask: usize,
    beta: f64,
    /// Number of bits before today's admissions.
    n_before: usize,
}

fn check_size(ward: &Ward) -> Result<(), String> {
    let occ = ward.max_occupancy();
    if occ > MAX_EXACT {
        return Err(format!(
            "the exact engine handles at most {MAX_EXACT} patients at once; this ward has {occ} (use --engine adf)"
        ));
    }
    Ok(())
}

/// Build every day's layout and operators.
fn plan_days(ward: &Ward, p: &Params, rho: f64, bmod: Option<BetaMod>) -> Vec<DayOps> {
    let mut cur: Vec<usize> = Vec::new();
    let mut out = Vec::with_capacity(ward.n_days());
    for (t, day) in ward.days.iter().enumerate() {
        let n_before = cur.len();
        cur.extend(day.admitted.iter().copied());
        let w = cur.iter().map(|&i| weight(ward.detected(i, t), rho)).collect();
        let keep: Vec<usize> = (0..cur.len()).filter(|&k| ward.patients[cur[k]].discharge > t).collect();
        let stay_mask = keep.iter().fold(0usize, |m, &k| m | (1 << k));
        out.push(DayOps {
            cur: cur.clone(),
            keep: keep.clone(),
            w,
            stay_mask,
            beta: beta_on(p, bmod, t),
            n_before,
        });
        cur = keep.iter().map(|&k| cur[k]).collect();
    }
    out
}

fn emission(ward: &Ward, p: &Params, ops: &DayOps, t: usize, f: &mut [f64]) {
    for &(i, pos) in &ward.days[t].tests {
        let k = ops.cur.iter().position(|&c| c == i).expect("tested patient is present");
        let bit = 1usize << k;
        for (m, v) in f.iter_mut().enumerate() {
            *v *= match (m & bit != 0, pos) {
                (true, true) => p.sens,
                (true, false) => 1.0 - p.sens,
                (false, true) => 0.0,
                (false, false) => 1.0,
            };
        }
    }
}

/// Visit every (from, to, probability) transition of today's transmission step.
fn for_each_transition(p: &Params, ops: &DayOps, mut visit: impl FnMut(usize, usize, f64)) {
    let n = ops.cur.len();
    let mut press = vec![0.0; 1 << n];
    for m in 1..(1usize << n) {
        let low = m.trailing_zeros() as usize;
        press[m] = press[m & (m - 1)] + ops.w[low];
    }
    let mut pq = vec![0.0; n + 1];
    let mut pr = vec![0.0; n + 1];
    for (m, &pm) in press.iter().enumerate() {
        let h = p.alpha + ops.beta * pm;
        let q = -(-h).exp_m1();
        let r = ops.stay_mask & !m;
        let k = r.count_ones() as usize;
        pq[0] = 1.0;
        pr[0] = 1.0;
        for j in 1..=k {
            pq[j] = pq[j - 1] * q;
            pr[j] = pr[j - 1] * (1.0 - q);
        }
        let mut a = r;
        loop {
            let c = a.count_ones() as usize;
            visit(m, m | a, pq[c] * pr[k - c]);
            if a == 0 {
                break;
            }
            a = (a - 1) & r;
        }
    }
}

fn compact(m: usize, keep: &[usize]) -> usize {
    keep.iter()
        .enumerate()
        .fold(0, |nm, (nk, &k)| if m & (1 << k) != 0 { nm | (1 << nk) } else { nm })
}

/// Forward pass. Returns the log-likelihood and, if asked, each day's
/// normalised post-swab state vector and normaliser.
fn forward(ward: &Ward, p: &Params, ops: &[DayOps], record: bool) -> (f64, Vec<Vec<f64>>, Vec<f64>) {
    let mut f: Vec<f64> = vec![1.0];
    let mut ll = 0.0;
    let mut states = Vec::new();
    let mut norms = Vec::new();
    for (t, op) in ops.iter().enumerate() {
        // 1. Admissions: each newcomer is colonised with probability phi.
        for _ in op.n_before..op.cur.len() {
            let size = f.len();
            let mut g = vec![0.0; size * 2];
            for (m, &v) in f.iter().enumerate() {
                g[m] = v * (1.0 - p.phi);
                g[m | size] = v * p.phi;
            }
            f = g;
        }
        // 2. Swabs taken today.
        emission(ward, p, op, t, &mut f);
        let c: f64 = f.iter().sum();
        if c <= 0.0 || !c.is_finite() {
            return (f64::NEG_INFINITY, states, norms);
        }
        ll += c.ln();
        for v in f.iter_mut() {
            *v /= c;
        }
        if record {
            states.push(f.clone());
            norms.push(c);
        }
        // 3. Transmission during today, to patients who stay to tomorrow.
        if op.stay_mask != 0 {
            let mut g = vec![0.0; f.len()];
            for_each_transition(p, op, |from, to, pr| g[to] += f[from] * pr);
            f = g;
        }
        // 4. Patients discharged today leave: sum their bits out.
        if op.keep.len() < op.cur.len() {
            let mut g = vec![0.0; 1 << op.keep.len()];
            for (m, &v) in f.iter().enumerate() {
                g[compact(m, &op.keep)] += v;
            }
            f = g;
        }
    }
    (ll, states, norms)
}

/// Exact log-likelihood of every swab result in the record.
pub fn loglik(ward: &Ward, p: &Params, rho: f64, bmod: Option<BetaMod>) -> Result<f64, String> {
    check_size(ward)?;
    let ops = plan_days(ward, p, rho, bmod);
    Ok(forward(ward, p, &ops, false).0)
}

/// Exact smoothing by forward–backward: marg[i][d] = P(patient i colonised
/// on day admit+d | every swab in the record), after that day's admissions.
pub fn smooth(ward: &Ward, p: &Params, rho: f64) -> Result<Vec<Vec<f64>>, String> {
    check_size(ward)?;
    let ops = plan_days(ward, p, rho, None);
    let (ll, states, norms) = forward(ward, p, &ops, true);
    if !ll.is_finite() {
        return Err("the record is impossible under these parameters".into());
    }
    let nd = ops.len();
    let mut marg: Vec<Vec<f64>> = ward.patients.iter().map(|pt| vec![0.0; pt.los() + 1]).collect();
    // b = backward message on the post-swab state of day t.
    let mut b: Vec<f64> = vec![1.0; states[nd - 1].len()];
    for t in (0..nd).rev() {
        let op = &ops[t];
        let gamma: Vec<f64> = states[t].iter().zip(&b).map(|(f, bb)| f * bb).collect();
        let z: f64 = gamma.iter().sum();
        for (k, &i) in op.cur.iter().enumerate() {
            let pc: f64 = gamma.iter().enumerate().filter(|(m, _)| m & (1 << k) != 0).map(|(_, v)| v).sum();
            marg[i][t - ward.patients[i].admit] = pc / z;
        }
        if t == 0 {
            break;
        }
        // Message for day t-1's post-swab state: transpose of
        // (emission_t · admissions_t) · leave_{t-1} · transmission_{t-1}, / c_t.
        let mut m_t = b.clone();
        emission(ward, p, op, t, &mut m_t);
        for v in m_t.iter_mut() {
            *v /= norms[t];
        }
        // Undo admissions (highest bit first).
        for added in (op.n_before..op.cur.len()).rev() {
            let half = 1usize << added;
            m_t = (0..half).map(|m| (1.0 - p.phi) * m_t[m] + p.phi * m_t[m | half]).collect();
        }
        let prev = &ops[t - 1];
        // Undo the leave projection.
        let after_trans: Vec<f64> = (0..(1usize << prev.cur.len())).map(|m| m_t[compact(m, &prev.keep)]).collect();
        // Undo transmission.
        let nb = if prev.stay_mask != 0 {
            let mut nb = vec![0.0; after_trans.len()];
            for_each_transition(p, prev, |from, to, pr| nb[from] += pr * after_trans[to]);
            nb
        } else {
            after_trans
        };
        b = nb;
    }
    Ok(marg)
}

/// Brute force over complete histories: every patient's onset (imported,
/// acquired on a given day, never). Exponential; for tests on tiny wards.
/// Returns (log-likelihood, posterior P(imported), P(acquired) per patient).
pub fn brute_force(ward: &Ward, p: &Params, rho: f64) -> (f64, Vec<f64>, Vec<f64>) {
    let np = ward.patients.len();
    // Option k for patient i: 0 = imported, 1..=los = acquired on admit+k-1, los+1 = never.
    let n_opts: Vec<usize> = ward.patients.iter().map(|pt| pt.los() + 2).collect();
    let total: f64 = n_opts.iter().map(|&k| k as f64).product();
    assert!(total <= 5.0e6, "brute force is only for tiny wards");
    let mut choice = vec![0usize; np];
    let mut z = 0.0;
    let mut imp = vec![0.0; np];
    let mut acq = vec![0.0; np];
    loop {
        let col_on = |i: usize, t: usize, ch: &[usize]| -> bool {
            let pt = &ward.patients[i];
            let c = ch[i];
            if c == 0 {
                true
            } else if c <= pt.los() {
                t > pt.admit + c - 1
            } else {
                false
            }
        };
        let mut prob = 1.0;
        for &c in choice.iter() {
            prob *= if c == 0 { p.phi } else { 1.0 - p.phi };
        }
        for (t, day) in ward.days.iter().enumerate() {
            for &(i, pos) in &day.tests {
                let col = col_on(i, t, &choice);
                prob *= match (col, pos) {
                    (true, true) => p.sens,
                    (true, false) => 1.0 - p.sens,
                    (false, true) => 0.0,
                    (false, false) => 1.0,
                };
            }
            let press: f64 = day
                .present
                .iter()
                .filter(|&&j| col_on(j, t, &choice))
                .map(|&j| weight(ward.detected(j, t), rho))
                .sum();
            let q = -(-(p.alpha + p.beta * press)).exp_m1();
            for &i in &day.present {
                let pt = &ward.patients[i];
                if pt.discharge > t && !col_on(i, t, &choice) {
                    let acquires_today = choice[i] >= 1 && choice[i] <= pt.los() && pt.admit + choice[i] - 1 == t;
                    prob *= if acquires_today { q } else { 1.0 - q };
                }
            }
        }
        z += prob;
        for i in 0..np {
            if choice[i] == 0 {
                imp[i] += prob;
            } else if choice[i] <= ward.patients[i].los() {
                acq[i] += prob;
            }
        }
        // Next assignment (odometer).
        let mut k = 0;
        loop {
            if k == np {
                let ll = z.ln();
                return (ll, imp.iter().map(|v| v / z).collect(), acq.iter().map(|v| v / z).collect());
            }
            choice[k] += 1;
            if choice[k] < n_opts[k] {
                break;
            }
            choice[k] = 0;
            k += 1;
        }
    }
}
