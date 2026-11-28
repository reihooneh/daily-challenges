use topplecue::physics::{simulate_line, Domino, WaveTable};
use topplecue::plan::*;

fn seg(name: &str, parent: Option<usize>, cm: f64, cue: Option<f64>) -> Segment {
    Segment {
        name: name.into(),
        parent,
        length: cm / 100.0,
        cue,
    }
}

fn run(segments: Vec<Segment>, tol: f64) -> Run {
    Run {
        domino: Domino {
            height: 0.048,
            thickness: 0.0075,
        },
        pitch_min: 0.016,
        pitch_max: 0.045,
        prefer: 0.024,
        push: 4.0,
        loss: 0.0,
        tolerance: tol,
        segments,
    }
}

#[test]
fn set_operations() {
    let s = normalise(vec![(3.0, 4.0), (0.0, 1.0), (0.5, 2.0), (5.0, 4.0)]);
    assert_eq!(s, vec![(0.0, 2.0), (3.0, 4.0)]);
    let t = intersect(&s, &vec![(1.5, 3.5)]);
    assert_eq!(t, vec![(1.5, 2.0), (3.0, 3.5)]);
    assert!(contains(&t, 1.7) && !contains(&t, 2.5));
    assert!(intersect(&s, &Vec::new()).is_empty());
}

/// Exhaustive check on a small fork: every combination of counts.
#[test]
fn tightest_tolerance_matches_brute_force() {
    for (ca, cb) in [(1.6, 1.6), (1.5, 1.75), (1.2, 2.4), (3.0, 1.0)] {
        let r = run(
            vec![
                seg("root", None, 60.0, None),
                seg("a", Some(0), 40.0, Some(ca)),
                seg("b", Some(0), 30.0, Some(cb)),
            ],
            0.0,
        );
        let table = WaveTable::build(&r.domino, r.pitch_min, r.pitch_max, r.push, r.loss, 160).unwrap();
        let m = menus(&r, &table).unwrap();
        let mut brute = f64::INFINITY;
        for &(_, _, t0) in &m[0].options {
            for &(_, _, ta) in &m[1].options {
                for &(_, _, tb) in &m[2].options {
                    let worst = ((t0 + ta) - ca).abs().max(((t0 + tb) - cb).abs());
                    brute = brute.min(worst);
                }
            }
        }
        let best = tightest(&r, &m).unwrap();
        assert!((best - brute).abs() < 1e-5, "cues {ca},{cb}: {best} vs {brute}");
        let p = plan(&r).unwrap();
        assert!((p.achieved - brute).abs() < 1e-5);
        // And feasibility at a given tolerance agrees with brute force.
        for tol in [brute * 0.9, brute * 1.1 + 1e-6] {
            assert_eq!(feasible(&r, &m, tol).unwrap(), tol >= brute, "tol {tol}");
        }
    }
}

#[test]
fn plan_is_consistent_and_meets_the_tolerance() {
    let r = run(
        vec![
            seg("trunk", None, 240.0, None),
            seg("fork", Some(0), 120.0, None),
            seg("heart", Some(1), 150.0, Some(4.3)),
            seg("star", Some(1), 135.0, Some(4.3)),
            seg("spiral", Some(0), 310.0, Some(4.9)),
        ],
        0.02,
    );
    let p = plan(&r).unwrap();
    assert!(p.feasible_at_request);
    assert!(p.achieved <= 0.02 + 1e-9);
    assert!(p.best <= p.achieved + 1e-9);
    for (i, s) in r.segments.iter().enumerate() {
        let pl = &p.placed[i];
        assert!((pl.pitch * pl.count as f64 - s.length).abs() < 1e-9);
        assert!(pl.pitch >= r.pitch_min - 1e-12 && pl.pitch <= r.pitch_max + 1e-12);
        match s.parent {
            None => assert_eq!(pl.start, 0.0),
            Some(par) => assert!((pl.start - p.placed[par].end).abs() < 1e-12),
        }
        if let Some(c) = s.cue {
            assert!((pl.end - c).abs() <= 0.02 + 1e-9);
        }
    }
}

#[test]
fn without_cues_every_segment_takes_the_preferred_pitch() {
    let r = run(vec![seg("root", None, 120.0, None), seg("x", Some(0), 48.0, None)], 0.02);
    let p = plan(&r).unwrap();
    assert_eq!(p.placed[0].count, 50);
    assert_eq!(p.placed[1].count, 20);
    assert_eq!(p.best, 0.0);
}

#[test]
fn impossible_cue_gives_best_effort() {
    let r = run(vec![seg("root", None, 300.0, Some(0.5))], 0.02);
    let p = plan(&r).unwrap();
    assert!(!p.feasible_at_request);
    // Fastest possible: smallest pitch.
    assert!((p.placed[0].pitch - r.pitch_min).abs() < 2e-4);
    assert!((p.achieved - p.best).abs() < 1e-5);
}

#[test]
fn short_root_uses_the_exact_simulation() {
    let r = run(vec![seg("root", None, 24.0, None)], 0.02);
    let table = WaveTable::build(&r.domino, r.pitch_min, r.pitch_max, r.push, r.loss, 20).unwrap();
    let m = menus(&r, &table).unwrap();
    let &(n, s, secs) = m[0].options.iter().find(|o| o.0 == 10).unwrap();
    let line = simulate_line(&r.domino, s, r.push, r.loss, n - 1).unwrap();
    assert!((secs - line.gaps.iter().sum::<f64>()).abs() < 1e-12);
}

#[test]
fn segment_too_short_for_any_pitch() {
    let r = run(vec![seg("root", None, 60.0, None), seg("tiny", Some(0), 1.0, None)], 0.02);
    assert_eq!(plan(&r).unwrap_err(), PlanError::NoCount("tiny".into()));
}
