//! Text tables, the terminal ward timeline and the HTML report.

use crate::data::Ward;
use crate::filter::{Rule48, Verdict};
use crate::fit::{FitResult, Interval};
use crate::policy::{PlanRow, ScenarioResult};
use crate::scan::AlarmResult;
use crate::sha256::{base64, sha256};

/// Escape text for HTML (ids are already restricted, but never trust that).
pub fn esc(s: &str) -> String {
    let mut o = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => o.push_str("&amp;"),
            '<' => o.push_str("&lt;"),
            '>' => o.push_str("&gt;"),
            '"' => o.push_str("&quot;"),
            '\'' => o.push_str("&#39;"),
            _ => o.push(c),
        }
    }
    o
}

fn sig(x: f64) -> String {
    if x == 0.0 {
        "0".into()
    } else if x.abs() >= 100.0 {
        format!("{x:.0}")
    } else if x.abs() >= 1.0 {
        format!("{x:.2}")
    } else if x.abs() >= 0.001 {
        format!("{x:.4}")
    } else {
        format!("{x:.2e}")
    }
}

fn interval_text(iv: &Interval) -> String {
    let lo = if iv.lo_open { "0".to_string() } else { sig(iv.lo) };
    let hi = if iv.hi_open { format!(">{}", sig(iv.hi)) } else { sig(iv.hi) };
    format!("{lo} – {hi}")
}

/// Everything the summary needs.
pub struct Summary<'a> {
    pub ward: &'a Ward,
    pub fit: &'a FitResult,
    pub beta_ci: &'a Interval,
    pub expected_acq: f64,
    pub cross_share: f64,
    /// 95% range of the share of acquisitions from background sources,
    /// from the profile interval of alpha.
    pub background_range: (f64, f64),
    pub alpha_ci: Option<&'a Interval>,
    pub ward_r: f64,
}

pub fn fit_table(s: &Summary) -> String {
    let w = s.ward;
    let f = s.fit;
    let mut o = String::new();
    o.push_str(&format!(
        "Ward record: {} stays, {} patient-days, {} swabs, {} days ({} to {}), up to {} patients at once\n",
        w.patients.len(),
        w.patient_days(),
        w.n_tests(),
        w.n_days(),
        w.label(0),
        w.label(w.n_days() - 1),
        w.max_occupancy()
    ));
    o.push_str(&format!(
        "Engine: {} (attribution by {})   log-likelihood {:.3}   {} evaluations   isolation effect rho = {}\n\n",
        f.spec.engine.name(),
        match f.spec.engine {
            crate::fit::Engine::Exact => "exact forward-backward smoothing",
            crate::fit::Engine::Adf => "mean-field smoothing",
        },
        f.loglik,
        f.evals,
        f.spec.rho
    ));
    o.push_str("parameter                                          estimate   95% interval\n");
    o.push_str("-------------------------------------------------  ---------  ------------------------\n");
    let p = f.params;
    let labels = [
        ("phi   colonised on arrival", p.phi),
        ("alpha background acquisition / patient-day", p.alpha),
        ("beta  transmission / carrier / patient-day", p.beta),
        ("sens  swab sensitivity", p.sens),
    ];
    for (k, (name, v)) in labels.iter().enumerate() {
        let ci = if k == 2 {
            format!("{} (profile)", interval_text(s.beta_ci))
        } else if let (1, Some(iv)) = (k, s.alpha_ci) {
            format!("{} (profile)", interval_text(iv))
        } else if !f.spec.free[k] {
            "fixed".to_string()
        } else if f.at_bound[k] {
            "at the edge of the search range (effectively 0)".to_string()
        } else {
            match f.wald[k] {
                Some((a, b)) => format!("{} – {} (Wald)", sig(a), sig(b)),
                None => "n/a (flat likelihood)".to_string(),
            }
        };
        let shown = if f.at_bound[k] && to_x_k(f, k) < 0.0 {
            "≈0".to_string()
        } else {
            sig(*v)
        };
        o.push_str(&format!("{name:<49}  {shown:>9}  {ci}\n"));
    }
    o.push_str(&format!(
        "\nExpected ward acquisitions: {:.1}  ({:.0}% from other patients, {:.0}% background; background share 95% range {:.0}–{:.0}%)\n",
        s.expected_acq,
        100.0 * s.cross_share,
        100.0 * (1.0 - s.cross_share),
        100.0 * s.background_range.0,
        100.0 * s.background_range.1
    ));
    o.push_str(&format!(
        "Ward reproduction number R_A under current practice: {:.3}  (each carrier directly causes {:.2} acquisitions)\n",
        s.ward_r, s.ward_r
    ));
    o
}

/// Transformed coordinate k of the estimate (to tell lower from upper edge).
fn to_x_k(f: &FitResult, k: usize) -> f64 {
    let x = crate::fit::to_x(&f.params);
    let mid = 0.5 * (crate::fit::LO[k] + crate::fit::HI[k]);
    x[k] - mid
}

fn verdict_story(w: &Ward, v: &Verdict) -> String {
    if v.p_acquired >= v.p_imported && v.p_acquired >= v.p_never {
        match v.likely_day {
            Some(d) => format!("acquired on ward (most likely {})", w.label(d)),
            None => "acquired on ward".into(),
        }
    } else if v.p_imported >= v.p_never {
        "brought in on admission".into()
    } else {
        "probably never colonised".into()
    }
}

fn rule_text(r: Rule48) -> &'static str {
    match r {
        Rule48::NeverPositive => "never positive",
        Rule48::Imported => "imported",
        Rule48::HospitalOnset => "hospital-onset",
    }
}

/// Patients most likely to have been colonised on the ward.
pub fn attribution_table(w: &Ward, vs: &[Verdict], top: usize) -> String {
    let mut idx: Vec<&Verdict> = vs
        .iter()
        .filter(|v| v.p_acquired > 0.05 || v.rule48 != Rule48::NeverPositive)
        .collect();
    idx.sort_by(|a, b| b.p_acquired.total_cmp(&a.p_acquired));
    let mut o = String::from("patient     stay                      P(import) P(ward) P(from pt) 48-h rule        swabtrail's reading\n");
    o.push_str("----------  ------------------------  --------- ------- ---------- --------------  ------------------------------\n");
    for v in idx.iter().take(top) {
        let pt = &w.patients[v.patient];
        let stay = format!("{} → {}", w.label(pt.admit), w.label(pt.discharge));
        let disagree = match (v.rule48, v.p_acquired > v.p_imported) {
            (Rule48::HospitalOnset, false) | (Rule48::Imported, true) => " *",
            _ => "",
        };
        o.push_str(&format!(
            "{:<10}  {:<24}  {:>9.2} {:>7.2} {:>10.2} {:<14}  {}{}\n",
            pt.id,
            stay,
            v.p_imported,
            v.p_acquired,
            v.p_cross,
            rule_text(v.rule48),
            verdict_story(w, v),
            disagree
        ));
    }
    o.push_str("\n* the 48-hour rule and the model disagree about where this carrier picked it up\n");
    o
}

const SHADES: [char; 5] = ['·', '░', '▒', '▓', '█'];

fn shade(p: f64) -> char {
    if p < 0.05 {
        SHADES[0]
    } else if p < 0.25 {
        SHADES[1]
    } else if p < 0.5 {
        SHADES[2]
    } else if p < 0.75 {
        SHADES[3]
    } else {
        SHADES[4]
    }
}

/// Terminal timeline: one row per stay, one column per day.
pub fn timeline(w: &Ward, vs: &[Verdict], from: usize, to: usize, max_rows: usize) -> String {
    let to = to.min(w.n_days() - 1);
    let from = from.min(to);
    let mut o = String::new();
    o.push_str(&format!(
        "Ward timeline {} to {}   (· <5%  ░ <25%  ▒ <50%  ▓ <75%  █ ≥75% chance colonised;  + positive swab  - negative swab)\n\n",
        w.label(from),
        w.label(to)
    ));
    let mut axis = String::new();
    for d in from..=to {
        axis.push(if (d - from).is_multiple_of(7) { '|' } else { ' ' });
    }
    o.push_str(&format!("{:<10} {}\n", "", axis));
    let rows: Vec<usize> = (0..w.patients.len())
        .filter(|&i| w.patients[i].discharge >= from && w.patients[i].admit <= to)
        .collect();
    for &i in rows.iter().take(max_rows) {
        let pt = &w.patients[i];
        let mut line = String::new();
        for d in from..=to {
            if d < pt.admit || d > pt.discharge {
                line.push(' ');
                continue;
            }
            let test = pt.tests.iter().rev().find(|t| t.0 == d);
            line.push(match test {
                Some((_, true)) => '+',
                Some((_, false)) => '-',
                None => shade(vs[i].marg[d - pt.admit]),
            });
        }
        let tag = if vs[i].p_acquired > 0.5 {
            format!("  ward {:.0}%", 100.0 * vs[i].p_acquired)
        } else if vs[i].p_imported > 0.5 {
            format!("  import {:.0}%", 100.0 * vs[i].p_imported)
        } else {
            String::new()
        };
        o.push_str(&format!("{:<10} {}{}\n", pt.id, line.trim_end(), tag));
    }
    if rows.len() > max_rows {
        o.push_str(&format!(
            "… {} more stays (narrow the window with --from/--to)\n",
            rows.len() - max_rows
        ));
    }
    // Expected number of carriers per day.
    let spark = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'];
    let load: Vec<f64> = (from..=to)
        .map(|d| w.days[d].present.iter().map(|&i| vs[i].marg[d - w.patients[i].admit]).sum())
        .collect();
    let mx = load.iter().cloned().fold(1e-9, f64::max);
    let line: String = load
        .iter()
        .map(|v| spark[((v / mx) * 7.0).round().clamp(0.0, 7.0) as usize])
        .collect();
    o.push_str(&format!(
        "\n{:<10} {}  (expected carriers on the ward, peak {:.1})\n",
        "carriers", line, mx
    ));
    o
}

pub fn scenario_table(rs: &[ScenarioResult]) -> String {
    let mut o = String::from("policy                                                            acq/1000 pd  90% range      from pts  swabs/1000pd  iso-days/1000pd   R_A\n");
    o.push_str("----------------------------------------------------------------  -----------  -------------  --------  ------------  ---------------  -----\n");
    for r in rs {
        o.push_str(&format!(
            "{:<64}  {:>11.2}  {:>5.2} – {:<5.2}  {:>7.0}%  {:>12.0}  {:>15.0}  {:>5.2}\n",
            r.policy.name,
            r.rate.0,
            r.rate.1,
            r.rate.2,
            100.0 * r.cross_share,
            r.swabs_per_1000,
            r.iso_per_1000,
            r.ward_r
        ));
    }
    o
}

pub fn plan_table(rows: &[PlanRow], days: usize) -> String {
    let mut o = format!("Cost over the record's {days} days (mean over replications, common random numbers)\n\n");
    o.push_str("policy                                        mean cost   acquisitions  reps  cost − best other (95% MCB)   verdict\n");
    o.push_str(
        "--------------------------------------------  ----------  ------------  ----  ---------------------------  --------------\n",
    );
    for r in rows {
        let mcb = if r.mcb.0.is_nan() {
            "—".to_string()
        } else {
            format!("[{:.0}, {:.0}]", r.mcb.0, r.mcb.1)
        };
        o.push_str(&format!(
            "{:<44}  {:>10.0}  {:>12.2}  {:>4}  {:<27}  {}\n",
            r.policy.name, r.mean_cost, r.mean_acq, r.reps, mcb, r.status
        ));
    }
    o
}

pub fn alarm_text(w: &Ward, a: &AlarmResult) -> String {
    let mut o = String::new();
    if a.windows.is_empty() {
        return "The record is too short for an outbreak scan (needs at least 35 days).\n".into();
    }
    o.push_str("window start   beta multiplier   2·log LR\n");
    for win in &a.windows {
        let bar = "#".repeat((win.llr * 2.0).round().clamp(0.0, 40.0) as usize);
        o.push_str(&format!(
            "{:<13}  {:>15.2}  {:>9.2}  {}\n",
            w.label(win.start),
            win.gamma,
            win.llr,
            bar
        ));
    }
    if let Some(b) = &a.best {
        o.push_str(&format!(
            "\nScan statistic {:.2}: strongest evidence for transmission x{:.1} since {}.\nParametric bootstrap p-value {:.3} ({} replicate wards). {}\n",
            a.stat,
            b.gamma,
            w.label(b.start),
            a.p_value,
            a.boot,
            if a.p_value < 0.05 {
                "ALARM: transmission has stepped up."
            } else if a.p_value < 0.2 {
                "Not significant at the 5% level, but a weak signal: keep watching."
            } else {
                "No evidence that transmission has stepped up."
            }
        ));
    }
    o
}

// ---------------------------------------------------------------- HTML ---

const CSS: &str = r#":root{--paper:#f6f1e7;--ink:#1b1a17;--mute:#5d574c;--rule:#1b1a17;--hair:#cfc6b4;--red:#a3271d;--blue:#24466b;--fill:#ebe3d3}
@media (prefers-color-scheme:dark){:root{--paper:#16150f;--ink:#efe9dc;--mute:#b0a794;--rule:#efe9dc;--hair:#4a4537;--red:#e0705f;--blue:#8fb3dc;--fill:#262419}}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--paper);color:var(--ink);font-family:Georgia,"Iowan Old Style","Palatino Linotype",Palatino,"Times New Roman",serif;line-height:1.5}
.page{max-width:1120px;margin:0 auto;padding:16px}
.mast{border-top:6px double var(--rule);border-bottom:1px solid var(--rule);text-align:center;padding:10px 0 6px}
.mast h1{font-size:clamp(2rem,7vw,4.2rem);margin:0;letter-spacing:.02em;font-weight:700;font-variant:small-caps;line-height:1.05}
.dateline{display:flex;flex-wrap:wrap;justify-content:space-between;gap:6px;border-bottom:3px solid var(--rule);padding:4px 0;font-size:.8rem;text-transform:uppercase;letter-spacing:.08em;color:var(--mute)}
.lead h2{font-size:clamp(1.6rem,4.6vw,2.8rem);line-height:1.1;margin:18px 0 6px;font-weight:700}
.deck{font-style:italic;font-size:1.15rem;color:var(--mute);margin:0 0 12px}
.cols{column-count:3;column-gap:28px;column-rule:1px solid var(--hair)}
.cols p{margin:0 0 .8em;text-align:justify;hyphens:auto}
.cols p:first-child::first-letter{float:left;font-size:3.6em;line-height:.85;padding:4px 6px 0 0;font-weight:700;color:var(--red)}
.grid{display:grid;grid-template-columns:2fr 1fr;gap:28px;margin-top:20px;border-top:1px solid var(--rule);padding-top:14px}
.grid>*{min-width:0}
h3{font-variant:small-caps;letter-spacing:.04em;font-size:1.25rem;margin:0 0 6px;border-bottom:1px solid var(--hair)}
figure{margin:0 0 18px}figcaption{font-size:.85rem;color:var(--mute);font-style:italic;margin-top:4px}
svg{width:100%;height:auto;display:block}
.pull{border-top:3px solid var(--rule);border-bottom:1px solid var(--rule);padding:10px 0;margin:0 0 16px;font-size:1.35rem;line-height:1.25;font-style:italic}
.pull b{display:block;font-style:normal;font-size:2.6rem;color:var(--red);line-height:1}
table{border-collapse:collapse;width:100%;font-size:.85rem}
th,td{text-align:left;padding:4px 6px;border-bottom:1px solid var(--hair);vertical-align:top}
th{font-variant:small-caps;letter-spacing:.03em;border-bottom:1px solid var(--rule)}
td.n,th.n{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
.scroll{overflow-x:auto;-webkit-overflow-scrolling:touch}.wide svg{min-width:620px}.scroll td,.scroll th{white-space:nowrap}
.box{background:var(--fill);padding:12px 14px;font-size:.9rem}
.box p{margin:0 0 .6em}
.alarm{color:var(--red);font-weight:700}
footer{border-top:6px double var(--rule);margin-top:26px;padding-top:8px;font-size:.8rem;color:var(--mute)}
.ax{fill:var(--mute);font-size:11px;font-family:Georgia,serif}.ln{stroke:var(--ink);fill:none}.hair{stroke:var(--hair)}
.red{fill:var(--red)}.redl{stroke:var(--red);fill:none}.blue{fill:var(--blue)}.bluel{stroke:var(--blue)}.inkf{fill:var(--ink)}
@media (max-width:900px){.cols{column-count:2}.grid{grid-template-columns:1fr}}
@media (max-width:560px){.cols{column-count:1}.dateline{justify-content:center}}
"#;

fn svg_profile(curve: &[(f64, f64)], beta: f64) -> String {
    let (w, h, l, r, t, b) = (520.0, 240.0, 46.0, 12.0, 12.0, 34.0);
    let pts: Vec<(f64, f64)> = curve.iter().filter(|c| c.1 <= 8.0 && c.0 > 0.0).map(|c| (c.0.ln(), c.1)).collect();
    if pts.len() < 2 {
        return String::new();
    }
    let x0 = pts.iter().map(|p| p.0).fold(f64::INFINITY, f64::min);
    let x1 = pts.iter().map(|p| p.0).fold(f64::NEG_INFINITY, f64::max).max(x0 + 1e-6);
    let sx = |x: f64| l + (x - x0) / (x1 - x0) * (w - l - r);
    let sy = |y: f64| t + (y / 8.0) * (h - t - b);
    let mut s = format!("<svg viewBox=\"0 0 {w} {h}\" role=\"img\" aria-label=\"Profile likelihood for the transmission rate\">");
    for y in [0.0, 2.0, 4.0, 6.0, 8.0] {
        s.push_str(&format!("<line class=\"hair\" x1=\"{l}\" x2=\"{}\" y1=\"{:.1}\" y2=\"{:.1}\"/><text class=\"ax\" x=\"{}\" y=\"{:.1}\" text-anchor=\"end\">{y}</text>", w - r, sy(y), sy(y), l - 6.0, sy(y) + 4.0));
    }
    let crit = 1.920_729;
    s.push_str(&format!(
        "<line class=\"redl\" stroke-dasharray=\"4 3\" x1=\"{l}\" x2=\"{}\" y1=\"{:.1}\" y2=\"{:.1}\"/>",
        w - r,
        sy(crit),
        sy(crit)
    ));
    let path: Vec<String> = pts.iter().map(|p| format!("{:.1},{:.1}", sx(p.0), sy(p.1))).collect();
    s.push_str(&format!(
        "<polyline class=\"ln\" stroke-width=\"2\" points=\"{}\"/>",
        path.join(" ")
    ));
    s.push_str(&format!(
        "<circle class=\"red\" cx=\"{:.1}\" cy=\"{:.1}\" r=\"4\"/>",
        sx(beta.ln()),
        sy(0.0)
    ));
    for k in 0..5 {
        let x = x0 + (x1 - x0) * k as f64 / 4.0;
        let anchor = ["start", "middle", "middle", "middle", "end"][k];
        s.push_str(&format!(
            "<text class=\"ax\" x=\"{:.1}\" y=\"{}\" text-anchor=\"{anchor}\">{}</text>",
            sx(x),
            h - 14.0,
            sig(x.exp())
        ));
    }
    s.push_str(&format!(
        "<text class=\"ax\" x=\"{:.1}\" y=\"{}\" text-anchor=\"middle\">transmission rate beta (log scale)</text>",
        (l + w - r) / 2.0,
        h - 1.0
    ));
    s.push_str("</svg>");
    s
}

fn svg_timeline(w: &Ward, vs: &[Verdict], max_rows: usize) -> String {
    let n = w.patients.len().min(max_rows);
    let start = w.patients.len() - n; // the most recent stays
    let first_day = w.patients[start].admit;
    let days = w.n_days() - first_day;
    let (lw, cw, rh, top) = (54.0, (900.0 / days as f64).clamp(2.0, 14.0), 9.0, 18.0);
    let width = lw + cw * days as f64 + 8.0;
    let height = top + rh * n as f64 + 6.0;
    let mut s = format!(
        "<svg viewBox=\"0 0 {width:.0} {height:.0}\" role=\"img\" aria-label=\"Ward timeline: chance each patient is colonised each day\">"
    );
    for d in (0..days).step_by(14) {
        let x = lw + cw * d as f64;
        s.push_str(&format!("<line class=\"hair\" x1=\"{x:.1}\" x2=\"{x:.1}\" y1=\"{}\" y2=\"{height:.0}\"/><text class=\"ax\" x=\"{x:.1}\" y=\"11\">{}</text>", top - 4.0, esc(&w.label(first_day + d))));
    }
    for (row, i) in (start..w.patients.len()).enumerate() {
        let pt = &w.patients[i];
        let y = top + rh * row as f64;
        if n <= 70 {
            s.push_str(&format!(
                "<text class=\"ax\" x=\"0\" y=\"{:.1}\" font-size=\"8\">{}</text>",
                y + 7.0,
                esc(&pt.id)
            ));
        }
        for d in pt.admit..=pt.discharge {
            let p = vs[i].marg[d - pt.admit];
            let x = lw + cw * (d - first_day) as f64;
            s.push_str(&format!(
                "<rect class=\"red\" x=\"{x:.1}\" y=\"{y:.1}\" width=\"{:.2}\" height=\"{:.1}\" fill-opacity=\"{:.2}\"/>",
                cw.max(1.0),
                rh - 1.5,
                0.06 + 0.94 * p
            ));
        }
        for &(d, pos) in &pt.tests {
            let x = lw + cw * (d - first_day) as f64 + cw / 2.0;
            if pos {
                s.push_str(&format!(
                    "<circle class=\"inkf\" cx=\"{x:.1}\" cy=\"{:.1}\" r=\"2.6\"/>",
                    y + rh / 2.0 - 0.7
                ));
            } else {
                s.push_str(&format!(
                    "<circle class=\"bluel\" fill=\"none\" cx=\"{x:.1}\" cy=\"{:.1}\" r=\"2.2\"/>",
                    y + rh / 2.0 - 0.7
                ));
            }
        }
    }
    s.push_str("</svg>");
    s
}

fn svg_forest(rs: &[ScenarioResult]) -> String {
    let n = rs.len();
    let (w, l, r, rh, top) = (620.0, 250.0, 16.0, 22.0, 10.0);
    let h = top + rh * n as f64 + 30.0;
    let mx = rs.iter().map(|x| x.rate.2).fold(1e-9, f64::max) * 1.08;
    let sx = |v: f64| l + v / mx * (w - l - r);
    let mut s =
        format!("<svg viewBox=\"0 0 {w} {h:.0}\" role=\"img\" aria-label=\"Acquisitions per 1000 patient-days under each policy\">");
    for k in 0..=4 {
        let v = mx * k as f64 / 4.0;
        s.push_str(&format!("<line class=\"hair\" x1=\"{:.1}\" x2=\"{:.1}\" y1=\"{top}\" y2=\"{:.1}\"/><text class=\"ax\" x=\"{:.1}\" y=\"{:.1}\" text-anchor=\"middle\">{:.1}</text>", sx(v), sx(v), h - 22.0, sx(v), h - 8.0, v));
    }
    for (k, x) in rs.iter().enumerate() {
        let y = top + rh * k as f64 + rh / 2.0;
        let name: String = x.policy.name.chars().take(44).collect();
        s.push_str(&format!("<text class=\"ax\" x=\"0\" y=\"{:.1}\">{}</text>", y + 4.0, esc(&name)));
        s.push_str(&format!(
            "<line class=\"ln\" stroke-width=\"1.5\" x1=\"{:.1}\" x2=\"{:.1}\" y1=\"{y:.1}\" y2=\"{y:.1}\"/>",
            sx(x.rate.1),
            sx(x.rate.2)
        ));
        s.push_str(&format!(
            "<rect class=\"{}\" x=\"{:.1}\" y=\"{:.1}\" width=\"8\" height=\"8\"/>",
            if k == 0 { "red" } else { "inkf" },
            sx(x.rate.0) - 4.0,
            y - 4.0
        ));
    }
    s.push_str("</svg>");
    s
}

fn svg_alarm(w: &Ward, a: &AlarmResult) -> String {
    if a.windows.is_empty() {
        return String::new();
    }
    let (wd, h, l, b) = (520.0, 200.0, 36.0, 30.0);
    let n = a.windows.len();
    let mx = a.windows.iter().map(|x| x.llr).fold(4.0, f64::max);
    let bw = (wd - l - 8.0) / n as f64;
    let sy = |v: f64| (h - b) - v / mx * (h - b - 10.0);
    let mut s = format!(
        "<svg viewBox=\"0 0 {wd} {h}\" role=\"img\" aria-label=\"Outbreak scan: evidence for stepped-up transmission by window start\">"
    );
    for (k, win) in a.windows.iter().enumerate() {
        let x = l + bw * k as f64;
        let cls = if a.best.as_ref().is_some_and(|bst| bst.start == win.start) {
            "red"
        } else {
            "inkf"
        };
        s.push_str(&format!(
            "<rect class=\"{cls}\" x=\"{:.1}\" y=\"{:.1}\" width=\"{:.1}\" height=\"{:.1}\"/>",
            x + 1.0,
            sy(win.llr),
            (bw - 2.0).max(1.0),
            (h - b) - sy(win.llr)
        ));
        if k % ((n / 5).max(1)) == 0 {
            s.push_str(&format!(
                "<text class=\"ax\" x=\"{:.1}\" y=\"{}\">{}</text>",
                x,
                h - 12.0,
                esc(&w.label(win.start))
            ));
        }
    }
    let q95 = crate::numeric::quantile(&a.null_stats, 0.95);
    if q95.is_finite() {
        s.push_str(&format!("<line class=\"redl\" stroke-dasharray=\"4 3\" x1=\"{l}\" x2=\"{}\" y1=\"{:.1}\" y2=\"{:.1}\"/><text class=\"ax\" x=\"{}\" y=\"{:.1}\">95% of no-outbreak wards stay below</text>", wd - 6.0, sy(q95), sy(q95), l + 4.0, sy(q95) - 4.0));
    }
    s.push_str(&format!(
        "<line class=\"ln\" x1=\"{l}\" x2=\"{}\" y1=\"{:.1}\" y2=\"{:.1}\"/>",
        wd - 6.0,
        h - b,
        h - b
    ));
    s.push_str("</svg>");
    s
}

pub struct HtmlInput<'a> {
    pub summary: Summary<'a>,
    pub curve: &'a [(f64, f64)],
    pub verdicts: &'a [Verdict],
    pub scenarios: &'a [ScenarioResult],
    pub alarm: Option<&'a AlarmResult>,
}

pub fn html(inp: &HtmlInput) -> String {
    let s = &inp.summary;
    let w = s.ward;
    let p = s.fit.params;
    let hash = base64(&sha256(CSS.as_bytes()));
    let csp = format!("default-src 'none'; style-src 'sha256-{hash}'; img-src 'none'; base-uri 'none'; form-action 'none'");
    let hosp48 = inp.verdicts.iter().filter(|v| v.rule48 == Rule48::HospitalOnset).count();
    let disagree = inp
        .verdicts
        .iter()
        .filter(|v| {
            matches!(
                (v.rule48, v.p_acquired > v.p_imported),
                (Rule48::HospitalOnset, false) | (Rule48::Imported, true)
            )
        })
        .count();
    let mut o = String::new();
    o.push_str("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">");
    o.push_str(&format!(
        "<meta http-equiv=\"Content-Security-Policy\" content=\"{csp}\"><meta name=\"referrer\" content=\"no-referrer\">"
    ));
    o.push_str("<title>Swabtrail ward report</title><style>");
    o.push_str(CSS);
    o.push_str("</style></head><body><div class=\"page\">");
    o.push_str("<header class=\"mast\"><h1>The Ward Ledger</h1></header>");
    o.push_str(&format!(
        "<div class=\"dateline\"><span>Swabtrail transmission report</span><span>{} – {}</span><span>{} stays · {} swabs</span></div>",
        esc(&w.label(0)),
        esc(&w.label(w.n_days() - 1)),
        w.patients.len(),
        w.n_tests()
    ));
    let share = 100.0 * s.cross_share;
    o.push_str(&format!(
        "<section class=\"lead\"><h2>{:.0}% of the carriers picked up on this ward caught it from other patients</h2><p class=\"deck\">Background sources account for between {:.0}% and {:.0}% (95% range).</p><p class=\"deck\">About {:.1} acquisitions are expected over the period. Each unrecognised carrier causes {:.2} more, directly.</p>",
        share,
        100.0 * s.background_range.0,
        100.0 * s.background_range.1,
        s.expected_acq,
        s.ward_r
    ));
    o.push_str(&format!(
        "<div class=\"cols\"><p>Over {} days the ward admitted {} patients ({} patient-days) and took {} screening swabs. Fitting a daily transmission model to every swab result, {} estimates that {:.1}% of patients arrived already carrying the organism and that each carrier on the ward adds a {:.4} daily chance of acquisition to every other patient (95% profile interval {}).</p>\
<p>The background chance, from sources other than patients on the ward, is {} per patient-day. Together these explain about {:.1} acquisitions on the ward, {:.0}% of them from patient-to-patient spread. The ward reproduction number R<sub>A</sub> is {:.2}: {}.</p>\
<p>The usual rule — a first positive swab more than 48 hours after admission counts as hospital-onset — labels {} patients hospital-onset. {}</p></div></section>",
        w.n_days(),
        w.patients.len(),
        w.patient_days(),
        w.n_tests(),
        "Swabtrail",
        100.0 * p.phi,
        p.beta,
        esc(&interval_text(s.beta_ci)),
        if s.fit.at_bound[1] {
            match s.alpha_ci {
                Some(iv) => format!("effectively zero (95% upper bound {})", sig(iv.hi)),
                None => "effectively zero".to_string(),
            }
        } else {
            sig(p.alpha)
        },
        s.expected_acq,
        share,
        s.ward_r,
        if s.ward_r < 1.0 { "spread on the ward dies out on its own, but every carrier still seeds new ones" } else { "spread can sustain itself on this ward" },
        hosp48,
        if disagree == 0 {
            format!("Here the model agrees with it for every carrier; its advantage is in the {:.1} acquisitions it expects among patients who were never caught by a swab, which the rule cannot see.", (s.expected_acq - hosp48 as f64).max(0.0))
        } else {
            format!("The model disagrees with it for {disagree} patients: a swab misses about {:.0}% of carriers, so a late first positive can be a carrier the admission swab missed, and an early one can be a fast acquisition.", 100.0 * (1.0 - p.sens))
        }
    ));
    o.push_str("<div class=\"grid\"><div>");
    o.push_str(&format!("<figure><h3>Who carried it, day by day</h3><div class=\"scroll wide\">{}</div><figcaption>Each row is a stay (the most recent 90). Shading is the chance the patient is colonised that day; filled dots are positive swabs, rings negative ones.</figcaption></figure>", svg_timeline(w, inp.verdicts, 90)));
    o.push_str(&format!("<figure><h3>What would change it</h3><div class=\"scroll wide\">{}</div><figcaption>The real admissions replayed under each policy, with parameter uncertainty: acquisitions per 1000 patient-days (square: mean; line: 90% range). Top row is current practice.</figcaption></figure>", svg_forest(inp.scenarios)));
    o.push_str("</div><aside>");
    o.push_str(&format!(
        "<div class=\"pull\"><b>{:.2}</b>ward reproduction number: acquisitions caused directly by one carrier</div>",
        s.ward_r
    ));
    o.push_str(&format!("<figure><h3>How sure is the transmission rate?</h3>{}<figcaption>Profile log-likelihood drop; the dashed line marks the 95% interval.</figcaption></figure>", svg_profile(inp.curve, p.beta)));
    if let Some(a) = inp.alarm {
        o.push_str(&format!(
            "<figure><h3>Is an outbreak under way?</h3>{}<figcaption>Evidence that transmission rose from each start date to the end (2·log likelihood ratio). <span class=\"{}\">Bootstrap p = {:.3}</span> from {} simulated wards.</figcaption></figure>",
            svg_alarm(w, a),
            if a.p_value < 0.05 { "alarm" } else { "" },
            a.p_value,
            a.boot
        ));
    }
    o.push_str("</aside></div>");
    o.push_str("<section><h3>Carriers and where they picked it up</h3><div class=\"scroll\"><table><thead><tr><th>Patient</th><th>Stay</th><th class=\"n\">P(brought in)</th><th class=\"n\">P(ward)</th><th class=\"n\">P(from a patient)</th><th>48-hour rule</th></tr></thead><tbody>");
    let mut vs: Vec<&Verdict> = inp
        .verdicts
        .iter()
        .filter(|v| v.rule48 != Rule48::NeverPositive || v.p_acquired > 0.2)
        .collect();
    vs.sort_by(|a, b| b.p_acquired.total_cmp(&a.p_acquired));
    for v in vs.iter().take(30) {
        let pt = &w.patients[v.patient];
        o.push_str(&format!(
            "<tr><td>{}</td><td>{} → {}</td><td class=\"n\">{:.2}</td><td class=\"n\">{:.2}</td><td class=\"n\">{:.2}</td><td>{}</td></tr>",
            esc(&pt.id),
            esc(&w.label(pt.admit)),
            esc(&w.label(pt.discharge)),
            v.p_imported,
            v.p_acquired,
            v.p_cross,
            rule_text(v.rule48)
        ));
    }
    o.push_str("</tbody></table></div></section>");
    o.push_str("<section class=\"grid\"><div><h3>Policies compared</h3><div class=\"scroll\"><table><thead><tr><th>Policy</th><th class=\"n\">Acq / 1000 pd</th><th class=\"n\">90% range</th><th class=\"n\">Swabs / 1000 pd</th><th class=\"n\">R<sub>A</sub></th></tr></thead><tbody>");
    for r in inp.scenarios {
        o.push_str(&format!(
            "<tr><td>{}</td><td class=\"n\">{:.2}</td><td class=\"n\">{:.2} – {:.2}</td><td class=\"n\">{:.0}</td><td class=\"n\">{:.2}</td></tr>",
            esc(&r.policy.name),
            r.rate.0,
            r.rate.1,
            r.rate.2,
            r.swabs_per_1000,
            r.ward_r
        ));
    }
    o.push_str("</tbody></table></div></div><div class=\"box\"><h3>How to read this</h3><p>The model treats colonisation as hidden: swabs miss carriers, and isolation reduces but does not stop spread. Numbers are estimates with uncertainty, not verdicts on individual staff or patients.</p><p>It assumes carriage lasts the whole stay, a well-mixed ward and perfect swab specificity. Clinical judgement and local infection-prevention policy come first.</p></div></section>");
    o.push_str(&format!(
        "<footer>Made by Swabtrail · {} · Fitted with the {} · No scripts, no remote resources, strict Content-Security-Policy.</footer>",
        esc(&format!(
            "phi {:.3}, alpha {:.5}, beta {:.4}, sens {:.2}, rho {:.2}",
            p.phi, p.alpha, p.beta, p.sens, s.fit.spec.rho
        )),
        s.fit.spec.engine.name()
    ));
    o.push_str("</div></body></html>\n");
    o
}
