# frozen_string_literal: true

module Ladlewise
  # Turns results into a terminal timeline and a standalone SVG chart.
  module Render
    BAR = 32

    module_function

    def clock(seconds)
      s = seconds.round
      format('%<m>d:%<s>02d', m: s / 60, s: s % 60)
    end

    def felt_bar(value, lo, hi, top)
      cells = Array.new(BAR, ' ')
      filled = ((value.clamp(0.0, top) / top) * BAR).round
      filled.times do |i|
        mid = (i + 0.5) * top / BAR
        cells[i] = if mid < lo then '░' elsif mid <= hi then '▓' else '█' end
      end
      [lo, hi].each do |edge|
        j = ((edge / top) * BAR).round.clamp(0, BAR - 1)
        cells[j] = '│' if cells[j] == ' '
      end
      cells.join
    end

    # One row per `every` seconds of the session, with the events in between.
    def timeline(cfg, model, result, every: 60.0)
      lo = cfg['plan']['felt_lo']
      hi = cfg['plan']['felt_hi']
      lim = cfg['limits']['core_max_c']
      t0 = result.preheat_state.t
      trace = result.trace
      top = [result.metrics[:peak_felt], hi * 1.25].max
      out = []
      out << format('  %-5s %6s %4s %5s %5s %6s  %-*s  %s', 'time', 'bench', 'RH', 'dew', 'skin', 'core', BAR,
                    "felt heat 0-#{top.round} W/m2 (band #{lo.round}-#{hi.round})", 'events')
      step = [(every / (trace[1][0] - trace[0][0])).round, 1].max
      rows = trace.each_slice(step).map(&:first)
      rows << trace.last unless rows.last.equal?(trace.last)
      rows.each_with_index do |(s, y, _), idx|
        o = model.observe(y)
        nxt = rows[idx + 1] ? rows[idx + 1][0] : Float::INFINITY
        ev = result.events.select { |e| e.t - t0 >= s - 1e-6 && e.t - t0 < nxt - 1e-6 }
                   .map { |e| (e.kind == :ladle ? '◆ ' : '· ') + e.detail }
        flag = o[:core] > lim ? '!' : ' '
        out << format('  %-5s %5.1f° %3.0f%% %4.0f° %5.1f %5.2f%s %s  %s',
                      clock(s), o[:bench], o[:rh], o[:dew], o[:skin], o[:core], flag,
                      felt_bar(o[:felt], lo, hi, top), ev.join(', '))
      end
      out << ''
      out << "  ░ below the band   ▓ in the band   █ above it   ! core above #{lim} °C"
      out.join("\n")
    end

    def summary(cfg, metrics, ready_s)
      lim = cfg['limits']
      lines = []
      lines << format('  Room ready (thermostat first cuts out) after %s', ready_s ? clock(ready_s) : 'never within the preheat')
      lines << format('  Felt heat in the band for %.1f of %.1f minutes (mean %.0f W/m2, peak %.0f)',
                      metrics[:in_band_s] / 60, metrics[:duration_s] / 60, metrics[:mean_felt], metrics[:peak_felt])
      lines << format('  Core peaked at %.2f °C (limit %.1f)%s', metrics[:peak_core], lim['core_max_c'],
                      metrics[:peak_core] > lim['core_max_c'] ? '  <- over the limit: leave sooner or ladle less' : '')
      lines << format('  Skin surface peaked at %.1f °C (sting limit %.1f); burn integral %.2g (limit %.2g)',
                      metrics[:peak_surface], lim['skin_surface_max_c'], metrics[:burn_omega], lim['omega_max'])
      lines << format('  Steam: dew point up to %.1f °C, RH at the bench up to %.0f%%; it condensed on skin for %.1f min',
                      metrics[:peak_dew], metrics[:peak_rh], metrics[:condensing_s] / 60)
      lines << format('  Sweat %.2f L · heat taken in by the bather %.0f kJ · heater energy so far %.2f kWh',
                      metrics[:sweat_l], metrics[:bather_heat_kj], metrics[:heater_kwh])
      lines << format('  Energy books balance to %.1e of the energy supplied', metrics[:balance_error])
      lines.join("\n")
    end

    def esc(text)
      text.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
    end

    # Three stacked panels: room air, body, felt heat. Optional bands come
    # from Sensitivity.spread.
    def svg(cfg, model, result, title: 'Ladlewise session', bands: nil)
      w = 760
      ph = 170
      left = 58
      right = 20
      pw = w - left - right
      tops = [70, 70 + ph + 40, 70 + 2 * (ph + 40)]
      height = tops.last + ph + 46
      t0 = result.preheat_state.t
      trace = result.trace
      obs = trace.map { |s, y, _| [s, model.observe(y)] }
      dur = [obs.last[0], 1.0].max
      x = ->(s) { left + pw * s / dur }
      parts = []
      parts << %(<svg xmlns="http://www.w3.org/2000/svg" width="#{w}" height="#{height}" viewBox="0 0 #{w} #{height}" font-family="Helvetica, Arial, sans-serif">)
      parts << %(<rect width="#{w}" height="#{height}" fill="#fbf7f1"/>)
      parts << %(<text x="#{left}" y="26" font-size="17" font-weight="bold" fill="#3b2a1e">#{esc(title)}</text>)
      lo = cfg['plan']['felt_lo']
      hi = cfg['plan']['felt_hi']
      panels = [
        ['Air at head height and its dew point, °C', [[:bench, '#c0532b', 'bench air'], [:dew, '#2f6f8f', 'dew point']], nil],
        ['Body temperatures, °C', [[:core, '#8a2d52', 'core'], [:skin, '#d48a2c', 'mean skin']], cfg['limits']['core_max_c']],
        ['Felt heat flux into the skin, W/m²', [[:felt, '#5b4a9b', 'felt heat']], nil]
      ]
      panels.each_with_index do |(label, series, limit), pi|
        top = tops[pi]
        vals = series.flat_map { |key, _, _| obs.map { |_, o| o[key] } }
        vals += [lo, hi] if pi == 2
        vals << limit if limit
        if bands
          series.each { |key, _, _| bands.each { |b| vals.concat(b[key]) if b[key] } }
        end
        vmin = vals.min
        vmax = vals.max
        pad = [(vmax - vmin) * 0.08, 0.5].max
        vmin -= pad
        vmax += pad
        yv = ->(v) { top + ph - ph * (v - vmin) / (vmax - vmin) }
        parts << %(<rect x="#{left}" y="#{top}" width="#{pw}" height="#{ph}" fill="#ffffff" stroke="#d9cbb8"/>)
        parts << %(<text x="#{left}" y="#{top - 8}" font-size="12" fill="#3b2a1e">#{esc(label)}</text>)
        5.times do |g|
          v = vmin + (vmax - vmin) * g / 4.0
          yy = yv.call(v).round(1)
          parts << %(<line x1="#{left}" y1="#{yy}" x2="#{left + pw}" y2="#{yy}" stroke="#efe6da"/>)
          parts << %(<text x="#{left - 6}" y="#{yy + 4}" font-size="10" text-anchor="end" fill="#6b5a4a">#{v.round(v.abs < 100 ? 1 : 0)}</text>)
        end
        if pi == 2
          y1 = yv.call(hi).round(1)
          y2 = yv.call(lo).round(1)
          parts << %(<rect x="#{left}" y="#{y1}" width="#{pw}" height="#{(y2 - y1).round(1)}" fill="#3f8f5a" opacity="0.12"/>)
          parts << %(<text x="#{left + pw - 4}" y="#{y1 + 12}" font-size="10" text-anchor="end" fill="#2e6b43">wanted band</text>)
        end
        if limit
          yy = yv.call(limit).round(1)
          parts << %(<line x1="#{left}" y1="#{yy}" x2="#{left + pw}" y2="#{yy}" stroke="#8a2d52" stroke-dasharray="5 4"/>)
          parts << %(<text x="#{left + pw - 4}" y="#{yy - 4}" font-size="10" text-anchor="end" fill="#8a2d52">core limit</text>)
        end
        series.each_with_index do |(key, colour, name), si|
          if bands && bands.first[key]
            up = bands.map { |b| "#{x.call(b[:t]).round(1)},#{yv.call(b[key][2]).round(1)}" }
            dn = bands.reverse.map { |b| "#{x.call(b[:t]).round(1)},#{yv.call(b[key][0]).round(1)}" }
            parts << %(<polygon points="#{(up + dn).join(' ')}" fill="#{colour}" opacity="0.18"/>)
          end
          pts = obs.map { |s, o| "#{x.call(s).round(1)},#{yv.call(o[key]).round(1)}" }.join(' ')
          parts << %(<polyline points="#{pts}" fill="none" stroke="#{colour}" stroke-width="2"/>)
          lx = left + pw - 110 * (series.length - si)
          parts << %(<rect x="#{lx}" y="#{top - 17}" width="10" height="10" fill="#{colour}"/>)
          parts << %(<text x="#{lx + 14}" y="#{top - 8}" font-size="11" fill="#3b2a1e">#{esc(name)}</text>)
        end
        result.events.each do |e|
          next unless e.kind == :ladle

          xx = x.call(e.t - t0).round(1)
          parts << %(<line x1="#{xx}" y1="#{top}" x2="#{xx}" y2="#{top + ph}" stroke="#2f6f8f" stroke-width="1" opacity="0.5"/>)
          parts << %(<text x="#{xx}" y="#{top + ph - 4}" font-size="11" text-anchor="middle" fill="#2f6f8f">◆</text>) if pi == 2
        end
      end
      bottom = tops.last + ph
      (0..(dur / 60).floor).step([(dur / 60 / 8).ceil, 1].max).each do |m|
        xx = x.call(m * 60.0).round(1)
        parts << %(<text x="#{xx}" y="#{bottom + 16}" font-size="10" text-anchor="middle" fill="#6b5a4a">#{m}</text>)
      end
      parts << %(<text x="#{left + pw / 2}" y="#{bottom + 34}" font-size="11" text-anchor="middle" fill="#3b2a1e">minutes on the bench (◆ = ladle of water)</text>)
      parts << '</svg>'
      parts.join("\n")
    end
  end
end
