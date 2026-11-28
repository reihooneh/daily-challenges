//! Text and SVG output for a finished plan.

use crate::plan::{children, Plan, Run};
use std::fmt::Write as _;

/// Segment order for display: depth-first from the root, with depth.
pub fn display_order(run: &Run) -> Vec<(usize, usize)> {
    let kids = children(&run.segments);
    let mut out = Vec::new();
    let mut stack = vec![(0usize, 0usize)];
    while let Some((v, depth)) = stack.pop() {
        out.push((v, depth));
        for &c in kids[v].iter().rev() {
            stack.push((c, depth + 1));
        }
    }
    out
}

fn cm(x: f64) -> f64 {
    x * 100.0
}

pub fn text(run: &Run, plan: &Plan) -> String {
    let mut o = String::new();
    let d = &run.domino;
    let _ = writeln!(
        o,
        "Topplecue plan · domino {:.2} x {:.2} cm · pitch {:.2}-{:.2} cm · push {:.1} rad/s{}",
        cm(d.height),
        cm(d.thickness),
        cm(run.pitch_min),
        cm(run.pitch_max),
        run.push,
        if run.loss > 0.0 {
            format!(" · impact loss {:.1}%", run.loss * 100.0)
        } else {
            String::new()
        }
    );
    let cues = run.segments.iter().filter(|s| s.cue.is_some()).count();
    if plan.feasible_at_request {
        let _ = writeln!(
            o,
            "All {cues} cues met within ±{:.3} s (worst miss {:.4} s; the tightest any plan can do is {:.4} s).",
            run.tolerance, plan.achieved, plan.best
        );
    } else {
        let _ = writeln!(
            o,
            "No plan meets every cue within ±{:.3} s. Best possible worst miss: {:.4} s.",
            run.tolerance, plan.achieved
        );
    }
    let _ = writeln!(o);
    let _ = writeln!(
        o,
        "{:<20} {:>8} {:>8} {:>7} {:>8} {:>8} {:>8} {:>8} {:>8}",
        "segment", "dominoes", "pitch cm", "gap cm", "wave m/s", "start s", "end s", "cue s", "miss s"
    );
    let order = display_order(run);
    for &(v, depth) in &order {
        let seg = &run.segments[v];
        let p = &plan.placed[v];
        let label = if depth == 0 {
            seg.name.clone()
        } else {
            format!("{}└ {}", "  ".repeat(depth - 1), seg.name)
        };
        let (cue, miss) = match seg.cue {
            Some(c) => (format!("{c:.3}"), format!("{:+.4}", p.end - c)),
            None => ("-".into(), "-".into()),
        };
        let _ = writeln!(
            o,
            "{:<20} {:>8} {:>8.3} {:>7.3} {:>8.3} {:>8.3} {:>8.3} {:>8} {:>8}",
            label,
            p.count,
            cm(p.pitch),
            cm(p.pitch - d.thickness),
            p.speed,
            p.start,
            p.end,
            cue,
            miss
        );
    }
    let total: usize = plan.placed.iter().map(|p| p.count).sum();
    let finish = plan.placed.iter().map(|p| p.end).fold(0.0, f64::max);
    let _ = writeln!(o, "\nTotal dominoes: {total} · last domino falls at {finish:.3} s");
    let _ = writeln!(o, "\nTimeline (each column {:.3} s, ◆ = cue)", finish.max(1e-9) / 60.0);
    for &(v, depth) in &order {
        let p = &plan.placed[v];
        let mut row: Vec<char> = vec!['·'; 61];
        let col = |t: f64| ((t / finish.max(1e-9)) * 60.0).round().clamp(0.0, 60.0) as usize;
        for c in row.iter_mut().take(col(p.end) + 1).skip(col(p.start)) {
            *c = '█';
        }
        if let Some(c) = run.segments[v].cue {
            row[col(c)] = '◆';
        }
        let name: String = format!("{}{}", "  ".repeat(depth), run.segments[v].name)
            .chars()
            .take(18)
            .collect();
        let _ = writeln!(o, "{:<18} {}", name, row.into_iter().collect::<String>());
    }
    o
}

/// Escape text for XML. Names are already restricted, this is defence in depth.
fn esc(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '<' => "&lt;".to_string(),
            '>' => "&gt;".to_string(),
            '&' => "&amp;".to_string(),
            '"' => "&quot;".to_string(),
            '\'' => "&#39;".to_string(),
            c => c.to_string(),
        })
        .collect()
}

pub fn svg(run: &Run, plan: &Plan) -> String {
    let order = display_order(run);
    let rows = order.len();
    let (w, left, right) = (960.0, 190.0, 40.0);
    let row_h = 34.0;
    let top = 92.0;
    let tl_h = rows as f64 * row_h;
    let chart_top = top + tl_h + 92.0;
    let chart_h = 220.0;
    let h = chart_top + chart_h + 70.0;
    let finish = plan.placed.iter().map(|p| p.end).fold(0.0, f64::max).max(1e-9);
    let span = finish * 1.06;
    let x = |t: f64| left + (w - left - right) * t / span;
    let palette = [
        "#c2410c", "#0f766e", "#7c3aed", "#b45309", "#1d4ed8", "#be185d", "#4d7c0f", "#0e7490",
    ];
    let mut o = String::new();
    let _ = writeln!(
        o,
        r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h:.0}" width="{w}" height="{h:.0}" font-family="Georgia, 'Times New Roman', serif">"#
    );
    let _ = writeln!(o, r##"<rect width="100%" height="100%" fill="#fbf7ef"/>"##);
    let _ = writeln!(o, r##"<text x="40" y="44" font-size="26" fill="#1c1917">Topplecue</text>"##);
    let status = if plan.feasible_at_request {
        format!(
            "every cue within ±{:.3} s · worst miss {:.4} s · tightest possible {:.4} s",
            run.tolerance, plan.achieved, plan.best
        )
    } else {
        format!("best possible worst miss {:.4} s", plan.achieved)
    };
    let total: usize = plan.placed.iter().map(|p| p.count).sum();
    let _ = writeln!(
        o,
        r##"<text x="40" y="68" font-size="14" fill="#57534e">{total} dominoes · last falls at {finish:.2} s · {}</text>"##,
        esc(&status)
    );
    // Time grid.
    let step = nice_step(span / 8.0);
    let mut t = 0.0;
    while t <= span + 1e-9 {
        let gx = x(t);
        let _ = writeln!(
            o,
            r##"<line x1="{gx:.1}" y1="{:.1}" x2="{gx:.1}" y2="{:.1}" stroke="#e7e0d2"/>"##,
            top - 8.0,
            top + tl_h
        );
        let _ = writeln!(
            o,
            r##"<text x="{gx:.1}" y="{:.1}" font-size="11" fill="#78716c" text-anchor="middle">{t:.1} s</text>"##,
            top + tl_h + 18.0
        );
        t += step;
    }
    for (row, &(v, depth)) in order.iter().enumerate() {
        let p = &plan.placed[v];
        let seg = &run.segments[v];
        let y = top + row as f64 * row_h;
        let colour = palette[row % palette.len()];
        let _ = writeln!(
            o,
            r##"<text x="{:.1}" y="{:.1}" font-size="13" fill="#292524">{}</text>"##,
            40.0 + depth as f64 * 14.0,
            y + 17.0,
            esc(&seg.name)
        );
        let (x0, x1) = (x(p.start), x(p.end).max(x(p.start) + 1.0));
        let _ = writeln!(
            o,
            r#"<rect x="{x0:.1}" y="{:.1}" width="{:.1}" height="16" rx="3" fill="{colour}" opacity="0.85"/>"#,
            y + 5.0,
            x1 - x0
        );
        // Little dominoes along the bar, one per ~8 actual pieces.
        let ticks = (p.count / 8).clamp(1, 40);
        for k in 0..ticks {
            let tx = x0 + (x1 - x0) * (k as f64 + 0.5) / ticks as f64;
            let _ = writeln!(
                o,
                r##"<rect x="{:.1}" y="{:.1}" width="2" height="10" fill="#fbf7ef" opacity="0.7" transform="rotate(18 {tx:.1} {:.1})"/>"##,
                tx - 1.0,
                y + 8.0,
                y + 13.0
            );
        }
        if let Some(c) = seg.cue {
            let cx = x(c);
            let _ = writeln!(
                o,
                r##"<path d="M{cx:.1} {:.1} l6 7 l-6 7 l-6 -7 z" fill="#1c1917"/>"##,
                y + 6.0
            );
        }
        let label = format!("{} @ {:.2} cm", p.count, p.pitch * 100.0);
        let after = x1 + if seg.cue.is_some() { 14.0 } else { 8.0 };
        if after + 90.0 <= w - 4.0 {
            let _ = writeln!(
                o,
                r##"<text x="{after:.1}" y="{:.1}" font-size="10" fill="#57534e">{label}</text>"##,
                y + 17.0
            );
        } else {
            let _ = writeln!(
                o,
                r##"<text x="{:.1}" y="{:.1}" font-size="10" fill="#57534e" text-anchor="end">{label}</text>"##,
                x0 - 8.0,
                y + 17.0
            );
        }
    }
    // Wave speed against pitch.
    let (cx0, cx1) = (left, w - right);
    let (smin, smax) = (run.pitch_min, run.pitch_max);
    let speeds: Vec<f64> = (0..=80)
        .map(|i| plan.table.speed(smin + (smax - smin) * i as f64 / 80.0))
        .collect();
    let vmin = speeds.iter().cloned().fold(f64::INFINITY, f64::min) * 0.97;
    let vmax = speeds.iter().cloned().fold(0.0, f64::max) * 1.03;
    let px = |s: f64| {
        if smax > smin {
            cx0 + (cx1 - cx0) * (s - smin) / (smax - smin)
        } else {
            cx0
        }
    };
    let py = |v: f64| chart_top + chart_h - chart_h * (v - vmin) / (vmax - vmin).max(1e-9);
    let _ = writeln!(
        o,
        r##"<text x="40" y="{:.1}" font-size="16" fill="#1c1917">Wave speed by pitch</text>"##,
        chart_top - 34.0
    );
    let _ = writeln!(
        o,
        r##"<text x="40" y="{:.1}" font-size="11" fill="#78716c">closer dominoes carry the wave faster</text>"##,
        chart_top - 16.0
    );
    let _ = writeln!(
        o,
        r##"<rect x="{cx0}" y="{chart_top:.1}" width="{:.1}" height="{chart_h}" fill="none" stroke="#d6cfc0"/>"##,
        cx1 - cx0
    );
    let mut d = String::new();
    for (i, v) in speeds.iter().enumerate() {
        let s = smin + (smax - smin) * i as f64 / 80.0;
        let _ = write!(d, "{}{:.1} {:.1} ", if i == 0 { "M" } else { "L" }, px(s), py(*v));
    }
    let _ = writeln!(
        o,
        r##"<path d="{}" fill="none" stroke="#1c1917" stroke-width="2"/>"##,
        d.trim_end()
    );
    for (row, &(v, _)) in order.iter().enumerate() {
        let p = &plan.placed[v];
        let _ = writeln!(
            o,
            r#"<circle cx="{:.1}" cy="{:.1}" r="5" fill="{}"/>"#,
            px(p.pitch),
            py(p.speed),
            palette[row % palette.len()]
        );
    }
    for k in 0..=4 {
        let v = vmin + (vmax - vmin) * k as f64 / 4.0;
        let _ = writeln!(
            o,
            r##"<text x="{:.1}" y="{:.1}" font-size="11" fill="#78716c" text-anchor="end">{v:.2} m/s</text>"##,
            cx0 - 8.0,
            py(v) + 4.0
        );
        let s = smin + (smax - smin) * k as f64 / 4.0;
        let _ = writeln!(
            o,
            r##"<text x="{:.1}" y="{:.1}" font-size="11" fill="#78716c" text-anchor="middle">{:.2} cm</text>"##,
            px(s),
            chart_top + chart_h + 18.0,
            s * 100.0
        );
    }
    let _ = writeln!(
        o,
        r##"<text x="{:.1}" y="{:.1}" font-size="12" fill="#57534e" text-anchor="middle">pitch (front to front)</text>"##,
        (cx0 + cx1) / 2.0,
        chart_top + chart_h + 40.0
    );
    o.push_str("</svg>\n");
    o
}

fn nice_step(raw: f64) -> f64 {
    let p = 10f64.powf(raw.max(1e-6).log10().floor());
    for m in [1.0, 2.0, 2.5, 5.0, 10.0] {
        if m * p >= raw {
            return m * p;
        }
    }
    10.0 * p
}
