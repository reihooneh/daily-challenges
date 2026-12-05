-- Steering a balloon you cannot steer: choose which wind layer to sit in, and when.
--
-- A plan is a list of target heights, one per segment of the flight. The planner uses a fast
-- surrogate of the balloon (height relaxes toward the set-point at the pilot model's rate limits)
-- so it can try thousands of plans, then the full thermal model re-flies the winner.
--
-- Optimiser: Model Predictive Path Integral control (Williams, Aldrich & Theodorou 2017,
-- "Information-theoretic MPC"): sample noisy plans around the current one, weight each by
-- exp(-cost / lambda), and move to the weighted mean. Box limits are enforced by projecting every
-- sample before it is scored. A brute-force grid over 1-3 segments is the reference it is tested
-- against. The reachable set is sampled with random plans and wrapped in a convex hull
-- (Andrew's monotone chain).
local M = {}

M.FAST_DT = 10   -- seconds per surrogate step
M.TAU = 40       -- seconds; matches the pilot model's height-error gain

-- Build a planning problem from a parsed flight, a balloon and a wind field.
function M.problem(flight, b, field, ceiling_eff)
  local K = math.max(1, math.floor(flight.duration / flight.segment + 0.5))
  return {
    flight = flight, b = b, field = field, K = K, seg = flight.duration / K,
    duration = flight.duration, floor = flight.floor,
    ceiling = math.max(flight.floor + 10, math.min(flight.ceiling, ceiling_eff or flight.ceiling)),
    target = flight.target, mode = flight.mode, avoid = flight.avoid,
    fuel_weight = flight.fuel_weight,
    climb = b.climb, sink = b.sink,
  }
end

function M.to_plan(prob, alts)
  local plan = {}
  for k = 1, #alts do plan[k] = { t = (k - 1) * prob.seg, alt = alts[k] } end
  return plan
end

-- Fast surrogate flight. alts: one height per segment. Returns final x, y, the closest approach
-- to the target during the task window, metres climbed, and optionally the track.
-- With opts.weights it also returns, for the exact-variance check, the grid weights that map the
-- wind field linearly onto the landing point.
function M.fast(prob, field, alts, opts)
  local dt = M.FAST_DT
  local K, seg = #alts, prob.seg
  local dur = prob.duration * 60
  local tx, ty = prob.target.x, prob.target.y
  local climb, sink = prob.climb, prob.sink
  local x, y, z, t = 0.0, 0.0, 0.0, 0.0
  local closest = math.huge
  local climbed = 0.0
  local track = opts and opts.track and {} or nil
  local wts = opts and opts.weights and {} or nil
  local airborne = false
  local limit = dur + 40 * 60
  while t < limit do
    local tmin = t / 60
    local set, maxs
    if t < dur then
      local k = math.floor(tmin / seg) + 1
      if k > K then k = K end
      set, maxs = alts[k], sink
    else
      set, maxs = -60, math.min(sink, 1.5)
    end
    if z > 0.5 then
      local u, v = field:at(z, tmin)
      x, y = x + u * dt, y + v * dt
      if wts then
        local idx, w = field:weights(z, tmin)
        for q = 1, 4 do wts[idx[q]] = (wts[idx[q]] or 0) + w[q] * dt end
      end
      if t < dur then
        local d = math.sqrt((x - tx) ^ 2 + (y - ty) ^ 2)
        if d < closest then closest = d end
      end
    end
    if track and (t % 60) < dt * 0.5 then track[#track + 1] = { t = tmin, x = x, y = y, z = z, set = set } end
    local rate = (set - z) / M.TAU
    if rate > climb then rate = climb elseif rate < -maxs then rate = -maxs end
    local dz = rate * dt
    if dz > 0 then climbed = climbed + dz end
    z = z + dz
    if z > 2 then airborne = true end
    t = t + dt
    if z <= 0 then
      z = 0
      if t >= dur and airborne then break end
    end
  end
  if track then track[#track + 1] = { t = t / 60, x = x, y = y, z = 0, set = 0 } end
  return { x = x, y = y, closest = closest, climbed = climbed, track = track, weights = wts, landed = t / 60 }
end

-- Cost of a flight result: miss distance, a fuel term and a penalty for landing in an avoid zone.
function M.cost(prob, r)
  local miss
  if prob.mode == "closest" then
    miss = r.closest
  else
    miss = math.sqrt((r.x - prob.target.x) ^ 2 + (r.y - prob.target.y) ^ 2)
  end
  local c = miss + prob.fuel_weight * r.climbed / 100
  for _, a in ipairs(prob.avoid) do
    local d = math.sqrt((r.x - a.x) ^ 2 + (r.y - a.y) ^ 2)
    if d < a.r then c = c + 2000 + (a.r - d) end
  end
  return c, miss
end

-- Expected cost over a set of wind fields (one field = deterministic planning).
function M.score(prob, fields, alts)
  local tot, miss = 0, 0
  for _, f in ipairs(fields) do
    local c, m = M.cost(prob, M.fast(prob, f, alts))
    tot, miss = tot + c, miss + m
  end
  return tot / #fields, miss / #fields
end

local function clamp(prob, h)
  if h < prob.floor then return prob.floor end
  if h > prob.ceiling then return prob.ceiling end
  return h
end

-- Best single height for the whole flight, scanning `levels` evenly spaced heights.
function M.best_constant(prob, fields, levels)
  levels = levels or 40
  local best, bestc = nil, math.huge
  for i = 0, levels - 1 do
    local h = prob.floor + (prob.ceiling - prob.floor) * i / (levels - 1)
    local alts = {}
    for k = 1, prob.K do alts[k] = h end
    local c = M.score(prob, fields, alts)
    if c < bestc then best, bestc = alts, c end
  end
  return best, bestc
end

-- MPPI over the K segment heights. opts: samples, iters, rng, sigma, temperature.
function M.mppi(prob, fields, rng, opts)
  opts = opts or {}
  local N = opts.samples or 128
  local iters = opts.iters or 16
  local temp = opts.temperature or 0.15
  local rho = opts.rho or 0.7
  local rho_c = math.sqrt(1 - rho * rho)
  local K = prob.K
  local span = prob.ceiling - prob.floor
  local sigma = opts.sigma or span * 0.3
  local U = opts.init or M.best_constant(prob, fields, 30)
  U = { table.unpack(U) }
  local bestU, bestc = { table.unpack(U) }, M.score(prob, fields, U)
  local history = { bestc }
  local evals = 0
  for _ = 1, iters do
    local cands, costs = {}, {}
    local cmin, csum = math.huge, 0
    for i = 1, N do
      -- Temporally correlated (AR(1)) perturbations: neighbouring segments move together,
      -- so samples explore whole manoeuvres instead of saw-tooth noise.
      local c = {}
      local e = 0
      for k = 1, K do
        if i > 1 then e = rho * e + rho_c * sigma * rng:normal() end
        c[k] = clamp(prob, U[k] + e)
      end
      local j = M.score(prob, fields, c)
      evals = evals + 1
      cands[i], costs[i] = c, j
      if j < cmin then cmin = j end
      csum = csum + j
      if j < bestc then bestc, bestU = j, c end
    end
    local lambda = math.max(1e-6, temp * (csum / N - cmin))
    local wsum, newU = 0, {}
    for k = 1, K do newU[k] = 0 end
    for i = 1, N do
      local w = math.exp(-(costs[i] - cmin) / lambda)
      wsum = wsum + w
      local c = cands[i]
      for k = 1, K do newU[k] = newU[k] + w * c[k] end
    end
    for k = 1, K do U[k] = clamp(prob, newU[k] / wsum) end
    local cu = M.score(prob, fields, U)
    evals = evals + 1
    if cu < bestc then bestc, bestU = cu, { table.unpack(U) } end
    history[#history + 1] = bestc
    sigma = math.max(sigma * 0.82, span * 0.01)
  end
  return bestU, bestc, { history = history, evals = evals }
end

-- Exhaustive search over `levels` heights per segment (reference for tests; K must be small).
function M.brute(prob, fields, levels)
  local K = prob.K
  if K > 3 then error("brute force is limited to 3 segments") end
  local hs = {}
  for i = 0, levels - 1 do hs[#hs + 1] = prob.floor + (prob.ceiling - prob.floor) * i / (levels - 1) end
  local best, bestc, count = nil, math.huge, 0
  local alts = {}
  local function rec(k)
    if k > K then
      count = count + 1
      local c = M.score(prob, fields, alts)
      if c < bestc then best, bestc = { table.unpack(alts) }, c end
      return
    end
    for _, h in ipairs(hs) do
      alts[k] = h
      rec(k + 1)
    end
  end
  rec(1)
  return best, bestc, count
end

---------------------------------------------------------------------------------------------
-- Reachable set.

local function cross(o, a, b)
  return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
end

-- Andrew's monotone chain; returns hull vertices counter-clockwise.
function M.hull(points)
  local pts = {}
  for i, p in ipairs(points) do pts[i] = p end
  table.sort(pts, function(a, b) return a.x < b.x or (a.x == b.x and a.y < b.y) end)
  if #pts < 3 then return pts end
  local lower, upper = {}, {}
  for _, p in ipairs(pts) do
    while #lower >= 2 and cross(lower[#lower - 1], lower[#lower], p) <= 0 do lower[#lower] = nil end
    lower[#lower + 1] = p
  end
  for i = #pts, 1, -1 do
    local p = pts[i]
    while #upper >= 2 and cross(upper[#upper - 1], upper[#upper], p) <= 0 do upper[#upper] = nil end
    upper[#upper + 1] = p
  end
  lower[#lower] = nil
  upper[#upper] = nil
  for _, p in ipairs(upper) do lower[#lower + 1] = p end
  return lower
end

function M.area(poly)
  local s = 0
  for i = 1, #poly do
    local a, b = poly[i], poly[i % #poly + 1]
    s = s + a.x * b.y - b.x * a.y
  end
  return math.abs(s) / 2
end

function M.inside(poly, p)
  if #poly < 3 then return false end
  for i = 1, #poly do
    if cross(poly[i], poly[i % #poly + 1], p) < 0 then return false end
  end
  return true
end

-- Sample `n` random plans (plus every constant height) and wrap the landing points.
function M.reach(prob, field, rng, n)
  local pts = {}
  local levels = 25
  for i = 0, levels - 1 do
    local h = prob.floor + (prob.ceiling - prob.floor) * i / (levels - 1)
    local alts = {}
    for k = 1, prob.K do alts[k] = h end
    local r = M.fast(prob, field, alts)
    pts[#pts + 1] = { x = r.x, y = r.y, h = h, const = true }
  end
  for _ = 1, n do
    local alts = {}
    -- Mostly two-layer plans: they reach the corners of the set (bang-bang is optimal for
    -- extremes of a linear functional of the drift).
    local a, b = prob.floor + rng:uniform() * (prob.ceiling - prob.floor), prob.floor + rng:uniform() * (prob.ceiling - prob.floor)
    local switch = rng:uniform() * prob.K
    for k = 1, prob.K do
      if rng:uniform() < 0.25 then
        alts[k] = prob.floor + rng:uniform() * (prob.ceiling - prob.floor)
      else
        alts[k] = (k - 1 < switch) and a or b
      end
    end
    local r = M.fast(prob, field, alts)
    pts[#pts + 1] = { x = r.x, y = r.y }
  end
  local hull = M.hull(pts)
  return pts, hull
end

return M
