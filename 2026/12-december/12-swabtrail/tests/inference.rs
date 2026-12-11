//! Inference checked against brute force, closed forms and known truth.

use swabtrail::data::{parse, Patient, Ward};
use swabtrail::exact;
use swabtrail::filter::{adf, attribute};
use swabtrail::fit::{default_spec, fit, loglik, nelder_mead, profile_beta, Engine};
use swabtrail::model::{simulate, synth_census, BetaMod, Params, Policy, Swabbing};
use swabtrail::numeric::Rng;
use swabtrail::policy::{draw_params, scenarios, ward_r};
use swabtrail::scan;
use swabtrail::validate::{simulate_ra, synthetic_ward, RHO, TRUTH};

fn tiny_ward(seed: u64) -> Ward {
    let mut rng = Rng::new(seed);
    let census = synth_census(3, 7, 2.5, &mut rng);
    let pol = Policy::parse("adm=1,every=2,iso=1").unwrap();
    let th = Params {
        phi: 0.3,
        alpha: 0.02,
        beta: 0.4,
        sens: 0.7,
    };
    simulate(&census, &th, RHO, &Swabbing::Policy(&pol), None, seed).0
}

fn small(w: &Ward) -> bool {
    w.patients.iter().map(|p| (p.los() + 2) as f64).product::<f64>() < 2.0e5
}

#[test]
fn exact_forward_equals_brute_force() {
    let th = Params {
        phi: 0.25,
        alpha: 0.03,
        beta: 0.35,
        sens: 0.75,
    };
    let mut n = 0;
    for seed in 0..40 {
        let w = tiny_ward(seed);
        if !small(&w) {
            continue;
        }
        for rho in [0.0, 0.5, 1.0] {
            let e = exact::loglik(&w, &th, rho, None).unwrap();
            let (b, _, _) = exact::brute_force(&w, &th, rho);
            assert!((e - b).abs() < 1e-10, "seed {seed}: exact {e} brute {b}");
        }
        n += 1;
    }
    assert!(n >= 15, "only {n} tiny wards were small enough");
}

#[test]
fn single_patient_filter_is_exact() {
    // With one patient at a time there is nothing to factorise.
    let w = parse("stay,A,0,6\ntest,A,0,neg\ntest,A,3,neg\ntest,A,6,pos\nstay,B,8,12\ntest,B,8,pos\ntest,B,12,neg\n").unwrap();
    let th = Params {
        phi: 0.1,
        alpha: 0.05,
        beta: 0.3,
        sens: 0.8,
    };
    let a = adf(&w, &th, 0.5, None, false).loglik;
    let e = exact::loglik(&w, &th, 0.5, None).unwrap();
    let (b, _, _) = exact::brute_force(&w, &th, 0.5);
    assert!((a - e).abs() < 1e-12 && (e - b).abs() < 1e-12);
    // Closed form for patient A: never-colonised-until-day-5 paths etc.
    // P(neg day0, neg day3, pos day6) summed by hand:
    let s = 0.8f64;
    let r = (-0.05f64).exp(); // daily escape, no other patients
    let imported = 0.1 * (1.0 - s) * (1.0 - s) * s;
    let mut acq = 0.0;
    for d in 0..6 {
        let p_onset = 0.9 * r.powi(d) * (1.0 - r);
        let neg3 = if d < 3 { 1.0 - s } else { 1.0 };
        acq += p_onset * neg3 * s; // day-0 swab always uncolonised
    }
    let pa = imported + acq;
    let pb = 0.1 * s * (1.0 - s);
    assert!(((pa * pb).ln() - e).abs() < 1e-12);
}

#[test]
fn mean_field_attribution_tracks_exact_posterior() {
    // Realistic transmission: the mean-field answer is close to exact.
    attribution_error(
        Params {
            phi: 0.1,
            alpha: 0.005,
            beta: 0.05,
            sens: 0.8,
        },
        0.015,
        0.25,
    );
    // Extreme transmission on a tiny ward (strong correlations): still usable.
    attribution_error(
        Params {
            phi: 0.25,
            alpha: 0.03,
            beta: 0.35,
            sens: 0.75,
        },
        0.03,
        0.25,
    );
}

fn attribution_error(th: Params, mean_tol: f64, worst_tol: f64) {
    let mut worst: f64 = 0.0;
    let mut total = 0.0;
    let mut count = 0.0;
    for seed in 0..40 {
        let w = tiny_ward(seed);
        if !small(&w) {
            continue;
        }
        let (_, imp, acq) = exact::brute_force(&w, &th, RHO);
        let (v, _) = attribute(&w, &th, RHO, 100);
        for (i, x) in v.iter().enumerate() {
            let d = (x.p_imported - imp[i]).abs().max((x.p_acquired - acq[i]).abs());
            worst = worst.max(d);
            total += d;
            count += 1.0;
            assert!((x.p_imported + x.p_acquired + x.p_never - 1.0).abs() < 1e-9);
        }
    }
    assert!(total / count < mean_tol, "mean error {}", total / count);
    assert!(worst < worst_tol, "worst error {worst}");
}

#[test]
fn exact_smoothing_equals_brute_force_posterior() {
    let th = Params {
        phi: 0.2,
        alpha: 0.02,
        beta: 0.3,
        sens: 0.75,
    };
    let mut n = 0;
    for seed in 0..40 {
        let w = tiny_ward(seed);
        if !small(&w) {
            continue;
        }
        let (_, imp, acq) = exact::brute_force(&w, &th, RHO);
        let v = swabtrail::filter::attribute_exact(&w, &th, RHO).unwrap();
        for (i, x) in v.iter().enumerate() {
            assert!(
                (x.p_imported - imp[i]).abs() < 1e-10,
                "seed {seed} patient {i}: {} vs {}",
                x.p_imported,
                imp[i]
            );
            assert!((x.p_acquired - acq[i]).abs() < 1e-10);
        }
        n += 1;
    }
    assert!(n >= 15);
}

#[test]
fn positive_swab_on_arrival_means_imported() {
    let w = parse("stay,A,0,5\ntest,A,0,pos\nstay,B,0,5\ntest,B,0,neg\ntest,B,4,neg\n").unwrap();
    let th = Params {
        phi: 0.1,
        alpha: 0.001,
        beta: 0.05,
        sens: 0.8,
    };
    let (v, _) = attribute(&w, &th, 0.5, 50);
    assert!((v[0].p_imported - 1.0).abs() < 1e-12);
    assert!(v[1].p_acquired < 0.1 && v[1].p_imported < 0.05);
}

#[test]
fn impossible_record_has_zero_likelihood_only_if_sensitivity_is_one() {
    let w = parse("stay,A,0,3\ntest,A,0,neg\ntest,A,1,pos\n").unwrap();
    let th = Params {
        phi: 0.1,
        alpha: 0.0,
        beta: 0.0,
        sens: 0.8,
    };
    // No acquisition possible: a later positive needs a missed import.
    let ll = exact::loglik(&w, &th, 0.5, None).unwrap();
    assert!((ll - (0.1f64 * 0.2 * 0.8).ln()).abs() < 1e-12);
}

#[test]
fn exact_engine_refuses_big_wards() {
    let (w, _) = synthetic_ward(20, 60, &TRUTH, 1);
    assert!(w.max_occupancy() > exact::MAX_EXACT);
    assert!(exact::loglik(&w, &TRUTH, RHO, None).is_err());
}

#[test]
fn nelder_mead_finds_rosenbrock_minimum() {
    let (x, v, _) = nelder_mead(
        |p| (1.0 - p[0]).powi(2) + 100.0 * (p[1] - p[0] * p[0]).powi(2),
        &[-1.2, 1.0],
        0.5,
        1e-14,
        5000,
    );
    assert!(v < 1e-8 && (x[0] - 1.0).abs() < 1e-3 && (x[1] - 1.0).abs() < 1e-3);
}

#[test]
fn fit_recovers_truth_on_a_long_record() {
    let (w, _) = synthetic_ward(16, 720, &TRUTH, 2024);
    let f = fit(&w, default_spec(Engine::Adf, RHO, 0.8, false));
    let (iv, curve) = profile_beta(&w, &f);
    assert!(
        iv.lo < TRUTH.beta && TRUTH.beta < iv.hi,
        "beta CI {:?} misses truth",
        (iv.lo, iv.hi)
    );
    assert!((f.params.phi - TRUTH.phi).abs() < 0.03);
    assert!(curve.iter().all(|c| c.1 >= -1e-6), "profile went above the maximum");
    // The fitted maximum beats the truth (it is a maximum).
    assert!(f.loglik >= loglik(Engine::Adf, &w, &TRUTH, RHO, None) - 1e-6);
}

#[test]
fn ward_r_matches_monte_carlo() {
    let (w, _) = synthetic_ward(12, 365, &TRUTH, 8);
    for spec in ["adm=1,every=4,iso=1", "adm=0,every=0,iso=0", "adm=1,every=7,iso=1,hh=0.7"] {
        let pol = Policy::parse(spec).unwrap();
        let ra = ward_r(&w, &TRUTH, RHO, &pol);
        let (m, se) = simulate_ra(&w, &TRUTH, RHO, &pol, 60_000);
        assert!((ra - m).abs() < 4.0 * se + 1e-3, "{spec}: closed {ra} vs MC {m} ± {se}");
    }
}

#[test]
fn swabbing_without_isolation_changes_nothing() {
    let (w, _) = synthetic_ward(12, 200, &TRUTH, 3);
    let f = fit(&w, default_spec(Engine::Adf, RHO, 0.8, false));
    let pols: Vec<Policy> = ["adm=0,every=0,iso=0", "adm=1,every=3,iso=0"]
        .iter()
        .map(|s| Policy::parse(s).unwrap())
        .collect();
    let r = scenarios(&w, &f, &pols, 30, 5);
    assert!(
        (r[0].rate.0 - r[1].rate.0).abs() < 1e-12,
        "common random numbers should give identical outcomes"
    );
    assert!(r[1].swabs_per_1000 > r[0].swabs_per_1000);
}

#[test]
fn parameter_draws_centre_on_the_estimate() {
    let (w, _) = synthetic_ward(16, 360, &TRUTH, 4);
    let f = fit(&w, default_spec(Engine::Adf, RHO, 0.8, false));
    let mut rng = Rng::new(1);
    let d = draw_params(&f, 4000, &mut rng);
    let mean_ln_phi: f64 = d.iter().map(|p| (p.phi / (1.0 - p.phi)).ln()).sum::<f64>() / d.len() as f64;
    assert!((mean_ln_phi - (f.params.phi / (1.0 - f.params.phi)).ln()).abs() < 0.03);
    assert!(d.iter().all(|p| p.is_valid()));
}

#[test]
fn scan_finds_a_planted_outbreak_and_not_a_missing_one() {
    let mut rng = Rng::new(77);
    let census = synth_census(16, 240, 7.0, &mut rng);
    let pol = Policy::parse("adm=1,every=4,iso=1").unwrap();
    let (hot, _, _) = simulate(
        &census,
        &TRUTH,
        RHO,
        &Swabbing::Policy(&pol),
        Some(BetaMod { from: 190, gamma: 5.0 }),
        11,
    );
    let f = fit(&hot, default_spec(Engine::Adf, RHO, 0.8, false));
    let a = scan::alarm(&hot, &f, 19, 3);
    assert!(a.p_value <= 0.1, "planted outbreak p = {}", a.p_value);
    let start = a.best.as_ref().unwrap().start;
    assert!((160..=230).contains(&start), "window start {start}");
    assert!(scan::window_starts(20, 21, 14, 7).is_empty());
}

#[test]
fn record_round_trips_through_csv() {
    let (w, _) = synthetic_ward(6, 50, &TRUTH, 6);
    let back = parse(&w.to_csv()).unwrap();
    assert_eq!(back.patients, w.patients);
    let int_ward = Ward::from_patients(
        vec![Patient {
            id: "X".into(),
            admit: 2,
            discharge: 4,
            tests: vec![(3, true)],
        }],
        None,
    )
    .unwrap();
    assert_eq!(parse(&int_ward.to_csv()).unwrap().patients[0].los(), 2);
}
