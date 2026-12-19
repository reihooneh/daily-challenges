# frozen_string_literal: true

module Spanreckon
  # Plain-text tables, bar charts and the inspection timeline.
  module Report
    module_function

    def sci(x)
      return '0' if x.zero?
      return format('%.2f', x) if x >= 0.01

      format('%.1e', x)
    end

    def money(x)
      "$#{count(x)}"
    end

    def count(x)
      x.round.to_s.reverse.scan(/\d{1,3}/).join(',').reverse
    end

    def table(head, rows)
      cols = head.size
      w = Array.new(cols) { |c| ([head[c]] + rows.map { |r| r[c].to_s }).map(&:size).max }
      line = ->(r) { r.each_with_index.map { |v, c| c.zero? ? v.to_s.ljust(w[c]) : v.to_s.rjust(w[c]) }.join('  ') }
      ([line.call(head), w.map { |x| '-' * x }.join('  ')] + rows.map { |r| line.call(r) }).join("\n")
    end

    def bar(value, max, width)
      return '' if max <= 0

      n = (value / max * width)
      full = n.floor
      ('█' * full) + (n - full >= 0.5 ? '▌' : '')
    end

    def check(eng)
      cfg = eng.cfg
      out = +"SPANRECKON · inputs for #{cfg.name}\n\n"
      out << "  Age #{cfg.age} y, planning to year #{cfg.life} (#{cfg.horizon} y); record taken in year " \
             "#{cfg.bridge['record_service_year'].to_i}, #{format('%.1f', eng.record.duration_s / 60)} min long, " \
             "gauges #{eng.record.gauge_names.join(', ')}\n"
      out << "  Traffic growth #{format('%.1f', cfg.bridge['traffic_growth'] * 100)} ± " \
             "#{format('%.1f', cfg.bridge['traffic_growth_sd'] * 100)} %/y · discount " \
             "#{format('%.1f', cfg.bridge['discount_rate'] * 100)} %/y · crew budget #{cfg.bridge['budget_hours']} h/y\n"
      out << "  Failure #{money(cfg.costs['failure'])} · repair #{money(cfg.costs['repair'])}\n\n"
      rows = cfg.methods.values.map do |m|
        [m.name, format('%.2f', m.a50), format('%.2f', m.slope), format('%.2f', m.pmax), format('%.1f', m.hours),
         money(m.cost), format('%.2f', m.pod(1.0))]
      end
      out << table(%w[method a50_mm slope pod_max hours cost POD@1mm], rows) << "\n\n"
      rows = eng.dms.map do |dm|
        d = dm.detail
        [d.name, d.gauge, d.category, format('%.2f', d.scf), "#{d.thickness}/#{d.critical_depth}",
         d.installed_year, d.inspections.map { |i| "#{i.year}#{i.method.name[0]}#{i.detected? ? "=#{i.size}" : ''}" }.join(' '),
         format('%.2f', dm.mu), format('%.2f', dm.sigma)]
      end
      out << table(['detail', 'gauge', 'cat', 'SCF', 't/ac mm', 'built', 'inspections', 'mu lnC', 'sd lnC'], rows) << "\n"
      floored = eng.dms.select { |dm| dm.calib[:floored] }.map { |dm| dm.detail.name }
      out << "\n  Note: ln C spread floored at 0.1 for #{floored.join(', ')} (other scatter already exceeds the S-N scatter)\n" unless floored.empty?
      out << "\n  All inputs valid.\n"
    end

    def spectrum(eng)
      out = +"SPANRECKON · stress spectra at each detail (rainflow, ASTM E1049)\n\n"
      eng.dms.each_with_index do |dm, i|
        sp = eng.spectra[i]
        hist = sp.histogram(5.0)
        mx = hist.map(&:last).max || 1
        out << "  #{dm.detail.name}  (gauge #{dm.detail.gauge}, SCF #{dm.detail.scf}, category #{dm.detail.category})\n"
        hist.each do |lo, hi, n|
          out << format("   %3d-%-3d MPa %10s /y  %s\n", lo, hi, count(n), bar(n, mx, 40))
        end
        out << "\n"
      end
      rows = eng.dms.each_with_index.map do |dm, i|
        sp = eng.spectra[i]
        dmg = SN.annual_damage(sp, dm.detail.category)
        used = dmg * (eng.now - dm.detail.installed_year)
        [dm.detail.name, count(sp.cycles_per_year), format('%.1f', sp.equivalent_range(3)), format('%.1f', sp.max_range),
         format('%.4f', dmg), dmg.positive? ? format('%.0f', 1 / dmg) : 'inf', format('%.2f', used),
         used >= 1 ? 'PAST safe life' : 'within']
      end
      out << table(['detail', 'cycles/y', 'S_eq MPa', 'S_max', 'D per y', 'safe life y', 'D so far', 'EN 1993-1-9'], rows)
      out << "\n\n  D uses Miner's rule on the EN 1993-1-9 S-N curve with gamma_Mf = 1.35 (safe-life, high consequence),\n" \
             "  at today's traffic. A detail 'past safe life' is what current practice flags; the reliability\n" \
             "  commands say how likely it actually is to be cracked, and how fast that is changing.\n"
    end

    def life(eng, step: 5)
      cfg = eng.cfg
      years = (eng.now..cfg.life).step(step).to_a
      years << cfg.life unless years.last == cfg.life
      out = +"SPANRECKON · fatigue reliability with no inspections (prior)\n\n"
      out << "  Probability that each detail's crack is critical by year t (conditional Monte Carlo over ln C).\n\n"
      rows = eng.dms.map do |dm|
        pf = Reliability.pf_conditional(dm, years, samples: 2000, seed: cfg.model['seed'])
        [dm.detail.name] + pf.map { |m, _| sci(m) }
      end
      out << table(['detail'] + years.map(&:to_s), rows) << "\n\n"
      out << "  Annual probability of fracture, one column a year from now; target #{sci(cfg.bridge['target_annual_pf'])} a year\n"
      out << "  #{' ' * 16}#{ruler(eng.now, cfg.life)}\n"
      eng.dms.each do |dm|
        ys = (eng.now..cfg.life).to_a
        pf = Reliability.pf_conditional(dm, ys, samples: 600, seed: cfg.model['seed'] + 1).map(&:first)
        line = ys.each_index.map do |k|
          ann = k.zero? ? 0 : (pf[k] - pf[k - 1]) / [1 - pf[k - 1], 1e-12].max
          shade(ann, cfg.bridge['target_annual_pf'])
        end.join
        cross = ys.each_index.find { |k| k.positive? && (pf[k] - pf[k - 1]) / [1 - pf[k - 1], 1e-12].max > cfg.bridge['target_annual_pf'] }
        out << "  #{dm.detail.name.ljust(14)}  #{line}  #{cross ? "over target from year #{ys[cross]}" : 'stays under target'}\n"
      end
      out << "\n  #{legend}\n"
    end

    def ruler(from, to)
      s = ' ' * (to - from + 1)
      (from..to).each_with_index do |y, k|
        next unless (y % 10).zero?

        lab = "|#{y}"
        s[k, lab.size] = lab if k + lab.size <= s.size
      end
      s
    end

    def shade(annual, target)
      if annual < target / 10 then '·'
      elsif annual < target then '░'
      elsif annual < 3 * target then '▒'
      else
        '▓'
      end
    end

    def legend
      '· < target/10   ░ < target   ▒ < 3 x target   ▓ above   V/M/U = visual / MT / UT inspection'
    end

    def update(eng, post, sums)
      out = +"SPANRECKON · what the inspections say (tempered SMC, #{post.diag[:particles]} particles)\n\n"
      rows = eng.dms.each_with_index.map do |dm, d|
        pr = sums[d][:prior]
        po = sums[d][:post]
        [dm.detail.name, dm.detail.inspections.size,
         "#{format('%.2f', pr[:depth][1])} (#{format('%.2f', pr[:depth][0])}-#{format('%.2f', pr[:depth][2])})",
         "#{format('%.2f', po[:depth][1])} (#{format('%.2f', po[:depth][0])}-#{format('%.2f', po[:depth][2])})",
         "#{yr(po[:fail_year][1])} (#{yr(po[:fail_year][0])}-#{yr(po[:fail_year][2])})",
         sci(pr[:pf_ahead]), sci(po[:pf_ahead])]
      end
      out << table(['detail', 'insp', 'depth now, prior mm', 'depth now, posterior mm', 'critical in year (90 %)',
                    'Pf 10y prior', 'Pf 10y post'], rows)
      dg = post.diag
      notes = eng.dms.each_index.map { |d| "#{eng.dms[d].detail.name}: #{eng.sampler_note(d)}" }
      out << "\n\n  Samples used per detail: #{notes.join('; ')}"
      out << "\n  Tempering stages #{dg[:stages]} · log evidence #{format('%.2f', dg[:log_evidence])} · last-stage acceptance " \
             "#{dg[:acceptance].map { |a| format('%.2f', a) }.join(' / ')} (growth block first)\n"
      out << "  Depths are 5-50-95 % quantiles. 'Prior' is the same model knowing only that the detail is still standing.\n"
    end

    def yr(x)
      x.finite? && x < 999 ? x.round.to_s : '999+'
    end

    def plan(eng, plan)
      cfg = eng.cfg
      out = +"SPANRECKON · inspection plan for #{cfg.name}, years #{eng.now}-#{cfg.life}\n\n"
      out << "  Budget #{cfg.bridge['budget_hours']} crew h/y · target annual risk #{sci(cfg.bridge['target_annual_pf'])}\n"
      if !plan.feasible?
        out << "  The budget CANNOT be met by any combination: showing the leanest option for each detail.\n"
      elsif plan.risk_relaxed?
        out << "  The budget cannot keep every detail under the target: this is the cheapest plan within budget,\n" \
               "  and details above the target are marked '!'. More crew hours would buy the target back.\n"
      else
        out << "  Every detail stays under the target within budget.\n"
      end
      out << "\n"
      rows = plan.chosen.each_with_index.map do |r, d|
        nxt = r.schedule.first
        [eng.dms[d].detail.name, r.option.label, nxt ? nxt.to_s : '-', format('%.1f', r.inspections),
         format('%.2f', r.hours_per_year), money(r.cost), sci(r.fractures),
         sci(r.max_annual) + (r.max_annual > cfg.bridge['target_annual_pf'] * 1.0001 ? ' !' : '  ')]
      end
      out << table(['detail', 'policy', 'next', 'insp (exp.)', 'h/y', 'exp. cost', 'fractures', 'max annual'], rows)
      out << "\n\n  #{' ' * 14}  #{ruler(eng.now, cfg.life)}\n"
      plan.chosen.each_with_index do |r, d|
        out << "  #{eng.dms[d].detail.name.ljust(14)}  #{timeline(r, eng.now, cfg.life, cfg.bridge['target_annual_pf'])}\n"
      end
      out << "  #{legend}\n\n"
      tot = ->(rs) { [rs.sum(&:cost), rs.sum(&:hours_per_year), rs.sum(&:fractures)] }
      none = plan.results.map { |rs| rs.find { |x| x.option.kind == :none } }
      rows = [['this plan'] + fmt_tot(tot.call(plan.chosen)),
              ["#{plan.baseline.first.option.label} everywhere"] + fmt_tot(tot.call(plan.baseline)),
              ['no fatigue inspections'] + fmt_tot(tot.call(none))]
      out << table(['strategy', 'expected cost', 'h/y', 'expected fractures'], rows) << "\n\n"
      out << "  Expected cost is discounted at #{format('%.1f', cfg.bridge['discount_rate'] * 100)} %/y and includes repairs " \
             "and renewed details. Inspection years assume nothing is found; a find means repair and a fresh schedule.\n" \
             "  Fractures = expected number of fatigue fractures by year #{cfg.life}, renewed details included.\n"
    end

    def fmt_tot(t)
      [money(t[0]), format('%.2f', t[1]), sci(t[2])]
    end

    def timeline(res, now, life, target)
      insp = res.schedule.to_h { |y| [y, res.option.method.name[0].upcase] }
      (now..life).map do |y|
        k = y - now
        insp[y] || shade(k.zero? ? 0 : res.annual[k], target)
      end.join
    end
  end
end
