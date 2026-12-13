import math
from statistics import NormalDist

import numpy as np
import pytest

from unaverage import sampler
from unaverage.evidence import parse_case
from unaverage.synth import ILLUSTRATIVE_TEST

N01 = NormalDist()


def simplex_case(total=1000.0):
    """Eight weekly pay periods, one per half-fortnight, constrained only by the annual
    total: the evidence polytope is a scaled 7-simplex."""
    doc = {"case": {"name": "simplex", "start": "2023-07-03", "fortnights": 4},
           "benefit": dict(ILLUSTRATIVE_TEST),
           "payments": {"paid": [780.0] * 4},
           "employer": [{"name": "A", "start": "2023-07-03", "end": "2023-08-27", "cycle": "weekly",
                         "max_daily_gross": 20_000.0, "ato_total": total}]}
    return parse_case(doc)


def _upper(x):
    return 0.5 * math.erfc(x / math.sqrt(2))      # P(Z > x), accurate in the far tail


def trunc_mean_var(mu, sd, a, b):
    """Closed-form mean and variance of a truncated normal (tail-safe)."""
    if (a - mu) / sd < -5 and (b - mu) / sd < 0:   # mirror a left tail onto the right
        m, v = trunc_mean_var(-mu, sd, -b, -a)
        return -m, v
    al, be = (a - mu) / sd, (b - mu) / sd
    Z = _upper(al) - _upper(be)
    pa, pb = N01.pdf(al), N01.pdf(be)
    m = mu + sd * (pa - pb) / Z
    v = sd**2 * (1 + (al * pa - be * pb) / Z - ((pa - pb) / Z) ** 2)
    return m, v


@pytest.mark.parametrize("mu,sd,a,b", [
    (0, 1, -1, 2), (0, 1, 1.5, math.inf), (0, 1, 6.0, 9.0), (0, 1, -12.0, -7.5),
    (3, 0.5, 0, 1), (0, 1, 5.0, 5.05),
])
def test_truncated_normal_moments(mu, sd, a, b):
    rng = np.random.default_rng(0)
    xs = np.array([sampler.truncated_normal(mu, sd, a, b, rng) for _ in range(20000)])
    assert np.all(xs >= a - 1e-12) and np.all(xs <= b + 1e-12)
    m, v = trunc_mean_var(mu, sd, a, b if math.isfinite(b) else 1e9)
    assert xs.mean() == pytest.approx(m, abs=4 * math.sqrt(v / len(xs)) + 1e-9)
    assert xs.var() == pytest.approx(v, rel=0.08, abs=1e-6)


def test_uniform_on_simplex_gives_beta_marginals():
    case = simplex_case()
    p = sampler.sample(case, prior="flat", draws=1500, chains=4, seed=3)
    assert sampler.build_polytope(case).nx == 8
    # each fortnight holds two of eight pieces: share ~ Beta(2, 6)
    q = p.incomes_q[:, 1] / 1000.0
    beta_median = 0.2285                      # median of Beta(2, 6)
    assert np.allclose(q, beta_median, atol=0.03)
    assert p.rhat < 1.05


def test_flat_and_gamma_marginal_moments():
    case = simplex_case()
    for prior, var in (("flat", 12 / (64 * 9)), ("gamma", None)):
        ys = _draw_incomes(case, prior)
        share = ys / 1000.0
        assert share.mean() == pytest.approx(0.25, abs=0.01)
        if var is None:
            a = 7 / 1.6**2                         # alpha * days with the default lumpy prior
            var = 12 / (64 * (8 * a + 1))
        assert share.var() == pytest.approx(var, rel=0.2)


def _draw_incomes(case, prior):
    """Run the sampler and return every fortnight income draw (flattened)."""
    captured = {}
    orig = sampler.debt_vector

    def spy(case_, Ys):
        captured.setdefault("y", []).append(Ys.copy())
        return orig(case_, Ys)

    sampler.debt_vector = spy
    try:
        sampler.sample(case, prior=prior, draws=1500, chains=4, seed=5)
    finally:
        sampler.debt_vector = orig
    return np.vstack(captured["y"]).ravel()


def test_rhat_and_ess_on_known_chains():
    rng = np.random.default_rng(1)
    iid = rng.normal(size=(4, 2000))
    assert sampler.split_rhat(iid) == pytest.approx(1.0, abs=0.01)
    assert sampler.ess(iid) == pytest.approx(8000, rel=0.15)
    rho = 0.9
    ar = np.zeros((4, 4000))
    for c in range(4):
        for t in range(1, 4000):
            ar[c, t] = rho * ar[c, t - 1] + rng.normal()
    tau = (1 + rho) / (1 - rho)
    assert sampler.ess(ar) == pytest.approx(16000 / tau, rel=0.3)
    stuck = np.vstack([np.zeros(500), np.ones(500)])
    assert sampler.split_rhat(stuck + rng.normal(scale=0.01, size=stuck.shape)) > 2


def test_samples_stay_inside_the_exact_bounds():
    from unaverage.model import debt_bounds
    from unaverage.synth import synthetic_case
    case, _ = synthetic_case(17, fortnights=13)
    b = debt_bounds(case)
    p = sampler.sample(case, draws=300, chains=2, seed=2)
    assert p.debts.min() >= b.low.proven - 0.05
    assert p.debts.max() <= b.high.proven + 0.05


def test_honest_declarations_centre_the_posterior():
    from unaverage.synth import synthetic_case
    case, truth = synthetic_case(2, fortnights=13)
    assert truth.honest
    p = sampler.sample(case, draws=600, chains=4, seed=4)
    assert p.q05 <= truth.debt <= p.q95


def test_point_mass_when_evidence_pins_everything():
    case = simplex_case()
    emp = case.employers[0]
    emp.payslips = {k: 125.0 for k in range(len(emp.periods))}
    p = sampler.sample(case, draws=50, chains=2)
    assert p.dims == 0
    assert np.allclose(p.debts, p.debts.flat[0])


def test_bad_arguments():
    case = simplex_case()
    with pytest.raises(sampler.SamplerError):
        sampler.sample(case, prior="wishful")
    with pytest.raises(sampler.SamplerError):
        sampler.sample(case, draws=10**7)
    with pytest.raises(sampler.SamplerError):
        sampler.sample(case, chains=0)
