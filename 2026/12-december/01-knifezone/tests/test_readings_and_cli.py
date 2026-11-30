import os
from pathlib import Path

import pytest

from knifezone.cli import main
from knifezone.readings import MAX_BYTES, SheetError, format_sheet, parse_sheet, read_sheet
from knifezone.render import write_output
from knifezone.simulate import Defects, simulate_sheet

EXAMPLES = Path(__file__).resolve().parent.parent / "examples"
SHEET = str(EXAMPLES / "eight-inch-f45.txt")
AFTER = str(EXAMPLES / "eight-inch-after-session.txt")
GOOD = "mirror diameter=200 roc=1600\nzones 0 50 80 100\nset 0 0.5 1.2\n"


def test_example_parses():
    sheet = read_sheet(SHEET)
    assert sheet.diameter == pytest.approx(203.2) and len(sheet.sets) == 8 and len(sheet.edges) == 8


def test_format_round_trips():
    sheet = simulate_sheet(150, 1200, Defects(true_conic=-0.9), zones=5, sets=3, seed=2)
    again = parse_sheet(format_sheet(sheet))
    assert again.edges == sheet.edges and again.diameter == sheet.diameter
    assert again.table == pytest.approx(sheet.table, abs=1e-4)


@pytest.mark.parametrize(
    ("text", "message"),
    [
        ("zones 0 50 100\nset 1 2\n", "mirror line"),
        ("mirror diameter=200 roc=1600\nset 1 2\n", "zones line"),
        ("mirror diameter=200 roc=1600\nzones 0 50 100\n", "at least one set"),
        (GOOD + "set 1 2\n", "has 2 readings"),
        (GOOD.replace("set 0 0.5 1.2", "set 0 nan 1"), "finite"),
        (GOOD.replace("set 0 0.5 1.2", "set 0 inf 1"), "finite"),
        (GOOD.replace("set 0 0.5 1.2", "set 0 1e300 1"), "outside"),
        (GOOD.replace("set 0 0.5 1.2", "set 0 __import__('os') 1"), "not a number"),
        (GOOD.replace("roc=1600", "roc=1600 colour=red"), "unknown key"),
        (GOOD.replace("roc=1600", "roc=1600 roc=1700"), "given twice"),
        (GOOD.replace("roc=1600", "roc=300"), "focal ratio"),
        (GOOD.replace("zones 0 50 80 100", "zones 0 80 50 100"), "increase"),
        (GOOD.replace("zones 0 50 80 100", "zones 0 50 80 140"), "outside the mirror"),
        (GOOD + "launch missiles\n", "unknown record"),
        (GOOD + "stroke ;rm-rf tool=0.3 length=0.1\n", "stroke names"),
        (GOOD + "stroke ok tool=0.3\n", "needs length"),
        (GOOD + "stroke ok tool=9 length=0.1\n", "outside"),
        (GOOD.replace("roc=1600", "roc=1600 source=laser"), "moving or fixed"),
        (GOOD + "set 1\x00 2 3\n", "control characters"),
        (GOOD.replace("roc=1600", "roc=1600 conic=11"), "outside"),
        (GOOD.replace("set 0 0.5 1.2", "set 0 " + "9" * 100 + " 1"), "too long"),
    ],
)
def test_hostile_and_broken_sheets_are_rejected(text, message):
    with pytest.raises(SheetError, match=message):
        parse_sheet(text)


def test_size_and_line_caps():
    with pytest.raises(SheetError, match="larger"):
        parse_sheet(GOOD + "#" * (MAX_BYTES + 1))
    with pytest.raises(SheetError, match="lines"):
        parse_sheet(GOOD + "\n" * 5000)
    with pytest.raises(SheetError, match="reading sets"):
        parse_sheet(GOOD + "set 0 0.5 1.2\n" * 250)


def test_file_safety(tmp_path):
    good = tmp_path / "ok.txt"
    good.write_text(GOOD)
    assert read_sheet(str(good)).diameter == 200
    link = tmp_path / "link.txt"
    link.symlink_to(good)
    with pytest.raises(SheetError):
        read_sheet(str(link))
    with pytest.raises(SheetError, match="regular file"):
        read_sheet(str(tmp_path))
    binary = tmp_path / "bin.txt"
    binary.write_bytes(b"\xff\xfe\x00junk")
    with pytest.raises(SheetError, match="UTF-8"):
        read_sheet(str(binary))
    big = tmp_path / "big.txt"
    big.write_bytes(b"#" * (MAX_BYTES + 10))
    with pytest.raises(SheetError, match="larger"):
        read_sheet(str(big))
    with pytest.raises(SheetError, match="cannot open"):
        read_sheet(str(tmp_path / "missing.txt"))


def test_output_writer_refuses_symlinks_and_odd_suffixes(tmp_path):
    target = tmp_path / "secret.svg"
    target.write_text("keep me")
    link = tmp_path / "card.svg"
    link.symlink_to(target)
    with pytest.raises((ValueError, OSError)):
        write_output(str(link), "<svg/>")
    assert target.read_text() == "keep me"
    with pytest.raises(ValueError, match="end in"):
        write_output(str(tmp_path / "card.sh"), "x")
    with pytest.raises(ValueError, match="folder"):
        write_output(str(tmp_path / "nope" / "card.svg"), "x")


@pytest.mark.parametrize(
    "argv",
    [
        ["reduce", SHEET],
        ["reduce", SHEET, "--json"],
        ["conic", SHEET],
        ["star", SHEET],
        ["spread", SHEET, "--samples", "40"],
        ["plan", SHEET, "--pareto", "--samples", "20"],
        ["calibrate", SHEET, AFTER, "--minutes", "sub@0.00=1,sub@0.35=4,sub@0.55=2"],
        ["simulate", "-", "--zones", "5", "--sets", "2"],
    ],
)
def test_every_command_runs(argv, capsys):
    assert main(argv) == 0
    assert capsys.readouterr().out.strip()


def test_card_is_valid_svg_and_escaped(tmp_path, capsys):
    out = tmp_path / "card.svg"
    sheet = parse_sheet(GOOD + "stroke a<b>&c tool=0.3 length=0.1\n".replace("a<b>&c", "x-1"))
    path = tmp_path / "s.txt"
    path.write_text(format_sheet(sheet))
    assert main(["card", str(path), str(out), "--plan"]) == 0
    svg = out.read_text()
    assert svg.startswith("<svg") and svg.rstrip().endswith("</svg>")
    assert "<script" not in svg


def test_cli_reports_errors_cleanly(tmp_path, capsys):
    bad = tmp_path / "bad.txt"
    bad.write_text("mirror diameter=200\n")
    assert main(["reduce", str(bad)]) == 2
    assert "knifezone:" in capsys.readouterr().err
    assert main(["calibrate", SHEET, AFTER, "--minutes", "nonsense=3"]) == 2
    with pytest.raises(SystemExit):
        main(["spread", SHEET, "--samples", "99999999"])
    with pytest.raises(SystemExit):
        main(["plan", SHEET, "--rate", "nan"])


def test_simulate_refuses_to_overwrite_a_directory(tmp_path):
    os.mkdir(tmp_path / "x.txt")
    assert main(["simulate", str(tmp_path / "x.txt")]) == 2
