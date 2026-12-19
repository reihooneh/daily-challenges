# frozen_string_literal: true

require_relative 'helper'

class TestStats < Minitest::Test
  S = Spanreckon::Stats

  def test_ppf_inverts_cdf_across_tails
    [1e-12, 1e-6, 0.01, 0.3, 0.5, 0.77, 0.999, 1 - 1e-9].each do |p|
      assert_in_delta p, S.norm_cdf(S.norm_ppf(p)), 1e-12 * [1, p / 1e-3].max
    end
    assert_in_delta 1.959963984540054, S.norm_ppf(0.975), 1e-12
    assert_raises(ArgumentError) { S.norm_ppf(0) }
    assert_raises(ArgumentError) { S.norm_ppf(1.5) }
  end

  def test_log_sf_matches_far_tail
    assert_in_delta Math.log(S.norm_sf(7.9)), S.log_sf(7.9), 1e-9
    # Mills ratio asymptote is continuous at the switch
    assert_in_delta S.log_sf(7.999999), S.log_sf(8.0), 1e-4
    assert S.log_sf(40).finite?
  end

  def test_log1p_small_and_large
    assert_in_delta 1e-12, S.log1p(1e-12), 1e-24
    assert_in_delta Math.log(3), S.log1p(2), 1e-15
  end

  def test_halton_is_more_even_than_random
    pts = S.halton_normal(512, 2, 1)
    m = pts.map { |a, _| a }.sum / 512
    assert_in_delta 0, m, 0.02
    assert_in_delta 1, S.variance(pts.map(&:last)), 0.05
  end

  def test_systematic_resample_preserves_proportions
    idx = S.systematic_resample([1, 0, 3], Random.new(1))
    assert_equal 3, idx.size
    refute_includes idx, 1
  end

  def test_weighted_quantile
    assert_equal 2, S.wquantile([1, 2, 3], [1, 10, 1], 0.5)
  end
end

class TestGrid < Minitest::Test
  S = Spanreckon::Stats

  def brute(fun, a, b, n = 200_000)
    h = (b - a) / n
    (0...n).sum { |i| u = a + (i + 0.5) * h; fun.call(u) * S.norm_pdf(u) } * h
  end

  def test_piecewise_linear_integrals_are_exact
    g = Spanreckon::Grid.new(41, lo: -6, hi: 8)
    h = g.u.map { |u| 1.0 / (1 + Math.exp(2 * (u - 1))) }
    tc = g.top_cum(h)
    interp = lambda do |u|
      j = ((u - g.lo) / g.step).floor.clamp(0, g.size - 2)
      h[j] + (h[j + 1] - h[j]) * (u - g.u[j]) / g.step
    end
    [[-1.3, 0.4], [0.17, 2.9], [-5.5, 7.2]].each do |a, b|
      assert_in_delta brute(interp, a, b), g.between(h, tc, a, b), 1e-9
    end
    assert_in_delta S.norm_sf(3.3), g.tail(Array.new(41, 1.0), g.top_cum(Array.new(41, 1.0)), 3.3), 1e-15
  end

  def test_locate_matches_tail
    g = Spanreckon::Grid.new(31)
    h = g.u.map { |u| Math.exp(-0.1 * u * u) }
    tc = g.top_cum(h)
    [-9, -6.5, 0.123, 8.4, 9].each { |x| assert_in_delta g.tail(h, tc, x), g.tail_at(h, tc, g.locate(x)), 1e-15 }
  end

  def test_sample_below_follows_the_density
    g = Spanreckon::Grid.new(121)
    ones = Array.new(121, 1.0)
    tc = g.top_cum(ones)
    rng = Random.new(4)
    xs = Array.new(4000) { g.sample_below(ones, tc, 0.5, rng) }
    assert xs.all? { |x| x <= 0.5 }
    frac = xs.count { |x| x < -1 }.to_f / xs.size
    assert_in_delta S.norm_cdf(-1) / S.norm_cdf(0.5), frac, 0.025
  end
end
