# frozen_string_literal: true

require_relative 'model'
require_relative 'integrators'

module Ladlewise
  # Runs a whole evening: the heater warming the room under its thermostat,
  # then the bather on the bench with ladles of water at chosen minutes.
  # Returns a trace of the session plus summary metrics.
  class Session
    Event = Struct.new(:t, :kind, :detail)
    Result = Struct.new(:trace, :events, :metrics, :ready_s, :preheat_state, :stats, keyword_init: true)
    Preheat = Struct.new(:t, :y, :heater, :ready_s, :events, :stats)

    PREHEAT_H_MAX = 600.0 # s; the empty room changes slowly
    SESSION_H_MAX = 15.0  # s; keeps the recorded trace detailed
    STEPPERS = { 'trbdf2' => TRBDF2, 'dopri5' => DOPRI5 }.freeze

    # 'auto' starts explicit and switches to TR-BDF2 when the explicit solver
    # needs more than STIFF_STEPS steps for one stretch: the signature of
    # stiffness (stability, not accuracy, is choosing the step).
    STIFF_STEPS = 4000

    def initialize(cfg, stepper: 'auto', rtol: 1e-4, deadline: nil)
      @cfg = cfg
      @model = Model.new(cfg)
      raise ArgumentError, "unknown solver #{stepper}" unless stepper == 'auto' || STEPPERS.key?(stepper)

      @auto = stepper == 'auto'
      @stepper_name = @auto ? 'dopri5' : stepper
      @rtol = rtol
      @deadline = deadline
    end

    attr_reader :model

    def new_driver(h_max)
      klass = STEPPERS.fetch(@stepper_name)
      # Absolute tolerances are set for rtol = 1e-4 and scale with it.
      atol = Model::ATOL.map { |a| a * @rtol / 1e-4 }
      limit = @auto && @stepper_name == 'dopri5' ? STIFF_STEPS : 200_000
      Driver.new(klass.new, atol: atol, rtol: @rtol, h_max: h_max, max_steps: limit, skip_error: Model::SKIP_ERROR)
    end

    attr_reader :stepper_name

    # Heat the empty room up to the moment the bather walks in.
    def preheat
      with_fallback { preheat_once }
    end

    def run(ladles, pre: nil, record_every: 10.0)
      pre ||= preheat
      with_fallback { run_once(ladles, pre, record_every) }
    end

    private

    def with_fallback
      yield
    rescue SolverError => e
      raise unless @auto && @stepper_name == 'dopri5' && e.message.start_with?('more than')

      @stepper_name = 'trbdf2'
      yield
    end

    def preheat_once
      t_enter = @cfg['session']['preheat_min'] * 60.0
      y = @model.initial_state
      events = []
      heater = true
      driver = new_driver(PREHEAT_H_MAX)
      t, y, heater = thermostat_run(driver, 0.0, y, t_enter, heater, false, events, nil)
      # Ready = the thermostat's first cut-out, located by event bisection.
      ready = events.find { |e| e.kind == :heater_off }&.t
      Preheat.new(t, y, heater, ready, events, { steps: driver.steps, rejects: driver.rejects, evals: driver.evals })
    end

    # ladles: [[minute, ml], ...] relative to entering the room.
    def run_once(ladles, pre, record_every)
      dur = @cfg['session']['duration_min'] * 60.0
      t0 = pre.t
      y = pre.y.dup
      heater = pre.heater
      events = pre.events.dup
      events << Event.new(t0, :enter, 'bather sits down')
      trace = []
      driver = new_driver(SESSION_H_MAX)
      rec = lambda do |t, yy|
        trace << [t - t0, yy.dup, heater]
      end
      rec.call(t0, y)
      points = ladles.map { |m, ml| [m * 60.0, ml] }.select { |s, _| s <= dur }.sort_by(&:first)
      t = t0
      points.each do |s, ml|
        t, y, heater = thermostat_run(driver, t, y, t0 + s, heater, true, events, rec)
        y = y.dup
        y[Model::MW] += ml / 1000.0
        y[Model::EIN] += @model.ladle_energy(ml / 1000.0)
        events << Event.new(t, :ladle, "#{ml.round} ml on the stones")
        rec.call(t, y)
      end
      _, y, = thermostat_run(driver, t, y, t0 + dur, heater, true, events, rec)
      events << Event.new(t0 + dur, :leave, 'bather leaves')
      metrics = summarise(trace, y, pre)
      Result.new(trace: resample(trace, record_every), events: events, metrics: metrics,
                 ready_s: pre.ready_s, preheat_state: pre,
                 stats: { steps: driver.steps, rejects: driver.rejects, evals: driver.evals, solver: @stepper_name })
    end

    def thermostat_run(driver, t, y, t_end, heater, bather, events, on_step)
      set = @model.setpoint
      half = @model.hysteresis / 2.0
      loop do
        check_deadline!
        mode = Model::Mode.new(heater, bather)
        rhs = ->(tt, yy) { @model.rhs(tt, yy, mode) }
        level = heater ? set + half : set - half
        event = ->(_tt, yy) { yy[Model::TSENS] - level }
        t, y, hit = driver.advance(rhs, t, y, t_end, event: event, on_step: on_step)
        return [t, y, heater] unless hit

        heater = !heater
        events << Event.new(t, heater ? :heater_on : :heater_off, heater ? 'heater on' : 'heater off')
      end
    end

    def check_deadline!
      return unless @deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) > @deadline

      raise SolverError, 'time budget exceeded'
    end

    def summarise(trace, y_end, pre)
      lo = @cfg['plan']['felt_lo']
      hi = @cfg['plan']['felt_hi']
      obs = trace.map { |s, yy, _| [s, @model.observe(yy)] }
      in_band = 0.0
      deficit = 0.0
      excess = 0.0
      cond = 0.0
      obs.each_cons(2) do |(s0, a), (s1, b)|
        dt = s1 - s0
        f = 0.5 * (a[:felt] + b[:felt])
        in_band += dt if f.between?(lo, hi)
        deficit += dt * [lo - f, 0.0].max / lo
        excess += dt * [f - hi, 0.0].max / hi
        cond += dt if a[:condensing] && b[:condensing]
      end
      dur = [trace.last[0], 1e-9].max
      {
        duration_s: dur,
        peak_core: obs.map { |_, o| o[:core] }.max,
        end_core: y_end[Model::TCR],
        peak_skin: obs.map { |_, o| o[:skin] }.max,
        peak_surface: obs.map { |_, o| o[:surface] }.max,
        peak_felt: obs.map { |_, o| o[:felt] }.max,
        mean_felt: mean_felt(obs),
        peak_bench: obs.map { |_, o| o[:bench] }.max,
        peak_rh: obs.map { |_, o| o[:rh] }.max,
        peak_dew: obs.map { |_, o| o[:dew] }.max,
        in_band_s: in_band,
        deficit: deficit / dur,
        excess: excess / dur,
        condensing_s: cond,
        burn_omega: y_end[Model::OMEGA],
        sweat_l: y_end[Model::SWEAT],
        heater_kwh: y_end[Model::EIN] / 3.6e6,
        bather_heat_kj: (y_end[Model::EBATH] - pre.y[Model::EBATH]) / 1000.0,
        water_ml: (y_end[Model::MW] - pre.y[Model::MW]) * 1000.0, # unboiled water left
        balance_error: balance_error(pre.y, y_end)
      }
    end

    def mean_felt(obs)
      tot = 0.0
      obs.each_cons(2) { |(s0, a), (s1, b)| tot += (s1 - s0) * 0.5 * (a[:felt] + b[:felt]) }
      tot / [obs.last[0], 1e-9].max
    end

    # Energy books: stored + lost + given to bather - supplied must not move.
    def balance_error(y0, y1)
      inv = lambda do |y|
        @model.stored_energy(y) + y[Model::EOUT] + y[Model::EBATH] - y[Model::EIN]
      end
      (inv.call(y1) - inv.call(y0)).abs / [y1[Model::EIN] - y0[Model::EIN], 1.0].max
    end

    def resample(trace, every)
      return trace if trace.length < 2

      out = []
      j = 0
      s = 0.0
      last = trace.last[0]
      while s <= last + 1e-9
        j += 1 while j < trace.length - 2 && trace[j + 1][0] < s
        a = trace[j]
        b = trace[j + 1]
        f = b[0] > a[0] ? ((s - a[0]) / (b[0] - a[0])).clamp(0.0, 1.0) : 0.0
        y = Array.new(a[1].length) { |i| a[1][i] + f * (b[1][i] - a[1][i]) }
        out << [s, y, f < 0.5 ? a[2] : b[2]]
        s += every
      end
      out
    end
  end
end
