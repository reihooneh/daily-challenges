-- Where will it really land? Monte Carlo over whole wind fields drawn from the GP posterior.
--
-- Each draw is a complete, correlated wind field (mean + L z on the height-time grid), so a
-- layer that is faster than forecast stays faster for the whole flight, the way real forecast
-- errors behave. For the fast surrogate the landing point is a linear functional of the gridded
-- wind, so its exact Gaussian distribution is also available (w' S w) and the sampler is checked
-- against it.
local la = require("layerhop.linalg")
local balloon = require("layerhop.balloon")
local steer = require("layerhop.steer")

local M = {}

-- Mean, covariance and the 1-sigma ellipse of a point cloud.
function M.stats(points)
  local n = #points
  local mx, my = 0, 0
  for _, p in ipairs(points) do mx, my = mx + p.x, my + p.y end
  mx, my = mx / n, my / n
  local sxx, sxy, syy = 0, 0, 0
  for _, p in ipairs(points) do
    local dx, dy = p.x - mx, p.y - my
    sxx, sxy, syy = sxx + dx * dx, sxy + dx * dy, syy + dy * dy
  end
  local d = math.max(1, n - 1)
  sxx, sxy, syy = sxx / d, sxy / d, syy / d
  local l1, l2, ang = la.eig2(sxx, sxy, syy)
  return { n = n, mx = mx, my = my, sxx = sxx, sxy = sxy, syy = syy,
           a = math.sqrt(math.max(l1, 0)), b = math.sqrt(math.max(l2, 0)), angle = ang }
end

-- 95% ellipse scale for a 2-D Gaussian: sqrt(chi-square(2 dof) quantile) = sqrt(-2 ln 0.05).
M.K95 = math.sqrt(-2 * math.log(0.05))

-- Run the Monte Carlo. opts: samples, rng, model ("fast" | "full").
function M.run(prob, post, alts, opts)
  local n = opts.samples or 200
  local rng = opts.rng
  local pts = {}
  local hit, in_avoid = 0, 0
  local field_hits = {}
  for i = 1, #prob.flight.fields do field_hits[i] = 0 end
  local fuel = {}
  local misses = {}
  local plan = steer.to_plan(prob, alts)
  for s = 1, n do
    local f = post:sample(rng)
    local x, y, fu, closest
    if opts.model == "full" then
      local r = balloon.fly(prob.b, f, plan, { duration = prob.duration, dt = 2, record = 10 })
      x, y, fu = r.x, r.y, r.fuel_used
      closest = math.huge
      for _, p in ipairs(r.track) do
        if p.t <= prob.duration and p.z > 0.5 then
          closest = math.min(closest, math.sqrt((p.x - prob.target.x) ^ 2 + (p.y - prob.target.y) ^ 2))
        end
      end
    else
      local r = steer.fast(prob, f, alts)
      x, y, closest = r.x, r.y, r.closest
    end
    pts[s] = { x = x, y = y }
    fuel[s] = fu
    misses[s] = 0
    -- A pass-over task scores the closest approach; a landing task scores where it lands.
    local miss = (prob.mode == "closest") and closest
      or math.sqrt((x - prob.target.x) ^ 2 + (y - prob.target.y) ^ 2)
    misses[s] = miss
    if miss <= prob.flight.radius then hit = hit + 1 end
    for _, a in ipairs(prob.avoid) do
      if (x - a.x) ^ 2 + (y - a.y) ^ 2 < a.r * a.r then
        in_avoid = in_avoid + 1
        break
      end
    end
    -- Nearest landing field to this landing point.
    local bi, bd = nil, math.huge
    for i, fld in ipairs(prob.flight.fields) do
      local d = (x - fld.x) ^ 2 + (y - fld.y) ^ 2
      if d < bd then bi, bd = i, d end
    end
    if bi then field_hits[bi] = field_hits[bi] + 1 end
  end
  local st = M.stats(pts)
  -- Wilson score interval for the hit probability.
  local function wilson(k)
    local z, p = 1.96, k / n
    local den = 1 + z * z / n
    local c = (p + z * z / (2 * n)) / den
    local h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / den
    return p, math.max(0, c - h), math.min(1, c + h)
  end
  local ph, lo, hi = wilson(hit)
  local pa = in_avoid / n
  return { points = pts, stats = st, p_hit = ph, p_hit_lo = lo, p_hit_hi = hi,
           p_avoid = pa, field_hits = field_hits, fuel = fuel, misses = misses, n = n }
end

-- Exact landing covariance under the fast surrogate: the plan's heights do not depend on the
-- wind, so landing x = sum_k w_k U_k and y = sum_k w_k V_k with fixed weights w. U and V are
-- independent with the same posterior covariance S, so var x = var y = w' S w and cov = 0.
function M.exact(prob, post, alts)
  local r = steer.fast(prob, post.mean, alts, { weights = true })
  local var = post:quad(r.weights)
  return { mx = r.x, my = r.y, var = var, sd = math.sqrt(var) }
end

-- Coarse 2-D histogram of the landing points on the map grid used by the renderer.
function M.density(points, view, cols, rows)
  local grid = {}
  for r = 1, rows do
    grid[r] = {}
    for c = 1, cols do grid[r][c] = 0 end
  end
  local maxv = 0
  for _, p in ipairs(points) do
    local c, r = view:cell(p.x, p.y)
    if c then
      grid[r][c] = grid[r][c] + 1
      if grid[r][c] > maxv then maxv = grid[r][c] end
    end
  end
  return grid, maxv
end

return M
