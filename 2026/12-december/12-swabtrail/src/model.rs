//! The transmission model, policies and the ward simulator.
//!
//! Daily discrete-time colonisation model (Cooper et al. 1999; Forrester,
//! Pettitt & Gibson 2007; Kypraios et al. 2010):
//!
//! * a patient arrives already colonised with probability `phi`;
//! * each day an uncolonised patient who stays to tomorrow is colonised with
//!   probability `1 - exp(-(alpha + beta * P_t))`, where `P_t` is the
//!   colonisation pressure: every colonised patient on the ward counts 1,
//!   or `1 - rho` once a positive swab has put them under isolation;
//! * colonisation lasts for the rest of the stay;
//! * a swab of a colonised patient is positive with probability `sens`;
//!   swabs of uncolonised patients are negative (culture specificity ~1).

use crate::data::{Patient, Ward};
use crate::numeric::{keyed_uniform, Rng};

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Params {
    /// Probability a patient is colonised on admission (importation).
    pub phi: f64,
    /// Background acquisition hazard per patient-day (not from ward patients).
    pub alpha: f64,
    /// Transmission hazard per colonised patient per susceptible per day.
    pub beta: f64,
    /// Swab sensitivity.
    pub sens: f64,
}

impl Params {
    pub fn is_valid(&self) -> bool {
        (0.0..1.0).contains(&self.phi)
            && self.alpha >= 0.0
            && self.beta >= 0.0
            && self.sens > 0.0
            && self.sens < 1.0
            && self.alpha.is_finite()
            && self.beta.is_finite()
    }
}

/// Multiply beta by `gamma` from day `from` onwards (outbreak alternative).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BetaMod {
    pub from: usize,
    pub gamma: f64,
}

/// Effective beta on `day`.
pub fn beta_on(p: &Params, bmod: Option<BetaMod>, day: usize) -> f64 {
    match bmod {
        Some(b) if day >= b.from => p.beta * b.gamma,
        _ => p.beta,
    }
}

/// Weight of a colonised patient in the colonisation pressure.
pub fn weight(isolated: bool, rho: f64) -> f64 {
    if isolated {
        1.0 - rho
    } else {
        1.0
    }
}

/// How the ward screens and responds.
#[derive(Debug, Clone, PartialEq)]
pub struct Policy {
    pub name: String,
    /// Swab every patient on the day they arrive.
    pub admission: bool,
    /// Swab again every `every` days of the stay (0 = never).
    pub every: usize,
    /// Put detected carriers under contact precautions.
    pub isolate: bool,
    /// Multiplier on beta (e.g. 0.8 for a hand-hygiene programme).
    pub hygiene: f64,
}

impl Policy {
    pub fn describe(&self) -> String {
        let mut parts = Vec::new();
        match (self.admission, self.every) {
            (false, 0) => parts.push("no swabs".to_string()),
            (true, 0) => parts.push("admission swab".to_string()),
            (true, k) => parts.push(format!("admission + every {k} d")),
            (false, k) => parts.push(format!("every {k} d")),
        }
        parts.push(if self.isolate { "isolate" } else { "no isolation" }.to_string());
        if (self.hygiene - 1.0).abs() > 1e-12 {
            parts.push(format!("hygiene x{:.2}", self.hygiene));
        }
        parts.join(", ")
    }

    /// Parse `adm=1,every=3,iso=1,hh=0.8[,name=x]`. Every key is optional.
    pub fn parse(spec: &str) -> Result<Policy, String> {
        if spec.len() > 200 {
            return Err("policy spec is too long".into());
        }
        let mut p = Policy {
            name: String::new(),
            admission: true,
            every: 0,
            isolate: true,
            hygiene: 1.0,
        };
        for part in spec.split(',').filter(|s| !s.trim().is_empty()) {
            let (k, v) = part.split_once('=').ok_or_else(|| format!("'{part}' should be key=value"))?;
            let (k, v) = (k.trim(), v.trim());
            let flag = |v: &str| match v {
                "1" | "yes" | "true" => Ok(true),
                "0" | "no" | "false" => Ok(false),
                _ => Err(format!("'{k}' must be 0 or 1")),
            };
            match k {
                "adm" => p.admission = flag(v)?,
                "iso" => p.isolate = flag(v)?,
                "every" => {
                    p.every = v.parse().map_err(|_| "every must be a whole number of days".to_string())?;
                    if p.every > 60 {
                        return Err("every must be 0-60 days".into());
                    }
                }
                "hh" => {
                    p.hygiene = v.parse().map_err(|_| "hh must be a number".to_string())?;
                    if !(0.05..=2.0).contains(&p.hygiene) {
                        return Err("hh must be between 0.05 and 2".into());
                    }
                }
                "name" => {
                    if v.is_empty() || v.len() > 40 || !v.bytes().all(|c| c.is_ascii_alphanumeric() || b" _-+".contains(&c)) {
                        return Err("name must be 1-40 letters, digits, spaces, _ - +".into());
                    }
                    p.name = v.to_string();
                }
                _ => return Err(format!("unknown policy key '{k}' (use adm, every, iso, hh, name)")),
            }
        }
        if p.name.is_empty() {
            p.name = p.describe();
        }
        Ok(p)
    }

    /// Swab days for a stay under this policy.
    pub fn swab_days(&self, admit: usize, discharge: usize) -> Vec<usize> {
        let mut v = Vec::new();
        if self.admission {
            v.push(admit);
        }
        if self.every > 0 {
            let mut d = admit + self.every;
            while d <= discharge {
                v.push(d);
                d += self.every;
            }
        }
        v
    }
}

/// How swabs are generated in a simulation.
#[derive(Debug, Clone)]
pub enum Swabbing<'a> {
    /// Under a policy.
    Policy(&'a Policy),
    /// On exactly the days swabs were taken in a real record.
    Replay(&'a Ward),
}

/// What really happened to a patient in a simulation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Onset {
    Imported,
    /// Colonised during this day; colonised from the next day on.
    Acquired(usize),
    Never,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct SimStats {
    pub acquisitions: usize,
    /// Acquisitions caused by other ward patients (vs background).
    pub cross: usize,
    pub imported: usize,
    pub swabs: usize,
    pub isolation_days: usize,
    pub patient_days: usize,
}

/// Simulate colonisation and swabbing over a fixed census.
///
/// Every random event is keyed by (seed, patient, day, stream), so the same
/// seed under two policies gives common random numbers.
pub fn simulate(
    census: &Ward,
    p: &Params,
    rho: f64,
    swabbing: &Swabbing,
    bmod: Option<BetaMod>,
    seed: u64,
) -> (Ward, Vec<Onset>, SimStats) {
    let n = census.patients.len();
    let mut onset = vec![Onset::Never; n];
    let mut colonised = vec![false; n];
    let mut first_pos: Vec<Option<usize>> = vec![None; n];
    let mut tests: Vec<Vec<(usize, bool)>> = vec![Vec::new(); n];
    let mut st = SimStats::default();
    let (isolate, hygiene) = match swabbing {
        Swabbing::Policy(pol) => (pol.isolate, pol.hygiene),
        Swabbing::Replay(_) => (true, 1.0),
    };
    let swab_days: Vec<Vec<usize>> = census
        .patients
        .iter()
        .enumerate()
        .map(|(i, pt)| match swabbing {
            Swabbing::Policy(pol) => pol.swab_days(pt.admit, pt.discharge),
            Swabbing::Replay(w) => {
                let mut v: Vec<usize> = w.patients[i].tests.iter().map(|t| t.0).collect();
                v.dedup();
                v
            }
        })
        .collect();
    for (t, day) in census.days.iter().enumerate() {
        for &i in &day.admitted {
            if keyed_uniform(seed, i as u64, 0, 1) < p.phi {
                colonised[i] = true;
                onset[i] = Onset::Imported;
                st.imported += 1;
            }
        }
        for &i in &day.present {
            st.patient_days += 1;
            if swab_days[i].binary_search(&t).is_ok() {
                st.swabs += 1;
                let pos = colonised[i] && keyed_uniform(seed, i as u64, t as u64, 2) < p.sens;
                tests[i].push((t, pos));
                if pos && first_pos[i].is_none() {
                    first_pos[i] = Some(t);
                }
            }
        }
        let iso = |i: usize| isolate && matches!(first_pos[i], Some(d) if d < t);
        let mut pressure = 0.0;
        for &i in &day.present {
            if colonised[i] {
                pressure += weight(iso(i), rho);
                if iso(i) {
                    st.isolation_days += 1;
                }
            }
        }
        let b = beta_on(p, bmod, t) * hygiene;
        let h_cross = b * pressure;
        let h = p.alpha + h_cross;
        let q = -(-h).exp_m1();
        let mut newly = Vec::new();
        for &i in &day.present {
            if colonised[i] || census.patients[i].discharge <= t {
                continue;
            }
            if keyed_uniform(seed, i as u64, t as u64, 3) < q {
                newly.push(i);
                onset[i] = Onset::Acquired(t);
                st.acquisitions += 1;
                if keyed_uniform(seed, i as u64, t as u64, 4) * h < h_cross {
                    st.cross += 1;
                }
            }
        }
        for i in newly {
            colonised[i] = true;
        }
    }
    let patients: Vec<Patient> = census
        .patients
        .iter()
        .zip(tests)
        .map(|(pt, tests)| Patient { tests, ..pt.clone() })
        .collect();
    let ward = Ward::from_patients(patients, census.epoch).expect("simulated ward is valid");
    (ward, onset, st)
}

/// A synthetic census: `beds` beds, each refilled after a short gap; length
/// of stay is 1 + a negative binomial (two geometric phases) with the given
/// mean. Patient ids are P0001, P0002, ... in admission order.
pub fn synth_census(beds: usize, days: usize, mean_los: f64, rng: &mut Rng) -> Ward {
    let beds = beds.clamp(1, 60);
    let days = days.clamp(2, 3000);
    let mut stays: Vec<(usize, usize)> = Vec::new();
    for _ in 0..beds {
        let mut t = rng.geometric(0.5);
        while t < days {
            let phase = ((mean_los - 1.0).max(0.2)) / 2.0;
            let p = 1.0 / (1.0 + phase);
            let los = 1 + rng.geometric(p) + rng.geometric(p);
            let dis = (t + los).min(days - 1);
            if dis <= t {
                break;
            }
            stays.push((t, dis));
            t = dis + rng.geometric(0.6); // the same day or soon after
            if t == dis {
                t += 1; // a bed is turned around at least overnight
            }
        }
    }
    stays.sort();
    let patients = stays
        .into_iter()
        .enumerate()
        .map(|(k, (a, d))| Patient {
            id: format!("P{:04}", k + 1),
            admit: a,
            discharge: d,
            tests: Vec::new(),
        })
        .collect();
    Ward::from_patients(patients, Some(crate::data::days_from_civil(2026, 1, 5))).expect("synthetic census is valid")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn policy_parsing() {
        let p = Policy::parse("adm=0,every=3,iso=1,hh=0.8").unwrap();
        assert!(!p.admission && p.every == 3 && p.isolate && (p.hygiene - 0.8).abs() < 1e-12);
        assert_eq!(p.swab_days(10, 17), vec![13, 16]);
        assert!(Policy::parse("every=-1").is_err());
        assert!(Policy::parse("adm=2").is_err());
        assert!(Policy::parse("rm -rf=1").is_err());
        assert!(Policy::parse("name=<b>").is_err());
        assert!(Policy::parse("hh=1e309").is_err());
    }

    #[test]
    fn no_transmission_without_pressure_or_background() {
        let mut rng = Rng::new(3);
        let c = synth_census(10, 120, 6.0, &mut rng);
        let p = Params {
            phi: 0.0,
            alpha: 0.0,
            beta: 0.5,
            sens: 0.8,
        };
        let pol = Policy::parse("adm=1,every=3").unwrap();
        let (_, _, st) = simulate(&c, &p, 0.5, &Swabbing::Policy(&pol), None, 1);
        assert_eq!(st.acquisitions + st.imported, 0);
        assert!(st.swabs > 0);
    }

    #[test]
    fn same_seed_same_world() {
        let mut rng = Rng::new(5);
        let c = synth_census(8, 90, 5.0, &mut rng);
        let p = Params {
            phi: 0.1,
            alpha: 0.002,
            beta: 0.03,
            sens: 0.8,
        };
        let a = Policy::parse("adm=1,every=3,iso=1").unwrap();
        let b = Policy::parse("adm=1,every=3,iso=0").unwrap();
        let (_, oa, sa) = simulate(&c, &p, 0.5, &Swabbing::Policy(&a), None, 9);
        let (_, ob, sb) = simulate(&c, &p, 0.5, &Swabbing::Policy(&b), None, 9);
        assert_eq!(sa.imported, sb.imported);
        // Importations are identical; isolation can only prevent acquisitions here.
        assert!(oa.iter().zip(&ob).all(|(x, y)| *x != Onset::Imported || *y == Onset::Imported));
        assert!(sa.acquisitions <= sb.acquisitions + 3);
    }
}
