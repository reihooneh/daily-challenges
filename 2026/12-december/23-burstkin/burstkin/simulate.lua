-- Exact simulation of the break process through its cluster (branching) representation
-- (Hawkes & Oakes 1974): background breaks arrive as an inhomogeneous Poisson process,
-- sampled month by month with exact inversion of the power-law ageing curve, and every break
-- then has a Poisson number of children on its own pipe and each neighbour, at exponentially
-- distributed delays truncated to the target's service life. Also builds synthetic towns
-- with a known truth for testing and validation.
local model = require("burstkin.model")
local network = require("burstkin.network")

local M = {}
local exp, log, max, min, floor = math.exp, math.log, math.max, math.min, math.floor

-- A "world" is what the simulator needs: pipes (with length, installed, removed), covariate
-- vectors x, neighbour lists, and service intervals s/e.
function M.world_from_ctx(ctx, t_start, t_end)
  local w = { pipes = ctx.data.pipes, x = ctx.x, nbrs = ctx.nbrs, s = {}, e = {} }
  for i, p in ipairs(ctx.data.pipes) do
    w.s[i] = max(t_start, p.installed)
    local e = p.removed or math.huge
    w.e[i] = min(e, t_end)
  end
  return w
end

local function moy_of(t) return floor((t - floor(t)) * 12 + 1e-9) % 12 + 1 end
M.moy_of = moy_of

-- Background breaks of pipe i on [t0, t1]. Fmonth(t) gives the stress index at time t.
function M.background(world, theta, i, t0, t1, Fmonth, rng, out, override)
  local p = world.pipes[i]
  local inst = (override and override.installed) or p.installed
  local x = (override and override.x) or world.x[i]
  local eta = model.eta_group(theta, x)
  local k = theta.k
  local t = max(t0, inst)
  while t < t1 - 1e-12 do
    local mstart = floor(t * 12 + 1e-9) / 12
    local tend = min(t1, mstart + 1 / 12)
    if tend <= t then tend = min(t1, t + 1 / 12) end
    local A0, A1 = (t - inst + model.A0) ^ k, (tend - inst + model.A0) ^ k
    local mean = (p.length / 1000) * (A1 - A0) * exp(eta + theta.gamma * Fmonth(mstart))
    local n = rng:poisson(mean)
    for _ = 1, n do
      local a = (A0 + rng:uniform() * (A1 - A0)) ^ (1 / k)
      out[#out + 1] = { t = a + inst - model.A0, pipe = i, gen = 0 }
    end
    t = tend
  end
end

-- Children of the events in `seeds` (and all their descendants) up to t_end. A seed may carry
-- `from`: only children after that time are produced (for breaks already in the record).
function M.cascade(world, theta, seeds, t_end, rng, cap, no_self)
  cap = cap or 200000
  local out = {}
  local queue = {}
  for _, s in ipairs(seeds) do queue[#queue + 1] = s end
  local head = 1
  local omega = theta.omega
  while head <= #queue do
    local ev = queue[head]; head = head + 1
    local from = ev.from or ev.t
    local pi = ev.pipe
    local targets = { { j = pi, w = (no_self and no_self[pi]) and 0 or theta.as } }
    for _, e in ipairs(world.nbrs[pi]) do targets[#targets + 1] = { j = e.j, w = theta.an * exp(-e.d / theta.ell) } end
    for _, tg in ipairs(targets) do
      if tg.w > 0 then
        local lo = max(world.s[tg.j], from) - ev.t
        local hi = min(world.e[tg.j], t_end) - ev.t
        if hi > lo then
          local mass = exp(-omega * lo) - exp(-omega * hi)
          local n = rng:poisson(tg.w * mass)
          for _ = 1, n do
            -- truncated exponential on [lo, hi] by inversion
            local u = rng:uniform()
            local dt = lo - log(1 - u * (1 - exp(-omega * (hi - lo)))) / omega
            local child = { t = ev.t + dt, pipe = tg.j, gen = (ev.gen or 0) + 1 }
            out[#out + 1] = child
            queue[#queue + 1] = child
            if #out > cap then error("simulation exceeded " .. cap .. " breaks (explosive parameters?)") end
          end
        end
      end
    end
  end
  return out
end

---------------------------------------------------------------------------------------------
-- Synthetic towns
---------------------------------------------------------------------------------------------

-- The truth used by the example and validation, with material effects relative to cast iron.
M.TRUTH = {
  k = 1.7, c = -5.0, gamma = 0.45, as = 0.30, an = 0.045, omega = 8, ell = 35,
  eff = { CI = 0, AC = 0.35, DI = -0.7, PVC = -1.0, PE = -1.3 }, logdiam = -0.6,
}

local function pick(rng, list)
  local u, acc = rng:uniform(), 0
  for _, it in ipairs(list) do
    acc = acc + it[2]
    if u <= acc then return it[1] end
  end
  return list[#list][1]
end

-- Generate a town: returns the network-file text, the true breaks and a function that maps
-- the truth into a parsed data set's parameterisation (its reference material may differ).
function M.town(rng, opts)
  opts = opts or {}
  local nx, ny = opts.nx or 20, opts.ny or 20
  local spacing = opts.spacing or 110
  local y0, y1 = opts.start_year or 2009, opts.end_year or 2023
  local truth = opts.truth or M.TRUTH
  local nodes = {}
  for i = 0, nx - 1 do
    nodes[i] = {}
    for j = 0, ny - 1 do
      nodes[i][j] = { x = i * spacing + (rng:uniform() - 0.5) * 20, y = j * spacing + (rng:uniform() - 0.5) * 20 }
    end
  end
  local cx, cy = (nx - 1) * spacing / 2, (ny - 1) * spacing / 2
  local R = math.sqrt(cx * cx + cy * cy)
  local pipes = {}
  local function add(a, b, arterial)
    local mx, my = (a.x + b.x) / 2, (a.y + b.y) / 2
    local r = math.sqrt((mx - cx) ^ 2 + (my - cy) ^ 2) / R
    local mat, yr
    if r < 0.3 then
      mat = pick(rng, { { "CI", 0.8 }, { "AC", 0.2 } }); yr = 1925 + floor(rng:uniform() * 35)
    elseif r < 0.5 then
      mat = pick(rng, { { "AC", 0.55 }, { "CI", 0.45 } }); yr = 1950 + floor(rng:uniform() * 25)
    elseif r < 0.72 then
      mat = pick(rng, { { "DI", 0.45 }, { "AC", 0.25 }, { "PVC", 0.30 } }); yr = 1972 + floor(rng:uniform() * 20)
    else
      mat = pick(rng, { { "PVC", 0.6 }, { "PE", 0.4 } }); yr = 1988 + floor(rng:uniform() * 24)
    end
    if mat == "PE" and yr < 1995 then yr = 1995 + floor(rng:uniform() * 15) end
    -- some old mains were relaid in plastic before records began
    if (mat == "CI" or mat == "AC") and rng:uniform() < 0.12 then
      mat = "PVC"; yr = 1990 + floor(rng:uniform() * 18)
    end
    local dia = arterial and (mat == "PVC" or mat == "PE") and 250 or (arterial and 300) or
        pick(rng, { { 100, 0.45 }, { 150, 0.45 }, { 200, 0.10 } })
    local p = { x1 = a.x, y1 = a.y, x2 = b.x, y2 = b.y, material = mat, diameter = dia, installed = yr + 0.5 }
    p.length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
    if rng:uniform() < 0.02 then
      local from = max(y0 + 1, p.installed + 1)
      if from < y1 then p.removed = from + rng:uniform() * (y1 - from) end
    end
    pipes[#pipes + 1] = p
  end
  for i = 0, nx - 1 do
    for j = 0, ny - 1 do
      if i + 1 < nx and rng:uniform() > 0.06 then add(nodes[i][j], nodes[i + 1][j], j % 5 == 2) end
      if j + 1 < ny and rng:uniform() > 0.06 then add(nodes[i][j], nodes[i][j + 1], i % 5 == 2) end
    end
  end
  for i, p in ipairs(pipes) do p.id = string.format("P%04d", i); p.index = i end
  -- stress: a seasonal frost/drying index plus weather noise and a yearly anomaly
  local months = (y1 - y0 + 1) * 12
  local F, anomaly = {}, 0
  for m = 1, months do
    local moy = (m - 1) % 12 + 1
    if moy == 1 then anomaly = 0.4 * rng:normal() end
    F[m] = 0.9 * math.cos(2 * math.pi * (moy - 1.5) / 12) + 0.3 * rng:normal() + anomaly
    F[m] = floor(F[m] * 100 + 0.5) / 100
  end
  local T0, T1 = y0, y1 + 1
  -- true parameters on the "CI reference" scale
  local x, mats = {}, { "AC", "DI", "PVC", "PE" }
  for i, p in ipairs(pipes) do
    local v = {}
    for _, mname in ipairs(mats) do v[#v + 1] = (p.material == mname) and 1 or 0 end
    v[#v + 1] = log(p.diameter / 150)
    x[i] = v
  end
  local th = { k = truth.k, c = truth.c, gamma = truth.gamma, as = truth.as, an = truth.an,
    omega = truth.omega, ell = truth.ell, beta = {} }
  for _, mname in ipairs(mats) do th.beta[#th.beta + 1] = truth.eff[mname] end
  th.beta[#th.beta + 1] = truth.logdiam
  local radius = opts.radius or 150
  local nbrs = network.neighbours(pipes, radius)
  local burn = opts.burn_in or 3
  local world = { pipes = pipes, x = x, nbrs = nbrs, s = {}, e = {} }
  for i, p in ipairs(pipes) do
    world.s[i] = max(T0 - burn, p.installed)
    world.e[i] = min(T1 + (opts.future or 0), p.removed or math.huge)
  end
  local function Fmonth(t)
    local m = floor((t - T0) * 12 + 1e-9) + 1
    if m >= 1 and m <= months then return F[m] end
    return 0.9 * math.cos(2 * math.pi * (moy_of(t) - 1.5) / 12)
  end
  local bg = {}
  for i = 1, #pipes do M.background(world, th, i, world.s[i], world.e[i], Fmonth, rng, bg) end
  local kids = M.cascade(world, th, bg, T1 + (opts.future or 0), rng)
  local all = {}
  for _, e in ipairs(bg) do all[#all + 1] = e end
  for _, e in ipairs(kids) do all[#all + 1] = e end
  table.sort(all, function(a, b) return a.t < b.t end)
  -- write the network file
  local lines = {
    "# Synthetic town generated by burstkin (seed " .. tostring(opts.seed or "?") .. ")",
    "# Breaks follow the self-exciting model with a known truth; see README.",
    ("window %04d-01 %04d-12"):format(y0, y1),
  }
  for m = 1, months do
    lines[#lines + 1] = ("stress %04d-%02d %.2f"):format(y0 + floor((m - 1) / 12), (m - 1) % 12 + 1, F[m])
  end
  lines[#lines + 1] = "cost 100 420"
  lines[#lines + 1] = "cost 150 520"
  lines[#lines + 1] = "cost 200 640"
  lines[#lines + 1] = "cost 300 900"
  local function date_of(t)
    local y = floor(t)
    local mf = (t - y) * 12
    local m = min(12, floor(mf) + 1)
    local dim = ({ 31, ((y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0) and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 })[m]
    local d = min(dim, floor((mf - (m - 1)) * dim) + 1)
    return ("%04d-%02d-%02d"):format(y, m, max(1, d))
  end
  for _, p in ipairs(pipes) do
    local extra = ""
    if p.removed then
      local ry = floor(p.removed); local rm = min(12, floor((p.removed - ry) * 12) + 1)
      extra = (" removed=%04d-%02d"):format(ry, rm)
      p.removed = ry + (rm - 1) / 12 -- what the file says (start of that month)
      if p.removed <= p.installed then p.removed = nil; extra = "" end
    end
    lines[#lines + 1] = ("pipe %s %.1f %.1f %.1f %.1f %s %d %d%s"):format(p.id, p.x1, p.y1, p.x2, p.y2,
      p.material, p.diameter, floor(p.installed), extra)
  end
  local recorded, future = {}, {}
  for _, e in ipairs(all) do
    local p = pipes[e.pipe]
    if not (p.removed and e.t > p.removed) then
      if e.t >= T0 and e.t < T1 then
        recorded[#recorded + 1] = e
        lines[#lines + 1] = ("break %s %s"):format(date_of(e.t), p.id)
      elseif e.t >= T1 then
        future[#future + 1] = e
      end
    end
  end
  -- map the truth into a parsed data set's parameterisation
  local function truth_for(ctx)
    local ref = ctx.data.materials[1]
    local t2 = { k = truth.k, gamma = truth.gamma, as = truth.as, an = truth.an, omega = truth.omega,
      ell = truth.ell, excite = true, beta = {} }
    t2.c = truth.c + (truth.eff[ref] or 0)
    for i = 2, #ctx.data.materials do
      t2.beta[#t2.beta + 1] = (truth.eff[ctx.data.materials[i]] or 0) - (truth.eff[ref] or 0)
    end
    t2.beta[#t2.beta + 1] = truth.logdiam
    return t2
  end
  return {
    text = table.concat(lines, "\n") .. "\n", recorded = recorded, future = future, pipes = pipes,
    truth_for = truth_for, T1 = T1,
  }
end

return M
