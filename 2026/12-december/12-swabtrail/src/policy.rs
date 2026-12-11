//! What-if analysis: the ward reproduction number, Monte Carlo replays of
//! the real census under other screening policies (with parameter
//! uncertainty), and a ranking-and-selection planner that picks the
//! cheapest policy with statistical guarantees.

use crate::data::Ward;
use crate::fit::{from_x, to_x, FitResult};
use crate::model::{simulate, Params, Policy, Swabbing};
use crate::numeric::{cholesky, mean_var, quantile, t_quantile, Rng};

/// Single-admission ward reproduction number R_A (Cooper et al. 1999):
/// expected acquisitions caused directly by one colonised admission on an
/// otherwise uncolonised ward, under a policy.
///
/// For a stay of L days with swabs on the policy's days, the carrier is
/// unrecognised on day d with probability (1 - sens)^(swabs before d), and
/// each of the other (N - 1) patients escapes with probability
/// e^{-beta w}. Averaged over the ward's own length-of-stay distribution.
pub fn ward_r(ward: &Ward, p: &Params, rho: f64, pol: &Policy) -> f64 {
    let others = (ward.mean_census() - 1.0).max(0.0);
    let b = p.beta * pol.hygiene;
    let n = ward.patients.len() as f64;
    let mut total = 0.0;
    for pt in &ward.patients {
        let los = pt.los();
        let swabs = pol.swab_days(0, los);
        let mut r = 0.0;
        for d in 0..los {
            let before = swabs.iter().filter(|&&s| s < d).count() as i32;
            let p_unrec = if pol.isolate { (1.0 - p.sens).powi(before) } else { 1.0 };
            let q_free = -(-b).exp_m1();
            let q_iso = -(-b * (1.0 - rho)).exp_m1();
            r += others * (p_unrec * q_free + (1.0 - p_unrec) * q_iso);
        }
        total += r;
    }
    total / n
}

/// Draw parameter sets from the asymptotic normal of the MLE (in
/// transformed coordinates). Falls back to the point estimate if the
/// information matrix was not positive definite.
pub fn draw_params(fit: &FitResult, k: usize, rng: &mut Rng) -> Vec<Params> {
    let Some(cov) = &fit.cov else {
        return vec![fit.params; k];
    };
    let Some(l) = cholesky(cov) else {
        return vec![fit.params; k];
    };
    let x0 = to_x(&fit.params);
    let free: Vec<usize> = (0..4).filter(|&j| fit.cov_free[j]).collect();
    (0..k)
        .map(|_| {
            let z: Vec<f64> = (0..free.len()).map(|_| rng.normal()).collect();
            let mut x = x0;
            for (a, &j) in free.iter().enumerate() {
                x[j] += (0..=a).map(|b| l[a][b] * z[b]).sum::<f64>();
            }
            from_x(&x)
        })
        .collect()
}

#[derive(Debug, Clone)]
pub struct ScenarioResult {
    pub policy: Policy,
    /// Acquisitions per 1000 patient-days: mean, 5% and 95%.
    pub rate: (f64, f64, f64),
    pub cross_share: f64,
    pub swabs_per_1000: f64,
    pub iso_per_1000: f64,
    pub ward_r: f64,
}

/// Replay the real census under each policy, `draws` parameter draws each,
/// with common random numbers across policies.
pub fn scenarios(ward: &Ward, fit: &FitResult, policies: &[Policy], draws: usize, seed: u64) -> Vec<ScenarioResult> {
    let census = ward.census_only();
    let mut rng = Rng::new(seed);
    let thetas = draw_params(fit, draws, &mut rng);
    policies
        .iter()
        .map(|pol| {
            let mut rates = Vec::with_capacity(draws);
            let (mut cross, mut acq, mut swabs, mut iso, mut pd) = (0.0, 0.0, 0.0, 0.0, 0.0);
            for (k, th) in thetas.iter().enumerate() {
                let (_, _, st) = simulate(
                    &census,
                    th,
                    fit.spec.rho,
                    &Swabbing::Policy(pol),
                    None,
                    seed ^ ((k as u64 + 1) * 0x9E37),
                );
                rates.push(1000.0 * st.acquisitions as f64 / st.patient_days as f64);
                cross += st.cross as f64;
                acq += st.acquisitions as f64;
                swabs += st.swabs as f64;
                iso += st.isolation_days as f64;
                pd += st.patient_days as f64;
            }
            let (m, _) = mean_var(&rates);
            ScenarioResult {
                policy: pol.clone(),
                rate: (m, quantile(&rates, 0.05), quantile(&rates, 0.95)),
                cross_share: if acq > 0.0 { cross / acq } else { 0.0 },
                swabs_per_1000: 1000.0 * swabs / pd,
                iso_per_1000: 1000.0 * iso / pd,
                ward_r: ward_r(ward, &fit.params, fit.spec.rho, pol),
            }
        })
        .collect()
}

/// The standard menu compared by `scenario` and searched by `plan`.
pub fn policy_menu() -> Vec<Policy> {
    let mut v = Vec::new();
    for hh in [1.0, 0.8] {
        v.push(Policy {
            name: String::new(),
            admission: false,
            every: 0,
            isolate: false,
            hygiene: hh,
        });
        for adm in [false, true] {
            for every in [0usize, 7, 3] {
                if !adm && every == 0 {
                    continue;
                }
                for iso in [false, true] {
                    v.push(Policy {
                        name: String::new(),
                        admission: adm,
                        every,
                        isolate: iso,
                        hygiene: hh,
                    });
                }
            }
        }
    }
    for p in v.iter_mut() {
        p.name = p.describe();
    }
    v
}

#[derive(Debug, Clone, Copy)]
pub struct Costs {
    pub acquisition: f64,
    pub swab: f64,
    pub isolation_day: f64,
    /// Running cost of a hygiene programme per ward-day, scaled by how much it cuts beta.
    pub hygiene_day: f64,
}

#[derive(Debug, Clone)]
pub struct PlanRow {
    pub policy: Policy,
    pub mean_cost: f64,
    pub mean_acq: f64,
    pub reps: usize,
    /// Simultaneous interval for (this policy's cost - best other's cost).
    pub mcb: (f64, f64),
    pub status: &'static str,
}

fn replication_cost(census: &Ward, th: &Params, rho: f64, pol: &Policy, seed: u64, c: &Costs) -> (f64, f64) {
    let (_, _, st) = simulate(census, th, rho, &Swabbing::Policy(pol), None, seed);
    let days = census.n_days() as f64;
    let hh = c.hygiene_day * days * ((1.0 - pol.hygiene).max(0.0) / 0.2);
    let cost = c.acquisition * st.acquisitions as f64 + c.swab * st.swabs as f64 + c.isolation_day * st.isolation_days as f64 + hh;
    (cost, st.acquisitions as f64)
}

/// Two-stage ranking and selection with common random numbers
/// (screening as in Nelson, Swann, Goldsman & Song 2001; second stage
/// sized like Nelson & Matejcik 1995, with a Bonferroni t constant).
///
/// Stage 1 runs `n0` replications of every policy and drops any that is
/// significantly worse than another. Stage 2 tops survivors up to the
/// sample size needed to resolve differences of `delta` and reports
/// multiple-comparisons-with-the-best intervals (Hsu 1984).
/// Settings for [`plan`].
#[derive(Debug, Clone, Copy)]
pub struct PlanOptions {
    /// First-stage replications per policy.
    pub n0: usize,
    /// Indifference zone: cost differences smaller than this do not matter.
    pub delta: f64,
    pub seed: u64,
    /// Cap on replications per policy.
    pub max_reps: usize,
}

pub fn plan(ward: &Ward, fit: &FitResult, menu: &[Policy], costs: &Costs, opt: PlanOptions) -> Vec<PlanRow> {
    let PlanOptions { n0, delta, seed, max_reps } = opt;
    let census = ward.census_only();
    let k = menu.len();
    let alpha = 0.05;
    let mut rng = Rng::new(seed ^ 0x51ED);
    let max_reps = max_reps.max(n0);
    let thetas = draw_params(fit, max_reps, &mut rng);
    let mut cost: Vec<Vec<f64>> = vec![Vec::new(); k];
    let mut acq: Vec<Vec<f64>> = vec![Vec::new(); k];
    let run = |i: usize, r: usize, cost: &mut Vec<Vec<f64>>, acq: &mut Vec<Vec<f64>>| {
        let (c, a) = replication_cost(
            &census,
            &thetas[r],
            fit.spec.rho,
            &menu[i],
            seed.wrapping_add(r as u64 * 7919),
            costs,
        );
        cost[i].push(c);
        acq[i].push(a);
    };
    for i in 0..k {
        for r in 0..n0 {
            run(i, r, &mut cost, &mut acq);
        }
    }
    let paired_sd = |cost: &Vec<Vec<f64>>, i: usize, j: usize, n: usize| -> f64 {
        let d: Vec<f64> = (0..n).map(|r| cost[i][r] - cost[j][r]).collect();
        mean_var(&d).1.sqrt()
    };
    let t1 = t_quantile(1.0 - alpha / 2.0 / (k.max(2) - 1) as f64, (n0 - 1) as f64);
    let means = |cost: &Vec<Vec<f64>>, n: usize| -> Vec<f64> { (0..k).map(|i| cost[i][..n].iter().sum::<f64>() / n as f64).collect() };
    let m1 = means(&cost, n0);
    let survivors: Vec<usize> = (0..k)
        .filter(|&i| {
            (0..k).all(|j| {
                let w = t1 * paired_sd(&cost, i, j, n0) / (n0 as f64).sqrt();
                j == i || m1[i] <= m1[j] + (w - delta).max(0.0) + 1e-9
            })
        })
        .collect();
    // Stage 2 sample size.
    let mut s_max: f64 = 0.0;
    for &i in &survivors {
        for &j in &survivors {
            if i < j {
                s_max = s_max.max(paired_sd(&cost, i, j, n0));
            }
        }
    }
    let n_total = if survivors.len() > 1 {
        (((t1 * s_max) / delta).powi(2).ceil() as usize).clamp(n0, max_reps)
    } else {
        n0
    };
    for &i in &survivors {
        for r in n0..n_total {
            run(i, r, &mut cost, &mut acq);
        }
    }
    let t2 = t_quantile(1.0 - alpha / (survivors.len().max(2) - 1) as f64, (n_total.max(2) - 1) as f64);
    let mean_of = |v: &Vec<f64>| v.iter().sum::<f64>() / v.len() as f64;
    let mut rows: Vec<PlanRow> = (0..k)
        .map(|i| PlanRow {
            policy: menu[i].clone(),
            mean_cost: mean_of(&cost[i]),
            mean_acq: mean_of(&acq[i]),
            reps: cost[i].len(),
            mcb: (f64::NAN, f64::NAN),
            status: if survivors.contains(&i) { "" } else { "screened out" },
        })
        .collect();
    if let Some(&best) = survivors.iter().min_by(|&&a, &&b| rows[a].mean_cost.total_cmp(&rows[b].mean_cost)) {
        for &i in &survivors {
            let others: Vec<usize> = survivors.iter().copied().filter(|&j| j != i).collect();
            if others.is_empty() {
                rows[i].mcb = (0.0, 0.0);
                rows[i].status = "best";
                continue;
            }
            let best_other = others
                .iter()
                .map(|&j| rows[i].mean_cost - rows[j].mean_cost)
                .fold(f64::NEG_INFINITY, f64::max);
            let w_max = others
                .iter()
                .map(|&j| t2 * paired_sd(&cost, i, j, n_total) / (n_total as f64).sqrt())
                .fold(0.0, f64::max);
            rows[i].mcb = ((best_other - w_max).min(0.0), (best_other + w_max).max(0.0));
            rows[i].status = if i == best {
                "best"
            } else if best_other - w_max < 0.0 {
                "tied with best"
            } else {
                "worse"
            };
        }
    }
    rows.sort_by(|a, b| a.mean_cost.total_cmp(&b.mean_cost));
    rows
}
