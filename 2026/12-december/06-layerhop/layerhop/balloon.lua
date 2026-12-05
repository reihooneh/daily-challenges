-- A hot-air balloon as a thermodynamic machine: a fixed-volume envelope open at the mouth, heated
-- by a propane burner and cooled through its fabric, floating in the standard atmosphere.
--
-- State: height z, vertical speed w, envelope air temperature Ti, position x/y and fuel. The
-- equations are a lumped model in the spirit of Carlson & Horn (1983, J. Aircraft 20(6)): one
-- well-mixed gas volume, buoyancy, quadratic drag with added mass, and a single heat balance:
--
--   lift    F  = (rho_air - rho_in) V g - M g - 1/2 rho_air Cd A w|w|
--   motion  (M + m_in + Ca rho_air V) dw/dt = F                   (Ca = 1/2, added mass)
--   heat    m_in cp dTi/dt = eta P duty - U S (Ti - Ta)          (open envelope, constant p)
--             + m_in cp * Ti (R/cp) (dp/dt)/p                    (adiabatic change on climb)
--             - vent: parachute valve dumps hot air
--
-- A pilot model (an altitude-hold controller) turns a plan of target heights into burner duty
-- and venting, the way a pilot pulses the blast valve.
local atmos = require("layerhop.atmos")

local M = {}
local G, R, CP = atmos.G, atmos.R, atmos.CP
M.LHV = 46.35e6         -- J/kg, propane lower heating value
M.CA = 0.5              -- added-mass coefficient of a sphere
M.VENT_RATE = 1 / 30    -- 1/s, temperature relaxation with the parachute fully open

function M.new(spec, atm)
  local r = (3 * spec.volume / (4 * math.pi)) ^ (1 / 3)
  return {
    spec = spec, atm = atm,
    V = spec.volume, r = r,
    area = math.pi * r * r,                 -- frontal area for drag
    surface = 4 * math.pi * r * r * 1.1,    -- teardrop envelope ~10% more fabric than a sphere
    dry = spec.envelope + spec.basket + spec.crew,
    P = spec.burner, eta = spec.efficiency, U = spec.loss,
    tmax = spec.tmax + 273.15, cd = spec.drag,
    climb = spec.climb, sink = spec.sink,
  }
end

-- Envelope temperature (K) for steady motion at vertical speed w (0 = level flight).
function M.eq_temp(b, z, fuel, w)
  local _, p, rho = b.atm:state(z)
  w = w or 0
  local rho_in = rho - (b.dry + fuel) / b.V - 0.5 * rho * b.cd * b.area * w * math.abs(w) / (G * b.V)
  if rho_in <= 0 then return math.huge end
  return p / (R * rho_in)
end

-- Highest level-flight height (m above launch) the envelope temperature limit allows.
function M.ceiling(b, fuel)
  if M.eq_temp(b, 0, fuel) >= b.tmax then return 0 end
  local lo, hi = 0, 8000
  if M.eq_temp(b, hi, fuel) < b.tmax then return hi end
  for _ = 1, 60 do
    local mid = 0.5 * (lo + hi)
    if M.eq_temp(b, mid, fuel) < b.tmax then lo = mid else hi = mid end
  end
  return lo
end

-- Steady burner needed to hold level at height z.
function M.hover(b, z, fuel)
  local ta = b.atm:T(z)
  local ti = M.eq_temp(b, z, fuel)
  local q = b.U * b.surface * (ti - ta)
  local duty = q / (b.eta * b.P)
  local kgph = q / b.eta / M.LHV * 3600
  return { ti = ti, ta = ta, power = q / b.eta, duty = duty, kgph = kgph,
           endurance = (kgph > 0) and (fuel / kgph * 60) or math.huge }
end

-- Right-hand side. s = {z, w, ti, x, y, fuel}; u_wind/v_wind already looked up.
local function rhs(b, s, duty, vent, uw, vw, pinned)
  local z, w, ti, fuel = s[1], s[2], s[3], s[6]
  local ta, p, rho = b.atm:state(z)
  local rho_in = p / (R * ti)
  local m_in = rho_in * b.V
  local mass = b.dry + fuel
  local dz, dw = w, 0
  if pinned then
    dz, w = 0, 0
  else
    local F = (rho - rho_in) * b.V * G - mass * G - 0.5 * rho * b.cd * b.area * w * math.abs(w)
    dw = F / (mass + m_in + M.CA * rho * b.V)
    if z <= 0 and w <= 0 and dw < 0 then dw, dz = 0, 0 end
  end
  local dpdt = -rho * G * w
  local burn = (fuel > 0) and duty or 0
  local dti = (b.eta * b.P * burn - b.U * b.surface * (ti - ta)) / (m_in * CP)
            - vent * M.VENT_RATE * (ti - ta)
            + ti * (R / CP) * dpdt / p
  local airborne = (z > 0.5) and 1 or 0
  return { dz, dw, dti, uw * airborne, vw * airborne, -burn * b.P / M.LHV }
end
M.rhs = rhs

-- One classic Runge-Kutta 4 step with duty/vent and wind held over the step.
local function rk4(b, s, dt, duty, vent, field, tmin, pinned)
  local function f(st, tm)
    local uw, vw = 0, 0
    if field then uw, vw = field:at(math.max(st[1], 0), tm) end
    return rhs(b, st, duty, vent, uw, vw, pinned)
  end
  local function add(a, k, h)
    local o = {}
    for i = 1, 6 do o[i] = a[i] + h * k[i] end
    return o
  end
  local k1 = f(s, tmin)
  local k2 = f(add(s, k1, dt / 2), tmin + dt / 120)
  local k3 = f(add(s, k2, dt / 2), tmin + dt / 120)
  local k4 = f(add(s, k3, dt), tmin + dt / 60)
  local o = {}
  for i = 1, 6 do o[i] = s[i] + dt / 6 * (k1[i] + 2 * k2[i] + 2 * k3[i] + k4[i]) end
  if o[6] < 0 then o[6] = 0 end
  return o
end
M.rk4 = rk4

-- Burner-off cooling at a fixed height, for checking the integrator: with m_in = pV/(R Ti) the
-- heat equation is dT/dt = -k T (T - Ta), k = U S R / (p V cp), solved exactly by
-- T(t) = Ta / (1 - c e^(-k Ta t)), c = (T0 - Ta) / T0.
function M.cool_exact(b, z, t0, seconds)
  local ta, p = b.atm:state(z)
  local k = b.U * b.surface * R / (p * b.V * CP)
  local c = (t0 - ta) / t0
  return ta / (1 - c * math.exp(-k * ta * seconds))
end

function M.cool_numeric(b, z, t0, seconds, dt)
  local s = { z, 0, t0, 0, 0, 10 }
  local n = math.floor(seconds / dt + 0.5)
  for i = 1, n do s = rk4(b, s, dt, 0, 0, nil, (i - 1) * dt / 60, true) end
  return s[3]
end

-- The pilot: pick burner duty and vent to follow the height set-point h_set.
local function pilot(b, s, h_set, max_sink)
  local z, w, ti, fuel = s[1], s[2], s[3], s[6]
  local ta, p, rho = b.atm:state(z)
  local w_cmd = (h_set - z) / 40
  if w_cmd > b.climb then w_cmd = b.climb end
  if w_cmd < -max_sink then w_cmd = -max_sink end
  local ti_cmd = M.eq_temp(b, z, fuel, w_cmd) + 6 * (w_cmd - w)
  if ti_cmd > b.tmax then ti_cmd = b.tmax end
  local m_in = p * b.V / (R * ti)
  local adiabatic = ti * (R / CP) * (-rho * G * w) / p
  local q = m_in * CP * ((ti_cmd - ti) / 25 - adiabatic) + b.U * b.surface * (ti - ta)
  local duty = q / (b.eta * b.P)
  if duty < 0 then duty = 0 elseif duty > 1 then duty = 1 end
  if ti >= b.tmax then duty = 0 end
  local vent = 0
  if ti - ti_cmd > 1 and q < 0 then
    vent = (ti - ti_cmd - 1) / 8
    if vent > 1 then vent = 1 end
  end
  return duty, vent
end
M.pilot = pilot

-- Height set-point (m) at minute t of a plan {{t=, alt=}, ...} sorted by t.
function M.setpoint(plan, t)
  local h = plan[1].alt
  for i = 2, #plan do
    if plan[i].t <= t then h = plan[i].alt else break end
  end
  return h
end

-- Fly a plan through a wind field with the full model. opts.duration (min), opts.dt (s).
-- Returns track samples, the landing point and a summary.
function M.fly(b, field, plan, opts)
  local dt = opts.dt or 1
  local dur = opts.duration * 60
  local fuel0 = b.spec.fuel
  local s = { 0, 0, M.eq_temp(b, 0, fuel0) - 1.5, 0, 0, fuel0 }
  local t = 0
  local track = {}
  local warn = {}
  local max_ti, burn_time = s[3], 0
  local landed_at = nil
  local record_every = opts.record or 10
  local airborne_once = false
  local limit = dur + 40 * 60
  while t < limit do
    local tmin = t / 60
    local landing = t >= dur
    local h_set = landing and -60 or M.setpoint(plan, tmin)
    local duty, vent = pilot(b, s, h_set, landing and math.min(b.sink, 1.5) or b.sink)
    if (t % record_every) < dt * 0.5 then
      track[#track + 1] = { t = tmin, x = s[4], y = s[5], z = s[1], w = s[2], ti = s[3],
                            duty = duty, vent = vent, fuel = s[6], set = h_set }
    end
    s = rk4(b, s, dt, duty, vent, field, tmin, false)
    if s[1] <= 0 then
      s[1] = 0
      if s[2] < 0 then s[2] = 0 end
    end
    if s[1] > 2 then airborne_once = true end
    burn_time = burn_time + duty * dt
    if s[3] > max_ti then max_ti = s[3] end
    if s[3] > b.tmax + 0.5 then warn.overtemp = true end
    if s[6] <= 0 then warn.fuel = true end
    t = t + dt
    if landing and airborne_once and s[1] <= 0 then
      landed_at = t / 60
      break
    end
  end
  if not landed_at then warn.no_landing = true end
  track[#track + 1] = { t = t / 60, x = s[4], y = s[5], z = s[1], w = s[2], ti = s[3],
                        duty = 0, vent = 0, fuel = s[6], set = 0 }
  return {
    track = track, x = s[4], y = s[5], landed = landed_at or t / 60,
    fuel_used = fuel0 - s[6], fuel_left = s[6], max_ti = max_ti,
    burn_seconds = burn_time, warn = warn,
  }
end

return M
