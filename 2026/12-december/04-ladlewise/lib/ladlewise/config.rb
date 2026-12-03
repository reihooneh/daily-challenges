# frozen_string_literal: true

module Ladlewise
  class ConfigError < StandardError; end

  # Reads a small INI-style description of a sauna, its heater, the bather and
  # the session. Every key is known in advance, every number has a range, and
  # anything unexpected is an error that names the line. Nothing in the file is
  # ever evaluated.
  class Config
    MAX_BYTES = 64 * 1024
    MAX_LINES = 400
    MAX_LINE  = 300
    MAX_LADLES = 20
    NUMBER = /\A[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d{1,2})?\z/

    # key => [default, min, max, description]
    SCHEMA = {
      'room' => {
        'volume_m3' => [8.0, 1.0, 60.0, 'air volume'],
        'wall_area_m2' => [24.0, 4.0, 200.0, 'inside area of walls and ceiling'],
        'wall_u' => [0.35, 0.05, 5.0, 'heat loss through the walls, W/(m2 K)'],
        'panel_kg' => [90.0, 5.0, 2000.0, 'wood that warms with the room'],
        'ach' => [3.0, 0.0, 20.0, 'air changes per hour'],
        'ceiling_m' => [2.1, 1.8, 3.5, 'ceiling height'],
        'gradient_k_per_m' => [12.0, 0.0, 40.0, 'temperature rise per metre of height'],
        'outdoor_c' => [20.0, -30.0, 40.0, 'temperature of the air coming in'],
        'outdoor_rh' => [50.0, 0.0, 100.0, 'humidity of the air coming in']
      },
      'heater' => {
        'power_kw' => [6.0, 0.5, 40.0, 'electric heater power'],
        'stones_kg' => [25.0, 2.0, 300.0, 'stone mass'],
        'stones_ua_w_per_k' => [nil, 1.0, 1000.0, 'stone-to-air heat transfer (default 0.3 W/K per kg)'],
        'direct_fraction' => [0.4, 0.0, 0.9, 'share of heater power going straight to the air'],
        'setpoint_c' => [80.0, 40.0, 110.0, 'thermostat setting, at the sensor near the ceiling'],
        'hysteresis_c' => [4.0, 0.5, 15.0, 'thermostat dead band'],
        'evap_s' => [6.0, 1.0, 60.0, 'time constant for water to flash off hot stones']
      },
      'bather' => {
        'mass_kg' => [75.0, 30.0, 200.0, 'body mass'],
        'height_m' => [1.75, 1.2, 2.2, 'standing height'],
        'met' => [1.0, 0.8, 2.0, 'metabolic rate in met'],
        'bench_m' => [1.0, 0.3, 1.8, 'bench height above the floor'],
        'hc' => [3.0, 2.0, 15.0, 'skin convection coefficient, W/(m2 K)'],
        'sweat_gain' => [1.0, 0.3, 2.0, 'multiplier on the Gagge sweat command'],
        'core_start_c' => [37.0, 36.0, 38.0, 'core temperature on entering'],
        'skin_start_c' => [34.0, 30.0, 37.0, 'mean skin temperature on entering']
      },
      'session' => {
        'preheat_min' => [45.0, 0.0, 180.0, 'heater on before the bather goes in'],
        'duration_min' => [15.0, 1.0, 40.0, 'time on the bench'],
        'ladles' => [[].freeze, nil, nil, 'minute:ml pairs, e.g. 2:250, 6:300'],
        'water_c' => [20.0, 1.0, 60.0, 'temperature of the ladle water']
      },
      'plan' => {
        'felt_lo' => [120.0, 0.0, 2000.0, 'bottom of the wanted felt-heat band, W/m2'],
        'felt_hi' => [260.0, 10.0, 3000.0, 'top of the wanted felt-heat band, W/m2'],
        'ladle_count' => [4.0, 1.0, 10.0, 'ladles the planner may use'],
        'max_ladle_ml' => [400.0, 50.0, 1000.0, 'largest single ladle'],
        'max_water_ml' => [1500.0, 50.0, 5000.0, 'most water for the whole session']
      },
      'limits' => {
        'core_max_c' => [38.8, 37.5, 40.0, 'highest core temperature allowed'],
        'skin_surface_max_c' => [43.0, 40.0, 47.0, 'skin surface temperature that starts to sting'],
        'omega_max' => [0.05, 0.0, 1.0, 'largest Henriques burn integral allowed']
      }
    }.freeze

    attr_reader :values

    def self.load(path)
      raise ConfigError, 'no config file given' if path.nil? || path.empty?

      st = File.lstat(path)
      raise ConfigError, "#{path}: not a regular file" unless st.file?
      raise ConfigError, "#{path}: larger than #{MAX_BYTES} bytes" if st.size > MAX_BYTES

      text = File.open(path, 'rb') { |f| f.read(MAX_BYTES + 1) }
      raise ConfigError, "#{path}: larger than #{MAX_BYTES} bytes" if text.bytesize > MAX_BYTES

      parse(text)
    rescue Errno::ENOENT, Errno::EACCES, Errno::ELOOP, Errno::EISDIR => e
      raise ConfigError, "#{path}: #{e.message.sub(/ @ .*/, '')}"
    end

    def self.parse(text)
      text = text.dup.force_encoding(Encoding::UTF_8)
      raise ConfigError, 'config is not valid UTF-8' unless text.valid_encoding?
      raise ConfigError, "config larger than #{MAX_BYTES} bytes" if text.bytesize > MAX_BYTES

      lines = text.split(/\r?\n/, -1)
      raise ConfigError, "config has more than #{MAX_LINES} lines" if lines.length > MAX_LINES

      new(read_lines(lines))
    end

    def self.read_lines(lines)
      raw = Hash.new { |h, k| h[k] = {} }
      section = nil
      lines.each_with_index do |line, i|
        n = i + 1
        raise ConfigError, "line #{n}: longer than #{MAX_LINE} characters" if line.length > MAX_LINE
        raise ConfigError, "line #{n}: control characters are not allowed" if line.match?(/[\x00-\x08\x0b-\x1f\x7f]/)

        body = line.sub(/#.*/, '').strip
        next if body.empty?

        if (m = body.match(/\A\[([a-z]+)\]\z/))
          section = m[1]
          raise ConfigError, "line #{n}: unknown section [#{section}]" unless SCHEMA.key?(section)

          next
        end
        m = body.match(/\A([a-z_0-9]+)\s*=\s*(.+)\z/)
        raise ConfigError, "line #{n}: expected key = value" unless m
        raise ConfigError, "line #{n}: '#{m[1]}' is outside any [section]" if section.nil?

        key = m[1]
        raise ConfigError, "line #{n}: unknown key '#{key}' in [#{section}]" unless SCHEMA[section].key?(key)
        raise ConfigError, "line #{n}: '#{key}' given twice" if raw[section].key?(key)

        raw[section][key] = [m[2].strip, n]
      end
      raw
    end

    def self.number(str, line, key, min, max)
      raise ConfigError, "line #{line}: '#{key}' must be a number, got '#{str[0, 40]}'" unless str.match?(NUMBER)

      v = Float(str)
      raise ConfigError, "line #{line}: '#{key}' must be finite" unless v.finite?
      raise ConfigError, "line #{line}: '#{key}' = #{v} is outside #{min}..#{max}" if v < min || v > max

      v
    end

    def self.ladles(str, line)
      return [] if str == 'none'

      parts = str.split(',').map(&:strip)
      raise ConfigError, "line #{line}: more than #{MAX_LADLES} ladles" if parts.length > MAX_LADLES

      parts.map do |p|
        m = p.match(/\A([0-9.]+)\s*:\s*([0-9.]+)\z/)
        raise ConfigError, "line #{line}: ladle '#{p[0, 30]}' should look like minute:ml" unless m

        [number(m[1], line, 'ladle minute', 0.0, 40.0), number(m[2], line, 'ladle ml', 1.0, 1000.0)]
      end.sort_by(&:first)
    end

    def self.checked_ladles(list)
      raise ConfigError, "more than #{MAX_LADLES} ladles" if list.length > MAX_LADLES

      list.map do |m, ml|
        m = Float(m)
        ml = Float(ml)
        raise ConfigError, 'ladle minute must be within 0..40' unless m.finite? && m.between?(0.0, 40.0)
        raise ConfigError, 'ladle volume must be within 1..1000 ml' unless ml.finite? && ml.between?(1.0, 1000.0)

        [m, ml]
      end.sort_by(&:first).freeze
    end

    def initialize(raw)
      @values = {}
      SCHEMA.each do |section, keys|
        @values[section] = {}
        keys.each do |key, (default, min, max, _)|
          given = raw.fetch(section, {})[key]
          @values[section][key] =
            if given.nil? then default
            elsif key == 'ladles' then self.class.ladles(*given)
            else self.class.number(given[0], given[1], key, min, max)
            end
        end
      end
      h = @values['heater']
      h['stones_ua_w_per_k'] ||= 0.3 * h['stones_kg']
      cross_checks
      freeze_all
    end

    def [](section)
      @values.fetch(section)
    end

    def head_height
      self['bather']['bench_m'] + 0.5 * self['bather']['height_m']
    end

    # A copy with some values replaced, used by the planner, the sizer and the
    # uncertainty studies. Overrides are range-checked like file values.
    def with(overrides)
      raw = {}
      @values.each do |section, keys|
        raw[section] = {}
        keys.each { |k, v| raw[section][k] = v }
      end
      overrides.each do |(section, key), v|
        spec = SCHEMA.dig(section, key)
        raise ConfigError, "unknown setting #{section}.#{key}" unless spec
        if key == 'ladles'
          raw[section][key] = self.class.checked_ladles(v)
          next
        end

        v = Float(v)
        unless v.finite? && v.between?(spec[1], spec[2])
          raise ConfigError, "#{section}.#{key} = #{v} is outside #{spec[1]}..#{spec[2]}"
        end

        raw[section][key] = v
      end
      self.class.allocate.tap { |c| c.send(:adopt, raw) }
    end

    private

    def adopt(raw)
      @values = raw
      cross_checks
      freeze_all
    end

    def cross_checks
      if self['plan']['felt_lo'] >= self['plan']['felt_hi']
        raise ConfigError, 'plan: felt_lo must be below felt_hi'
      end
      if head_height > self['room']['ceiling_m'] - 0.1
        raise ConfigError, 'bather: head would be within 10 cm of the ceiling; lower bench_m'
      end
      self['session']['ladles'].each do |minute, _|
        if minute > self['session']['duration_min']
          raise ConfigError, "session: ladle at minute #{minute} is after the session ends"
        end
      end
    end

    def freeze_all
      @values.each_value(&:freeze)
      @values.freeze
    end
  end
end
