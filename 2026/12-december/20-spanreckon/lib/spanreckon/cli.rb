# frozen_string_literal: true

module Spanreckon
  # Command-line front end.
  class CLI
    USAGE = <<~TXT
      spanreckon: risk-based fatigue inspection planning for welded steel bridges

      usage: spanreckon COMMAND [options]

        check    BRIDGE.ini              validate the inputs and show every value used
        spectrum BRIDGE.ini              rainflow stress spectra and the EN 1993-1-9 Miner check
        life     BRIDGE.ini              probability of fatigue failure over time, no inspections
        update   BRIDGE.ini              what past inspections say: posterior crack depth and risk
        plan     BRIDGE.ini              cheapest inspection policy per detail within the crew budget
        report   BRIDGE.ini -o OUT.html  the plan as a self-contained HTML report
        synth    -o OUT.csv              simulate a strain record from lorry traffic
        validate BRIDGE.ini [--quick]    checks against ASTM, brute force, Monte Carlo and simulated truth
        bench    BRIDGE.ini              timings of each stage

      options:
        --particles N   SMC particles (100-5000)      --samples N   planning samples (50-5000)
        --seed N        random seed                    -o FILE       output file
        --minutes N     synth: record length (1-240)  --rate N      synth: lorries per hour (1-2000)
        --quick         validate: fewer trials
    TXT

    COMMANDS = { 'check' => :cmd_check, 'spectrum' => :cmd_spectrum, 'life' => :cmd_life, 'update' => :cmd_update,
                 'plan' => :cmd_plan, 'report' => :cmd_report, 'validate' => :cmd_validate, 'bench' => :cmd_bench }.freeze

    INT_OPTS = { '--particles' => [100, 5000], '--samples' => [50, 5000], '--seed' => [0, 2_147_483_647],
                 '--minutes' => [1, 240], '--rate' => [1, 2000] }.freeze

    def initialize(out: $stdout, err: $stderr)
      @out = out
      @err = err
    end

    def run(argv)
      cmd, args, opts = parse(argv.dup)
      case cmd
      when nil, 'help', '-h', '--help' then @out.puts USAGE
      when 'version', '--version' then @out.puts "spanreckon #{VERSION}"
      when 'synth' then synth(opts)
      when *COMMANDS.keys
        raise ConfigError, "#{cmd} needs a bridge file" unless args.size == 1

        method(COMMANDS.fetch(cmd)).call(engine(args[0], opts), opts)
      else
        raise ConfigError, "unknown command '#{cmd.to_s[0, 20]}' (try: spanreckon help)"
      end
      0
    rescue ConfigError, ArgumentError => e
      @err.puts "spanreckon: #{e.message}"
      2
    end

    private

    def parse(argv)
      cmd = argv.shift
      args = []
      opts = {}
      until argv.empty?
        a = argv.shift
        raise ConfigError, 'argument too long' if a.size > 1024

        if INT_OPTS.key?(a)
          v = argv.shift
          lo, hi = INT_OPTS[a]
          raise ConfigError, "#{a} needs a whole number #{lo}-#{hi}" unless v&.match?(/\A\d{1,10}\z/) && v.to_i.between?(lo, hi)

          opts[a.delete_prefix('--').to_sym] = v.to_i
        elsif %w[-o --out].include?(a)
          v = argv.shift or raise ConfigError, "#{a} needs a file name"
          opts[:out] = v
        elsif a == '--quick'
          opts[:quick] = true
        elsif a.start_with?('-')
          raise ConfigError, "unknown option '#{a[0, 30]}'"
        else
          args << a
        end
      end
      raise ConfigError, 'too many arguments' if args.size > 1

      [cmd, args, opts]
    end

    def engine(path, opts)
      cfg = Config.load(path)
      cfg.model['particles'] = opts[:particles] if opts[:particles]
      cfg.model['samples'] = opts[:samples] if opts[:samples]
      cfg.model['seed'] = opts[:seed] if opts[:seed]
      Engine.new(cfg)
    end

    def progress(msg)
      @err.puts "  … #{msg}"
    end

    def cmd_check(eng, _opts)
      @out.puts Report.check(eng)
    end

    def cmd_spectrum(eng, _opts)
      @out.puts Report.spectrum(eng)
    end

    def cmd_life(eng, _opts)
      @out.puts Report.life(eng)
    end

    def cmd_update(eng, _opts)
      progress 'sampling the posterior'
      post = eng.posterior
      @out.puts Report.update(eng, post, eng.summaries(post))
    end

    def cmd_plan(eng, _opts)
      progress 'sampling the posterior'
      post = eng.posterior
      progress "pricing #{Plan.options(eng.cfg.methods).size} policies for #{eng.dms.size} details"
      @out.puts Report.plan(eng, eng.plan(post))
    end

    def cmd_report(eng, opts)
      raise ConfigError, 'report needs -o OUT.html' unless opts[:out]
      raise ConfigError, 'report file must end in .html' unless opts[:out].end_with?('.html')

      SafeFile.check_output!(opts[:out])
      progress 'sampling the posterior'
      post = eng.posterior
      progress 'planning'
      plan = eng.plan(post)
      SafeFile.write(opts[:out], Html.render(eng, post, eng.summaries(post), plan))
      @out.puts "wrote #{opts[:out]}"
    end

    def synth(opts)
      raise ConfigError, 'synth needs -o OUT.csv' unless opts[:out]
      raise ConfigError, 'synth file must end in .csv' unless opts[:out].end_with?('.csv')

      text = Synth.record(minutes: opts[:minutes] || 30, rate_per_hour: opts[:rate] || 45, seed: opts[:seed] || 11)
      SafeFile.write(opts[:out], text)
      @out.puts "wrote #{opts[:out]} (#{text.lines.size - 1} rows)"
    end

    def cmd_validate(eng, opts)
      q = opts[:quick]
      cfg = eng.cfg
      dm0 = eng.dms.max_by { |dm| Reliability.pf_conditional(dm, [cfg.life], samples: 200)[0][0] }
      @out.puts "SPANRECKON · validation\n\n"

      rf = Validation.rainflow(trials: q ? 100 : 500)
      @out.puts "1. Rainflow counting"
      @out.puts "   ASTM E1049 worked example: #{rf[:astm_ok] ? 'matches' : 'DIFFERS'} #{rf[:astm]}"
      @out.puts "   Random closed histories, ASTM vs brute-force reservoir: #{rf[:agree]}/#{rf[:trials]} identical damage sums\n\n"

      progress 'reliability cross-check'
      @out.puts "2. Probability of failure, #{dm0.detail.name}: conditional MC vs crude MC vs subset simulation"
      rel = Validation.reliability(dm0, [60, 80, cfg.life], crude_n: q ? 20_000 : 80_000)
      rows = rel.map do |r|
        crude = r[:crude] ? "#{Report.sci(r[:crude][0])} ± #{Report.sci(r[:crude][1])}" : 'too rare'
        [r[:year], "#{Report.sci(r[:cond])} ± #{Report.sci(r[:cond_se])}", crude,
         "#{Report.sci(r[:subset])} (cov #{format('%.2f', r[:subset_cov])}, #{r[:levels]} level#{r[:levels] == 1 ? '' : 's'})"]
      end
      @out.puts Report.table(['year', 'conditional MC', 'crude MC', 'subset simulation'], rows).gsub(/^/, '   ')
      cands = eng.dms.product((50..cfg.life).step(5).to_a).map do |dm, y|
        [dm, y, Reliability.pf_conditional(dm, [y], samples: 300)[0][0]]
      end
      rare = cands.select { |_, _, p| p.between?(1e-9, 1e-5) }.min_by { |_, _, p| p } || cands.min_by { |_, _, p| (Math.log10([p, 1e-300].max) + 7).abs }
      rr = Validation.reliability(rare[0], [rare[1]], crude_n: 1000)[0]
      @out.puts "   Rare event, #{rare[0].detail.name} by year #{rare[1]}: conditional #{Report.sci(rr[:cond])} ± " \
                "#{Report.sci(rr[:cond_se])} vs subset #{Report.sci(rr[:subset])} (cov #{format('%.2f', rr[:subset_cov])}, " \
                "#{rr[:levels]} levels; crude MC would need ~#{format('%.0e', 100 / [rr[:cond], 1e-300].max)} samples)\n\n"
      progress 'SMC against importance sampling'
      @out.puts '3. Posterior: tempered SMC vs importance sampling with many prior draws'
      eng.dms.select { |dm| dm.detail.inspections.any? }.first(2).each do |dm|
        one = DetailModel.new(dm.detail, dm.spectrum, cfg, calibrate: false)
        one.set_c(dm.mu, dm.sigma)
        v = Validation.smc_vs_is(one, eng.grid, eng.now, particles: q ? 300 : 800, is_n: q ? 6000 : 30_000)
        @out.puts "   #{dm.detail.name}: depth now median #{format('%.3f', v[:smc][:depth][1])} vs " \
                  "#{format('%.3f', v[:is][:depth][1])} mm; 95 % #{format('%.3f', v[:smc][:depth][2])} vs " \
                  "#{format('%.3f', v[:is][:depth][2])}; P(fracture, 10 y) #{Report.sci(v[:smc][:pf_ahead])} vs " \
                  "#{Report.sci(v[:is][:pf_ahead])} (IS effective size #{v[:is_ess].round})"
      end
      @out.puts

      progress 'coverage on simulated details'
      trials = q ? 12 : 60
      cov = Validation.coverage(cfg, dm0, eng.grid, trials: trials, particles: q ? 150 : 250)
      @out.puts "4. Calibration on #{cov[:trials]} simulated #{dm0.detail.name}-like details " \
                "(two inspections each, #{cov[:detected]} with a find)"
      @out.puts "   90 % interval for today's crack depth held the truth #{cov[:depth]}/#{cov[:trials]} times"
      @out.puts "   90 % interval for the year it becomes critical held the truth #{cov[:fail]}/#{cov[:trials]} times\n\n"

      progress 'lifecycle simulation'
      @out.puts '5. Planner cost (renewal equation) vs forward simulation of whole lifecycles, no traffic growth'
      cfg0 = cfg.with_bridge('traffic_growth' => 0.0, 'traffic_growth_sd' => 0.0)
      fresh = eng.renewed(dm0)
      flat = DetailModel.new(fresh.detail, dm0.spectrum, cfg0, calibrate: false)
      flat.set_c(dm0.mu, dm0.sigma)
      meths = cfg.methods.values
      [Option.new(method: meths.first, kind: :fixed, param: 4),
       Option.new(method: meths.last, kind: :risk, param: 1e-4)].each do |opt|
        lc = Validation.lifecycle(cfg0, flat, eng.grid, opt, sims: q ? 4000 : 20_000, plan_samples: q ? 600 : 2000)
        @out.puts "   #{lc[:option].ljust(30)} analytic #{Report.money(lc[:analytic])}  simulated " \
                  "#{Report.money(lc[:simulated])} ± #{Report.money(lc[:se])}  (z = #{format('%.2f', lc[:z])})"
      end
      @out.puts

      ks = Validation.knapsack(trials: q ? 100 : 400)
      @out.puts "6. Budget allocation: dynamic programme vs exhaustive search: #{ks[:agree]}/#{ks[:trials]} identical optima"
    end

    def cmd_bench(eng, _opts)
      cfg = eng.cfg
      rows = []
      t = ->(label, &blk) do
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        r = blk.call
        rows << [label, format('%.3f s', Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0)]
        r
      end
      col = eng.record.columns.values.first
      t.call("rainflow #{col.size} samples") { Rainflow.count(Rainflow.turning_points(col, 2.0)) }
      t.call('crack table (700 Simpson steps)') { Crack.new(20, 10) }
      dm = eng.dms.first
      t.call('Pf at 63 years, 2000 samples') { Reliability.pf_conditional(dm, (eng.now..cfg.life).to_a, samples: 2000) }
      t.call('crude MC, 100k samples') { Reliability.pf_crude(dm, 80, samples: 100_000) }
      t.call('subset simulation, 1000/level') { Reliability.pf_subset(dm, 80) }
      post = t.call("SMC, #{eng.dms.size} details, #{cfg.model['particles']} particles") { eng.posterior }
      pls = eng.planners(post)
      opts = Plan.options(cfg.methods)
      t.call("plan one detail, #{opts.size} policies, #{cfg.model['samples']} samples") { opts.each { |o| pls[0].evaluate(o) } }
      menus = Array.new(12) { Array.new(19) { [rand * 1e5, rand * 3] } }
      t.call('knapsack, 12 details x 19 options') { Allocate.solve(menus, 10.0) }
      @out.puts "SPANRECKON · benchmark (ruby #{RUBY_VERSION})\n\n"
      @out.puts Report.table(%w[stage time], rows)
    end
  end
end
