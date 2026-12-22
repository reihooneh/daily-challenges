-- Maximum likelihood by expectation-maximisation over the branching structure
-- (Veen & Schoenberg 2008): every break is either "background" (ageing and stress) or the
-- offspring of one earlier break. The E-step gives each break's probabilities of each origin;
-- the M-step is a set of conditional maximisations (ECM, Meng & Rubin 1993), each of which
-- raises the expected complete-data log-likelihood, so the observed likelihood never falls.
--
--   baseline:  damped Newton on (c, beta, gamma) for each k (a Poisson regression with
--              exposure, concave), and golden-section search on log k profiled over them
--   excitation: alpha_s and alpha_n in closed form for each (omega, ell), with golden-section
--              search on log omega and then log ell, each with the alphas profiled out
--
-- Afterwards a central-difference Hessian of the log-likelihood on the unconstrained scale
-- gives standard errors (observed information), and a likelihood-ratio test compares the
-- model with a plain ageing model that has no excitation.
local util = require("burstkin.util")
local model = require("burstkin.model")

local M = {}
local exp, log, abs, max = math.exp, math.log, math.abs, math.max

-- Newton for the baseline regression at fixed k. w[b] = weight of break b being background.
-- Returns the maximised Q (including the k-dependent break terms) and updates theta in place.
local function baseline_newton(ctx, theta, w, D)
  local G, Mn, ncov = #ctx.groups, ctx.months, ctx.ncov
  local dim = 1 + ncov + (ctx.has_stress and 1 or 0)
  local function getb()
    local b = { theta.c }
    for i = 1, ncov do b[#b + 1] = theta.beta[i] end
    if ctx.has_stress then b[#b + 1] = theta.gamma end
    return b
  end
  local function setb(b)
    theta.c = b[1]
    for i = 1, ncov do theta.beta[i] = b[1 + i] end
    theta.gamma = ctx.has_stress and b[dim] or 0
  end
  -- sufficient statistic of the break side: sum_b w_b z_b
  local sz = {}
  for i = 1, dim do sz[i] = 0 end
  local wsum, wla = 0, 0
  for bk = 1, ctx.nb do
    local wb = w[bk]
    if wb > 0 then
      local x = ctx.x[ctx.bp[bk]]
      sz[1] = sz[1] + wb
      for i = 1, ncov do sz[1 + i] = sz[1 + i] + wb * x[i] end
      if ctx.has_stress then sz[dim] = sz[dim] + wb * ctx.F[ctx.bm[bk]] end
      wsum = wsum + wb
      wla = wla + wb * ctx.bla[bk]
    end
  end
  -- exp(gamma * F_m) once per month, so the sums over cells need no further exponentials
  local function month_factors(gam)
    local ef = {}
    for m = 1, Mn do ef[m] = exp(gam * ctx.F[m]) end
    return ef
  end
  local function objective(b)
    local val = 0
    for i = 1, dim do val = val + b[i] * sz[i] end
    local ef = month_factors(ctx.has_stress and b[dim] or 0)
    for g = 1, G do
      local x = ctx.groups[g]
      local eg = b[1]
      for i = 1, ncov do eg = eg + b[1 + i] * x[i] end
      local row = D[g]
      local s0 = 0
      for m = 1, Mn do s0 = s0 + row[m] * ef[m] end
      val = val - exp(eg) * s0
    end
    for i = 2, dim do val = val - 0.5 * (b[i] / model.PRIOR_SD) ^ 2 end
    return val
  end
  local b = getb()
  local cur = objective(b)
  for _ = 1, 50 do
    local grad, H = {}, util.zeros(dim)
    for i = 1, dim do grad[i] = sz[i] end
    local ef = month_factors(ctx.has_stress and b[dim] or 0)
    for g = 1, G do
      local x = ctx.groups[g]
      local eg = b[1]
      for i = 1, ncov do eg = eg + b[1 + i] * x[i] end
      -- sum over months first: S0 = sum D e^{gamma F}, S1 = sum D e^{gamma F} F, S2 = ... F^2
      local row = D[g]
      local S0, S1, S2 = 0, 0, 0
      for m = 1, Mn do
        local dm = row[m]
        if dm > 0 then
          local f = ctx.F[m]
          local v = dm * ef[m]
          S0 = S0 + v; S1 = S1 + v * f; S2 = S2 + v * f * f
        end
      end
      if S0 > 0 then
        local e = exp(eg)
        local z = { 1 }
        for i = 1, ncov do z[1 + i] = x[i] end
        local nz = 1 + ncov
        for i = 1, nz do
          grad[i] = grad[i] - e * S0 * z[i]
          local Hi = H[i]
          for j = i, nz do Hi[j] = Hi[j] + e * S0 * z[i] * z[j] end
          if ctx.has_stress then Hi[dim] = Hi[dim] + e * S1 * z[i] end
        end
        if ctx.has_stress then
          grad[dim] = grad[dim] - e * S1
          H[dim][dim] = H[dim][dim] + e * S2
        end
      end
    end
    for i = 2, dim do
      grad[i] = grad[i] - b[i] / model.PRIOR_SD ^ 2
      H[i][i] = H[i][i] + 1 / model.PRIOR_SD ^ 2
    end
    for i = 1, dim do for j = 1, i - 1 do H[i][j] = H[j][i] end end
    H[1][1] = H[1][1] + 1e-12
    local L = util.cholesky(H)
    if not L then
      for i = 1, dim do H[i][i] = H[i][i] * (1 + 1e-6) + 1e-8 end
      L = util.cholesky(H)
      if not L then break end
    end
    local step = util.chol_solve(L, grad)
    local dec = 0
    for i = 1, dim do dec = dec + step[i] * grad[i] end
    local t, improved = 1, false
    for _ = 1, 40 do
      local nb = {}
      for i = 1, dim do nb[i] = b[i] + t * step[i] end
      local v = objective(nb)
      if v >= cur - 1e-12 then
        b, improved = nb, v > cur
        cur = v
        break
      end
      t = t / 2
    end
    if not improved or dec < 1e-10 then break end
  end
  setb(b)
  return cur + wsum * log(theta.k) + (theta.k - 1) * wla
end

-- Baseline M-step: golden section over log k with Newton inside.
local function baseline_mstep(ctx, theta, w, opts)
  local lo, hi = log(0.2), log(6)
  if opts and opts.k_window then
    lo = max(lo, log(theta.k) - opts.k_window); hi = math.min(hi, log(theta.k) + opts.k_window)
  end
  local best = { val = -math.huge }
  local start = util.copy(theta)
  local function f(lk)
    local th = util.copy(start)
    th.k = exp(lk)
    local D = model.exposure(ctx, th.k)
    local v = baseline_newton(ctx, th, w, D)
    if v > best.val then best = { val = v, th = th } end
    return v
  end
  local cur
  if opts and opts.step then
    -- generalised EM: one parabolic step in log k is enough to raise Q
    util.parabolic_max(f, log(theta.k), opts.step, lo, hi)
    cur = best.val
  else
    cur = f(log(theta.k))
    util.golden_max(f, lo, hi, (opts and opts.k_tol) or 1e-4, 60)
  end
  local th = best.th
  theta.k, theta.c, theta.gamma = th.k, th.c, th.gamma
  for i = 1, ctx.ncov do theta.beta[i] = th.beta[i] end
  return best.val, cur
end

-- Excitation M-step given the pair responsibilities.
local function excitation_mstep(ctx, theta, resp, step)
  local P = ctx.pairs
  local Ns, Nn, sumdt, sumd = 0, 0, 0, 0
  for q = 1, P.n do
    local r = resp[q]
    if r > 0 then
      if P.type[q] == 0 then Ns = Ns + r else Nn = Nn + r; sumd = sumd + r * P.d[q] end
      sumdt = sumdt + r * P.dt[q]
    end
  end
  local N = Ns + Nn
  if N <= 1e-12 then
    theta.as, theta.an = 0, 0
    return
  end
  local function profiled(omega, ell)
    local Cs, Cn = model.exc_compensators(ctx, omega, ell)
    local v = N * log(omega) - omega * sumdt
    local as, an = 0, 0
    if Ns > 0 then as = Ns / Cs; v = v + Ns * log(as) - Ns end
    if Nn > 0 then an = Nn / Cn; v = v + Nn * log(an) - Nn - sumd / ell end
    return v, as, an
  end
  -- full golden-section searches at first, then single parabolic steps (generalised EM)
  local wlo, whi = log(0.05), log(730)
  local fw = function(lo) return (profiled(exp(lo), theta.ell)) end
  local lw
  if step then lw = util.parabolic_max(fw, log(theta.omega), step, wlo, whi)
  else lw = util.golden_max(fw, wlo, whi, 1e-5, 80) end
  if fw(lw) >= fw(log(theta.omega)) then theta.omega = exp(lw) end
  if Nn > 0 then
    local elo, ehi = log(1), log(max(2, ctx.radius))
    local fe = function(lo) return (profiled(theta.omega, exp(lo))) end
    local le
    if step then le = util.parabolic_max(fe, util.clamp(log(theta.ell), elo, ehi), step, elo, ehi)
    else le = util.golden_max(fe, elo, ehi, 1e-5, 80) end
    if fe(le) >= fe(log(theta.ell)) then theta.ell = exp(le) end
  end
  local _, as, an = profiled(theta.omega, theta.ell)
  theta.as, theta.an = as, an
end

-- E-step: background weight per break and responsibility per parent pair.
local function estep(ctx, theta)
  local P = ctx.pairs
  local w, resp = {}, {}
  for bk = 1, ctx.nb do
    local mu = model.mu_break(ctx, theta, bk)
    local lam = mu
    for q = P.first[bk], P.first[bk + 1] - 1 do
      local e = model.phi(theta, P.type[q], P.d[q]) * theta.omega * exp(-theta.omega * P.dt[q])
      resp[q] = e
      lam = lam + e
    end
    w[bk] = mu / lam
    for q = P.first[bk], P.first[bk + 1] - 1 do resp[q] = resp[q] / lam end
  end
  return w, resp
end
M.estep = estep

-- Every parameter on an unconstrained scale, in a fixed order, for SQUAREM extrapolation.
-- The alphas are floored at 1e-10 (a numerical zero) so their logs stay finite.
local FLOOR = 1e-10
local function to_vec(ctx, th)
  local v = { log(th.k), th.c }
  for i = 1, ctx.ncov do v[#v + 1] = th.beta[i] end
  v[#v + 1] = th.gamma
  v[#v + 1] = log(max(th.as, FLOOR)); v[#v + 1] = log(max(th.an, FLOOR))
  v[#v + 1] = log(th.omega); v[#v + 1] = log(th.ell)
  return v
end

local function from_vec(ctx, template, v)
  local th = util.copy(template)
  th.k = util.clamp(exp(v[1]), 0.2, 6)
  th.c = util.clamp(v[2], -60, 60)
  local q = 2
  for i = 1, ctx.ncov do q = q + 1; th.beta[i] = util.clamp(v[q], -50, 50) end
  q = q + 1; th.gamma = ctx.has_stress and util.clamp(v[q], -50, 50) or 0
  th.as = util.clamp(exp(v[q + 1]), FLOOR, 50)
  th.an = util.clamp(exp(v[q + 2]), FLOOR, 50)
  th.omega = util.clamp(exp(v[q + 3]), 0.05, 730)
  th.ell = util.clamp(exp(v[q + 4]), 1, max(2, ctx.radius))
  return th
end

-- One EM step. The first steps maximise each conditional fully; later ones (and SQUAREM's
-- stabilising steps) take single parabolic steps of size `step` on the log scale.
local function em_step(ctx, theta, it, step)
  local th = util.copy(theta)
  local w, resp = estep(ctx, th)
  local quick = it > 2 and step or nil
  baseline_mstep(ctx, th, w, { k_tol = 1e-3, step = quick })
  excitation_mstep(ctx, th, resp, quick)
  return th
end

-- Fit the model. opts.excite=false fits the plain ageing model (no excitation).
--
-- EM is accelerated by SQUAREM (Varadhan & Roland 2008, scheme S3): two EM steps define a
-- secant, the parameters are extrapolated along it, and one more EM step stabilises the
-- result. The extrapolated point is kept only if its likelihood beats the plain double step,
-- so the likelihood still never decreases. This matters most when a network has no
-- aftershocks: plain EM then creeps toward alpha = 0 at a sublinear rate.
function M.fit(ctx, opts)
  opts = opts or {}
  local theta = opts.start and util.copy(opts.start) or model.default_theta(ctx)
  local excite = opts.excite ~= false
  theta.excite = excite
  if not excite then theta.as, theta.an = 0, 0 end
  if ctx.nb == 0 then error("the break log is empty: nothing to fit") end
  local trace = {}
  -- plain ageing model start: all breaks background
  local w0 = {}
  for b = 1, ctx.nb do w0[b] = 1 end
  baseline_mstep(ctx, theta, w0, { k_tol = 1e-3 })
  if excite then
    -- start the excitation at modest values so the first E-step splits the breaks sensibly
    theta.as, theta.an = 0.1, 0.02
    theta.omega, theta.ell = 4, max(1, ctx.radius / 3)
  end
  local ll = model.loglik(ctx, theta)
  trace[1] = ll
  local maxit = excite and (opts.maxit or 200) or 0
  local converged = not excite
  local accelerate = opts.accelerate ~= false
  local em_steps = 0
  local step = 0.03
  local tol = opts.tol or 1e-7
  local polished = false
  local it = 0
  while it < maxit do
    it = it + 1
    local full = it <= 2 or polished
    local stp = (not full) and step or nil
    local t1 = em_step(ctx, theta, full and 1 or it, stp)
    local cand, llc
    if accelerate then
      local t2 = em_step(ctx, t1, full and 1 or it, stp)
      em_steps = em_steps + 2
      cand, llc = t2, model.loglik(ctx, t2)
      local v0, v1, v2 = to_vec(ctx, theta), to_vec(ctx, t1), to_vec(ctx, t2)
      local sr, sv = 0, 0
      local r, v = {}, {}
      for i = 1, #v0 do
        r[i] = v1[i] - v0[i]; v[i] = v2[i] - v1[i] - r[i]
        sr = sr + r[i] * r[i]; sv = sv + v[i] * v[i]
      end
      if sv > 0 and sr > 0 then
        local alpha = -math.sqrt(sr / sv)
        if alpha > -1 then alpha = -1 end
        local vn = {}
        for i = 1, #v0 do vn[i] = v0[i] - 2 * alpha * r[i] + alpha * alpha * v[i] end
        local ok, t3 = pcall(em_step, ctx, from_vec(ctx, theta, vn), it, step)
        em_steps = em_steps + 1
        if ok then
          local l3 = model.loglik(ctx, t3)
          if l3 > llc then cand, llc = t3, l3 end
        end
      end
    else
      em_steps = em_steps + 1
      cand, llc = t1, model.loglik(ctx, t1)
    end
    theta = cand
    trace[#trace + 1] = llc
    local small = abs(llc - ll) < tol * (1 + abs(ll))
    ll = llc
    if small then
      -- cheap steps have stalled: confirm with a round of full conditional maximisations
      if polished then converged = true; break end
      polished = true
    else
      polished = false
    end
  end
  if excite then
    if theta.as <= 1e-8 then theta.as = 0 end
    if theta.an <= 1e-8 then theta.an = 0 end
  end
  return { theta = theta, loglik = model.loglik(ctx, theta), trace = trace, converged = converged,
    iterations = #trace - 1, em_steps = em_steps }
end

-- Unconstrained parameter vector and back: (log k, c, beta.., gamma, log as, log an, log omega,
-- log ell). Excitation pieces at (or numerically at) zero are held fixed and left out.
function M.pack(ctx, theta)
  local u, names = { log(theta.k), theta.c }, { "k", "c" }
  for i = 1, ctx.ncov do u[#u + 1] = theta.beta[i]; names[#names + 1] = "beta:" .. ctx.cov_names[i] end
  if ctx.has_stress then u[#u + 1] = theta.gamma; names[#names + 1] = "gamma" end
  if theta.excite ~= false then
    if theta.as > 1e-8 then u[#u + 1] = log(theta.as); names[#names + 1] = "alpha_self" end
    if theta.an > 1e-8 then
      u[#u + 1] = log(theta.an); names[#names + 1] = "alpha_nb"
      u[#u + 1] = log(theta.ell); names[#names + 1] = "ell"
    end
    if theta.as > 1e-8 or theta.an > 1e-8 then
      u[#u + 1] = log(theta.omega); names[#names + 1] = "omega"
    end
  end
  return u, names
end

function M.unpack(ctx, template, u, names)
  local th = util.copy(template)
  for i, nm in ipairs(names) do
    local v = u[i]
    if nm == "k" then th.k = exp(v)
    elseif nm == "c" then th.c = v
    elseif nm == "gamma" then th.gamma = v
    elseif nm == "alpha_self" then th.as = exp(v)
    elseif nm == "alpha_nb" then th.an = exp(v)
    elseif nm == "ell" then th.ell = exp(v)
    elseif nm == "omega" then th.omega = exp(v)
    else
      local cname = nm:match("^beta:(.*)$")
      for j = 1, ctx.ncov do if ctx.cov_names[j] == cname then th.beta[j] = v end end
    end
  end
  return th
end

-- Observed information by central differences of the log-likelihood.
function M.hessian(ctx, theta)
  local u, names = M.pack(ctx, theta)
  local d = #u
  local function f(v) return (model.loglik(ctx, M.unpack(ctx, theta, v, names))) end
  local h = {}
  for i = 1, d do h[i] = 1e-3 * max(1, abs(u[i])) end
  local f0 = f(u)
  local H = util.zeros(d)
  for i = 1, d do
    local up, dn = util.copy(u), util.copy(u)
    up[i] = u[i] + h[i]; dn[i] = u[i] - h[i]
    H[i][i] = (f(up) - 2 * f0 + f(dn)) / (h[i] * h[i])
    for j = i + 1, d do
      local pp, pm, mp, mm = util.copy(u), util.copy(u), util.copy(u), util.copy(u)
      pp[i], pp[j] = u[i] + h[i], u[j] + h[j]
      pm[i], pm[j] = u[i] + h[i], u[j] - h[j]
      mp[i], mp[j] = u[i] - h[i], u[j] + h[j]
      mm[i], mm[j] = u[i] - h[i], u[j] - h[j]
      local v = (f(pp) - f(pm) - f(mp) + f(mm)) / (4 * h[i] * h[j])
      H[i][j], H[j][i] = v, v
    end
  end
  local negH = util.zeros(d)
  for i = 1, d do for j = 1, d do negH[i][j] = -H[i][j] end end
  local cov = util.spd_inverse(negH)
  return { u = u, names = names, cov = cov, H = H }
end

-- Natural-scale estimates with Wald intervals (log scale for positive parameters).
function M.intervals(hess, level)
  level = level or 0.90
  local z = util.normal_quantile(0.5 + level / 2)
  local out = {}
  for i, nm in ipairs(hess.names) do
    local se = hess.cov and hess.cov[i][i] > 0 and math.sqrt(hess.cov[i][i]) or nil
    local u = hess.u[i]
    local positive = (nm == "k" or nm == "alpha_self" or nm == "alpha_nb" or nm == "ell" or nm == "omega")
    local est, lo, hi
    if positive then
      est = exp(u)
      if se then lo, hi = exp(u - z * se), exp(u + z * se) end
    else
      est = u
      if se then lo, hi = u - z * se, u + z * se end
    end
    out[#out + 1] = { name = nm, est = est, lo = lo, hi = hi, se = se }
  end
  return out
end

-- Parametric-bootstrap likelihood-ratio test: simulate the record window B times under the
-- fitted plain ageing model, refit both models each time, and count how often the simulated
-- statistic reaches the observed one. Exact in the Monte Carlo sense (Davison & Hinkley 1997),
-- whatever the boundary and identifiability problems; costs 2B fits.
function M.bootstrap_lrt(ctx, plain_theta, stat_obs, B, seed)
  local simulate = require("burstkin.simulate")
  local rng = util.rng(seed or 1)
  local world = simulate.world_from_ctx(ctx, ctx.T0, ctx.T1)
  local function Fmonth(t)
    local m = math.min(ctx.months, math.max(1, math.floor((t - ctx.T0) * 12 + 1e-9) + 1))
    return ctx.F[m]
  end
  local ge, stats = 0, {}
  for b = 1, B do
    local ev = {}
    for i = 1, ctx.n do simulate.background(world, plain_theta, i, world.s[i], world.e[i], Fmonth, rng, ev) end
    table.sort(ev, function(x, y) return x.t < y.t end)
    local data = {}
    for k, v in pairs(ctx.data) do data[k] = v end
    data.breaks = {}
    for _, e in ipairs(ev) do data.breaks[#data.breaks + 1] = { t = e.t, pipe = e.pipe } end
    local stat = 0
    if #data.breaks >= 10 then
      local c2 = model.build(data, { radius = ctx.radius })
      stat = (M.lrt(M.fit(c2, {}), M.fit(c2, { excite = false })))
    end
    stats[b] = stat
    if stat >= stat_obs then ge = ge + 1 end
  end
  table.sort(stats)
  return (ge + 1) / (B + 1), stats
end

-- Likelihood-ratio test for "breaks beget breaks". Under the null both alphas sit on the
-- boundary (zero); by Self & Liang (1987) the statistic is then a 1/4:1/2:1/4 mixture of
-- chi-square with 0, 1 and 2 degrees of freedom (omega and ell vanish under the null, so the
-- mixture is only a rough guide: `validate` finds it raises far too many false alarms, so the
-- command line leads with the replay test and offers the bootstrap above).
function M.lrt(full, plain)
  local stat = max(0, 2 * (full.loglik - plain.loglik))
  local p = 0.5 * util.chi2_sf(stat, 1) + 0.25 * util.chi2_sf(stat, 2)
  if stat == 0 then p = 1 end
  return stat, p
end

return M
