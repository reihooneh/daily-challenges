-- The break model: a spatial self-exciting point process on the pipe network.
--
-- The break rate of pipe i at time t (breaks per year) is
--
--   lambda_i(t) = mu_i(t) + sum over earlier breaks j of phi(i, j) * omega * exp(-omega (t - t_j))
--
--   mu_i(t)  = (L_i / 1000) * k * a^(k-1) * exp(c + beta . x_i + gamma * F(month of t))
--              a = age of the pipe + a0 (a power-law, i.e. Weibull, ageing hazard per km)
--   phi(i,j) = alpha_s                     if break j was on pipe i itself
--            = alpha_n * exp(-d_ij / ell)  if it was on a pipe within the neighbour radius
--
-- x_i holds the material (one indicator per material except the most common) and
-- log(diameter / 150 mm); F is the monthly stress index (frost, soil drying). Only the part
-- of each pipe's life inside the record window counts, so pipes laid long before records began
-- are handled as left-truncated: their early, unrecorded breaks never enter the sums.
local network = require("burstkin.network")

local M = {}
local exp, log, max, min = math.exp, math.log, math.max, math.min

M.A0 = 0.25 -- years added to every age so k < 1 stays integrable at installation
M.PRIOR_SD = 10 -- weak N(0, 10^2) prior on the regression slopes (finite answers when a
-- material has no breaks); its effect on any fitted value with data behind it is negligible

-- Build the fixed structure the likelihood needs: covariates, monthly exposure cells,
-- break ages, candidate parent pairs and the targets each break can excite.
function M.build(data, opts)
  opts = opts or {}
  local radius = opts.radius or 150
  if not (radius >= 0 and radius <= 1000) then error("radius must be between 0 and 1000 m") end
  local ctx = { data = data, radius = radius, T0 = data.T0, T1 = data.T1, months = data.months }
  local pipes = data.pipes
  local n = #pipes
  ctx.n = n
  -- covariates
  local names = {}
  for m = 2, #data.materials do names[#names + 1] = data.materials[m] end
  names[#names + 1] = "log(diameter/150)"
  ctx.cov_names = names
  ctx.ncov = #names
  ctx.has_stress = data.has_stress
  ctx.F = data.F
  local groups, gkey = {}, {}
  ctx.x, ctx.g = {}, {}
  for i, p in ipairs(pipes) do
    local x = {}
    for m = 2, #data.materials do x[#x + 1] = (p.material == data.materials[m]) and 1 or 0 end
    x[#x + 1] = log(p.diameter / 150)
    ctx.x[i] = x
    local key = p.material .. "|" .. p.diameter
    if not gkey[key] then
      groups[#groups + 1] = x; gkey[key] = #groups
    end
    ctx.g[i] = gkey[key]
  end
  ctx.groups = groups
  -- active interval of each pipe inside the window
  ctx.s, ctx.e = {}, {}
  for i, p in ipairs(pipes) do
    ctx.s[i] = max(data.T0, p.installed)
    ctx.e[i] = min(data.T1, p.removed or data.T1)
  end
  -- exposure cells: one per pipe per month of activity, merged when two pipes share the
  -- covariate group, month and ages (their contributions then differ only by length)
  local cg, cm, cw, la0, la1 = {}, {}, {}, {}, {}
  local nc, seen = 0, {}
  for i, p in ipairs(pipes) do
    if ctx.e[i] > ctx.s[i] then
      local m0 = math.floor((ctx.s[i] - data.T0) * 12 + 1e-9) + 1
      local m1 = math.floor((ctx.e[i] - data.T0) * 12 - 1e-9) + 1
      for m = max(1, m0), min(data.months, m1) do
        local ts = data.T0 + (m - 1) / 12
        local a0 = max(ts, ctx.s[i]) - p.installed + M.A0
        local a1 = min(ts + 1 / 12, ctx.e[i]) - p.installed + M.A0
        if a1 > a0 then
          local key = string.format("%d|%d|%.9g|%.9g", ctx.g[i], m, a0, a1)
          local q = seen[key]
          if q then
            cw[q] = cw[q] + p.length / 1000
          else
            nc = nc + 1
            seen[key] = nc
            cg[nc], cm[nc], cw[nc] = ctx.g[i], m, p.length / 1000
            la0[nc], la1[nc] = log(a0), log(a1)
          end
        end
      end
    end
  end
  ctx.cells = { n = nc, g = cg, m = cm, w = cw, la0 = la0, la1 = la1 }
  -- breaks
  local breaks = data.breaks
  ctx.nb = #breaks
  ctx.bt, ctx.bp, ctx.bm, ctx.bla = {}, {}, {}, {}
  for b, br in ipairs(breaks) do
    local p = pipes[br.pipe]
    ctx.bt[b], ctx.bp[b] = br.t, br.pipe
    ctx.bm[b] = min(data.months, math.floor((br.t - data.T0) * 12) + 1)
    ctx.bla[b] = log(br.t - p.installed + M.A0)
  end
  -- neighbours
  ctx.nbrs = network.neighbours(pipes, radius)
  local nbd = {}
  for i = 1, n do
    nbd[i] = {}
    for _, e in ipairs(ctx.nbrs[i]) do nbd[i][e.j] = e.d end
  end
  -- candidate parent pairs (j before i, same or neighbouring pipe)
  local by_pipe = {}
  for i = 1, n do by_pipe[i] = {} end
  local pc, pi_, pj, ptype, pd, pdt = 0, {}, {}, {}, {}, {}
  local first = {}
  for b = 1, ctx.nb do
    first[b] = pc + 1
    local pb = ctx.bp[b]
    local cand = { pb }
    for _, e in ipairs(ctx.nbrs[pb]) do cand[#cand + 1] = e.j end
    for _, q in ipairs(cand) do
      for _, a in ipairs(by_pipe[q]) do
        pc = pc + 1
        if pc > 3000000 then error("too many parent pairs; lower --radius") end
        pi_[pc], pj[pc] = b, a
        ptype[pc] = (q == pb) and 0 or 1
        pd[pc] = (q == pb) and 0 or nbd[pb][q]
        pdt[pc] = ctx.bt[b] - ctx.bt[a]
      end
    end
    by_pipe[pb][#by_pipe[pb] + 1] = b
  end
  first[ctx.nb + 1] = pc + 1
  ctx.pairs = { n = pc, i = pi_, j = pj, type = ptype, d = pd, dt = pdt, first = first }
  return ctx
end

-- Mass of the excitation kernel that lands on a target active on [s, e], from a break at tj:
--   int_{max(s,tj)}^{e} omega exp(-omega (t - tj)) dt.
local function S(omega, tj, s, e)
  if e <= tj then return 0 end
  local lo = max(s - tj, 0)
  local hi = e - tj
  if hi <= lo then return 0 end
  return exp(-omega * lo) - exp(-omega * hi)
end
M.S = S

-- Parameter table helpers --------------------------------------------------------------------
function M.default_theta(ctx)
  local beta = {}
  for i = 1, ctx.ncov do beta[i] = 0 end
  return { k = 1.0, c = -3, beta = beta, gamma = 0, as = 0.1, an = 0.02, omega = 4,
    ell = math.max(1, ctx.radius / 3), excite = true }
end

function M.eta_group(theta, x)
  local s = theta.c
  for i = 1, #x do s = s + theta.beta[i] * x[i] end
  return s
end

-- Exposure D[g][m] = sum over cells of (L/1000) * (A1^k - A0^k), for a given k.
function M.exposure(ctx, k)
  local G, Mn = #ctx.groups, ctx.months
  local D = {}
  for g = 1, G do
    local row = {}
    for m = 1, Mn do row[m] = 0 end
    D[g] = row
  end
  local c = ctx.cells
  local cg, cm, cw, la0, la1 = c.g, c.m, c.w, c.la0, c.la1
  for q = 1, c.n do
    local row = D[cg[q]]
    local m = cm[q]
    row[m] = row[m] + cw[q] * (exp(k * la1[q]) - exp(k * la0[q]))
  end
  return D
end

-- Baseline rate of break b's pipe at its time (per year).
function M.mu_break(ctx, theta, b)
  local p = ctx.data.pipes[ctx.bp[b]]
  local eta = M.eta_group(theta, ctx.x[ctx.bp[b]]) + theta.gamma * ctx.F[ctx.bm[b]]
  return (p.length / 1000) * theta.k * exp((theta.k - 1) * ctx.bla[b] + eta)
end

-- Excitation weight (before the time kernel) of a pair.
function M.phi(theta, ptype, d)
  if ptype == 0 then return theta.as end
  return theta.an * exp(-d / theta.ell)
end

-- Total excitation compensators: Cs = sum_j S(own pipe), Cn = sum_j sum_nb w(d) S(nb pipe).
function M.exc_compensators(ctx, omega, ell)
  local Cs, Cn = 0, 0
  for b = 1, ctx.nb do
    local tj, pb = ctx.bt[b], ctx.bp[b]
    Cs = Cs + S(omega, tj, ctx.s[pb], ctx.e[pb])
    for _, e in ipairs(ctx.nbrs[pb]) do
      Cn = Cn + exp(-e.d / ell) * S(omega, tj, ctx.s[e.j], ctx.e[e.j])
    end
  end
  return Cs, Cn
end

function M.log_prior(theta)
  local s = 0
  for _, b in ipairs(theta.beta) do s = s - 0.5 * (b / M.PRIOR_SD) ^ 2 end
  if theta.gamma then s = s - 0.5 * (theta.gamma / M.PRIOR_SD) ^ 2 end
  return s
end

-- Log-likelihood (plus the weak prior) and the pieces the fitting code reuses.
function M.loglik(ctx, theta, D)
  D = D or M.exposure(ctx, theta.k)
  local base_int = 0
  local eg = {}
  for g, x in ipairs(ctx.groups) do eg[g] = exp(M.eta_group(theta, x)) end
  for g = 1, #ctx.groups do
    local row = D[g]
    for m = 1, ctx.months do
      if row[m] > 0 then base_int = base_int + row[m] * eg[g] * exp(theta.gamma * ctx.F[m]) end
    end
  end
  local ll = -base_int
  local P = ctx.pairs
  local excite = theta.excite ~= false
  for b = 1, ctx.nb do
    local lam = M.mu_break(ctx, theta, b)
    if excite then
      for q = P.first[b], P.first[b + 1] - 1 do
        lam = lam + M.phi(theta, P.type[q], P.d[q]) * theta.omega * exp(-theta.omega * P.dt[q])
      end
    end
    if not (lam > 0) then return -math.huge end
    ll = ll + log(lam)
  end
  if excite then
    local Cs, Cn = M.exc_compensators(ctx, theta.omega, theta.ell)
    ll = ll - theta.as * Cs - theta.an * Cn
  end
  return ll + M.log_prior(theta), base_int
end

-- Expected breaks per pipe inside the window under theta: baseline and excitation parts.
function M.expected_per_pipe(ctx, theta)
  local base, exc = {}, {}
  for i = 1, ctx.n do base[i], exc[i] = 0, 0 end
  local k = theta.k
  for i, p in ipairs(ctx.data.pipes) do
    if ctx.e[i] > ctx.s[i] then
      local eta = M.eta_group(theta, ctx.x[i])
      local m0 = math.floor((ctx.s[i] - ctx.T0) * 12 + 1e-9) + 1
      local m1 = math.floor((ctx.e[i] - ctx.T0) * 12 - 1e-9) + 1
      for m = max(1, m0), min(ctx.months, m1) do
        local ts = ctx.T0 + (m - 1) / 12
        local a0 = max(ts, ctx.s[i]) - p.installed + M.A0
        local a1 = min(ts + 1 / 12, ctx.e[i]) - p.installed + M.A0
        if a1 > a0 then
          base[i] = base[i] + (p.length / 1000) * (a1 ^ k - a0 ^ k) * exp(eta + theta.gamma * ctx.F[m])
        end
      end
    end
  end
  if theta.excite ~= false then
    for b = 1, ctx.nb do
      local tj, pb = ctx.bt[b], ctx.bp[b]
      exc[pb] = exc[pb] + theta.as * S(theta.omega, tj, ctx.s[pb], ctx.e[pb])
      for _, e in ipairs(ctx.nbrs[pb]) do
        exc[e.j] = exc[e.j] + theta.an * exp(-e.d / theta.ell) * S(theta.omega, tj, ctx.s[e.j], ctx.e[e.j])
      end
    end
  end
  return base, exc
end

-- Background expected breaks of pipe i over [t0, t1] (any times, also beyond the window),
-- with a stress value per calendar month from `Fclim(month_of_year)`. Options override the
-- installation date and material (for a replacement pipe).
function M.future_background(ctx, theta, i, t0, t1, Fclim, override)
  local p = ctx.data.pipes[i]
  local inst = (override and override.installed) or p.installed
  local x = (override and override.x) or ctx.x[i]
  local eta = M.eta_group(theta, x)
  local total = 0
  local t = max(t0, inst)
  while t < t1 - 1e-12 do
    local mstart = math.floor(t * 12 + 1e-9) / 12
    local tend = min(t1, mstart + 1 / 12)
    if tend <= t then tend = min(t1, t + 1 / 12) end
    local moy = math.floor((mstart - math.floor(mstart + 1e-9)) * 12 + 0.5) % 12 + 1
    local a0, a1 = t - inst + M.A0, tend - inst + M.A0
    total = total + (p.length / 1000) * (a1 ^ theta.k - a0 ^ theta.k) * exp(eta + theta.gamma * Fclim[moy])
    t = tend
  end
  return total
end

-- Mean stress for each calendar month over the window (the default future climate).
function M.stress_climatology(ctx)
  local sum, cnt = {}, {}
  for m = 1, 12 do sum[m], cnt[m] = 0, 0 end
  for m = 1, ctx.months do
    local moy = (ctx.data.M0 - 1 + m - 1) % 12 + 1
    sum[moy] = sum[moy] + ctx.F[m]; cnt[moy] = cnt[moy] + 1
  end
  local clim = {}
  for m = 1, 12 do clim[m] = cnt[m] > 0 and sum[m] / cnt[m] or 0 end
  return clim
end

-- Mean number of direct offspring each break leaves on the network (its own pipe plus
-- neighbours), assuming every target stays in service: the branching ratio of that pipe.
function M.branching(ctx, theta, i)
  local s = theta.as
  for _, e in ipairs(ctx.nbrs[i]) do s = s + theta.an * exp(-e.d / theta.ell) end
  return s
end

-- Spectral radius of the offspring matrix by power iteration: below 1 means every cascade
-- dies out; at or above 1 the fitted network would break without limit.
function M.spectral_radius(ctx, theta)
  local n = ctx.n
  local v = {}
  for i = 1, n do v[i] = 1 end
  local rho = 0
  for _ = 1, 500 do
    local w, norm = {}, 0
    for i = 1, n do
      local s = theta.as * v[i]
      for _, e in ipairs(ctx.nbrs[i]) do s = s + theta.an * exp(-e.d / theta.ell) * v[e.j] end
      w[i] = s
      norm = max(norm, s)
    end
    if norm == 0 then return 0 end
    for i = 1, n do w[i] = w[i] / norm end
    local diff = math.abs(norm - rho)
    rho, v = norm, w
    if diff < 1e-10 then break end
  end
  return rho
end

return M
