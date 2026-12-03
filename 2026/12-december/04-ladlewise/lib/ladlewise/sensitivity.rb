# frozen_string_literal: true

require_relative 'session'

module Ladlewise
  # How much should you trust the answer? The model has knobs nobody measures
  # at home (how leaky the walls are, how fast air changes, how well the
  # stones hand heat to the air...). This module samples them by Latin
  # hypercube for spread bands, and splits the variance of an answer between
  # them with Sobol' indices.
  module Sensitivity
    # [section, key, low multiplier, high multiplier, label]
    FACTORS = [
      ['room', 'wall_u', 0.7, 1.4, 'wall heat loss'],
      ['room', 'ach', 0.5, 2.0, 'ventilation'],
      ['heater', 'stones_ua_w_per_k', 0.6, 1.6, 'stone-to-air transfer'],
      ['room', 'gradient_k_per_m', 0.7, 1.3, 'height gradient'],
      ['bather', 'hc', 0.7, 1.4, 'skin convection'],
      ['bather', 'sweat_gain', 0.7, 1.3, 'sweat response'],
      ['heater', 'evap_s', 0.5, 2.0, 'steam flash time']
    ].freeze

    OUTPUTS = {
      'core' => ['peak core rise, K', ->(r, c) { r.metrics[:peak_core] - c['bather']['core_start_c'] }],
      'felt' => ['mean felt heat, W/m2', ->(r, _) { r.metrics[:mean_felt] }],
      'band' => ['minutes in the felt band', ->(r, _) { r.metrics[:in_band_s] / 60.0 }],
      'ready' => ['warm-up minutes', ->(r, _) { (r.ready_s || Float::INFINITY) / 60.0 }]
    }.freeze

    module_function

    # Map a point of the unit cube to a perturbed config (log-uniform factors).
    def perturb(cfg, u)
      over = {}
      FACTORS.each_with_index do |(sec, key, lo, hi, _), i|
        mult = Math.exp(Math.log(lo) + u[i] * (Math.log(hi) - Math.log(lo)))
        _, min, max, = Config::SCHEMA[sec][key]
        over[[sec, key]] = (cfg[sec][key] * mult).clamp(min, max)
      end
      cfg.with(over)
    end

    def run_one(cfg, u, ladles, deadline)
      Session.new(perturb(cfg, u), rtol: 1e-4, deadline: deadline).run(ladles, record_every: 30.0)
    end

    # Latin hypercube: each axis cut into n strata, one point per stratum,
    # strata paired at random (McKay, Beckman & Conover 1979).
    def lhs(n, k, rng)
      cols = Array.new(k) { (0...n).to_a.shuffle(random: rng).map { |s| (s + rng.rand) / n } }
      Array.new(n) { |i| Array.new(k) { |j| cols[j][i] } }
    end

    def quantile(sorted, q)
      return Float::NAN if sorted.empty?

      pos = q * (sorted.length - 1)
      lo = pos.floor
      hi = pos.ceil
      sorted[lo] + (pos - lo) * (sorted[hi] - sorted[lo])
    end

    # Spread of the session under uncertain inputs: metric quantiles and
    # per-time bands of core temperature, bench temperature and felt heat.
    def spread(cfg, ladles, runs: 40, seed: 1, deadline: nil)
      rng = Random.new(seed)
      results = lhs(runs, FACTORS.length, rng).map { |u| run_one(cfg, u, ladles, deadline) }
      keys = %i[peak_core mean_felt in_band_s peak_dew peak_surface]
      stats = keys.to_h do |k|
        v = results.map { |r| r.metrics[k] }.sort
        [k, [quantile(v, 0.05), quantile(v, 0.5), quantile(v, 0.95)]]
      end
      ready = results.map { |r| r.ready_s || Float::INFINITY }.sort
      stats[:ready_s] = [quantile(ready, 0.05), quantile(ready, 0.5), quantile(ready, 0.95)]
      len = results.map { |r| r.trace.length }.min
      model = Model.new(cfg)
      bands = Array.new(len) do |i|
        obs = results.map { |r| model.observe(r.trace[i][1]) }
        b = { t: results[0].trace[i][0] }
        %i[core bench felt].each do |key|
          v = obs.map { |o| o[key] }.sort
          b[key] = [quantile(v, 0.05), quantile(v, 0.5), quantile(v, 0.95)]
        end
        b
      end
      { runs: runs, stats: stats, bands: bands }
    end

    # First-order (Saltelli et al. 2010) and total-effect (Jansen 1999) Sobol'
    # indices from N*(k+2) evaluations, with bootstrap 90 % intervals.
    # The block receives a point in [0,1]^k and returns a number.
    def sobol(k, n, seed: 1, boot: 200)
      rng = Random.new(seed)
      a = lhs(n, k, rng)
      b = lhs(n, k, rng)
      fa = a.map { |u| yield(u) }
      fb = b.map { |u| yield(u) }
      fab = Array.new(k) do |i|
        a.each_with_index.map do |row, r|
          mixed = row.dup
          mixed[i] = b[r][i]
          yield(mixed)
        end
      end
      est = indices(fa, fb, fab, (0...n).to_a)
      reps = Array.new(boot) { indices(fa, fb, fab, Array.new(n) { rng.rand(n) }) }
      ci = lambda do |sel, i|
        v = reps.map { |s| s[sel][i] }.select(&:finite?).sort
        [quantile(v, 0.05), quantile(v, 0.95)]
      end
      {
        first: est[:first], total: est[:total], variance: est[:variance], evals: n * (k + 2),
        first_ci: Array.new(k) { |i| ci.call(:first, i) },
        total_ci: Array.new(k) { |i| ci.call(:total, i) }
      }
    end

    def indices(fa, fb, fab, rows)
      all = rows.map { |r| fa[r] } + rows.map { |r| fb[r] }
      mean = all.sum / all.length
      var = all.sum { |v| (v - mean)**2 } / (all.length - 1)
      n = rows.length.to_f
      first = fab.map do |col|
        var.positive? ? rows.sum { |r| fb[r] * (col[r] - fa[r]) } / n / var : 0.0
      end
      total = fab.map do |col|
        var.positive? ? rows.sum { |r| (fa[r] - col[r])**2 } / (2.0 * n) / var : 0.0
      end
      { first: first, total: total, variance: var }
    end

    def sobol_session(cfg, ladles, output: 'core', n: 16, seed: 1, deadline: nil)
      label, fn = OUTPUTS.fetch(output) { raise ArgumentError, "unknown output #{output}" }
      res = sobol(FACTORS.length, n, seed: seed) do |u|
        v = fn.call(run_one(cfg, u, ladles, deadline), cfg)
        v.finite? ? v : 1e6
      end
      res.merge(label: label, factors: FACTORS.map(&:last))
    end
  end
end
