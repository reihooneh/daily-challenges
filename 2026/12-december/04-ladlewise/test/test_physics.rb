# frozen_string_literal: true

require_relative 'helper'

class TestPhysics < Minitest::Test
  include TestHelper
  include Ladlewise

  def test_energy_books_balance_with_bather_and_ladles
    %w[trbdf2 dopri5].each do |solver|
      r = Session.new(quick_cfg, stepper: solver).run([[1.0, 150.0], [4.0, 300.0]])
      assert_operator r.metrics[:balance_error], :<, 1e-9, solver
    end
  end

  def test_two_different_solvers_agree
    cfg = quick_cfg
    a = Session.new(cfg, stepper: 'trbdf2', rtol: 1e-6).run(cfg['session']['ladles'])
    b = Session.new(cfg, stepper: 'dopri5', rtol: 1e-6).run(cfg['session']['ladles'])
    assert_in_delta a.metrics[:end_core], b.metrics[:end_core], 2e-3
    assert_in_delta a.metrics[:peak_dew], b.metrics[:peak_dew], 0.05
    assert_in_delta a.ready_s, b.ready_s, 0.5
  end

  # Regression: clipping negative water in the boil term once let the
  # explicit solver overshoot to -71 ml unseen and add phantom steam.
  def test_no_phantom_steam_at_loose_tolerance
    cfg = Config.parse(Bench::STIFF_ROOM)
    ref = Session.new(cfg, stepper: 'dopri5', rtol: 1e-8).run(cfg['session']['ladles'])
    loose = Session.new(cfg, stepper: 'dopri5', rtol: 1e-3).run(cfg['session']['ladles'], record_every: 5.0)
    assert_operator loose.trace.map { |_, y, _| y[Model::MW] }.min, :>, -1e-4
    assert_in_delta ref.metrics[:end_core], loose.metrics[:end_core], 0.01
  end

  def test_room_heats_and_thermostat_cycles
    r = Session.new(quick_cfg).run([])
    refute_nil r.ready_s
    kinds = r.events.map(&:kind)
    assert_includes kinds, :heater_off
    assert_includes kinds, :heater_on
    m = Model.new(quick_cfg)
    o = m.observe(r.trace.last[1])
    assert_in_delta 80.0, o[:sensor], 4.0
  end

  def test_water_makes_steam_and_steam_condenses_on_skin
    cfg = quick_cfg
    dry = Session.new(cfg).run([])
    wet = Session.new(cfg).run([[1.0, 400.0]])
    assert_operator wet.metrics[:peak_dew], :>, dry.metrics[:peak_dew] + 15
    assert_operator wet.metrics[:mean_felt], :>, dry.metrics[:mean_felt]
    assert_operator wet.metrics[:condensing_s], :>, 0
    assert_equal 0.0, dry.metrics[:condensing_s]
  end

  def test_more_water_means_hotter_core
    cfg = quick_cfg
    cores = [0.0, 150.0, 400.0].map do |ml|
      lad = ml.zero? ? [] : [[1.0, ml]]
      Session.new(cfg).run(lad).metrics[:peak_core]
    end
    # A small ladle mostly cools the stones; a big one makes steam that
    # condenses on the skin and heats the body clearly.
    assert_operator cores[2], :>, cores[0] + 0.05
    assert_operator cores[2], :>, cores[1] + 0.05
  end

  def test_bigger_heater_warms_faster
    t = [4.5, 6.0, 9.0].map { |kw| Planner.ready_time(quick_cfg, kw) }
    assert_operator t[0], :>, t[1]
    assert_operator t[1], :>, t[2]
  end

  def test_bather_in_neutral_air_stays_near_37
    cfg = Config.parse(<<~INI)
      [room]
      outdoor_c = 30
      outdoor_rh = 50
      [heater]
      power_kw = 0.5
      setpoint_c = 40
      [session]
      preheat_min = 0
      duration_min = 20
    INI
    r = Session.new(cfg).run([])
    assert_in_delta 37.0, r.metrics[:end_core], 0.25
    assert_operator r.metrics[:peak_skin], :<, 36.0
  end

  def test_core_rise_is_in_published_range_for_a_typical_session
    # Finnish sauna studies report a rise of roughly 0.5-2 °C over 10-20 min.
    cfg = Config.load(File.join(EXAMPLES, 'home-sauna.ini'))
    r = Session.new(cfg).run(cfg['session']['ladles'])
    rise = r.metrics[:peak_core] - 37.0
    assert_operator rise, :>, 0.5
    assert_operator rise, :<, 2.5
  end

  def test_burn_integral_stays_zero_in_normal_sauna
    r = Session.new(quick_cfg).run([[1.0, 200.0]])
    assert_equal 0.0, r.metrics[:burn_omega]
  end

  def test_auto_solver_falls_back_to_trbdf2
    cfg = quick_cfg
    Session.send(:remove_const, :STIFF_STEPS)
    Session.const_set(:STIFF_STEPS, 3)
    s = Session.new(cfg)
    r = s.run([[1.0, 150.0]])
    assert_equal 'trbdf2', r.stats[:solver]
    ref = Session.new(cfg, stepper: 'trbdf2').run([[1.0, 150.0]])
    assert_in_delta ref.metrics[:end_core], r.metrics[:end_core], 1e-9
  ensure
    Session.send(:remove_const, :STIFF_STEPS)
    Session.const_set(:STIFF_STEPS, 4000)
  end

  def test_time_budget_stops_work
    past = Process.clock_gettime(Process::CLOCK_MONOTONIC) - 1
    assert_raises(SolverError) { Session.new(quick_cfg, deadline: past).run([]) }
  end
end

class TestPlanning < Minitest::Test
  include TestHelper
  include Ladlewise

  def test_cmaes_matches_or_beats_exhaustive_grid
    cfg = quick_cfg("[plan]\nfelt_lo = 200\nfelt_hi = 330\n")
    pl = Planner.new(cfg, seed: 2)
    grid_f, = pl.brute_single(times: 10, volumes: 10)
    plan = pl.optimise(count: 1, max_evals: 80, start: [[3.0, 150.0]])
    assert_operator plan.objective, :<=, grid_f + 1e-3
  end

  def test_plan_respects_core_limit
    cfg = quick_cfg("[limits]\ncore_max_c = 37.6\n")
    plan = Planner.new(cfg, seed: 1).optimise(count: 2, max_evals: 60)
    assert_operator plan.metrics[:peak_core], :<=, 37.6 + 0.05
  end

  def test_planned_ladles_are_within_bounds
    cfg = quick_cfg
    plan = Planner.new(cfg, seed: 5).optimise(count: 3, max_evals: 40)
    plan.ladles.each do |m, ml|
      assert m.between?(0.0, 6.0)
      assert ml.between?(Planner::MIN_LADLE_ML, 400.0)
    end
  end

  def test_heater_sizing_agrees_with_a_scan
    cfg = Config.parse("[session]\npreheat_min = 35\n")
    res = Planner.size_heater(cfg, tol_kw: 0.05)
    scan = (2.0..12.0).step(0.25).find { |kw| Planner.ready_time(cfg, kw) <= 35 * 60.0 }
    assert_operator res[:power_kw], :<=, scan + 1e-9
    assert_operator res[:power_kw], :>, scan - 0.25 - 0.05
    assert_operator res[:ready_s], :<=, 35 * 60.0
  end

  def test_sizing_reports_impossible_room
    cfg = Config.parse("[room]\nvolume_m3 = 60\nwall_area_m2 = 200\nwall_u = 5\nach = 20\n[session]\npreheat_min = 5\n")
    assert_nil Planner.size_heater(cfg)[:power_kw]
  end
end
