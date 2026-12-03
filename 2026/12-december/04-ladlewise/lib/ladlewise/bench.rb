# frozen_string_literal: true

require_relative 'session'
require_relative 'planner'
require_relative 'render'
require_relative 'sensitivity'

module Ladlewise
  # Small, reproducible benchmark: each fast method against its reference.
  module Bench
    module_function

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def timed
      t = clock
      v = yield
      [v, clock - t]
    end

    def ishigami(u, a: 7.0, b: 0.1)
      x = u.map { |v| -Math::PI + 2 * Math::PI * v }
      Math.sin(x[0]) + a * (Math.sin(x[1])**2) + b * (x[2]**4) * Math.sin(x[0])
    end

    STIFF_ROOM = <<~INI
      [room]
      volume_m3 = 1.5
      wall_area_m2 = 8
      panel_kg = 30
      ach = 6
      [heater]
      power_kw = 2.5
      stones_kg = 10
      evap_s = 1
      [bather]
      bench_m = 0.6
      [session]
      ladles = 2:60, 5:60, 8:80
    INI

    ISHIGAMI_FIRST = [0.3139, 0.4424, 0.0].freeze
    ISHIGAMI_TOTAL = [0.5576, 0.4424, 0.2437].freeze

    def solver_row(cfg, ladles, solver, rtol)
      s = Session.new(cfg, stepper: solver, rtol: rtol)
      r, secs = timed { s.run(ladles, pre: s.preheat) }
      pre = r.preheat_state.stats
      [r, secs, "#{pre[:steps]}+#{r.stats[:steps]}", "#{pre[:evals]}+#{r.stats[:evals]}"]
    end

    def run(cfg, io)
      ladles = cfg['session']['ladles']
      io.puts '1. Both solvers against a tight reference (preheat + session)'
      ref, = solver_row(cfg, ladles, 'dopri5', 1e-9)
      rows = [['TR-BDF2', 'trbdf2', 1e-3], ['TR-BDF2', 'trbdf2', 1e-4], ['TR-BDF2', 'trbdf2', 1e-6],
              ['Dormand-Prince', 'dopri5', 1e-4], ['Dormand-Prince', 'dopri5', 1e-6]]
      io.puts format('   %-15s %6s %9s %12s %8s %13s %13s %11s', 'solver', 'rtol', 'steps', 'rhs evals', 'seconds',
                     'end core err', 'peak felt err', 'energy err')
      rows.each do |label, key, rtol|
        r, secs, steps, evals = solver_row(cfg, ladles, key, rtol)
        dc = (r.metrics[:end_core] - ref.metrics[:end_core]).abs
        df = (r.metrics[:peak_felt] - ref.metrics[:peak_felt]).abs
        io.puts format('   %-15s %6.0e %9s %12s %8.3f %11.1e K %9.1e W/m2 %11.1e', label, rtol, steps, evals, secs,
                       dc, df, r.metrics[:balance_error])
      end
      io.puts '   (steps and evals are preheat+session; reference: Dormand-Prince at rtol 1e-9;'
      io.puts '    errors are at the end of the session)'
      io.puts

      io.puts '   A stiff room (1.5 m3 barrel, steam flashes off in 1 s) at loose and normal tolerance:'
      stiff = Config.parse(STIFF_ROOM)
      sref, = solver_row(stiff, stiff['session']['ladles'], 'dopri5', 1e-9)
      [['TR-BDF2', 'trbdf2', 1e-3], ['Dormand-Prince', 'dopri5', 1e-3], ['TR-BDF2', 'trbdf2', 1e-4],
       ['Dormand-Prince', 'dopri5', 1e-4]].each do |label, key, rtol|
        r, secs, steps, evals = solver_row(stiff, stiff['session']['ladles'], key, rtol)
        dc = (r.metrics[:end_core] - sref.metrics[:end_core]).abs
        io.puts format('   %-15s %6.0e %9s %12s %8.3f %11.1e K', label, rtol, steps, evals, secs, dc)
      end
      io.puts

      io.puts '2. CMA-ES against an exhaustive 12 x 12 grid (one ladle)'
      short = cfg.with(%w[session duration_min] => [cfg['session']['duration_min'], 8.0].min, %w[session ladles] => [])
      pl = Planner.new(short, seed: 3)
      (gf, glad), gsec = timed { pl.brute_single }
      plan, csec = timed { pl.optimise(count: 1, max_evals: 60, start: [[2.0, 150.0]]) }
      io.puts format('   grid search : objective %.5f with %s, 144 runs, %.2f s', gf, fmt_ladles(glad), gsec)
      io.puts format('   CMA-ES      : objective %.5f with %s, %d runs, %.2f s', plan.objective, fmt_ladles(plan.ladles), plan.evals, csec)
      io.puts

      io.puts "3. Sobol' estimator against the Ishigami function's exact indices"
      [256, 1024, 4096].each do |n|
        res, secs = timed { Sensitivity.sobol(3, n, seed: 5, boot: 50) { |u| ishigami(u) } }
        e1 = res[:first].zip(ISHIGAMI_FIRST).map { |a, b| (a - b).abs }.max
        et = res[:total].zip(ISHIGAMI_TOTAL).map { |a, b| (a - b).abs }.max
        io.puts format('   N = %4d (%5d evals): max error first-order %.3f, total %.3f  (%.2f s)', n, res[:evals], e1, et, secs)
      end
    end

    def fmt_ladles(ladles)
      return 'no water' if ladles.empty?

      ladles.map { |m, ml| "#{ml.round} ml at #{Render.clock(m * 60)}" }.join(', ')
    end
  end
end
