# frozen_string_literal: true

module Spanreckon
  # Wires the pieces together for one bridge: record -> spectra -> crack models ->
  # posterior -> plan.
  class Engine
    attr_reader :cfg, :record, :spectra, :dms, :grid

    def initialize(cfg, record: nil)
      @cfg = cfg
      @record = record || Record.load(cfg.record_path)
      missing = cfg.details.map(&:gauge).uniq - @record.gauge_names
      raise ConfigError, "detail gauge '#{missing.first}' is not a column of the record" unless missing.empty?

      @spectra = cfg.details.map { |d| Spectrum.from_record(@record, d.gauge, d.scf, cfg) }
      @dms = cfg.details.each_with_index.map { |d, i| DetailModel.new(d, @spectra[i], cfg) }
      @grid = Grid.new(cfg.model['nodes'])
    end

    def now
      @cfg.age
    end

    def posterior(particles: nil, steps: 5)
      @posterior ||= SMC.new(@dms, @grid, now, particles: particles || @cfg.model['particles'], steps: steps,
                                               seed: @cfg.model['seed']).run
    end

    def prior_samples(d, count = nil)
      Summary.prior_samples(@dms[d], @grid, count || @cfg.model['samples'], @cfg.model['seed'] + 31 * d,
                            rare_year: @cfg.life)
    end

    # Prior (no inspections, but still standing now) and posterior summaries per detail.
    def summaries(post, ahead: 10)
      @dms.each_with_index.map do |dm, d|
        pri = Summary.detail(dm, @grid, prior_samples(d, [@cfg.model['particles'], 1000].max), now, ahead,
                             @cfg.model['seed'] + d)
        smp = history_samples(d, post, [@cfg.model['particles'], 1000].max)
        pos = Summary.detail(dm, @grid, smp, now, ahead, @cfg.model['seed'] + 100 + d)
        { prior: pri, post: pos }
      end
    end

    # A copy of the detail as if renewed now (after a repair or replacement).
    def renewed(dm)
      d = dm.detail.dup
      d.installed_year = now
      d.inspections = []
      fresh = DetailModel.new(d, dm.spectrum, @cfg, calibrate: false)
      fresh.set_c(dm.mu, dm.sigma)
      fresh
    end

    # Samples of a detail's state given its history: importance-reweighted prior
    # draws when the history is weakly informative (they reach rare tails), SMC
    # particles when it is strong (importance weights would collapse).
    def history_samples(d, post, n = @cfg.model['samples'])
      dm = @dms[d]
      smp, ess = Summary.history_samples(dm, @grid, n, @cfg.model['seed'] + 11 * d, now, rare_year: @cfg.life)
      @sampler ||= {}
      if ess >= 0.3 * n
        @sampler[d] = format('weighted prior draws (ESS %d of %d)', ess.round, n)
        smp
      else
        @sampler[d] = format('SMC particles (prior ESS only %d of %d)', ess.round, n)
        Summary.planner_samples(dm, @grid, post, d, n, now)
      end
    end

    def sampler_note(d)
      (@sampler || {})[d]
    end

    def planners(post)
      @dms.each_with_index.map do |dm, d|
        samples = history_samples(d, post)
        fresh = renewed(dm)
        fresh_samples = Summary.prior_samples(fresh, @grid, @cfg.model['samples'], @cfg.model['seed'] + 7 * d + 3,
                                               rare_year: @cfg.life)
        DetailPlanner.new(dm, fresh, @grid, samples, fresh_samples,
                          now: now, life: @cfg.life, costs: @cfg.costs, rate: @cfg.bridge['discount_rate'])
      end
    end

    def plan(post)
      Plan.new(planners(post), @cfg.methods, @cfg.bridge['budget_hours'], @cfg.bridge['target_annual_pf'])
    end
  end
end
