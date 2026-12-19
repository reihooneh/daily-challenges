# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require_relative '../lib/spanreckon'

module TestHelper
  EXAMPLES = File.expand_path('../examples', __dir__)
  DIR = Dir.mktmpdir('spanreckon-test')
  File.write(File.join(DIR, 'strain.csv'), Spanreckon::Synth.record(minutes: 10, rate_per_hour: 60, seed: 3))
  Minitest.after_run { FileUtils.remove_entry(DIR) if File.directory?(DIR) }

  SMALL = <<~INI
    [bridge]
    name = Test span
    age_years = 30
    design_life_years = 70
    record_service_year = 29
    traffic_growth = 0.01
    traffic_growth_sd = 0.005
    budget_hours = 3

    [record]
    file = strain.csv
    annual_factor = 0.7

    [model]
    nodes = 61
    samples = 60
    particles = 120

    [detail hot]
    gauge = g1
    category = 56
    thickness_mm = 20
    critical_depth_mm = 10
    inspections = 22:visual:none, 27:mt:none

    [detail found]
    gauge = g2
    scf = 1.3
    category = 71
    thickness_mm = 12
    critical_depth_mm = 6
    inspections = 28:ut:1.0
  INI

  def small_cfg(text = SMALL)
    Spanreckon::Config.parse(text, DIR)
  end

  def small_engine(text = SMALL)
    Spanreckon::Engine.new(small_cfg(text))
  end

  # Deterministic special case: fixed flaw, no stress or geometry scatter, no
  # traffic uncertainty, so only ln C is random and Pf(t) = 1 - Phi(u*) exactly.
  def exact_text
    SMALL.sub("traffic_growth_sd = 0.005\n", "traffic_growth_sd = 0\n")
         .sub("critical_depth_mm = 10\n", "critical_depth_mm = 10\na0_fixed = yes\nb_cov = 0\ny_cov = 0\n")
  end
end
