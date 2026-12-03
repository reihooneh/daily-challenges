# frozen_string_literal: true

require_relative 'session'
require_relative 'cmaes'

module Ladlewise
  # Chooses when to throw water and how much, and how big a heater a room
  # needs. Both sit on top of the session simulator.
  class Planner
    Plan = Struct.new(:ladles, :objective, :metrics, :baseline, :evals, :history, :brute, keyword_init: true)

    MIN_LADLE_ML = 20.0

    def initialize(cfg, seed: 1, deadline: nil)
      @cfg = cfg
      @seed = seed
      @deadline = deadline
      @session = Session.new(cfg, rtol: 1e-4, deadline: deadline)
      @pre = @session.preheat
      @dur_min = cfg['session']['duration_min']
      @max_ml = cfg['plan']['max_ladle_ml']
    end

    attr_reader :pre

    # Lower is better. Mean squared shortfall and overshoot of the felt-heat
    # band, plus penalties for breaking a safety limit, plus a whisper of cost
    # per millilitre so equal plans prefer less water.
    def objective_of(metrics, ladles)
      lim = @cfg['limits']
      water = ladles.sum { |_, ml| ml }
      j = metrics[:deficit] + metrics[:excess]
      over_core = [metrics[:peak_core] - lim['core_max_c'], 0.0].max
      over_skin = [metrics[:peak_surface] - lim['skin_surface_max_c'], 0.0].max
      over_burn = [metrics[:burn_omega] - lim['omega_max'], 0.0].max
      over_water = [water - @cfg['plan']['max_water_ml'], 0.0].max
      j + 4.0 * over_core + 20.0 * (over_core**2) + 4.0 * over_skin + 20.0 * (over_skin**2) +
        10.0 * over_burn + 1e-3 * over_water + 2e-5 * water
    end

    def evaluate(ladles)
      clean = tidy(ladles)
      r = @session.run(clean, pre: @pre)
      [objective_of(r.metrics, clean), r, clean]
    end

    def decode(u)
      k = u.length / 2
      Array.new(k) { |i| [@dur_min * sig(u[2 * i]), @max_ml * sig(u[2 * i + 1])] }
    end

    def encode(ladles)
      ladles.flat_map { |m, ml| [logit(m / @dur_min), logit(ml / @max_ml)] }
    end

    def optimise(count: nil, max_evals: 240, start: nil)
      count ||= @cfg['plan']['ladle_count'].round
      start = initial(count, start || @cfg['session']['ladles'])
      baseline = @cfg['session']['ladles'].empty? ? nil : evaluate(@cfg['session']['ladles'])
      best = nil
      used = 0
      history = []
      pop = nil
      x0 = encode(start)
      restart = 0
      while used < max_evals && restart < 3
        es = CMAES.new(x0.length, seed: @seed + restart, sigma: 0.8, popsize: pop)
        budget = max_evals - used
        break if budget < es.lambda + 1

        res = es.minimize(x0, max_evals: budget, deadline: @deadline) { |u| evaluate(decode(u))[0] }
        res.history.each { |e, f| history << [used + e, f] }
        used += res.evals
        best = res if best.nil? || res.f < best.f
        x0 = best.x
        pop = 2 * es.lambda # IPOP-style: a bigger population on each restart
        restart += 1
      end
      f, r, clean = evaluate(decode(best.x))
      Plan.new(ladles: clean, objective: f, metrics: r.metrics, evals: used, history: history,
               baseline: baseline && { ladles: baseline[2], objective: baseline[0], metrics: baseline[1].metrics })
    end

    # Exhaustive grid over a single ladle (time x volume), the reference the
    # tests and the benchmark hold the evolution strategy against.
    def brute_single(times: 12, volumes: 12)
      best = nil
      times.times do |i|
        volumes.times do |j|
          lad = [[@dur_min * (i + 0.5) / times, @max_ml * (j + 0.5) / volumes]]
          f, = evaluate(lad)
          best = [f, lad] if best.nil? || f < best[0]
        end
      end
      best
    end

    # Smallest heater that has the thermostat satisfied within the preheat
    # time, by bisection on power (warm-up time falls as power rises).
    def self.size_heater(cfg, tol_kw: 0.05, deadline: nil)
      target = cfg['session']['preheat_min'] * 60.0
      raise ConfigError, 'session: preheat_min must be above 0 to size a heater' unless target.positive?

      ready = ->(kw) { ready_time(cfg, kw, deadline) }
      hi = 40.0
      return { power_kw: nil, target_s: target, table: table(cfg, deadline) } if ready.call(hi) > target

      lo = 0.5
      return { power_kw: lo, target_s: target, table: table(cfg, deadline) } if ready.call(lo) <= target

      while hi - lo > tol_kw
        mid = 0.5 * (lo + hi)
        if ready.call(mid) <= target
          hi = mid
        else
          lo = mid
        end
      end
      { power_kw: hi, target_s: target, ready_s: ready.call(hi), table: table(cfg, deadline) }
    end

    def self.ready_time(cfg, kw, deadline = nil)
      c = cfg.with(%w[heater power_kw] => kw, %w[session preheat_min] => 180.0)
      Session.new(c, rtol: 1e-4, deadline: deadline).preheat.ready_s || Float::INFINITY
    end

    def self.table(cfg, deadline)
      [3.6, 4.5, 6.0, 8.0, 9.0, 10.5, 12.0].map { |kw| [kw, ready_time(cfg, kw, deadline)] }
    end

    private

    def initial(count, given)
      lad = given.first(count).map { |m, ml| [m.clamp(0.0, @dur_min), ml.clamp(1.0, @max_ml)] }
      while lad.length < count
        i = lad.length
        lad << [@dur_min * (i + 0.5) / count, 0.3 * @max_ml]
      end
      lad.map { |m, ml| [m.clamp(0.02 * @dur_min, 0.98 * @dur_min), ml.clamp(0.02 * @max_ml, 0.98 * @max_ml)] }
    end

    def tidy(ladles)
      ladles.select { |_, ml| ml >= MIN_LADLE_ML }
            .map { |m, ml| [m.round(2), ml.round] }
            .sort_by(&:first)
    end

    def sig(x)
      1.0 / (1.0 + Math.exp(-x.clamp(-40.0, 40.0)))
    end

    def logit(p)
      p = p.clamp(0.02, 0.98)
      Math.log(p / (1.0 - p))
    end
  end
end
