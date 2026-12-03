# frozen_string_literal: true

require_relative 'config'
require_relative 'session'
require_relative 'planner'
require_relative 'sensitivity'
require_relative 'render'
require_relative 'bench'

module Ladlewise
  class UsageError < StandardError; end

  # Command line front end. Arguments are parsed by hand against a fixed list
  # of options, each with a type and a range.
  class CLI
    USAGE = <<~TEXT
      ladlewise - plan the loyly: when to throw water on the sauna stones, and how much

      usage:
        ladlewise check CONFIG                      validate a sauna description
        ladlewise simulate CONFIG [--every S] [--svg FILE] [--solver auto|trbdf2|dopri5]
        ladlewise plan CONFIG [--ladles K] [--evals N] [--seed S] [--svg FILE]
        ladlewise size CONFIG                       smallest heater that warms up in time
        ladlewise spread CONFIG [--runs N] [--seed S] [--svg FILE]
        ladlewise sensitivity CONFIG [--n N] [--output core|felt|band|ready] [--seed S]
        ladlewise bench [CONFIG]

      every command also takes --budget SECONDS (default 300) as a time limit.
      Not medical advice: if you have a heart condition, are pregnant or have
      been drinking, ask a doctor before using a sauna at all.
    TEXT

    OPTIONS = {
      '--every' => [:float, 10.0, 600.0],
      '--svg' => [:path],
      '--solver' => [:choice, %w[auto trbdf2 dopri5]],
      '--ladles' => [:int, 1, 10],
      '--evals' => [:int, 20, 3000],
      '--seed' => [:int, 0, 2**31 - 1],
      '--runs' => [:int, 4, 400],
      '--n' => [:int, 4, 256],
      '--output' => [:choice, Sensitivity::OUTPUTS.keys],
      '--budget' => [:float, 1.0, 3600.0]
    }.freeze

    COMMANDS = %w[check simulate plan size spread sensitivity bench].freeze
    MAX_SVG = 4 * 1024 * 1024

    def initialize(out: $stdout, err: $stderr)
      @out = out
      @err = err
    end

    def run(argv)
      cmd, positional, opts = parse(argv)
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + opts.fetch('--budget', 300.0)
      send("cmd_#{cmd}", positional, opts)
      0
    rescue UsageError => e
      @err.puts "error: #{e.message}"
      @err.puts
      @err.puts USAGE
      2
    rescue ConfigError, SolverError, ArgumentError => e
      @err.puts "error: #{e.message}"
      1
    end

    private

    def parse(argv)
      raise UsageError, 'too many arguments' if argv.length > 30

      cmd = argv.first
      raise UsageError, 'no command given' if cmd.nil?
      if %w[-h --help help].include?(cmd)
        @out.puts USAGE
        exit 0
      end
      raise UsageError, "unknown command '#{cmd[0, 30]}'" unless COMMANDS.include?(cmd)

      positional = []
      opts = {}
      rest = argv.drop(1)
      until rest.empty?
        a = rest.shift
        if a.start_with?('--')
          spec = OPTIONS[a] or raise UsageError, "unknown option #{a[0, 30]}"
          v = rest.shift or raise UsageError, "#{a} needs a value"
          opts[a] = convert(a, v, spec)
        else
          positional << a
        end
      end
      raise UsageError, 'too many positional arguments' if positional.length > 1

      [cmd, positional, opts]
    end

    def convert(name, value, spec)
      case spec[0]
      when :int
        raise UsageError, "#{name} must be a whole number" unless value.match?(/\A\d{1,10}\z/)

        v = value.to_i
        raise UsageError, "#{name} must be between #{spec[1]} and #{spec[2]}" unless v.between?(spec[1], spec[2])

        v
      when :float
        raise UsageError, "#{name} must be a number" unless value.match?(Config::NUMBER)

        v = Float(value)
        raise UsageError, "#{name} must be between #{spec[1]} and #{spec[2]}" unless v.between?(spec[1], spec[2])

        v
      when :choice
        raise UsageError, "#{name} must be one of #{spec[1].join(', ')}" unless spec[1].include?(value)

        value
      when :path
        raise UsageError, "#{name} must end in .svg" unless value.end_with?('.svg') && value.length < 256
        raise UsageError, "#{name} contains odd characters" if value.match?(/[\x00-\x1f\x7f]/)

        value
      end
    end

    def config(positional)
      path = positional.first or raise UsageError, 'this command needs a CONFIG file'
      Config.load(path)
    end

    def write_svg(path, text)
      raise ArgumentError, 'chart too large' if text.bytesize > MAX_SVG

      dir = File.dirname(path)
      raise ArgumentError, "#{dir}: no such directory" unless File.directory?(dir)
      if File.exist?(path) || File.symlink?(path)
        raise ArgumentError, "#{path}: refusing to overwrite something that is not a regular file" unless File.lstat(path).file?
      end
      File.open(path, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o644) { |f| f.write(text) }
      @out.puts "  chart written to #{path}"
    rescue Errno::ELOOP, Errno::EACCES, Errno::EISDIR => e
      raise ArgumentError, "#{path}: #{e.message.sub(/ @ .*/, '')}"
    end

    def header(cfg, title)
      r = cfg['room']
      h = cfg['heater']
      @out.puts "LADLEWISE · #{title}"
      @out.puts format('  %.1f m3 room, %.1f kW heater with %.0f kg of stones set to %.0f °C; head %.2f m above the floor',
                       r['volume_m3'], h['power_kw'], h['stones_kg'], h['setpoint_c'], cfg.head_height)
      @out.puts
    end

    def cmd_check(pos, _opts)
      cfg = config(pos)
      header(cfg, 'configuration is valid')
      Config::SCHEMA.each_key do |sec|
        vals = cfg[sec].map { |k, v| "#{k}=#{v.is_a?(Array) ? Bench.fmt_ladles(v) : v}" }
        @out.puts "  [#{sec}] #{vals.join(', ')}"
      end
    end

    def cmd_simulate(pos, opts)
      cfg = config(pos)
      s = Session.new(cfg, stepper: opts.fetch('--solver', 'auto'), deadline: @deadline)
      r = s.run(cfg['session']['ladles'])
      header(cfg, 'session timeline')
      @out.puts Render.timeline(cfg, s.model, r, every: opts.fetch('--every', 60.0))
      @out.puts
      @out.puts Render.summary(cfg, r.metrics, r.ready_s)
      write_svg(opts['--svg'], Render.svg(cfg, s.model, r)) if opts['--svg']
    end

    def cmd_plan(pos, opts)
      cfg = config(pos)
      header(cfg, 'ladle plan (CMA-ES)')
      pl = Planner.new(cfg, seed: opts.fetch('--seed', 1), deadline: @deadline)
      plan = pl.optimise(count: opts['--ladles'], max_evals: opts.fetch('--evals', 240))
      if plan.baseline
        b = plan.baseline
        @out.puts format('  your plan : %-46s objective %.4f, %4.1f min in band, core %.2f °C',
                         Bench.fmt_ladles(b[:ladles]), b[:objective], b[:metrics][:in_band_s] / 60, b[:metrics][:peak_core])
      end
      m = plan.metrics
      @out.puts format('  best plan : %-46s objective %.4f, %4.1f min in band, core %.2f °C',
                       Bench.fmt_ladles(plan.ladles), plan.objective, m[:in_band_s] / 60, m[:peak_core])
      @out.puts format('  searched %d sessions; best objective by evaluations: %s', plan.evals,
                       progress(plan.history))
      @out.puts
      s = Session.new(cfg, deadline: @deadline)
      r = s.run(plan.ladles, pre: pl.pre)
      @out.puts Render.timeline(cfg, s.model, r, every: 60.0)
      @out.puts
      @out.puts Render.summary(cfg, r.metrics, r.ready_s)
      write_svg(opts['--svg'], Render.svg(cfg, s.model, r, title: 'Ladlewise: planned session')) if opts['--svg']
    end

    def progress(history)
      step = [history.length / 6, 1].max
      picks = history.each_slice(step).map(&:first)
      picks << history.last unless picks.last.equal?(history.last)
      picks.map { |e, f| "#{e}:#{f.round(4)}" }.join(' ')
    end

    def cmd_size(pos, _opts)
      cfg = config(pos)
      header(cfg, 'heater sizing')
      res = Planner.size_heater(cfg, deadline: @deadline)
      target = res[:target_s]
      @out.puts format('  %8s  %s', 'heater', 'warm-up to the thermostat')
      res[:table].each do |kw, t|
        mark = t <= target ? 'meets' : 'too slow'
        @out.puts format('  %6.1f kW  %-10s %s', kw, t.finite? ? Render.clock(t) : 'never', mark)
      end
      @out.puts
      if res[:power_kw]
        @out.puts format('  Smallest heater that is ready within %d min: %.2f kW (bisection to 0.05 kW)',
                         (target / 60).round, res[:power_kw])
      else
        @out.puts '  Even a 40 kW heater cannot warm this room in time: insulate, or allow a longer preheat.'
      end
      @out.puts format('  Rule of thumb (1 kW per m3) would say %.1f kW.', cfg['room']['volume_m3'])
    end

    def cmd_spread(pos, opts)
      cfg = config(pos)
      header(cfg, 'spread under uncertain inputs (Latin hypercube)')
      sp = Sensitivity.spread(cfg, cfg['session']['ladles'], runs: opts.fetch('--runs', 40),
                                                             seed: opts.fetch('--seed', 1), deadline: @deadline)
      @out.puts format('  %-26s %10s %10s %10s', "#{sp[:runs]} runs", '5 %', 'median', '95 %')
      labels = { ready_s: ['warm-up, min', 1 / 60.0], peak_core: ['peak core, °C', 1], in_band_s: ['minutes in band', 1 / 60.0],
                 mean_felt: ['mean felt heat, W/m2', 1], peak_dew: ['peak dew point, °C', 1], peak_surface: ['peak skin surface, °C', 1] }
      labels.each do |k, (name, scale)|
        q = sp[:stats][k].map { |v| v * scale }
        @out.puts format('  %-26s %10.2f %10.2f %10.2f', name, *q)
      end
      over = cfg['limits']['core_max_c']
      @out.puts
      @out.puts format('  The 95th-percentile core temperature is %.2f °C against a limit of %.1f.', sp[:stats][:peak_core][2], over)
      return unless opts['--svg']

      s = Session.new(cfg, deadline: @deadline)
      r = s.run(cfg['session']['ladles'], record_every: 30.0)
      write_svg(opts['--svg'], Render.svg(cfg, s.model, r, title: 'Ladlewise: session with 90 % bands', bands: sp[:bands]))
    end

    def cmd_sensitivity(pos, opts)
      cfg = config(pos)
      out = opts.fetch('--output', 'core')
      header(cfg, "Sobol' sensitivity of #{Sensitivity::OUTPUTS[out][0]}")
      res = Sensitivity.sobol_session(cfg, cfg['session']['ladles'], output: out, n: opts.fetch('--n', 64),
                                                                       seed: opts.fetch('--seed', 1), deadline: @deadline)
      @out.puts format('  %d sessions; output variance %.4g', res[:evals], res[:variance])
      @out.puts format('  %-24s %-22s %-22s %s', 'input', 'first-order (90 % CI)', 'total effect (90 % CI)', 'share of total')
      tot = [res[:total].sum { |v| [v, 0.0].max }, 1e-12].max
      order = (0...res[:factors].length).sort_by { |i| -res[:total][i] }
      order.each do |i|
        bar = '█' * (([res[:total][i], 0.0].max / tot) * 30).round
        @out.puts format('  %-24s %5.2f (%5.2f..%5.2f) %5.2f (%5.2f..%5.2f)  %s', res[:factors][i],
                         res[:first][i], *res[:first_ci][i], res[:total][i], *res[:total_ci][i], bar)
      end
      @out.puts
      @out.puts '  Measure the top inputs first: they decide how far to trust the plan.'
    end

    def cmd_bench(pos, _opts)
      cfg = pos.empty? ? Config.parse("[session]\nladles = 3:150, 7:150, 11:200\n") : config(pos)
      header(cfg, 'benchmark')
      Bench.run(cfg, @out)
    end
  end
end
