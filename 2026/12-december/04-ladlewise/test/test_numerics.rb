# frozen_string_literal: true

require_relative 'helper'

class TestPsychro < Minitest::Test
  P = Ladlewise::Psychro

  def test_saturation_pressure_matches_steam_tables
    # Steam tables: 2.339 kPa at 20 °C, 47.41 kPa at 80 °C, 101.42 kPa at 100 °C.
    assert_in_delta 2339.0, P.p_sat(20.0), 5.0
    assert_in_delta 47_414.0, P.p_sat(80.0), 80.0
    assert_in_delta 101_418.0, P.p_sat(100.0), 150.0
  end

  def test_dew_point_inverts_saturation
    [5.0, 30.0, 55.0, 90.0].each do |t|
      assert_in_delta t, P.dew_point(P.p_sat(t)), 1e-6
    end
  end

  def test_humidity_ratio_round_trip
    [500.0, 5000.0, 30_000.0].each do |pv|
      assert_in_delta pv, P.p_vap(P.humidity_ratio(pv)), 1e-6
    end
  end

  def test_extreme_inputs_stay_finite
    assert P.p_sat(-1e9).finite?
    assert P.p_sat(1e9).finite?
    assert_in_delta(-40.0, P.dew_point(0.0))
  end
end

class TestLinalg < Minitest::Test
  L = Ladlewise::Linalg

  def test_lu_solve_against_known_answer
    a = [[2.0, 1.0, -1.0], [-3.0, -1.0, 2.0], [-2.0, 1.0, 2.0]]
    x = L.solve(a, [8.0, -11.0, -3.0])
    [2.0, 3.0, -1.0].each_with_index { |v, i| assert_in_delta v, x[i], 1e-12 }
  end

  def test_singular_matrix_raises
    assert_raises(ZeroDivisionError) { L.lu([[1.0, 2.0], [2.0, 4.0]]) }
  end

  def test_jacobi_reconstructs_random_symmetric_matrix
    rng = Random.new(4)
    n = 6
    b = Array.new(n) { Array.new(n) { rng.rand - 0.5 } }
    a = Array.new(n) { |i| Array.new(n) { |j| b[i][j] + b[j][i] } }
    vals, v = L.jacobi_eigen(a)
    n.times do |i|
      n.times do |j|
        rec = (0...n).sum { |k| v[i][k] * vals[k] * v[j][k] }
        assert_in_delta a[i][j], rec, 1e-10
      end
    end
  end
end

class TestIntegrators < Minitest::Test
  include Ladlewise

  # y' = A y with eigenvalues -1 and -1000: very stiff.
  A = [[-500.5, 499.5], [499.5, -500.5]].freeze

  def exact(t)
    # eigenvectors (1,1)/sqrt2 for -1 and (1,-1)/sqrt2 for -1000; y0 = (1, 0)
    e1 = Math.exp(-t)
    e2 = Math.exp(-1000.0 * t)
    [0.5 * (e1 + e2), 0.5 * (e1 - e2)]
  end

  def rhs
    ->(_t, y) { [A[0][0] * y[0] + A[0][1] * y[1], A[1][0] * y[0] + A[1][1] * y[1]] }
  end

  def test_trbdf2_is_stable_with_steps_far_beyond_the_explicit_limit
    st = TRBDF2.new(newton_tol: 1e-12)
    y = [1.0, 0.0]
    t = 0.0
    50.times do
      y = st.single(rhs, t, y, 0.1) # explicit methods need h < ~0.003 here
      t += 0.1
    end
    ex = exact(t)
    assert_in_delta ex[0], y[0], 1e-3
    assert_in_delta ex[1], y[1], 1e-3
  end

  def test_trbdf2_is_second_order
    f = ->(t, y) { [-y[0] + Math.sin(t)] }
    sol = ->(t) { 0.5 * (Math.sin(t) - Math.cos(t)) + 1.5 * Math.exp(-t) }
    errs = [40, 80, 160].map do |n|
      st = TRBDF2.new(newton_tol: 1e-13)
      h = 2.0 / n
      y = [1.0]
      n.times { |i| y = st.single(f, i * h, y, h) }
      (y[0] - sol.call(2.0)).abs
    end
    r1 = errs[0] / errs[1]
    r2 = errs[1] / errs[2]
    assert_in_delta 4.0, r1, 0.4
    assert_in_delta 4.0, r2, 0.4
  end

  def test_adaptive_drivers_match_exact_solution
    [TRBDF2.new, DOPRI5.new].each do |st|
      d = Driver.new(st, atol: [1e-9, 1e-9], rtol: 1e-7, h_max: 1.0, h_min: 1e-9)
      _, y, = d.advance(rhs, 0.0, [1.0, 0.0], 2.0)
      ex = exact(2.0)
      assert_in_delta ex[0], y[0], 1e-5, st.name
      assert_in_delta ex[1], y[1], 1e-5, st.name
    end
  end

  def test_explicit_solver_pays_for_stiffness_in_steps
    steps = [TRBDF2.new, DOPRI5.new].map do |st|
      d = Driver.new(st, atol: [1e-6, 1e-6], rtol: 1e-4, h_max: 1.0)
      d.advance(rhs, 0.0, [1.0, 0.0], 5.0)
      d.steps
    end
    assert_operator steps[0] * 5, :<, steps[1], "TR-BDF2 #{steps[0]} vs DOPRI5 #{steps[1]}"
  end

  def test_event_is_located_precisely
    d = Driver.new(DOPRI5.new, atol: [1e-9], rtol: 1e-8, h_max: 5.0)
    f = ->(_t, y) { [-y[0]] }
    t, y, hit = d.advance(f, 0.0, [1.0], 10.0, event: ->(_t, yy) { yy[0] - 0.25 })
    assert hit
    assert_in_delta Math.log(4.0), t, 1e-3
    assert_in_delta 0.25, y[0], 1e-3
  end

  def test_step_budget_is_enforced
    d = Driver.new(DOPRI5.new, atol: [1e-12], rtol: 1e-12, h_max: 1e-3, max_steps: 50)
    assert_raises(SolverError) { d.advance(->(_t, y) { [-y[0]] }, 0.0, [1.0], 10.0) }
  end
end

class TestCMAES < Minitest::Test
  def test_finds_minimum_of_shifted_ellipsoid
    target = [1.0, -2.0, 0.5, 3.0]
    es = Ladlewise::CMAES.new(4, seed: 7, sigma: 1.0)
    res = es.minimize([0.0] * 4, max_evals: 2000) do |x|
      x.each_with_index.sum { |v, i| (10**(i / 2.0)) * ((v - target[i])**2) }
    end
    target.each_with_index { |v, i| assert_in_delta v, res.x[i], 1e-3 }
  end

  def test_rosenbrock_and_reproducibility
    run = lambda do
      Ladlewise::CMAES.new(2, seed: 3, sigma: 0.5).minimize([-1.0, 1.0], max_evals: 3000) do |x|
        100 * ((x[1] - x[0]**2)**2) + ((1 - x[0])**2)
      end
    end
    a = run.call
    b = run.call
    assert_in_delta 1.0, a.x[0], 1e-2
    assert_in_delta 1.0, a.x[1], 2e-2
    assert_equal a.x, b.x
  end

  def test_rejects_silly_dimension
    assert_raises(ArgumentError) { Ladlewise::CMAES.new(0) }
    assert_raises(ArgumentError) { Ladlewise::CMAES.new(500) }
  end
end

class TestSobol < Minitest::Test
  S = Ladlewise::Sensitivity

  def test_ishigami_indices_match_analytic_values
    res = S.sobol(3, 4096, seed: 11, boot: 20) { |u| Ladlewise::Bench.ishigami(u) }
    Ladlewise::Bench::ISHIGAMI_FIRST.each_with_index { |v, i| assert_in_delta v, res[:first][i], 0.05 }
    Ladlewise::Bench::ISHIGAMI_TOTAL.each_with_index { |v, i| assert_in_delta v, res[:total][i], 0.05 }
  end

  def test_additive_function_has_first_equal_total
    res = S.sobol(2, 2048, seed: 2, boot: 10) { |u| u[0] + 2 * u[1] }
    # Var contributions 1/12 and 4/12: indices 0.2 and 0.8
    assert_in_delta 0.2, res[:first][0], 0.04
    assert_in_delta 0.8, res[:first][1], 0.04
    assert_in_delta 0.2, res[:total][0], 0.04
    assert_in_delta 0.8, res[:total][1], 0.04
  end

  def test_latin_hypercube_has_one_point_per_stratum
    pts = S.lhs(10, 3, Random.new(1))
    3.times do |j|
      strata = pts.map { |p| (p[j] * 10).floor }.sort
      assert_equal (0...10).to_a, strata
    end
  end

  def test_quantile
    assert_in_delta 2.5, S.quantile([1.0, 2.0, 3.0, 4.0], 0.5)
    assert S.quantile([], 0.5).nan?
  end
end
