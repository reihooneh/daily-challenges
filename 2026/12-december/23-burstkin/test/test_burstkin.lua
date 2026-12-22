-- Tests: every numerical piece against an independent answer (closed forms, quadrature, brute
-- force), plus property tests and fuzzing of everything that reads input.
-- run: lua5.4 test/test_burstkin.lua   (or python3 tools/lua.py test/test_burstkin.lua)
local dir = (arg and arg[0] or ""):match("^(.*)[/\\]test[/\\]") or "."
package.path = dir .. "/?.lua;" .. package.path

local util = require("burstkin.util")
local input = require("burstkin.input")
local network = require("burstkin.network")
local model = require("burstkin.model")
local fit = require("burstkin.fit")
local simulate = require("burstkin.simulate")
local forecast = require("burstkin.forecast")
local plan = require("burstkin.plan")
local diagnose = require("burstkin.diagnose")
local cli = require("burstkin.cli")

local passed, failed = 0, 0
local function test(name, f)
  local ok, err = pcall(f)
  if ok then passed = passed + 1; print("ok   " .. name)
  else failed = failed + 1; print("FAIL " .. name .. "\n     " .. tostring(err)) end
end
local function near(a, b, tol, what)
  if not (math.abs(a - b) <= tol) then
    error(("%s: %.12g vs %.12g (tol %g)"):format(what or "values differ", a, b, tol), 2)
  end
end
local function check(c, msg) if not c then error(msg or "check failed", 2) end end

-- Simpson's rule on [a, b] with n (even) panels.
local function simpson(f, a, b, n)
  n = n or 2000
  local h = (b - a) / n
  local s = f(a) + f(b)
  for i = 1, n - 1 do s = s + ((i % 2 == 1) and 4 or 2) * f(a + i * h) end
  return s * h / 3
end

-- A small hand-made network: a T junction, a parallel main and a removed one.
local SMALL = [[
window 2015-01 2019-12
stress 2015-01 1.0
stress 2015-02 -0.5
stress 2016-07 2.0
pipe A 0 0 100 0 CI 150 1950
pipe B 100 0 200 0 CI 100 1965
pipe C 100 0 100 80 PVC 150 1990
pipe D 0 60 100 60 AC 200 1958 removed=2018-03
pipe E 0 400 100 400 PVC 100 2016
break 2015-03-02 A
break 2015-03-20 B
break 2015-04-01 A
break 2016-07-15 D
break 2016-08-01 C
break 2017-01-09 A
break 2017-01-10 B
break 2018-01-05 D
break 2019-05-05 C
break 2019-06-01 E
break 2019-06-20 A
break 2019-11-30 B
]]

local function small_ctx(radius)
  local data = assert(input.parse(SMALL))
  return model.build(data, { radius = radius or 100 }), data
end

local function small_theta(ctx)
  local th = model.default_theta(ctx)
  th.k, th.c, th.gamma, th.as, th.an, th.omega, th.ell = 1.4, -1.5, 0.3, 0.25, 0.1, 5, 40
  for i = 1, ctx.ncov do th.beta[i] = 0.1 * i - 0.2 end
  return th
end

------------------------------------------------------------------------------- utilities
test("rng: uniform mean and variance", function()
  local r = util.rng(1)
  local n, s, s2 = 200000, 0, 0
  for _ = 1, n do local u = r:uniform(); check(u > 0 and u < 1); s = s + u; s2 = s2 + u * u end
  near(s / n, 0.5, 0.004); near(s2 / n - (s / n) ^ 2, 1 / 12, 0.002)
end)

test("rng: Poisson mean and variance, small and large means", function()
  local r = util.rng(2)
  for _, mean in ipairs({ 0.3, 4, 55, 400 }) do
    local n, s, s2 = 40000, 0, 0
    for _ = 1, n do local k = r:poisson(mean); s = s + k; s2 = s2 + k * k end
    local m, v = s / n, s2 / n - (s / n) ^ 2
    near(m, mean, 5 * math.sqrt(mean / n), "mean " .. mean)
    near(v / mean, 1, 0.05, "variance/mean " .. mean)
  end
end)

test("rng: normal moments and reproducibility", function()
  local r = util.rng(3)
  local n, s, s2, s4 = 100000, 0, 0, 0
  for _ = 1, n do local z = r:normal(); s = s + z; s2 = s2 + z * z; s4 = s4 + z ^ 4 end
  near(s / n, 0, 0.015); near(s2 / n, 1, 0.02); near(s4 / n, 3, 0.1)
  local a, b = util.rng(99), util.rng(99)
  for _ = 1, 100 do check(a:next64() == b:next64()) end
end)

test("special functions against tabulated values", function()
  near(util.erfc(0), 1, 1e-7); near(util.erfc(1), 0.157299207050285, 2e-7)
  near(util.erfc(-0.5), 1.520499877813047, 2e-7)
  near(util.normal_cdf(1.959963984540054), 0.975, 1e-7)
  for _, p in ipairs({ 1e-6, 0.01, 0.3, 0.5, 0.9, 0.999 }) do
    near(util.normal_cdf(util.normal_quantile(p)), p, 1e-7 * math.max(1, p * 10), "quantile " .. p)
  end
  near(util.chi2_sf(3.841458820694124, 1), 0.05, 1e-6)
  near(util.chi2_sf(5.991464547107979, 2), 0.05, 1e-12)
  near(util.kolmogorov_sf(1.3580986393225505), 0.05, 1e-6)
end)

test("Cholesky solve and SPD inverse against Gaussian elimination", function()
  local r = util.rng(4)
  for _ = 1, 30 do
    local n = r:int(7)
    local B = util.zeros(n)
    for i = 1, n do for j = 1, n do B[i][j] = r:normal() end end
    local A = util.zeros(n)
    for i = 1, n do for j = 1, n do
      local s = (i == j) and 0.5 or 0
      for k = 1, n do s = s + B[i][k] * B[j][k] end
      A[i][j] = s
    end end
    local b = {}
    for i = 1, n do b[i] = r:normal() end
    local x1 = util.chol_solve(util.cholesky(A), b)
    local x2 = util.gauss_solve(A, b)
    for i = 1, n do near(x1[i], x2[i], 1e-8) end
    local inv = util.spd_inverse(A)
    for i = 1, n do for j = 1, n do
      local s = 0
      for k = 1, n do s = s + A[i][k] * inv[k][j] end
      near(s, (i == j) and 1 or 0, 1e-8)
    end end
  end
  check(util.cholesky({ { 1, 2 }, { 2, 1 } }) == nil, "indefinite matrix must be rejected")
end)

test("golden-section maximisation", function()
  local x, fx = util.golden_max(function(t) return -(t - 1.234) ^ 2 + 7 end, -5, 5, 1e-9)
  near(x, 1.234, 1e-6); near(fx, 7, 1e-10)
end)

test("parabolic step never goes downhill and finds a quadratic's peak", function()
  local f = function(x) return -(x - 0.3) ^ 2 end
  local x, fx = util.parabolic_max(f, 0, 0.1, -5, 5)
  near(x, 0.3, 1e-12); near(fx, 0, 1e-12)
  local r = util.rng(31)
  for _ = 1, 200 do
    local a, b = r:normal(), r:uniform() * 3
    local g = function(t) return math.sin(a * t) - b * t * t end
    local x0 = r:normal()
    local _, gx = util.parabolic_max(g, x0, 0.05, -10, 10)
    check(gx >= g(x0), "parabolic step decreased the objective")
  end
end)

test("KS test is calibrated on uniforms and rejects non-uniform values", function()
  local r = util.rng(5)
  local rej = 0
  for _ = 1, 400 do
    local u = {}
    for i = 1, 100 do u[i] = r:uniform() end
    local _, p = util.ks_uniform(u)
    if p < 0.05 then rej = rej + 1 end
  end
  check(rej >= 8 and rej <= 36, "false rejection count " .. rej)
  local u = {}
  for i = 1, 100 do u[i] = r:uniform() ^ 2 end
  local _, p = util.ks_uniform(u)
  check(p < 0.01, "should reject u^2")
end)

------------------------------------------------------------------------------- geometry
test("segment distance against dense sampling", function()
  local r = util.rng(6)
  for _ = 1, 300 do
    local s = {}
    for i = 1, 8 do s[i] = (r:uniform() - 0.5) * 200 end
    local d = network.seg_seg(table.unpack(s))
    local best = math.huge
    for i = 0, 60 do
      local t = i / 60
      local px, py = s[1] + t * (s[3] - s[1]), s[2] + t * (s[4] - s[2])
      best = math.min(best, network.point_seg(px, py, s[5], s[6], s[7], s[8]))
    end
    check(d <= best + 1e-9, "distance larger than a sampled pair")
    check(best - d <= 200 / 60 + 1e-9, "distance too small")
  end
  near(network.seg_seg(0, 0, 10, 10, 0, 10, 10, 0), 0, 1e-12, "crossing segments")
  near(network.seg_seg(0, 0, 10, 0, 0, 3, 10, 3), 3, 1e-12, "parallel segments")
end)

test("spatial-hash neighbours equal brute force", function()
  local r = util.rng(7)
  local pipes = {}
  for i = 1, 150 do
    local x, y = r:uniform() * 1500, r:uniform() * 1500
    local a = r:uniform() * 2 * math.pi
    local L = 20 + r:uniform() * 180
    pipes[i] = { id = "p" .. i, x1 = x, y1 = y, x2 = x + L * math.cos(a), y2 = y + L * math.sin(a) }
  end
  for _, R in ipairs({ 0, 25, 120 }) do
    local a, b = network.neighbours(pipes, R), network.neighbours_brute(pipes, R)
    for i = 1, #pipes do
      check(#a[i] == #b[i], ("pipe %d radius %g: %d vs %d"):format(i, R, #a[i], #b[i]))
      for k = 1, #a[i] do check(a[i][k].j == b[i][k].j); near(a[i][k].d, b[i][k].d, 1e-9) end
    end
  end
end)

------------------------------------------------------------------------------- input
test("dates map to month cells and back", function()
  local t = input.date_to_time("2020-02-29")
  check(t > 2020 + 1 / 12 and t < 2020 + 2 / 12)
  check(input.time_to_date(t) == "2020-02-29")
  check(input.date_to_time("2021-02-29") == nil, "not a leap year")
  check(input.date_to_time("2021-13-01") == nil)
  check(input.date_to_time("21-01-01") == nil)
  local r = util.rng(8)
  for _ = 1, 500 do
    local y, m = 1900 + r:int(200), r:int(12)
    local d = r:int(input.days_in_month(y, m))
    local s = ("%04d-%02d-%02d"):format(y, m, d)
    check(input.time_to_date(input.date_to_time(s)) == s, s)
  end
end)

test("parser reads the small network", function()
  local ctx, data = small_ctx()
  check(#data.pipes == 5 and #data.breaks == 12)
  check(data.materials[1] == "CI", "most common material is the reference")
  check(data.by_id.D.removed and data.months == 60)
  check(data.F[1] == 1.0 and data.F[2] == -0.5 and data.F[19] == 2.0 and data.F[3] == 0)
  near(data.by_id.A.length, 100, 1e-12)
  check(ctx.nb == 12)
end)

test("parser rejects bad input with a line number", function()
  local bad = {
    "window 2015-01",
    "window 2015-01 2015-06\npipe A 0 0 1 0 CI 100 1950",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI 100 1950\npipe A 0 0 10 0 CI 100 1950",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI 10 1950",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI 100 1950\nbreak 2016-01-01 Z",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI 100 2017\nbreak 2015-06-01 A",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI 100 1950 removed=2016-01\nbreak 2017-06-01 A",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI nan 1950",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI inf 1950",
    "window 2015-01 2019-12\npipe A 0 0 1e99 0 CI 100 1950",
    "window 2015-01 2019-12\npipe A;rm 0 0 10 0 CI 100 1950",
    "window 2015-01 2019-12\nexec os.exit()",
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI 100 1950 colour=red",
    "window 2015-01 2019-12\nstress 2015-01 1e9",
    "window 2015-01 2019-12\nstress 2015-01 1\nstress 2015-01 2",
    "window 2015-01 2019-12\npipe A 0 0 0 0 CI 100 1950",
    "pipe A 0 0 10 0 CI 100 1950",
    "window 2015-01 2019-12\n" .. string.rep("x", 2000),
    "window 2015-01 2019-12\npipe A 0 0 10 0 CI 100 1950\0",
  }
  for i, text in ipairs(bad) do
    local ok, d, err = pcall(input.parse, text)
    check(ok, "parser raised on case " .. i)
    check(d == nil and type(err) == "string", "case " .. i .. " was accepted")
  end
end)

test("fuzz: random and mutated input never crashes the parser", function()
  local r = util.rng(9)
  local alphabet = "abcdefgpikrsw0123456789 -.=#\n\t\r:/_;()'\"\\"
  for _ = 1, 1500 do
    local n = r:int(300)
    local t = {}
    for i = 1, n do local k = r:int(#alphabet); t[i] = alphabet:sub(k, k) end
    local ok = pcall(input.parse, table.concat(t))
    check(ok, "random text raised an error")
  end
  for _ = 1, 1500 do
    local s = SMALL
    for _ = 1, r:int(4) do
      local pos = r:int(#s)
      local op = r:int(3)
      if op == 1 then s = s:sub(1, pos - 1) .. s:sub(pos + 1)
      elseif op == 2 then local k = r:int(#alphabet); s = s:sub(1, pos) .. alphabet:sub(k, k) .. s:sub(pos + 1)
      else s = s:sub(1, pos) .. s:sub(pos, pos + r:int(20)) .. s:sub(pos + 1) end
    end
    local ok, data = pcall(input.parse, s)
    check(ok, "mutated text raised an error")
    if data and #data.breaks > 0 then
      local okb = pcall(model.build, data, { radius = 100 })
      check(okb, "model.build raised on a parsed file")
    end
  end
end)

test("file reading: directories and missing files are refused", function()
  local d, err = input.read_file(".")
  check(d == nil and err, "a directory must be refused")
  d, err = input.read_file("no/such/file.net")
  check(d == nil and err)
  d = input.read_file("")
  check(d == nil)
end)

------------------------------------------------------------------------------- likelihood
test("excitation kernel mass S matches quadrature", function()
  for _, c in ipairs({ { 5, 2000.3, 2000, 2003 }, { 0.7, 2001, 2002.5, 2010 }, { 40, 2005, 2001, 2005.01 } }) do
    local omega, tj, s, e = table.unpack(c)
    local q = simpson(function(t) return t >= tj and omega * math.exp(-omega * (t - tj)) or 0 end,
      math.max(s, tj), e, 20000)
    near(model.S(omega, tj, s, e), q, 1e-7)
  end
  check(model.S(3, 2010, 2000, 2009) == 0)
end)

test("baseline exposure equals the integral of the rate (Simpson, per pipe)", function()
  local ctx, data = small_ctx()
  for _, k in ipairs({ 0.6, 1, 1.9 }) do
    local th = small_theta(ctx); th.k = k; th.excite = false
    local base = model.expected_per_pipe(ctx, th)
    local total = 0
    for i, p in ipairs(data.pipes) do
      local q = 0
      for m = 1, ctx.months do
        local a = math.max(ctx.T0 + (m - 1) / 12, ctx.s[i])
        local b = math.min(ctx.T0 + m / 12, ctx.e[i])
        if b > a then
          local eta = model.eta_group(th, ctx.x[i]) + th.gamma * ctx.F[m]
          q = q + simpson(function(t)
            local age = t - p.installed + model.A0
            return p.length / 1000 * k * age ^ (k - 1) * math.exp(eta)
          end, a, b, 40)
        end
      end
      near(base[i], q, 1e-7 * math.max(1, q), "pipe " .. p.id .. " k " .. k)
      total = total + q
    end
    local _, base_int = model.loglik(ctx, th)
    near(base_int, total, 1e-7 * total, "network total")
  end
end)

test("log-likelihood matches a brute-force evaluation", function()
  local ctx, data = small_ctx()
  local th = small_theta(ctx)
  -- brute force: intensity from scratch at each break; compensator by quadrature per pipe
  local ll = 0
  local function lambda(i, t, strict_before, month)
    local p = data.pipes[i]
    local m = month or math.min(ctx.months, math.floor((t - ctx.T0) * 12) + 1)
    local mu = p.length / 1000 * th.k * (t - p.installed + model.A0) ^ (th.k - 1) *
      math.exp(model.eta_group(th, ctx.x[i]) + th.gamma * ctx.F[m])
    local s = mu
    for b = 1, strict_before do
      local pj = ctx.bp[b]
      local dt = t - ctx.bt[b]
      if dt >= 0 then
        local phi
        if pj == i then phi = th.as else
          local q = data.pipes[pj]
          local d = network.seg_seg(p.x1, p.y1, p.x2, p.y2, q.x1, q.y1, q.x2, q.y2)
          phi = d <= ctx.radius and th.an * math.exp(-d / th.ell) or 0
        end
        s = s + phi * th.omega * math.exp(-th.omega * dt)
      end
    end
    return s
  end
  for b = 1, ctx.nb do ll = ll + math.log(lambda(ctx.bp[b], ctx.bt[b], b - 1)) end
  local comp = 0
  for i = 1, #data.pipes do
    -- integrate month by month, splitting at break times so the kernel jumps are exact
    for m = 1, ctx.months do
      local a = math.max(ctx.T0 + (m - 1) / 12, ctx.s[i])
      local b = math.min(ctx.T0 + m / 12, ctx.e[i])
      if b > a then
        local cuts = { a }
        for q = 1, ctx.nb do if ctx.bt[q] > a and ctx.bt[q] < b then cuts[#cuts + 1] = ctx.bt[q] end end
        cuts[#cuts + 1] = b
        table.sort(cuts)
        for c = 1, #cuts - 1 do
          -- the set of parents is fixed inside a piece (decided at its midpoint), so the
          -- jump at a break time never leaks into Simpson's endpoint values
          local mid = (cuts[c] + cuts[c + 1]) / 2
          local nb = 0
          for q = 1, ctx.nb do if ctx.bt[q] < mid then nb = q end end
          comp = comp + simpson(function(t) return lambda(i, t, nb, m) end, cuts[c], cuts[c + 1], 60)
        end
      end
    end
  end
  local want = ll - comp + model.log_prior(th)
  near(model.loglik(ctx, th), want, 1e-5 * math.abs(want))
end)

test("EM never decreases the likelihood and ends at a stationary point", function()
  local town = simulate.town(util.rng(11), { nx = 10, ny = 10 })
  local ctx = model.build(assert(input.parse(town.text)), { radius = 150 })
  local r = fit.fit(ctx, { tol = 1e-10 })
  for i = 2, #r.trace do check(r.trace[i] >= r.trace[i - 1] - 1e-7, "EM step decreased the likelihood") end
  -- every partial derivative (unconstrained scale) is close to zero at the optimum
  local u, names = fit.pack(ctx, r.theta)
  for i = 1, #u do
    local h = 1e-5
    local up, dn = util.copy(u), util.copy(u)
    up[i], dn[i] = u[i] + h, u[i] - h
    local g = (model.loglik(ctx, fit.unpack(ctx, r.theta, up, names)) - model.loglik(ctx, fit.unpack(ctx, r.theta, dn, names))) / (2 * h)
    check(math.abs(g) < 0.05, ("gradient in %s is %.4f"):format(names[i], g))
  end
  check(r.loglik >= model.loglik(ctx, town.truth_for(ctx)) - 1e-6, "MLE below the truth's likelihood")
end)

test("plain ageing fit satisfies the Poisson score equation (expected total = observed)", function()
  local ctx = small_ctx()
  local r = fit.fit(ctx, { excite = false })
  local base = model.expected_per_pipe(ctx, r.theta)
  local s = 0
  for i = 1, ctx.n do s = s + base[i] end
  near(s, ctx.nb, 1e-4, "expected vs observed")
end)

test("single-group exponential case has the closed-form rate N / exposure", function()
  local text = { "window 2010-01 2014-12" }
  for i = 1, 8 do text[#text + 1] = ("pipe P%d %d 0 %d 0 CI 150 1980"):format(i, i * 1000, i * 1000 + 250) end
  local r = util.rng(12)
  for _ = 1, 37 do
    text[#text + 1] = ("break 201%d-%02d-%02d P%d"):format(r:int(5) - 1, r:int(12), r:int(28), r:int(8))
  end
  local data = assert(input.parse(table.concat(text, "\n")))
  local ctx = model.build(data, { radius = 10 })
  -- the score equation for the intercept forces expected = observed in total
  local res = fit.fit(ctx, { excite = false })
  local base = model.expected_per_pipe(ctx, res.theta)
  local tot = 0
  for i = 1, ctx.n do tot = tot + base[i] end
  near(tot, 37, 1e-4)
end)

------------------------------------------------------------------------------- simulation & forecasting
test("cluster simulation mean equals the analytic cascade expectation", function()
  local town = simulate.town(util.rng(13), { nx = 8, ny = 8 })
  local ctx = model.build(assert(input.parse(town.text)), { radius = 150 })
  local th = town.truth_for(ctx)
  th.omega = 300 -- short delays: the horizon edge effect is negligible
  local fc = forecast.forecast(ctx, th, nil, { horizon = 4, reps = 3000, seed = 3, uncertainty = false })
  local ex = forecast.expected(ctx, th, 4, forecast.climate_fn(ctx))
  local tot = 0
  for i = 1, ctx.n do tot = tot + ex[i] end
  -- variance of a cluster total exceeds Poisson; allow 4 SE with a dispersion factor of 3
  near(fc.total_mean, tot, 4 * math.sqrt(3 * tot / 3000), "mean total")
end)

test("rescaled gaps are uniform under the true model", function()
  local town = simulate.town(util.rng(14), { nx = 14, ny = 14, burn_in = 0 })
  local ctx = model.build(assert(input.parse(town.text)), { radius = 150 })
  local u = diagnose.rescaled(ctx, town.truth_for(ctx))
  local s = 0
  for _, x in ipairs(u) do s = s + x end
  near(s / #u, 0.5, 4 * math.sqrt(1 / 12 / #u))
  local _, p = util.ks_uniform(u)
  check(p > 0.01, "KS p = " .. p)
end)

test("multipliers solve v = 1 + A^T v, and the plan's benefits are exactly additive", function()
  local town = simulate.town(util.rng(15), { nx = 7, ny = 7 })
  local ctx = model.build(assert(input.parse(town.text)), { radius = 150 })
  local th = town.truth_for(ctx)
  local kappa = forecast.kappa(th.omega, 10)
  local v = forecast.multipliers(ctx, th, kappa)
  for j = 1, ctx.n do
    local p = ctx.data.pipes[j]
    if not p.removed or p.removed > ctx.T1 then
      local s = 1 + th.as * kappa * v[j]
      for _, e in ipairs(ctx.nbrs[j]) do
        local q = ctx.data.pipes[e.j]
        if not q.removed or q.removed > ctx.T1 then s = s + th.an * math.exp(-e.d / th.ell) * kappa * v[e.j] end
      end
      near(v[j], s, 1e-9)
    end
  end
  -- total under any seed vector equals v . seed
  local r = util.rng(16)
  local seed = {}
  for i = 1, ctx.n do seed[i] = r:uniform() end
  local x = forecast.propagate(ctx, th, seed, kappa)
  local a, b = 0, 0
  for i = 1, ctx.n do
    local p = ctx.data.pipes[i]
    if not p.removed or p.removed > ctx.T1 then a = a + x[i]; b = b + v[i] * seed[i] end
  end
  near(a, b, 1e-8 * a)
end)

test("two-pipe spectral radius has the closed form as + an w", function()
  local text = "window 2010-01 2012-12\npipe A 0 0 100 0 CI 150 1960\npipe B 100 30 200 30 CI 150 1960\nbreak 2011-01-01 A\n"
  local ctx = model.build(assert(input.parse(text)), { radius = 100 })
  local th = model.default_theta(ctx)
  th.as, th.an, th.ell = 0.3, 0.4, 20
  near(model.spectral_radius(ctx, th), 0.3 + 0.4 * math.exp(-30 / 20), 1e-9)
end)

test("knapsack branch and bound equals brute force", function()
  local r = util.rng(17)
  for _ = 1, 250 do
    local n = r:int(14)
    local v, c = {}, {}
    for i = 1, n do v[i] = r:uniform() * 10; c[i] = 1 + r:uniform() * 20 end
    local budget = r:uniform() * 60
    local _, best = plan.knapsack(v, c, budget)
    local _, bf = plan.knapsack_brute(v, c, budget)
    near(best, bf, 1e-9)
  end
end)

test("watch: a new break raises its own main and its neighbours", function()
  local ctx = small_ctx()
  local th = small_theta(ctx)
  local rows = forecast.watch(ctx, th, 1, ctx.T1, 30)
  local seen = {}
  for _, r in ipairs(rows) do seen[r.pipe] = r; check(r.p_after >= r.p_before) end
  check(seen[1] and seen[2] and seen[3], "A, B and C must be raised")
  check(not seen[5], "E is far away")
  local m1 = 1 - math.exp(-th.omega * 30 / 365.25)
  check(seen[1].extra >= th.as * m1 - 1e-12)
end)

test("fitted aftershock share tracks the simulated share", function()
  local town = simulate.town(util.rng(18), { nx = 16, ny = 16 })
  local ctx = model.build(assert(input.parse(town.text)), { radius = 150 })
  local r = fit.fit(ctx, {})
  local w = fit.estep(ctx, r.theta)
  local s = 0
  for _, x in ipairs(w) do s = s + x end
  local est = 1 - s / ctx.nb
  local true_kids = 0
  for _, e in ipairs(town.recorded) do if e.gen > 0 then true_kids = true_kids + 1 end end
  near(est, true_kids / #town.recorded, 0.1, "aftershock share")
end)

test("bootstrap likelihood-ratio test returns a valid Monte Carlo p-value", function()
  local town = simulate.town(util.rng(19), { nx = 8, ny = 8 })
  local ctx = model.build(assert(input.parse(town.text)), { radius = 150 })
  local full, plainr = fit.fit(ctx, {}), fit.fit(ctx, { excite = false })
  local stat = fit.lrt(full, plainr)
  local p, stats = fit.bootstrap_lrt(ctx, plainr.theta, stat, 3, 5)
  check(#stats == 3 and p >= 1 / 4 and p <= 1, "p = " .. p)
  for _, s in ipairs(stats) do check(s >= 0) end
end)

test("SQUAREM and plain EM reach the same maximum", function()
  local town = simulate.town(util.rng(20), { nx = 9, ny = 9 })
  local ctx = model.build(assert(input.parse(town.text)), { radius = 150 })
  local a = fit.fit(ctx, { tol = 1e-10 })
  local b = fit.fit(ctx, { tol = 1e-10, accelerate = false, maxit = 2000 })
  near(a.loglik, b.loglik, 2e-3, "log-likelihoods")
  check(a.em_steps <= b.em_steps + 5, "acceleration should not cost more EM steps")
end)

------------------------------------------------------------------------------- command line
test("command line refuses hostile arguments", function()
  local cases = {
    { "fit" }, { "fit", "/etc/passwd" }, { "fit", "." }, { "forecast", "x.net", "--svg", "../evil.svg" },
    { "forecast", "x.net", "--svg", "/tmp/x.svg" }, { "plan", "x.net", "--budget", "nan" },
    { "plan", "x.net", "--budget", "1e999" }, { "forecast", "x.net", "--years", "-1" },
    { "fit", "x.net", "--radius", "5000" }, { "fit", "x.net", "--bogus", "1" }, { "nonsense" },
    { "watch", "x.net", "--break", "$(rm -rf)" }, { "simulate", "--out", "a;b.net" },
    { "simulate", "--size", "1000000" }, { "fit", "x.net", "--seed" },
  }
  for _, c in ipairs(cases) do
    local lines = {}
    local ok, code = pcall(cli.main, c, function(s) lines[#lines + 1] = s end)
    check(ok, "cli raised for " .. table.concat(c, " "))
    check(code ~= 0, "accepted: " .. table.concat(c, " "))
    check(#lines > 0 and lines[1]:match("^error") ~= nil, "no error message for " .. table.concat(c, " "))
  end
  local out = {}
  check(cli.main({ "help" }, function(s) out[#out + 1] = s end) == 0)
end)

test("command line runs every analysis on a small town", function()
  local tmp = "test/_tmp_town.net"
  local lines = {}
  local function sink(s) lines[#lines + 1] = s end
  check(cli.main({ "simulate", "--seed", "21", "--size", "9", "--out", tmp }, sink) == 0)
  for _, c in ipairs({
    { "fit", tmp }, { "map", tmp }, { "forecast", tmp, "--years", "2", "--reps", "50" },
    { "watch", tmp, "--break", "P0010", "--days", "20" }, { "plan", tmp, "--budget", "300000", "--draws", "3" },
  }) do
    lines = {}
    local code = cli.main(c, sink)
    check(code == 0, table.concat(c, " ") .. " failed: " .. table.concat(lines, " | "))
  end
  os.remove(tmp)
end)

print(("\n%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
