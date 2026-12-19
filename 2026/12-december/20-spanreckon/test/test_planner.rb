# frozen_string_literal: true

require_relative 'helper'

class TestAllocate < Minitest::Test
  def test_dp_matches_brute_force
    r = Spanreckon::Validation.knapsack(trials: 150, seed: 3)
    assert_equal r[:trials], r[:agree]
  end

  def test_infeasible_budget
    assert_nil Spanreckon::Allocate.solve([[[1.0, 2.0]], [[1.0, 2.0]]], 3.0)
  end
end

class TestPlanner < Minitest::Test
  include TestHelper

  def setup
    @eng = small_engine
    @dm = @eng.dms[0]
    @fresh = @eng.renewed(@dm)
    @smp = Spanreckon::Summary.prior_samples(@fresh, @eng.grid, 200, 1)
    @pl = Spanreckon::DetailPlanner.new(@fresh, @fresh, @eng.grid, @smp, @smp, now: 30, life: 70,
                                        costs: @eng.cfg.costs, rate: 0.03)
    @m = @eng.cfg.methods
  end

  def test_no_inspection_cycle_matches_prior_failure_probabilities
    cyc = Spanreckon::Cycle.new(@fresh, @eng.grid, @smp, start: 30, life: 70, earliest: 31, last: 30)
    r = cyc.run(Spanreckon::Option.new(method: @m['mt'], kind: :none, param: 0))
    direct = Spanreckon::Stats.mean(@smp.map { |pre, _, _| Spanreckon::Stats.norm_sf(@fresh.u_star(pre, 70)) })
    assert_in_delta direct, r.pfail.sum, direct * 1e-6
    assert_empty r.schedule
  end

  def test_fixed_and_risk_policies
    fixed = @pl.evaluate(Spanreckon::Option.new(method: @m['mt'], kind: :fixed, param: 4))
    assert_equal (34..69).step(4).to_a, fixed.schedule
    risk = @pl.evaluate(Spanreckon::Option.new(method: @m['mt'], kind: :risk, param: 1e-4))
    assert_operator risk.max_annual, :<=, 1.0001e-4
    none = @pl.evaluate(Spanreckon::Option.new(method: @m['mt'], kind: :none, param: 0))
    assert_operator risk.fractures, :<, none.fractures
    tighter = @pl.evaluate(Spanreckon::Option.new(method: @m['mt'], kind: :risk, param: 1e-5))
    assert_operator tighter.schedule.size, :>=, risk.schedule.size
  end

  def test_renewal_cost_matches_lifecycle_simulation
    cfg0 = @eng.cfg.with_bridge('traffic_growth' => 0.0, 'traffic_growth_sd' => 0.0)
    flat = Spanreckon::DetailModel.new(@fresh.detail, @dm.spectrum, cfg0, calibrate: false)
    flat.set_c(@dm.mu, @dm.sigma)
    opt = Spanreckon::Option.new(method: @m['visual'], kind: :fixed, param: 3)
    lc = Spanreckon::Validation.lifecycle(cfg0, flat, @eng.grid, opt, sims: 3000, plan_samples: 600)
    assert_operator lc[:z].abs, :<, 3.5, lc.inspect
    refute_same cfg0.bridge, @eng.cfg.bridge
    assert_in_delta 0.01, @eng.cfg.bridge['traffic_growth'], 1e-12
  end

  def test_whole_plan_respects_budget
    post = @eng.posterior(particles: 120, steps: 2)
    plan = @eng.plan(post)
    assert plan.feasible?
    assert_operator plan.chosen.sum(&:hours_per_year), :<=, 3.0 + 1e-9
    assert_operator plan.chosen.sum(&:cost), :<=, plan.baseline.sum(&:cost) + 1e-6
    text = Spanreckon::Report.plan(@eng, plan)
    assert_includes text, 'expected fractures'
  end
end
