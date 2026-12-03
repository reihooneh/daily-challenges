# frozen_string_literal: true

require_relative 'linalg'

module Ladlewise
  class SolverError < StandardError; end
  class NewtonFailure < StandardError; end

  # TR-BDF2 (Bank et al. 1985; Hosea & Shampine 1996): a trapezoidal stage to
  # t + gamma*h, then a BDF2 stage to t + h. It is L-stable, so the
  # seconds-long flash of water off the stones and the hour-long warming of
  # the panelling can share one step size. With gamma = 2 - sqrt(2) both stages
  # use the same iteration matrix (I - c*h*J), so one Jacobian and one LU serve
  # the whole step. Local error is estimated by step doubling.
  class TRBDF2
    GAMMA = 2.0 - Math.sqrt(2.0)
    C = GAMMA / 2.0 # equals (1 - gamma) / (2 - gamma) for this gamma
    W_G = 1.0 / (GAMMA * (2.0 - GAMMA))
    W_N = ((1.0 - GAMMA)**2) / (GAMMA * (2.0 - GAMMA))

    attr_accessor :weights

    def initialize(newton_tol: 1e-3, max_newton: 8)
      @newton_tol = newton_tol
      @max_newton = max_newton
      @weights = nil
      @jac = nil
      @age = 0
    end

    def name
      'TR-BDF2'
    end

    def err_exp
      1.0 / 3.0
    end

    # The Jacobian is reused for up to REUSE steps (simplified Newton copes
    # with a stale matrix); a Newton failure forces a fresh one.
    REUSE = 8

    def attempt(f, t, y, h)
      if @jac.nil? || @age >= REUSE
        @jac = jacobian(f, t, y)
        @age = 0
      end
      @age += 1
      jac = @jac
      big = single(f, t, y, h, jac)
      half = single(f, t, y, 0.5 * h, jac)
      two = single(f, t + 0.5 * h, half, 0.5 * h, jac)
      err = Array.new(y.length) { |i| (two[i] - big[i]) / 3.0 }
      [two, err]
    end

    def single(f, t, y, h, jac = nil)
      jac ||= jacobian(f, t, y)
      n = y.length
      mat = Array.new(n) { |i| Array.new(n) { |j| (i == j ? 1.0 : 0.0) - C * h * jac[i][j] } }
      fact = Linalg.lu(mat)
      f0 = f.call(t, y)
      tg = t + GAMMA * h
      b1 = Array.new(n) { |i| y[i] + C * h * f0[i] }
      guess = Array.new(n) { |i| y[i] + GAMMA * h * f0[i] }
      yg = newton(f, tg, b1, guess, h, fact)
      b2 = Array.new(n) { |i| W_G * yg[i] - W_N * y[i] }
      guess2 = Array.new(n) { |i| yg[i] + (yg[i] - y[i]) * (1.0 - GAMMA) / GAMMA }
      newton(f, t + h, b2, guess2, h, fact)
    rescue NewtonFailure
      @jac = nil
      raise
    end

    def reset
      @jac = nil
    end

    private

    # Solve x - C*h*f(t, x) = b by simplified Newton with a frozen matrix.
    def newton(f, t, b, x, h, fact)
      x = x.dup
      @max_newton.times do
        fx = f.call(t, x)
        res = Array.new(x.length) { |i| b[i] + C * h * fx[i] - x[i] }
        dx = Linalg.lu_solve(fact, res)
        size = 0.0
        x.length.times do |i|
          x[i] += dx[i]
          w = @weights ? @weights[i] : 1.0
          s = (dx[i] * w).abs
          size = s if s > size
        end
        return x if size < @newton_tol
      end
      raise NewtonFailure, 'Newton iteration did not converge'
    end

    def jacobian(f, t, y)
      n = y.length
      f0 = f.call(t, y)
      cols = Array.new(n) do |j|
        d = 1e-7 * [y[j].abs, 1.0].max
        yp = y.dup
        yp[j] += d
        fp = f.call(t, yp)
        Array.new(n) { |i| (fp[i] - f0[i]) / d }
      end
      Array.new(n) { |i| Array.new(n) { |j| cols[j][i] } }
    end
  end

  # Dormand-Prince 5(4), the explicit reference. Accurate, but its stability
  # region forces tiny steps whenever the stiff parts of the model are awake.
  class DOPRI5
    A = [
      [],
      [1.0 / 5],
      [3.0 / 40, 9.0 / 40],
      [44.0 / 45, -56.0 / 15, 32.0 / 9],
      [19_372.0 / 6561, -25_360.0 / 2187, 64_448.0 / 6561, -212.0 / 729],
      [9017.0 / 3168, -355.0 / 33, 46_732.0 / 5247, 49.0 / 176, -5103.0 / 18_656],
      [35.0 / 384, 0.0, 500.0 / 1113, 125.0 / 192, -2187.0 / 6784, 11.0 / 84]
    ].freeze
    CS = [0.0, 0.2, 0.3, 0.8, 8.0 / 9, 1.0, 1.0].freeze
    B4 = [5179.0 / 57_600, 0.0, 7571.0 / 16_695, 393.0 / 640, -92_097.0 / 339_200, 187.0 / 2100, 1.0 / 40].freeze

    attr_accessor :weights

    def name
      'Dormand-Prince 5(4)'
    end

    def reset; end

    def err_exp
      0.2
    end

    def attempt(f, t, y, h)
      ks = stages(f, t, y, h)
      n = y.length
      ynew = Array.new(n) { |i| y[i] + h * (0..5).sum { |s| A[6][s] * ks[s][i] } }
      err = Array.new(n) do |i|
        h * (0..6).sum { |s| ((s < 6 ? A[6][s] : 0.0) - B4[s]) * ks[s][i] }
      end
      [ynew, err]
    end

    def single(f, t, y, h)
      attempt(f, t, y, h)[0]
    end

    private

    def stages(f, t, y, h)
      n = y.length
      ks = []
      7.times do |s|
        ys = Array.new(n) { |i| y[i] + h * (0...s).sum { |r| A[s][r] * ks[r][i] } }
        ks << f.call(t + CS[s] * h, ys)
      end
      ks
    end
  end

  # Adaptive driver shared by both steppers: error control, step bounds, a
  # step budget, and location of a sign change in an event function by
  # bisection on the step length.
  class Driver
    attr_reader :steps, :rejects, :evals

    def initialize(stepper, atol:, rtol: 1e-4, h_max: 20.0, h_min: 1e-4, max_steps: 200_000, skip_error: [])
      @stepper = stepper
      @skip = skip_error
      @atol = atol
      @rtol = rtol
      @h_max = h_max
      @h_min = h_min
      @max_steps = max_steps
      @steps = 0
      @rejects = 0
      @evals = 0
      @h = 1.0
    end

    # Integrate from t to t_end. Stops early at the first sign change of
    # event.(t, y) and returns [t, y, true]; otherwise [t_end, y, false].
    def advance(rhs, t, y, t_end, event: nil, on_step: nil)
      f = lambda do |tt, yy|
        @evals += 1
        rhs.call(tt, yy)
      end
      @stepper.reset
      g_old = event&.call(t, y)
      while t < t_end - 1e-9
        h = [@h, t_end - t, @h_max].min
        @stepper.weights = weights(y)
        begin
          ynew, err = @stepper.attempt(f, t, y, h)
          e = err_norm(err, y, ynew)
        rescue NewtonFailure, ZeroDivisionError
          e = Float::INFINITY
        end
        if e > 1.0 || !ynew.all?(&:finite?)
          @rejects += 1
          @h = h * (e.finite? ? [0.2, 0.9 * (e**-@stepper.err_exp)].max : 0.25)
          raise SolverError, "step size underflow at t = #{t.round(3)} s" if @h < @h_min

          next
        end
        @steps += 1
        raise SolverError, "more than #{@max_steps} steps" if @steps > @max_steps

        if event
          g_new = event.call(t + h, ynew)
          if g_old.nonzero? && (g_old.negative? != g_new.negative?)
            te, ye = locate(f, t, y, h, event, g_old)
            on_step&.call(te, ye)
            @h = [h, 1.0].min
            return [te, ye, true]
          end
          g_old = g_new
        end
        t += h
        y = ynew
        on_step&.call(t, y)
        fac = e.zero? ? 4.0 : (0.9 * (e**-@stepper.err_exp)).clamp(0.2, 4.0)
        @h = h * fac
      end
      [t_end, y, false]
    end

    private

    def locate(f, t, y, h, event, g_old)
      lo = 0.0
      hi = 1.0
      yhi = nil
      14.times do
        mid = 0.5 * (lo + hi)
        ym = @stepper.single(f, t, y, mid * h)
        gm = event.call(t + mid * h, ym)
        if gm.negative? == g_old.negative?
          lo = mid
        else
          hi = mid
          yhi = ym
        end
      end
      yhi ||= @stepper.single(f, t, y, hi * h)
      [t + hi * h, yhi]
    end

    def weights(y)
      Array.new(y.length) { |i| 1.0 / (@atol[i] + @rtol * y[i].abs) }
    end

    def err_norm(err, y, ynew)
      worst = 0.0
      err.each_with_index do |e, i|
        next if @skip.include?(i)

        sc = @atol[i] + @rtol * [y[i].abs, ynew[i].abs].max
        r = (e / sc).abs
        worst = r if r > worst
      end
      worst
    end
  end
end
