-- Simulation study on synthetic towns with a known truth: parameter recovery and interval
-- coverage, the likelihood-ratio test's power and false-alarm rate, time-rescaling calibration,
-- three-year forecast skill against two baselines, and the value of the replacement plans.
local util = require("burstkin.util")
local input = require("burstkin.input")
local model = require("burstkin.model")
local fit = require("burstkin.fit")
local simulate = require("burstkin.simulate")
local forecast = require("burstkin.forecast")
local plan = require("burstkin.plan")
local diagnose = require("burstkin.diagnose")

local M = {}
local log, max = math.log, math.max

local function lgamma1(y) -- log(y!) for small integers
  local s = 0
  for i = 2, y do s = s + log(i) end
  return s
end

local function poisson_score(y, mu)
  mu = max(mu, 1e-9)
  return y * log(mu) - mu - lgamma1(y)
end

local function one_town(seed, size, truth, horizon)
  local rng = util.rng(seed)
  local town = simulate.town(rng, { nx = size, ny = size, seed = seed, truth = truth, future = horizon })
  local data = assert(input.parse(town.text))
  local ctx = model.build(data, { radius = 150 })
  return town, ctx
end

function M.run(opts, say)
  opts = opts or {}
  say = say or print
  local R = opts.reps or 30
  local R0 = opts.null_reps or 20
  local size = opts.size or 16
  local H = 3
  local seed0 = opts.seed or 2026
  local names = { "k", "gamma", "alpha_self", "alpha_nb", "omega", "ell", "beta:log(diameter/150)" }
  local cover, err = {}, {}
  for _, n in ipairs(names) do cover[n], err[n] = 0, {} end
  local covered_n = {}
  local lrt_reject, ks_bad_full, ks_bad_plain, replay_reject = 0, 0, 0, 0
  local score = { hawkes = 0, plain = 0, naive = 0 }
  local capture = { hawkes = 0, plain = 0, naive = 0 }
  local future_total = 0
  local avoided = { hawkes = 0, plain = 0, oldest = 0, history = 0 }
  local nbreaks = 0
  local t_start = util.clock()
  for r = 1, R do
    local town, ctx = one_town(seed0 + r, size, nil, H)
    nbreaks = nbreaks + ctx.nb
    local truth = town.truth_for(ctx)
    local full = fit.fit(ctx, {})
    local plain = fit.fit(ctx, { excite = false })
    local hess = fit.hessian(ctx, full.theta)
    local iv = fit.intervals(hess, 0.90)
    local tv = { k = truth.k, gamma = truth.gamma, alpha_self = truth.as, alpha_nb = truth.an,
      omega = truth.omega, ell = truth.ell, ["beta:log(diameter/150)"] = truth.beta[#truth.beta] }
    for _, row in ipairs(iv) do
      local t = tv[row.name]
      if t and row.lo then
        covered_n[row.name] = (covered_n[row.name] or 0) + 1
        if t >= row.lo and t <= row.hi then cover[row.name] = cover[row.name] + 1 end
        local e = (row.name == "gamma" or row.name:match("^beta")) and (row.est - t) or log(row.est / t)
        err[row.name][#err[row.name] + 1] = e
      end
    end
    local _, p = fit.lrt(full, plain)
    if p < 0.05 then lrt_reject = lrt_reject + 1 end
    if diagnose.cluster_check(ctx, plain.theta, 99, seed0 + r).p_upper <= 0.05 then replay_reject = replay_reject + 1 end
    local _, pk = diagnose.ks(ctx, full.theta)
    if pk < 0.05 then ks_bad_full = ks_bad_full + 1 end
    local _, pk2 = diagnose.ks(ctx, plain.theta)
    if pk2 < 0.05 then ks_bad_plain = ks_bad_plain + 1 end
    -- forecast skill on the truth's next three years
    local yfut = {}
    for i = 1, ctx.n do yfut[i] = 0 end
    for _, e in ipairs(town.future) do
      if e.t < ctx.T1 + H then yfut[e.pipe] = yfut[e.pipe] + 1 end
    end
    local Fm = forecast.climate_fn(ctx)
    local muH = forecast.expected(ctx, full.theta, H, Fm)
    local muP = forecast.expected(ctx, plain.theta, H, Fm)
    local past = {}
    for b = 1, ctx.nb do past[ctx.bp[b]] = (past[ctx.bp[b]] or 0) + 1 end
    local muN = {}
    local tot_rate, tot_km = 0, 0
    for i, pp in ipairs(ctx.data.pipes) do
      local yrs = max(ctx.e[i] - ctx.s[i], 0)
      tot_rate = tot_rate + (past[i] or 0); tot_km = tot_km + yrs * pp.length / 1000
    end
    local network_rate = tot_rate / max(tot_km, 1e-9)
    for i, pp in ipairs(ctx.data.pipes) do
      local alive = not pp.removed or pp.removed > ctx.T1
      local yrs = max(ctx.e[i] - ctx.s[i], 1e-9)
      -- the usual practice: each main's own break rate, shrunk a little toward the network's
      muN[i] = alive and H * ((past[i] or 0) + network_rate * pp.length / 1000) / (yrs + 1) or 0
    end
    local fut_n = 0
    for i = 1, ctx.n do
      fut_n = fut_n + yfut[i]
      score.hawkes = score.hawkes + poisson_score(yfut[i], muH[i])
      score.plain = score.plain + poisson_score(yfut[i], muP[i])
      score.naive = score.naive + poisson_score(yfut[i], muN[i])
    end
    future_total = future_total + fut_n
    local function top_capture(mu)
      local idx = {}
      for i = 1, ctx.n do idx[i] = i end
      table.sort(idx, function(a, b) if mu[a] ~= mu[b] then return mu[a] > mu[b] end return a < b end)
      local c = 0
      for q = 1, math.floor(ctx.n * 0.10) do c = c + yfut[idx[q]] end
      return c
    end
    capture.hawkes = capture.hawkes + top_capture(muH)
    capture.plain = capture.plain + top_capture(muP)
    capture.naive = capture.naive + top_capture(muN)
    -- replacement plans judged under the truth
    local items_true = plan.items(ctx, truth, { horizon = 10 })
    local benefit_true = {}
    local total_cost = 0
    for _, it in ipairs(items_true) do benefit_true[it.pipe] = it.benefit; total_cost = total_cost + it.cost end
    local budget = 0.05 * total_cost
    local ph = plan.plan(ctx, full.theta, { budget = budget, horizon = 10 })
    local pp = plan.plan(ctx, plain.theta, { budget = budget, horizon = 10 })
    local function value(items, set)
      local s = 0
      for _, k in ipairs(set) do s = s + benefit_true[items[k].pipe] end
      return s
    end
    avoided.hawkes = avoided.hawkes + value(ph.items, ph.chosen)
    avoided.plain = avoided.plain + value(pp.items, pp.chosen)
    avoided.oldest = avoided.oldest + value(ph.items, ph.oldest.set)
    avoided.history = avoided.history + value(ph.items, ph.history.set)
    if say and (r % 5 == 0 or r == R) then
      say(("  ... %d/%d towns (%.0f s)"):format(r, R, util.clock() - t_start))
    end
  end
  -- false alarms: towns where breaks do not beget breaks
  local null_reject, null_replay = 0, 0
  local null_truth = util.copy(simulate.TRUTH)
  null_truth.as, null_truth.an = 0, 0
  null_truth.c = null_truth.c + 0.6 -- similar number of breaks without the cascades
  for r = 1, R0 do
    local _, ctx = one_town(seed0 + 1000 + r, size, null_truth, 0)
    local full = fit.fit(ctx, {})
    local plain = fit.fit(ctx, { excite = false })
    local _, p = fit.lrt(full, plain)
    if p < 0.05 then null_reject = null_reject + 1 end
    if diagnose.cluster_check(ctx, plain.theta, 99, seed0 + 1000 + r).p_upper <= 0.05 then null_replay = null_replay + 1 end
  end
  local res = { R = R, R0 = R0, cover = cover, covered_n = covered_n, err = err, names = names,
    lrt_power = lrt_reject / R, lrt_size = R0 > 0 and null_reject / R0 or nil,
    replay_power = replay_reject / R, replay_size = R0 > 0 and null_replay / R0 or nil,
    ks_full = ks_bad_full / R, ks_plain = ks_bad_plain / R,
    score = score, capture = capture, future_total = future_total, avoided = avoided,
    breaks_per_town = nbreaks / R, seconds = util.clock() - t_start, pipes = nil }
  return res
end

return M
