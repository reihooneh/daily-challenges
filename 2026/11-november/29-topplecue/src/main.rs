use std::io::Write as _;
use std::path::PathBuf;
use std::process::ExitCode;
use topplecue::physics::{calibrate_loss, Domino, WaveTable};
use topplecue::{check_output, parse, plan, read_input, report};

const USAGE: &str = "usage:
  topplecue plan <run.txt> [--svg out.svg]
  topplecue speed [--height CM] [--thickness CM] [--from CM] [--to CM]";

/// Print without panicking when the reader goes away (e.g. piped to `head`).
macro_rules! say {
    ($($a:tt)*) => {{ let _ = writeln!(std::io::stdout(), $($a)*); }};
}

fn flag(args: &[String], name: &str, default: f64, lo: f64, hi: f64) -> Result<f64, String> {
    match args.iter().position(|a| a == name) {
        None => Ok(default),
        Some(i) => {
            let v: f64 = args
                .get(i + 1)
                .ok_or(format!("{name} needs a value"))?
                .parse()
                .map_err(|_| format!("{name} needs a number"))?;
            if !v.is_finite() || v < lo || v > hi {
                return Err(format!("{name} must be between {lo} and {hi}"));
            }
            Ok(v)
        }
    }
}

fn run_plan(args: &[String]) -> Result<(), String> {
    let file = args.first().ok_or(USAGE)?;
    let svg_out = match args.iter().position(|a| a == "--svg") {
        Some(i) => {
            let p = PathBuf::from(args.get(i + 1).ok_or("--svg needs a file name")?);
            check_output(&p)?;
            Some(p)
        }
        None => None,
    };
    let text = read_input(&PathBuf::from(file))?;
    let mut parsed = parse::parse(&text)?;
    if let Some(c) = &parsed.calibration {
        let (loss, clamped) =
            calibrate_loss(&parsed.run.domino, c.pitch, parsed.run.push, c.count, c.seconds).map_err(|e| e.to_string())?;
        parsed.run.loss = loss;
        say!(
            "Calibrated from {} dominoes in {:.3} s at {:.2} cm: impact loss {:.1}%{}",
            c.count,
            c.seconds,
            c.pitch * 100.0,
            loss * 100.0,
            if clamped {
                " (measurement outside the model's range; clamped)"
            } else {
                ""
            }
        );
    }
    let result = plan::plan(&parsed.run).map_err(|e| e.to_string())?;
    let _ = write!(std::io::stdout(), "{}", report::text(&parsed.run, &result));
    if let Some(p) = svg_out {
        std::fs::write(&p, report::svg(&parsed.run, &result)).map_err(|e| format!("cannot write {}: {e}", p.display()))?;
        say!("\nTimeline written to {}", p.display());
    }
    Ok(())
}

fn run_speed(args: &[String]) -> Result<(), String> {
    let h = flag(args, "--height", 4.8, 1.0, 100.0)? / 100.0;
    let t = flag(args, "--thickness", 0.75, 0.1, 20.0)? / 100.0;
    if t > h / 2.0 {
        return Err("thickness must be at most half the height".into());
    }
    let from = flag(args, "--from", t * 220.0, 0.1, 200.0)? / 100.0;
    let to = flag(args, "--to", (t + 0.8 * h) * 100.0, 0.1, 200.0)? / 100.0;
    if from <= t * 1.05 || to - t >= 0.95 * h || from >= to {
        return Err("pitch range must be wider than the thickness and leave a gap shorter than the height".into());
    }
    let d = Domino { height: h, thickness: t };
    let table = WaveTable::build(&d, from, to, 4.0, 0.0, 13).map_err(|e| e.to_string())?;
    let top = (0..13)
        .map(|i| table.speed(from + (to - from) * i as f64 / 12.0))
        .fold(0.0, f64::max);
    say!("Steady wave for a {:.2} x {:.2} cm domino\n", h * 100.0, t * 100.0);
    say!("{:>9} {:>9} {:>10} {:>12}", "pitch cm", "wave m/s", "ms/domino", "dominoes/m");
    for i in 0..13 {
        let s = from + (to - from) * i as f64 / 12.0;
        let v = table.speed(s);
        let bar = "█".repeat((v / top * 30.0).round() as usize);
        say!(
            "{:>9.2} {:>9.3} {:>10.2} {:>12.1}  {bar}",
            s * 100.0,
            v,
            table.tau(s) * 1000.0,
            1.0 / s
        );
    }
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).take(16).collect();
    let result = match args.first().map(String::as_str) {
        Some("plan") => run_plan(&args[1..]),
        Some("speed") => run_speed(&args[1..]),
        _ => Err(USAGE.to_string()),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("topplecue: {e}");
            ExitCode::from(2)
        }
    }
}
