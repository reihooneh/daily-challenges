# frozen_string_literal: true

require_relative 'spanreckon/stats'
require_relative 'spanreckon/config'
require_relative 'spanreckon/record'
require_relative 'spanreckon/fatigue'
require_relative 'spanreckon/reliability'
require_relative 'spanreckon/inference'
require_relative 'spanreckon/planner'
require_relative 'spanreckon/synth'
require_relative 'spanreckon/engine'
require_relative 'spanreckon/report'
require_relative 'spanreckon/html'
require_relative 'spanreckon/validation'
require_relative 'spanreckon/cli'

# Spanreckon: risk-based fatigue inspection planning for welded steel bridges.
module Spanreckon
  VERSION = '1.0.0'
end
