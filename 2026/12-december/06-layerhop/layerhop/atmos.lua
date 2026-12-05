-- The air around the balloon: the ICAO standard atmosphere's troposphere, shifted to the day's
-- surface temperature and pressure (QNH). Heights are metres above the launch field.
local M = {}

M.G = 9.80665       -- m/s2
M.R = 287.053       -- J/(kg K), dry air
M.CP = 1005.0       -- J/(kg K)
M.LAPSE = 0.0065    -- K/m, ICAO standard lapse rate
local EXP = M.G / (M.R * M.LAPSE)  -- 5.2559

local Atm = {}
Atm.__index = Atm

-- ground: launch elevation (m above sea level); surface_c: air temperature at launch (C);
-- qnh: sea-level pressure setting (hPa).
function M.new(ground, surface_c, qnh)
  local t0 = 288.15
  local p_sl = (qnh or 1013.25) * 100
  -- Standard-atmosphere pressure at the field's elevation for this QNH.
  local p_ground = p_sl * (1 - M.LAPSE * ground / t0) ^ EXP
  return setmetatable({ ground = ground, t_ground = surface_c + 273.15, p_ground = p_ground }, Atm)
end

function Atm:T(z)
  return self.t_ground - M.LAPSE * z
end

function Atm:p(z)
  return self.p_ground * (self:T(z) / self.t_ground) ^ EXP
end

function Atm:rho(z)
  return self:p(z) / (M.R * self:T(z))
end

-- All three at once (the inner loop of the simulator calls this a lot).
function Atm:state(z)
  local T = self.t_ground - M.LAPSE * z
  local p = self.p_ground * (T / self.t_ground) ^ EXP
  return T, p, p / (M.R * T)
end

return M
