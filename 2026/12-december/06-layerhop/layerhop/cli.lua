-- Command line: layerhop <command> FLIGHT_FILE [options]
local parse = require("layerhop.parse")
local atmos = require("layerhop.atmos")
local balloon = require("layerhop.balloon")
local wind = require("layerhop.wind")
local steer = require("layerhop.steer")
local spread = require("layerhop.spread")
local render = require("layerhop.render")
local svg = require("layerhop.svg")
local la = require("layerhop.linalg")

local M = {}

M.USAGE = [[
Layerhop - steer a hot-air balloon by choosing its wind layers

usage: layerhop <command> FLIGHT_FILE [options]

commands
  winds    FILE                      learn the wind field from the reports; table by height
  ceiling  FILE                      envelope temperature, burner and fuel to hold each height
  fly      FILE --plan 400@0,900@20  fly a plan with the full thermal model
  plan     FILE [--robust N]         find the heights that reach the target (MPPI)
  reach    FILE [--samples N]        everywhere this morning's winds can take you
  spread   FILE [--plan P] [--samples N] [--model fast|full]
                                     Monte Carlo landing spread over wind uncertainty
  bench                              timings, and MPPI against brute force
options
  --seed N      random seed (default 7)          --iters N   MPPI iterations (default 16)
  --svg NAME    also write an SVG flight sheet into the current folder (plan, fly, spread)
]]

local function perr(msg) error({ parse = true, msg = msg }, 0) end

local function parse_opts(args, start)
  local o = { seed = 7 }
  local allowed = { seed = true, samples = true, plan = true, svg = true, model = true,
                    robust = true, iters = true }
  local i = start
  while i <= #args do
    local a = args[i]
    local k = type(a) == "string" and a:match("^%-%-(%a+)$")
    if not k or not allowed[k] then perr("unknown option '" .. tostring(a):sub(1, 40) .. "'") end
    local v = args[i + 1]
    if v == nil then perr("--" .. k .. " needs a value") end
    if o[k] ~= nil and k ~= "seed" then perr("--" .. k .. " given twice") end
    if k == "seed" then o.seed = math.floor(parse.num(v, 0, 2 ^ 31, "--seed"))
    elseif k == "samples" then o.samples = math.floor(parse.num(v, 10, 5000, "--samples"))
    elseif k == "robust" then o.robust = math.floor(parse.num(v, 1, 16, "--robust"))
    elseif k == "iters" then o.iters = math.floor(parse.num(v, 1, 60, "--iters"))
    elseif k == "model" then
      if v ~= "fast" and v ~= "full" then perr("--model is fast or full") end
      o.model = v
    elseif k == "svg" then o.svg = parse.safe_out(v)
    else o[k] = v end
    i = i + 2
  end
  return o
end

-- Everything the commands share: parse, atmosphere, balloon, wind GP and its gridded posterior.
function M.setup(flight)
  local atm = atmos.new(flight.ground, flight.surface_temp, flight.qnh)
  local b = balloon.new(flight.balloon, atm)
  local model = wind.fit(flight.obs, flight.obs_noise)
  local ceil_thermal = balloon.ceiling(b, flight.balloon.fuel)
  local top = math.min(flight.ceiling, ceil_thermal)
  local post = wind.grid_posterior(model, top + 100, flight.duration + 40)
  local prob = steer.problem(flight, b, post.mean, ceil_thermal)
  return { flight = flight, atm = atm, b = b, model = model, post = post, prob = prob,
           ceil_thermal = ceil_thermal, top = math.max(prob.ceiling, 100) }
end

local function km(m)
  if math.abs(m) >= 1000 then return string.format("%.2f km", m / 1000) end
  return string.format("%.0f m", m)
end

local function bearing(x, y)
  return (math.deg(math.atan(x, y)) + 360) % 360
end

local function plan_string(prob, alts)
  local s = {}
  for k, a in ipairs(alts) do s[k] = string.format("%d@%g", math.floor(a + 0.5), (k - 1) * prob.seg) end
  return table.concat(s, ",")
end

local function header(out, ctx, what)
  local f = ctx.flight
  out(string.format("%s: %s", f.name, what))
  out(string.format("  launch %d m above sea level, %g C; target %s at %03.0f deg; %g min then land; heights %d-%d m",
    math.floor(f.ground), f.surface_temp, km(math.sqrt(f.target.x ^ 2 + f.target.y ^ 2)),
    bearing(f.target.x, f.target.y), f.duration, math.floor(ctx.prob.floor), math.floor(ctx.prob.ceiling)))
  out("")
end

-- Leave-one-out residuals of the GP in closed form (Rasmussen & Williams eq. 5.12):
-- r_i = alpha_i / [K^-1]_ii, so no refitting is needed.
local function loo(model)
  local n = model.n
  local diag = {}
  for i = 1, n do diag[i] = 0 end
  for c = 1, n do
    local e = {}
    for i = 1, n do e[i] = (i == c) and 1 or 0 end
    local col = la.forward(model.L, e, n)
    for i = 1, n do diag[c] = diag[c] + col[i] * col[i] end
  end
  local ss, base = 0, 0
  for i = 1, n do
    local ru, rv = model.au[i] / diag[i], model.av[i] / diag[i]
    ss = ss + ru * ru + rv * rv
    local o = model.obs[i]
    base = base + (o.u - model.mu_u) ^ 2 + (o.v - model.mu_v) ^ 2
  end
  return math.sqrt(ss / n), math.sqrt(base / n)
end

function M.cmd_winds(ctx, _, out)
  header(out, ctx, "the wind field")
  local m = ctx.model
  local rmse, base = loo(m)
  out(string.format("  Gaussian process over height and time, Matern 5/2, %d reports, noise %.2f m/s", m.n, m.noise))
  out(string.format("  learned: signal %.2f m/s, height scale %.0f m, time scale %.0f min", m.hyp.sf, m.hyp.lh, m.hyp.lt))
  out(string.format("  log marginal likelihood %.2f (grid start %.2f)", m.lml, m.grid_lml))
  out(string.format("  leave-one-out error %.2f m/s (a single mean wind would miss by %.2f m/s)", rmse, base))
  out("")
  local times = { 0, ctx.flight.duration / 2, ctx.flight.duration }
  local spec = { { "height", 7 } }
  for _, t in ipairs(times) do spec[#spec + 1] = { string.format("at %g min", t), 22 } end
  local rows = {}
  local dirs = {}
  local levels = 10
  for i = levels - 1, 0, -1 do
    local h = ctx.prob.floor + (ctx.prob.ceiling - ctx.prob.floor) * i / (levels - 1)
    local row = { string.format("%d m", math.floor(h + 0.5)) }
    for j, t in ipairs(times) do
      local u, v, var = wind.predict(m, h, t)
      local spd, dir = wind.to_dir(u, v)
      if j == 1 then dirs[#dirs + 1] = { h = h, dir = dir, spd = spd } end
      row[#row + 1] = string.format("%s %4.1f m/s %03d ±%.1f", render.arrow(dir), spd, math.floor(dir + 0.5) % 360, math.sqrt(var))
    end
    rows[#rows + 1] = row
  end
  for _, l in ipairs(render.table(spec, rows)) do out(l) end
  out("  (arrow = where the wind carries you; direction = where it comes FROM; ± = 1 sd)")
  -- How much steering do the layers offer? The widest angle between the tracks they give.
  local widest, pair = 0, nil
  for a = 1, #dirs do
    for b2 = a + 1, #dirs do
      if dirs[a].spd > 0.5 and dirs[b2].spd > 0.5 then
        local d = math.abs(dirs[a].dir - dirs[b2].dir) % 360
        if d > 180 then d = 360 - d end
        if d > widest then widest, pair = d, { dirs[a], dirs[b2] } end
      end
    end
  end
  out("")
  if pair then
    out(string.format("  steering: the layers at %d m and %d m differ by %.0f degrees at launch",
      math.floor(pair[1].h + 0.5), math.floor(pair[2].h + 0.5), widest))
  else
    out("  steering: no two layers have usable wind")
  end
  return 0
end

function M.cmd_ceiling(ctx, _, out)
  header(out, ctx, "what the envelope can do")
  local b, fuel = ctx.b, ctx.flight.balloon.fuel
  out(string.format("  envelope %d m3, take-off mass %d kg (with %d kg propane), burner %.1f MW at %d%%",
    math.floor(b.V), math.floor(b.dry + fuel), math.floor(fuel), b.P / 1e6, math.floor(b.eta * 100)))
  out("")
  local rows = {}
  local top = math.max(ctx.flight.ceiling, ctx.ceil_thermal + 1)
  top = math.min(top, 6000)
  local step = math.max(100, math.floor(top / 10 / 100 + 0.5) * 100)
  for z = 0, top, step do
    local h = balloon.hover(b, z, fuel)
    local ok = h.ti < b.tmax
    rows[#rows + 1] = { string.format("%d m", z), string.format("%.1f C", h.ta - 273.15),
      ok and string.format("%.0f C", h.ti - 273.15) or "over limit",
      ok and string.format("%.0f kW", h.power / 1000) or "-",
      ok and string.format("%.1f kg/h", h.kgph) or "-",
      ok and string.format("%.0f min", h.endurance) or "-",
      render.bar((h.ti - h.ta) / (b.tmax - h.ta), 16) }
  end
  for _, l in ipairs(render.table({ { "height", 7 }, { "air", 8 }, { "envelope", 10 }, { "burner", 8 },
    { "propane", 10 }, { "endurance", 9 }, { "share of temperature margin", 27, "l" } }, rows)) do out(l) end
  out("")
  local light = balloon.ceiling(b, 5)
  out(string.format("  ceiling (envelope at %d C): %s with full tanks, %s with tanks nearly empty",
    math.floor(b.tmax - 273.15 + 0.5), km(ctx.ceil_thermal), km(light)))
  local h0 = balloon.hover(b, 0, fuel)
  out(string.format("  level flight at launch height burns %.1f kg/h: %d min of propane", h0.kgph, math.floor(h0.endurance)))
  return 0
end

local function timeline(ctx, r, out, every)
  local rows = {}
  local tx, ty = ctx.flight.target.x, ctx.flight.target.y
  local nexttime = 0
  for _, p in ipairs(r.track) do
    if p.t + 1e-9 >= nexttime then
      rows[#rows + 1] = { string.format("%.0f", p.t), string.format("%.0f", p.z),
        p.set >= 0 and string.format("%.0f", p.set) or "land", string.format("%.0f", p.ti - 273.15),
        string.format("%3.0f%%", p.duty * 100), p.vent > 0.01 and "open" or "",
        string.format("%.0f, %.0f", p.x, p.y), km(math.sqrt((p.x - tx) ^ 2 + (p.y - ty) ^ 2)) }
      nexttime = nexttime + every
    end
  end
  local last = r.track[#r.track]
  rows[#rows + 1] = { string.format("%.0f", last.t), "0", "down", string.format("%.0f", last.ti - 273.15), "", "",
    string.format("%.0f, %.0f", last.x, last.y), km(math.sqrt((last.x - tx) ^ 2 + (last.y - ty) ^ 2)) }
  for _, l in ipairs(render.table({ { "min", 4 }, { "height", 6 }, { "plan", 5 }, { "env C", 5 }, { "burner", 6 },
    { "vent", 4 }, { "x, y (m)", 14 }, { "to target", 9 } }, rows)) do out(l) end
end

local function summary(ctx, r, out)
  local f = ctx.flight
  local miss = math.sqrt((r.x - f.target.x) ^ 2 + (r.y - f.target.y) ^ 2)
  local closest = math.huge
  for _, p in ipairs(r.track) do
    if p.t <= f.duration and p.z > 0.5 then
      closest = math.min(closest, math.sqrt((p.x - f.target.x) ^ 2 + (p.y - f.target.y) ^ 2))
    end
  end
  out(string.format("  landed after %.1f min at (%.0f, %.0f): %s from the target%s", r.landed, r.x, r.y, km(miss),
    miss <= f.radius and "  (inside the scoring circle)" or ""))
  out(string.format("  closest pass during the task: %s", km(closest)))
  out(string.format("  propane used %.1f kg of %.0f, burner on %.0f%% of the time, hottest envelope %.0f C",
    r.fuel_used, f.balloon.fuel, 100 * r.burn_seconds / (r.landed * 60), r.max_ti - 273.15))
  for _, a in ipairs(f.avoid) do
    if (r.x - a.x) ^ 2 + (r.y - a.y) ^ 2 < a.r ^ 2 then out("  WARNING: lands inside avoid zone '" .. a.name .. "'") end
  end
  if r.warn.overtemp then out("  WARNING: envelope went over its temperature limit") end
  if r.warn.fuel then out("  WARNING: ran out of propane") end
  if r.warn.no_landing then out("  WARNING: did not get down within 40 minutes of the task end") end
  return miss, closest
end

local function write_svg(name, data, out)
  local fh, err = io.open(name, "wb")
  if not fh then perr("cannot write " .. name .. ": " .. tostring(err)) end
  fh:write(svg.render(data))
  fh:close()
  out("  wrote " .. name)
end

function M.cmd_fly(ctx, o, out)
  if not o.plan then perr("fly needs --plan, e.g. --plan 400@0,900@20,300@45") end
  local plan = parse.parse_plan(o.plan, ctx.flight.duration)
  for _, p in ipairs(plan) do
    if p.alt > ctx.ceil_thermal then
      out(string.format("  note: %d m is above the thermal ceiling (%s); the pilot will hold the envelope limit", math.floor(p.alt), km(ctx.ceil_thermal)))
      break
    end
  end
  header(out, ctx, "flying plan " .. o.plan)
  local r = balloon.fly(ctx.b, ctx.post.mean, plan, { duration = ctx.flight.duration })
  timeline(ctx, r, out, 5)
  out("")
  summary(ctx, r, out)
  out("")
  local lines = render.map(ctx.flight, { track = r.track, top = ctx.top })
  for _, l in ipairs(lines) do out(l) end
  out(render.LEGEND)
  out("")
  for _, l in ipairs(render.profile(r.track, ctx.flight.duration, ctx.top)) do out(l) end
  if o.svg then
    write_svg(o.svg, { flight = ctx.flight, track = r.track, top = ctx.top, model = ctx.model,
      subtitle = "Plan " .. o.plan }, out)
  end
  return 0, r
end

-- Shared by plan and spread: run MPPI and return the plan heights.
function M.optimise(ctx, o)
  local rng = la.rng(o.seed)
  local fields = { ctx.post.mean }
  if o.robust and o.robust > 1 then
    local wr = la.rng(o.seed + 1)
    for _ = 2, o.robust do fields[#fields + 1] = ctx.post:sample(wr) end
  end
  local const, cconst = steer.best_constant(ctx.prob, fields, 40)
  local alts, cost, info = steer.mppi(ctx.prob, fields, rng, { init = const, iters = o.iters or 16 })
  info.refine = M.refine(ctx, fields, alts, rng)
  if info.refine then alts = info.refine.alts end
  return alts, cost, info, const, cconst, fields
end

-- Two-fidelity defect correction. The fast surrogate and the full thermal model disagree by a
-- small, smooth offset (thermal lag on every climb). Fly the plan with the full model, measure
-- that offset, aim the surrogate at the target minus the offset, re-plan from the current plan,
-- and repeat - a few full-model flights instead of thousands. Landing tasks only.
function M.refine(ctx, fields, alts, rng, rounds)
  local prob = ctx.prob
  if prob.mode ~= "final" then return nil end
  local tgt = prob.target
  local function full(a)
    local r = balloon.fly(ctx.b, ctx.post.mean, steer.to_plan(prob, a), { duration = prob.duration })
    return r, math.sqrt((r.x - tgt.x) ^ 2 + (r.y - tgt.y) ^ 2)
  end
  local r0, best_miss = full(alts)
  local first = best_miss
  local best = alts
  local cur, r = alts, r0
  local shifted = {}
  for k, v in pairs(prob) do shifted[k] = v end
  local aim = { x = tgt.x, y = tgt.y }
  for _ = 1, rounds or 3 do
    -- Fixed-point step: if the surrogate lands on `aim`, the full model lands near aim + offset.
    aim = { x = aim.x + (tgt.x - r.x), y = aim.y + (tgt.y - r.y) }
    shifted.target = aim
    local span = prob.ceiling - prob.floor
    cur = steer.mppi(shifted, fields, rng, { init = cur, iters = 8, sigma = span * 0.05, samples = 64 })
    local miss
    r, miss = full(cur)
    if miss < best_miss then best, best_miss = cur, miss end
  end
  return { alts = best, before = first, after = best_miss }
end

function M.cmd_plan(ctx, o, out)
  header(out, ctx, "planning the climb and descent")
  local prob = ctx.prob
  local alts, cost, info, const, cconst, fields = M.optimise(ctx, o)
  local fast = steer.fast(prob, ctx.post.mean, alts, { track = true })
  local _, miss_fast = steer.cost(prob, fast)
  local _, miss_const = steer.score(prob, { ctx.post.mean }, const)
  out(string.format("  MPPI: %d segments of %g min, %d plans scored, %s%s", prob.K, prob.seg, info.evals,
    #fields > 1 and string.format("robust over %d wind fields, ", #fields) or "",
    string.format("cost %.0f -> %.0f", cconst, cost)))
  if info.refine then
    out(string.format("  two-fidelity correction against the full thermal model: miss %s -> %s",
      km(info.refine.before), km(info.refine.after)))
  end
  out("")
  local rows = {}
  for k, a in ipairs(alts) do
    local t = (k - 1) * prob.seg
    local u, v = wind.predict(ctx.model, a, t + prob.seg / 2)
    local spd, dir = wind.to_dir(u, v)
    rows[#rows + 1] = { string.format("%g-%g", t, t + prob.seg), string.format("%d m", math.floor(a + 0.5)),
      string.format("%s %.1f m/s from %03d", render.arrow(dir), spd, math.floor(dir + 0.5) % 360) }
  end
  for _, l in ipairs(render.table({ { "minutes", 9 }, { "height", 7 }, { "wind there", 24, "l" } }, rows)) do out(l) end
  out("")
  out("  plan: " .. plan_string(prob, alts))
  out("")
  local r = balloon.fly(ctx.b, ctx.post.mean, steer.to_plan(prob, alts), { duration = prob.duration })
  out(string.format("  fast model miss %s; best single height (%d m) misses by %s", km(miss_fast),
    math.floor(const[1] + 0.5), km(miss_const)))
  out("  full thermal model, flying the same plan:")
  summary(ctx, r, out)
  out("")
  local hist = info.history
  local cv = {}
  for i = 1, #hist, math.max(1, #hist // 8) do cv[#cv + 1] = string.format("%.0f", hist[i]) end
  out("  convergence (best cost by iteration): " .. table.concat(cv, " > "))
  out("")
  for _, l in ipairs(render.map(ctx.flight, { track = r.track, top = ctx.top })) do out(l) end
  out(render.LEGEND)
  out("")
  for _, l in ipairs(render.profile(r.track, prob.duration, ctx.top)) do out(l) end
  if o.svg then
    write_svg(o.svg, { flight = ctx.flight, track = r.track, top = ctx.top, model = ctx.model,
      subtitle = "Planned with MPPI: " .. plan_string(prob, alts) }, out)
  end
  return 0, { alts = alts, fast = fast, full = r }
end

function M.cmd_reach(ctx, o, out)
  header(out, ctx, "where the winds can take you")
  local rng = la.rng(o.seed)
  local n = o.samples or 1500
  local pts, hull = steer.reach(ctx.prob, ctx.post.mean, rng, n)
  local area = steer.area(hull)
  local tgt = ctx.flight.target
  local inside = steer.inside(hull, tgt)
  out(string.format("  %d plans flown (%d single-height, the rest switching layers); hull area %.1f km2",
    #pts, 25, area / 1e6))
  local best = math.huge
  for _, p in ipairs(pts) do best = math.min(best, math.sqrt((p.x - tgt.x) ^ 2 + (p.y - tgt.y) ^ 2)) end
  out(string.format("  the target is %s the convex hull of the sampled landings (the true set can be non-convex, so inside is not a promise)",
    inside and "INSIDE" or "OUTSIDE"))
  out(string.format("  the nearest random plan lands %s from the target (use plan to aim)", km(best)))
  out("")
  local rows = {}
  for _, p in ipairs(pts) do
    if p.const and (#rows < 25) then
      local d = math.sqrt(p.x ^ 2 + p.y ^ 2)
      rows[#rows + 1] = { string.format("%d m", math.floor(p.h + 0.5)), km(d), string.format("%03.0f", bearing(p.x, p.y)),
        km(math.sqrt((p.x - tgt.x) ^ 2 + (p.y - tgt.y) ^ 2)) }
    end
  end
  local keep = {}
  for i = 1, #rows, 3 do keep[#keep + 1] = rows[i] end
  if (#rows - 1) % 3 ~= 0 then keep[#keep + 1] = rows[#rows] end
  for _, l in ipairs(render.table({ { "stay at", 7 }, { "travel", 9 }, { "bearing", 7 }, { "miss", 9 } }, keep)) do out(l) end
  out("")
  for _, l in ipairs(render.map(ctx.flight, { cloud = pts, hull = hull })) do out(l) end
  out("  shading = how many plans land there   ' = edge of the reachable set   " .. "L launch  X target  F field")
  return 0, { pts = pts, hull = hull, area = area, inside = inside, nearest = best }
end

function M.cmd_spread(ctx, o, out)
  local prob = ctx.prob
  local alts
  if o.plan then
    local plan = parse.parse_plan(o.plan, prob.duration)
    alts = {}
    for k = 1, prob.K do alts[k] = balloon.setpoint(plan, (k - 1) * prob.seg) end
  else
    alts = M.optimise(ctx, o)
  end
  local model = o.model or "fast"
  local n = o.samples or (model == "full" and 120 or 400)
  if model == "full" and n > 600 then perr("--samples is limited to 600 with --model full") end
  header(out, ctx, string.format("landing spread over %d wind fields (%s model)", n, model))
  out("  plan: " .. plan_string(prob, alts))
  local res = spread.run(prob, ctx.post, alts, { samples = n, rng = la.rng(o.seed + 99), model = model })
  local st = res.stats
  local tgt = ctx.flight.target
  out("")
  out(string.format("  mean landing (%.0f, %.0f), %s from the target", st.mx, st.my,
    km(math.sqrt((st.mx - tgt.x) ^ 2 + (st.my - tgt.y) ^ 2))))
  out(string.format("  95%% ellipse: %s by %s, long axis toward %03.0f deg", km(2 * spread.K95 * st.a),
    km(2 * spread.K95 * st.b), (90 - math.deg(st.angle)) % 180))
  out(string.format("  chance of scoring (within %g m): %.1f%%  (95%% interval %.1f-%.1f%%)", ctx.flight.radius,
    100 * res.p_hit, 100 * res.p_hit_lo, 100 * res.p_hit_hi))
  if #prob.avoid > 0 then out(string.format("  chance of landing in an avoid zone: %.1f%%", 100 * res.p_avoid)) end
  if model == "fast" then
    local ex = spread.exact(prob, ctx.post, alts)
    out(string.format("  check: exact Gaussian sd %.0f m per axis; Monte Carlo %.0f m east, %.0f m north",
      ex.sd, math.sqrt(st.sxx), math.sqrt(st.syy)))
  end
  out("")
  local ring_rows = {}
  for _, rad in ipairs({ ctx.flight.radius, 500, 1000, 2000, 4000 }) do
    local k = 0
    for _, m in ipairs(res.misses) do if m <= rad then k = k + 1 end end
    ring_rows[#ring_rows + 1] = { "within " .. km(rad), string.format("%.0f%%", 100 * k / n), render.bar(k / n, 30) }
  end
  for _, l in ipairs(render.table({ { ctx.flight.mode == "closest" and "closest pass" or "landing", 16, "l" },
    { "chance", 6 }, { "", 30, "l" } }, ring_rows)) do out(l) end
  if #ctx.flight.fields > 0 then
    out("")
    local rows = {}
    for i, f in ipairs(ctx.flight.fields) do
      rows[#rows + 1] = { f.name, string.format("%.0f%%", 100 * res.field_hits[i] / n), render.bar(res.field_hits[i] / n, 24) }
    end
    out("  nearest landing field:")
    for _, l in ipairs(render.table({ { "field", 20, "l" }, { "share", 6 }, { "", 24, "l" } }, rows)) do out(l) end
  end
  out("")
  local e = { mx = st.mx, my = st.my, a = st.a, b = st.b, angle = st.angle }
  for _, l in ipairs(render.map(ctx.flight, { cloud = res.points, ellipse = e })) do out(l) end
  out("  shading = landing density   * = 95% ellipse   L launch  X target  F field  o avoid")
  if o.svg then
    local r = balloon.fly(ctx.b, ctx.post.mean, steer.to_plan(prob, alts), { duration = prob.duration })
    write_svg(o.svg, { flight = ctx.flight, track = r.track, top = ctx.top, model = ctx.model,
      cloud = res.points, ellipse = e, subtitle = string.format("Landing spread, %d wind fields: %.0f%% chance of scoring", n, 100 * res.p_hit) }, out)
  end
  return 0, res
end

M.BENCH_FLIGHT = [[
name Bench flight
ground 580
surface_temp 6
duration 60
target 15000 3000
floor 100
ceiling 1400
segment 30
obs t=0 h=10 dir=130 speed=2
obs t=0 h=300 dir=200 speed=4
obs t=0 h=700 dir=260 speed=7
obs t=0 h=1200 dir=300 speed=10
obs t=45 h=300 dir=210 speed=5
obs t=45 h=900 dir=280 speed=9
]]

function M.cmd_bench(_, _, out)
  local clock = os.clock
  local flight = parse.parse(M.BENCH_FLIGHT)
  local t0 = clock()
  local ctx = M.setup(flight)
  local t_setup = clock() - t0
  t0 = clock()
  local reps = 0
  repeat
    wind.fit(flight.obs, flight.obs_noise)
    reps = reps + 1
  until clock() - t0 > 0.3
  local t_fit = (clock() - t0) / reps
  local plan = steer.to_plan(ctx.prob, { 400, 900 })
  t0 = clock()
  balloon.fly(ctx.b, ctx.post.mean, plan, { duration = 60 })
  local t_full = clock() - t0
  t0 = clock()
  for _ = 1, 200 do steer.fast(ctx.prob, ctx.post.mean, { 400, 900 }) end
  local t_fast = (clock() - t0) / 200
  t0 = clock()
  local balts, bcost, count = steer.brute(ctx.prob, { ctx.post.mean }, 60)
  local t_brute = clock() - t0
  t0 = clock()
  local malts, mcost, info = steer.mppi(ctx.prob, { ctx.post.mean }, la.rng(3), { samples = 64, iters = 12 })
  local t_mppi = clock() - t0
  t0 = clock()
  local res = spread.run(ctx.prob, ctx.post, malts, { samples = 400, rng = la.rng(5) })
  local t_mc = clock() - t0
  local ex = spread.exact(ctx.prob, ctx.post, malts)
  out("Layerhop benchmark (" .. _VERSION .. ")")
  out("")
  local rows = {
    { "setup: GP fit + " .. ctx.post.m .. "-node posterior", string.format("%.0f ms", t_setup * 1000) },
    { "GP hyperparameter fit (6 reports)", string.format("%.1f ms", t_fit * 1000) },
    { "full thermal model, 60 min at 1 s", string.format("%.1f ms", t_full * 1000) },
    { "fast surrogate, one flight", string.format("%.3f ms", t_fast * 1000) },
    { string.format("brute force, %d plans", count), string.format("%.0f ms", t_brute * 1000) },
    { string.format("MPPI, %d plans", info.evals), string.format("%.0f ms", t_mppi * 1000) },
    { "Monte Carlo, 400 wind fields", string.format("%.0f ms", t_mc * 1000) },
  }
  for _, l in ipairs(render.table({ { "task", 40, "l" }, { "time", 10 } }, rows)) do out(l) end
  out("")
  out(string.format("  brute force best %d m then %d m: cost %.1f", math.floor(balts[1] + 0.5), math.floor(balts[2] + 0.5), bcost))
  out(string.format("  MPPI        best %d m then %d m: cost %.1f  (%+.2f%% vs brute force, %.0fx fewer flights)",
    math.floor(malts[1] + 0.5), math.floor(malts[2] + 0.5), mcost, 100 * (mcost - bcost) / bcost, count / info.evals))
  out(string.format("  landing sd: exact %.1f m, Monte Carlo %.1f m east / %.1f m north (%d samples)",
    ex.sd, math.sqrt(res.stats.sxx), math.sqrt(res.stats.syy), res.n))
  return 0
end

local COMMANDS = {
  winds = M.cmd_winds, ceiling = M.cmd_ceiling, fly = M.cmd_fly, plan = M.cmd_plan,
  reach = M.cmd_reach, spread = M.cmd_spread,
}

-- Entry point. args: list of strings; out: function(line). Returns an exit code.
function M.main(args, out)
  out = out or print
  local cmd = args[1]
  if cmd == nil or cmd == "help" or cmd == "--help" or cmd == "-h" then
    out(M.USAGE)
    return cmd == nil and 2 or 0
  end
  local ok, code = pcall(function()
    if cmd == "bench" then
      if #args > 1 then perr("bench takes no arguments") end
      return M.cmd_bench(nil, nil, out)
    end
    local fn = COMMANDS[cmd]
    if not fn then perr("unknown command '" .. tostring(cmd):sub(1, 30) .. "' (try: layerhop help)") end
    if not args[2] then perr(cmd .. " needs a flight file") end
    local o = parse_opts(args, 3)
    local ctx = M.setup(parse.read_file(args[2]))
    return (fn(ctx, o, out))
  end)
  if ok then return code or 0 end
  if type(code) == "table" and code.parse then
    out("error: " .. code.msg)
    return 2
  end
  out("internal error: " .. tostring(code))
  return 1
end

return M
