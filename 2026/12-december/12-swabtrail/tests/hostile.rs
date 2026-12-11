//! Hostile and random input: the parser and the command line must reject
//! bad input cleanly and never panic, hang or write where they should not.

use std::process::Command;
use swabtrail::data::{parse, MAX_LINE_BYTES};
use swabtrail::numeric::Rng;
use swabtrail::report::esc;

fn bin() -> Command {
    Command::new(env!("CARGO_BIN_EXE_swabtrail"))
}

fn scratch(name: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("swabtrail-test-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d.join(name)
}

#[test]
fn fuzz_random_bytes_never_panic() {
    let mut rng = Rng::new(99);
    let alphabet = b"stayest,0123456789-+\n#posneg PAX.\r\t\xff";
    for _ in 0..4000 {
        let len = (rng.uniform() * 300.0) as usize;
        let bytes: Vec<u8> = (0..len)
            .map(|_| alphabet[(rng.uniform() * alphabet.len() as f64) as usize % alphabet.len()])
            .collect();
        let text = String::from_utf8_lossy(&bytes);
        let _ = parse(&text); // must return, Ok or Err
    }
}

#[test]
fn fuzz_structured_records_are_consistent() {
    // Random but well-formed records: anything accepted must satisfy the
    // invariants the inference relies on.
    let mut rng = Rng::new(5);
    for _ in 0..500 {
        let mut s = String::new();
        let n = 1 + (rng.uniform() * 12.0) as usize;
        for i in 0..n {
            let a = (rng.uniform() * 30.0) as usize;
            let d = a + (rng.uniform() * 10.0) as usize;
            s.push_str(&format!("stay,P{i},{a},{d}\n"));
            for _ in 0..(rng.uniform() * 4.0) as usize {
                let t = a + (rng.uniform() * 12.0) as usize; // sometimes outside the stay
                s.push_str(&format!("test,P{i},{t},{}\n", if rng.bernoulli(0.3) { "pos" } else { "neg" }));
            }
        }
        if let Ok(w) = parse(&s) {
            for (i, p) in w.patients.iter().enumerate() {
                assert!(p.admit <= p.discharge && p.discharge < w.n_days());
                assert!(p.tests.iter().all(|t| t.0 >= p.admit && t.0 <= p.discharge));
                assert!(w.days[p.admit].admitted.contains(&i));
                assert!(w.days[p.discharge].leaving.contains(&i));
            }
            let pd: usize = w.patients.iter().map(|p| p.los() + 1).sum();
            assert_eq!(pd, w.patient_days());
        }
    }
}

#[test]
fn limits_are_enforced() {
    let long = format!("stay,{},1,2\n", "A".repeat(MAX_LINE_BYTES));
    assert!(parse(&long).is_err());
    // 65 patients on the ward at once.
    let crowd: String = (0..65).map(|i| format!("stay,P{i},0,3\n")).collect();
    assert!(parse(&crowd).unwrap_err().0.contains("limit"));
    assert!(parse("stay,A,1900-01-01,2026-01-01\n").is_err());
    assert!(parse("stay,A,99999999,99999999\n").is_err());
    assert!(parse("stay,A,1,2,3\n").is_err());
    assert!(parse("stay,../../etc/passwd,1,2\n").is_err());
    assert!(parse("stay,A,1,2\ntest,A,1,\"pos\"\n").is_err());
}

#[test]
fn html_escaping() {
    assert_eq!(
        esc("<script>alert('x')</script>&\""),
        "&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;&amp;&quot;"
    );
}

#[test]
fn cli_rejects_bad_paths_and_options() {
    let dir = scratch("dir");
    std::fs::create_dir_all(&dir).unwrap();
    let out = bin().args(["fit", dir.to_str().unwrap()]).output().unwrap();
    assert!(!out.status.success() && String::from_utf8_lossy(&out.stderr).contains("not a regular file"));

    let missing = bin().args(["fit", "/nonexistent/ward.csv"]).output().unwrap();
    assert!(!missing.status.success());

    let ok = scratch("ok.csv");
    std::fs::write(&ok, "stay,A,0,9\ntest,A,0,neg\nstay,B,2,9\ntest,B,2,pos\n").unwrap();
    #[cfg(unix)]
    {
        let link = scratch("link.csv");
        let _ = std::fs::remove_file(&link);
        std::os::unix::fs::symlink(&ok, &link).unwrap();
        let o = bin().args(["fit", link.to_str().unwrap()]).output().unwrap();
        assert!(!o.status.success(), "symlinks are refused");
    }
    for bad in [
        vec!["fit", ok.to_str().unwrap(), "--rho", "NaN"],
        vec!["fit", ok.to_str().unwrap(), "--rho", "2"],
        vec!["fit", ok.to_str().unwrap(), "--sens", "1e999"],
        vec!["fit", ok.to_str().unwrap(), "--engine", "rm"],
        vec!["fit", ok.to_str().unwrap(), "--bogus", "1"],
        vec!["scenario", ok.to_str().unwrap(), "--policy", "adm=1;rm -rf /"],
        vec!["alarm", ok.to_str().unwrap(), "--boot", "100000"],
        vec!["report", ok.to_str().unwrap(), "--out", "/tmp/evil.sh"],
        vec!["demo", "--days", "-5"],
        vec!["nonsense"],
    ] {
        let o = bin().args(&bad).output().unwrap();
        assert!(!o.status.success(), "should fail: {bad:?}");
        assert!(!String::from_utf8_lossy(&o.stderr).contains("panicked"), "panic on {bad:?}");
    }
    let report_dir = scratch("x.html");
    std::fs::create_dir_all(&report_dir).unwrap();
    let o = bin()
        .args(["report", ok.to_str().unwrap(), "--out", report_dir.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(!o.status.success(), "a directory named .html is not overwritten");
}

#[test]
fn cli_end_to_end_report_is_locked_down() {
    let ward = scratch("demo.csv");
    let demo = bin().args(["demo", "--days", "90", "--beds", "8", "--seed", "4"]).output().unwrap();
    assert!(demo.status.success());
    std::fs::write(&ward, &demo.stdout).unwrap();
    let html = scratch("report.html");
    let o = bin()
        .args([
            "report",
            ward.to_str().unwrap(),
            "--out",
            html.to_str().unwrap(),
            "--boot",
            "9",
            "--draws",
            "10",
            "--engine",
            "adf",
        ])
        .output()
        .unwrap();
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let page = std::fs::read_to_string(&html).unwrap();
    assert!(page.contains("Content-Security-Policy") && page.contains("default-src 'none'"));
    assert!(!page.contains("<script") && !page.contains("http://") && !page.contains("https://"));
    assert!(!page.contains(" style=\""), "no inline style attributes");
    // The pinned hash really is the hash of the stylesheet.
    let css = page.split("<style>").nth(1).unwrap().split("</style>").next().unwrap();
    let h = swabtrail::sha256::base64(&swabtrail::sha256::sha256(css.as_bytes()));
    assert!(page.contains(&format!("'sha256-{h}'")));
    for cmd in ["fit", "attribute", "timeline"] {
        let o = bin().args([cmd, ward.to_str().unwrap(), "--engine", "adf"]).output().unwrap();
        assert!(o.status.success(), "{cmd}: {}", String::from_utf8_lossy(&o.stderr));
    }
    let o = bin().args(["fit", ward.to_str().unwrap(), "--engine", "exact"]).output().unwrap();
    assert!(o.status.success(), "exact engine on an 8-bed ward");
}
