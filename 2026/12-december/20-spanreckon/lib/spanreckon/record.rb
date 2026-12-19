# frozen_string_literal: true

module Spanreckon
  # A strain-gauge record: time in seconds and one column of microstrain per gauge.
  class Record
    MAX_BYTES = 48_000_000
    MAX_ROWS = 600_000
    MAX_GAUGES = 16
    MAX_STRAIN = 5000.0 # microstrain; steel yields near 1700, so beyond this the gauge is broken
    NUM_RE = /\A[+-]?(\d+(\.\d+)?|\.\d+)([eE][+-]?\d{1,2})?\z/

    attr_reader :times, :columns

    def self.load(path)
      new(SafeFile.read(path, MAX_BYTES))
    end

    def initialize(text)
      lines = text.each_line
      header = nil
      @times = []
      @columns = {}
      names = nil
      lines.each_with_index do |raw, i|
        line = raw.strip
        next if line.empty? || line.start_with?('#')

        if header.nil?
          header = line.split(',').map(&:strip)
          check_header!(header)
          names = header[1..]
          names.each { |n| @columns[n] = [] }
          next
        end
        raise ConfigError, "record has more than #{MAX_ROWS} rows" if @times.size >= MAX_ROWS

        cells = line.split(',', -1).map(&:strip)
        raise ConfigError, "record line #{i + 1}: expected #{header.size} values, got #{cells.size}" unless cells.size == header.size

        vals = cells.map do |c|
          raise ConfigError, "record line #{i + 1}: '#{c[0, 20]}' is not a number" unless c.match?(NUM_RE)

          Float(c)
        end
        t = vals[0]
        raise ConfigError, "record line #{i + 1}: time must increase" if !@times.empty? && t <= @times[-1]
        raise ConfigError, "record line #{i + 1}: time outside 0..10^7 s" unless t.between?(0, 1e7)

        names.each_with_index do |n, k|
          v = vals[k + 1]
          raise ConfigError, "record line #{i + 1}: |strain| above #{MAX_STRAIN.to_i} microstrain on #{n}" if v.abs > MAX_STRAIN

          @columns[n] << v
        end
        @times << t
      end
      raise ConfigError, 'record has no header line' if header.nil?
      raise ConfigError, 'record needs at least 100 rows' if @times.size < 100
    end

    def duration_s
      dt = (@times[-1] - @times[0]) / (@times.size - 1)
      @times[-1] - @times[0] + dt
    end

    def gauge_names
      @columns.keys
    end

    private

    def check_header!(header)
      raise ConfigError, "record header must start with time_s, got #{header[0].to_s[0, 20].inspect}" unless header[0] == 'time_s'
      raise ConfigError, 'record needs at least one gauge column' if header.size < 2
      raise ConfigError, "record has more than #{MAX_GAUGES} gauges" if header.size - 1 > MAX_GAUGES
      raise ConfigError, 'record has a repeated gauge name' unless header.uniq.size == header.size

      header[1..].each do |n|
        raise ConfigError, "gauge name '#{n[0, 40]}' must be 1-32 letters, digits, _ or -" unless n.match?(Config::NAME_RE)
      end
    end
  end

  # Rainflow cycle counting (ASTM E1049-85, section 5.4.4) and stress spectra.
  module Rainflow
    module_function

    # Reversals that survive a hysteresis gate: a reversal is kept only when the
    # signal then moves at least `gate` the other way, which strips noise.
    def turning_points(series, gate)
      return series.dup if series.size < 2

      out = [series[0]]
      cand = series[0]
      dir = 0
      series.each_with_index do |x, i|
        next if i.zero?

        if dir.zero?
          d = x - out[0]
          if d.abs >= gate && d.abs.positive?
            dir = d.positive? ? 1 : -1
            cand = x
          end
        elsif dir.positive?
          if x > cand
            cand = x
          elsif cand - x >= gate && cand > x
            out << cand
            cand = x
            dir = -1
          end
        elsif x < cand
          cand = x
        elsif x - cand >= gate && x > cand
          out << cand
          cand = x
          dir = 1
        end
      end
      out << cand unless dir.zero?
      out
    end

    # ASTM E1049 rainflow on a sequence of reversals. Returns [[range, count], ...]
    # with count 1.0 for full cycles and 0.5 for half cycles.
    def count(points)
      stack = []
      cycles = []
      points.each do |p|
        stack << p
        while stack.size >= 3
          x = (stack[-1] - stack[-2]).abs
          y = (stack[-2] - stack[-3]).abs
          break if x < y

          if stack.size == 3
            cycles << [y, 0.5]
            stack.shift
          else
            cycles << [y, 1.0]
            stack.slice!(-3, 2)
          end
        end
      end
      (0...(stack.size - 1)).each { |i| cycles << [(stack[i + 1] - stack[i]).abs, 0.5] }
      cycles
    end

    # Independent check for tests: the reservoir picture on a closed history
    # (rotated to start and end at its largest absolute value). Repeatedly removes
    # an innermost hysteresis loop (a pair whose range is no larger than either
    # neighbour's) until only the outer cycle remains. Returns [[range, count], ...].
    def closed_cycles_bruteforce(points)
      return [] if points.size < 2

      k = points.each_index.max_by { |i| points[i].abs }
      seq = drop_monotone(points[k..] + points[0..k])
      cycles = []
      while seq.size >= 4
        idx = (1...(seq.size - 2)).find do |i|
          r = (seq[i + 1] - seq[i]).abs
          r <= (seq[i] - seq[i - 1]).abs && r <= (seq[i + 2] - seq[i + 1]).abs
        end
        break unless idx

        cycles << [(seq[idx + 1] - seq[idx]).abs, 1.0]
        seq.slice!(idx, 2)
        seq = drop_monotone(seq)
      end
      (0...(seq.size - 1)).each { |i| cycles << [(seq[i + 1] - seq[i]).abs, 0.5] }
      cycles
    end

    # Removes repeated values and intermediate points of monotone runs.
    def drop_monotone(seq)
      return seq.dup if seq.empty?

      out = [seq[0]]
      seq[1..].each do |v|
        if out.size >= 2 && (v - out[-1]) * (out[-1] - out[-2]) >= 0
          out[-1] = v
        elsif v != out[-1]
          out << v
        end
      end
      out
    end
  end

  # Stress-range spectrum at a detail, scaled to cycles per year.
  class Spectrum
    attr_reader :cycles, :per_year_factor

    # cycles: [[range_mpa, count]], per_year_factor: multiply counts to get per-year
    def initialize(cycles, per_year_factor)
      @cycles = cycles
      @per_year_factor = per_year_factor
    end

    def self.from_record(record, gauge, scf, cfg)
      col = record.columns[gauge] or raise ConfigError, "gauge '#{gauge}' is not a column of the record"
      e = cfg.bridge['youngs_modulus_mpa']
      stress = col.map { |us| us * 1e-6 * e * scf }
      tp = Rainflow.turning_points(stress, cfg.record['gate_mpa'])
      cyc = Rainflow.count(tp)
      factor = 365.25 * 86_400 / record.duration_s * cfg.record['annual_factor']
      new(cyc, factor)
    end

    def scaled(factor)
      Spectrum.new(@cycles.map { |r, c| [r * factor, c] }, @per_year_factor)
    end

    def cycles_per_year
      @cycles.sum { |_, c| c } * @per_year_factor
    end

    # Sum of n * range^m per year (the "damage sum" the Paris law integrates).
    def moment_per_year(m)
      @cycles.sum { |r, c| c * r**m } * @per_year_factor
    end

    def equivalent_range(m)
      n = cycles_per_year
      return 0.0 if n.zero?

      (moment_per_year(m) / n)**(1.0 / m)
    end

    def max_range
      @cycles.map(&:first).max || 0.0
    end

    # Histogram of per-year counts in bins of `width` MPa.
    def histogram(width)
      h = Hash.new(0.0)
      @cycles.each { |r, c| h[(r / width).floor] += c * @per_year_factor }
      h.sort.map { |b, n| [b * width, (b + 1) * width, n] }
    end
  end
end
