# frozen_string_literal: true

module Spanreckon
  class ConfigError < StandardError; end

  # Safe file access shared by the config and record readers.
  module SafeFile
    MAX_CONFIG_BYTES = 1_000_000

    module_function

    def check_path!(path)
      raise ConfigError, 'path must be a string' unless path.is_a?(String)
      raise ConfigError, 'path is empty' if path.empty?
      raise ConfigError, 'path contains a NUL byte' if path.include?("\0")
      raise ConfigError, 'path is too long' if path.bytesize > 1024
    end

    # Reads a regular file (not a symlink, device, FIFO or directory) under a size cap.
    def read(path, max_bytes)
      check_path!(path)
      st = begin
        File.lstat(path)
      rescue SystemCallError => e
        raise ConfigError, "cannot open #{path}: #{e.class.name.split('::').last}"
      end
      raise ConfigError, "#{path} is a symbolic link; give the real file" if st.symlink?
      raise ConfigError, "#{path} is not a regular file" unless st.file?
      raise ConfigError, "#{path} is larger than #{max_bytes} bytes" if st.size > max_bytes

      data = File.open(path, 'rb') { |f| f.read(max_bytes + 1) } || ''
      raise ConfigError, "#{path} grew past #{max_bytes} bytes while reading" if data.bytesize > max_bytes

      data.force_encoding('UTF-8')
      raise ConfigError, "#{path} is not valid UTF-8" unless data.valid_encoding?

      data
    end

    # Output: a new file or an existing regular file, inside an existing folder.
    def check_output!(path)
      check_path!(path)
      dir = File.dirname(path)
      raise ConfigError, "folder #{dir} does not exist" unless File.directory?(dir)

      return unless File.exist?(path) || File.symlink?(path)

      st = File.lstat(path)
      raise ConfigError, "#{path} is a symbolic link; refusing to write" if st.symlink?
      raise ConfigError, "#{path} exists and is not a regular file" unless st.file?
    end

    def write(path, text)
      check_output!(path)
      File.open(path, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o644) { |f| f.write(text) }
    end
  end

  # Inspection method: a probability-of-detection curve plus its price.
  Method = Struct.new(:name, :a50, :slope, :pmax, :hours, :cost, :size_sd_ln, keyword_init: true) do
    # Log-logistic POD (MIL-HDBK-1823A hit/miss form): pmax / (1 + (a50/a)^slope).
    def pod(depth)
      return 0.0 if depth <= 0

      pmax / (1.0 + (a50 / depth)**slope)
    end
  end

  Inspection = Struct.new(:year, :method, :size, keyword_init: true) do
    def detected?
      !size.nil?
    end
  end

  Detail = Struct.new(:name, :gauge, :scf, :category, :thickness, :critical_depth, :a0_mean, :a0_fixed,
                      :b_cov, :y_cov, :mk_coef, :installed_year, :inspections, keyword_init: true)

  # The whole input: bridge, record, costs, inspection methods and welded details.
  class Config
    EN_CATEGORIES = [36, 40, 45, 50, 56, 63, 71, 80, 90, 100, 112, 125, 140, 160].freeze
    NAME_RE = /\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\z/
    MAX_LINES = 5000
    MAX_LINE = 2000
    MAX_DETAILS = 24
    MAX_METHODS = 8
    MAX_INSPECTIONS = 60

    # key => [min, max, default]
    BRIDGE = {
      'age_years' => [1, 150, nil], 'design_life_years' => [2, 200, nil],
      'record_service_year' => [0, 150, nil], 'traffic_growth' => [-0.05, 0.10, 0.01],
      'traffic_growth_sd' => [0.0, 0.05, 0.005], 'discount_rate' => [0.0, 0.15, 0.03],
      'budget_hours' => [0.0, 10_000.0, 20.0], 'target_annual_pf' => [1e-8, 1e-2, 1e-4],
      'youngs_modulus_mpa' => [150_000.0, 250_000.0, 210_000.0], 'sn_log10_sd' => [0.05, 0.5, 0.2]
    }.freeze
    RECORD = { 'annual_factor' => [0.01, 1.0, 1.0], 'gate_mpa' => [0.0, 50.0, 2.0] }.freeze
    COSTS = { 'failure' => [0.0, 1e10, 2_000_000.0], 'repair' => [0.0, 1e8, 20_000.0] }.freeze
    METHOD = {
      'pod_a50_mm' => [0.05, 50.0, nil], 'pod_slope' => [0.3, 10.0, 2.0], 'pod_max' => [0.1, 1.0, 1.0],
      'hours' => [0.01, 100.0, 1.0], 'cost' => [0.0, 1e6, 500.0], 'size_sd_ln' => [0.01, 2.0, 0.3]
    }.freeze
    DETAIL = {
      'scf' => [0.5, 5.0, 1.0], 'category' => [36, 160, nil], 'thickness_mm' => [4.0, 100.0, nil],
      'critical_depth_mm' => [0.5, 60.0, nil], 'a0_mean_mm' => [0.01, 1.0, 0.1], 'b_cov' => [0.0, 0.5, 0.1],
      'y_cov' => [0.0, 0.5, 0.1], 'mk_coef' => [0.0, 2.0, 0.51], 'installed_year' => [0, 150, 0]
    }.freeze
    MODEL = {
      'nodes' => [41, 401, 121], 'samples' => [50, 5000, 300], 'particles' => [100, 5000, 400],
      'seed' => [0, 2_147_483_647, 20_261_220]
    }.freeze
    DEFAULT_METHODS = {
      'visual' => { 'pod_a50_mm' => 2.5, 'pod_slope' => 1.6, 'pod_max' => 0.85, 'hours' => 1.5,
                    'cost' => 250.0, 'size_sd_ln' => 0.6 },
      'mt' => { 'pod_a50_mm' => 0.4, 'pod_slope' => 1.43, 'pod_max' => 1.0, 'hours' => 6.0,
                'cost' => 1500.0, 'size_sd_ln' => 0.35 },
      'ut' => { 'pod_a50_mm' => 0.8, 'pod_slope' => 2.5, 'pod_max' => 1.0, 'hours' => 8.0,
                'cost' => 2500.0, 'size_sd_ln' => 0.15 }
    }.freeze

    attr_reader :bridge, :record_file, :record, :costs, :methods, :details, :model, :name, :base_dir

    def self.load(path)
      text = SafeFile.read(path, SafeFile::MAX_CONFIG_BYTES)
      new(text, File.dirname(File.expand_path(path)))
    end

    def self.parse(text, base_dir = Dir.pwd)
      new(text, base_dir)
    end

    def initialize(text, base_dir)
      @base_dir = base_dir
      sections = parse_ini(text)
      build(sections)
    end

    def age
      @bridge['age_years'].to_i
    end

    # A copy with some [bridge] values replaced (the original is untouched).
    def with_bridge(changes)
      copy = dup
      copy.bridge = @bridge.merge(changes)
      copy
    end

    protected

    attr_writer :bridge

    public

    def life
      @bridge['design_life_years'].to_i
    end

    def horizon
      life - age
    end

    def record_path
      return nil unless @record_file

      File.expand_path(@record_file, @base_dir)
    end

    private

    def parse_ini(text)
      raise ConfigError, 'config must be text' unless text.is_a?(String)

      lines = text.lines
      raise ConfigError, "config has more than #{MAX_LINES} lines" if lines.size > MAX_LINES

      sections = []
      current = nil
      lines.each_with_index do |raw, i|
        raise ConfigError, "line #{i + 1} is longer than #{MAX_LINE} characters" if raw.size > MAX_LINE

        line = raw.chomp.sub(/\s[#;].*\z/, '').strip
        next if line.empty? || line.start_with?('#', ';')

        if (m = line.match(/\A\[\s*([a-z]+)(?:\s+([^\]]+?))?\s*\]\z/))
          current = { kind: m[1], name: m[2], line: i + 1, kv: {} }
          sections << current
        elsif (m = line.match(/\A([a-z0-9_]+)\s*=\s*(.*)\z/))
          raise ConfigError, "line #{i + 1}: key outside any [section]" unless current
          raise ConfigError, "line #{i + 1}: '#{m[1]}' given twice" if current[:kv].key?(m[1])

          current[:kv][m[1]] = m[2]
        else
          raise ConfigError, "line #{i + 1}: expected [section] or key = value"
        end
      end
      sections
    end

    def num(kv, key, spec, where)
      lo, hi, default = spec
      raw = kv[key]
      if raw.nil?
        raise ConfigError, "#{where}: '#{key}' is required" if default.nil?

        return default
      end
      unless raw.match?(/\A[+-]?(\d+(\.\d+)?|\.\d+)([eE][+-]?\d{1,2})?\z/)
        raise ConfigError, "#{where}: '#{key}' must be a number, got #{raw[0, 40].inspect}"
      end

      v = Float(raw)
      raise ConfigError, "#{where}: '#{key}' = #{raw} is outside #{lo}..#{hi}" unless v.finite? && v.between?(lo, hi)

      v
    end

    def numbers(kv, schema, where, extra_keys = [])
      unknown = kv.keys - schema.keys - extra_keys
      raise ConfigError, "#{where}: unknown key '#{unknown.first}'" unless unknown.empty?

      schema.to_h { |k, spec| [k, num(kv, k, spec, where)] }
    end

    def check_name!(name, what)
      raise ConfigError, "#{what} needs a name, e.g. [#{what} g1]" if name.nil?
      raise ConfigError, "#{what} name '#{name[0, 40]}' must be 1-32 letters, digits, _ or -" unless name.match?(NAME_RE)
    end

    def build(sections)
      by_kind = sections.group_by { |s| s[:kind] }
      allowed = %w[bridge record costs method detail model]
      bad = by_kind.keys - allowed
      raise ConfigError, "unknown section [#{bad.first}]" unless bad.empty?

      %w[bridge record costs model].each do |k|
        raise ConfigError, "[#{k}] given twice" if (by_kind[k] || []).size > 1
      end
      bsec = (by_kind['bridge'] || []).first
      raise ConfigError, '[bridge] section is required' unless bsec

      @name = (bsec[:kv]['name'] || 'Unnamed bridge')
      raise ConfigError, '[bridge]: name must be 1-80 printable characters' unless @name.match?(/\A[[:print:]]{1,80}\z/)

      @bridge = numbers(bsec[:kv], BRIDGE, '[bridge]', ['name'])
      %w[age_years design_life_years record_service_year].each do |k|
        raise ConfigError, "[bridge]: '#{k}' must be a whole number of years" unless @bridge[k] == @bridge[k].round
      end
      raise ConfigError, '[bridge]: design_life_years must exceed age_years' unless @bridge['design_life_years'] > @bridge['age_years']
      raise ConfigError, '[bridge]: record_service_year cannot be after age_years' if @bridge['record_service_year'] > @bridge['age_years']
      raise ConfigError, '[bridge]: more than 120 years left to plan' if horizon > 120

      rsec = (by_kind['record'] || []).first
      raise ConfigError, '[record] section with file = ... is required' unless rsec

      @record = numbers(rsec[:kv], RECORD, '[record]', ['file'])
      @record_file = rsec[:kv]['file']
      check_record_file!
      csec = (by_kind['costs'] || []).first
      @costs = numbers(csec ? csec[:kv] : {}, COSTS, '[costs]')
      msec = (by_kind['model'] || []).first
      @model = numbers(msec ? msec[:kv] : {}, MODEL, '[model]')
      @model.each_key { |k| @model[k] = @model[k].to_i }
      @model['nodes'] += 1 if @model['nodes'].even?
      build_methods(by_kind['method'] || [])
      build_details(by_kind['detail'] || [])
    end

    def check_record_file!
      f = @record_file
      raise ConfigError, '[record]: file is required' if f.nil? || f.empty?
      raise ConfigError, '[record]: file must be a relative path like data/strain.csv' if f.start_with?('/', '~')
      raise ConfigError, '[record]: file must not contain ..' if f.split(%r{[/\\]}).include?('..')
      raise ConfigError, '[record]: file name has unsafe characters' unless f.match?(%r{\A[A-Za-z0-9_./-]{1,200}\z})
    end

    def build_methods(secs)
      raise ConfigError, "at most #{MAX_METHODS} [method] sections" if secs.size > MAX_METHODS

      @methods = {}
      if secs.empty?
        DEFAULT_METHODS.each { |n, kv| @methods[n] = make_method(n, kv.transform_values(&:to_s)) }
        return
      end
      secs.each do |s|
        check_name!(s[:name], 'method')
        raise ConfigError, "[method #{s[:name]}] given twice" if @methods.key?(s[:name])

        @methods[s[:name]] = make_method(s[:name], s[:kv])
      end
    end

    def make_method(name, kv)
      v = numbers(kv, METHOD, "[method #{name}]")
      Method.new(name: name, a50: v['pod_a50_mm'], slope: v['pod_slope'], pmax: v['pod_max'],
                 hours: v['hours'], cost: v['cost'], size_sd_ln: v['size_sd_ln'])
    end

    def build_details(secs)
      raise ConfigError, 'at least one [detail NAME] section is required' if secs.empty?
      raise ConfigError, "at most #{MAX_DETAILS} [detail] sections" if secs.size > MAX_DETAILS

      seen = {}
      @details = secs.map do |s|
        check_name!(s[:name], 'detail')
        raise ConfigError, "[detail #{s[:name]}] given twice" if seen[s[:name]]

        seen[s[:name]] = true
        make_detail(s[:name], s[:kv])
      end
    end

    def make_detail(name, kv)
      where = "[detail #{name}]"
      v = numbers(kv, DETAIL, where, %w[gauge inspections a0_fixed])
      cat = v['category']
      raise ConfigError, "#{where}: category #{cat} is not an EN 1993-1-9 detail category (#{EN_CATEGORIES.join(', ')})" unless EN_CATEGORIES.include?(cat.round) && cat == cat.round

      t = v['thickness_mm']
      ac = v['critical_depth_mm']
      raise ConfigError, "#{where}: critical_depth_mm must be at most 0.6 x thickness (the K solution's range)" if ac > 0.6 * t + 1e-9
      raise ConfigError, "#{where}: critical_depth_mm must exceed 10 x a0_mean_mm" if ac < 10 * v['a0_mean_mm']

      gauge = kv['gauge']
      check_name!(gauge, 'gauge')
      inst = v['installed_year']
      raise ConfigError, "#{where}: installed_year must be whole" unless inst == inst.round
      raise ConfigError, "#{where}: installed_year is after the bridge's age" if inst >= age

      fixed = kv['a0_fixed']
      raise ConfigError, "#{where}: a0_fixed must be yes or no" unless fixed.nil? || %w[yes no].include?(fixed)

      Detail.new(name: name, gauge: gauge, scf: v['scf'], category: cat.to_i, thickness: t, critical_depth: ac,
                 a0_mean: v['a0_mean_mm'], a0_fixed: fixed == 'yes', b_cov: v['b_cov'], y_cov: v['y_cov'],
                 mk_coef: v['mk_coef'], installed_year: inst.to_i,
                 inspections: parse_inspections(kv['inspections'], where, inst.to_i))
    end

    def parse_inspections(raw, where, inst)
      return [] if raw.nil? || raw.strip.empty?

      items = raw.split(',').map(&:strip)
      raise ConfigError, "#{where}: at most #{MAX_INSPECTIONS} inspections" if items.size > MAX_INSPECTIONS

      list = items.map do |it|
        m = it.match(/\A(\d{1,3}):([A-Za-z0-9_-]{1,32}):(none|\d{1,3}(?:\.\d{1,4})?)\z/)
        raise ConfigError, "#{where}: inspection '#{it[0, 40]}' should look like 30:mt:none or 34:ut:2.5" unless m

        year = m[1].to_i
        meth = @methods[m[2]]
        raise ConfigError, "#{where}: unknown inspection method '#{m[2]}'" unless meth
        raise ConfigError, "#{where}: inspection in year #{year} is not after installation (#{inst})" if year <= inst
        raise ConfigError, "#{where}: inspection in year #{year} is in the future (age #{age})" if year > age

        size = m[3] == 'none' ? nil : Float(m[3])
        raise ConfigError, "#{where}: measured depth must be positive" if size && size <= 0

        Inspection.new(year: year, method: meth, size: size)
      end
      years = list.map(&:year)
      raise ConfigError, "#{where}: inspections must be in increasing years, one per year" unless years == years.uniq.sort

      list
    end
  end
end
