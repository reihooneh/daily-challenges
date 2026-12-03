# frozen_string_literal: true

# Ladlewise: plans the loyly in a sauna from the physics of the room and the bather.
module Ladlewise
  VERSION = '1.0.0'
end

require_relative 'ladlewise/psychro'
require_relative 'ladlewise/config'
require_relative 'ladlewise/linalg'
require_relative 'ladlewise/integrators'
require_relative 'ladlewise/model'
require_relative 'ladlewise/session'
require_relative 'ladlewise/cmaes'
require_relative 'ladlewise/planner'
require_relative 'ladlewise/sensitivity'
require_relative 'ladlewise/render'
require_relative 'ladlewise/bench'
require_relative 'ladlewise/cli'
