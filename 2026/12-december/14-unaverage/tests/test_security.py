"""Hostile and malformed input: every bad file must end in a clean CaseError."""

import contextlib
import copy
import os
import random
import string

import pytest

from unaverage.analysis import analyse
from unaverage.cli import main
from unaverage.evidence import MAX_FILE_BYTES, CaseError, load_case, parse_case, parse_case_text
from unaverage.report import html_report
from unaverage.synth import generate, to_toml


@pytest.fixture
def doc():
    d, _ = generate(5, fortnights=13)
    return d


def test_round_trip_through_toml(doc):
    for seed in range(15):
        d, _ = generate(seed, fortnights=13)
        a = parse_case(d)
        b = parse_case_text(to_toml(d))
        assert a.paid == b.paid and a.declared == b.declared
        assert [(e.name, e.payslips, e.deposits, e.ato_total) for e in a.employers] == \
               [(e.name, e.payslips, e.deposits, e.ato_total) for e in b.employers]


@pytest.mark.parametrize("mutate,match", [
    (lambda d: d["case"].update(fortnights=10_000), "fortnights"),
    (lambda d: d["case"].update(fortnights=True), "fortnights"),
    (lambda d: d["case"].update(name="x" * 500), "name"),
    (lambda d: d["case"].update(name="bad\x1b[31mname"), "control"),
    (lambda d: d["case"].update(start="2023-13-45"), "date"),
    (lambda d: d["case"].update(start="1800-01-01"), "1990"),
    (lambda d: d["case"].update(mode="vibes"), "mode"),
    (lambda d: d["case"].update(surprise=1), "unknown"),
    (lambda d: d["payments"].update(paid=[float("nan")] * 13), "paid"),
    (lambda d: d["payments"].update(paid=[float("inf")] * 13), "paid"),
    (lambda d: d["payments"].update(paid=[1.0] * 12), "13"),
    (lambda d: d["payments"].update(paid=[5000.0] * 13), "maximum"),
    (lambda d: d["payments"].update(paid=[-1.0] * 13), "paid"),
    (lambda d: d["benefit"].update(rates=[0.5]), "thresholds"),
    (lambda d: d["benefit"].update(base="780"), "base"),
    (lambda d: d["employer"][0].update(max_daily_gross=0), "max_daily"),
    (lambda d: d["employer"][0].update(end="2023-01-01"), "end is before"),
    (lambda d: d["employer"][0].update(end="2030-01-01"), "inside the case window"),
    (lambda d: d["employer"][0].update(cycle="hourly"), "cycle"),
    (lambda d: d["employer"][0].update(ato_total=1e12), "ato_total"),
    (lambda d: d["employer"].append(copy.deepcopy(d["employer"][0])), "two employers"),
    (lambda d: d["employer"][0].update(payslip=[{"period_start": "2023-07-04", "gross": 1.0}]),
     "pay periods"),
    (lambda d: d.pop("withholding") and d["employer"][0].update(
        deposit=[{"period_start": d["employer"][0]["first_period_start"], "net": 10.0}]),
     "withholding"),
    (lambda d: d["employer"][0].update(payslip=[{"period_start": "2023-07-03", "gross": 1.0,
                                                  "note": "<script>"}]), "unknown"),
    (lambda d: d.update(employer=[d["employer"][0]] * 30), "at most"),
])
def test_bad_fields_rejected(doc, mutate, match):
    d = copy.deepcopy(doc)
    mutate(d)
    with pytest.raises(CaseError, match=match):
        parse_case(d)


def test_fuzzed_text_never_crashes():
    rng = random.Random(7)
    base, _ = generate(9, fortnights=6)
    text = to_toml(base)
    alphabet = string.printable + "\x00é€﻿"
    for _ in range(400):
        t = list(text)
        for _ in range(rng.randint(1, 12)):
            op = rng.random()
            i = rng.randrange(len(t))
            if op < 0.4:
                t[i] = rng.choice(alphabet)
            elif op < 0.7:
                del t[i]
            else:
                t.insert(i, rng.choice(alphabet))
        with contextlib.suppress(CaseError):
            parse_case_text("".join(t))


def test_random_garbage_is_rejected():
    rng = random.Random(1)
    for _ in range(100):
        junk = "".join(rng.choice(string.printable) for _ in range(rng.randint(0, 300)))
        with pytest.raises(CaseError):
            parse_case_text(junk)


def test_file_checks(tmp_path, doc):
    good = tmp_path / "case.toml"
    good.write_text(to_toml(doc), encoding="utf-8")
    assert load_case(good).fortnights == 13
    big = tmp_path / "big.toml"
    big.write_bytes(b"#" * (MAX_FILE_BYTES + 1))
    with pytest.raises(CaseError, match="larger"):
        load_case(big)
    with pytest.raises(CaseError, match="regular"):
        load_case(tmp_path)
    fifo = tmp_path / "pipe"
    os.mkfifo(fifo)
    with pytest.raises(CaseError, match="regular"):
        load_case(fifo)
    with pytest.raises(CaseError, match="cannot open"):
        load_case(tmp_path / "missing.toml")
    bom = tmp_path / "bom.toml"
    bom.write_bytes(b"\xef\xbb\xbf" + to_toml(doc).encode())
    assert load_case(bom).fortnights == 13


def test_html_escapes_everything_and_has_no_script(doc):
    d = copy.deepcopy(doc)
    d["case"]["name"] = '<script>alert(1)</script>"onload=x'
    d["employer"][0]["name"] = "<img src=x onerror=alert(1)>"
    case = parse_case(d)
    page = html_report(analyse(case, draws=60, chains=2, time_limit=3))
    assert "<script" not in page.lower()
    assert "<img" not in page
    assert "&lt;script&gt;" in page
    assert "Content-Security-Policy" in page and "default-src 'none'" in page
    assert "http://" not in page and "https://" not in page


def test_cli_exit_codes(tmp_path, doc, capsys):
    bad = tmp_path / "bad.toml"
    bad.write_text("[case]\nname = 1\n", encoding="utf-8")
    assert main(["bounds", str(bad)]) == 2
    nonutf = tmp_path / "latin1.toml"
    nonutf.write_bytes("[case]\nname = \"caf\xe9\"\n".encode("latin-1"))
    assert main(["bounds", str(nonutf)]) == 2
    with pytest.raises(SystemExit):
        main(["posterior", str(bad), "--draws", "99999999"])


def test_report_refuses_symlink(tmp_path, doc):
    case_file = tmp_path / "c.toml"
    case_file.write_text(to_toml(doc), encoding="utf-8")
    target = tmp_path / "target.html"
    target.write_text("keep", encoding="utf-8")
    link = tmp_path / "link.html"
    link.symlink_to(target)
    assert main(["report", str(case_file), "-o", str(link), "--draws", "20"]) == 2
    assert target.read_text(encoding="utf-8") == "keep"
    assert main(["report", str(case_file), "-o", str(tmp_path / "nope" / "r.html"),
                 "--draws", "20"]) == 2
