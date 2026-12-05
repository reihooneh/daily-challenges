-- A self-contained SVG flight sheet: map, height profile and the wind by height.
-- No scripts, no external references; every piece of text from the input is escaped.
local wind = require("layerhop.wind")

local M = {}

function M.escape(s)
  return (tostring(s):gsub("[&<>\"']", {
    ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;",
  }))
end
local esc = M.escape

local function f1(x) return string.format("%.1f", x) end

-- Height colour ramp: dawn violet (low) to burner orange (high).
local function ramp(t)
  t = math.max(0, math.min(1, t))
  local stops = { { 0, 94, 84, 214 }, { 0.5, 230, 92, 150 }, { 1, 255, 170, 60 } }
  for i = 1, #stops - 1 do
    local a, b = stops[i], stops[i + 1]
    if t <= b[1] then
      local u = (t - a[1]) / (b[1] - a[1])
      return string.format("rgb(%d,%d,%d)", math.floor(a[2] + u * (b[2] - a[2])),
        math.floor(a[3] + u * (b[3] - a[3])), math.floor(a[4] + u * (b[4] - a[4])))
    end
  end
  return "rgb(255,170,60)"
end

-- data: flight, track (full model), top (height scale), cloud, ellipse, hull, model (GP), plan.
function M.render(data)
  local fl = data.flight
  local W, H = 980, 640
  local o = {}
  local function add(s) o[#o + 1] = s end
  add(string.format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d" font-family="Helvetica, Arial, sans-serif">', W, H, W, H))
  add('<defs><linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#141a3a"/><stop offset="1" stop-color="#2b2350"/></linearGradient></defs>')
  add(string.format('<rect width="%d" height="%d" fill="url(#sky)"/>', W, H))
  add(string.format('<text x="28" y="40" fill="#ffd9a0" font-size="22" font-weight="bold">%s</text>', esc(fl.name)))
  add(string.format('<text x="28" y="62" fill="#b9b3e0" font-size="13">%s</text>', esc(data.subtitle or "")))

  -- Map panel.
  local mx, my, mw, mh = 28, 80, 560, 530
  add(string.format('<rect x="%d" y="%d" width="%d" height="%d" rx="10" fill="#0f1430" stroke="#3a3f75"/>', mx, my, mw, mh))
  local pts = { { x = 0, y = 0 }, { x = fl.target.x, y = fl.target.y } }
  for _, p in ipairs(data.track or {}) do pts[#pts + 1] = p end
  for _, p in ipairs(data.cloud or {}) do pts[#pts + 1] = p end
  for _, p in ipairs(data.hull or {}) do pts[#pts + 1] = p end
  for _, p in ipairs(fl.fields) do pts[#pts + 1] = p end
  for _, a in ipairs(fl.avoid) do
    pts[#pts + 1] = { x = a.x - a.r, y = a.y - a.r }
    pts[#pts + 1] = { x = a.x + a.r, y = a.y + a.r }
  end
  local minx, maxx, miny, maxy = math.huge, -math.huge, math.huge, -math.huge
  for _, p in ipairs(pts) do
    minx, maxx = math.min(minx, p.x), math.max(maxx, p.x)
    miny, maxy = math.min(miny, p.y), math.max(maxy, p.y)
  end
  local span = math.max(maxx - minx, maxy - miny, 300) * 1.12
  local cx, cy = (minx + maxx) / 2, (miny + maxy) / 2
  local scale = (mw - 40) / span
  local function X(x) return mx + mw / 2 + (x - cx) * scale end
  local function Y(y) return my + mh / 2 - (y - cy) * scale end
  -- Grid every "nice" kilometre.
  local step = 10 ^ math.floor(math.log(span / 4, 10))
  if span / step > 10 then step = step * 2 end
  for gx = math.ceil((cx - span / 2) / step) * step, cx + span / 2, step do
    local px = X(gx)
    if px > mx + 4 and px < mx + mw - 4 then
      add(string.format('<line x1="%s" y1="%d" x2="%s" y2="%d" stroke="#1d2350"/>', f1(px), my + 4, f1(px), my + mh - 4))
    end
  end
  for gy = math.ceil((cy - span / 2) / step) * step, cy + span / 2, step do
    local py = Y(gy)
    if py > my + 4 and py < my + mh - 4 then
      add(string.format('<line x1="%d" y1="%s" x2="%d" y2="%s" stroke="#1d2350"/>', mx + 4, f1(py), mx + mw - 4, f1(py)))
    end
  end
  if data.hull and #data.hull >= 3 then
    local s = {}
    for _, p in ipairs(data.hull) do s[#s + 1] = f1(X(p.x)) .. "," .. f1(Y(p.y)) end
    add('<polygon points="' .. table.concat(s, " ") .. '" fill="#6f63d9" fill-opacity="0.12" stroke="#8f86f0" stroke-dasharray="5 4"/>')
  end
  for _, a in ipairs(fl.avoid) do
    add(string.format('<circle cx="%s" cy="%s" r="%s" fill="#ff4d6d" fill-opacity="0.12" stroke="#ff4d6d" stroke-dasharray="3 3"/>', f1(X(a.x)), f1(Y(a.y)), f1(a.r * scale)))
    add(string.format('<text x="%s" y="%s" fill="#ff8fa3" font-size="11" text-anchor="middle">%s</text>', f1(X(a.x)), f1(Y(a.y) + 4), esc(a.name)))
  end
  for _, p in ipairs(data.cloud or {}) do
    add(string.format('<circle cx="%s" cy="%s" r="1.8" fill="#9be7ff" fill-opacity="0.45"/>', f1(X(p.x)), f1(Y(p.y))))
  end
  if data.ellipse then
    local e = data.ellipse
    add(string.format('<ellipse cx="%s" cy="%s" rx="%s" ry="%s" transform="rotate(%s %s %s)" fill="none" stroke="#9be7ff" stroke-width="1.5"/>',
      f1(X(e.mx)), f1(Y(e.my)), f1(math.max(e.a * 2.45 * scale, 2)), f1(math.max(e.b * 2.45 * scale, 2)),
      f1(-math.deg(e.angle)), f1(X(e.mx)), f1(Y(e.my))))
  end
  local tr = data.track or {}
  local top = math.max(1, data.top or 1000)
  for i = 1, #tr - 1 do
    local a, b = tr[i], tr[i + 1]
    add(string.format('<line x1="%s" y1="%s" x2="%s" y2="%s" stroke="%s" stroke-width="3" stroke-linecap="round"/>',
      f1(X(a.x)), f1(Y(a.y)), f1(X(b.x)), f1(Y(b.y)), ramp((a.z + b.z) / 2 / top)))
  end
  for _, f in ipairs(fl.fields) do
    add(string.format('<rect x="%s" y="%s" width="9" height="9" fill="#5ad19a"/>', f1(X(f.x) - 4.5), f1(Y(f.y) - 4.5)))
    add(string.format('<text x="%s" y="%s" fill="#a5efc9" font-size="11">%s</text>', f1(X(f.x) + 8), f1(Y(f.y) + 4), esc(f.name)))
  end
  add(string.format('<circle cx="%s" cy="%s" r="%s" fill="none" stroke="#ffd166" stroke-width="2"/>', f1(X(fl.target.x)), f1(Y(fl.target.y)), f1(math.max(6, fl.radius * scale))))
  add(string.format('<text x="%s" y="%s" fill="#ffd166" font-size="12" font-weight="bold" text-anchor="end">TARGET</text>', f1(X(fl.target.x) - 10), f1(Y(fl.target.y) + 18)))
  add(string.format('<circle cx="%s" cy="%s" r="6" fill="#ffffff"/>', f1(X(0)), f1(Y(0))))
  add(string.format('<text x="%s" y="%s" fill="#ffffff" font-size="12">launch</text>', f1(X(0) + 9), f1(Y(0) + 4)))
  local bar = step * scale
  add(string.format('<line x1="%d" y1="%d" x2="%s" y2="%d" stroke="#ddd" stroke-width="2"/>', mx + 16, my + mh - 18, f1(mx + 16 + bar), my + mh - 18))
  add(string.format('<text x="%d" y="%d" fill="#ddd" font-size="11">%s</text>', mx + 16, my + mh - 24,
    step >= 1000 and string.format("%g km", step / 1000) or string.format("%g m", step)))
  add(string.format('<text x="%d" y="%d" fill="#ddd" font-size="13" text-anchor="middle">N &#8593;</text>', mx + mw - 22, my + 22))

  -- Profile panel.
  local px, py, pw, ph = 612, 80, 340, 250
  add(string.format('<rect x="%d" y="%d" width="%d" height="%d" rx="10" fill="#0f1430" stroke="#3a3f75"/>', px, py, pw, ph))
  add(string.format('<text x="%d" y="%d" fill="#ffd9a0" font-size="13" font-weight="bold">Height through the flight</text>', px + 14, py + 22))
  local tmax = fl.duration
  for _, p in ipairs(tr) do tmax = math.max(tmax, p.t) end
  local function PX(t) return px + 40 + t / tmax * (pw - 56) end
  local function PY(z) return py + ph - 28 - z / top * (ph - 64) end
  for k = 0, 4 do
    local z = top * k / 4
    add(string.format('<line x1="%d" y1="%s" x2="%d" y2="%s" stroke="#1d2350"/><text x="%d" y="%s" fill="#8b86b8" font-size="10" text-anchor="end">%d</text>',
      px + 40, f1(PY(z)), px + pw - 16, f1(PY(z)), px + 36, f1(PY(z) + 3), math.floor(z)))
  end
  local sp, fp = {}, {}
  for _, p in ipairs(tr) do
    if p.set and p.set >= 0 and p.t <= fl.duration then sp[#sp + 1] = f1(PX(p.t)) .. "," .. f1(PY(p.set)) end
    fp[#fp + 1] = f1(PX(p.t)) .. "," .. f1(PY(p.z))
  end
  if #sp > 1 then add('<polyline points="' .. table.concat(sp, " ") .. '" fill="none" stroke="#8f86f0" stroke-dasharray="4 3"/>') end
  if #fp > 1 then add('<polyline points="' .. table.concat(fp, " ") .. '" fill="none" stroke="#ffaa3c" stroke-width="2"/>') end
  add(string.format('<text x="%d" y="%d" fill="#8b86b8" font-size="10">plan (dashed), flown height (orange); m above launch by minute</text>', px + 14, py + ph - 8))

  -- Wind-by-height panel: arrows point where the wind blows TO, length = speed.
  local wx, wy, ww, wh = 612, 344, 340, 266
  add(string.format('<rect x="%d" y="%d" width="%d" height="%d" rx="10" fill="#0f1430" stroke="#3a3f75"/>', wx, wy, ww, wh))
  add(string.format('<text x="%d" y="%d" fill="#ffd9a0" font-size="13" font-weight="bold">Wind by height at launch</text>', wx + 14, wy + 22))
  if data.model then
    local rows = 8
    for i = 0, rows - 1 do
      local h = top * (rows - 1 - i) / (rows - 1)
      local u, v, var = wind.predict(data.model, h, 0)
      local spd, dir = wind.to_dir(u, v)
      local yy = wy + 48 + i * 27
      local ax = wx + 135
      local len = math.min(60, spd * 6)
      local ex, ey = ax + len * (u / math.max(spd, 1e-9)), yy - len * (v / math.max(spd, 1e-9))
      add(string.format('<text x="%d" y="%s" fill="#b9b3e0" font-size="11" text-anchor="end">%d m</text>', wx + 70, f1(yy + 4), math.floor(h)))
      add(string.format('<line x1="%d" y1="%s" x2="%s" y2="%s" stroke="%s" stroke-width="2.5" stroke-linecap="round"/><circle cx="%s" cy="%s" r="3" fill="%s"/>',
        ax, f1(yy), f1(ex), f1(ey), ramp(h / top), f1(ex), f1(ey), ramp(h / top)))
      add(string.format('<text x="%d" y="%s" fill="#b9b3e0" font-size="11">%.1f m/s from %03d&#176; &#177;%.1f</text>', wx + 205, f1(yy + 4), spd, math.floor(dir + 0.5) % 360, math.sqrt(var)))
    end
  end
  add('</svg>')
  return table.concat(o, "\n") .. "\n"
end

return M
