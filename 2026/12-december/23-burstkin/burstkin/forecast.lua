-- Forecasting: Monte Carlo of the coming years (with parameter uncertainty drawn from the
-- fitted Gaussian approximation), and the short-term "watch list" after a new break.
local util = require("burstkin.util")
local model = require("burstkin.model")
local simulate = require("burstkin.simulate")
local fit = require("burstkin.fit")

local M = {}
local exp, max, min, floor = math.exp, math.max, math.min, math.floor

-- Is a parameter set's cascade stable? The largest row sum of the offspring matrix bounds its
-- spectral radius from above (Perron-Frobenius), so the exact power iteration is only needed
-- when that cheap bound is inconclusive.
local function stable(ctx, th)
  local top = 0
  for i = 1, ctx.n do top = max(top, model.branching(ctx, th, i)) end
  if top < 0.99 then return true end
  return model.spectral_radius(ctx, th) < 0.99
end

-- Draw parameter sets from N(u_hat, cov) on the unconstrained scale, keeping only draws whose
-- cascades die out (a network that breaks without limit is not a physical answer). Returns the
-- draws and how many were redrawn.
function M.param_draws(ctx, theta, hess, n, rng)
  local draws = {}
  local L = hess and hess.cov and util.cholesky(hess.cov)
  local rejected = 0
  for r = 1, n do
    if L then
      local th
      for _ = 1, 50 do
        local z = {}
        for i = 1, #hess.u do z[i] = rng:normal() end
        local u = {}
        for i = 1, #hess.u do
          local s = hess.u[i]
          for j = 1, i do s = s + L[i][j] * z[j] end
          u[i] = s
        end
        th = fit.unpack(ctx, theta, u, hess.names)
        if th.excite == false or stable(ctx, th) then break end
        rejected = rejected + 1
        th = nil
      end
      draws[r] = th or theta
    else
      draws[r] = theta
    end
  end
  return draws, rejected
end

function M.climate_fn(ctx)
  local clim = model.stress_climatology(ctx)
  return function(t) return clim[simulate.moy_of(t)] end, clim
end

-- Simulate `reps` futures of `horizon` years after the record ends.
function M.forecast(ctx, theta, hess, opts)
  opts = opts or {}
  local H = opts.horizon or 3
  local reps = opts.reps or 400
  if not (H > 0 and H <= 30) then error("horizon must be in (0, 30] years") end
  if not (reps >= 10 and reps <= 20000) then error("reps must be between 10 and 20000") end
  local rng = util.rng(opts.seed or 1)
  local T1 = ctx.T1
  local world = simulate.world_from_ctx(ctx, T1, T1 + H)
  local Fmonth = M.climate_fn(ctx)
  local draws, rejected = M.param_draws(ctx, theta, opts.uncertainty ~= false and hess or nil, reps, rng)
  local per_pipe, any = {}, {}
  for i = 1, ctx.n do per_pipe[i], any[i] = 0, 0 end
  local years = math.ceil(H - 1e-9)
  local by_year = {}
  for y = 1, years do by_year[y] = {} end
  local totals = {}
  for r = 1, reps do
    local th = draws[r]
    local events = {}
    for i = 1, ctx.n do
      if world.e[i] > world.s[i] then
        simulate.background(world, th, i, world.s[i], world.e[i], Fmonth, rng, events)
      end
    end
    local seeds = {}
    for _, e in ipairs(events) do seeds[#seeds + 1] = e end
    for b = 1, ctx.nb do
      if th.omega * (T1 - ctx.bt[b]) < 40 then
        seeds[#seeds + 1] = { t = ctx.bt[b], pipe = ctx.bp[b], from = T1, gen = 0 }
      end
    end
    local kids = simulate.cascade(world, th, seeds, T1 + H, rng, 500000)
    for _, e in ipairs(kids) do events[#events + 1] = e end
    local cnt = {}
    local yc = {}
    for y = 1, years do yc[y] = 0 end
    for _, e in ipairs(events) do
      cnt[e.pipe] = (cnt[e.pipe] or 0) + 1
      local y = min(years, floor(e.t - T1) + 1)
      yc[y] = yc[y] + 1
    end
    for i, c in pairs(cnt) do
      per_pipe[i] = per_pipe[i] + c
      any[i] = any[i] + 1
    end
    for y = 1, years do by_year[y][r] = yc[y] end
    totals[r] = #events
  end
  for i = 1, ctx.n do per_pipe[i] = per_pipe[i] / reps; any[i] = any[i] / reps end
  table.sort(totals)
  local yrs = {}
  for y = 1, years do
    local v = by_year[y]
    local s = 0
    for _, c in ipairs(v) do s = s + c end
    table.sort(v)
    yrs[y] = { mean = s / reps, lo = util.quantile(v, 0.05), hi = util.quantile(v, 0.95) }
  end
  local s = 0
  for _, c in ipairs(totals) do s = s + c end
  return { mean = per_pipe, p_any = any, total_mean = s / reps, total_lo = util.quantile(totals, 0.05),
    total_hi = util.quantile(totals, 0.95), years = yrs, horizon = H, reps = reps, rejected = rejected }
end

-- Expected breaks per pipe over the horizon at fixed parameters, without simulation: background
-- plus the remaining kernel mass of recorded breaks, pushed through the cascade multiplier
-- (I - A)^{-1}, where A holds mean children per break that land inside the horizon.
-- kappa = 1 - (1 - e^{-omega H}) / (omega H) is the share of a child's kernel that lands in the
-- horizon when the parent falls uniformly in it (exact for the first generation of background).
function M.kappa(omega, H)
  local x = omega * H
  if x < 1e-8 then return x / 2 end
  return 1 - (1 - exp(-x)) / x
end

function M.expected(ctx, theta, H, Fmonth)
  local T1 = ctx.T1
  local seed = {}
  for i, p in ipairs(ctx.data.pipes) do
    local e = min(p.removed or math.huge, T1 + H)
    if e > T1 then
      local s = 0
      local t = max(T1, p.installed)
      local eta = model.eta_group(theta, ctx.x[i])
      while t < e - 1e-12 do
        local tend = min(e, floor(t * 12 + 1e-9) / 12 + 1 / 12)
        local a0, a1 = t - p.installed + model.A0, tend - p.installed + model.A0
        s = s + (p.length / 1000) * (a1 ^ theta.k - a0 ^ theta.k) * exp(eta + theta.gamma * Fmonth(t))
        t = tend
      end
      seed[i] = s
    else
      seed[i] = 0
    end
  end
  if theta.excite ~= false then
    for b = 1, ctx.nb do
      local tj, pb = ctx.bt[b], ctx.bp[b]
      local function mass(target)
        local p = ctx.data.pipes[target]
        local e = min(p.removed or math.huge, T1 + H)
        if e <= T1 then return 0 end
        return exp(-theta.omega * (T1 - tj)) - exp(-theta.omega * (e - tj))
      end
      seed[pb] = seed[pb] + theta.as * mass(pb)
      for _, nb in ipairs(ctx.nbrs[pb]) do
        seed[nb.j] = seed[nb.j] + theta.an * exp(-nb.d / theta.ell) * mass(nb.j)
      end
    end
  end
  return M.propagate(ctx, theta, seed, M.kappa(theta.omega, H))
end

local function active_after(ctx, i)
  local p = ctx.data.pipes[i]
  return not p.removed or p.removed > ctx.T1
end

-- x = seed + A x by fixed-point iteration (A has spectral radius < 1 for a stable network).
function M.propagate(ctx, theta, seed, kappa)
  local n = ctx.n
  local x = {}
  for i = 1, n do x[i] = seed[i] end
  if theta.excite == false then return x end
  for it = 1, 20000 do
    local diff = 0
    local nx = {}
    for i = 1, n do
      local s = seed[i]
      if active_after(ctx, i) then
        s = s + theta.as * kappa * x[i]
        for _, e in ipairs(ctx.nbrs[i]) do
          s = s + theta.an * exp(-e.d / theta.ell) * kappa * x[e.j]
        end
      else
        s = 0
      end
      nx[i] = s
      diff = max(diff, math.abs(s - x[i]))
    end
    x = nx
    if diff < 1e-12 then break end
    if it == 20000 or diff > 1e12 then error("cascade does not converge: the fitted network is explosive") end
  end
  return x
end

-- Cascade multipliers v = (I - A^T)^{-1} 1: expected breaks in total (itself included) that one
-- break on pipe j sets off inside the horizon.
function M.multipliers(ctx, theta, kappa)
  local n = ctx.n
  local v = {}
  for i = 1, n do v[i] = 1 end
  if theta.excite == false then return v end
  for it = 1, 20000 do
    local diff, nv = 0, {}
    for j = 1, n do
      local s = 1
      if active_after(ctx, j) then
        s = s + theta.as * kappa * v[j]
        for _, e in ipairs(ctx.nbrs[j]) do
          if active_after(ctx, e.j) then
            s = s + theta.an * exp(-e.d / theta.ell) * kappa * v[e.j]
          end
        end
      end
      nv[j] = s
      diff = max(diff, math.abs(s - v[j]))
    end
    v = nv
    if diff < 1e-12 then break end
    if it == 20000 or diff > 1e12 then error("cascade does not converge: the fitted network is explosive") end
  end
  return v
end

-- After a new break on pipe `pi` at time t0: expected breaks on every pipe in the next `days`,
-- with and without that break, so crews know which nearby mains to survey first.
function M.watch(ctx, theta, pi, t0, days)
  if not (days >= 1 and days <= 365) then error("days must be between 1 and 365") end
  local tau = days / 365.25
  local Fmonth = M.climate_fn(ctx)
  local function Fat(t)
    local m = floor((t - ctx.T0) * 12 + 1e-9) + 1
    if m >= 1 and m <= ctx.months then return ctx.F[m] end
    return Fmonth(t)
  end
  local base = {}
  for i, p in ipairs(ctx.data.pipes) do
    local alive = (not p.removed or p.removed > t0) and p.installed < t0 + tau
    if alive then
      local s, t = 0, max(t0, p.installed)
      local eta = model.eta_group(theta, ctx.x[i])
      local e = min(t0 + tau, p.removed or math.huge)
      while t < e - 1e-12 do
        local tend = min(e, floor(t * 12 + 1e-9) / 12 + 1 / 12)
        local a0, a1 = t - p.installed + model.A0, tend - p.installed + model.A0
        s = s + (p.length / 1000) * (a1 ^ theta.k - a0 ^ theta.k) * exp(eta + theta.gamma * Fat(t))
        t = tend
      end
      base[i] = s
    else
      base[i] = 0
    end
  end
  -- ongoing excitation from the record
  for b = 1, ctx.nb do
    local tj, pb = ctx.bt[b], ctx.bp[b]
    if tj <= t0 then
      local m = exp(-theta.omega * (t0 - tj)) - exp(-theta.omega * (t0 + tau - tj))
      base[pb] = base[pb] + theta.as * m
      for _, nb in ipairs(ctx.nbrs[pb]) do base[nb.j] = base[nb.j] + theta.an * exp(-nb.d / theta.ell) * m end
    end
  end
  -- the new break's first generation, then later generations through the cascade
  local first = {}
  for i = 1, ctx.n do first[i] = 0 end
  local m1 = 1 - exp(-theta.omega * tau)
  first[pi] = theta.as * m1
  for _, nb in ipairs(ctx.nbrs[pi]) do first[nb.j] = theta.an * exp(-nb.d / theta.ell) * m1 end
  local extra = M.propagate(ctx, theta, first, M.kappa(theta.omega, tau))
  local rows = {}
  for i = 1, ctx.n do
    if extra[i] > 1e-9 then
      local b0 = base[i]
      rows[#rows + 1] = { pipe = i, base = b0, extra = extra[i],
        p_before = 1 - exp(-b0), p_after = 1 - exp(-(b0 + extra[i])),
        ratio = (b0 + extra[i]) / max(b0, 1e-12) }
    end
  end
  table.sort(rows, function(a, b) return a.extra > b.extra end)
  return rows, tau
end

return M
