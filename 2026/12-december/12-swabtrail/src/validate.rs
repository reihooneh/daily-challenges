//! Validation study and benchmarks on synthetic wards with a known truth.

use crate::data::Ward;
use crate::exact;
use crate::filter::{acquisition_summary, adf, attribute, attribute_exact, Rule48};
use crate::fit::{default_spec, fit, loglik, profile_beta, Engine};
use crate::model::{simulate, synth_census, Onset, Params, Policy, Swabbing};
use crate::numeric::{mean_var, Rng};
use crate::policy::ward_r;
use std::time::Instant;

pub const TRUTH: Params = Params {
    phi: 0.08,
    alpha: 0.001,
    beta: 0.015,
    sens: 0.8,
};
pub const RHO: f64 = 0.5;

/// A synthetic ward: `beds` beds over `days`, screened on admission and
/// every 4 days, carriers isolated.
pub fn synthetic_ward(beds: usize, days: usize, truth: &Params, seed: u64) -> (Ward, Vec<Onset>) {
    let mut rng = Rng::new(seed);
    let census = synth_census(beds, days, 7.0, &mut rng);
    let pol = Policy::parse("adm=1,every=4,iso=1").expect("valid policy");
    let (w, onset, _) = simulate(&census, truth, RHO, &Swabbing::Policy(&pol), None, seed ^ 0xC0FFEE);
    (w, onset)
}

/// Area under the ROC curve by the Mann–Whitney statistic.
pub fn auc(scores_pos: &[f64], scores_neg: &[f64]) -> f64 {
    if scores_pos.is_empty() || scores_neg.is_empty() {
        return f64::NAN;
    }
    let mut s = 0.0;
    for a in scores_pos {
        for b in scores_neg {
            s += if a > b {
                1.0
            } else if a == b {
                0.5
            } else {
                0.0
            };
        }
    }
    s / (scores_pos.len() * scores_neg.len()) as f64
}

pub fn run(quick: bool) -> String {
    let mut o = String::new();
    let t0 = Instant::now();

    // 1. Exact forward algorithm vs brute force over complete histories.
    let mut max_diff: f64 = 0.0;
    let mut cases = 0;
    let mut attr_err = Vec::new();
    let mut exact_attr_err: f64 = 0.0;
    for seed in 0..30u64 {
        let mut rng = Rng::new(seed + 100);
        let census = synth_census(3, 7, 2.5, &mut rng);
        let pol = Policy::parse("adm=1,every=2,iso=1").expect("valid");
        let th = Params {
            phi: 0.3,
            alpha: 0.02,
            beta: 0.4,
            sens: 0.7,
        };
        let (w, _, _) = simulate(&census, &th, RHO, &Swabbing::Policy(&pol), None, seed);
        let combos: f64 = w.patients.iter().map(|p| (p.los() + 2) as f64).product();
        if combos > 2.0e5 {
            continue;
        }
        let e = exact::loglik(&w, &th, RHO, None).expect("small ward");
        let (b, _, _) = exact::brute_force(&w, &th, RHO);
        max_diff = max_diff.max((e - b).abs());
        let real = Params {
            phi: 0.1,
            alpha: 0.005,
            beta: 0.05,
            sens: 0.8,
        };
        let (_, imp_r, acq_r) = exact::brute_force(&w, &real, RHO);
        let (vs, _) = attribute(&w, &real, RHO, 100);
        for (i, v) in vs.iter().enumerate() {
            attr_err.push((v.p_imported - imp_r[i]).abs().max((v.p_acquired - acq_r[i]).abs()));
        }
        for (i, v) in attribute_exact(&w, &real, RHO).expect("small ward").iter().enumerate() {
            exact_attr_err = exact_attr_err.max((v.p_imported - imp_r[i]).abs().max((v.p_acquired - acq_r[i]).abs()));
        }
        cases += 1;
    }
    let (ae, _) = mean_var(&attr_err);
    let aw = attr_err.iter().cloned().fold(0.0, f64::max);
    o.push_str(&format!("1. Exact forward algorithm vs brute force over every history: {cases} tiny wards, max |Δ log-lik| = {max_diff:.1e}\n   exact forward-backward attribution vs brute-force posterior: max error {exact_attr_err:.1e}\n   mean-field attribution vs the exact posterior ({} patients): mean error {ae:.4}, worst {aw:.3}\n", attr_err.len()));

    // 2. Filter vs exact on realistic small units.
    let n2 = if quick { 10 } else { 40 };
    let mut dll = Vec::new();
    let mut dbeta = Vec::new();
    let mut lost = Vec::new();
    for seed in 0..n2 {
        let (w, _) = synthetic_ward(8, 90, &TRUTH, 500 + seed);
        if w.max_occupancy() > 12 {
            continue;
        }
        let le = loglik(Engine::Exact, &w, &TRUTH, RHO, None);
        let la = loglik(Engine::Adf, &w, &TRUTH, RHO, None);
        dll.push((la - le).abs() / w.n_tests().max(1) as f64);
        if seed < if quick { 3 } else { 10 } {
            let fe = fit(&w, default_spec(Engine::Exact, RHO, 0.8, false));
            let fa = fit(&w, default_spec(Engine::Adf, RHO, 0.8, false));
            dbeta.push((fa.params.beta.ln() - fe.params.beta.ln()).abs());
            // Exact log-likelihood given up by using the filter's estimate.
            lost.push(fe.loglik - loglik(Engine::Exact, &w, &fa.params, RHO, None));
        }
    }
    let (m, _) = mean_var(&dll);
    let mx = dll.iter().cloned().fold(0.0, f64::max);
    let (mb, _) = mean_var(&dbeta);
    let (ml, _) = mean_var(&lost);
    let inside = lost.iter().filter(|&&l| l < 1.920_729).count();
    o.push_str(&format!(
        "2. Assumed-density filter vs exact likelihood, {} eight-bed units x 90 days: mean |Δ log-lik| per swab {:.2e} (max {:.2e})\n   refits: mean |Δ ln beta-hat| = {:.3}; the filter's estimate costs {:.3} exact log-lik units on average and lies inside the exact 95% confidence region in {}/{}\n",
        dll.len(),
        m,
        mx,
        mb,
        ml,
        inside,
        lost.len()
    ));

    // 3. Recovery of the truth, interval coverage, and the 48-hour rule.
    let n3 = if quick { 12 } else { 100 };
    let (mut cover, mut wald_cover, mut used) = (0, 0, 0);
    let mut lb = Vec::new();
    let mut err_model = Vec::new();
    let mut err_rule = Vec::new();
    let mut pos_scores = Vec::new();
    let mut neg_scores = Vec::new();
    let mut rule_correct = 0usize;
    let mut model_correct = 0usize;
    let mut detected_carriers = 0usize;
    for seed in 0..n3 {
        let (w, onset) = synthetic_ward(16, 180, &TRUTH, 9000 + seed);
        let spec = default_spec(Engine::Adf, RHO, 0.8, false);
        let f = fit(&w, spec);
        let (iv, _) = profile_beta(&w, &f);
        used += 1;
        if iv.lo <= TRUTH.beta && TRUTH.beta <= iv.hi {
            cover += 1;
        }
        if let Some((a, b)) = f.wald[2] {
            if a <= TRUTH.beta && TRUTH.beta <= b {
                wald_cover += 1;
            }
        }
        lb.push(f.params.beta.ln() - TRUTH.beta.ln());
        let (vs, _) = attribute(&w, &f.params, RHO, 60);
        let (exp_acq, _) = acquisition_summary(&vs);
        let true_acq = onset.iter().filter(|o| matches!(o, Onset::Acquired(_))).count() as f64;
        let rule_acq = vs.iter().filter(|v| v.rule48 == Rule48::HospitalOnset).count() as f64;
        err_model.push((exp_acq - true_acq).abs());
        err_rule.push((rule_acq - true_acq).abs());
        for v in &vs {
            if v.rule48 == Rule48::NeverPositive {
                continue;
            }
            detected_carriers += 1;
            let truly_acq = matches!(onset[v.patient], Onset::Acquired(_));
            if truly_acq {
                pos_scores.push(v.p_acquired);
            } else {
                neg_scores.push(v.p_acquired);
            }
            if (v.rule48 == Rule48::HospitalOnset) == truly_acq {
                rule_correct += 1;
            }
            if (v.p_acquired > 0.5) == truly_acq {
                model_correct += 1;
            }
        }
    }
    let (bias, var) = mean_var(&lb);
    let abs_err: Vec<f64> = lb.iter().map(|x| x.abs()).collect();
    let med_abs = crate::numeric::quantile(&abs_err, 0.5);
    let collapsed = lb.iter().filter(|x| **x < -3.0).count();
    let (me, _) = mean_var(&err_model);
    let (re, _) = mean_var(&err_rule);
    o.push_str(&format!(
        "3. Recovery on {used} synthetic 16-bed wards x 180 days (truth beta = {}, phi = {}, alpha = {}, sens = {}):\n   ln beta-hat bias {:+.3}, RMSE {:.3}, median |error| {:.3} ({} fits put almost all spread on the background instead); 95% profile interval covers the truth in {}/{} ({:.0}%), Wald in {}/{}\n   acquisitions on the ward: mean absolute error {:.2} (model) vs {:.2} (48-hour rule)\n   carriers with a positive swab ({}): classified correctly {:.1}% (model) vs {:.1}% (48-hour rule); AUC of P(ward) = {:.3}\n",
        TRUTH.beta,
        TRUTH.phi,
        TRUTH.alpha,
        TRUTH.sens,
        bias,
        (var + bias * bias).sqrt(),
        med_abs,
        collapsed,
        cover,
        used,
        100.0 * cover as f64 / used as f64,
        wald_cover,
        used,
        me,
        re,
        detected_carriers,
        100.0 * model_correct as f64 / detected_carriers.max(1) as f64,
        100.0 * rule_correct as f64 / detected_carriers.max(1) as f64,
        auc(&pos_scores, &neg_scores)
    ));

    // 4. R_A closed form vs simulation of single introductions.
    let (w, _) = synthetic_ward(16, 365, &TRUTH, 77);
    let pol = Policy::parse("adm=1,every=4,iso=1").expect("valid");
    let ra = ward_r(&w, &TRUTH, RHO, &pol);
    let sim_ra = simulate_ra(&w, &TRUTH, RHO, &pol, if quick { 4_000 } else { 40_000 });
    o.push_str(&format!(
        "4. Ward reproduction number: closed form {:.4}, Monte Carlo of single carriers {:.4} ± {:.4}\n",
        ra,
        sim_ra.0,
        1.96 * sim_ra.1
    ));
    o.push_str(&format!("   (validation took {:.1} s)\n", t0.elapsed().as_secs_f64()));
    o
}

/// Monte Carlo R_A: one carrier with a stay drawn from the ward, (N - 1)
/// susceptible companions who never transmit; count who they infect.
pub fn simulate_ra(w: &Ward, p: &Params, rho: f64, pol: &Policy, reps: usize) -> (f64, f64) {
    let mut rng = Rng::new(4242);
    let others = (w.mean_census() - 1.0).max(0.0);
    let base = others.floor() as usize;
    let frac = others - base as f64;
    let mut xs = Vec::with_capacity(reps);
    for _ in 0..reps {
        let pt = &w.patients[(rng.uniform() * w.patients.len() as f64) as usize % w.patients.len()];
        let los = pt.los();
        let swabs = pol.swab_days(0, los);
        let mut iso_from = usize::MAX;
        for &d in &swabs {
            if pol.isolate && rng.bernoulli(p.sens) {
                iso_from = d + 1;
                break;
            }
        }
        let mut count = 0.0;
        for d in 0..los {
            let wgt = if d >= iso_from { 1.0 - rho } else { 1.0 };
            let q = -(-(p.beta * pol.hygiene * wgt)).exp_m1();
            let k = base + usize::from(rng.bernoulli(frac));
            for _ in 0..k {
                if rng.bernoulli(q) {
                    count += 1.0;
                }
            }
        }
        xs.push(count);
    }
    let (m, v) = mean_var(&xs);
    (m, (v / reps as f64).sqrt())
}

pub fn bench() -> String {
    let mut o = String::from("engine                      ward                         time per log-likelihood\n");
    for beds in [6usize, 8, 10, 12] {
        let (w, _) = synthetic_ward(beds, 180, &TRUTH, 31 + beds as u64);
        if w.max_occupancy() > exact::MAX_EXACT {
            continue;
        }
        let reps = if beds >= 12 { 2 } else { 10 };
        let t = Instant::now();
        for _ in 0..reps {
            std::hint::black_box(loglik(Engine::Exact, &w, &TRUTH, RHO, None));
        }
        let te = t.elapsed().as_secs_f64() / reps as f64;
        let t = Instant::now();
        for _ in 0..200 {
            std::hint::black_box(adf(&w, &TRUTH, RHO, None, false).loglik);
        }
        let ta = t.elapsed().as_secs_f64() / 200.0;
        o.push_str(&format!(
            "exact forward               {beds:>2} beds x 180 d (max {:>2} on ward)  {:>10.3} ms\n",
            w.max_occupancy(),
            te * 1e3
        ));
        o.push_str(&format!(
            "assumed-density filter      {beds:>2} beds x 180 d                    {:>10.4} ms\n",
            ta * 1e3
        ));
    }
    let (w, _) = synthetic_ward(40, 365, &TRUTH, 5);
    let t = Instant::now();
    for _ in 0..50 {
        std::hint::black_box(adf(&w, &TRUTH, RHO, None, false).loglik);
    }
    o.push_str(&format!(
        "assumed-density filter      40 beds x 365 d                    {:>10.4} ms\n",
        t.elapsed().as_secs_f64() / 50.0 * 1e3
    ));
    let t = Instant::now();
    let f = fit(&w, default_spec(Engine::Adf, RHO, 0.8, false));
    let tf = t.elapsed().as_secs_f64();
    let t = Instant::now();
    let _ = profile_beta(&w, &f);
    let tp = t.elapsed().as_secs_f64();
    let t = Instant::now();
    let _ = attribute(&w, &f.params, RHO, 60);
    let tt = t.elapsed().as_secs_f64();
    o.push_str(&format!(
        "\nfull fit (40 beds x 365 d, {} evals): {:.2} s; profile interval: {:.2} s; attribution: {:.3} s\n",
        f.evals, tf, tp, tt
    ));
    o
}
