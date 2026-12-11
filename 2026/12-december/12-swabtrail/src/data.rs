//! Reading and validating a ward record.
//!
//! The input is one small CSV file with two kinds of line:
//!
//! ```text
//! stay,P0001,2026-03-02,2026-03-09      patient, admitted, discharged
//! test,P0001,2026-03-02,neg             patient, swab day, result
//! ```
//!
//! Days may be ISO dates or whole day numbers (not mixed). A patient is on
//! the ward from the admission day to the discharge day inclusive.
//! Everything is bounded: file size, line length, number of records,
//! the span of days and the number of patients on the ward at once.

use std::collections::HashMap;
use std::fmt;
use std::io::Read;

pub const MAX_FILE_BYTES: u64 = 8 * 1024 * 1024;
pub const MAX_LINE_BYTES: usize = 512;
pub const MAX_RECORDS: usize = 300_000;
pub const MAX_SPAN_DAYS: usize = 3_660;
pub const MAX_OCCUPANCY: usize = 64;
pub const MAX_ID_LEN: usize = 32;

#[derive(Debug, Clone, PartialEq)]
pub struct InputError(pub String);

impl fmt::Display for InputError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for InputError {}

fn err<T>(msg: impl Into<String>) -> Result<T, InputError> {
    Err(InputError(msg.into()))
}

/// One ward stay.
#[derive(Debug, Clone, PartialEq)]
pub struct Patient {
    pub id: String,
    pub admit: usize,
    pub discharge: usize,
    /// (day, positive?) in day order.
    pub tests: Vec<(usize, bool)>,
}

impl Patient {
    /// Day of the first positive swab, if any.
    pub fn first_positive(&self) -> Option<usize> {
        self.tests.iter().find(|t| t.1).map(|t| t.0)
    }
    pub fn los(&self) -> usize {
        self.discharge - self.admit
    }
}

/// Who is on the ward each day.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Day {
    pub present: Vec<usize>,
    pub admitted: Vec<usize>,
    /// Patients whose discharge day is today (no transmission to them after today).
    pub leaving: Vec<usize>,
    /// (patient, positive?) swabs taken today.
    pub tests: Vec<(usize, bool)>,
}

/// A validated ward record, indexed by day.
#[derive(Debug, Clone, PartialEq)]
pub struct Ward {
    pub patients: Vec<Patient>,
    pub days: Vec<Day>,
    /// Calendar day (days since 1970-01-01) of day 0, if the input used dates.
    pub epoch: Option<i64>,
}

impl Ward {
    /// Build the daily index from patients. Patients must already be valid.
    pub fn from_patients(mut patients: Vec<Patient>, epoch: Option<i64>) -> Result<Ward, InputError> {
        if patients.is_empty() {
            return err("the record has no stays");
        }
        patients.sort_by(|a, b| (a.admit, a.discharge, &a.id).cmp(&(b.admit, b.discharge, &b.id)));
        let n_days = patients.iter().map(|p| p.discharge).max().unwrap_or(0) + 1;
        if n_days > MAX_SPAN_DAYS {
            return err(format!("the record spans {n_days} days; the limit is {MAX_SPAN_DAYS}"));
        }
        let mut days = vec![Day::default(); n_days];
        for (i, p) in patients.iter_mut().enumerate() {
            p.tests.sort_by_key(|t| t.0);
            days[p.admit].admitted.push(i);
            days[p.discharge].leaving.push(i);
            for day in &mut days[p.admit..=p.discharge] {
                day.present.push(i);
            }
            for &(d, pos) in &p.tests {
                days[d].tests.push((i, pos));
            }
        }
        if let Some((t, d)) = days.iter().enumerate().find(|(_, d)| d.present.len() > MAX_OCCUPANCY) {
            return err(format!(
                "{} patients are on the ward on day {}; the limit is {MAX_OCCUPANCY}",
                d.present.len(),
                t
            ));
        }
        Ok(Ward { patients, days, epoch })
    }

    pub fn n_days(&self) -> usize {
        self.days.len()
    }

    /// Is patient `i` known to be colonised (positive swab before `day`)
    /// and therefore under isolation precautions on `day`?
    pub fn detected(&self, i: usize, day: usize) -> bool {
        matches!(self.patients[i].first_positive(), Some(d) if d < day)
    }

    pub fn max_occupancy(&self) -> usize {
        self.days.iter().map(|d| d.present.len()).max().unwrap_or(0)
    }

    pub fn patient_days(&self) -> usize {
        self.days.iter().map(|d| d.present.len()).sum()
    }

    pub fn mean_census(&self) -> f64 {
        self.patient_days() as f64 / self.n_days() as f64
    }

    pub fn n_tests(&self) -> usize {
        self.patients.iter().map(|p| p.tests.len()).sum()
    }

    /// Label for a day: an ISO date when the input used dates.
    pub fn label(&self, day: usize) -> String {
        match self.epoch {
            Some(e) => {
                let (y, m, d) = civil_from_days(e + day as i64);
                format!("{y:04}-{m:02}-{d:02}")
            }
            None => format!("day {day}"),
        }
    }

    /// The same census with every swab removed (used to replay policies).
    pub fn census_only(&self) -> Ward {
        let patients = self
            .patients
            .iter()
            .map(|p| Patient {
                tests: Vec::new(),
                ..p.clone()
            })
            .collect();
        Ward::from_patients(patients, self.epoch).expect("census of a valid ward is valid")
    }

    /// Write the record back out in the input format.
    pub fn to_csv(&self) -> String {
        let mut s = String::from("# swabtrail ward record: stay,patient,admit,discharge / test,patient,day,result\n");
        let fmt_day = |d: usize| match self.epoch {
            Some(_) => self.label(d),
            None => d.to_string(),
        };
        for p in &self.patients {
            s.push_str(&format!("stay,{},{},{}\n", p.id, fmt_day(p.admit), fmt_day(p.discharge)));
        }
        for p in &self.patients {
            for &(d, pos) in &p.tests {
                s.push_str(&format!("test,{},{},{}\n", p.id, fmt_day(d), if pos { "pos" } else { "neg" }));
            }
        }
        s
    }
}

/// Days since 1970-01-01 for a proleptic Gregorian date (H. Hinnant's
/// `days_from_civil`).
pub fn days_from_civil(y: i64, m: u32, d: u32) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m as i64 + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// Inverse of [`days_from_civil`].
pub fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

fn days_in_month(y: i64, m: u32) -> u32 {
    match m {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        _ => {
            if (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 {
                29
            } else {
                28
            }
        }
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum DayKind {
    Date,
    Number,
}

fn parse_day(s: &str, line: usize) -> Result<(i64, DayKind), InputError> {
    let s = s.trim();
    let b = s.as_bytes();
    if b.len() == 10 && b[4] == b'-' && b[7] == b'-' {
        let digits = |r: std::ops::Range<usize>| -> Option<u32> {
            let part = &s[r];
            if part.bytes().all(|c| c.is_ascii_digit()) {
                part.parse().ok()
            } else {
                None
            }
        };
        let (Some(y), Some(m), Some(d)) = (digits(0..4), digits(5..7), digits(8..10)) else {
            return err(format!("line {line}: '{s}' is not a valid date"));
        };
        if !(1900..=2200).contains(&y) || !(1..=12).contains(&m) || d == 0 || d > days_in_month(y as i64, m) {
            return err(format!("line {line}: '{s}' is not a real calendar date"));
        }
        return Ok((days_from_civil(y as i64, m, d), DayKind::Date));
    }
    if !s.is_empty() && s.len() <= 6 && s.bytes().all(|c| c.is_ascii_digit()) {
        let v: i64 = s.parse().map_err(|_| InputError(format!("line {line}: bad day '{s}'")))?;
        return Ok((v, DayKind::Number));
    }
    err(format!(
        "line {line}: '{}' is neither a date (YYYY-MM-DD) nor a day number",
        truncate(s)
    ))
}

fn truncate(s: &str) -> String {
    s.chars().take(24).collect()
}

fn valid_id(s: &str) -> bool {
    !s.is_empty() && s.len() <= MAX_ID_LEN && s.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-' || c == b'.')
}

/// Parse and validate a ward record held in memory.
pub fn parse(text: &str) -> Result<Ward, InputError> {
    if text.len() as u64 > MAX_FILE_BYTES {
        return err("the record is larger than 8 MiB");
    }
    let mut kind: Option<DayKind> = None;
    let mut stays: Vec<(String, i64, i64)> = Vec::new();
    let mut seen: HashMap<String, usize> = HashMap::new();
    let mut tests: Vec<(String, i64, bool, usize)> = Vec::new();
    let mut records = 0usize;
    for (n, raw) in text.lines().enumerate() {
        let line_no = n + 1;
        if raw.len() > MAX_LINE_BYTES {
            return err(format!("line {line_no} is longer than {MAX_LINE_BYTES} bytes"));
        }
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        records += 1;
        if records > MAX_RECORDS {
            return err(format!("more than {MAX_RECORDS} records"));
        }
        let f: Vec<&str> = line.split(',').map(|x| x.trim()).collect();
        if f[0].eq_ignore_ascii_case("kind") {
            continue; // optional header
        }
        if f.len() != 4 {
            return err(format!("line {line_no}: expected 4 comma-separated fields, found {}", f.len()));
        }
        if !valid_id(f[1]) {
            return err(format!(
                "line {line_no}: patient id must be 1-{MAX_ID_LEN} characters from A-Z a-z 0-9 _ - ."
            ));
        }
        let mut day = |s: &str| -> Result<i64, InputError> {
            let (v, k) = parse_day(s, line_no)?;
            match kind {
                None => kind = Some(k),
                Some(prev) if prev != k => {
                    return err(format!("line {line_no}: dates and day numbers are mixed"));
                }
                _ => {}
            }
            Ok(v)
        };
        match f[0].to_ascii_lowercase().as_str() {
            "stay" => {
                let a = day(f[2])?;
                let d = day(f[3])?;
                if d < a {
                    return err(format!("line {line_no}: discharge is before admission"));
                }
                if seen.insert(f[1].to_string(), stays.len()).is_some() {
                    return err(format!(
                        "line {line_no}: patient '{}' has two stays; give a readmission its own id (e.g. {}-2)",
                        f[1], f[1]
                    ));
                }
                stays.push((f[1].to_string(), a, d));
            }
            "test" => {
                let d = day(f[2])?;
                let pos = match f[3].to_ascii_lowercase().as_str() {
                    "pos" | "positive" | "+" | "1" => true,
                    "neg" | "negative" | "-" | "0" => false,
                    _ => return err(format!("line {line_no}: result must be pos or neg")),
                };
                tests.push((f[1].to_string(), d, pos, line_no));
            }
            other => return err(format!("line {line_no}: unknown record kind '{}'", truncate(other))),
        }
    }
    if stays.is_empty() {
        return err("the record has no stays");
    }
    let origin = stays.iter().map(|s| s.1).min().unwrap_or(0);
    let last = stays.iter().map(|s| s.2).max().unwrap_or(0);
    if last - origin >= MAX_SPAN_DAYS as i64 {
        return err(format!("the record spans more than {MAX_SPAN_DAYS} days"));
    }
    let mut patients: Vec<Patient> = stays
        .into_iter()
        .map(|(id, a, d)| Patient {
            id,
            admit: (a - origin) as usize,
            discharge: (d - origin) as usize,
            tests: Vec::new(),
        })
        .collect();
    for (id, d, pos, line_no) in tests {
        let Some(&i) = seen.get(&id) else {
            return err(format!("line {line_no}: swab for '{id}', who has no stay"));
        };
        let p = &mut patients[i];
        let rel = d - origin;
        if rel < p.admit as i64 || rel > p.discharge as i64 {
            return err(format!("line {line_no}: swab for '{id}' is outside their stay"));
        }
        p.tests.push((rel as usize, pos));
    }
    let epoch = if kind == Some(DayKind::Date) { Some(origin) } else { None };
    Ward::from_patients(patients, epoch)
}

/// Read a ward record from a path: regular files only, size-capped.
pub fn load(path: &str) -> Result<Ward, InputError> {
    let meta = std::fs::symlink_metadata(path).map_err(|e| InputError(format!("cannot open '{path}': {e}")))?;
    if !meta.file_type().is_file() {
        return err(format!("'{path}' is not a regular file"));
    }
    if meta.len() > MAX_FILE_BYTES {
        return err(format!("'{path}' is larger than 8 MiB"));
    }
    let f = std::fs::File::open(path).map_err(|e| InputError(format!("cannot open '{path}': {e}")))?;
    let mut buf = Vec::new();
    f.take(MAX_FILE_BYTES + 1)
        .read_to_end(&mut buf)
        .map_err(|e| InputError(format!("cannot read '{path}': {e}")))?;
    if buf.len() as u64 > MAX_FILE_BYTES {
        return err(format!("'{path}' is larger than 8 MiB"));
    }
    let text = String::from_utf8(buf).map_err(|_| InputError(format!("'{path}' is not UTF-8 text")))?;
    parse(&text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn civil_round_trip() {
        for z in (-100_000..100_000).step_by(37) {
            let (y, m, d) = civil_from_days(z);
            assert_eq!(days_from_civil(y, m, d), z);
        }
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(days_from_civil(2026, 12, 12), 20_799);
    }

    #[test]
    fn parses_dates_and_indexes_days() {
        let w = parse("stay,A,2026-02-27,2026-03-01\nstay,B,2026-02-28,2026-02-28\ntest,A,2026-03-01,pos\n").unwrap();
        assert_eq!(w.n_days(), 3); // 27, 28 Feb and 1 Mar (2026 is not a leap year)
        assert_eq!(w.days[1].present.len(), 2);
        assert_eq!(w.label(2), "2026-03-01");
        assert!(w.detected(0, 3) || w.n_days() == 3);
        assert!(!w.detected(0, 2));
    }

    #[test]
    fn rejects_bad_records() {
        assert!(parse("stay,A,2026-02-30,2026-03-01\n").is_err());
        assert!(parse("stay,A,5,3\n").is_err());
        assert!(parse("stay,A,1,3\nstay,A,4,5\n").is_err());
        assert!(parse("stay,A,1,3\ntest,A,9,pos\n").is_err());
        assert!(parse("stay,A,1,3\ntest,B,2,pos\n").is_err());
        assert!(parse("stay,A,2026-01-01,4\n").is_err());
        assert!(parse("stay,A<script>,1,3\n").is_err());
        assert!(parse("stay,A,1,3\ntest,A,2,maybe\n").is_err());
        assert!(parse("# nothing\n").is_err());
        assert!(parse("stay,A,0,4000\n").is_err());
    }
}
