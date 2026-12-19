# frozen_string_literal: true

require 'digest'

module Spanreckon
  # A single self-contained HTML report in a "Conceptual Sketch" style: an
  # engineer's field notebook on graph paper, pencil-wobbled SVG charts, taped
  # cards and sticky notes. No scripts, no external requests, strict CSP.
  module Html
    CSS = <<~CSS
      :root{--paper:#fbf8f1;--grid:#e4ecf3;--ink:#2a2a2e;--soft:#5d5f66;--blue:#2f5d9e;--red:#b8352a;
      --green:#2f7a4f;--hl:#f6e27a;--note:#fff3a8;--card:#fffdf8;--tape:#e9dcc0;--line:#c9ccd3}
      @media (prefers-color-scheme:dark){:root:not([data-theme="light"]){--paper:#1d2126;--grid:#262c33;
      --ink:#e9e6df;--soft:#aeb3ba;--blue:#8fb4ec;--red:#f08a7e;--green:#86d0a2;--hl:#6b5c12;--note:#3b3517;
      --card:#23282e;--tape:#4b4536;--line:#4a5059}}
      :root[data-theme="dark"]{--paper:#1d2126;--grid:#262c33;--ink:#e9e6df;--soft:#aeb3ba;--blue:#8fb4ec;
      --red:#f08a7e;--green:#86d0a2;--hl:#6b5c12;--note:#3b3517;--card:#23282e;--tape:#4b4536;--line:#4a5059}
      *{box-sizing:border-box}
      body{margin:0;background-color:var(--paper);color:var(--ink);
      background-image:linear-gradient(var(--grid) 1px,transparent 1px),linear-gradient(90deg,var(--grid) 1px,transparent 1px);
      background-size:22px 22px;font:16px/1.55 "Iowan Old Style","Palatino Linotype",Palatino,Georgia,serif}
      .hand{font-family:"Segoe Print","Bradley Hand","Chalkboard SE","Comic Neue","Comic Sans MS",cursive}
      main{max-width:1120px;margin:0 auto;padding:28px 16px 64px}
      header{margin:8px 0 26px}
      h1{font-size:clamp(30px,6vw,52px);margin:0;line-height:1.1;letter-spacing:.5px}
      h1 span{background:linear-gradient(transparent 58%,var(--hl) 58%,var(--hl) 88%,transparent 88%)}
      .sub{color:var(--soft);margin:8px 0 0;max-width:60ch}
      h2{font-size:24px;margin:0 0 10px}
      .grid{display:grid;grid-template-columns:1fr;gap:26px}
      @media (min-width:900px){.grid{grid-template-columns:1fr 1fr}.wide{grid-column:1/-1}}
      .card{position:relative;background:var(--card);border:1.5px solid var(--ink);border-radius:3px 9px 4px 11px/10px 3px 9px 4px;
      padding:20px 18px 16px;box-shadow:3px 4px 0 var(--line);min-width:0}
      .card::before{content:"";position:absolute;top:-11px;left:24px;width:84px;height:22px;background:var(--tape);opacity:.85;
      transform:rotate(-4deg)}
      .note{background:var(--note);padding:12px 14px;margin:14px 0 0;transform:rotate(-.6deg);box-shadow:2px 3px 0 var(--line);
      max-width:62ch}
      .kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:14px;margin-top:18px}
      .kpi{border:1.5px dashed var(--ink);padding:10px 12px;border-radius:8px 3px 9px 4px;background:var(--card)}
      .kpi b{display:block;font-size:26px;line-height:1.2}
      .kpi small{color:var(--soft)}
      .scroll{overflow-x:auto;max-width:100%}
      table{border-collapse:collapse;width:100%;font-size:14px;min-width:560px}
      th,td{padding:6px 8px;border-bottom:1px solid var(--line);text-align:right;white-space:nowrap}
      th:first-child,td:first-child,.l{text-align:left}
      th{font-weight:600;border-bottom:1.5px solid var(--ink)}
      svg{width:100%;height:auto;display:block}
      .chart{overflow-x:auto;max-width:100%}.chart svg{min-width:640px}
      .ink{stroke:var(--ink);fill:none}.inkf{fill:var(--ink)}.soft{stroke:var(--soft);fill:none}.softf{fill:var(--soft)}
      .blue{stroke:var(--blue);fill:none}.bluef{fill:var(--blue)}.red{stroke:var(--red);fill:none}.redf{fill:var(--red)}
      .green{stroke:var(--green);fill:none}.greenf{fill:var(--green)}.hlf{fill:var(--hl)}
      .dash{stroke-dasharray:6 5}.thin{stroke-width:1}.mid{stroke-width:1.8}.thick{stroke-width:2.6}
      svg text{font-family:"Segoe Print","Bradley Hand","Chalkboard SE","Comic Sans MS",cursive;font-size:13px;fill:var(--ink)}
      svg text.s{font-size:11px;fill:var(--soft)}
      .legend{display:flex;flex-wrap:wrap;gap:6px 18px;font-size:14px;color:var(--soft);margin-top:6px}
      footer{margin-top:34px;color:var(--soft);font-size:14px;max-width:80ch}
      ul{padding-left:20px}
    CSS

    module_function

    def esc(s)
      s.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;').gsub("'", '&#39;')
    end

    def f(x, d = 1)
      format("%.#{d}f", x)
    end

    # A pencil line: small deterministic wobble, drawn twice slightly apart.
    def sketch(pts, cls, seed)
      rng = Random.new(seed)
      2.times.map do |pass|
        d = pts.each_with_index.map do |(x, y), i|
          j = pass.zero? ? 0.6 : 1.1
          "#{i.zero? ? 'M' : 'L'}#{f(x + (rng.rand - 0.5) * j)} #{f(y + (rng.rand - 0.5) * j)}"
        end.join(' ')
        %(<path class="#{cls}#{pass.zero? ? '' : ' thin'}" d="#{d}"/>)
      end.join
    end

    def log_y(v, lo, hi, top, bottom)
      v = v.clamp(lo, hi)
      bottom - (Math.log10(v) - Math.log10(lo)) / (Math.log10(hi) - Math.log10(lo)) * (bottom - top)
    end

    # Annual probability of fracture through service life under the plan, with
    # the no-inspection curve and the target.
    def risk_chart(eng, plan)
      cfg = eng.cfg
      w = 1000
      rows = eng.dms.size
      ph = 120
      h = rows * (ph + 26) + 40
      lo = 1e-8
      hi = 1e-1
      x0 = 150
      x1 = w - 20
      span = cfg.life - eng.now
      xs = ->(y) { x0 + (y - eng.now).to_f / span * (x1 - x0) }
      out = +%(<svg viewBox="0 0 #{w} #{h}" role="img" aria-label="Annual probability of fracture by detail and year">)
      plan.chosen.each_with_index do |r, d|
        top = 20 + d * (ph + 26)
        bot = top + ph
        out << %(<text x="0" y="#{top + 16}">#{esc(eng.dms[d].detail.name)}</text>)
        out << %(<text class="s" x="0" y="#{top + 34}">#{esc(r.option.label)}</text>)
        out << sketch([[x0, top], [x0, bot], [x1, bot]], 'ink mid', 100 + d)
        [1e-6, 1e-4, 1e-2].each do |v|
          yy = log_y(v, lo, hi, top, bot)
          out << %(<text class="s" x="#{x0 - 8}" y="#{f(yy + 4)}" text-anchor="end">#{format('%.0e', v)}</text>)
        end
        ty = log_y(cfg.bridge['target_annual_pf'], lo, hi, top, bot)
        out << %(<path class="red dash mid" d="M#{x0} #{f(ty)} L#{x1} #{f(ty)}"/>)
        none = plan.results[d].find { |x| x.option.kind == :none }
        pts = (1..span).map { |k| [xs.call(eng.now + k), log_y([none.annual[k], lo].max, lo, hi, top, bot)] }
        out << %(<path class="soft dash mid" d="#{pts.map.with_index { |(x, y), i| "#{i.zero? ? 'M' : 'L'}#{f(x)} #{f(y)}" }.join(' ')}"/>)
        pts = (1..span).map { |k| [xs.call(eng.now + k), log_y([r.annual[k], lo].max, lo, hi, top, bot)] }
        out << sketch(pts, 'blue thick', 200 + d)
        r.schedule.each do |yv|
          out << %(<circle class="bluef" cx="#{f(xs.call(yv))}" cy="#{bot - 6}" r="3.5"/>)
        end
      end
      (eng.now..cfg.life).each do |y|
        next unless (y % 10).zero?

        out << %(<text class="s" x="#{f(xs.call(y))}" y="#{h - 8}" text-anchor="middle">#{y}</text>)
      end
      out << '</svg>'
    end

    # Prior vs posterior crack depth today on a log axis, against the critical depth.
    def depth_chart(eng, sums)
      w = 1000
      rh = 54
      h = eng.dms.size * rh + 50
      x0 = 160
      x1 = w - 30
      lo = 0.005
      hi = 50.0
      xs = ->(v) { x0 + (Math.log10(v.clamp(lo, hi)) - Math.log10(lo)) / (Math.log10(hi) - Math.log10(lo)) * (x1 - x0) }
      out = +%(<svg viewBox="0 0 #{w} #{h}" role="img" aria-label="Crack depth today, before and after the inspections">)
      [0.01, 0.1, 1, 10].each do |v|
        out << %(<path class="soft thin dash" d="M#{f(xs.call(v))} 10 L#{f(xs.call(v))} #{h - 34}"/>)
        out << %(<text class="s" x="#{f(xs.call(v))}" y="#{h - 14}" text-anchor="middle">#{v} mm</text>)
      end
      eng.dms.each_with_index do |dm, d|
        y = 26 + d * rh
        out << %(<text x="0" y="#{y + 8}">#{esc(dm.detail.name)}</text>)
        pr = sums[d][:prior][:depth]
        po = sums[d][:post][:depth]
        out << sketch([[xs.call(pr[0]), y - 6], [xs.call(pr[2]), y - 6]], 'soft thick', 300 + d)
        out << %(<circle class="softf" cx="#{f(xs.call(pr[1]))}" cy="#{y - 6}" r="4"/>)
        out << sketch([[xs.call(po[0]), y + 8], [xs.call(po[2]), y + 8]], 'blue thick', 400 + d)
        out << %(<circle class="bluef" cx="#{f(xs.call(po[1]))}" cy="#{y + 8}" r="5"/>)
        cx = xs.call(dm.detail.critical_depth)
        out << %(<path class="red thick" d="M#{f(cx)} #{y - 14} L#{f(cx)} #{y + 16}"/>)
      end
      out << '</svg>'
    end

    def spectrum_chart(eng)
      w = 1000
      n = eng.dms.size
      cols = [n, 3].min
      rows = (n + cols - 1) / cols
      cw = w / cols
      ch = 170
      out = +%(<svg viewBox="0 0 #{w} #{rows * ch + 10}" role="img" aria-label="Stress-range histograms per detail">)
      eng.spectra.each_with_index do |sp, d|
        ox = (d % cols) * cw + 40
        oy = (d / cols) * ch + 20
        hist = sp.histogram(5.0)
        mx = Math.log10(hist.map(&:last).max.clamp(10, 1e12))
        bw = (cw - 70) / 16.0
        out << %(<text x="#{ox}" y="#{oy + 4}">#{esc(eng.dms[d].detail.name)}</text>)
        base = oy + 120
        out << sketch([[ox, base], [ox + cw - 60, base]], 'ink mid', 500 + d)
        hist.each do |lo, _hi, c|
          next if lo >= 80 || c < 1

          hgt = Math.log10(c) / mx * 100
          x = ox + lo / 5.0 * bw
          out << %(<rect class="hlf" x="#{f(x)}" y="#{f(base - hgt)}" width="#{f(bw - 2)}" height="#{f(hgt)}"/>)
          out << sketch([[x, base], [x, base - hgt], [x + bw - 2, base - hgt], [x + bw - 2, base]], 'ink thin', 600 + d * 50 + lo)
        end
        [0, 20, 40, 60, 80].each do |v|
          out << %(<text class="s" x="#{f(ox + v / 5.0 * bw)}" y="#{base + 16}" text-anchor="middle">#{v}</text>)
        end
        out << %(<text class="s" x="#{ox + cw - 60}" y="#{base + 32}" text-anchor="end">MPa · log cycles/y</text>)
      end
      out << '</svg>'
    end

    def strategy_chart(plan)
      tot = ->(rs) { [rs.sum(&:cost), rs.sum(&:fractures)] }
      none = plan.results.map { |rs| rs.find { |x| x.option.kind == :none } }
      items = [['Spanreckon plan', tot.call(plan.chosen), 'bluef'],
               ["#{plan.baseline.first.option.label} everywhere", tot.call(plan.baseline), 'softf'],
               ['no fatigue inspections', tot.call(none), 'redf']]
      mx = items.map { |_, v, _| v[0] }.max
      w = 1000
      out = +%(<svg viewBox="0 0 #{w} 190" role="img" aria-label="Expected lifetime cost of three strategies">)
      items.each_with_index do |(lab, v, cls), i|
        y = 20 + i * 56
        bw = v[0] / mx * 380
        out << %(<text x="0" y="#{y + 22}">#{esc(lab)}</text>)
        out << %(<rect class="#{cls}" x="300" y="#{y + 6}" width="#{f([bw, 2].max)}" height="22" rx="3"/>)
        out << sketch([[300, y + 6], [300 + bw, y + 6], [300 + bw, y + 28], [300, y + 28], [300, y + 6]], 'ink thin', 700 + i)
        out << %(<text x="#{f(310 + bw)}" y="#{y + 23}">#{esc(Report.money(v[0]))} · fractures #{esc(Report.sci(v[1]))}</text>)
      end
      out << '</svg>'
    end

    def render(eng, post, sums, plan)
      cfg = eng.cfg
      css = CSS
      hash = [Digest::SHA256.digest(css)].pack('m0')
      tot_cost = plan.chosen.sum(&:cost)
      base_cost = plan.baseline.sum(&:cost)
      pf_any = plan.chosen.sum(&:fractures)
      pf_base = plan.baseline.sum(&:fractures)
      nxt = plan.chosen.each_with_index.map { |r, d| [r.schedule.first, eng.dms[d].detail.name, r.option.method.name] }
                    .reject { |y, _, _| y.nil? }.min_by(&:first)
      rows = plan.chosen.each_with_index.map do |r, d|
        "<tr><td>#{esc(eng.dms[d].detail.name)}</td><td class=\"l\">#{esc(r.option.label)}</td><td class=\"l\">#{esc(r.schedule.first(6).join(', '))}" \
          "#{r.schedule.size > 6 ? ' …' : ''}</td><td>#{f(r.hours_per_year, 2)}</td><td>#{esc(Report.money(r.cost))}</td>" \
          "<td>#{esc(Report.sci(r.fractures))}</td></tr>"
      end.join
      urows = eng.dms.each_with_index.map do |dm, d|
        po = sums[d][:post]
        "<tr><td>#{esc(dm.detail.name)}</td><td>#{dm.detail.category}</td><td>#{dm.detail.inspections.size}</td>" \
          "<td>#{f(po[:depth][1], 2)} (#{f(po[:depth][0], 2)}–#{f(po[:depth][2], 2)})</td>" \
          "<td>#{Report.yr(po[:fail_year][1])} (#{Report.yr(po[:fail_year][0])}–#{Report.yr(po[:fail_year][2])})</td>" \
          "<td>#{esc(Report.sci(sums[d][:prior][:pf_ahead]))}</td><td>#{esc(Report.sci(po[:pf_ahead]))}</td></tr>"
      end.join
      <<~HTML
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'sha256-#{hash}'; img-src 'none'; script-src 'none'; base-uri 'none'; form-action 'none'">
        <meta name="referrer" content="no-referrer">
        <title>Spanreckon · #{esc(cfg.name)}</title>
        <style>#{css}</style>
        </head>
        <body>
        <main>
        <header>
        <h1 class="hand"><span>#{esc(cfg.name)}</span></h1>
        <p class="sub">Fatigue inspection plan, service years #{eng.now}–#{cfg.life}. Built from a #{f(eng.record.duration_s / 60, 0)}-minute strain record, #{eng.dms.size} welded details and their inspection history.</p>
        <div class="kpis">
        <div class="kpi"><small>expected lifetime cost</small><b class="hand">#{esc(Report.money(tot_cost))}</b><small>vs #{esc(Report.money(base_cost))} for #{esc(plan.baseline.first.option.label)}</small></div>
        <div class="kpi"><small>expected fatigue fractures to year #{cfg.life}</small><b class="hand">#{esc(Report.sci(pf_any))}</b><small>vs #{esc(Report.sci(pf_base))}</small></div>
        <div class="kpi"><small>crew hours a year</small><b class="hand">#{f(plan.chosen.sum(&:hours_per_year), 2)}</b><small>budget #{f(cfg.bridge['budget_hours'], 1)}</small></div>
        <div class="kpi"><small>next inspection</small><b class="hand">#{nxt ? "year #{nxt[0]}" : 'none'}</b><small>#{nxt ? esc("#{nxt[1]}, #{nxt[2]}") : '&nbsp;'}</small></div>
        </div>
        </header>
        <div class="grid">
        <section class="card wide"><h2 class="hand">Risk through the years</h2>
        <div class="chart">#{risk_chart(eng, plan)}</div>
        <div class="legend"><span>solid blue: annual P(fracture) under the plan</span><span>grey dashed: no inspections</span><span>red dashed: target #{esc(Report.sci(cfg.bridge['target_annual_pf']))}/y</span><span>dots: inspections</span></div>
        <p class="note hand">Each drop in the blue line is an inspection that found nothing: the crack is probably smaller than feared, so the risk resets lower and climbs again as traffic keeps loading it.</p>
        </section>
        <section class="card wide"><h2 class="hand">The plan</h2>
        <div class="scroll"><table><thead><tr><th>detail</th><th class="l">policy</th><th class="l">inspect in years</th><th>crew h/y</th><th>expected cost</th><th>exp. fractures</th></tr></thead><tbody>#{rows}</tbody></table></div>
        <div class="chart">#{strategy_chart(plan)}</div>
        </section>
        <section class="card wide"><h2 class="hand">How deep is each crack today?</h2>
        <div class="chart">#{depth_chart(eng, sums)}</div>
        <div class="legend"><span>grey: before inspections (5–95 %)</span><span>blue: after</span><span>red tick: critical depth</span></div>
        </section>
        <section class="card wide"><h2 class="hand">What the gauges felt</h2>
        <div class="chart">#{spectrum_chart(eng)}</div>
        <p class="note hand">Rainflow-counted stress ranges, scaled from the record to a year of traffic.</p>
        </section>
        <section class="card wide"><h2 class="hand">What the inspections say</h2>
        <div class="scroll"><table><thead><tr><th>detail</th><th>category</th><th>inspections</th><th>depth now, mm (90 %)</th><th>critical in year (90 %)</th><th>P(fracture, 10 y) prior</th><th>posterior</th></tr></thead><tbody>#{urows}</tbody></table></div>
        <p class="sub">Posterior from tempered sequential Monte Carlo (#{post.diag[:stages]} stages, #{post.diag[:particles]} particles, log evidence #{f(post.diag[:log_evidence], 2)}).</p>
        </section>
        </div>
        <footer>
        <p><b>Read this as a planning aid, not a safety case.</b> The crack model is linear-elastic fracture mechanics with no threshold or load-sequence effects, calibrated to the EN 1993-1-9 S-N curve; inspection years assume each inspection finds nothing; probabilities depend on the inputs above and on prior choices you should review with a fatigue specialist.</p>
        <p>Made with Spanreckon #{VERSION}. No scripts, fonts or images are loaded.</p>
        </footer>
        </main>
        </body>
        </html>
      HTML
    end
  end
end
