# frozen_string_literal: true

module Spanreckon
  # One inspection policy for one detail.
  Option = Struct.new(:method, :kind, :param, keyword_init: true) do
    def label
      case kind
      when :none then 'no inspection'
      when :fixed then "#{method.name} every #{param.to_i} y"
      else format('%<m>s when annual risk > %<p>.0e', m: method.name, p: param)
      end
    end
  end

  # Inspection outcome probabilities for one cycle of a detail's life: from `start`
  # (now, or a repair) until the first detection, failure or the end of service.
  # Every probability is an exact integral over ln C on the grid, averaged over the
  # samples of the other variables (weighted posterior or prior draws).
  class Cycle
    CycleResult = Struct.new(:schedule, :reach, :det, :pfail, :annual, :survival, keyword_init: true)

    def initialize(dm, grid, samples, start:, life:, earliest:, last:)
      @dm = dm
      @grid = grid
      @start = start
      @life = life
      @earliest = earliest
      @last = last
      @pres = samples.map(&:first)
      @w = samples.map { |s| s[1] }
      @h0 = samples.map { |s| s[2] }
      @us = @pres.map { |pre| (start..life).map { |t| dm.u_star(pre, t) } }
      @loc = @us.map { |row| row.map { |x| grid.locate(x) } }
      @cut = @us.map { |row| row.map { |x| grid.last_node(x) } }
      @scales = Evidence.scales(dm, grid)
      @lnd = {}
    end

    # log crack depth at every node and sample in service year `year` (cached).
    def ln_depths(year)
      k = year - @start
      @lnd[year] ||= @pres.each_with_index.map do |pre, i|
        Evidence.depths(@dm, pre, @scales, year, @cut[i][k]).map { |a| Math.log(a) }
      end
    end

    def run(opt)
      h = @h0.map(&:dup)
      tc = h.map { |hh| @grid.top_cum(hh) }
      n = @pres.size
      z = (0...n).sum { |i| @w[i] * (@grid.total(h[i], tc[i]) - @grid.tail_at(h[i], tc[i], @loc[i][0])) }
      raise ConfigError, "#{@dm.detail.name}: history has zero probability under the model" unless z.positive?

      span = @life - @start
      sched = []
      reach = []
      det = []
      pfail = Array.new(span + 1, 0.0)
      annual = Array.new(span + 1, 0.0)
      last = @last
      @init_sums ||= []
      fresh = true
      (1..span).each do |k|
        t = @start + k
        num, den = fresh ? (@init_sums[k] ||= year_sums(h, tc, k)) : year_sums(h, tc, k)
        insp_year = t - 1
        if inspect?(opt, num, den, insp_year, last)
          r, d = inspect!(opt.method, h, tc, insp_year, k - 1)
          fresh = false
          sched << insp_year
          reach << r / z
          det << d / z
          last = insp_year
          num, den = year_sums(h, tc, k)
        end
        pfail[k] = num / z
        annual[k] = den.positive? ? num / den : 0.0
      end
      CycleResult.new(schedule: sched, reach: reach, det: det, pfail: pfail, annual: annual, survival: z)
    end

    private

    # [P(critical during year k), P(still sound at the start of year k)], unnormalised.
    def year_sums(h, tc, k)
      num = 0.0
      den = 0.0
      h.each_index do |i|
        hi = h[i]
        ti = tc[i]
        prev = @grid.tail_at(hi, ti, @loc[i][k - 1])
        num += @w[i] * (@grid.tail_at(hi, ti, @loc[i][k]) - prev)
        den += @w[i] * (@grid.total(hi, ti) - prev)
      end
      [num, den]
    end

    def inspect?(opt, num, den, year, last)
      return false if opt.kind == :none || year < @earliest || year <= last

      case opt.kind
      when :fixed then year - last >= opt.param
      else den.positive? && num / den > opt.param
      end
    end

    # Applies a "nothing found" update at `year`; returns [P(reach), P(detect)] (unnormalised).
    def inspect!(meth, h, tc, year, kidx)
      lnd = ln_depths(year)
      ln_a50 = Math.log(meth.a50)
      reach = 0.0
      after = 0.0
      h.each_index do |i|
        cut = @loc[i][kidx]
        reach += @w[i] * (@grid.total(h[i], tc[i]) - @grid.tail_at(h[i], tc[i], cut))
        hi = h[i]
        lnd[i].each_with_index do |la, j|
          hi[j] *= 1.0 - meth.pmax / (1.0 + Math.exp(meth.slope * (ln_a50 - la)))
        end
        tc[i] = @grid.top_cum(hi)
        after += @w[i] * (@grid.total(hi, tc[i]) - @grid.tail_at(hi, tc[i], cut))
      end
      [reach, reach - after]
    end
  end

  # Expected lifetime cost of each option for one detail, with renewal after a
  # repair or a failure (the renewed detail restarts the same policy).
  class DetailPlanner
    Result = Struct.new(:option, :schedule, :annual, :cost, :inspections, :hours_per_year, :fractures,
                        :max_annual, :first, keyword_init: true)

    def initialize(dm, dm_new, grid, samples, new_samples, now:, life:, costs:, rate:)
      @now = now
      @life = life
      @costs = costs
      @r = Stats.log1p(rate)
      last = ([dm.detail.installed_year] + dm.detail.inspections.map(&:year)).max
      @current = Cycle.new(dm, grid, samples, start: now, life: life, earliest: now, last: last)
      @fresh = Cycle.new(dm_new, grid, new_samples, start: now, life: life, earliest: now + 1, last: now)
    end

    def evaluate(opt)
      cur = @current.run(opt)
      fr = @fresh.run(opt)
      ci = opt.kind == :none ? 0.0 : opt.method.cost
      v = renewal(fr, ci, @costs['repair'], @costs['failure'], true)
      nins = renewal(fr, 1.0, 0.0, 0.0, false)
      fail = renewal(fr, 0.0, 0.0, 1.0, false)
      cost = first_cycle(cur, ci, @costs['repair'], @costs['failure'], v, true)
      count = first_cycle(cur, 1.0, 0.0, 0.0, nins, false)
      pf = first_cycle(cur, 0.0, 0.0, 1.0, fail, false)
      hours = opt.kind == :none ? 0.0 : count * opt.method.hours / (@life - @now)
      Result.new(option: opt, schedule: cur.schedule, annual: cur.annual, cost: cost, inspections: count,
                 hours_per_year: hours, fractures: pf, max_annual: cur.annual.max, first: cur)
    end

    private

    def disc(dt, on)
      on ? Math.exp(-@r * dt) : 1.0
    end

    # V(H): expected cost of a new detail over H years (renewal equation, solved upward in H).
    def renewal(fr, ci, cr, cf, discount)
      span = @life - @now
      rel = fr.schedule.map { |t| t - @now }
      v = Array.new(span + 1, 0.0)
      (1..span).each do |hh|
        acc = 0.0
        rel.each_with_index do |tr, i|
          next unless tr < hh

          acc += disc(tr, discount) * (ci * fr.reach[i] + fr.det[i] * (cr + v[hh - tr]))
        end
        (1..hh).each { |k| acc += disc(k - 0.5, discount) * fr.pfail[k] * (cf + v[hh - k]) }
        v[hh] = acc
      end
      v
    end

    def first_cycle(cur, ci, cr, cf, v, discount)
      total = 0.0
      cur.schedule.each_with_index do |t, i|
        dt = t - @now
        total += disc(dt, discount) * (ci * cur.reach[i] + cur.det[i] * (cr + v[@life - t]))
      end
      (1..(@life - @now)).each do |k|
        total += disc(k - 0.5, discount) * cur.pfail[k] * (cf + v[@life - @now - k])
      end
      total
    end
  end

  # Multiple-choice knapsack: one option per detail, minimum total expected cost,
  # expected inspection hours per year within the crew budget. Exact dynamic
  # programming over hours discretised to `res`.
  module Allocate
    module_function

    def solve(menus, budget, res: nil)
      res ||= [0.01, budget / 20_000.0].max
      cap = (budget / res).floor
      inf = Float::INFINITY
      best = Array.new(cap + 1, 0.0)
      choice = []
      menus.each do |menu|
        nb = Array.new(cap + 1, inf)
        ch = Array.new(cap + 1, -1)
        wts = menu.map { |_, hrs| (hrs / res).ceil }
        (0..cap).each do |c|
          menu.each_with_index do |(cost, _), k|
            w = wts[k]
            next if w > c || best[c - w] == inf

            val = best[c - w] + cost
            if val < nb[c]
              nb[c] = val
              ch[c] = k
            end
          end
        end
        choice << ch
        best = nb
      end
      c = (0..cap).min_by { |i| best[i] }
      return nil if best[c] == inf

      picks = []
      menus.each_index.reverse_each do |d|
        k = choice[d][c]
        picks.unshift(k)
        c -= (menus[d][k][1] / res).ceil
      end
      picks
    end

    # Exhaustive search, for tests.
    def brute(menus, budget, res: nil)
      res ||= [0.01, budget / 20_000.0].max
      best = nil
      best_cost = Float::INFINITY
      menus.map { |m| (0...m.size).to_a }.reduce(&:product).each do |combo|
        combo = [combo].flatten
        hrs = combo.each_with_index.sum { |k, d| (menus[d][k][1] / res).ceil }
        next if hrs > (budget / res).floor

        cost = combo.each_with_index.sum { |k, d| menus[d][k][0] }
        if cost < best_cost - 1e-9
          best_cost = cost
          best = combo
        end
      end
      best
    end
  end

  # Builds the option menu, evaluates it for every detail and allocates the budget.
  class Plan
    THRESHOLDS = [1e-3, 3e-4, 1e-4, 3e-5, 1e-5].freeze
    FIXED = [2, 6].freeze

    attr_reader :results, :picks, :baseline, :menus

    def self.options(methods)
      opts = [Option.new(method: methods.values.first, kind: :none, param: 0)]
      methods.each_value do |m|
        FIXED.each { |f| opts << Option.new(method: m, kind: :fixed, param: f) }
        THRESHOLDS.each { |p| opts << Option.new(method: m, kind: :risk, param: p) }
      end
      opts
    end

    # planners: DetailPlanner per detail. Options whose annual risk ever exceeds
    # the target are dropped first; if no plan then fits the budget, the target is
    # relaxed (and reported) rather than giving no plan.
    def initialize(planners, methods, budget, target)
      opts = Plan.options(methods)
      @results = planners.map { |pl| opts.map { |o| pl.evaluate(o) } }
      @menus = @results.map { |rs| rs.map { |r| [r.cost, r.hours_per_year] } }
      allowed = @results.map do |rs|
        ok = rs.each_index.select { |k| rs[k].max_annual <= target }
        ok.empty? ? [rs.each_index.min_by { |k| rs[k].max_annual }] : ok
      end
      sub = @menus.each_with_index.map { |m, d| allowed[d].map { |k| m[k] } }
      picks = Allocate.solve(sub, budget)
      @risk_relaxed = picks.nil?
      @picks = picks&.each_with_index&.map { |k, d| allowed[d][k] }
      @picks ||= Allocate.solve(@menus, budget)
      @feasible = !@picks.nil?
      @picks ||= @results.map { |rs| rs.each_index.min_by { |k| rs[k].hours_per_year } }
      base_opt = opts.index { |o| o.kind == :fixed && o.param == 2 && o.method.name == methods.keys.first }
      @baseline = @results.map { |rs| rs[base_opt || 0] }
    end

    def risk_relaxed?
      @risk_relaxed
    end

    def feasible?
      @feasible
    end

    def chosen
      @results.each_with_index.map { |rs, d| rs[@picks[d]] }
    end
  end
end
