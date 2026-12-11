//! Command-line interface for Swabtrail.

use std::collections::HashMap;
use std::process::ExitCode;

use swabtrail::data::{self, Ward};
use swabtrail::filter::{acquisition_summary, attribute, attribute_exact, Verdict};
use swabtrail::fit::{default_spec, fit, profile, profile_beta, profile_curve, Engine, FitResult, Interval};
use swabtrail::model::{simulate, synth_census, BetaMod, Policy, Swabbing};
use swabtrail::numeric::Rng;
use swabtrail::policy::{plan, policy_menu, scenarios, ward_r, Costs, PlanOptions};
use swabtrail::report::{self, HtmlInput, Summary};
use swabtrail::{scan, validate};

const USAGE: &str = "swabtrail — who caught it on the ward? Transmission inference from screening swabs

USAGE
  swabtrail demo      [--seed N] [--beds N] [--days N] [--outbreak]      synthetic ward record (CSV) on stdout
  swabtrail fit       FILE [model options]                               transmission parameters with intervals
  swabtrail attribute FILE [--top N] [model options]                     imported or acquired, patient by patient
  swabtrail timeline  FILE [--from DAY] [--to DAY] [--rows N]            text chart of the ward, day by day
  swabtrail scenario  FILE [--policy SPEC]... [--draws N]                replay the census under other policies
  swabtrail plan      FILE [--cost-acq X] [--cost-swab X] [--cost-iso X] [--cost-hygiene X] [--delta X]
                                                                         cheapest policy by ranking and selection
  swabtrail alarm     FILE [--boot N] [--seed N]                         has transmission stepped up recently?
  swabtrail report    FILE --out PATH.html [--boot N]                    everything as one HTML page
  swabtrail validate  [--quick]                                          simulation study against a known truth
  swabtrail bench                                                        timings

MODEL OPTIONS
  --engine auto|adf|exact  likelihood engine (auto: exact up to 8 patients on the ward, else the filter;
                       exact works up to 14 but slows by 3x per extra bed)
  --rho X              how much isolation cuts a carrier's spread, 0-1 (default 0.5)
  --sens X             swab sensitivity, 0.3-0.99 (default 0.8)
  --estimate-sens      estimate sensitivity too (needs repeated swabs)

POLICY SPEC  adm=0|1,every=DAYS,iso=0|1,hh=BETA_MULTIPLIER[,name=TEXT]
FILE lines   stay,ID,ADMIT,DISCHARGE   and   test,ID,DAY,pos|neg   (days as YYYY-MM-DD or day numbers)
";

struct Args {
    cmd: String,
    file: Option<String>,
    flags: HashMap<String, Vec<String>>,
}

const BOOL_FLAGS: [&str; 3] = ["outbreak", "estimate-sens", "quick"];

fn parse_args(raw: Vec<String>) -> Result<Args, String> {
    if raw.len() > 64 {
        return Err("too many arguments".into());
    }
    let mut it = raw.into_iter();
    let cmd = it.next().ok_or("missing command")?;
    let mut file = None;
    let mut flags: HashMap<String, Vec<String>> = HashMap::new();
    while let Some(a) = it.next() {
        if a.len() > 4096 {
            return Err("argument too long".into());
        }
        if let Some(name) = a.strip_prefix("--") {
            if BOOL_FLAGS.contains(&name) {
                flags.entry(name.to_string()).or_default().push("1".into());
            } else {
                let v = it.next().ok_or_else(|| format!("--{name} needs a value"))?;
                flags.entry(name.to_string()).or_default().push(v);
            }
        } else if file.is_none() {
            file = Some(a);
        } else {
            return Err(format!("unexpected argument '{a}'"));
        }
    }
    Ok(Args { cmd, file, flags })
}

impl Args {
    fn check(&self, allowed: &[&str]) -> Result<(), String> {
        for k in self.flags.keys() {
            if !allowed.contains(&k.as_str()) {
                return Err(format!("unknown option --{k} for '{}'", self.cmd));
            }
        }
        Ok(())
    }
    fn one(&self, k: &str) -> Option<&str> {
        self.flags.get(k).and_then(|v| v.last()).map(|s| s.as_str())
    }
    fn num(&self, k: &str, default: f64, lo: f64, hi: f64) -> Result<f64, String> {
        match self.one(k) {
            None => Ok(default),
            Some(s) => {
                let v: f64 = s.parse().map_err(|_| format!("--{k} must be a number"))?;
                if !v.is_finite() || v < lo || v > hi {
                    return Err(format!("--{k} must be between {lo} and {hi}"));
                }
                Ok(v)
            }
        }
    }
    fn int(&self, k: &str, default: u64, lo: u64, hi: u64) -> Result<u64, String> {
        match self.one(k) {
            None => Ok(default),
            Some(s) => {
                let v: u64 = s.parse().map_err(|_| format!("--{k} must be a whole number"))?;
                if v < lo || v > hi {
                    return Err(format!("--{k} must be between {lo} and {hi}"));
                }
                Ok(v)
            }
        }
    }
    fn has(&self, k: &str) -> bool {
        self.flags.contains_key(k)
    }
    fn ward(&self) -> Result<Ward, String> {
        let f = self.file.as_deref().ok_or("this command needs a ward record FILE")?;
        data::load(f).map_err(|e| e.to_string())
    }
}

/// Wards this small are fitted exactly by default.
const AUTO_EXACT: usize = 8;

const MODEL_FLAGS: [&str; 4] = ["engine", "rho", "sens", "estimate-sens"];

struct Analysis {
    fit: FitResult,
    beta_ci: Interval,
    verdicts: Vec<Verdict>,
    expected_acq: f64,
    cross_share: f64,
    alpha_ci: Interval,
    background_range: (f64, f64),
    ward_r: f64,
}

fn current_policy(w: &Ward) -> Policy {
    // Describe the ward's own practice from its swabbing pattern.
    let n = w.patients.len().max(1) as f64;
    let adm = w.patients.iter().filter(|p| p.tests.iter().any(|t| t.0 <= p.admit + 1)).count() as f64 / n > 0.5;
    let gaps: Vec<usize> = w
        .patients
        .iter()
        .flat_map(|p| p.tests.windows(2).map(|x| x[1].0 - x[0].0).filter(|g| *g > 0).collect::<Vec<_>>())
        .collect();
    let every = if gaps.is_empty() {
        0
    } else {
        let mut g = gaps.clone();
        g.sort_unstable();
        g[g.len() / 2]
    };
    let mut p = Policy {
        name: String::new(),
        admission: adm,
        every,
        isolate: true,
        hygiene: 1.0,
    };
    p.name = format!("current: {}", p.describe());
    p
}

fn analyse(a: &Args, w: &Ward) -> Result<Analysis, String> {
    let engine = match a.one("engine").unwrap_or("auto") {
        "auto" => {
            if w.max_occupancy() <= AUTO_EXACT {
                Engine::Exact
            } else {
                Engine::Adf
            }
        }
        "adf" => Engine::Adf,
        "exact" => {
            if w.max_occupancy() > swabtrail::exact::MAX_EXACT {
                return Err(format!(
                    "--engine exact handles at most {} patients at once; this ward has {}",
                    swabtrail::exact::MAX_EXACT,
                    w.max_occupancy()
                ));
            }
            Engine::Exact
        }
        _ => return Err("--engine must be auto, adf or exact".into()),
    };
    let rho = a.num("rho", 0.5, 0.0, 1.0)?;
    let sens = a.num("sens", 0.8, 0.3, 0.99)?;
    let spec = default_spec(engine, rho, sens, a.has("estimate-sens"));
    let f = fit(w, spec);
    let (beta_ci, _) = profile_beta(w, &f);
    let verdicts = match engine {
        Engine::Exact => attribute_exact(w, &f.params, rho)?,
        Engine::Adf => attribute(w, &f.params, rho, 80).0,
    };
    let (expected_acq, cross_share) = acquisition_summary(&verdicts);
    let ra = ward_r(w, &f.params, rho, &current_policy(w));
    let (alpha_ci, _) = profile(w, &f, 1);
    // Susceptible patient-days exposed to background acquisition.
    let exposed: f64 = verdicts
        .iter()
        .map(|v| {
            let pt = &w.patients[v.patient];
            v.marg[..pt.los()].iter().map(|m| 1.0 - m).sum::<f64>()
        })
        .sum();
    let share = |alpha: f64| ((alpha * exposed) / expected_acq.max(1e-9)).clamp(0.0, 1.0);
    let background_range = (if alpha_ci.lo_open { 0.0 } else { share(alpha_ci.lo) }, share(alpha_ci.hi));
    Ok(Analysis {
        fit: f,
        beta_ci,
        verdicts,
        expected_acq,
        cross_share,
        alpha_ci,
        background_range,
        ward_r: ra,
    })
}

fn summary<'a>(w: &'a Ward, an: &'a Analysis) -> Summary<'a> {
    Summary {
        ward: w,
        fit: &an.fit,
        beta_ci: &an.beta_ci,
        expected_acq: an.expected_acq,
        cross_share: an.cross_share,
        background_range: an.background_range,
        alpha_ci: Some(&an.alpha_ci),
        ward_r: an.ward_r,
    }
}

fn parse_day_arg(w: &Ward, s: &str) -> Result<usize, String> {
    if let Ok(v) = s.parse::<usize>() {
        return Ok(v.min(w.n_days().saturating_sub(1)));
    }
    let probe = format!("stay,X,{s},{s}\n");
    let one = data::parse(&probe).map_err(|_| format!("'{s}' is not a day number or YYYY-MM-DD date"))?;
    let (Some(epoch), Some(e2)) = (w.epoch, one.epoch) else {
        return Err("dates can only be used when the record uses dates".into());
    };
    let rel = e2 - epoch;
    Ok(rel.clamp(0, w.n_days() as i64 - 1) as usize)
}

fn scenario_list(a: &Args, w: &Ward) -> Result<Vec<Policy>, String> {
    let mut v = vec![current_policy(w)];
    match a.flags.get("policy") {
        Some(specs) => {
            if specs.len() > 20 {
                return Err("at most 20 --policy options".into());
            }
            for s in specs {
                v.push(Policy::parse(s)?);
            }
        }
        None => {
            for s in [
                "adm=0,every=0,iso=0,name=no screening",
                "adm=1,every=0,iso=1,name=admission swab only",
                "adm=1,every=7,iso=1,name=admission + weekly",
                "adm=1,every=3,iso=1,name=admission + every 3 days",
                "adm=1,every=7,iso=1,hh=0.8,name=admission + weekly + hand hygiene",
            ] {
                v.push(Policy::parse(s)?);
            }
        }
    }
    Ok(v)
}

fn write_report(path: &str, body: &str) -> Result<(), String> {
    if !path.ends_with(".html") || path.len() > 1024 || path.contains('\0') {
        return Err("--out must be a path ending in .html".into());
    }
    if let Ok(m) = std::fs::symlink_metadata(path) {
        if !m.file_type().is_file() {
            return Err(format!("'{path}' exists and is not a regular file"));
        }
    }
    std::fs::write(path, body).map_err(|e| format!("cannot write '{path}': {e}"))
}

fn run(a: Args) -> Result<String, String> {
    match a.cmd.as_str() {
        "demo" => {
            a.check(&["seed", "beds", "days", "outbreak"])?;
            let seed = a.int("seed", 12, 0, u64::MAX)?;
            let beds = a.int("beds", 16, 2, 40)? as usize;
            let days = a.int("days", 240, 40, 1500)? as usize;
            let mut rng = Rng::new(seed);
            let census = synth_census(beds, days, 7.0, &mut rng);
            let truth = validate::TRUTH;
            let pol = Policy::parse("adm=1,every=4,iso=1").map_err(|e| e.to_string())?;
            let bmod = if a.has("outbreak") {
                Some(BetaMod {
                    from: days - 45,
                    gamma: 4.0,
                })
            } else {
                None
            };
            let (w, _, _) = simulate(&census, &truth, 0.5, &Swabbing::Policy(&pol), bmod, seed ^ 0xC0FFEE);
            Ok(w.to_csv())
        }
        "fit" => {
            a.check(&MODEL_FLAGS)?;
            let w = a.ward()?;
            let an = analyse(&a, &w)?;
            Ok(report::fit_table(&summary(&w, &an)))
        }
        "attribute" => {
            let mut allowed = MODEL_FLAGS.to_vec();
            allowed.push("top");
            a.check(&allowed)?;
            let w = a.ward()?;
            let top = a.int("top", 25, 1, 10_000)? as usize;
            let an = analyse(&a, &w)?;
            Ok(report::attribution_table(&w, &an.verdicts, top))
        }
        "timeline" => {
            let mut allowed = MODEL_FLAGS.to_vec();
            allowed.extend(["from", "to", "rows"]);
            a.check(&allowed)?;
            let w = a.ward()?;
            let to = match a.one("to") {
                Some(s) => parse_day_arg(&w, s)?,
                None => w.n_days() - 1,
            };
            let from = match a.one("from") {
                Some(s) => parse_day_arg(&w, s)?,
                None => to.saturating_sub(83),
            };
            if from > to {
                return Err("--from is after --to".into());
            }
            let rows = a.int("rows", 60, 1, 2000)? as usize;
            let an = analyse(&a, &w)?;
            Ok(report::timeline(&w, &an.verdicts, from, to, rows))
        }
        "scenario" => {
            let mut allowed = MODEL_FLAGS.to_vec();
            allowed.extend(["policy", "draws", "seed"]);
            a.check(&allowed)?;
            let w = a.ward()?;
            let draws = a.int("draws", 200, 1, 5000)? as usize;
            let seed = a.int("seed", 1, 0, u64::MAX)?;
            let pols = scenario_list(&a, &w)?;
            let an = analyse(&a, &w)?;
            let rs = scenarios(&w, &an.fit, &pols, draws, seed);
            Ok(report::scenario_table(&rs))
        }
        "plan" => {
            let mut allowed = MODEL_FLAGS.to_vec();
            allowed.extend([
                "cost-acq",
                "cost-swab",
                "cost-iso",
                "cost-hygiene",
                "delta",
                "n0",
                "max-reps",
                "seed",
            ]);
            a.check(&allowed)?;
            let w = a.ward()?;
            let costs = Costs {
                acquisition: a.num("cost-acq", 12_000.0, 0.0, 1e8)?,
                swab: a.num("cost-swab", 30.0, 0.0, 1e6)?,
                isolation_day: a.num("cost-iso", 120.0, 0.0, 1e6)?,
                hygiene_day: a.num("cost-hygiene", 150.0, 0.0, 1e6)?,
            };
            let delta = a.num("delta", 2_000.0, 1.0, 1e9)?;
            let n0 = a.int("n0", 20, 5, 500)? as usize;
            let max_reps = a.int("max-reps", 400, 10, 5000)? as usize;
            let seed = a.int("seed", 1, 0, u64::MAX)?;
            let an = analyse(&a, &w)?;
            let rows = plan(&w, &an.fit, &policy_menu(), &costs, PlanOptions { n0, delta, seed, max_reps });
            Ok(format!(
                "{}\nCosts: acquisition {}, swab {}, isolation day {}, hygiene programme {} per ward-day per 20% cut in transmission. Indifference zone {}.\n",
                report::plan_table(&rows, w.n_days()),
                costs.acquisition,
                costs.swab,
                costs.isolation_day,
                costs.hygiene_day,
                delta
            ))
        }
        "alarm" => {
            let mut allowed = MODEL_FLAGS.to_vec();
            allowed.extend(["boot", "seed"]);
            a.check(&allowed)?;
            let w = a.ward()?;
            let boot = a.int("boot", 99, 9, 999)? as usize;
            let seed = a.int("seed", 1, 0, u64::MAX)?;
            let an = analyse(&a, &w)?;
            let res = scan::alarm(&w, &an.fit, boot, seed);
            Ok(report::alarm_text(&w, &res))
        }
        "report" => {
            let mut allowed = MODEL_FLAGS.to_vec();
            allowed.extend(["out", "boot", "draws", "seed"]);
            a.check(&allowed)?;
            let out = a.one("out").ok_or("report needs --out PATH.html")?.to_string();
            let w = a.ward()?;
            let boot = a.int("boot", 49, 9, 999)? as usize;
            let draws = a.int("draws", 150, 1, 5000)? as usize;
            let seed = a.int("seed", 1, 0, u64::MAX)?;
            let an = analyse(&a, &w)?;
            let pols = scenario_list(&a, &w)?;
            let rs = scenarios(&w, &an.fit, &pols, draws, seed);
            let alarm = scan::alarm(&w, &an.fit, boot, seed);
            let curve = profile_curve(&w, &an.fit, 2, &an.beta_ci, 25);
            let page = report::html(&HtmlInput {
                summary: summary(&w, &an),
                curve: &curve,
                verdicts: &an.verdicts,
                scenarios: &rs,
                alarm: Some(&alarm),
            });
            write_report(&out, &page)?;
            Ok(format!(
                "{}\nWrote {out} ({} bytes)\n",
                report::fit_table(&summary(&w, &an)),
                page.len()
            ))
        }
        "validate" => {
            a.check(&["quick"])?;
            Ok(validate::run(a.has("quick")))
        }
        "bench" => {
            a.check(&[])?;
            Ok(validate::bench())
        }
        "help" | "--help" | "-h" => Ok(USAGE.to_string()),
        other => Err(format!(
            "unknown command '{}'\n\n{USAGE}",
            other.chars().take(40).collect::<String>()
        )),
    }
}

fn main() -> ExitCode {
    let raw: Vec<String> = std::env::args().skip(1).collect();
    if raw.is_empty() {
        print!("{USAGE}");
        return ExitCode::from(2);
    }
    match parse_args(raw).and_then(run) {
        Ok(s) => {
            print!("{s}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("swabtrail: {e}");
            ExitCode::from(1)
        }
    }
}
