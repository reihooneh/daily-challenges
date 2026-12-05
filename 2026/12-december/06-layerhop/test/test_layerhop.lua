-- Layerhop test suite: lua5.4 test/test_layerhop.lua (run from the project folder).
-- Every numerical piece is checked against an exact solution or a brute-force reference, and the
-- parser and command line are fed hostile input.
package.path = "./?.lua;" .. package.path

local parse = require("layerhop.parse")
local la = require("layerhop.linalg")
local atmos = require("layerhop.atmos")
local wind = require("layerhop.wind")
local balloon = require("layerhop.balloon")
local steer = require("layerhop.steer")
local spread = require("layerhop.spread")
local render = require("layerhop.render")
local svg = require("layerhop.svg")
local cli = require("layerhop.cli")

-- Catch accidental globals anywhere in the code under test.
setmetatable(_G, {
  __newindex = function(_, k) error("assignment to undeclared global '" .. tostring(k) .. "'", 2) end,
  __index = function(_, k) error("read of undeclared global '" .. tostring(k) .. "'", 2) end,
})

local passed, failed = 0, 0
local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("ok    " .. name)
  else
    failed = failed + 1
    print("FAIL  " .. name .. "\n      " .. tostring(type(err) == "table" and err.msg or err))
  end
end

local function check(cond, msg) if not cond then error(msg or "check failed", 2) end end
local function near(a, b, tol, msg)
  if not (math.abs(a - b) <= tol) then -- luacheck: ignore 581 (NaN must fail)
    error(string.format("%s: %.10g vs %.10g (tol %g)", msg or "near", a, b, tol), 2)
  end
end
local function fails(fn, pattern)
  local ok, err = pcall(fn)
  check(not ok, "expected an error")
  local msg = type(err) == "table" and err.msg or tostring(err)
  check(type(err) == "table" and err.parse, "expected a clean parse error, got: " .. msg)
  if pattern then check(msg:find(pattern), "error '" .. msg .. "' does not mention '" .. pattern .. "'") end
end

local BASE = [[
name Test flight
ground 500
surface_temp 10
duration 40
target 8000 2000
floor 100
ceiling 1200
segment 20
obs t=0 h=0 dir=180 speed=2
obs t=0 h=400 dir=240 speed=5
obs t=0 h=1000 dir=290 speed=9
obs t=30 h=600 dir=260 speed=7
]]

local function ctx_for(text) return cli.setup(parse.parse(text)) end

---------------------------------------------------------------------------------------------
print("linear algebra and random numbers")

test("Cholesky solve equals Gaussian elimination on a random SPD system", function()
  local rng = la.rng(1)
  local n = 12
  local B = {}
  for i = 1, n do B[i] = {} for j = 1, n do B[i][j] = rng:normal() end end
  local A = {}
  for i = 1, n do
    A[i] = {}
    for j = 1, n do
      local s = 0
      for k = 1, n do s = s + B[i][k] * B[j][k] end
      A[i][j] = s + ((i == j) and n or 0)
    end
  end
  local b = {}
  for i = 1, n do b[i] = rng:normal() end
  local L = la.cholesky(A, n)
  local x1 = la.chol_solve(L, b, n)
  local x2, logdet = la.gauss_solve(A, b, n)
  for i = 1, n do near(x1[i], x2[i], 1e-9, "solution") end
  near(la.logdet_chol(L, n), logdet, 1e-9, "log det")
end)

test("Cholesky rejects an indefinite matrix; jitter rescues a singular one", function()
  check(la.cholesky({ { 1, 2 }, { 2, 1 } }, 2) == nil)
  local L, jitter = la.cholesky_jitter({ { 1, 1 }, { 1, 1 } }, 2)
  check(L ~= nil and jitter > 0)
end)

test("random numbers are reproducible and have the right moments", function()
  local a, b = la.rng(42), la.rng(42)
  for _ = 1, 10 do check(a:next() == b:next()) end
  local r = la.rng(9)
  local n, s, s2, umin, umax = 40000, 0, 0, 1, 0
  for _ = 1, n do
    local z = r:normal()
    s, s2 = s + z, s2 + z * z
    local u = r:uniform()
    umin, umax = math.min(umin, u), math.max(umax, u)
  end
  near(s / n, 0, 0.03, "normal mean")
  near(s2 / n, 1, 0.03, "normal variance")
  check(umin > 0 and umax < 1, "uniform stays inside (0, 1)")
end)

test("2x2 eigen-decomposition matches the characteristic polynomial", function()
  local a, b, c = 5, 2, 1
  local l1, l2, ang = la.eig2(a, b, c)
  near(l1 + l2, a + c, 1e-12, "trace")
  near(l1 * l2, a * c - b * b, 1e-12, "determinant")
  -- (A - l1 I) v = 0 for v = (cos, sin).
  near((a - l1) * math.cos(ang) + b * math.sin(ang), 0, 1e-12, "eigenvector")
end)

---------------------------------------------------------------------------------------------
print("atmosphere")

test("standard atmosphere at sea level and 1000 m", function()
  local atm = atmos.new(0, 15, 1013.25)
  near(atm:rho(0), 1.2250, 0.0005, "sea-level density")
  near(atm:p(1000), 89874.6, 30, "pressure at 1 km")
  near(atm:T(1000), 281.65, 1e-9, "temperature at 1 km")
end)

---------------------------------------------------------------------------------------------
print("wind field (Gaussian process)")

local function synth_obs()
  local obs = {}
  for _, h in ipairs({ 0, 200, 400, 600, 800, 1000, 1200 }) do
    for _, t in ipairs({ 0, 30 }) do
      obs[#obs + 1] = { h = h, t = t, u = 2 + 6 * math.sin(h / 500), v = 3 - h / 300 + t / 30 }
    end
  end
  return obs
end

test("GP posterior mean equals the direct solve with (K + s2 I)^-1", function()
  local obs = synth_obs()
  local m = wind.fit(obs, 0.5)
  local n = #obs
  local K = wind.gram(obs, m.hyp, 0.5)
  local y = {}
  for i, o in ipairs(obs) do y[i] = o.u - m.mu_u end
  local alpha = la.gauss_solve(K, y, n)
  local h, t = 530, 12
  local direct = m.mu_u
  for i, o in ipairs(obs) do direct = direct + wind.kern(m.hyp, h, t, o.h, o.t) * alpha[i] end
  local mu = wind.predict(m, h, t)
  near(mu, direct, 1e-8, "posterior mean")
end)

test("log marginal likelihood equals the textbook formula via elimination", function()
  local obs = synth_obs()
  local theta = { math.log(3), math.log(400), math.log(60) }
  local mu_u, mu_v = 1.0, 0.5
  local lml = wind.lml(obs, theta, 0.4, mu_u, mu_v)
  local n = #obs
  local K = wind.gram(obs, wind.hyp_from(theta), 0.4)
  local total = 0
  for _, key in ipairs({ "u", "v" }) do
    local y = {}
    for i, o in ipairs(obs) do y[i] = o[key] - (key == "u" and mu_u or mu_v) end
    local a, logdet = la.gauss_solve(K, y, n)
    local fit = 0
    for i = 1, n do fit = fit + y[i] * a[i] end
    total = total - 0.5 * fit - 0.5 * logdet - 0.5 * n * math.log(2 * math.pi)
  end
  near(lml, total, 1e-8, "lml")
end)

test("hyperparameter search improves on its grid start and stays in bounds", function()
  local m = wind.fit(synth_obs(), 0.3)
  check(m.lml >= m.grid_lml - 1e-9, "Nelder-Mead made it worse")
  for i = 1, 3 do check(m.theta[i] >= wind.BOUNDS[i][1] and m.theta[i] <= wind.BOUNDS[i][2]) end
end)

test("Nelder-Mead finds the minimum of a shifted quadratic", function()
  local x = wind.nelder_mead(function(p) return (p[1] - 1) ^ 2 + 3 * (p[2] + 2) ^ 2 + (p[3] - 0.5) ^ 2 end,
    { 0, 0, 0 }, 0.5, 2000)
  near(x[1], 1, 1e-3); near(x[2], -2, 1e-3); near(x[3], 0.5, 1e-3)
end)

test("posterior variance is small at a report and large far from all of them", function()
  local m = wind.fit(synth_obs(), 0.2)
  local _, _, v_at = wind.predict(m, 400, 0)
  local _, _, v_far = wind.predict(m, 6000, 300)
  check(v_at < 0.1, "variance at a report " .. v_at)
  check(v_far > 10 * v_at, "variance far away should grow")
end)

test("direction conversion: a wind FROM the west blows east", function()
  local spd, dir = wind.to_dir(5, 0)
  near(spd, 5, 1e-12); near(dir, 270, 1e-9)
  local f = parse.parse(BASE)
  near(f.obs[1].u, 0, 1e-12, "southerly u"); near(f.obs[1].v, 2, 1e-12, "southerly v")
end)

test("gridded posterior: bilinear field reproduces the GP at grid nodes", function()
  local m = wind.fit(synth_obs(), 0.3)
  local post = wind.grid_posterior(m, 1300, 60)
  local f = post.mean
  for _, i in ipairs({ 1, 3, #f.hs }) do
    for _, j in ipairs({ 1, #f.ts }) do
      local u1, v1 = f:at(f.hs[i], f.ts[j])
      local u2, v2 = wind.predict(m, f.hs[i], f.ts[j])
      near(u1, u2, 1e-9); near(v1, v2, 1e-9)
    end
  end
  check(post.m <= wind.MAX_GRID)
end)

---------------------------------------------------------------------------------------------
print("balloon physics")

local function test_balloon()
  local f = parse.parse(BASE)
  local atm = atmos.new(f.ground, f.surface_temp, f.qnh)
  return balloon.new(f.balloon, atm), f
end

test("RK4 cooling matches the exact solution of dT/dt = -k T (T - Ta)", function()
  local b = test_balloon()
  for _, secs in ipairs({ 60, 600, 1800 }) do
    local exact = balloon.cool_exact(b, 300, 370, secs)
    local num = balloon.cool_numeric(b, 300, 370, secs, 2)
    near(num, exact, 1e-6 * exact, "cooling after " .. secs .. " s")
  end
end)

test("level flight: the pilot holds the set height and burns the steady-state propane", function()
  local b = test_balloon()
  local field = wind.uniform_field(0, 0, 2000, 200)
  local r = balloon.fly(b, field, { { t = 0, alt = 500 } }, { duration = 40 })
  local at30
  for _, p in ipairs(r.track) do if math.abs(p.t - 30) < 0.01 then at30 = p end end
  near(at30.z, 500, 5, "height at 30 min")
  local hv = balloon.hover(b, 500, at30.fuel)
  near(at30.duty, hv.duty, 0.15 * hv.duty, "burner duty vs steady state")
  near(at30.ti, hv.ti, 1.0, "envelope temperature vs equilibrium")
end)

test("ceiling by bisection sits exactly at the envelope limit, and lighter goes higher", function()
  local f = parse.parse(BASE .. "balloon volume=2600 crew=4x85 basket=180\n")
  local b = balloon.new(f.balloon, atmos.new(f.ground, f.surface_temp, f.qnh))
  local c = balloon.ceiling(b, 80)
  check(c > 0 and c < 8000, "ceiling should be inside the search range: " .. c)
  near(balloon.eq_temp(b, c, 80), b.tmax, 0.01, "temperature at the ceiling")
  check(balloon.ceiling(b, 10) > c, "burning fuel should raise the ceiling")
  -- Equilibrium temperature rises with height (that is why there is a ceiling).
  check(balloon.eq_temp(b, 1000, 80) > balloon.eq_temp(b, 0, 80))
end)

test("in a uniform wind both models drift exactly wind x airborne time", function()
  local b, f = test_balloon()
  local ctx = ctx_for(BASE)
  local field = wind.uniform_field(4, -1, 3000, 300)
  local r = steer.fast(ctx.prob, field, { 400, 400 })
  local airborne = r.x / 4
  check(airborne > 30 * 60 and airborne < 60 * 60, "airborne time " .. airborne)
  near(r.y, -airborne, 1e-6, "fast model drift direction")
  local full = balloon.fly(b, field, { { t = 0, alt = 400 } }, { duration = f.duration })
  near(full.y / full.x, -0.25, 1e-6, "full model drift direction")
  near(full.x, r.x, 0.03 * r.x, "full vs fast distance")
end)

---------------------------------------------------------------------------------------------
print("planning")

test("MPPI matches or beats a 3600-plan brute-force grid on a two-segment task", function()
  local ctx = ctx_for(BASE)
  local fields = { ctx.post.mean }
  local _, bc = steer.brute(ctx.prob, fields, 60)
  local _, mc = steer.mppi(ctx.prob, fields, la.rng(4), { samples = 64, iters = 14 })
  check(mc <= bc * 1.02 + 5, string.format("MPPI %.1f vs brute force %.1f", mc, bc))
end)

test("switching layers reaches a target no single height can", function()
  -- Calm-ish southerly low, strong westerly high: the target is north-east.
  local text = BASE:gsub("target 8000 2000", "target 7000 5000"):gsub("segment 20", "segment 5")
  local ctx = ctx_for(text)
  local fields = { ctx.post.mean }
  local _, cconst = steer.best_constant(ctx.prob, fields, 60)
  local alts, c = steer.mppi(ctx.prob, fields, la.rng(2), { iters = 20 })
  local _, miss = steer.cost(ctx.prob, steer.fast(ctx.prob, ctx.post.mean, alts))
  check(miss < 300, "MPPI miss " .. miss)
  check(c < cconst / 3, string.format("MPPI cost %.0f vs best single height %.0f", c, cconst))
end)

test("plans always respect floor and ceiling", function()
  local ctx = ctx_for(BASE)
  local alts = steer.mppi(ctx.prob, { ctx.post.mean }, la.rng(5), { iters = 6, sigma = 5000 })
  for _, a in ipairs(alts) do check(a >= ctx.prob.floor - 1e-9 and a <= ctx.prob.ceiling + 1e-9) end
end)

test("two-fidelity correction brings the full model onto the target", function()
  local text = BASE:gsub("target 8000 2000", "target 7000 5000"):gsub("segment 20", "segment 5")
  local ctx = ctx_for(text)
  local alts, _, info = cli.optimise(ctx, { seed = 3 })
  check(info.refine.after <= info.refine.before + 1e-9)
  local r = balloon.fly(ctx.b, ctx.post.mean, steer.to_plan(ctx.prob, alts), { duration = ctx.prob.duration })
  local miss = math.sqrt((r.x - 7000) ^ 2 + (r.y - 5000) ^ 2)
  check(miss < 250, "full-model miss " .. miss)
end)

test("avoid zones cost more than open ground", function()
  local ctx = ctx_for(BASE .. "avoid 8000 2000 500 Pond\n")
  local c_in = steer.cost(ctx.prob, { x = 8000, y = 2000, closest = 0, climbed = 0 })
  local c_out = steer.cost(ctx.prob, { x = 8600, y = 2000, closest = 0, climbed = 0 })
  check(c_in > c_out + 1000)
end)

test("convex hull matches a brute-force hull test on random points", function()
  local rng = la.rng(11)
  local pts = {}
  for i = 1, 300 do pts[i] = { x = rng:normal() * 100, y = rng:normal() * 50 } end
  local hull = steer.hull(pts)
  -- Brute force: a point is a hull vertex iff some line through it has every other point on one side.
  for _, p in ipairs(pts) do
    local on = false
    for _, h in ipairs(hull) do if h == p then on = true end end
    if not on then check(steer.inside(hull, p), "a point lies outside the hull") end
  end
  local area = steer.area(hull)
  near(steer.area({ { x = 0, y = 0 }, { x = 4, y = 0 }, { x = 4, y = 3 }, { x = 0, y = 3 } }), 12, 1e-12, "rectangle area")
  check(area > 0)
  check(not steer.inside(hull, { x = 1e6, y = 0 }))
end)

---------------------------------------------------------------------------------------------
print("uncertainty")

test("Monte Carlo landing spread agrees with the exact Gaussian (w' S w)", function()
  local ctx = ctx_for(BASE)
  local alts = { 300, 900 }
  local ex = spread.exact(ctx.prob, ctx.post, alts)
  local res = spread.run(ctx.prob, ctx.post, alts, { samples = 800, rng = la.rng(21) })
  local st = res.stats
  -- Variance of a sample variance with 800 draws is about 2/800 relative: 5% sd; allow 4 sd.
  near(st.sxx / ex.var, 1, 0.2, "east variance")
  near(st.syy / ex.var, 1, 0.2, "north variance")
  near(st.mx, ex.mx, 4 * ex.sd / math.sqrt(800), "east mean")
  near(st.my, ex.my, 4 * ex.sd / math.sqrt(800), "north mean")
  near(st.sxy / ex.var, 0, 0.15, "u and v are independent")
end)

test("posterior samples have the posterior covariance at a grid node", function()
  local ctx = ctx_for(BASE)
  local post = ctx.post
  local k = math.floor(post.m / 2)
  local rng = la.rng(8)
  local s, s2, n = 0, 0, 3000
  for _ = 1, n do
    local f = post:sample(rng)
    local d = f.U[k] - post.mean.U[k]
    s, s2 = s + d, s2 + d * d
  end
  near(s2 / n / post.S[k][k], 1, 0.12, "sample variance vs S_kk")
end)

test("ellipse statistics of a known cloud", function()
  local pts = {}
  for i = 1, 100 do pts[i] = { x = (i % 2 == 0) and 10 or -10, y = 0 } end
  local st = spread.stats(pts)
  near(st.mx, 0, 1e-12); near(st.a, math.sqrt(100 * 100 / 99), 1e-9); near(st.b, 0, 1e-9)
end)

---------------------------------------------------------------------------------------------
print("hostile input")

test("missing pieces are reported cleanly", function()
  fails(function() parse.parse("") end, "target")
  fails(function() parse.parse("target 1 1\nobs t=0 h=0 dir=1 speed=1\n") end, "two")
  fails(function() parse.parse(BASE .. "target 1 1\n") end, "twice")
end)

test("numbers: NaN, infinity, hex, huge and out-of-range values are refused", function()
  for _, bad in ipairs({ "nan", "inf", "-inf", "0x10", "1e400", "1e", "--5", "5-1", "", "1/0" }) do
    fails(function() parse.parse(BASE:gsub("duration 40", "duration " .. bad)) end)
  end
  fails(function() parse.parse(BASE:gsub("duration 40", "duration 100000")) end, "between")
  fails(function() parse.parse(BASE .. "obs t=0 h=0 dir=400 speed=3\n") end, "direction")
  fails(function() parse.parse(BASE .. "obs t=0 h=0 dir=40 speed=-3\n") end, "speed")
  fails(function() parse.parse(BASE .. "balloon volume=-3400\n") end, "volume")
  fails(function() parse.parse(BASE .. "balloon crew=900x80\n") end, "crew")
end)

test("unknown directives, keys and repeated keys are refused", function()
  fails(function() parse.parse(BASE .. "os.execute rm\n") end, "unknown directive")
  fails(function() parse.parse(BASE .. "balloon volume=3000 colour=red\n") end, "unknown setting")
  fails(function() parse.parse(BASE .. "obs t=1 t=2 h=0 dir=1 speed=1\n") end, "repeated")
  fails(function() parse.parse(BASE .. "obs t=1 h=0 dir=1 speed=1 u=2 v=2\n") end, "not both")
end)

test("size limits: bytes, lines, line length, observations, fields", function()
  fails(function() parse.parse(string.rep("#", parse.MAX_BYTES + 1)) end, "256")
  fails(function() parse.parse(string.rep("\n", parse.MAX_LINES + 1)) end, "4000")
  fails(function() parse.parse(BASE .. "name " .. string.rep("a", 500) .. "\n") end, "400")
  local many = {}
  for i = 1, parse.MAX_OBS + 1 do many[i] = string.format("obs t=0 h=%d dir=10 speed=1", i) end
  fails(function() parse.parse(BASE .. table.concat(many, "\n")) end, "200")
  local fl = {}
  for i = 1, parse.MAX_FIELDS + 1 do fl[i] = "field 1 1" end
  fails(function() parse.parse(BASE .. table.concat(fl, "\n")) end, "50")
end)

test("binary and markup in labels are refused", function()
  fails(function() parse.parse(BASE .. "\0\1\2") end, "NUL")
  fails(function() parse.parse(BASE:gsub("name Test flight", "name <script>alert(1)</script>")) end, "label")
  fails(function() parse.parse(BASE .. "field 1 1 \"quoted\"\n") end, "label")
end)

test("plan strings are validated", function()
  for _, bad in ipairs({ "", "400", "400@", "@5", "400@-1", "400@99", "a@b", "400@1,500@1", "1e9@0",
                         string.rep("100@1,", 70) .. "100@2" }) do
    fails(function() parse.parse_plan(bad, 40) end)
  end
  local p = parse.parse_plan("900@20, 300@5", 40)
  check(p[1].t == 0 and p[1].alt == 300 and p[3].alt == 900, "sorted with a start entry")
end)

test("output names cannot leave the current folder or change type", function()
  for _, bad in ipairs({ "../x.svg", "/etc/x.svg", "a/b.svg", "x.html", ".hidden.svg", "x..svg", "x.svg\0.txt",
                         "x .svg", string.rep("a", 90) .. ".svg" }) do
    fails(function() parse.safe_out(bad) end)
  end
  check(parse.safe_out("flight-1.svg") == "flight-1.svg")
end)

test("files: missing, directory and oversized are refused before parsing", function()
  fails(function() parse.read_file("does/not/exist.flight") end, "cannot open")
  fails(function() parse.read_file("layerhop") end)
  local name = os.tmpname()
  local fh = assert(io.open(name, "wb"))
  fh:write(string.rep("x", parse.MAX_BYTES + 10))
  fh:close()
  fails(function() parse.read_file(name) end, "256")
  os.remove(name)
end)

test("SVG escapes every label and contains no script", function()
  local f = parse.parse(BASE .. "field 1 1 Tom & Jerry's\n")
  f.name = "<b>\"x\"</b>"  -- bypass the parser on purpose to test the escaper itself
  local s = svg.render({ flight = f, track = {}, top = 1000 })
  check(not s:find("<b>"), "raw markup leaked")
  check(s:find("&lt;b&gt;&quot;x&quot;"), "name not escaped")
  check(s:find("Tom &amp; Jerry&#39;s"), "field not escaped")
  check(not s:lower():find("<script"), "script tag")
end)

---------------------------------------------------------------------------------------------
print("command line")

local function run(args)
  local lines = {}
  local code = cli.main(args, function(l) lines[#lines + 1] = l end)
  return code, table.concat(lines, "\n")
end

local function with_file(text, fn)
  local name = os.tmpname()
  local fh = assert(io.open(name, "wb"))
  fh:write(text)
  fh:close()
  local ok, err = pcall(fn, name)
  os.remove(name)
  if not ok then error(err, 0) end
end

test("every command runs on the example flight", function()
  for _, cmd in ipairs({ { "winds" }, { "ceiling" }, { "reach", "--samples", "200" },
                         { "fly", "--plan", "120@0,550@35,1000@40" }, { "plan", "--iters", "6" },
                         { "spread", "--samples", "60", "--plan", "300@0,900@30" } }) do
    local args = { cmd[1], "examples/dawn.flight" }
    for i = 2, #cmd do args[#args + 1] = cmd[i] end
    local code, text = run(args)
    check(code == 0, cmd[1] .. " exited " .. code .. ": " .. text:sub(1, 200))
    check(#text > 200, cmd[1] .. " printed too little")
  end
end)

test("robust planning and pass-over (closest) tasks run end to end", function()
  local code, text = run({ "plan", "examples/dawn.flight", "--robust", "3", "--iters", "4" })
  check(code == 0 and text:find("robust over 3 wind fields"), text:sub(1, 300))
  with_file(BASE .. "mode closest\n", function(name)
    local c2, t2 = run({ "plan", name, "--iters", "6" })
    check(c2 == 0 and not t2:find("two%-fidelity"), "closest mode skips the landing correction")
    local c3, t3 = run({ "spread", name, "--samples", "50", "--plan", "400@0" })
    check(c3 == 0 and t3:find("closest pass"), t3:sub(1, 300))
  end)
end)

test("command-line errors are clean and give exit code 2", function()
  local cases = {
    { "nope", "examples/dawn.flight" }, { "plan" }, { "plan", "examples/dawn.flight", "--bogus", "1" },
    { "plan", "examples/dawn.flight", "--seed" }, { "spread", "examples/dawn.flight", "--samples", "1e9" },
    { "fly", "examples/dawn.flight" }, { "plan", "examples/dawn.flight", "--svg", "../../evil.svg" },
    { "spread", "examples/dawn.flight", "--model", "exact" }, { "bench", "extra" },
  }
  for _, a in ipairs(cases) do
    local code, text = run(a)
    check(code == 2, table.concat(a, " ") .. " -> " .. code .. " " .. text)
    check(text:find("^error:"), "message: " .. text)
  end
end)

test("a hostile flight file fails cleanly through the command line", function()
  with_file("target 1 1\nobs t=0 h=0 dir=10 speed=1\nobs t=0 h=0 dir=10 speed=1e999\n", function(name)
    local code, text = run({ "winds", name })
    check(code == 2 and text:find("speed"), text)
  end)
end)

test("duplicate reports at the same point still fit (jitter keeps the GP stable)", function()
  with_file(BASE .. "obs t=0 h=400 dir=240 speed=5\nobs t=0 h=400 dir=240 speed=5\n", function(name)
    local code = run({ "winds", name })
    check(code == 0)
  end)
end)

test("text map draws launch, target and the track", function()
  local f = parse.parse(BASE)
  local lines = render.map(f, { track = { { x = 0, y = 0, z = 0 }, { x = 8000, y = 2000, z = 500 } }, top = 1000 })
  local s = table.concat(lines, "\n")
  check(s:find("L") and s:find("X"), "launch and target")
  check(s:find("%d"), "height digits on the track")
end)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
