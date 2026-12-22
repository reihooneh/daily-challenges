-- Reading and validating a utility's network file and break log.
--
--   window 2009-01 2023-12                       observation window, whole months, inclusive
--   stress 2009-01 0.85                          monthly stress index (frost, soil drying...)
--   cost 150 520                                 replacement $/m for diameters up to 150 mm
--   pipe P0001 0 0 120 0 CI 150 1958 [removed=2021-06] [length=118.5]
--   break 2012-07-14 P0001
--
-- Every value is bounded and every line is checked; the first problem stops the read with
-- its line number. Nothing in the file is ever executed.
local M = {}

M.LIMITS = {
  file_bytes = 20 * 1024 * 1024,
  line_chars = 1000,
  pipes = 20000,
  breaks = 100000,
  months = 1200,
  coord = 1e7,
  length = 20000,
  diameter_min = 25, diameter_max = 3000,
  year_min = 1800, year_max = 2200,
  stress_abs = 100,
  cost_max = 1e6,
  materials = 20,
}

local function days_in_month(y, m)
  local d = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
  if m == 2 and ((y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0) then return 29 end
  return d[m]
end
M.days_in_month = days_in_month

-- Time is measured in years, and each month is exactly one twelfth of a year, so the model's
-- monthly cells line up with calendar months. A day sits at the middle of its slot.
function M.month_start(y, m) return y + (m - 1) / 12 end

function M.date_to_time(s)
  if type(s) ~= "string" or #s > 10 then return nil, "bad date" end
  local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not y then
    y, m = s:match("^(%d%d%d%d)%-(%d%d)$")
    if not y then return nil, "date must be YYYY-MM-DD or YYYY-MM" end
  end
  y, m = tonumber(y), tonumber(m)
  if m < 1 or m > 12 then return nil, "month out of range" end
  if y < M.LIMITS.year_min or y > M.LIMITS.year_max then return nil, "year out of range" end
  if d then
    d = tonumber(d)
    if d < 1 or d > days_in_month(y, m) then return nil, "day out of range" end
    return y + (m - 1 + (d - 0.5) / days_in_month(y, m)) / 12, nil, y, m
  end
  return y + (m - 1) / 12, nil, y, m
end

function M.time_to_date(t)
  local y = math.floor(t + 1e-9)
  local mf = (t - y) * 12
  local m = math.min(12, math.floor(mf + 1e-9) + 1)
  local d = math.min(days_in_month(y, m), math.floor((mf - (m - 1)) * days_in_month(y, m)) + 1)
  return string.format("%04d-%02d-%02d", y, m, math.max(1, d))
end

local function num(s, what, lo, hi)
  local v = tonumber(s)
  if not v or v ~= v or v == math.huge or v == -math.huge then
    return nil, what .. " is not a number"
  end
  if v < lo or v > hi then return nil, string.format("%s %s outside [%g, %g]", what, s, lo, hi) end
  return v
end

local function valid_id(s) return #s >= 1 and #s <= 32 and s:match("^[%w_%.%-]+$") ~= nil end

-- Read a regular file with a size cap. Directories, FIFOs and devices fail the seek test.
function M.read_file(path)
  if type(path) ~= "string" or #path == 0 or #path > 4096 or path:find("\0", 1, true) then
    return nil, "bad path"
  end
  local f, err = io.open(path, "rb")
  if not f then return nil, "cannot open " .. path .. ": " .. tostring(err) end
  local ok, size = pcall(f.seek, f, "end")
  if not ok or not size then f:close(); return nil, path .. " is not a regular file" end
  if size > M.LIMITS.file_bytes then
    f:close(); return nil, string.format("%s is larger than %d bytes", path, M.LIMITS.file_bytes)
  end
  f:seek("set", 0)
  local okr, data = pcall(f.read, f, "a")
  f:close()
  if not okr or type(data) ~= "string" then return nil, path .. " could not be read" end
  return data
end

-- Parse the text of a network file into a validated data set.
function M.parse(text)
  local L = M.LIMITS
  if type(text) ~= "string" then return nil, "input must be text" end
  if #text > L.file_bytes then return nil, "input too large" end
  if text:find("\0", 1, true) then return nil, "input contains NUL bytes" end
  local data = { pipes = {}, breaks = {}, stress = {}, costs = {}, by_id = {}, warnings = {} }
  local pending_breaks = {}
  local lineno = 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    lineno = lineno + 1
    if #line > L.line_chars then return nil, ("line %d is too long"):format(lineno) end
    line = line:gsub("\r$", ""):gsub("#.*$", "")
    local f = {}
    for w in line:gmatch("%S+") do
      f[#f + 1] = w
      if #f > 16 then return nil, ("line %d has too many fields"):format(lineno) end
    end
    local function fail(msg) return nil, ("line %d: %s"):format(lineno, msg) end
    local kw = f[1]
    if kw == nil then -- luacheck: ignore 542 (blank line or comment)
    elseif kw == "window" then
      if #f ~= 3 then return fail("window needs a start and end month (YYYY-MM YYYY-MM)") end
      if data.T0 then return fail("window given twice") end
      local t0, e0, y0, m0 = M.date_to_time(f[2])
      local t1, e1, y1, m1 = M.date_to_time(f[3])
      if not t0 or #f[2] ~= 7 then return fail("window start: " .. (e0 or "use YYYY-MM")) end
      if not t1 or #f[3] ~= 7 then return fail("window end: " .. (e1 or "use YYYY-MM")) end
      local months = (y1 - y0) * 12 + (m1 - m0) + 1
      if months < 12 then return fail("window must cover at least 12 months") end
      if months > L.months then return fail("window longer than " .. L.months .. " months") end
      data.T0, data.T1, data.Y0, data.M0, data.months = t0, t1 + 1 / 12, y0, m0, months
    elseif kw == "stress" then
      if #f ~= 3 then return fail("stress needs a month and a value") end
      local t, e, y, m = M.date_to_time(f[2])
      if not t or #f[2] ~= 7 then return fail("stress month: " .. (e or "use YYYY-MM")) end
      local v, ev = num(f[3], "stress", -L.stress_abs, L.stress_abs)
      if not v then return fail(ev) end
      local key = y * 12 + (m - 1)
      if data.stress[key] then return fail("stress for " .. f[2] .. " given twice") end
      data.stress[key] = v
    elseif kw == "cost" then
      if #f ~= 3 then return fail("cost needs a diameter (mm) and a price per metre") end
      local d, ed = num(f[2], "diameter", L.diameter_min, L.diameter_max)
      if not d then return fail(ed) end
      local c, ec = num(f[3], "cost", 1, L.cost_max)
      if not c then return fail(ec) end
      if #data.costs >= 50 then return fail("too many cost lines") end
      data.costs[#data.costs + 1] = { d = d, c = c }
    elseif kw == "pipe" then
      if #f < 9 then return fail("pipe needs: id x1 y1 x2 y2 material diameter installed") end
      if #data.pipes >= L.pipes then return fail("more than " .. L.pipes .. " pipes") end
      local id = f[2]
      if not valid_id(id) then return fail("pipe id must be 1-32 letters, digits, _ . -") end
      if data.by_id[id] then return fail("pipe " .. id .. " defined twice") end
      local p = { id = id }
      local coords = {}
      for i = 3, 6 do
        local v, e = num(f[i], "coordinate", -L.coord, L.coord)
        if not v then return fail(e) end
        coords[#coords + 1] = v
      end
      p.x1, p.y1, p.x2, p.y2 = coords[1], coords[2], coords[3], coords[4]
      local mat = f[7]
      if not mat:match("^%a[%w_]*$") or #mat > 12 then return fail("material must be a short word") end
      p.material = mat:upper()
      local d, ed = num(f[8], "diameter", L.diameter_min, L.diameter_max)
      if not d then return fail(ed) end
      p.diameter = d
      local yr, ey = num(f[9], "install year", L.year_min, L.year_max)
      if not yr then return fail(ey) end
      p.installed = yr + 0.5 -- mid-year when only the year is known
      p.length = math.sqrt((p.x2 - p.x1) ^ 2 + (p.y2 - p.y1) ^ 2)
      for i = 10, #f do
        local k, v = f[i]:match("^(%a+)=(%S+)$")
        if k == "removed" then
          local t, e = M.date_to_time(v)
          if not t then return fail("removed: " .. e) end
          p.removed = t
        elseif k == "length" then
          local lv, el = num(v, "length", 0.5, L.length)
          if not lv then return fail(el) end
          p.length = lv
        else
          return fail("unknown pipe option " .. f[i])
        end
      end
      if p.length < 0.5 or p.length > L.length then
        return fail(("pipe length %.1f m outside [0.5, %d]"):format(p.length, L.length))
      end
      if p.removed and p.removed <= p.installed then return fail("removed before installed") end
      data.pipes[#data.pipes + 1] = p
      p.index = #data.pipes
      data.by_id[id] = p
    elseif kw == "break" then
      if #f ~= 3 then return fail("break needs a date and a pipe id") end
      if #pending_breaks >= L.breaks then return fail("more than " .. L.breaks .. " breaks") end
      local t, e = M.date_to_time(f[2])
      if not t or #f[2] ~= 10 then return fail("break date: " .. (e or "use YYYY-MM-DD")) end
      if not valid_id(f[3]) then return fail("bad pipe id") end
      pending_breaks[#pending_breaks + 1] = { t = t, pipe_id = f[3], line = lineno, date = f[2] }
    else
      return fail("unknown keyword '" .. kw:sub(1, 20) .. "'")
    end
  end
  if not data.T0 then return nil, "no window line" end
  if #data.pipes == 0 then return nil, "no pipes" end
  -- materials
  local count = {}
  for _, p in ipairs(data.pipes) do
    if p.installed >= data.T1 then
      return nil, ("pipe %s installed after the window ends"):format(p.id)
    end
    count[p.material] = (count[p.material] or 0) + 1
  end
  local mats = {}
  for m in pairs(count) do mats[#mats + 1] = m end
  if #mats > L.materials then return nil, "more than " .. L.materials .. " materials" end
  table.sort(mats, function(a, b)
    if count[a] ~= count[b] then return count[a] > count[b] end
    return a < b
  end)
  data.materials = mats -- the most common material is the reference level
  -- breaks
  local outside = 0
  for _, b in ipairs(pending_breaks) do
    local p = data.by_id[b.pipe_id]
    if not p then return nil, ("line %d: unknown pipe %s"):format(b.line, b.pipe_id) end
    if b.t < p.installed - 0.5 then
      return nil, ("line %d: break on %s before it was installed"):format(b.line, p.id)
    end
    if p.removed and b.t > p.removed then
      return nil, ("line %d: break on %s after it was removed"):format(b.line, p.id)
    end
    if b.t < data.T0 or b.t >= data.T1 then
      outside = outside + 1
    else
      data.breaks[#data.breaks + 1] = { t = math.max(b.t, p.installed), pipe = p.index, date = b.date }
    end
  end
  if outside > 0 then
    data.warnings[#data.warnings + 1] = ("%d break(s) outside the window were ignored"):format(outside)
  end
  table.sort(data.breaks, function(a, b)
    if a.t ~= b.t then return a.t < b.t end
    return a.pipe < b.pipe
  end)
  -- stress series aligned to the window (missing months count as 0, with a warning)
  local series, missing = {}, 0
  local nstress = 0
  for _ in pairs(data.stress) do nstress = nstress + 1 end
  for i = 1, data.months do
    local key = data.Y0 * 12 + (data.M0 - 1) + (i - 1)
    local v = data.stress[key]
    if v == nil then missing = missing + 1; v = 0 end
    series[i] = v
  end
  if nstress > 0 and missing > 0 then
    data.warnings[#data.warnings + 1] = ("%d month(s) without a stress value were set to 0"):format(missing)
  end
  data.has_stress = nstress > 0
  data.F = series
  table.sort(data.costs, function(a, b) return a.d < b.d end)
  return data
end

function M.load(path)
  local text, err = M.read_file(path)
  if not text then return nil, err end
  return M.parse(text)
end

-- Replacement cost per metre for a diameter: the first cost line whose diameter covers it,
-- or a default curve (about A$400/m at 100 mm rising with size) when the file has none.
function M.cost_per_m(data, diameter)
  for _, c in ipairs(data.costs) do
    if diameter <= c.d then return c.c end
  end
  if #data.costs > 0 then return data.costs[#data.costs].c end
  return 400 * (diameter / 100) ^ 0.7
end

return M
