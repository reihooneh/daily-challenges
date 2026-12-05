-- Wind field from a handful of reports: Gaussian-process regression over (height, time).
--
-- Each wind component (u east, v north) is a GP with a constant mean and a Matern-5/2 kernel
-- whose length scales in height and time are learned by maximising the log marginal likelihood
-- (Rasmussen & Williams 2006, ch. 2 and 5). Both components share hyperparameters and inputs, so
-- they share one Cholesky factor. The posterior over a height-time grid gives a mean field to
-- plan with and a covariance to draw whole, physically coherent wind fields from.
local la = require("layerhop.linalg")

local M = {}
local LOG2PI = math.log(2 * math.pi)
local SQRT5 = math.sqrt(5)

M.BOUNDS = {
  { math.log(0.1), math.log(30) },    -- signal sd (m/s)
  { math.log(30), math.log(5000) },   -- height length scale (m)
  { math.log(3), math.log(600) },     -- time length scale (min)
}

local function matern52(r)
  return (1 + SQRT5 * r + 5 * r * r / 3) * math.exp(-SQRT5 * r)
end

local function kern(hyp, h1, t1, h2, t2)
  local dh, dt = (h1 - h2) / hyp.lh, (t1 - t2) / hyp.lt
  return hyp.sf2 * matern52(math.sqrt(dh * dh + dt * dt))
end
M.kern = kern

local function hyp_from(theta)
  local sf = math.exp(theta[1])
  return { sf = sf, sf2 = sf * sf, lh = math.exp(theta[2]), lt = math.exp(theta[3]) }
end
M.hyp_from = hyp_from

local function mean_of(obs, key)
  local s = 0
  for _, o in ipairs(obs) do s = s + o[key] end
  return s / #obs
end

-- Gram matrix K + noise^2 I.
function M.gram(obs, hyp, noise)
  local n = #obs
  local K = {}
  for i = 1, n do
    local row = {}
    local oi = obs[i]
    for j = 1, n do row[j] = kern(hyp, oi.h, oi.t, obs[j].h, obs[j].t) end
    row[i] = row[i] + noise * noise
    K[i] = row
  end
  return K
end

-- Log marginal likelihood of both components; returns lml, L, alpha_u, alpha_v.
function M.lml(obs, theta, noise, mu_u, mu_v)
  local n = #obs
  local hyp = hyp_from(theta)
  local L = la.cholesky_jitter(M.gram(obs, hyp, noise), n, 1e-12)
  if not L then return -math.huge end
  local yu, yv = {}, {}
  for i, o in ipairs(obs) do yu[i], yv[i] = o.u - mu_u, o.v - mu_v end
  local au, av = la.chol_solve(L, yu, n), la.chol_solve(L, yv, n)
  local fit = 0
  for i = 1, n do fit = fit + yu[i] * au[i] + yv[i] * av[i] end
  local logdet = la.logdet_chol(L, n)
  return -0.5 * fit - logdet - n * LOG2PI, L, au, av
end

local function in_bounds(theta)
  for i = 1, 3 do
    if theta[i] < M.BOUNDS[i][1] or theta[i] > M.BOUNDS[i][2] then return false end
  end
  return true
end

-- Nelder-Mead on the negative log likelihood, inside the box (outside counts as +inf).
local function nelder_mead(f, x0, step, max_eval)
  local d = #x0
  local simplex, fv = { x0 }, { f(x0) }
  for i = 1, d do
    local x = {}
    for j = 1, d do x[j] = x0[j] end
    x[i] = x[i] + step
    simplex[#simplex + 1] = x
    fv[#fv + 1] = f(x)
  end
  local evals = d + 1
  local function order()
    local idx = {}
    for i = 1, d + 1 do idx[i] = i end
    table.sort(idx, function(a, b) return fv[a] < fv[b] end)
    local s2, f2 = {}, {}
    for i, k in ipairs(idx) do s2[i], f2[i] = simplex[k], fv[k] end
    simplex, fv = s2, f2
  end
  while evals < max_eval do
    order()
    if math.abs(fv[d + 1] - fv[1]) < 1e-7 * (1 + math.abs(fv[1])) then break end
    local c = {}
    for j = 1, d do
      local s = 0
      for i = 1, d do s = s + simplex[i][j] end
      c[j] = s / d
    end
    local function along(t)
      local x = {}
      for j = 1, d do x[j] = c[j] + t * (simplex[d + 1][j] - c[j]) end
      return x
    end
    local xr = along(-1); local fr = f(xr); evals = evals + 1
    if fr < fv[1] then
      local xe = along(-2); local fe = f(xe); evals = evals + 1
      if fe < fr then simplex[d + 1], fv[d + 1] = xe, fe else simplex[d + 1], fv[d + 1] = xr, fr end
    elseif fr < fv[d] then
      simplex[d + 1], fv[d + 1] = xr, fr
    else
      local xc = along(fr < fv[d + 1] and -0.5 or 0.5); local fc = f(xc); evals = evals + 1
      if fc < math.min(fr, fv[d + 1]) then
        simplex[d + 1], fv[d + 1] = xc, fc
      else
        for i = 2, d + 1 do
          for j = 1, d do simplex[i][j] = simplex[1][j] + 0.5 * (simplex[i][j] - simplex[1][j]) end
          fv[i] = f(simplex[i]); evals = evals + 1
        end
      end
    end
  end
  order()
  return simplex[1], fv[1], evals
end
M.nelder_mead = nelder_mead

-- Fit the GP to observations {h, t, u, v}. Returns a model table.
function M.fit(obs, noise, opts)
  opts = opts or {}
  local mu_u, mu_v = mean_of(obs, "u"), mean_of(obs, "v")
  local function nll(theta)
    if not in_bounds(theta) then return math.huge end
    local v = M.lml(obs, theta, noise, mu_u, mu_v)
    if v == -math.huge then return math.huge end
    return -v
  end
  -- Coarse grid first (the likelihood surface is often multi-modal), then Nelder-Mead.
  local best, bestf = nil, math.huge
  for _, sf in ipairs({ 1.5, 4, 10 }) do
    for _, lh in ipairs({ 120, 300, 700, 1600 }) do
      for _, lt in ipairs({ 20, 60, 150, 400 }) do
        local th = { math.log(sf), math.log(lh), math.log(lt) }
        local v = nll(th)
        if v < bestf then best, bestf = th, v end
      end
    end
  end
  local grid_lml = -bestf
  local theta, f = best, bestf
  if not opts.no_optimise then
    theta, f = nelder_mead(nll, best, 0.4, opts.max_eval or 160)
  end
  local lml, L, au, av = M.lml(obs, theta, noise, mu_u, mu_v)
  if lml == -math.huge then error({ parse = true, msg = "wind reports could not be fitted" }, 0) end
  local _ = f
  return {
    obs = obs, n = #obs, noise = noise, theta = theta, hyp = hyp_from(theta),
    mu_u = mu_u, mu_v = mu_v, L = L, au = au, av = av, lml = lml, grid_lml = grid_lml,
  }
end

-- Posterior mean of (u, v) and the shared posterior variance at one point.
function M.predict(model, h, t)
  local n, hyp, obs = model.n, model.hyp, model.obs
  local k = {}
  local mu, mv = model.mu_u, model.mu_v
  for i = 1, n do
    local ki = kern(hyp, h, t, obs[i].h, obs[i].t)
    k[i] = ki
    mu = mu + ki * model.au[i]
    mv = mv + ki * model.av[i]
  end
  local w = la.forward(model.L, k, n)
  local s = 0
  for i = 1, n do s = s + w[i] * w[i] end
  return mu, mv, math.max(0, hyp.sf2 - s)
end

-- Turn (u, v) into the speed and the direction the wind blows FROM, in degrees.
function M.to_dir(u, v)
  local spd = math.sqrt(u * u + v * v)
  local dir = (math.deg(math.atan(-u, -v)) + 360) % 360
  return spd, dir
end

---------------------------------------------------------------------------------------------
-- Gridded fields: a mean field to plan with, and posterior samples for Monte Carlo.

local Field = {}
Field.__index = Field

-- Bilinear interpolation of (u, v) at (h metres, t minutes); clamped at the grid edges.
function Field:at(h, t)
  local hs, ts = self.hs, self.ts
  local nh, nt = #hs, #ts
  local fh = (h - hs[1]) / self.dh
  local ft = (t - ts[1]) / self.dt
  if fh < 0 then fh = 0 elseif fh > nh - 1 then fh = nh - 1 end
  if ft < 0 then ft = 0 elseif ft > nt - 1 then ft = nt - 1 end
  local i = math.floor(fh); if i >= nh - 1 then i = nh - 2 end
  local j = math.floor(ft); if j >= nt - 1 then j = nt - 2 end
  local a, b = fh - i, ft - j
  local U, V = self.U, self.V
  local k00 = i * nt + j + 1
  local k01, k10, k11 = k00 + 1, k00 + nt, k00 + nt + 1
  local w00, w01, w10, w11 = (1 - a) * (1 - b), (1 - a) * b, a * (1 - b), a * b
  return U[k00] * w00 + U[k01] * w01 + U[k10] * w10 + U[k11] * w11,
         V[k00] * w00 + V[k01] * w01 + V[k10] * w10 + V[k11] * w11
end

-- The same interpolation as weights on grid nodes (used to compute exact variances).
function Field:weights(h, t)
  local hs, ts = self.hs, self.ts
  local nh, nt = #hs, #ts
  local fh = math.min(math.max((h - hs[1]) / self.dh, 0), nh - 1)
  local ft = math.min(math.max((t - ts[1]) / self.dt, 0), nt - 1)
  local i = math.min(math.floor(fh), nh - 2)
  local j = math.min(math.floor(ft), nt - 2)
  local a, b = fh - i, ft - j
  local k00 = i * nt + j + 1
  return { k00, k00 + 1, k00 + nt, k00 + nt + 1 },
         { (1 - a) * (1 - b), (1 - a) * b, a * (1 - b), a * b }
end

-- A field where the wind is the same everywhere (handy for tests and checks).
function M.uniform_field(u, v, hmax, tmax)
  local f = setmetatable({ hs = { 0, hmax }, ts = { 0, tmax }, dh = hmax, dt = tmax }, Field)
  f.U = { u, u, u, u }
  f.V = { v, v, v, v }
  return f
end

-- Build any field from a function of (h, t) on a regular grid.
function M.field_from(fn, hmax, tmax, nh, nt)
  local f = setmetatable({ hs = {}, ts = {}, U = {}, V = {} }, Field)
  f.dh, f.dt = hmax / (nh - 1), tmax / (nt - 1)
  for i = 1, nh do f.hs[i] = (i - 1) * f.dh end
  for j = 1, nt do f.ts[j] = (j - 1) * f.dt end
  for i = 1, nh do
    for j = 1, nt do
      local u, v = fn(f.hs[i], f.ts[j])
      local k = (i - 1) * nt + j
      f.U[k], f.V[k] = u, v
    end
  end
  return f
end

M.MAX_GRID = 520

-- Posterior on a grid covering heights 0..hmax and minutes 0..tmax. Returns an object with
-- .mean (a Field), :sample(rng) (a Field drawn from the posterior), and the factor .Lpost.
function M.grid_posterior(model, hmax, tmax)
  local nh = math.max(2, math.min(26, math.floor(hmax / 60) + 1))
  local nt = math.max(2, math.min(20, math.floor(tmax / 5) + 1))
  while nh * nt > M.MAX_GRID do
    if nh >= nt then nh = nh - 1 else nt = nt - 1 end
  end
  local mean = setmetatable({ hs = {}, ts = {}, U = {}, V = {} }, Field)
  mean.dh, mean.dt = hmax / (nh - 1), tmax / (nt - 1)
  for i = 1, nh do mean.hs[i] = (i - 1) * mean.dh end
  for j = 1, nt do mean.ts[j] = (j - 1) * mean.dt end
  local m = nh * nt
  local pts = {}
  for i = 1, nh do
    for j = 1, nt do pts[#pts + 1] = { h = mean.hs[i], t = mean.ts[j] } end
  end
  local n, hyp, obs = model.n, model.hyp, model.obs
  -- V = L^-1 K(obs, grid), column by column.
  local Vcols = {}
  for c = 1, m do
    local p = pts[c]
    local k = {}
    local mu, mv = model.mu_u, model.mu_v
    for i = 1, n do
      local ki = kern(hyp, p.h, p.t, obs[i].h, obs[i].t)
      k[i] = ki
      mu = mu + ki * model.au[i]
      mv = mv + ki * model.av[i]
    end
    mean.U[c], mean.V[c] = mu, mv
    Vcols[c] = la.forward(model.L, k, n)
  end
  local S = {}
  for a = 1, m do
    local row = {}
    local pa, va = pts[a], Vcols[a]
    for b = 1, a do
      local vb = Vcols[b]
      local s = 0
      for i = 1, n do s = s + va[i] * vb[i] end
      local val = kern(hyp, pa.h, pa.t, pts[b].h, pts[b].t) - s
      row[b] = val
      if b < a then S[b][a] = val end
    end
    S[a] = row
  end
  local Lpost = la.cholesky_jitter(S, m, 1e-9)
  if not Lpost then error({ parse = true, msg = "wind posterior could not be factorised" }, 0) end
  local post = { mean = mean, S = S, Lpost = Lpost, m = m }
  function post.sample(_, rng)
    local f = setmetatable({ hs = mean.hs, ts = mean.ts, dh = mean.dh, dt = mean.dt, U = {}, V = {} }, Field)
    local z1, z2 = {}, {}
    for i = 1, m do z1[i], z2[i] = rng:normal(), rng:normal() end
    for i = 1, m do
      local row = Lpost[i]
      local su, sv = 0, 0
      for k = 1, i do
        local l = row[k]
        su = su + l * z1[k]
        sv = sv + l * z2[k]
      end
      f.U[i] = mean.U[i] + su
      f.V[i] = mean.V[i] + sv
    end
    return f
  end
  -- Variance of a linear functional sum_k w_k U_k of the gridded field: w' S w.
  function post.quad(_, w)
    local s = 0
    for a = 1, m do
      local wa = w[a]
      if wa and wa ~= 0 then
        local row = S[a]
        for b = 1, m do
          local wb = w[b]
          if wb and wb ~= 0 then
            local v = (b <= a) and row[b] or S[b][a]
            s = s + wa * wb * v
          end
        end
      end
    end
    return s
  end
  return post
end

return M
