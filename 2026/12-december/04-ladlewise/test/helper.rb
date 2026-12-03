# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require_relative '../lib/ladlewise'

module TestHelper
  EXAMPLES = File.expand_path('../examples', __dir__)

  # A quick session for tests: short preheat and stay, same physics.
  def quick_cfg(extra = '')
    Ladlewise::Config.parse(<<~INI + extra)
      [session]
      preheat_min = 40
      duration_min = 6
      ladles = 1:150, 4:150
    INI
  end
end
