-- Replacement planning with cascades.
--
-- Over a horizon of H years, the expected number of breaks in the whole network is
--   total = v . m,   v = (I - A^T)^{-1} 1   (cascade multipliers),
-- where m_i is the expected number of breaks that start on pipe i by themselves (ageing,
-- stress and the aftershocks of its own recorded breaks) and A_ij the mean number of children
-- a break on j leaves on i within the horizon. Because the total is linear in m, replacing pipe
-- i saves exactly v_i * (m_i(old) - m_i(new)) breaks: a main whose breaks set off its
-- neighbours is worth more than its own break rate says. Choosing which mains to replace within
-- a budget is then a 0/1 knapsack, solved exactly by depth-first branch and bound with the
-- Dantzig (fractional) bound (Martello & Toth 1990), with a node cap and a reported gap.
--
-- Assumptions (stated in the README): a new pipe keeps the old one's neighbour coupling and
-- self-excitation (conservative), all replacements happen at the start of the horizon, and
-- future stress follows the record's monthly climatology.
local model = require("burstkin.model")
local forecast = require("burstkin.forecast")
local input = require("burstkin.input")

local M = {}
local exp, min = math.exp, math.min

-- Benefit (breaks avoided) and cost of replacing each pipe.
function M.items(ctx, theta, opts)
  local H = opts.horizon or 10
  if not (H >= 1 and H <= 50) then error("horizon must be between 1 and 50 years") end
  local T1 = ctx.T1
  local clim = model.stress_climatology(ctx)
  local kappa = forecast.kappa(theta.omega, H)
  local v = forecast.multipliers(ctx, theta, kappa)
  -- covariates of the replacement pipe
  local newmat = opts.material or ctx.data.materials[#ctx.data.materials]
  local known = false
  for _, m in ipairs(ctx.data.materials) do if m == newmat then known = true end end
  if not known then error("replacement material " .. newmat .. " is not in the record, so its effect is unknown") end
  local items = {}
  local inherit_self = {}
  for i = 1, ctx.n do inherit_self[i] = 0 end
  if theta.excite ~= false then
    for b = 1, ctx.nb do
      local p = ctx.data.pipes[ctx.bp[b]]
      local e = min(p.removed or math.huge, T1 + H)
      if e > T1 then
        inherit_self[ctx.bp[b]] = inherit_self[ctx.bp[b]] +
          theta.as * (exp(-theta.omega * (T1 - ctx.bt[b])) - exp(-theta.omega * (e - ctx.bt[b])))
      end
    end
  end
  for i, p in ipairs(ctx.data.pipes) do
    if not p.removed or p.removed > T1 then
      local old = model.future_background(ctx, theta, i, T1, T1 + H, clim)
      local x = {}
      for j = 2, #ctx.data.materials do x[#x + 1] = (ctx.data.materials[j] == newmat) and 1 or 0 end
      x[#x + 1] = math.log(p.diameter / 150)
      local new = model.future_background(ctx, theta, i, T1, T1 + H, clim, { installed = T1, x = x })
      local own = old + inherit_self[i] - new
      items[#items + 1] = {
        pipe = i, cost = p.length * input.cost_per_m(ctx.data, p.diameter),
        benefit = v[i] * own, own = own, v = v[i], old = old, new = new,
      }
    end
  end
  return items, v
end

-- Exact 0/1 knapsack by branch and bound. Returns chosen indices, value, and the bound gap.
function M.knapsack(values, costs, budget, node_cap)
  node_cap = node_cap or 2000000
  local n = #values
  local idx = {}
  for i = 1, n do
    if values[i] > 0 and costs[i] <= budget then idx[#idx + 1] = i end
  end
  table.sort(idx, function(a, b)
    local ra, rb = values[a] / costs[a], values[b] / costs[b]
    if ra ~= rb then return ra > rb end
    return a < b
  end)
  local m = #idx
  local V, C = {}, {}
  for k = 1, m do V[k], C[k] = values[idx[k]], costs[idx[k]] end
  local function bound(k, cap, val)
    for q = k, m do
      if C[q] <= cap then cap = cap - C[q]; val = val + V[q]
      else return val + V[q] * cap / C[q] end
    end
    return val
  end
  local best, bestset
  local cur = {}
  local nodes = 0
  local root_bound = bound(1, budget, 0)
  local capped = false
  -- greedy start
  do
    local cap, val, set = budget, 0, {}
    for q = 1, m do if C[q] <= cap then cap = cap - C[q]; val = val + V[q]; set[#set + 1] = q end end
    best, bestset = val, set
  end
  local function dfs(k, cap, val, depth)
    nodes = nodes + 1
    if nodes > node_cap then capped = true; return end
    if val > best + 1e-12 then
      best = val
      bestset = {}
      for q = 1, depth do bestset[q] = cur[q] end
    end
    if k > m then return end
    if bound(k, cap, val) <= best + 1e-12 then return end
    if C[k] <= cap then
      cur[depth + 1] = k
      dfs(k + 1, cap - C[k], val + V[k], depth + 1)
    end
    dfs(k + 1, cap, val, depth)
  end
  dfs(1, budget, 0, 0)
  local chosen = {}
  for _, q in ipairs(bestset) do chosen[#chosen + 1] = idx[q] end
  table.sort(chosen)
  return chosen, best, { nodes = nodes, capped = capped, bound = root_bound }
end

-- Brute force over all subsets (tests only).
function M.knapsack_brute(values, costs, budget)
  local n = #values
  if n > 20 then error("brute force limited to 20 items") end
  local best, bestmask = 0, 0
  for mask = 0, (1 << n) - 1 do
    local c, v = 0, 0
    for i = 1, n do
      if mask & (1 << (i - 1)) ~= 0 then c = c + costs[i]; v = v + values[i] end
    end
    if c <= budget and v > best then best, bestmask = v, mask end
  end
  local set = {}
  for i = 1, n do if bestmask & (1 << (i - 1)) ~= 0 then set[#set + 1] = i end end
  return set, best
end

-- Fill a budget in a given priority order (the usual rules of thumb).
local function fill(items, order, budget)
  local cap, set = budget, {}
  for _, k in ipairs(order) do
    if items[k].cost <= cap then cap = cap - items[k].cost; set[#set + 1] = k end
  end
  return set
end

function M.plan(ctx, theta, opts)
  local budget = opts.budget
  if not (budget and budget > 0 and budget <= 1e11) then error("budget must be a positive amount") end
  local items, v = M.items(ctx, theta, opts)
  local values, costs = {}, {}
  for k, it in ipairs(items) do values[k], costs[k] = it.benefit, it.cost end
  local chosen, value, info = M.knapsack(values, costs, budget, opts.node_cap)
  -- rules of thumb
  local by_age, by_hist = {}, {}
  local past = {}
  for b = 1, ctx.nb do past[ctx.bp[b]] = (past[ctx.bp[b]] or 0) + 1 end
  for k in ipairs(items) do by_age[k] = k; by_hist[k] = k end
  table.sort(by_age, function(a, b)
    local pa, pb = ctx.data.pipes[items[a].pipe], ctx.data.pipes[items[b].pipe]
    if pa.installed ~= pb.installed then return pa.installed < pb.installed end
    return a < b
  end)
  table.sort(by_hist, function(a, b)
    local pa, pb = ctx.data.pipes[items[a].pipe], ctx.data.pipes[items[b].pipe]
    local ra = (past[items[a].pipe] or 0) / pa.length
    local rb = (past[items[b].pipe] or 0) / pb.length
    if ra ~= rb then return ra > rb end
    if pa.installed ~= pb.installed then return pa.installed < pb.installed end
    return a < b
  end)
  local function score(set)
    local s, c = 0, 0
    for _, k in ipairs(set) do s = s + items[k].benefit; c = c + items[k].cost end
    return s, c
  end
  local age_set, hist_set = fill(items, by_age, budget), fill(items, by_hist, budget)
  local total_before = 0
  local exp_now = forecast.expected(ctx, theta, opts.horizon or 10, forecast.climate_fn(ctx))
  for i = 1, ctx.n do total_before = total_before + exp_now[i] end
  local spent = select(2, score(chosen))
  return {
    items = items, chosen = chosen, value = value, spent = spent, info = info, v = v,
    total_before = total_before,
    oldest = { set = age_set, value = (score(age_set)), spent = select(2, score(age_set)) },
    history = { set = hist_set, value = (score(hist_set)), spent = select(2, score(hist_set)) },
  }
end

-- How stable is the plan? Re-solve under parameter draws: each pipe's selection frequency and
-- the spread of breaks avoided by the chosen plan.
function M.stability(ctx, draws, opts, chosen_pipes)
  local freq, avoided = {}, {}
  local chosen_set = {}
  for _, i in ipairs(chosen_pipes) do chosen_set[i] = true end
  for r, th in ipairs(draws) do
    local items = M.items(ctx, th, opts)
    local values, costs = {}, {}
    for k, it in ipairs(items) do values[k], costs[k] = it.benefit, it.cost end
    local set = M.knapsack(values, costs, opts.budget, 200000)
    for _, k in ipairs(set) do freq[items[k].pipe] = (freq[items[k].pipe] or 0) + 1 end
    local a = 0
    for _, it in ipairs(items) do if chosen_set[it.pipe] then a = a + it.benefit end end
    avoided[r] = a
  end
  for i, c in pairs(freq) do freq[i] = c / #draws end
  table.sort(avoided)
  return freq, avoided
end

return M
