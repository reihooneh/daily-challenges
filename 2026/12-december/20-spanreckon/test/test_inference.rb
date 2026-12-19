# frozen_string_literal: true

require_relative 'helper'

class TestReliability < Minitest::Test
  include TestHelper
  S = Spanreckon::Stats
  R = Spanreckon::Reliability

  def test_closed_form_case
    dm = small_engine(exact_text).dms[0]
    pre = dm.prepare([0, 0, 0], 0)
    [40, 55, 70].each do |t|
      exact = S.norm_sf(dm.u_star(pre, t))
      cond, = R.pf_conditional(dm, [t], samples: 200)[0]
      assert_in_delta exact, cond, exact * 1e-9
      crude, se = R.pf_crude(dm, t, samples: 20_000)
      assert_in_delta exact, crude, 4 * se + 1e-4
    end
  end

  def test_subset_simulation_on_a_rare_closed_form_event
    dm = small_engine(exact_text).dms[0]
    pre = dm.prepare([0, 0, 0], 0)
    lo = 0.5
    hi = 300.0
    60.times do
      mid = 0.5 * (lo + hi)
      S.norm_sf(dm.u_star(pre, mid)) < 1e-6 ? lo = mid : hi = mid
    end
    t = hi
    exact = S.norm_sf(dm.u_star(pre, t))
    sub = R.pf_subset(dm, t, per_level: 800, seed: 4)
    assert_in_delta Math.log10(exact), Math.log10(sub[:pf]), 0.35
    assert_operator sub[:levels], :>=, 5
  end

  def test_importance_sampled_conditional_agrees_with_subset
    dm = small_engine.dms[1]
    cond, cse = R.pf_conditional(dm, [40], samples: 1500)[0]
    sub = R.pf_subset(dm, 40, per_level: 1000, seed: 6)
    assert_operator cse / cond, :<, 0.1
    assert_in_delta Math.log10(cond), Math.log10(sub[:pf]), 0.3
  end
end

class TestInference < Minitest::Test
  include TestHelper

  def test_no_inspections_gives_survival_only
    eng = small_engine
    dm = eng.dms[0]
    d = dm.detail.dup
    d.inspections = []
    bare = Spanreckon::DetailModel.new(d, dm.spectrum, eng.cfg)
    pre = bare.prepare([0.3, -0.2, 0.1], 0.5)
    sc = Spanreckon::Evidence.scales(bare, eng.grid)
    assert_in_delta Math.log(Spanreckon::Stats.norm_cdf(bare.u_star(pre, 30))),
                    Spanreckon::Evidence.log_lik(bare, eng.grid, sc, pre, 30), 1e-12
  end

  def test_nothing_found_lowers_the_risk_and_a_find_raises_it
    eng = small_engine
    post = eng.posterior(particles: 150, steps: 3)
    s = eng.summaries(post)
    assert_operator s[0][:post][:pf_ahead], :<, s[0][:prior][:pf_ahead]
    assert_operator s[1][:post][:depth][1], :>, s[1][:prior][:depth][1]
    assert_operator s[1][:post][:depth][0], :>, 0.4 # a 1.0 mm find means the crack is not tiny
    assert_equal 150, post.diag[:finite]
  end

  def test_smc_agrees_with_importance_sampling
    eng = small_engine
    dm = eng.dms[1]
    v = Spanreckon::Validation.smc_vs_is(dm, eng.grid, eng.now, particles: 300, is_n: 6000)
    assert_in_delta v[:is][:depth][1], v[:smc][:depth][1], 0.12 * v[:is][:depth][1]
    assert_in_delta Math.log(v[:is][:pf_ahead]), Math.log(v[:smc][:pf_ahead]), 0.5
  end
end
