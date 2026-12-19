# frozen_string_literal: true

module Spanreckon
  # The likelihood of a detail's inspection history, evaluated at every grid node u.
  module Evidence
    module_function

    def scales(dm, grid)
      grid.u.map { |u| Math.exp(dm.ln_c(u)) }
    end

    # Crack depths at all nodes at service year t for one prepared sample.
    # Only the first `upto` + 1 nodes are computed when given (the rest are never
    # integrated because the detail is known to have survived).
    def depths(dm, pre, scales, year, upto = nil)
      d = dm.damage(dm.detail.installed_year, year, pre[2])
      k = pre[1] * d
      sc = upto ? scales[0..upto] : scales
      dm.crack.ginv_sorted(sc.map { |s| pre[0] + s * k })
    end

    def outcome_factor(ins, depth)
      p = ins.method.pod(depth)
      return 1.0 - p unless ins.detected?

      sd = ins.method.size_sd_ln
      z = (Math.log(ins.size) - Math.log(depth)) / sd
      p * Math.exp(-0.5 * z * z) / (ins.size * sd * Math.sqrt(2 * Math::PI))
    end

    # h[j] = product over past inspections of P(outcome | u_j).
    def node_likelihood(dm, pre, scales, inspections, upto = nil)
      h = Array.new(scales.size, 1.0)
      inspections.each do |ins|
        ds = depths(dm, pre, scales, ins.year, upto)
        ds.each_with_index { |a, j| h[j] *= outcome_factor(ins, a) }
      end
      h
    end

    # log P(history and still in service at `now` | x_a0, x_b, x_y, x_g).
    def log_lik(dm, grid, scales, pre, now)
      us = dm.u_star(pre, now)
      if dm.detail.inspections.empty?
        v = Stats.norm_cdf(us)
        return v.positive? ? Math.log(v) : -Float::INFINITY
      end
      h = node_likelihood(dm, pre, scales, dm.detail.inspections, grid.last_node(us))
      tc = grid.top_cum(h)
      v = grid.below(h, tc, us)
      v.positive? ? Math.log(v) : -Float::INFINITY
    end
  end

  # Adaptive-tempering sequential Monte Carlo (Del Moral, Doucet & Jasra 2006) over
  # the bridge-wide traffic growth and every detail's flaw, stress and geometry
  # variables, with ln C integrated out exactly on the grid. Moves are blockwise
  # preconditioned Crank-Nicolson proposals (Cotter et al. 2013), which leave the
  # standard-normal prior invariant, so acceptance depends on the likelihood only.
  class SMC
    Posterior = Struct.new(:xg, :zs, :weights, :diag, keyword_init: true)

    def initialize(dms, grid, now, particles: 600, steps: 5, seed: 7)
      @dms = dms
      @grid = grid
      @now = now
      @n = particles
      @steps = steps
      @rng = Random.new(seed)
      @normal = Stats::Normal.new(seed + 1)
      @scales = dms.map { |dm| Evidence.scales(dm, grid) }
      @nd = dms.size
    end

    def loglik_d(d, xg, z)
      dm = @dms[d]
      Evidence.log_lik(dm, @grid, @scales[d], dm.prepare(z, xg), @now)
    end

    def run
      xg = Array.new(@n) { @normal.draw }
      zs = Array.new(@n) { Array.new(@nd) { @normal.vector(3) } }
      ll = Array.new(@n) { |i| Array.new(@nd) { |d| loglik_d(d, xg[i], zs[i][d]) } }
      beta = 0.0
      log_z = 0.0
      stages = 0
      rho = Array.new(@nd + 1, 0.5)
      acc_hist = []
      while beta < 1.0 - 1e-12
        stages += 1
        raise ConfigError, 'tempering did not converge in 60 stages' if stages > 60

        tot = ll.map(&:sum)
        nb = next_beta(tot, beta)
        inc = tot.map { |l| (nb - beta) * l }
        log_z += Stats.logsumexp(inc) - Math.log(@n)
        m = inc.max
        w = inc.map { |v| Math.exp(v - m) }
        idx = Stats.systematic_resample(w, @rng)
        xg = idx.map { |i| xg[i] }
        zs = idx.map { |i| zs[i].map(&:dup) }
        ll = idx.map { |i| ll[i].dup }
        beta = nb
        acc = move(xg, zs, ll, beta, rho)
        acc_hist << acc
      end
      ok = ll.count { |row| row.all?(&:finite?) }
      Posterior.new(xg: xg, zs: zs, weights: Array.new(@n, 1.0 / @n),
                    diag: { stages: stages, log_evidence: log_z, acceptance: acc_hist.last || [],
                            rho: rho, particles: @n, finite: ok })
    end

    private

    # Largest step keeping the effective sample size at half the particles.
    def next_beta(tot, beta)
      ess_at = lambda do |b|
        inc = tot.map { |l| (b - beta) * l }
        m = inc.max
        return 0.0 unless m.finite?

        Stats.ess(inc.map { |v| Math.exp(v - m) })
      end
      return 1.0 if ess_at.call(1.0) >= 0.5 * @n

      lo = beta
      hi = 1.0
      40.times do
        mid = 0.5 * (lo + hi)
        if ess_at.call(mid) >= 0.5 * @n
          lo = mid
        else
          hi = mid
        end
      end
      [lo, beta + 1e-6].max
    end

    def pcn(x, r)
      c = Math.sqrt(1 - r * r)
      x.map { |v| c * v + r * @normal.draw }
    end

    def move(xg, zs, ll, beta, rho)
      acc = Array.new(@nd + 1, 0)
      tries = Array.new(@nd + 1, 0)
      @steps.times do
        @n.times do |i|
          # Traffic growth block: changes every detail's likelihood.
          cand = pcn([xg[i]], rho[0])[0]
          nl = Array.new(@nd) { |d| loglik_d(d, cand, zs[i][d]) }
          tries[0] += 1
          if accept?(beta * (nl.sum - ll[i].sum))
            xg[i] = cand
            ll[i] = nl
            acc[0] += 1
          end
          @nd.times do |d|
            cz = pcn(zs[i][d], rho[d + 1])
            l = loglik_d(d, xg[i], cz)
            tries[d + 1] += 1
            next unless accept?(beta * (l - ll[i][d]))

            zs[i][d] = cz
            ll[i][d] = l
            acc[d + 1] += 1
          end
        end
      end
      rates = acc.each_with_index.map { |a, k| a.to_f / [tries[k], 1].max }
      rates.each_with_index do |r, k|
        rho[k] = (rho[k] * Math.exp(r - 0.3)).clamp(0.05, 0.99)
      end
      rates
    end

    def accept?(dl)
      return false if dl.nan?
      return true if dl >= 0

      @rng.rand < Math.exp(dl)
    end
  end

  # What the posterior says about one detail, and the samples the planner needs.
  module Summary
    module_function

    # Sample convention used everywhere: [pre, w, h], where w is the importance
    # weight of the draw relative to the PRIOR of the four non-ln-C variables and h
    # is the history likelihood at the grid nodes. Then for any event A in u,
    # P(A | history, standing now) = sum w * int_A h phi / sum w * int_standing h phi.
    #
    # SMC particles are drawn from prior x L, so their weight is 1 / L.
    def planner_samples(dm, grid, post, d, limit, now)
      scales = Evidence.scales(dm, grid)
      n = post.xg.size
      pick = n <= limit ? (0...n).to_a : Array.new(limit) { |k| (k * n) / limit }
      rows = pick.map do |i|
        pre = dm.prepare(post.zs[i][d], post.xg[i])
        us = dm.u_star(pre, now)
        h = Evidence.node_likelihood(dm, pre, scales, dm.detail.inspections, grid.last_node(us))
        tc = grid.top_cum(h)
        [pre, grid.below(h, tc, us), h]
      end
      rows = rows.select { |_, l, _| l.positive? }
      top = rows.map { |_, l, _| -Math.log(l) }.max || 0.0
      rows.map { |pre, l, h| [pre, Math.exp(-Math.log(l) - top), h] }
    end

    # Prior quasi-random draws (defensive mixture around the design point of
    # `rare_year`) reweighted by the history. Returns [samples, effective size].
    def history_samples(dm, grid, count, seed, now, rare_year:)
      scales = Evidence.scales(dm, grid)
      shift = Reliability.design_point(dm, rare_year)
      shift = [0.0] * 4 if shift.sum { |v| v * v } < 0.25
      rows = Reliability.mixture(count, shift, seed).map do |z, w|
        pre = dm.prepare(z[0, 3], z[3])
        us = dm.u_star(pre, now)
        h = Evidence.node_likelihood(dm, pre, scales, dm.detail.inspections, grid.last_node(us))
        tc = grid.top_cum(h)
        [pre, w, h, w * grid.below(h, tc, us)]
      end
      ess = Stats.ess(rows.map(&:last))
      [rows.map { |r| r[0, 3] }, ess]
    end

    # Prior draws for a detail with no history. With `rare_year`, half the points
    # are moved to the design point of that year (defensive importance sampling),
    # so small annual risks are estimated from more than a handful of samples.
    def prior_samples(dm, grid, count, seed, rare_year: nil)
      ones = Array.new(grid.size, 1.0)
      shift = rare_year ? Reliability.design_point(dm, rare_year) : [0.0] * 4
      shift = [0.0] * 4 if shift.sum { |v| v * v } < 0.25
      Reliability.mixture(count, shift, seed).map { |z, w| [dm.prepare(z[0, 3], z[3]), w, ones] }
    end

    # Depth now, failure year and probability of failure within `ahead` years.
    def detail(dm, grid, samples, now, ahead, seed)
      rng = Random.new(seed)
      depth = []
      fail_year = []
      ws = []
      pf_num = 0.0
      pf_den = 0.0
      samples.each do |pre, w, h|
        tc = grid.top_cum(h)
        us_now = dm.u_star(pre, now)
        den = grid.below(h, tc, us_now)
        next unless den.positive?

        pf_num += w * grid.between(h, tc, dm.u_star(pre, now + ahead), us_now)
        pf_den += w * den
        u = grid.sample_below(h, tc, us_now, rng)
        depth << dm.depth(pre, u, now)
        fail_year << dm.failure_year(pre, u)
        ws << w * den
      end
      raise ConfigError, "no posterior sample of #{dm.detail.name} is consistent with its history" if ws.empty?

      q = ->(xs, p) { Stats.wquantile(xs, ws, p) }
      {
        depth: [q.call(depth, 0.05), q.call(depth, 0.5), q.call(depth, 0.95)],
        fail_year: [q.call(fail_year, 0.05), q.call(fail_year, 0.5), q.call(fail_year, 0.95)],
        pf_ahead: pf_num / pf_den, samples: ws.size, depth_draws: depth, fail_draws: fail_year
      }
    end
  end
end
