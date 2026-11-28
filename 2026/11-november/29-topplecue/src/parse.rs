//! Reading a run description. Every value is checked and bounded.
//!
//! ```text
//! domino 4.8 0.75          # height and thickness, cm
//! pitch 1.6 4.5 2.4        # smallest, largest and preferred pitch, cm
//! push 4                   # starting kick, rad/s
//! tolerance 0.02           # seconds either side of a cue
//! loss 0                   # extra speed lost per impact (0 to 0.6)
//! calibrate 2.4 100 2.31   # or: measured seconds for 100 dominoes at 2.4 cm
//! segment trunk - 180
//! segment left trunk 90 cue 2.5
//! ```

use crate::physics::Domino;
use crate::plan::{Run, Segment};
use std::collections::HashMap;

pub const MAX_INPUT_BYTES: usize = 64 * 1024;
pub const MAX_LINES: usize = 600;
pub const MAX_SEGMENTS: usize = 64;
pub const MAX_DOMINOES: f64 = 60_000.0;

/// A measured line used to fit the impact loss.
#[derive(Debug, Clone, PartialEq)]
pub struct Calibration {
    pub pitch: f64,
    pub count: usize,
    pub seconds: f64,
}

#[derive(Debug, Clone)]
pub struct Parsed {
    pub run: Run,
    pub calibration: Option<Calibration>,
}

fn num(tok: Option<&str>, what: &str, lo: f64, hi: f64, line: usize) -> Result<f64, String> {
    let tok = tok.ok_or_else(|| format!("line {line}: missing {what}"))?;
    if tok.len() > 24 {
        return Err(format!("line {line}: {what} is too long"));
    }
    let v: f64 = tok.parse().map_err(|_| format!("line {line}: {what} is not a number"))?;
    if !v.is_finite() || v < lo || v > hi {
        return Err(format!("line {line}: {what} must be between {lo} and {hi}"));
    }
    Ok(v)
}

fn valid_name(s: &str) -> bool {
    !s.is_empty() && s.len() <= 32 && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_') && s != "-"
}

pub fn parse(text: &str) -> Result<Parsed, String> {
    if text.len() > MAX_INPUT_BYTES {
        return Err(format!("input is larger than {MAX_INPUT_BYTES} bytes"));
    }
    if text.contains('\0') {
        return Err("input contains a NUL byte".into());
    }
    let (mut height, mut thickness) = (0.048, 0.0075);
    let (mut pmin, mut pmax, mut prefer) = (None, None, None);
    let mut push = 4.0;
    let mut tolerance = 0.02;
    let mut loss = 0.0;
    let mut calibration = None;
    let mut segments: Vec<Segment> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::new();

    for (i, raw) in text.lines().enumerate() {
        let ln = i + 1;
        if ln > MAX_LINES {
            return Err(format!("more than {MAX_LINES} lines"));
        }
        let body = raw.split('#').next().unwrap_or("").trim();
        if body.is_empty() {
            continue;
        }
        let mut it = body.split_whitespace();
        let key = it.next().unwrap_or("");
        match key {
            "domino" => {
                if !segments.is_empty() {
                    return Err(format!("line {ln}: 'domino' must come before segments"));
                }
                height = num(it.next(), "height", 1.0, 100.0, ln)? / 100.0;
                thickness = num(it.next(), "thickness", 0.1, 20.0, ln)? / 100.0;
                if thickness > height / 2.0 {
                    return Err(format!("line {ln}: thickness must be at most half the height"));
                }
            }
            "pitch" => {
                let a = num(it.next(), "smallest pitch", 0.1, 200.0, ln)? / 100.0;
                let b = num(it.next(), "largest pitch", 0.1, 200.0, ln)? / 100.0;
                if a > b {
                    return Err(format!("line {ln}: smallest pitch is larger than largest"));
                }
                pmin = Some(a);
                pmax = Some(b);
                prefer = match it.next() {
                    Some(t) => Some(num(Some(t), "preferred pitch", 0.1, 200.0, ln)? / 100.0),
                    None => None,
                };
            }
            "push" => push = num(it.next(), "push", 0.5, 50.0, ln)?,
            "tolerance" => tolerance = num(it.next(), "tolerance", 0.0, 10.0, ln)?,
            "loss" => loss = num(it.next(), "loss", 0.0, 0.6, ln)?,
            "calibrate" => {
                let pitch = num(it.next(), "calibration pitch", 0.1, 200.0, ln)? / 100.0;
                let count = num(it.next(), "calibration count", 2.0, 5000.0, ln)?;
                if count.fract() != 0.0 {
                    return Err(format!("line {ln}: calibration count must be whole"));
                }
                let seconds = num(it.next(), "calibration seconds", 0.01, 600.0, ln)?;
                calibration = Some(Calibration {
                    pitch,
                    count: count as usize,
                    seconds,
                });
            }
            "segment" => {
                if segments.len() >= MAX_SEGMENTS {
                    return Err(format!("more than {MAX_SEGMENTS} segments"));
                }
                let name = it.next().ok_or_else(|| format!("line {ln}: missing segment name"))?;
                if !valid_name(name) {
                    return Err(format!("line {ln}: names use letters, digits, '-' and '_' (at most 32)"));
                }
                if index.contains_key(name) {
                    return Err(format!("line {ln}: segment '{name}' already defined"));
                }
                let parent_tok = it.next().ok_or_else(|| format!("line {ln}: missing parent"))?;
                let parent = if parent_tok == "-" {
                    if !segments.is_empty() {
                        return Err(format!("line {ln}: only the first segment may start the run"));
                    }
                    None
                } else {
                    if segments.is_empty() {
                        return Err(format!("line {ln}: the first segment must have parent '-'"));
                    }
                    Some(
                        *index
                            .get(parent_tok)
                            .ok_or_else(|| format!("line {ln}: parent '{parent_tok}' must be defined above"))?,
                    )
                };
                let length = num(it.next(), "length", 1.0, 10_000.0, ln)? / 100.0;
                let cue = match it.next() {
                    None => None,
                    Some("cue") => Some(num(it.next(), "cue", 0.0, 3600.0, ln)?),
                    Some(other) => return Err(format!("line {ln}: unexpected '{other}'")),
                };
                index.insert(name.to_string(), segments.len());
                segments.push(Segment {
                    name: name.to_string(),
                    parent,
                    length,
                    cue,
                });
            }
            _ => {
                let shown: String = key.chars().take(20).collect();
                return Err(format!("line {ln}: unknown keyword '{shown}'"));
            }
        }
        if let Some(extra) = it.next() {
            let shown: String = extra.chars().take(20).collect();
            return Err(format!("line {ln}: unexpected '{shown}'"));
        }
    }
    if segments.is_empty() {
        return Err("no segments".into());
    }
    let pmin = pmin.unwrap_or(thickness * 2.2);
    let pmax = pmax.unwrap_or(thickness + 0.8 * height);
    if pmin <= thickness * 1.05 {
        return Err("smallest pitch must be more than the domino's thickness".into());
    }
    if pmax - thickness >= 0.95 * height {
        return Err("largest pitch leaves a gap almost as tall as a domino; it would not topple".into());
    }
    let prefer = prefer.unwrap_or(0.5 * (pmin + pmax)).clamp(pmin, pmax);
    let total: f64 = segments.iter().map(|s| s.length / pmin).sum();
    if total > MAX_DOMINOES {
        return Err(format!("run could need more than {MAX_DOMINOES} dominoes"));
    }
    if let Some(c) = &calibration {
        if c.pitch <= thickness * 1.05 || c.pitch - thickness >= 0.95 * height {
            return Err("calibration pitch is outside what this domino can topple at".into());
        }
    }
    let run = Run {
        domino: Domino { height, thickness },
        pitch_min: pmin,
        pitch_max: pmax,
        prefer,
        push,
        loss,
        tolerance,
        segments,
    };
    Ok(Parsed { run, calibration })
}
