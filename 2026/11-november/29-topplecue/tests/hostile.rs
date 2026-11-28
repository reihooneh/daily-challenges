//! Malicious and edge-case input.

use std::path::Path;
use std::process::Command;
use topplecue::parse::parse;
use topplecue::{check_output, plan, read_input, report};

const OK: &str = "domino 4.8 0.75\npitch 1.6 4.5\nsegment root - 100\n";

fn err(text: &str) -> String {
    parse(text).unwrap_err()
}

#[test]
fn valid_minimal_input() {
    let p = parse(OK).unwrap();
    assert_eq!(p.run.segments.len(), 1);
    assert!((p.run.prefer - 0.0305).abs() < 1e-9);
}

#[test]
fn rejects_bad_numbers() {
    for bad in [
        "nan",
        "inf",
        "-inf",
        "1e999",
        "-4",
        "0x10",
        "",
        "4.8.1",
        "999999999999999999999999999",
    ] {
        let text = format!("domino {bad} 0.75\nsegment r - 10\n");
        assert!(parse(&text).is_err(), "accepted {bad:?}");
    }
    assert!(err("tolerance -1\nsegment r - 10\n").contains("between"));
    assert!(err("push 0\nsegment r - 10\n").contains("between"));
    assert!(err("loss 0.9\nsegment r - 10\n").contains("between"));
}

#[test]
fn rejects_impossible_geometry() {
    assert!(err("domino 4.8 3\nsegment r - 10\n").contains("half"));
    assert!(err("pitch 0.7 3\nsegment r - 10\n").contains("thickness"));
    assert!(err("pitch 1.6 5.5\nsegment r - 10\n").contains("gap"));
    assert!(err("pitch 3 2\nsegment r - 10\n").contains("larger"));
    assert!(err("calibrate 9 10 1\nsegment r - 10\n").contains("calibration"));
    assert!(err("calibrate 2.4 10.5 1\nsegment r - 10\n").contains("whole"));
}

#[test]
fn rejects_bad_structure() {
    assert!(err("").contains("no segments"));
    assert!(err("segment a b 10\n").contains("parent '-'"));
    assert!(err("segment a - 10\nsegment b - 10\n").contains("only the first"));
    assert!(err("segment a - 10\nsegment b c 10\n").contains("defined above"));
    assert!(err("segment a - 10\nsegment a a 10\n").contains("already"));
    assert!(err("segment a - 10\nsegment b a 10 cue\n").contains("missing cue"));
    assert!(err("segment a - 10 when 3\n").contains("unexpected"));
    assert!(err("segment a - 10 cue 3 extra\n").contains("unexpected"));
    assert!(err("segment a - 10\ndomino 4.8 0.75\n").contains("before"));
    // Self-parenting is impossible: a parent must already exist.
    assert!(err("segment a - 10\nsegment b b 10\n").contains("defined above"));
}

#[test]
fn rejects_hostile_names_and_keywords() {
    for name in ["<script>", "../etc", "a b", "名前", "\"x\"", "a&b", &"x".repeat(33), "-"] {
        let text = format!("segment {name} - 10\n");
        assert!(parse(&text).is_err(), "accepted name {name:?}");
    }
    let long = format!("{} 1\n", "k".repeat(5000));
    let e = err(&long);
    assert!(e.len() < 100, "error echoes too much: {}", e.len());
}

#[test]
fn rejects_oversized_inputs() {
    assert!(err(&"#\n".repeat(40_000)).contains("bytes"));
    assert!(err(&"\n".repeat(700)).contains("lines"));
    assert!(err("segment a - 10\0\n").contains("NUL"));
    let mut many = String::from("segment s0 - 10\n");
    for i in 1..70 {
        many.push_str(&format!("segment s{i} s0 10\n"));
    }
    assert!(err(&many).contains("segments"));
    let mut huge = String::from("segment s0 - 10000\n");
    for i in 1..20 {
        huge.push_str(&format!("segment s{i} s0 10000\n"));
    }
    assert!(err(&huge).contains("dominoes"));
}

#[test]
fn comments_and_blank_lines_are_ignored() {
    let p = parse("# hello\n\n  domino 4.8 0.75 # std\nsegment r - 50 cue 1 # end\n").unwrap();
    assert_eq!(p.run.segments[0].cue, Some(1.0));
}

#[test]
fn file_reading_is_restricted() {
    let dir = std::env::temp_dir().join(format!("topplecue-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    assert!(read_input(&dir).unwrap_err().contains("not a regular file"));
    let big = dir.join("big.txt");
    std::fs::write(&big, vec![b'#'; 70_000]).unwrap();
    assert!(read_input(&big).unwrap_err().contains("larger"));
    let bin = dir.join("bin.txt");
    std::fs::write(&bin, [0xff, 0xfe, 0x00]).unwrap();
    assert!(read_input(&bin).unwrap_err().contains("UTF-8"));
    let good = dir.join("good.txt");
    std::fs::write(&good, OK).unwrap();
    assert_eq!(read_input(&good).unwrap(), OK);
    #[cfg(unix)]
    {
        let link = dir.join("link.txt");
        let _ = std::fs::remove_file(&link);
        std::os::unix::fs::symlink(&good, &link).unwrap();
        assert!(read_input(&link).unwrap_err().contains("not a regular file"));
        let out_link = dir.join("out.svg");
        let _ = std::fs::remove_file(&out_link);
        std::os::unix::fs::symlink(&good, &out_link).unwrap();
        assert!(check_output(&out_link).is_err());
    }
    assert!(check_output(&dir.join("x.txt")).unwrap_err().contains(".svg"));
    assert!(check_output(&dir.join("missing/x.svg"))
        .unwrap_err()
        .contains("does not exist"));
    std::fs::create_dir_all(dir.join("d.svg")).unwrap();
    assert!(check_output(&dir.join("d.svg")).is_err());
    assert!(check_output(&dir.join("fine.svg")).is_ok());
    assert!(read_input(Path::new("/definitely/not/here")).is_err());
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn svg_output_is_well_formed_and_contains_no_raw_input() {
    let p = parse("domino 4.8 0.75\nsegment trunk - 120\nsegment a trunk 60 cue 1.5\n").unwrap();
    let pl = plan::plan(&p.run).unwrap();
    let svg = report::svg(&p.run, &pl);
    assert!(svg.starts_with("<svg") && svg.trim_end().ends_with("</svg>"));
    assert!(!svg.contains("NaN") && !svg.contains("inf"));
    assert!(!svg.contains("<script"));
    let text = report::text(&p.run, &pl);
    assert!(text.contains("trunk") && text.contains("Timeline"));
}

#[test]
fn command_line_behaves() {
    let exe = env!("CARGO_BIN_EXE_topplecue");
    let out = Command::new(exe).output().unwrap();
    assert_eq!(out.status.code(), Some(2));
    let out = Command::new(exe).args(["speed", "--height", "nan"]).output().unwrap();
    assert_eq!(out.status.code(), Some(2));
    let out = Command::new(exe).args(["speed", "--thickness", "4"]).output().unwrap();
    assert_eq!(out.status.code(), Some(2));
    let out = Command::new(exe).args(["plan", "/dev/null"]).output().unwrap();
    assert_eq!(out.status.code(), Some(2));
    let example = concat!(env!("CARGO_MANIFEST_DIR"), "/examples/finale.txt");
    let out = Command::new(exe)
        .args(["plan", example, "--svg", "/etc/passwd"])
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(2));
    let out = Command::new(exe).args(["plan", example]).output().unwrap();
    assert!(out.status.success());
    let text = String::from_utf8(out.stdout).unwrap();
    assert!(text.contains("All 3 cues met"), "{text}");
    let out = Command::new(exe).args(["speed"]).output().unwrap();
    assert!(out.status.success());
}
