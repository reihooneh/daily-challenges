# frozen_string_literal: true

module Spanreckon
  # Checks of every layer against something independent: a published example,
  # brute force, plain Monte Carlo, importance sampling and simulated truth.
  module Validation
    ASTM_LOADS = [-2, 1, -3, 5, -1, 3, -4, 4, -2].freeze
    # ASTM E1049-85 (2017) Table X1 example: range => cycles
    ASTM_EXPECTED = { 3 => 0.5, 4 => 1.5, 6 => 0.5, 8 => 1.0, 9 => 0.5 }.freeze

    module_function

    def rainflow(trials: 300, seed: 5)
      got = Hash.new(0.0)
      Rainflow.count(ASTM_LOADS).each { |r, c| got[r] += c }
      astm_ok = got == ASTM_EXPECTED.transform_values(&:to_f)
      rng = Random.new(seed)
      agree = 0
      trials.times do
        seq = Array.new(rng.rand(4..60)) { rng.rand(-50..50) }
        agree += 1 if closed_match?(seq)
      end
      { astm_ok: astm_ok, astm: got.sort.to_h, trials: trials, agree: agree }
    end

    # On a history rotated to start and end at its largest |value|, ASTM counting
    # and the brute-force reservoir picture must give the same damage sum.
    def closed_match?(seq)
      tp = Rainflow.drop_monotone(seq)
      return true if tp.size < 3

      k = tp.each_index.max_by { |i| tp[i].abs }
      closed = Rainflow.drop_monotone(tp[k..] + tp[0..k])
      a = Rainflow.count(closed).sum { |r, c| c * r**3 }
      b = Rainflow.closed_cycles_bruteforce(closed).sum { |r, c| c * r**3 }
      (a - b).abs <= 1e-9 * [a, 1].max
    end

    # Probability of failure three ways: conditional MC, crude MC and subset simulation.
    def reliability(dm, years, crude_n: 60_000, seed: 9)
      years.map do |t|
        cond, cse = Reliability.pf_conditional(dm, [t], samples: 2000, seed: seed)[0]
        crude = cond > 2e-4 ? Reliability.pf_crude(dm, t, samples: crude_n, seed: seed + 1) : nil
        sub = Reliability.pf_subset(dm, t, per_level: 1000, seed: seed + 2)
        { year: t, cond: cond, cond_se: cse, crude: crude, subset: sub[:pf], subset_cov: sub[:cov],
          levels: sub[:levels] }
      end
    end

    # SMC posterior against self-normalised importance sampling from the prior.
    def smc_vs_is(dm, grid, now, particles: 600, is_n: 20_000, seed: 13)
      post = SMC.new([dm], grid, now, particles: particles, steps: 5, seed: seed).run
      smc_samples = Summary.planner_samples(dm, grid, post, 0, particles, now)
      smc = Summary.detail(dm, grid, smc_samples, now, 10, seed)
      scales = Evidence.scales(dm, grid)
      lik = []
      is_samples = Stats.lhs_normal(is_n, 4, seed + 1).map do |z|
        pre = dm.prepare(z[0, 3], z[3])
        lik << Math.exp(Evidence.log_lik(dm, grid, scales, pre, now))
        [pre, 1.0, Evidence.node_likelihood(dm, pre, scales, dm.detail.inspections)]
      end
      ess = Stats.ess(lik)
      ref = Summary.detail(dm, grid, is_samples, now, 10, seed + 2)
      { smc: smc, is: ref, is_ess: ess, diag: post.diag }
    end

    # Simulated truth: draw a detail from the prior, simulate its inspections,
    # infer it back and count how often the 90 % intervals hold the truth.
    def coverage(cfg, base_dm, grid, trials: 40, particles: 250, seed: 17)
      rng = Stats::Normal.new(seed)
      urng = Random.new(seed + 1)
      now = cfg.age
      years = [now - 8, now - 2].select { |y| y > base_dm.detail.installed_year }
      hits = { depth: 0, fail: 0 }
      widths = []
      detected = 0
      trials.times do |k|
        x, pre, tf = nil
        loop do
          x = rng.vector(5)
          pre = base_dm.prepare(x[0, 3], x[3])
          tf = base_dm.failure_year(pre, x[4])
          break if tf > now
        end
        meth = cfg.methods.values[k % cfg.methods.size]
        insp = years.map do |y|
          a = base_dm.depth(pre, x[4], y)
          size = urng.rand < meth.pod(a) ? (a * Math.exp(meth.size_sd_ln * rng.draw)).round(4).clamp(0.0001, 999) : nil
          Inspection.new(year: y, method: meth, size: size)
        end
        detected += 1 if insp.any?(&:detected?)
        d = base_dm.detail.dup
        d.inspections = insp
        dm = DetailModel.new(d, base_dm.spectrum, cfg, calibrate: false)
        dm.set_c(base_dm.mu, base_dm.sigma)
        post = SMC.new([dm], grid, now, particles: particles, steps: 4, seed: seed + 3 * k).run
        s = Summary.detail(dm, grid, Summary.planner_samples(dm, grid, post, 0, particles, now), now, 10, seed + k)
        true_depth = base_dm.depth(pre, x[4], now)
        hits[:depth] += 1 if true_depth.between?(s[:depth][0], s[:depth][2])
        hits[:fail] += 1 if tf.between?(s[:fail_year][0], s[:fail_year][2])
        widths << Math.log(s[:depth][2] / s[:depth][0])
      end
      { trials: trials, depth: hits[:depth], fail: hits[:fail], detected: detected,
        median_log_width: Stats.quantile(widths, 0.5) }
    end

    # Forward simulation of whole lifecycles (with repairs and renewals) against the
    # renewal-equation cost of the same policy. Uses zero traffic growth so that a
    # renewed detail is statistically identical to a new one.
    def lifecycle(cfg, dm_new, grid, opt, sims: 20_000, plan_samples: 1500, seed: 23)
      now = cfg.age
      life = cfg.life
      samples = Summary.prior_samples(dm_new, grid, plan_samples, seed)
      pl = DetailPlanner.new(dm_new, dm_new, grid, samples, samples, now: now, life: life,
                                                                      costs: cfg.costs, rate: cfg.bridge['discount_rate'])
      res = pl.evaluate(opt)
      rel = res.schedule.map { |t| t - now }
      r = Stats.log1p(cfg.bridge['discount_rate'])
      rng = Stats::Normal.new(seed + 1)
      urng = Random.new(seed + 2)
      ci = opt.kind == :none ? 0.0 : opt.method.cost
      costs = Array.new(sims) do
        tau = 0
        total = 0.0
        span = life - now
        loop do
          x = rng.vector(5)
          pre = dm_new.prepare(x[0, 3], x[3])
          tf = dm_new.failure_year(pre, x[4]) - now
          kf = tf.finite? ? tf.ceil : Float::INFINITY
          event = nil
          rel.each do |tr|
            break if tau + tr >= span
            break if kf <= tr

            total += ci * Math.exp(-r * (tau + tr))
            if urng.rand < opt.method.pod(dm_new.depth(pre, x[4], now + tr))
              total += cfg.costs['repair'] * Math.exp(-r * (tau + tr))
              event = tr
              break
            end
          end
          if event.nil?
            break unless kf <= span - tau

            total += cfg.costs['failure'] * Math.exp(-r * (tau + kf - 0.5))
            event = kf
          end
          tau += event
          break if tau >= span
        end
        total
      end
      m = Stats.mean(costs)
      se = Math.sqrt(Stats.variance(costs) / sims)
      { option: opt.label, analytic: res.cost, simulated: m, se: se, z: (res.cost - m) / se }
    end

    def knapsack(trials: 200, seed: 29)
      rng = Random.new(seed)
      agree = 0
      trials.times do
        menus = Array.new(rng.rand(1..5)) { Array.new(rng.rand(1..5)) { [rng.rand * 100, rng.rand * 3] } }
        budget = rng.rand * 6
        a = Allocate.solve(menus, budget)
        b = Allocate.brute(menus, budget)
        ca = a && a.each_with_index.sum { |k, d| menus[d][k][0] }
        cb = b && b.each_with_index.sum { |k, d| menus[d][k][0] }
        agree += 1 if (ca.nil? && cb.nil?) || (ca && cb && (ca - cb).abs < 1e-9)
      end
      { trials: trials, agree: agree }
    end
  end
end
