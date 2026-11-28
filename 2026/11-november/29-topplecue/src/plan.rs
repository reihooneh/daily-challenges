//! Choosing how many dominoes go in each segment so cues land on time.
//!
//! A run is a tree of segments: the root starts with a push at t = 0 and
//! each segment's last domino knocks the first domino of every child. A
//! segment of length `L` holding `n` dominoes has pitch `L / n`, and the
//! physics turns that into a travel time. Because `n` is an integer, every
//! segment offers a finite menu of travel times.
//!
//! The planner works backwards. For each segment it computes the set of
//! moments its wave may *finish* (its cue window intersected with the
//! moments every child may start), then the set of moments it may *start*
//! (that set shifted back by every travel time on the menu). Sets are kept
//! exactly, as sorted unions of closed intervals. The run is feasible when
//! the root may start at 0; a forward pass then picks a count per segment.
//! If no plan hits every cue within the tolerance, bisection finds the
//! smallest tolerance that works, which is the best worst-case timing.

use crate::physics::{simulate_line, Domino, PhysicsError, WaveTable, SETTLE_STEPS};

/// A union of disjoint closed intervals, sorted.
pub type Set = Vec<(f64, f64)>;

const WIDE: f64 = 1.0e9;
const SLACK: f64 = 1.0e-9;
/// Most intervals a set may hold before the planner refuses.
pub const MAX_INTERVALS: usize = 200_000;

#[derive(Debug, Clone, PartialEq)]
pub struct Segment {
    pub name: String,
    pub parent: Option<usize>,
    /// Length along the floor, metres.
    pub length: f64,
    /// Seconds after the push when this segment's last domino should fall.
    pub cue: Option<f64>,
}

#[derive(Debug, Clone)]
pub struct Run {
    pub domino: Domino,
    pub pitch_min: f64,
    pub pitch_max: f64,
    pub prefer: f64,
    pub push: f64,
    pub loss: f64,
    pub tolerance: f64,
    pub segments: Vec<Segment>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum PlanError {
    Physics(PhysicsError),
    NoCount(String),
    TooComplex,
}

impl std::fmt::Display for PlanError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PlanError::Physics(e) => write!(f, "physics: {e}"),
            PlanError::NoCount(n) => write!(f, "segment '{n}' cannot hold dominoes at any allowed pitch"),
            PlanError::TooComplex => write!(f, "timing sets grew too large; simplify the run"),
        }
    }
}

impl From<PhysicsError> for PlanError {
    fn from(e: PhysicsError) -> Self {
        PlanError::Physics(e)
    }
}

/// The travel-time menu of one segment: (count, pitch, seconds).
#[derive(Debug, Clone)]
pub struct Menu {
    pub options: Vec<(usize, f64, f64)>,
}

/// One segment of the finished plan.
#[derive(Debug, Clone, PartialEq)]
pub struct Placed {
    pub count: usize,
    pub pitch: f64,
    pub start: f64,
    pub end: f64,
    pub speed: f64,
}

#[derive(Debug, Clone)]
pub struct Plan {
    pub placed: Vec<Placed>,
    /// Tolerance the plan meets (equals the requested one when feasible).
    pub achieved: f64,
    pub feasible_at_request: bool,
    /// Smallest worst-case miss any plan could reach.
    pub best: f64,
    pub table: WaveTable,
}

pub fn children(segments: &[Segment]) -> Vec<Vec<usize>> {
    let mut kids = vec![Vec::new(); segments.len()];
    for (i, s) in segments.iter().enumerate() {
        if let Some(p) = s.parent {
            kids[p].push(i);
        }
    }
    kids
}

/// Merge overlapping intervals.
pub fn normalise(mut set: Set) -> Set {
    set.retain(|(a, b)| a <= b);
    set.sort_by(|x, y| x.0.total_cmp(&y.0));
    let mut out: Set = Vec::with_capacity(set.len());
    for (a, b) in set {
        match out.last_mut() {
            Some(last) if a <= last.1 + SLACK => last.1 = last.1.max(b),
            _ => out.push((a, b)),
        }
    }
    out
}

pub fn intersect(x: &Set, y: &Set) -> Set {
    let (mut i, mut j, mut out) = (0, 0, Vec::new());
    while i < x.len() && j < y.len() {
        let a = x[i].0.max(y[j].0);
        let b = x[i].1.min(y[j].1);
        if a <= b {
            out.push((a, b));
        }
        if x[i].1 < y[j].1 {
            i += 1;
        } else {
            j += 1;
        }
    }
    out
}

pub fn contains(set: &Set, t: f64) -> bool {
    set.iter().any(|&(a, b)| t >= a - 1e-7 && t <= b + 1e-7)
}

/// Build every segment's menu of (count, pitch, seconds).
pub fn menus(run: &Run, table: &WaveTable) -> Result<Vec<Menu>, PlanError> {
    let mut out = Vec::with_capacity(run.segments.len());
    for seg in &run.segments {
        let root = seg.parent.is_none();
        let lo = ((seg.length / run.pitch_max).ceil() as usize).max(if root { 2 } else { 1 });
        let hi = (seg.length / run.pitch_min).floor() as usize;
        let mut options = Vec::new();
        for n in lo..=hi {
            let s = seg.length / n as f64;
            if s < run.pitch_min - 1e-12 || s > run.pitch_max + 1e-12 {
                continue;
            }
            let secs = if root {
                root_time(run, table, n, s)?
            } else {
                n as f64 * table.tau(s)
            };
            options.push((n, s, secs));
        }
        if options.is_empty() {
            return Err(PlanError::NoCount(seg.name.clone()));
        }
        out.push(Menu { options });
    }
    Ok(out)
}

/// Seconds from the push until the root's last domino is struck.
fn root_time(run: &Run, table: &WaveTable, n: usize, s: f64) -> Result<f64, PlanError> {
    let impacts = n - 1;
    if impacts <= SETTLE_STEPS {
        let line = simulate_line(&run.domino, s, run.push, run.loss, impacts)?;
        Ok(line.gaps.iter().sum())
    } else {
        Ok(impacts as f64 * table.tau(s) + table.startup(s))
    }
}

/// Backward pass: for each segment, the moments it may finish and start.
pub fn reachable(run: &Run, menus: &[Menu], tol: f64) -> Result<(Vec<Set>, Vec<Set>), PlanError> {
    let kids = children(&run.segments);
    let k = run.segments.len();
    let mut ends: Vec<Set> = vec![Vec::new(); k];
    let mut starts: Vec<Set> = vec![Vec::new(); k];
    // Parents are always listed before children, so reverse order is safe.
    for v in (0..k).rev() {
        let mut end: Set = match run.segments[v].cue {
            Some(c) => vec![(c - tol, c + tol)],
            None => vec![(-WIDE, WIDE)],
        };
        for &c in &kids[v] {
            end = intersect(&end, &starts[c]);
        }
        let mut start: Set = Vec::new();
        for &(_, _, secs) in &menus[v].options {
            for &(a, b) in &end {
                start.push((a - secs, b - secs));
            }
            if start.len() > MAX_INTERVALS * 2 {
                start = normalise(start);
            }
        }
        let start = normalise(start);
        if start.len() > MAX_INTERVALS {
            return Err(PlanError::TooComplex);
        }
        ends[v] = end;
        starts[v] = start;
    }
    Ok((ends, starts))
}

/// Is there a plan meeting every cue within `tol`?
pub fn feasible(run: &Run, menus: &[Menu], tol: f64) -> Result<bool, PlanError> {
    let (_, starts) = reachable(run, menus, tol)?;
    Ok(contains(&starts[0], 0.0))
}

/// Forward pass: pick counts, preferring pitches near the preferred one.
fn choose(run: &Run, menus: &[Menu], table: &WaveTable, tol: f64) -> Result<Option<Vec<Placed>>, PlanError> {
    let (ends, _) = reachable(run, menus, tol)?;
    let kids = children(&run.segments);
    let mut placed: Vec<Option<Placed>> = vec![None; run.segments.len()];
    let mut stack = vec![(0usize, 0.0f64)];
    while let Some((v, start)) = stack.pop() {
        let mut best: Option<(f64, usize, f64, f64)> = None;
        for &(n, s, secs) in &menus[v].options {
            if contains(&ends[v], start + secs) {
                let score = (s - run.prefer).abs();
                if best.is_none_or(|b| score < b.0) {
                    best = Some((score, n, s, secs));
                }
            }
        }
        let Some((_, n, s, secs)) = best else { return Ok(None) };
        let end = start + secs;
        placed[v] = Some(Placed {
            count: n,
            pitch: s,
            start,
            end,
            speed: table.speed(s),
        });
        for &c in &kids[v] {
            stack.push((c, end));
        }
    }
    Ok(placed.into_iter().collect())
}

/// Largest cue miss of a placed plan.
pub fn worst_miss(run: &Run, placed: &[Placed]) -> f64 {
    run.segments
        .iter()
        .zip(placed)
        .filter_map(|(s, p)| s.cue.map(|c| (p.end - c).abs()))
        .fold(0.0, f64::max)
}

/// Smallest tolerance any plan can meet (bisection on feasibility, which
/// only gets easier as the tolerance widens).
pub fn tightest(run: &Run, menus: &[Menu]) -> Result<f64, PlanError> {
    let longest: f64 = menus.iter().map(|m| m.options.iter().map(|o| o.2).fold(0.0, f64::max)).sum();
    let latest_cue = run.segments.iter().filter_map(|s| s.cue).fold(0.0, f64::max);
    let (mut lo, mut hi) = (0.0, longest + latest_cue + 1.0);
    if feasible(run, menus, 0.0)? {
        return Ok(0.0);
    }
    for _ in 0..64 {
        let mid = 0.5 * (lo + hi);
        if feasible(run, menus, mid)? {
            hi = mid;
        } else {
            lo = mid;
        }
        if hi - lo < 1e-7 {
            break;
        }
    }
    Ok(hi)
}

pub fn plan(run: &Run) -> Result<Plan, PlanError> {
    let table = WaveTable::build(&run.domino, run.pitch_min, run.pitch_max, run.push, run.loss, 160)?;
    let menus = menus(run, &table)?;
    let best = tightest(run, &menus)?;
    let feasible_at_request = best <= run.tolerance;
    let tol = if feasible_at_request { run.tolerance } else { best + 1e-6 };
    let placed = choose(run, &menus, &table, tol)?.ok_or(PlanError::TooComplex)?;
    let achieved = worst_miss(run, &placed);
    Ok(Plan {
        placed,
        achieved,
        best,
        feasible_at_request,
        table,
    })
}
