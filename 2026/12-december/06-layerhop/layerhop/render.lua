-- Text output: a map of the flight with the track coloured by height, landing-density shading,
-- the reachable set and the uncertainty ellipse; a height-time profile; tables.
local M = {}

local View = {}
View.__index = View

-- Fit a map view around a list of {x, y} points (metres). Character cells are about twice as
-- tall as wide, so a row covers twice the distance of a column.
function M.view(points, cols, rows)
  local minx, maxx, miny, maxy = math.huge, -math.huge, math.huge, -math.huge
  for _, p in ipairs(points) do
    if p.x - (p.r or 0) < minx then minx = p.x - (p.r or 0) end
    if p.x + (p.r or 0) > maxx then maxx = p.x + (p.r or 0) end
    if p.y - (p.r or 0) < miny then miny = p.y - (p.r or 0) end
    if p.y + (p.r or 0) > maxy then maxy = p.y + (p.r or 0) end
  end
  local sx, sy = math.max(maxx - minx, 200), math.max(maxy - miny, 200)
  local mpc = math.max(sx * 1.08 / cols, sy * 1.08 / (rows * 2))
  local cx, cy = (minx + maxx) / 2, (miny + maxy) / 2
  return setmetatable({ cols = cols, rows = rows, mpc = mpc,
    x0 = cx - mpc * cols / 2, y1 = cy + mpc * rows }, View)
end

function View:cell(x, y)
  local c = math.floor((x - self.x0) / self.mpc) + 1
  local r = math.floor((self.y1 - y) / (2 * self.mpc)) + 1
  if c < 1 or c > self.cols or r < 1 or r > self.rows then return nil end
  return c, r
end

local function canvas(v)
  local g = {}
  for r = 1, v.rows do
    g[r] = {}
    for c = 1, v.cols do g[r][c] = " " end
  end
  return g
end

local function put(v, g, x, y, ch)
  local c, r = v:cell(x, y)
  if c then g[r][c] = ch end
end

local function line(v, g, a, b, ch)
  local d = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
  local n = math.max(1, math.ceil(d / (v.mpc * 0.5)))
  for i = 0, n do
    local t = i / n
    local c, r = v:cell(a.x + t * (b.x - a.x), a.y + t * (b.y - a.y))
    if c and g[r][c] == " " then g[r][c] = ch end
  end
end

local function circle(v, g, cx, cy, rad, ch, rot, ry)
  ry = ry or rad
  rot = rot or 0
  local n = math.max(24, math.ceil(2 * math.pi * math.max(rad, ry) / (v.mpc * 0.7)))
  for i = 0, n - 1 do
    local a = 2 * math.pi * i / n
    local ex, ey = rad * math.cos(a), ry * math.sin(a)
    local x = cx + ex * math.cos(rot) - ey * math.sin(rot)
    local y = cy + ex * math.sin(rot) + ey * math.cos(rot)
    local c, r = v:cell(x, y)
    if c and (g[r][c] == " " or g[r][c] == "." or g[r][c] == ":") then g[r][c] = ch end
  end
end

M.SHADES = { ".", ":", "=", "+", "%", "@" }

-- Draw the map. layers: track (list of {x,y,z}), hull, cloud (points), ellipse {mx,my,a,b,angle},
-- density grid. Returns a list of lines.
function M.map(flight, layers, cols, rows)
  cols, rows = cols or 66, rows or 24
  local pts = { { x = 0, y = 0 }, { x = flight.target.x, y = flight.target.y } }
  for _, f in ipairs(flight.fields) do pts[#pts + 1] = f end
  for _, a in ipairs(flight.avoid) do pts[#pts + 1] = a end
  for _, key in ipairs({ "track", "hull", "cloud" }) do
    for _, p in ipairs(layers[key] or {}) do pts[#pts + 1] = p end
  end
  if layers.ellipse then
    local e = layers.ellipse
    pts[#pts + 1] = { x = e.mx, y = e.my, r = e.a * 2.45 }
  end
  local v = M.view(pts, cols, rows)
  local g = canvas(v)
  if layers.cloud then
    local dens, maxv = {}, 0
    for _, p in ipairs(layers.cloud) do
      local c, r = v:cell(p.x, p.y)
      if c then
        local k = r * 1000 + c
        dens[k] = (dens[k] or 0) + 1
        if dens[k] > maxv then maxv = dens[k] end
      end
    end
    for k, n in pairs(dens) do
      local r, c = k // 1000, k % 1000
      local lvl = math.max(1, math.ceil(#M.SHADES * n / maxv))
      g[r][c] = M.SHADES[lvl]
    end
  end
  if layers.hull and #layers.hull >= 2 then
    local h = layers.hull
    for i = 1, #h do line(v, g, h[i], h[i % #h + 1], "'") end
  end
  for _, a in ipairs(flight.avoid) do circle(v, g, a.x, a.y, a.r, "o") end
  if layers.ellipse then
    local e = layers.ellipse
    circle(v, g, e.mx, e.my, math.max(e.a * 2.45, v.mpc), "*", e.angle, math.max(e.b * 2.45, v.mpc))
  end
  if layers.track then
    local top = math.max(1, layers.top or 1000)
    local tr = layers.track
    for i = 1, #tr - 1 do
      local a, b = tr[i], tr[i + 1]
      local n = math.max(1, math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) / (v.mpc * 0.5)))
      for j = 0, n do
        local t = j / n
        local z = a.z + t * (b.z - a.z)
        local digit = tostring(math.min(9, math.max(0, math.floor(z / top * 9 + 0.5))))
        put(v, g, a.x + t * (b.x - a.x), a.y + t * (b.y - a.y), digit)
      end
    end
  end
  for _, f in ipairs(flight.fields) do put(v, g, f.x, f.y, "F") end
  if flight.radius > v.mpc * 1.5 then circle(v, g, flight.target.x, flight.target.y, flight.radius, "x") end
  put(v, g, flight.target.x, flight.target.y, "X")
  put(v, g, 0, 0, "L")
  local out = {}
  out[#out + 1] = "  +" .. string.rep("-", cols) .. "+  N"
  for r = 1, rows do
    out[#out + 1] = "  |" .. table.concat(g[r]) .. "|" .. (r == 1 and "  ^" or "")
  end
  out[#out + 1] = "  +" .. string.rep("-", cols) .. "+"
  -- Scale bar: a round distance close to 12 columns.
  local want = v.mpc * 12
  local mag = 10 ^ math.floor(math.log(want, 10))
  local nice = mag
  for _, m in ipairs({ 1, 2, 5, 10 }) do if m * mag <= want then nice = m * mag end end
  local ncols = math.max(1, math.floor(nice / v.mpc + 0.5))
  local label = nice >= 1000 and string.format("%g km", nice / 1000) or string.format("%g m", nice)
  out[#out + 1] = "   |" .. string.rep("-", ncols - 1) .. "| " .. label
  return out, v
end

-- Height-time profile: set-point (-) and flown height (#).
function M.profile(track, duration, top, cols, rows)
  cols, rows = cols or 66, rows or 10
  local tmax = 0
  for _, p in ipairs(track) do if p.t > tmax then tmax = p.t end end
  tmax = math.max(tmax, duration)
  local g = {}
  for r = 1, rows do
    g[r] = {}
    for c = 1, cols do g[r][c] = " " end
  end
  local function rc(t, z)
    local c = math.floor(t / tmax * (cols - 1) + 0.5) + 1
    local r = rows - math.floor(math.max(0, z) / top * (rows - 1) + 0.5)
    if r < 1 then r = 1 end
    return c, r
  end
  local dc = math.floor(duration / tmax * (cols - 1) + 0.5) + 1
  for r = 1, rows do g[r][dc] = ":" end
  for _, p in ipairs(track) do
    if p.set and p.set >= 0 and p.t <= duration then
      local c, r = rc(p.t, p.set)
      if g[r][c] == " " or g[r][c] == ":" then g[r][c] = "-" end
    end
  end
  for _, p in ipairs(track) do
    local c, r = rc(p.t, p.z)
    g[r][c] = "#"
  end
  local out = {}
  for r = 1, rows do
    local z = (rows - r) / (rows - 1) * top
    out[#out + 1] = string.format("%6.0f m |%s", z, table.concat(g[r]))
  end
  out[#out + 1] = "         +" .. string.rep("-", cols)
  local axis = {}
  for c = 1, cols do axis[c] = " " end
  for m = 0, math.floor(tmax), 10 do
    local c = math.floor(m / tmax * (cols - 1) + 0.5) + 1
    local s = tostring(m)
    for i = 1, #s do if c + i - 1 <= cols then axis[c + i - 1] = s:sub(i, i) end end
  end
  out[#out + 1] = "          " .. table.concat(axis) .. "  min"
  return out
end

-- Arrow showing where the wind blows TO, from a FROM direction in degrees.
local ARROWS = { "v", "/", "<", "\\", "^", "/", ">", "\\" }
local ARROWS_U = { "↓", "↙", "←", "↖", "↑", "↗", "→", "↘" }
function M.arrow(dir_from, ascii)
  local i = math.floor(((dir_from % 360) + 22.5) / 45) % 8 + 1
  return (ascii and ARROWS or ARROWS_U)[i]
end

-- A simple aligned table. spec: list of {title, width, align}; rows: list of string lists.
function M.table(spec, rows)
  local out = {}
  local function fmt(cells)
    local parts = {}
    for i, s in ipairs(spec) do
      local cell = tostring(cells[i] or "")
      local w = s[2]
      local len = utf8.len(cell) or #cell
      local pad = math.max(0, w - len)
      parts[i] = (s[3] == "l") and (cell .. string.rep(" ", pad)) or (string.rep(" ", pad) .. cell)
    end
    return "  " .. table.concat(parts, "  ")
  end
  local head = {}
  for i, s in ipairs(spec) do head[i] = s[1] end
  out[#out + 1] = fmt(head)
  local rule = {}
  for i, s in ipairs(spec) do rule[i] = string.rep("-", s[2]) end
  out[#out + 1] = fmt(rule)
  for _, r in ipairs(rows) do out[#out + 1] = fmt(r) end
  return out
end

-- A horizontal bar of width w for value in [0, 1].
function M.bar(frac, w)
  frac = math.max(0, math.min(1, frac))
  local n = math.floor(frac * w + 0.5)
  return string.rep("#", n) .. string.rep(".", w - n)
end

M.LEGEND = "  L launch   X target   F field   0-9 track height (9 = ceiling)   o avoid zone"

return M
