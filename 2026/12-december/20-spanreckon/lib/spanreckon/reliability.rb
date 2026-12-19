# frozen_string_literal: true

module Spanreckon
  # Exact integration against the standard normal density of a function that is
  # piecewise linear on a fixed grid of nodes. ln C enters the crack model only
  # through u, and every event of interest ("critical by year t") is a half-line
  # u >= u*(t), so integrating u out this way turns rare-event probabilities into
  # deterministic tail integrals (conditional Monte Carlo / Rao-Blackwellisation).
  class Grid
    attr_reader :u, :size, :lo, :hi, :step

    def initialize(size, lo: -6.5, hi: 8.5)
      raise ArgumentError, 'grid needs at least 5 nodes' if size < 5

      @size = size
      @lo = lo.to_f
      @hi = hi.to_f
      @step = (@hi - @lo) / (size - 1)
      @u = Array.new(size) { |j| @lo + j * @step }
      @sf = @u.map { |x| Stats.norm_sf(x) }
      @pdf = @u.map { |x| Stats.norm_pdf(x) }
      @lo_cdf = Stats.norm_cdf(@lo)
      # Integral over segment j of phi and of u*phi.
      @p = Array.new(size - 1) { |j| @sf[j] - @sf[j + 1] }
      @mom = Array.new(size - 1) { |j| @pdf[j] - @pdf[j + 1] }
    end

    # Cumulative tail integrals T[j] = integral from u_j to hi of h * phi.
    def top_cum(h)
      t = Array.new(@size, 0.0)
      (@size - 2).downto(0) do |j|
        s = (h[j + 1] - h[j]) / @step
        t[j] = t[j + 1] + h[j] * @p[j] + s * (@mom[j] - @u[j] * @p[j])
      end
      t
    end

    # Integral from x to +infinity (h is 0 beyond hi, constant h[0] below lo).
    def tail(h, tc, x)
      return 0.0 if x >= @hi
      return tc[0] + h[0] * (@lo_cdf - Stats.norm_cdf(x)) if x < @lo

      j = ((x - @lo) / @step).floor
      j = @size - 2 if j > @size - 2
      s = (h[j + 1] - h[j]) / @step
      a = h[j] - s * @u[j]
      sfx = Stats.norm_sf(x)
      tc[j + 1] + a * (sfx - @sf[j + 1]) + s * (Stats.norm_pdf(x) - @pdf[j + 1])
    end

    # Precomputes where x falls so repeated tail integrals at x need no special functions.
    def locate(x)
      return [:above] if x >= @hi
      return [:below, Stats.norm_cdf(x)] if x < @lo

      j = ((x - @lo) / @step).floor
      j = @size - 2 if j > @size - 2
      [j, Stats.norm_sf(x), Stats.norm_pdf(x)]
    end

    # Same as tail(h, tc, x) for loc = locate(x).
    def tail_at(h, tc, loc)
      j = loc[0]
      return 0.0 if j == :above
      return tc[0] + h[0] * (@lo_cdf - loc[1]) if j == :below

      s = (h[j + 1] - h[j]) / @step
      tc[j + 1] + (h[j] - s * @u[j]) * (loc[1] - @sf[j + 1]) + s * (loc[2] - @pdf[j + 1])
    end

    # Index of the last node needed to integrate below x (inclusive).
    def last_node(x)
      return @size - 1 if x >= @hi
      return 1 if x < @lo

      [((x - @lo) / @step).floor + 1, @size - 1].min
    end

    def total(h, tc)
      tc[0] + h[0] * @lo_cdf
    end

    # Integral from -infinity to x.
    def below(h, tc, x)
      total(h, tc) - tail(h, tc, x)
    end

    # Integral over [a, b).
    def between(h, tc, a, b)
      return 0.0 if b <= a

      tail(h, tc, a) - tail(h, tc, b)
    end

    # Draw u from the density proportional to h * phi on (-inf, x).
    def sample_below(h, tc, x, rng)
      tot = below(h, tc, x)
      return x if tot <= 0

      target = tot * rng.rand
      # Walk upward from the bottom: mass below u_j is total - tc[j].
      tt = total(h, tc)
      return @lo - rng.rand if tt - tc[0] >= target && @lo < x

      j = 0
      j += 1 while j < @size - 1 && (tt - tc[j + 1]) < target && @u[j + 1] < x
      seg_lo = @u[j]
      seg_hi = [@u[j + 1], x].min
      m_lo = tt - tc[j]
      m_hi = tt - tail(h, tc, seg_hi)
      f = m_hi > m_lo ? ((target - m_lo) / (m_hi - m_lo)).clamp(0.0, 1.0) : rng.rand
      seg_lo + f * (seg_hi - seg_lo)
    end
  end

  # Probability that a detail's crack is critical by year t, with no inspections.
  module Reliability
    module_function

    # Most likely failure point in the four non-ln-C variables at year t: maximises
    # log phi(z) + log P(u >= u*(z)) by gradient ascent with backtracking.
    def design_point(dm, t, iters: 80)
      obj = lambda do |z|
        us = dm.u_star(dm.prepare(z[0, 3], z[3]), t)
        us.infinite? ? -1e12 : -0.5 * z.sum { |v| v * v } + Stats.log_sf(us)
      end
      z = [0.0, 0.0, 0.0, 0.0]
      fz = obj.call(z)
      step = 0.5
      iters.times do
        g = (0...4).map do |k|
          e = z.dup
          e[k] += 1e-4
          (obj.call(e) - fz) / 1e-4
        end
        norm = Math.sqrt(g.sum { |v| v * v })
        break if norm < 1e-6

        loop do
          cand = z.each_with_index.map { |v, k| v + step * g[k] / norm }
          fc = obj.call(cand)
          if fc > fz
            z = cand
            fz = fc
            step *= 1.5
            break
          end
          step *= 0.5
          break if step < 1e-6
        end
        break if step < 1e-6
      end
      z.map { |v| v.clamp(-6.0, 6.0) }
    end

    # Defensive importance-sampling design: half quasi-random points around the
    # origin, half around `shift`; weights phi(z) / mixture density.
    def mixture(n, shift, seed)
      a = Stats.halton_normal((n + 1) / 2, 4, seed)
      b = Stats.halton_normal(n / 2, 4, seed + 1).map { |z| z.each_with_index.map { |v, k| v + shift[k] } }
      s2 = shift.sum { |v| v * v }
      (a + b).map do |z|
        dot = z.each_with_index.sum { |v, k| v * shift[k] }
        # q/phi = 0.5 + 0.5 * exp(z.s - |s|^2/2)
        [z, 1.0 / (0.5 + 0.5 * Math.exp(dot - 0.5 * s2))]
      end
    end

    # Conditional Monte Carlo: the exact tail probability in ln C, averaged over
    # the other variables with quasi-random points and, for rare events, defensive
    # importance sampling around the design point of the latest year asked for.
    def pf_conditional(dm, years, samples: 2000, seed: 1)
      shift = design_point(dm, years.max)
      shift = [0.0] * 4 if shift.sum { |v| v * v } < 0.25
      pts = mixture(samples, shift, seed)
      pres = pts.map { |z, w| [dm.prepare(z[0, 3], z[3]), w] }
      years.map do |t|
        vals = pres.map { |pre, w| w * Stats.norm_sf(dm.u_star(pre, t)) }
        [Stats.mean(vals), Math.sqrt(Stats.variance(vals) / samples)]
      end
    end

    # Plain Monte Carlo on all five variables (for checking).
    def pf_crude(dm, t, samples: 100_000, seed: 2)
      rng = Stats::Normal.new(seed)
      hits = 0
      samples.times do
        x = rng.vector(5)
        pre = dm.prepare(x[0, 3], x[3])
        hits += 1 if x[4] >= dm.u_star(pre, t)
      end
      p = hits.to_f / samples
      [p, Math.sqrt(p * (1 - p) / samples)]
    end

    # Subset simulation (Au & Beck 2001) with the component-wise modified
    # Metropolis sampler, on the margin r(x) = u - u*(z, t) >= 0.
    def pf_subset(dm, t, per_level: 1000, p0: 0.1, seed: 3, max_levels: 12)
      rng = Stats::Normal.new(seed)
      resp = lambda do |x|
        pre = dm.prepare(x[0, 3], x[3])
        us = dm.u_star(pre, t)
        us.infinite? ? -1e9 : x[4] - us
      end
      xs = Array.new(per_level) { rng.vector(5) }
      rs = xs.map { |x| resp.call(x) }
      pf = 1.0
      levels = 0
      cov2 = 0.0
      nseed = (per_level * p0).round
      max_levels.times do
        order = rs.each_index.sort_by { |i| -rs[i] }
        thr = rs[order[nseed - 1]]
        if thr >= 0
          frac = rs.count { |r| r >= 0 }.to_f / per_level
          pf *= frac
          cov2 += (1 - frac) / (frac * per_level) if frac.positive?
          return { pf: pf, cov: Math.sqrt(cov2), levels: levels + 1 }
        end
        pf *= p0
        cov2 += (1 - p0) / (p0 * per_level) * 2.0 # rough allowance for chain correlation
        levels += 1
        seeds = order.first(nseed).map { |i| [xs[i], rs[i]] }
        xs = []
        rs = []
        chain = per_level / nseed
        seeds.each do |x0, r0|
          cur = x0.dup
          cr = r0
          chain.times do
            cand = cur.each_with_index.map do |xi, _k|
              xi_new = xi + (rng.uniform * 2 - 1)
              ratio = Math.exp(-0.5 * (xi_new * xi_new - xi * xi))
              rng.uniform < ratio ? xi_new : xi
            end
            rr = resp.call(cand)
            if rr >= thr
              cur = cand
              cr = rr
            end
            xs << cur
            rs << cr
          end
        end
      end
      { pf: pf * rs.count { |r| r >= 0 }.to_f / rs.size, cov: Float::NAN, levels: max_levels }
    end
  end
end
