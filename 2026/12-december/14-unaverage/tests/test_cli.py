from pathlib import Path

from unaverage.analysis import parse_payslip_arg, verdict
from unaverage.cli import main
from unaverage.evidence import load_case
from unaverage.model import debt_bounds
from unaverage.validate import run_study

EX = Path(__file__).resolve().parent.parent / "examples"


def test_every_command_runs(tmp_path, capsys):
    honest = str(EX / "honest-casual.toml")
    assert main(["rules", honest]) == 0
    assert "Payment stops" in capsys.readouterr().out
    assert main(["average", honest]) == 0
    assert "Income averaging gives a net debt" in capsys.readouterr().out
    assert main(["bounds", honest, "--time-limit", "5"]) == 0
    out = capsys.readouterr().out
    assert "Smallest debt" in out and "does not establish" in out
    assert main(["ribbon", honest]) == 0
    assert "allowed by the evidence" in capsys.readouterr().out
    assert main(["posterior", honest, "--draws", "60", "--chains", "2"]) == 0
    assert "90% interval" in capsys.readouterr().out
    assert main(["whatif", honest, "--payslip", "Bayview Hotel|2023-11-09|1500",
                 "--time-limit", "5"]) == 0
    assert "with the payslip" in capsys.readouterr().out
    out_html = tmp_path / "r.html"
    assert main(["report", honest, "-o", str(out_html), "--draws", "60"]) == 0
    assert out_html.read_text(encoding="utf-8").startswith("<!doctype html>")
    ex = tmp_path / "ex.toml"
    assert main(["example", "-o", str(ex), "--seed", "3"]) == 0
    assert load_case(ex).fortnights == 26


def test_payslip_argument_parsing():
    case = load_case(EX / "honest-casual.toml")
    e, _p, g = parse_payslip_arg(case, "Bayview Hotel|2023-11-09|1500")
    assert case.employers[e].name == "Bayview Hotel" and g == 1500.0
    for bad in ("nope", "Nobody|2023-11-09|1", "Bayview Hotel|2023-11-10|1",
                "Bayview Hotel|2023-11-09|nan", "Bayview Hotel|2023-11-09|-5"):
        try:
            parse_payslip_arg(case, bad)
        except ValueError:
            continue
        raise AssertionError(bad)


def test_verdicts():
    case = load_case(EX / "honest-casual.toml")
    b = debt_bounds(case, time_limit=5)
    case.raised_debt = b.high.proven + 100
    assert verdict(case, b, None).code == "impossible"
    case.raised_debt = (b.low.debt + b.high.debt) / 2
    assert verdict(case, b, None).code == "unproven"
    case.raised_debt = b.low.proven - 1
    assert verdict(case, b, None).code == "supported"
    case.raised_debt = None
    assert verdict(case, b, None).code == "none"


def test_quick_study_is_sound():
    st = run_study(n=3, seed=500, time_limit=3, draws=100, chains=2)
    assert st.contained == st.n
    assert st.provable_false == 0
