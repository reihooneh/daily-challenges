# frozen_string_literal: true

module Spanreckon
  # Synthetic strain records from simulated lorry traffic on a simply supported
  # span, for examples and tests (real monitoring data is rarely public).
  module Synth
    # Five-axle articulated lorry and two-axle rigid lorry: axle offsets (m) and load shares.
    SEMI = [[0.0, 3.6, 4.9, 11.9, 13.2], [0.12, 0.22, 0.22, 0.22, 0.22]].freeze
    RIGID = [[0.0, 5.0], [0.35, 0.65]].freeze
    # Share of each lane's moment carried by gauges g1, g2, g3 (girder distribution).
    LANE_SHARE = { 'g1' => [0.55, 0.15], 'g2' => [0.35, 0.35], 'g3' => [0.15, 0.55] }.freeze

    module_function

    # Returns CSV text: time_s plus one microstrain column per gauge.
    def record(minutes:, rate_per_hour:, seed:, hz: 10.0, span: 30.0, modulus_mm3: 2.6e7, e_mpa: 210_000.0)
      raise ArgumentError, 'minutes must be 1..240' unless minutes.between?(1, 240)
      raise ArgumentError, 'rate must be 1..2000 lorries per hour' unless rate_per_hour.between?(1, 2000)

      rng = Stats::Normal.new(seed)
      dur = minutes * 60.0
      n = (dur * hz).round
      cols = LANE_SHARE.keys.to_h { |g| [g, Array.new(n, 0.0)] }
      t = 0.0
      loop do
        t += -Math.log(1 - rng.uniform) * 3600.0 / rate_per_hour
        break if t > dur

        add_lorry(cols, rng, t, hz, n, span, modulus_mm3, e_mpa)
      end
      out = +"time_s,#{cols.keys.join(',')}\n"
      n.times do |i|
        drift = 6.0 * Math.sin(2 * Math::PI * i / hz / 1800.0)
        vals = cols.values.map { |c| format('%.1f', c[i] + drift + 1.5 * rng.draw) }
        out << format('%.2f', i / hz) << ',' << vals.join(',') << "\n"
      end
      out
    end

    def add_lorry(cols, rng, t0, hz, n, span, zmod, e_mpa)
      semi = rng.uniform < 0.7
      axles, share = semi ? SEMI : RIGID
      tonnes =
        if semi
          rng.uniform < 0.35 ? 16 + 2 * rng.draw : 36 + 5 * rng.draw
        else
          11 + 3 * rng.draw
        end
      tonnes = tonnes.clamp(5.0, 60.0)
      lane = rng.uniform < 0.65 ? 0 : 1
      speed = (24 + 2.5 * rng.draw).clamp(12.0, 35.0)
      kn = tonnes * 9.81
      len = axles.last + span
      i0 = (t0 * hz).floor
      i1 = [((t0 + len / speed + 4.0) * hz).ceil, n - 1].min
      amp = 0.05 + 0.03 * rng.uniform
      peak = 0.0
      (i0..i1).each do |i|
        x0 = (i / hz - t0) * speed
        m = 0.0
        axles.each_with_index do |off, k|
          x = x0 - off
          next if x <= 0 || x >= span

          m += kn * share[k] * (x <= span / 2 ? x / 2 : (span - x) / 2)
        end
        peak = m if m > peak
        dyn = x0 > len ? peak * amp * Math.exp(-(x0 - len) / speed * 1.5) * Math.sin(2 * Math::PI * 3.1 * (x0 - len) / speed) : 0.0
        micro = (m + dyn) * 1e6 / zmod / e_mpa * 1e6 # kNm -> Nmm -> MPa -> microstrain
        cols.each { |g, c| c[i] += micro * LANE_SHARE[g][lane] }
      end
    end
  end
end
