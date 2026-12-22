-- Command line: argument checking and the text reports for each subcommand.
local util = require("burstkin.util")
local input = require("burstkin.input")
local model = require("burstkin.model")
local fit = require("burstkin.fit")
local diagnose = require("burstkin.diagnose")
local forecast = require("burstkin.forecast")
local plan = require("burstkin.plan")
local simulate = require("burstkin.simulate")
local report = require("burstkin.report")

local M = {}

M.USAGE = [[
burstkin: water-main breaks that beget breaks

usage: burstkin <command> [NETWORK_FILE] [options]

  fit       FILE [--boot 0]      fit the model; estimates with 90% intervals and the tests
                                 for whether breaks set off more breaks (--boot N adds a
                                 parametric-bootstrap likelihood-ratio test, N refits)
  check     FILE                 time-rescaling test, calibration by material and age, and
                                 a replay check of how clustered the breaks are
  forecast  FILE [--years 3] [--reps 400] [--top 12] [--svg OUT.svg]
                                 breaks expected per year and per main, with 90% bands
  watch     FILE --break PIPE [--date YYYY-MM-DD] [--days 30] [--top 10]
                                 after a new break: which nearby mains to survey first
  plan      FILE --budget DOLLARS [--years 10] [--material PE] [--draws 30] [--svg OUT.svg]
                                 which mains to replace for the most breaks avoided,
                                 counting the breaks each one would set off
  map       FILE                 text map of recorded breaks per km
  simulate  [--seed 1] [--size 20] [--out FILE]
                                 write a synthetic town with a known truth
  validate  [--reps 30] [--null 20] [--size 16] [--seed 2026]
                                 simulation study: recovery, coverage, skill, plan value
  bench                          timings on the example network
  help                           this text

common options: --radius 150 (neighbour radius in metres, 0-1000), --seed N
]]

local SPEC = {
  years = { "number", 0.1, 50 }, reps = { "integer", 2, 20000 }, top = { "integer", 1, 500 },
  svg = { "path" }, ["break"] = { "id" }, date = { "date" }, days = { "number", 1, 365 },
  budget = { "number", 1, 1e11 }, material = { "word" }, draws = { "integer", 0, 500 },
  seed = { "integer", 0, 2 ^ 31 }, size = { "integer", 4, 60 }, out = { "path" },
  null = { "integer", 0, 500 }, radius = { "number", 0, 1000 }, boot = { "integer", 0, 999 },
}

local function parse_args(args)
  local opts, pos = {}, {}
  local i = 1
  while i <= #args do
    local a = args[i]
    if #a > 4096 then return nil, "argument too long" end
    local name = a:match("^%-%-([%w%-]+)$")
    if name then
      local spec = SPEC[name]
      if not spec then return nil, "unknown option --" .. name end
      local v = args[i + 1]
      if v == nil then return nil, "--" .. name .. " needs a value" end
      local kind = spec[1]
      if kind == "number" or kind == "integer" then
        local n = tonumber(v)
        if not n or n ~= n then return nil, "--" .. name .. " must be a number" end
        if kind == "integer" and n ~= math.floor(n) then return nil, "--" .. name .. " must be a whole number" end
        if n < spec[2] or n > spec[3] then
          return nil, ("--%s must be between %g and %g"):format(name, spec[2], spec[3])
        end
        opts[name] = kind == "integer" and math.tointeger(n) or n
      elseif kind == "path" then
        if not v:match("^[%w_%-%./]+$") or v:find("..", 1, true) or v:sub(1, 1) == "/" or #v > 200 then
          return nil, "--" .. name .. " must be a relative path of letters, digits, _ - . / (no ..)"
        end
        opts[name] = v
      elseif kind == "id" then
        if not v:match("^[%w_%.%-]+$") or #v > 32 then return nil, "--" .. name .. " is not a valid pipe id" end
        opts[name] = v
      elseif kind == "word" then
        if not v:match("^%a[%w_]*$") or #v > 12 then return nil, "--" .. name .. " must be a material code" end
        opts[name] = v:upper()
      elseif kind == "date" then
        local t, e = input.date_to_time(v)
        if not t or #v ~= 10 then return nil, "--" .. name .. ": " .. (e or "use YYYY-MM-DD") end
        opts[name] = t
      end
      i = i + 2
    else
      pos[#pos + 1] = a
      i = i + 1
    end
  end
  return opts, pos
end
M.parse_args = parse_args

local function write_file(path, text, ext)
  if not path:match("%." .. ext .. "$") then return nil, "output file must end in ." .. ext end
  local f, err = io.open(path, "w")
  if not f then return nil, "cannot write " .. path .. ": " .. tostring(err) end
  f:write(text)
  f:close()
  return true
end

local function load(pos, opts, out)
  local path = pos[2]
  if not path then return nil, "this command needs a network file" end
  local data, err = input.load(path)
  if not data then return nil, err end
  for _, w in ipairs(data.warnings) do out("warning: " .. w) end
  local ok, ctx = pcall(model.build, data, { radius = opts.radius or 150 })
  if not ok then return nil, tostring(ctx):gsub("^.-:%d+: ", "") end
  if ctx.nb < 10 then return nil, "the record needs at least 10 breaks to fit the model" end
  return ctx
end

local function fmt(x, d)
  if x == nil then return "-" end
  if math.abs(x) >= 100 then return ("%.0f"):format(x) end
  return ("%." .. (d or 3) .. "g"):format(x)
end

local PRETTY = {
  k = "ageing shape k", c = "log base rate c", gamma = "stress effect gamma",
  alpha_self = "aftershocks on same main", alpha_nb = "aftershocks per neighbour (at 0 m)",
  ell = "neighbour reach (m)", omega = "aftershock decay (per year)",
}

local function fit_all(ctx)
  local full = fit.fit(ctx, {})
  local plainr = fit.fit(ctx, { excite = false })
  return full, plainr
end

local function cmd_fit(ctx, opts, out)
  local t0 = util.clock()
  local full, plainr = fit_all(ctx)
  local hess = fit.hessian(ctx, full.theta)
  local iv = fit.intervals(hess, 0.90)
  local th = full.theta
  out(("%d mains, %.1f km, %d breaks from %s to %s; %d neighbour pairs within %g m")
    :format(ctx.n, (function() local s = 0 for _, p in ipairs(ctx.data.pipes) do s = s + p.length end return s / 1000 end)(),
      ctx.nb, input.time_to_date(ctx.T0), input.time_to_date(ctx.T1 - 1 / 365), ctx.pairs.n, ctx.radius))
  out(("EM: %d iterations, %s, log-likelihood %.2f (never decreased)"):format(full.iterations,
    full.converged and "converged" or "NOT converged", full.loglik))
  out("")
  local rows = {}
  for _, r in ipairs(iv) do
    local label = PRETTY[r.name] or r.name:gsub("^beta:", "vs " .. ctx.data.materials[1] .. ": ")
    if r.name == "beta:log(diameter/150)" then label = "log(diameter/150)" end
    rows[#rows + 1] = { label, fmt(r.est), r.lo and (fmt(r.lo) .. " to " .. fmt(r.hi)) or "-" }
  end
  for _, l in ipairs(report.table({ "parameter", "estimate", "90% interval" }, rows, "lrl")) do out(l) end
  if not hess.cov then out("  (information matrix not positive definite: intervals unavailable)") end
  out("")
  local stat, p = fit.lrt(full, plainr)
  local cc = diagnose.cluster_check(ctx, plainr.theta, 199, opts.seed or 1)
  out(("Do breaks set off more breaks? %d breaks came within %d days and %d m of an earlier one;")
    :format(cc.observed, cc.days, cc.dist))
  out(("  199 replays without aftershocks gave %.0f-%.0f (90%%): replay test p = %.3f")
    :format(cc.lo, cc.hi, cc.p_upper))
  out(("  likelihood ratio %.1f (chi-bar mixture p = %s, which runs liberal; see README)")
    :format(stat, p < 1e-4 and "< 0.0001" or ("%.4f"):format(p)))
  if opts.boot and opts.boot > 0 then
    local pb = fit.bootstrap_lrt(ctx, plainr.theta, stat, opts.boot, opts.seed or 1)
    out(("  parametric bootstrap of the likelihood ratio (%d refits): p = %.3f"):format(opts.boot, pb))
  end
  local rho = model.spectral_radius(ctx, th)
  local mean_br = 0
  for i = 1, ctx.n do mean_br = mean_br + model.branching(ctx, th, i) end
  out(("Each break leaves %.2f more on average (cascade spectral radius %.2f: %s)"):format(mean_br / ctx.n, rho,
    rho < 1 and "cascades die out" or "UNSTABLE, check the data"))
  out(("Share of recorded breaks that were aftershocks: %.0f%%; median delay %.0f days")
    :format(100 * (1 - (function() local w = fit.estep(ctx, th) local s = 0 for _, x in ipairs(w) do s = s + x end return s / ctx.nb end)()),
      math.log(2) / th.omega * 365.25))
  out(("Plain ageing model (no aftershocks): k = %.2f, log-likelihood %.2f"):format(plainr.theta.k, plainr.loglik))
  out(("(%.1f s)"):format(util.clock() - t0))
  return 0
end

local function cmd_check(ctx, opts, out)
  local full, plainr = fit_all(ctx)
  local D1, p1 = diagnose.ks(ctx, full.theta)
  local D2, p2 = diagnose.ks(ctx, plainr.theta)
  out("Time-rescaling test (Kolmogorov-Smirnov on rescaled gaps; small p = misfit)")
  for _, l in ipairs(report.table({ "model", "KS D", "p" }, {
    { "breaks beget breaks", ("%.4f"):format(D1), ("%.3f"):format(p1) },
    { "plain ageing", ("%.4f"):format(D2), ("%.3g"):format(p2) } }, "lrr")) do out(l) end
  out("")
  out("Calibration: observed vs expected breaks in the record (Poisson z)")
  local rows = {}
  for _, r in ipairs(diagnose.calibration(ctx, full.theta)) do
    rows[#rows + 1] = { r.key, ("%.1f"):format(r.km), tostring(r.obs), ("%.1f"):format(r.exp), ("%+.2f"):format(r.z) }
  end
  for _, l in ipairs(report.table({ "group", "km", "observed", "expected", "z" }, rows, "lrrrr")) do out(l) end
  out("")
  local reps = opts.reps or 100
  local c1 = diagnose.cluster_check(ctx, full.theta, reps, opts.seed or 1)
  local c2 = diagnose.cluster_check(ctx, plainr.theta, reps, opts.seed or 1)
  out(("Clustering: breaks within %d days and %d m of an earlier break (%d replays of the record)"):format(c1.days, c1.dist, reps))
  for _, l in ipairs(report.table({ "model", "observed", "replays 5-95%", "p (replays >= observed)" }, {
    { "breaks beget breaks", tostring(c1.observed), ("%.0f-%.0f"):format(c1.lo, c1.hi), ("%.3f"):format(c1.p_upper) },
    { "plain ageing", tostring(c2.observed), ("%.0f-%.0f"):format(c2.lo, c2.hi), ("%.3f"):format(c2.p_upper) } }, "lrrr")) do out(l) end
  return 0
end

local function active_set(ctx)
  local a = {}
  for i, p in ipairs(ctx.data.pipes) do a[i] = not p.removed or p.removed > ctx.T1 end
  return a
end

local function cmd_forecast(ctx, opts, out)
  local full = fit.fit(ctx, {})
  local hess = fit.hessian(ctx, full.theta)
  local H = opts.years or 3
  local fc = forecast.forecast(ctx, full.theta, hess, { horizon = H, reps = opts.reps or 400, seed = opts.seed or 1 })
  out(("Breaks per year: record, then %g-year forecast from %d simulated futures (parameter uncertainty included)")
    :format(H, fc.reps))
  for _, l in ipairs(report.timeline(ctx, fc)) do out(l) end
  out(("  total over %g years: %.0f expected (90%%: %.0f-%.0f)"):format(H, fc.total_mean, fc.total_lo, fc.total_hi))
  out("")
  out("Chance of at least one break per main over the forecast, shaded by quantile:")
  for _, l in ipairs(report.text_map(ctx.data.pipes, fc.p_any, { active = active_set(ctx),
    fmt = function(x) return ("%.0f%%"):format(100 * x) end })) do out(l) end
  out("")
  local idx = {}
  for i = 1, ctx.n do idx[i] = i end
  table.sort(idx, function(a, b) if fc.mean[a] ~= fc.mean[b] then return fc.mean[a] > fc.mean[b] end return a < b end)
  local past = {}
  for b = 1, ctx.nb do past[ctx.bp[b]] = (past[ctx.bp[b]] or 0) + 1 end
  local rows = {}
  for q = 1, math.min(opts.top or 12, ctx.n) do
    local i = idx[q]
    local p = ctx.data.pipes[i]
    rows[#rows + 1] = { p.id, p.material, tostring(p.diameter), tostring(math.floor(p.installed)), ("%.0f"):format(p.length),
      tostring(past[i] or 0), ("%.2f"):format(fc.mean[i]), ("%.0f%%"):format(100 * fc.p_any[i]) }
  end
  out("Mains most likely to break:")
  for _, l in ipairs(report.table({ "main", "mat", "mm", "laid", "m", "past", "expected", "P(>=1)" }, rows, "llrrrrrr")) do out(l) end
  if opts.svg then
    local ok, err = write_file(opts.svg, report.svg(ctx, fc.mean, { heading = "BURSTKIN / FORECAST",
      lines = { ("%g-year forecast: %.0f breaks (90%% %.0f-%.0f)"):format(H, fc.total_mean, fc.total_lo, fc.total_hi),
        "line weight = expected breaks per main", "crosses = breaks in the last 2 years" } }), "svg")
    if not ok then out("error: " .. err); return 1 end
    out("wrote " .. opts.svg)
  end
  return 0
end

local function cmd_watch(ctx, opts, out)
  if not opts["break"] then out("error: watch needs --break PIPE"); return 2 end
  local p = ctx.data.by_id[opts["break"]]
  if not p then out("error: unknown pipe " .. opts["break"]); return 2 end
  local t0 = opts.date or ctx.T1
  if t0 < ctx.T0 then out("error: --date is before the record starts"); return 2 end
  if p.removed and p.removed <= t0 then out("error: that main was removed before this date"); return 2 end
  local full = fit.fit(ctx, {})
  local days = opts.days or 30
  local rows_all = forecast.watch(ctx, full.theta, p.index, t0, days)
  out(("New break on %s (%s, %d mm, laid %d) on %s: risk over the next %g days"):format(p.id, p.material, p.diameter,
    math.floor(p.installed), input.time_to_date(t0), days))
  local rows = {}
  local tot = 0
  for _, r in ipairs(rows_all) do tot = tot + r.extra end
  for q = 1, math.min(opts.top or 10, #rows_all) do
    local r = rows_all[q]
    local pp = ctx.data.pipes[r.pipe]
    local d = 0
    if r.pipe ~= p.index then
      for _, e in ipairs(ctx.nbrs[p.index]) do if e.j == r.pipe then d = e.d end end
    end
    rows[#rows + 1] = { pp.id, pp.material, ("%.0f"):format(d), ("%.1f%%"):format(100 * r.p_before),
      ("%.1f%%"):format(100 * r.p_after), ("x%.1f"):format(r.ratio) }
  end
  for _, l in ipairs(report.table({ "main", "mat", "dist m", "P(break) before", "after", "risk" }, rows, "llrrrr")) do out(l) end
  out(("Expected follow-on breaks within %g days: %.2f (including later generations)"):format(days, tot))
  return 0
end

local function cmd_plan(ctx, opts, out)
  if not opts.budget then out("error: plan needs --budget DOLLARS"); return 2 end
  local full = fit.fit(ctx, {})
  local plainr = fit.fit(ctx, { excite = false })
  local H = opts.years or 10
  if H < 1 then out("error: --years must be at least 1 for a plan"); return 2 end
  local po = { budget = opts.budget, horizon = H, material = opts.material }
  local ok, res = pcall(plan.plan, ctx, full.theta, po)
  if not ok then out("error: " .. tostring(res):gsub("^.-:%d+: ", "")); return 1 end
  local okp, resp = pcall(plan.plan, ctx, plainr.theta, po)
  local items = res.items
  out(("Budget $%s over %g years: %d mains chosen, $%s spent (exact: %s, %d nodes)"):format(
    ("%.0f"):format(opts.budget), H, #res.chosen, ("%.0f"):format(res.spent),
    res.info.capped and "node cap hit, best found" or "proven optimal", res.info.nodes))
  out(("Expected breaks in the next %g years with no replacements: %.0f"):format(H, res.total_before))
  -- judge every plan under the fitted model
  local benefit = {}
  for _, it in ipairs(items) do benefit[it.pipe] = it.benefit end
  local function val(its, set)
    local s = 0
    for _, k in ipairs(set) do s = s + benefit[its[k].pipe] end
    return s
  end
  local rows = {
    { "cascade-aware plan (this tool)", ("%.1f"):format(res.value), ("%.0f"):format(res.spent) },
  }
  if okp then
    rows[#rows + 1] = { "plan from a plain ageing model", ("%.1f"):format(val(resp.items, resp.chosen)), ("%.0f"):format(resp.spent) }
  end
  rows[#rows + 1] = { "oldest mains first", ("%.1f"):format(res.oldest.value), ("%.0f"):format(res.oldest.spent) }
  rows[#rows + 1] = { "most breaks per km first", ("%.1f"):format(res.history.value), ("%.0f"):format(res.history.spent) }
  out("Breaks avoided over the horizon, all judged by the fitted model:")
  for _, l in ipairs(report.table({ "rule", "avoided", "spent $" }, rows, "lrr")) do out(l) end
  -- stability under parameter uncertainty
  local nd = opts.draws or 30
  local freq = {}
  if nd > 0 then
    local hess = fit.hessian(ctx, full.theta)
    local draws = forecast.param_draws(ctx, full.theta, hess, nd, util.rng(opts.seed or 1))
    local chosen_pipes = {}
    for _, k in ipairs(res.chosen) do chosen_pipes[#chosen_pipes + 1] = items[k].pipe end
    local okd, f, a = pcall(plan.stability, ctx, draws, po, chosen_pipes)
    if okd then
      freq = f
      out(("Under %d parameter draws the chosen plan avoids %.1f breaks (90%%: %.1f-%.1f)")
        :format(nd, util.quantile(a, 0.5), util.quantile(a, 0.05), util.quantile(a, 0.95)))
    end
  end
  out("")
  local sel = {}
  for _, k in ipairs(res.chosen) do sel[#sel + 1] = items[k] end
  table.sort(sel, function(a, b) return a.benefit / a.cost > b.benefit / b.cost end)
  local past = {}
  for b = 1, ctx.nb do past[ctx.bp[b]] = (past[ctx.bp[b]] or 0) + 1 end
  local trows = {}
  for q = 1, math.min(opts.top or 15, #sel) do
    local it = sel[q]
    local p = ctx.data.pipes[it.pipe]
    trows[#trows + 1] = { p.id, p.material, tostring(math.floor(p.installed)), tostring(past[it.pipe] or 0),
      ("%.2f"):format(it.own), ("x%.2f"):format(it.v), ("%.2f"):format(it.benefit), ("%.0f"):format(it.cost),
      freq[it.pipe] and ("%.0f%%"):format(100 * freq[it.pipe]) or (nd > 0 and "0%" or "-") }
  end
  out("Chosen mains (best value first). 'cascade' = breaks one break sets off in total, itself included:")
  for _, l in ipairs(report.table({ "main", "mat", "laid", "past", "own", "cascade", "avoided", "cost $", "chosen in draws" },
    trows, "llrrrrrrr")) do out(l) end
  if #sel > #trows then out(("  ... and %d more"):format(#sel - #trows)) end
  local marks = {}
  for _, it in ipairs(sel) do marks[it.pipe] = "R" end
  out("")
  out("Map: R = replace; other mains shaded by breaks avoided per dollar if replaced")
  local vals = {}
  for _, it in ipairs(items) do vals[it.pipe] = it.benefit / it.cost end
  for _, l in ipairs(report.text_map(ctx.data.pipes, vals, { marks = marks, active = active_set(ctx),
    fmt = function(x) return ("%.2g/M$"):format(x * 1e6) end })) do out(l) end
  if opts.svg then
    local chosen = {}
    for _, it in ipairs(sel) do chosen[it.pipe] = true end
    local okw, err = write_file(opts.svg, report.svg(ctx, vals, { chosen = chosen, heading = "BURSTKIN / RENEWAL PLAN",
      lines = { ("budget $%.2fM, %g years: %.1f breaks avoided"):format(opts.budget / 1e6, H, res.value),
        "double-ruled gold = replace", "line weight = breaks avoided per dollar" } }), "svg")
    if not okw then out("error: " .. err); return 1 end
    out("wrote " .. opts.svg)
  end
  return 0
end

local function cmd_map(ctx, _, out)
  local per = {}
  for b = 1, ctx.nb do per[ctx.bp[b]] = (per[ctx.bp[b]] or 0) + 1 end
  local vals = {}
  for i, p in ipairs(ctx.data.pipes) do vals[i] = (per[i] or 0) / (p.length / 1000) end
  out(("Recorded breaks per km, %s to %s (blank = removed):"):format(input.time_to_date(ctx.T0), input.time_to_date(ctx.T1 - 1 / 365)))
  for _, l in ipairs(report.text_map(ctx.data.pipes, vals, { fmt = function(x) return ("%.1f/km"):format(x) end })) do out(l) end
  local mats = {}
  for i, p in ipairs(ctx.data.pipes) do
    local m = mats[p.material] or { km = 0, n = 0, yrs = 0 }
    mats[p.material] = m
    m.km = m.km + p.length / 1000
    m.n = m.n + (per[i] or 0)
    m.yrs = m.yrs + (p.length / 1000) * math.max(0, ctx.e[i] - ctx.s[i])
  end
  local rows = {}
  for _, name in ipairs(ctx.data.materials) do
    local m = mats[name]
    rows[#rows + 1] = { name, ("%.1f"):format(m.km), tostring(m.n), ("%.1f"):format(100 * m.n / math.max(m.yrs, 1e-9)) }
  end
  out("")
  for _, l in ipairs(report.table({ "material", "km", "breaks", "per 100 km per year" }, rows, "lrrr")) do out(l) end
  return 0
end

local function cmd_simulate(opts, out)
  local seed = opts.seed or 1
  local size = opts.size or 20
  local town = simulate.town(util.rng(seed), { nx = size, ny = size, seed = seed })
  if opts.out then
    local ok, err = write_file(opts.out, town.text, "net")
    if not ok then out("error: " .. err); return 1 end
    out(("wrote %s: %d mains, %d breaks"):format(opts.out, #town.pipes, #town.recorded))
  else
    out(town.text)
  end
  return 0
end

local function cmd_validate(opts, out)
  local validate = require("burstkin.validate")
  local r = validate.run({ reps = opts.reps or 30, null_reps = opts.null or 20, size = opts.size or 16,
    seed = opts.seed or 2026 }, out)
  out("")
  out(("Simulation study: %d synthetic towns (%.0f breaks each on average), %d without aftershocks; %.0f s")
    :format(r.R, r.breaks_per_town, r.R0, r.seconds))
  local rows = {}
  for _, n in ipairs(r.names) do
    local e = r.err[n]
    table.sort(e)
    local bias, rmse = 0, 0
    for _, x in ipairs(e) do bias = bias + x; rmse = rmse + x * x end
    if #e > 0 then bias, rmse = bias / #e, math.sqrt(rmse / #e) end
    local cn = r.covered_n[n] or 0
    rows[#rows + 1] = { PRETTY[n] or n, ("%d/%d"):format(r.cover[n], cn),
      cn > 0 and ("%.0f%%"):format(100 * r.cover[n] / cn) or "-", ("%+.3f"):format(bias), ("%.3f"):format(rmse) }
  end
  out("Parameter recovery (log scale for positive parameters):")
  for _, l in ipairs(report.table({ "parameter", "90% CI covers", "rate", "bias", "RMSE" }, rows, "lrrrr")) do out(l) end
  out("")
  out(("Replay test for aftershocks (99 replays): power %.0f%%; false alarms %s at the 5%% level")
    :format(100 * r.replay_power, r.replay_size and ("%.0f%%"):format(100 * r.replay_size) or "-"))
  out(("Likelihood ratio with the chi-bar mixture: power %.0f%%; false alarms %s at the 5%% level")
    :format(100 * r.lrt_power, r.lrt_size and ("%.0f%%"):format(100 * r.lrt_size) or "-"))
  out(("Time-rescaling KS rejects at 5%%: %.0f%% of fitted models vs %.0f%% of plain ageing models")
    :format(100 * r.ks_full, 100 * r.ks_plain))
  out("")
  out(("Three-year forecasts of each main (%d future breaks in all):"):format(r.future_total))
  local frows = {
    { "breaks beget breaks (this tool)", ("%.1f"):format(r.score.hawkes), ("%.0f%%"):format(100 * r.capture.hawkes / math.max(1, r.future_total)) },
    { "plain ageing model", ("%.1f"):format(r.score.plain), ("%.0f%%"):format(100 * r.capture.plain / math.max(1, r.future_total)) },
    { "each main's own break rate", ("%.1f"):format(r.score.naive), ("%.0f%%"):format(100 * r.capture.naive / math.max(1, r.future_total)) },
  }
  for _, l in ipairs(report.table({ "forecast", "Poisson log score (higher is better)", "breaks on top 10% of mains" }, frows, "lrr")) do out(l) end
  out("")
  out("Replacement plans at 5% of network value over 10 years, judged by the true model:")
  local prows = {
    { "cascade-aware plan (this tool)", ("%.1f"):format(r.avoided.hawkes / r.R) },
    { "plan from a plain ageing model", ("%.1f"):format(r.avoided.plain / r.R) },
    { "oldest mains first", ("%.1f"):format(r.avoided.oldest / r.R) },
    { "most breaks per km first", ("%.1f"):format(r.avoided.history / r.R) },
  }
  for _, l in ipairs(report.table({ "rule", "breaks avoided per town" }, prows, "lr")) do out(l) end
  return 0
end

local function cmd_bench(opts, out)
  local town = simulate.town(util.rng(opts.seed or 7), { nx = 20, ny = 20, seed = 7 })
  local data = assert(input.parse(town.text))
  local function time(label, f)
    local t = util.clock()
    local r = f()
    out(("  %-44s %8.3f s"):format(label, util.clock() - t))
    return r
  end
  out(("Example-sized town: %d mains, %d breaks"):format(#data.pipes, #data.breaks))
  time("parse network file", function() return input.parse(town.text) end)
  local ctx = time("build model (neighbours, cells, pairs)", function() return model.build(data, { radius = 150 }) end)
  time("log-likelihood x 100", function() for _ = 1, 100 do model.loglik(ctx, town.truth_for(ctx)) end end)
  local full = time("EM fit (breaks beget breaks)", function() return fit.fit(ctx, {}) end)
  time("fit plain ageing model", function() return fit.fit(ctx, { excite = false }) end)
  local hess = time("observed information (numerical Hessian)", function() return fit.hessian(ctx, full.theta) end)
  time("forecast, 400 futures x 3 years", function() return forecast.forecast(ctx, full.theta, hess, { horizon = 3, reps = 400 }) end)
  time("time-rescaling KS test", function() return diagnose.ks(ctx, full.theta) end)
  local total = 0
  for _, p in ipairs(ctx.data.pipes) do total = total + p.length * input.cost_per_m(ctx.data, p.diameter) end
  time("exact replacement plan (5% budget)", function() return plan.plan(ctx, full.theta, { budget = 0.05 * total, horizon = 10 }) end)
  return 0
end

function M.main(args, out)
  out = out or print
  local opts, pos = parse_args(args)
  if not opts then out("error: " .. pos); out("try: burstkin help"); return 2 end
  local cmd = pos[1]
  if cmd == nil or cmd == "help" or cmd == "--help" then out(M.USAGE); return 0 end
  local handlers = { fit = cmd_fit, check = cmd_check, forecast = cmd_forecast, watch = cmd_watch,
    plan = cmd_plan, map = cmd_map }
  local ok, code
  if handlers[cmd] then
    local ctx, err = load(pos, opts, out)
    if not ctx then out("error: " .. err); return 1 end
    ok, code = pcall(handlers[cmd], ctx, opts, out)
  elseif cmd == "simulate" then ok, code = pcall(cmd_simulate, opts, out)
  elseif cmd == "validate" then ok, code = pcall(cmd_validate, opts, out)
  elseif cmd == "bench" then ok, code = pcall(cmd_bench, opts, out)
  else
    out("error: unknown command '" .. tostring(cmd):sub(1, 30) .. "'"); out("try: burstkin help"); return 2
  end
  if not ok then
    out("error: " .. tostring(code):gsub("^.-:%d+: ", ""))
    return 1
  end
  return code
end

return M
