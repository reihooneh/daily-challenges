import random

import pytest

from unaverage.rules import IncomeTest, RuleError, Withholding, audit
from unaverage.synth import ILLUSTRATIVE_TEST, ILLUSTRATIVE_WITHHOLDING

T = IncomeTest(780.0, (150.0, 256.0), (0.5, 0.6))
W = Withholding(tuple(tuple(b) for b in ILLUSTRATIVE_WITHHOLDING))


def test_payment_closed_form():
    assert T.payment(0) == 780
    assert T.payment(150) == 780
    assert T.payment(200) == pytest.approx(780 - 25)
    assert T.payment(256) == pytest.approx(780 - 53)
    assert T.payment(500) == pytest.approx(780 - 53 - 0.6 * 244)
    assert T.payment(10_000) == 0
    assert T.cutoff == pytest.approx(256 + (780 - 53) / 0.6)
    assert T.payment(T.cutoff) == pytest.approx(0, abs=1e-9)


def test_segments_cover_and_match_payment():
    segs = T.segments()
    assert segs[0][0] == 0 and segs[-1][1] == pytest.approx(T.cutoff)
    for a, b, s in segs:
        for y in (a, (a + b) / 2, b):
            assert T.payment(y) == pytest.approx(T.payment(a) + s * (y - a))
    assert [round(s, 9) for *_, s in segs] == [0.0, -0.5, -0.6]


def test_thresholds_past_cutoff_dropped():
    t = IncomeTest(100.0, (0.0, 50.0, 5000.0), (1.0, 0.5, 0.2))
    assert t.cutoff == 150.0          # $50 at 100 %, then $100 at 50 %
    assert all(b <= 150.0 + 1e-9 for _, b, _ in t.segments())
    assert len(t.segments()) == 2


@pytest.mark.parametrize("kw", [
    dict(base=0.0, thresholds=(1.0,), rates=(0.5,)),
    dict(base=100.0, thresholds=(5.0, 5.0), rates=(0.5, 0.5)),
    dict(base=100.0, thresholds=(5.0,), rates=(float("nan"),)),
    dict(base=100.0, thresholds=(5.0,), rates=(0.0,)),
    dict(base=float("inf"), thresholds=(5.0,), rates=(0.5,)),
    dict(base=100.0, thresholds=(), rates=()),
    dict(base=100.0, thresholds=(True,), rates=(0.5,)),
])
def test_bad_rules_rejected(kw):
    with pytest.raises(RuleError):
        IncomeTest(**kw)


def test_last_rate_zero_never_cuts_off():
    with pytest.raises(RuleError):
        _ = IncomeTest(100.0, (5.0, 50.0), (0.1, 0.0)).cutoff


def test_withholding_examples():
    assert W.withheld_cents(30_000, "weekly") == 0            # below the first bracket
    # $400 a week: round(0.16 * 400.99 - 57.8462) = round(6.312...) = 6
    assert W.withheld_cents(40_000, "weekly") == 600
    # fortnightly is twice the weekly amount on half the pay
    assert W.withheld_cents(80_000, "fortnightly") == 1200


@pytest.mark.parametrize("cycle", ["weekly", "fortnightly", "monthly"])
def test_gross_candidates_invert_exactly(cycle):
    rng = random.Random(42)
    for _ in range(300):
        g = rng.randrange(0, 1_500_000)
        ded = rng.choice([0, 0, 2500])
        net = W.net_cents(g, cycle, ded)
        if net < 0:
            continue
        cands = W.gross_candidates(net, cycle, ded)
        assert g in cands
        for c in cands:
            assert W.net_cents(c, cycle, ded) == net


def test_net_pay_can_step_down_so_several_grosses_match():
    # rounding makes net pay non-monotone at cent resolution somewhere in this range
    found = False
    for g in range(36_100, 120_000, 1):
        if W.net_cents(g + 1, "weekly") < W.net_cents(g, "weekly"):
            found = True
            break
    assert found


def test_audit_flags_poverty_trap_and_rate_drops():
    trap = IncomeTest(500.0, (100.0,), (1.1,))
    au = audit(trap, None)
    assert any("never pays" in w for w in au.warnings)
    au2 = audit(IncomeTest(**{k: tuple(v) if isinstance(v, list) else v
                              for k, v in ILLUSTRATIVE_TEST.items()}), W)
    assert any("falls" in w for w in au2.warnings)
    assert au2.cutoff == pytest.approx(T.cutoff)
    assert max(b["combined"] for b in au2.bands) < 1.0


@pytest.mark.parametrize("br", [
    ((100.0, 1.2, 0.0),), ((100.0, 0.1, 0.0), (50.0, 0.2, 0.0)), ((100.0, 0.1),), (),
])
def test_bad_withholding_rejected(br):
    with pytest.raises(RuleError):
        Withholding(br)
