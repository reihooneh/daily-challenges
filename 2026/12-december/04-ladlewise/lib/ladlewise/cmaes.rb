# frozen_string_literal: true

require_relative 'linalg'

module Ladlewise
  # Covariance Matrix Adaptation Evolution Strategy, (mu/mu_w, lambda) with
  # rank-one and rank-mu updates and cumulative step-size adaptation, following
  # N. Hansen, "The CMA Evolution Strategy: A Tutorial" (arXiv:1604.00772).
  # Derivative-free, so it copes with an objective that jumps whenever a ladle
  # moves past a thermostat click.
  class CMAES
    Result = Struct.new(:x, :f, :evals, :generations, :history, :sigma, keyword_init: true)

    def initialize(dim, seed: 1, sigma: 0.5, popsize: nil)
      raise ArgumentError, 'dimension must be 1..40' unless dim.between?(1, 40)

      @n = dim
      @rng = Random.new(seed)
      @sigma0 = sigma
      @lambda = popsize || (4 + (3 * Math.log(dim)).floor)
      @mu = @lambda / 2
      raw = Array.new(@mu) { |i| Math.log(@mu + 0.5) - Math.log(i + 1) }
      s = raw.sum
      @w = raw.map { |v| v / s }
      @mueff = 1.0 / @w.sum { |v| v * v }
      n = @n.to_f
      @cs = (@mueff + 2) / (n + @mueff + 5)
      @ds = 1 + 2 * [0.0, Math.sqrt((@mueff - 1) / (n + 1)) - 1].max + @cs
      @cc = (4 + @mueff / n) / (n + 4 + 2 * @mueff / n)
      @c1 = 2 / (((n + 1.3)**2) + @mueff)
      @cmu = [1 - @c1, 2 * (@mueff - 2 + 1 / @mueff) / (((n + 2)**2) + @mueff)].min
      @chin = Math.sqrt(n) * (1 - 1 / (4 * n) + 1 / (21 * n * n))
    end

    attr_reader :lambda

    def minimize(x0, max_evals: 300, deadline: nil, &f)
      n = @n
      m = x0.map(&:to_f)
      sigma = @sigma0
      c = Array.new(n) { |i| Array.new(n) { |j| i == j ? 1.0 : 0.0 } }
      ps = Array.new(n, 0.0)
      pc = Array.new(n, 0.0)
      best_x = m.dup
      best_f = f.call(m)
      evals = 1
      gen = 0
      history = [[evals, best_f]]
      while evals + @lambda <= max_evals
        break if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        gen += 1
        evals_b, b, d = decompose(c)
        pop = Array.new(@lambda) do
          z = Array.new(n) { gauss }
          y = Array.new(n) { |i| (0...n).sum { |k| b[i][k] * d[k] * z[k] } }
          x = Array.new(n) { |i| m[i] + sigma * y[i] }
          [x, y, f.call(x)]
        end
        evals += @lambda
        pop.sort_by! { |e| e[2] }
        if pop[0][2] < best_f
          best_f = pop[0][2]
          best_x = pop[0][0].dup
        end
        history << [evals, best_f]
        old = m
        m = Array.new(n) { |i| (0...@mu).sum { |k| @w[k] * pop[k][0][i] } }
        yw = Array.new(n) { |i| (m[i] - old[i]) / sigma }
        # C^(-1/2) * yw = B D^-1 B^T yw
        bt = Array.new(n) { |k| (0...n).sum { |i| b[i][k] * yw[i] } }
        cinv = Array.new(n) { |i| (0...n).sum { |k| b[i][k] * bt[k] / d[k] } }
        a = Math.sqrt(@cs * (2 - @cs) * @mueff)
        ps = Array.new(n) { |i| (1 - @cs) * ps[i] + a * cinv[i] }
        psn = Math.sqrt(ps.sum { |v| v * v })
        hsig = psn / Math.sqrt(1 - ((1 - @cs)**(2 * gen))) / @chin < 1.4 + 2 / (n + 1.0) ? 1.0 : 0.0
        ac = Math.sqrt(@cc * (2 - @cc) * @mueff)
        pc = Array.new(n) { |i| (1 - @cc) * pc[i] + hsig * ac * yw[i] }
        dh = (1 - hsig) * @cc * (2 - @cc)
        c = Array.new(n) do |i|
          Array.new(n) do |j|
            rank_mu = (0...@mu).sum { |k| @w[k] * pop[k][1][i] * pop[k][1][j] }
            (1 - @c1 - @cmu) * c[i][j] + @c1 * (pc[i] * pc[j] + dh * c[i][j]) + @cmu * rank_mu
          end
        end
        sigma *= Math.exp((@cs / @ds) * (psn / @chin - 1))
        sigma = sigma.clamp(1e-12, 1e6)
        break if sigma * Math.sqrt(evals_b.max) < 1e-9
      end
      Result.new(x: best_x, f: best_f, evals: evals, generations: gen, history: history, sigma: sigma)
    end

    private

    def decompose(c)
      sym = Array.new(@n) { |i| Array.new(@n) { |j| 0.5 * (c[i][j] + c[j][i]) } }
      vals, vecs = Linalg.jacobi_eigen(sym)
      vals = vals.map { |v| [v, 1e-20].max }
      [vals, vecs, vals.map { |v| Math.sqrt(v) }]
    end

    def gauss
      u1 = 1.0 - @rng.rand
      u2 = @rng.rand
      Math.sqrt(-2.0 * Math.log(u1)) * Math.cos(2 * Math::PI * u2)
    end
  end
end
