-- Flight-file parser. Every value is checked for type and range before anything else sees it.
--
-- A flight file is plain text, one directive per line, `#` starts a comment:
--
--   name      Dawn task, Canberra
--   ground    580                      launch elevation, m above sea level
--   duration  60                       minutes of flight before the landing descent
--   target    5200 -2600               metres east, metres north of the launch
--   obs       t=0 h=300 dir=250 speed=5   a wind report: minute, height above launch, FROM, m/s
--   balloon   volume=3400 envelope=120 basket=160 crew=4x80 fuel=80 burner=3.0
--   field     5000 -2900 Long paddock  a landing field
--   avoid     2500 400 600 Livestock   a circle not to land in
local M = {}

M.MAX_BYTES = 256 * 1024
M.MAX_LINES = 4000
M.MAX_LINE = 400
M.MAX_OBS = 200
M.MAX_FIELDS = 50
M.MAX_AVOID = 50
M.MAX_PLAN = 60

local function fail(lineno, msg)
  if lineno then
    error({ parse = true, msg = string.format("line %d: %s", lineno, msg) }, 0)
  end
  error({ parse = true, msg = msg }, 0)
end

-- Strict number: plain decimal or exponent form only, finite, within [lo, hi].
local function num(s, lo, hi, what, lineno)
  if type(s) ~= "string" or #s == 0 or #s > 32 or not s:match("^[%+%-]?%d*%.?%d+[eE]?[%+%-]?%d*$") then
    fail(lineno, string.format("%s: '%s' is not a number", what, tostring(s):sub(1, 32)))
  end
  local v = tonumber(s)
  if v == nil then fail(lineno, string.format("%s: '%s' is not a number", what, s)) end
  if v ~= v or v == math.huge or v == -math.huge then
    fail(lineno, string.format("%s: '%s' is not a finite number", what, s))
  end
  if v < lo or v > hi then
    fail(lineno, string.format("%s must be between %g and %g (got %g)", what, lo, hi, v))
  end
  return v + 0.0
end
M.num = num

-- Free-text labels: printable ASCII from a small set, trimmed, capped.
local function label(s, lineno)
  s = (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if #s > 60 then fail(lineno, "label longer than 60 characters") end
  if s:find("[^%w %-%_%.%,%'%(%)%/&]") then
    fail(lineno, "label may only use letters, digits, spaces and - _ . , ' ( ) / &")
  end
  return s
end

local function kv_tokens(toks, start, lineno)
  local out = {}
  for i = start, #toks do
    local k, v = toks[i]:match("^([%a_]+)=(%S+)$")
    if not k then fail(lineno, "expected key=value, got '" .. toks[i]:sub(1, 30) .. "'") end
    if out[k] then fail(lineno, "repeated key '" .. k .. "'") end
    out[k] = v
  end
  return out
end

local function check_known(kv, allowed, lineno)
  for k in pairs(kv) do
    if not allowed[k] then fail(lineno, "unknown setting '" .. k .. "'") end
  end
end

local BALLOON_KEYS = {
  volume = true, envelope = true, basket = true, crew = true, fuel = true, burner = true,
  efficiency = true, loss = true, tmax = true, climb = true, sink = true, drag = true,
}

local function parse_balloon(kv, lineno)
  check_known(kv, BALLOON_KEYS, lineno)
  local b = {}
  b.volume = num(kv.volume or "3400", 500, 20000, "volume (m3)", lineno)
  b.envelope = num(kv.envelope or "120", 20, 1000, "envelope (kg)", lineno)
  b.basket = num(kv.basket or "160", 10, 1000, "basket and burner (kg)", lineno)
  local crew = kv.crew or "4x80"
  local n, each = crew:match("^(%d+)x(%d+%.?%d*)$")
  if n then
    local cn = num(n, 1, 20, "crew count", lineno)
    local ck = num(each, 20, 200, "crew mass (kg)", lineno)
    b.crew = cn * ck
  else
    b.crew = num(crew, 20, 2000, "crew (kg)", lineno)
  end
  b.fuel = num(kv.fuel or "80", 5, 400, "fuel (kg of propane)", lineno)
  b.burner = num(kv.burner or "3.0", 0.5, 20, "burner power (MW)", lineno) * 1e6
  b.efficiency = num(kv.efficiency or "0.7", 0.3, 1, "burner efficiency", lineno)
  b.loss = num(kv.loss or "1.6", 0.2, 10, "envelope heat loss (W/m2K)", lineno)
  b.tmax = num(kv.tmax or "120", 60, 130, "maximum envelope temperature (C)", lineno)
  b.climb = num(kv.climb or "2.5", 0.5, 6, "maximum climb rate (m/s)", lineno)
  b.sink = num(kv.sink or "2.5", 0.5, 6, "maximum sink rate (m/s)", lineno)
  b.drag = num(kv.drag or "0.6", 0.2, 2, "drag coefficient", lineno)
  return b
end

local OBS_KEYS = { t = true, h = true, dir = true, speed = true, u = true, v = true }

local function parse_obs(kv, duration_hint, lineno)
  check_known(kv, OBS_KEYS, lineno)
  if not kv.t or not kv.h then fail(lineno, "obs needs t= and h=") end
  local o = {
    t = num(kv.t, -180, 600, "obs time (min)", lineno),
    h = num(kv.h, 0, 8000, "obs height (m)", lineno),
  }
  if kv.dir or kv.speed then
    if kv.u or kv.v then fail(lineno, "give dir/speed or u/v, not both") end
    if not (kv.dir and kv.speed) then fail(lineno, "obs needs both dir= and speed=") end
    local dir = num(kv.dir, 0, 360, "wind direction (deg)", lineno)
    local spd = num(kv.speed, 0, 60, "wind speed (m/s)", lineno)
    -- Meteorological convention: the direction the wind blows FROM.
    o.u = -spd * math.sin(math.rad(dir))
    o.v = -spd * math.cos(math.rad(dir))
  elseif kv.u and kv.v then
    o.u = num(kv.u, -60, 60, "u (m/s east)", lineno)
    o.v = num(kv.v, -60, 60, "v (m/s north)", lineno)
  else
    fail(lineno, "obs needs dir= and speed= (or u= and v=)")
  end
  local _ = duration_hint
  return o
end

local SCALARS = {
  ground = { -400, 5000, 0 }, surface_temp = { -40, 50, 15 }, qnh = { 900, 1100, 1013.25 },
  duration = { 5, 240, 60 }, radius = { 1, 5000, 100 }, floor = { 0, 3000, 100 },
  ceiling = { 100, 6000, 1500 }, obs_noise = { 0.05, 10, 0.7 }, segment = { 1, 60, 5 },
  fuel_weight = { 0, 200, 10 },
}

-- Parse flight-file text into a validated table. Raises {parse=true,msg=...} on bad input.
function M.parse(text)
  if type(text) ~= "string" then fail(nil, "flight file must be text") end
  if #text > M.MAX_BYTES then fail(nil, "flight file is larger than 256 KB") end
  if text:find("%z") then fail(nil, "flight file contains NUL bytes (binary?)") end
  local f = { obs = {}, fields = {}, avoid = {}, balloon = nil, name = "Flight" }
  local seen = {}
  local lineno = 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    lineno = lineno + 1
    if lineno > M.MAX_LINES then fail(nil, "more than 4000 lines") end
    if #line > M.MAX_LINE then fail(lineno, "line longer than 400 characters") end
    line = line:gsub("\r$", ""):gsub("#.*$", "")
    local toks = {}
    for t in line:gmatch("%S+") do toks[#toks + 1] = t end
    if #toks > 0 then
      local key = toks[1]:lower()
      local spec = SCALARS[key]
      if spec then
        if seen[key] then fail(lineno, "'" .. key .. "' given twice") end
        if #toks ~= 2 then fail(lineno, key .. " takes one number") end
        f[key] = num(toks[2], spec[1], spec[2], key, lineno)
      elseif key == "name" then
        if seen[key] then fail(lineno, "'name' given twice") end
        f.name = label(line:match("^%s*%S+%s*(.-)%s*$"), lineno)
        if f.name == "" then f.name = "Flight" end
      elseif key == "target" then
        if seen[key] then fail(lineno, "'target' given twice") end
        if #toks ~= 3 then fail(lineno, "target takes x y (metres east, north)") end
        f.target = { x = num(toks[2], -200000, 200000, "target x", lineno),
                     y = num(toks[3], -200000, 200000, "target y", lineno) }
      elseif key == "mode" then
        if seen[key] then fail(lineno, "'mode' given twice") end
        local m = (toks[2] or ""):lower()
        if #toks ~= 2 or (m ~= "final" and m ~= "closest") then
          fail(lineno, "mode is 'final' (land near the target) or 'closest' (pass over it)")
        end
        f.mode = m
      elseif key == "balloon" then
        if seen[key] then fail(lineno, "'balloon' given twice") end
        f.balloon = parse_balloon(kv_tokens(toks, 2, lineno), lineno)
      elseif key == "obs" then
        if #f.obs >= M.MAX_OBS then fail(lineno, "more than 200 wind observations") end
        f.obs[#f.obs + 1] = parse_obs(kv_tokens(toks, 2, lineno), f.duration, lineno)
      elseif key == "field" then
        if #f.fields >= M.MAX_FIELDS then fail(lineno, "more than 50 landing fields") end
        if #toks < 3 then fail(lineno, "field takes x y [name]") end
        local rest = line:match("^%s*%S+%s+%S+%s+%S+%s*(.-)%s*$") or ""
        f.fields[#f.fields + 1] = {
          x = num(toks[2], -200000, 200000, "field x", lineno),
          y = num(toks[3], -200000, 200000, "field y", lineno),
          name = (rest ~= "" and label(rest, lineno)) or ("Field " .. (#f.fields + 1)),
        }
      elseif key == "avoid" then
        if #f.avoid >= M.MAX_AVOID then fail(lineno, "more than 50 avoid zones") end
        if #toks < 4 then fail(lineno, "avoid takes x y radius [name]") end
        local rest = line:match("^%s*%S+%s+%S+%s+%S+%s+%S+%s*(.-)%s*$") or ""
        f.avoid[#f.avoid + 1] = {
          x = num(toks[2], -200000, 200000, "avoid x", lineno),
          y = num(toks[3], -200000, 200000, "avoid y", lineno),
          r = num(toks[4], 10, 20000, "avoid radius", lineno),
          name = (rest ~= "" and label(rest, lineno)) or ("Zone " .. (#f.avoid + 1)),
        }
      else
        fail(lineno, "unknown directive '" .. toks[1]:sub(1, 30) .. "'")
      end
      seen[key] = true
    end
  end
  for k, spec in pairs(SCALARS) do
    if f[k] == nil then f[k] = spec[3] end
  end
  f.mode = f.mode or "final"
  f.balloon = f.balloon or parse_balloon({}, nil)
  if not f.target then fail(nil, "the flight file needs a 'target x y' line") end
  if #f.obs < 2 then fail(nil, "the flight file needs at least two 'obs' wind reports") end
  if f.ceiling < f.floor + 50 then fail(nil, "ceiling must be at least 50 m above floor") end
  for _, o in ipairs(f.obs) do
    if o.t > f.duration + 60 then fail(nil, "an obs is more than an hour after the flight ends") end
  end
  return f
end

-- Read a flight file from disk: regular files only, size-capped before reading.
function M.read_file(path)
  if type(path) ~= "string" or #path == 0 or #path > 4096 or path:find("%z") then
    fail(nil, "bad file path")
  end
  local fh, err = io.open(path, "rb")
  if not fh then fail(nil, "cannot open " .. path .. ": " .. tostring(err)) end
  -- seek fails on pipes and character devices; directories give no size we can read.
  local ok, size = pcall(fh.seek, fh, "end")
  if not ok or type(size) ~= "number" then
    fh:close()
    fail(nil, path .. " is not a regular file")
  end
  if size > M.MAX_BYTES then
    fh:close()
    fail(nil, "flight file is larger than 256 KB")
  end
  fh:seek("set", 0)
  local data = fh:read(M.MAX_BYTES + 1)
  fh:close()
  if data == nil then
    if size == 0 then fail(nil, path .. " is empty") end
    fail(nil, path .. " is not a regular file")
  end
  return M.parse(data)
end

-- Plan strings: "ALT@MIN,ALT@MIN,...", altitudes in metres above launch, minutes from launch.
function M.parse_plan(s, duration)
  if type(s) ~= "string" or #s == 0 or #s > 1000 then fail(nil, "bad plan string") end
  local plan = {}
  for item in (s .. ","):gmatch("([^,]*),") do
    local a, t = item:match("^%s*([^@%s]+)@([^@%s]+)%s*$")
    if not a then fail(nil, "plan entries look like 400@10 (metres at minute)") end
    if #plan >= M.MAX_PLAN then fail(nil, "plan has more than 60 entries") end
    plan[#plan + 1] = { alt = num(a, 0, 6000, "plan altitude"), t = num(t, 0, duration, "plan minute") }
  end
  table.sort(plan, function(p, q) return p.t < q.t end)
  if plan[1].t > 0 then table.insert(plan, 1, { alt = plan[1].alt, t = 0 }) end
  for i = 2, #plan do
    if plan[i].t == plan[i - 1].t then fail(nil, "two plan entries at the same minute") end
  end
  return plan
end

-- Output file names: a plain .svg name in the current directory, nothing else.
function M.safe_out(name)
  if type(name) ~= "string" or #name < 5 or #name > 80 then fail(nil, "output name must be 5-80 characters") end
  if not name:match("^[%w][%w%_%-%.]*%.svg$") or name:find("%.%.") then
    fail(nil, "output must be a plain file name ending in .svg (no folders)")
  end
  return name
end

return M
