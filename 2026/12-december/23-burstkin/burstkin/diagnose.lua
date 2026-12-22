-- Model checking.
--
-- * Time rescaling (Ogata 1988; Brown et al. 2002): if the fitted intensity is right, the
--   compensator increments between successive breaks are independent Exp(1), so
--   u = 1 - exp(-increment) is Uniform(0,1); a Kolmogorov-Smirnov test measures the misfit.
-- * Calibration: observed against expected breaks by material and by age band, with Poisson
--   z-scores.
-- * Posterior predictive clustering check: how many breaks follow another within 30 days and
--   100 m? The observed count is compared with replays of the record window under each model.
local util = require("burstkin.util")
local model = require("burstkin.model")
local simulate = require("burstkin.simulate")

local M = {}
local exp, max, floor = math.exp, math.max, math.floor

-- Compensator of the whole network at each break time; returns the uniforms u_i.
function M.rescaled(ctx, theta)
  local D = model.exposure(ctx, theta.k)
  local B = {}
  for m = 1, ctx.months do B[m] = 0 end
  for g, x in ipairs(ctx.groups) do
    local eg = exp(model.eta_group(theta, x))
    for m = 1, ctx.months do
      if D[g][m] > 0 then B[m] = B[m] + D[g][m] * eg * exp(theta.gamma * ctx.F[m]) end
    end
  end
  local cum = { [0] = 0 }
  for m = 1, ctx.months do cum[m] = cum[m - 1] + B[m] end
  local function base_at(t)
    local x = (t - ctx.T0) * 12
    local m = math.min(ctx.months, math.max(1, floor(x) + 1))
    local frac = util.clamp(x - (m - 1), 0, 1)
    return cum[m - 1] + frac * B[m]
  end
  local excite = theta.excite ~= false
  local W = {}
  if excite then
    for b = 1, ctx.nb do W[b] = model.branching(ctx, theta, ctx.bp[b]) end
  end
  local u = {}
  local prev = 0
  local sumW, decay, tlast = 0, 0, ctx.T0 -- decay = sum W_j exp(-omega (t - t_j))
  local nextj = 1
  for b = 1, ctx.nb do
    local t = ctx.bt[b]
    local L = base_at(t)
    if excite then
      -- add parents strictly before this break in the ordering
      while nextj < b do
        decay = decay * exp(-theta.omega * (ctx.bt[nextj] - tlast)) + W[nextj]
        tlast = ctx.bt[nextj]
        sumW = sumW + W[nextj]
        nextj = nextj + 1
      end
      L = L + sumW - decay * exp(-theta.omega * (t - tlast))
    end
    local inc = max(0, L - prev)
    u[#u + 1] = 1 - exp(-inc)
    prev = L
  end
  return u
end

function M.ks(ctx, theta)
  local u = M.rescaled(ctx, theta)
  local D, p = util.ks_uniform(u)
  return D, p, u
end

local function age_band(age)
  if age < 20 then return "under 20 y" elseif age < 40 then return "20-40 y"
  elseif age < 60 then return "40-60 y" end
  return "60 y and over"
end

-- Observed vs expected by material and age band.
function M.calibration(ctx, theta)
  local base, exc = model.expected_per_pipe(ctx, theta)
  local obs = {}
  for i = 1, ctx.n do obs[i] = 0 end
  for b = 1, ctx.nb do obs[ctx.bp[b]] = obs[ctx.bp[b]] + 1 end
  local rows, order = {}, {}
  local function add(key, i)
    local r = rows[key]
    if not r then r = { key = key, obs = 0, exp = 0, km = 0 }; rows[key] = r; order[#order + 1] = key end
    r.obs = r.obs + obs[i]
    r.exp = r.exp + base[i] + exc[i]
    r.km = r.km + ctx.data.pipes[i].length / 1000
  end
  for i, p in ipairs(ctx.data.pipes) do
    add("material " .. p.material, i)
    add("age " .. age_band(ctx.T1 - p.installed), i)
  end
  local out = {}
  for _, key in ipairs(order) do
    local r = rows[key]
    r.z = (r.obs - r.exp) / math.sqrt(max(r.exp, 1e-9))
    out[#out + 1] = r
  end
  table.sort(out, function(a, b) return a.key < b.key end)
  return out
end

-- Number of breaks that follow an earlier break within `days` and `dist` metres.
function M.cluster_count(breaks, nbd, days, dist)
  local n = 0
  local horizon = days / 365.25
  for i = 2, #breaks do
    local bi = breaks[i]
    local j = i - 1
    while j >= 1 and bi.t - breaks[j].t <= horizon do
      local bj = breaks[j]
      local d = (bj.pipe == bi.pipe) and 0 or (nbd[bi.pipe] and nbd[bi.pipe][bj.pipe])
      if d and d <= dist then n = n + 1; break end
      j = j - 1
    end
  end
  return n
end

-- Posterior predictive p-value of the clustering statistic (replays at the fitted values).
function M.cluster_check(ctx, theta, reps, seed, days, dist)
  days, dist = days or 30, dist or 100
  local nbd = {}
  for i = 1, ctx.n do
    nbd[i] = {}
    for _, e in ipairs(ctx.nbrs[i]) do nbd[i][e.j] = e.d end
  end
  local observed = {}
  for b = 1, ctx.nb do observed[b] = { t = ctx.bt[b], pipe = ctx.bp[b] } end
  local obs = M.cluster_count(observed, nbd, days, dist)
  local rng = util.rng(seed or 1)
  local world = simulate.world_from_ctx(ctx, ctx.T0, ctx.T1)
  local function Fmonth(t)
    local m = math.min(ctx.months, math.max(1, floor((t - ctx.T0) * 12 + 1e-9) + 1))
    return ctx.F[m]
  end
  local sims, ge = {}, 0
  for r = 1, reps or 100 do
    local bg = {}
    for i = 1, ctx.n do simulate.background(world, theta, i, world.s[i], world.e[i], Fmonth, rng, bg) end
    local all = bg
    if theta.excite ~= false and (theta.as > 0 or theta.an > 0) then
      local kids = simulate.cascade(world, theta, bg, ctx.T1, rng)
      for _, e in ipairs(kids) do all[#all + 1] = e end
    end
    table.sort(all, function(a, b) return a.t < b.t end)
    local c = M.cluster_count(all, nbd, days, dist)
    sims[r] = c
    if c >= obs then ge = ge + 1 end
  end
  table.sort(sims)
  return { observed = obs, p_upper = (ge + 1) / (#sims + 1), median = util.quantile(sims, 0.5),
    lo = util.quantile(sims, 0.05), hi = util.quantile(sims, 0.95), days = days, dist = dist }
end

return M
