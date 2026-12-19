# frozen_string_literal: true

require_relative 'helper'

class TestRainflow < Minitest::Test
  R = Spanreckon::Rainflow

  def test_astm_e1049_example
    got = Hash.new(0.0)
    R.count(Spanreckon::Validation::ASTM_LOADS).each { |r, c| got[r] += c }
    assert_equal({ 3 => 0.5, 4 => 1.5, 6 => 0.5, 8 => 1.0, 9 => 0.5 }, got)
  end

  def test_random_closed_histories_match_brute_force
    rng = Random.new(8)
    300.times do
      seq = Array.new(rng.rand(3..40)) { rng.rand(-30..30) }
      assert Spanreckon::Validation.closed_match?(seq), "mismatch for #{seq.inspect}"
    end
  end

  def test_total_half_cycles_conserve_reversals
    rng = Random.new(2)
    100.times do
      tp = R.drop_monotone(Array.new(30) { rng.rand(-10.0..10.0) })
      # every reversal-to-reversal excursion is counted once as a half cycle
      assert_in_delta tp.size - 1, R.count(tp).sum { |_, c| 2 * c }, 1e-9
    end
  end

  def test_gate_removes_noise_but_keeps_big_swings
    sig = (0...400).map { |i| 10 * Math.sin(i / 20.0) + 0.3 * Math.sin(i * 3.1) }
    tp = R.turning_points(sig, 2.0)
    assert_operator tp.size, :<, 12
    assert_operator tp.each_cons(2).map { |a, b| (a - b).abs }.max, :>, 19
    assert_equal [1.0], R.turning_points([1.0], 0)
  end
end

class TestFatigue < Minitest::Test
  include TestHelper

  def test_en_1993_1_9_curve
    sn = Spanreckon::SN
    assert_in_delta 2e6, sn.char_life(71, 71), 1e-3
    sd = 71 * (0.4**(1.0 / 3))
    assert_in_delta 5e6, sn.char_life(71, sd), 1
    sl = sd * (0.05**0.2)
    assert_in_delta 1e8, sn.char_life(71, sl), 100
    assert_equal Float::INFINITY, sn.char_life(71, sl * 0.99)
  end

  def test_g_table_matches_fine_trapezoid_and_inverts
    c = Spanreckon::Crack.new(16, 8)
    a = 2.5
    n = 200_000
    s0 = Math.log(Spanreckon::Crack::A_LO)
    s1 = Math.log(a)
    h = (s1 - s0) / n
    ref = (0...n).sum { |i| c.integrand_s(s0 + (i + 0.5) * h) } * h
    assert_in_delta ref, c.g(a), ref * 2e-4
    [0.001, 0.05, 1.0, 7.9].each { |x| assert_in_delta x, c.ginv(c.g(x)), x * 1e-3 }
    assert_equal c.ginv_sorted([0.1, 1.0, 5.0].map { |x| c.g(x) }).map { |x| x.round(6) },
                 [0.1, 1.0, 5.0].map { |x| c.ginv(c.g(x)).round(6) }
  end

  def test_separated_paris_law_matches_cycle_by_cycle_growth
    c = Spanreckon::Crack.new(20, 10)
    cc = 2e-13
    s = 60.0
    a = 0.2
    blocks = 0
    while a < 3.0
      dk = c.y(a) * s * Math.sqrt(Math::PI * a)
      da = cc * dk**3 * 1000
      # midpoint step
      am = a + 0.5 * da
      a += cc * (c.y(am) * s * Math.sqrt(Math::PI * am))**3 * 1000
      blocks += 1
    end
    predicted = c.ginv(c.g(0.2) + cc * s**3 * blocks * 1000)
    assert_in_delta a, predicted, 0.01 * a
  end

  def test_calibration_reproduces_sn_scatter
    eng = small_engine
    dm = eng.dms[0]
    m = dm.crack.m
    rng = Spanreckon::Stats::Normal.new(1)
    lns = Array.new(4000) do
      x = rng.vector(4)
      head = dm.crack.g_crit - dm.crack.g(dm.a0(x[0]))
      Math.log(head) - dm.ln_c(x[3]) - m * Math.log(dm.yf(x[2])) - m * Math.log(dm.detail.category)
    end
    ln10 = Math.log(10)
    assert_in_delta Math.log(2e6) + 2 * ln10 * 0.2, Spanreckon::Stats.mean(lns), 0.03
    assert_in_delta ln10 * 0.2, Math.sqrt(Spanreckon::Stats.variance(lns)), 0.03
  end

  def test_failure_year_u_star_and_depth_agree
    eng = small_engine
    dm = eng.dms[0]
    rng = Spanreckon::Stats::Normal.new(5)
    20.times do
      x = rng.vector(5)
      pre = dm.prepare(x[0, 3], x[3])
      tf = dm.failure_year(pre, x[4])
      next unless tf.finite? && tf < 300 && tf > 1

      assert_in_delta x[4], dm.u_star(pre, tf), 1e-6
      assert_operator dm.depth(pre, x[4], tf - 0.5), :<, dm.detail.critical_depth
      assert_in_delta dm.detail.critical_depth, dm.depth(pre, x[4], tf + 1e-6), 1e-6
    end
  end

  def test_damage_with_growth_integrates_exactly
    dm = small_engine.dms[0]
    g = 0.02
    n = 20_000
    h = 10.0 / n
    num = (0...n).sum { |i| dm.moment * (1 + g)**(20 + (i + 0.5) * h - 29) } * h
    assert_in_delta num, dm.damage(20, 30, g), num * 1e-8
    assert_in_delta dm.moment * 10, dm.damage(20, 30, 0.0), 1e-6 * dm.moment
  end
end
