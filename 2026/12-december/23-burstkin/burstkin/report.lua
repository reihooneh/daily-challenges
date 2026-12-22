-- Output: a text map of the network shaded by risk, tables, a record-and-forecast timeline,
-- and an SVG drawing in the style of an engineer's blueprint (cyanotype).
local M = {}
local floor, max, min = math.floor, math.max, math.min

M.GLYPHS = { ".", ":", "-", "=", "#", "@" }

local function bounds(pipes)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, p in ipairs(pipes) do
    x0 = min(x0, p.x1, p.x2); x1 = max(x1, p.x1, p.x2)
    y0 = min(y0, p.y1, p.y2); y1 = max(y1, p.y1, p.y2)
  end
  if x1 - x0 < 1 then x1 = x0 + 1 end
  if y1 - y0 < 1 then y1 = y0 + 1 end
  return x0, y0, x1, y1
end

-- Zero gets the first glyph; positive values are cut into the other glyphs by quantile.
function M.levels(values, active)
  local v = {}
  for i, x in pairs(values) do if (not active or active[i]) and x > 0 then v[#v + 1] = x end end
  table.sort(v)
  local cuts = {}
  local n = #M.GLYPHS - 1
  for q = 1, n - 1 do
    cuts[q] = #v > 0 and v[max(1, floor(#v * q / n + 0.5))] or 0
  end
  return cuts
end

local function level_of(x, cuts)
  if not (x > 0) then return 1 end
  local l = 2
  for q = 1, #cuts do if x > cuts[q] then l = q + 2 end end
  return l
end
M.level_of = level_of

-- Draw pipes on a character grid. `marks[i]` (a character) overrides the shading of pipe i.
function M.text_map(pipes, values, opts)
  opts = opts or {}
  local W = opts.width or 72
  local x0, y0, x1, y1 = bounds(pipes)
  local H = max(8, min(60, floor(W * (y1 - y0) / (x1 - x0) / 2 + 0.5)))
  local grid, lev = {}, {}
  for r = 1, H do
    grid[r], lev[r] = {}, {}
    for c = 1, W do grid[r][c] = " "; lev[r][c] = 0 end
  end
  local cuts = M.levels(values, opts.active)
  local function plot(i, p)
    local mark = opts.marks and opts.marks[i]
    local l = mark and 99 or level_of(values[i] or 0, cuts)
    local g = mark or M.GLYPHS[l]
    if opts.active and not opts.active[i] then l, g = 0, " " end
    local cx1 = (p.x1 - x0) / (x1 - x0) * (W - 1) + 1
    local cy1 = (y1 - p.y1) / (y1 - y0) * (H - 1) + 1
    local cx2 = (p.x2 - x0) / (x1 - x0) * (W - 1) + 1
    local cy2 = (y1 - p.y2) / (y1 - y0) * (H - 1) + 1
    local steps = max(1, floor(2 * max(math.abs(cx2 - cx1), math.abs(cy2 - cy1)) + 1))
    for s = 0, steps do
      local t = s / steps
      local c = floor(cx1 + t * (cx2 - cx1) + 0.5)
      local r = floor(cy1 + t * (cy2 - cy1) + 0.5)
      if r >= 1 and r <= H and c >= 1 and c <= W and l >= lev[r][c] then
        lev[r][c] = l; grid[r][c] = g
      end
    end
  end
  for i, p in ipairs(pipes) do plot(i, p) end
  local lines = {}
  for r = 1, H do lines[r] = "  " .. table.concat(grid[r]):gsub("%s+$", "") end
  local legend = {}
  local f = opts.fmt or function(x) return ("%.3g"):format(x) end
  legend[1] = M.GLYPHS[1] .. " none"
  for q = 2, #M.GLYPHS do
    local lo = q == 2 and 0 or cuts[q - 2]
    legend[#legend + 1] = ("%s >%s"):format(M.GLYPHS[q], f(lo))
  end
  lines[#lines + 1] = "  " .. table.concat(legend, "   ")
  lines[#lines + 1] = ("  %.0f m across, %.0f m tall; one character is about %.0f m"):format(x1 - x0, y1 - y0, (x1 - x0) / W)
  return lines
end

function M.bar(x, xmax, width)
  if not (xmax > 0) then return "" end
  local n = floor(width * x / xmax + 0.5)
  return string.rep("#", max(0, min(width, n)))
end

-- Breaks per year in the record, then the forecast mean with its 90% band.
function M.timeline(ctx, fc)
  local counts = {}
  local nyears = floor((ctx.T1 - ctx.T0) + 0.5)
  for y = 1, nyears do counts[y] = 0 end
  for b = 1, ctx.nb do
    local y = min(nyears, floor(ctx.bt[b] - ctx.T0) + 1)
    counts[y] = counts[y] + 1
  end
  local top = 1
  for _, c in ipairs(counts) do top = max(top, c) end
  if fc then for _, y in ipairs(fc.years) do top = max(top, y.hi) end end
  local lines = {}
  local W = 46
  for y = 1, nyears do
    local yr = floor(ctx.T0 + y - 1 + 1e-9)
    lines[#lines + 1] = ("  %d  %-" .. W .. "s %4d"):format(yr, M.bar(counts[y], top, W), counts[y])
  end
  if fc then
    for y, r in ipairs(fc.years) do
      local yr = floor(ctx.T1 + y - 1 + 1e-9)
      local row = {}
      local lo, mid, hi = floor(W * r.lo / top + 0.5), floor(W * r.mean / top + 0.5), floor(W * r.hi / top + 0.5)
      for c = 1, W do
        if c <= lo then row[c] = "="
        elseif c <= hi then row[c] = (c == mid) and "|" or "-"
        else row[c] = " " end
      end
      if mid >= 1 and mid <= W then row[mid] = "|" end
      lines[#lines + 1] = ("  %d  %s %4.0f  (90%%: %.0f-%.0f) forecast"):format(yr, table.concat(row), r.mean, r.lo, r.hi)
    end
  end
  return lines
end

function M.table(headers, rows, aligns)
  local w = {}
  for c, h in ipairs(headers) do w[c] = #h end
  for _, r in ipairs(rows) do for c, v in ipairs(r) do w[c] = max(w[c], #tostring(v)) end end
  local function fmt(r)
    local cells = {}
    for c, v in ipairs(r) do
      local s = tostring(v)
      if (aligns and aligns:sub(c, c) == "l") then cells[c] = s .. string.rep(" ", w[c] - #s)
      else cells[c] = string.rep(" ", w[c] - #s) .. s end
    end
    return (("  " .. table.concat(cells, "  ")):gsub("%s+$", ""))
  end
  local out = { fmt(headers) }
  local rule = {}
  for c = 1, #headers do rule[c] = string.rep("-", w[c]) end
  out[#out + 1] = "  " .. table.concat(rule, "  ")
  for _, r in ipairs(rows) do out[#out + 1] = fmt(r) end
  return out
end

local function xml(s)
  return (tostring(s):gsub("[&<>\"']", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" }))
end
M.xml = xml

-- Blueprint drawing: risk as line weight, planned replacements double-ruled, past breaks as
-- small crosses, a title block, scale bar and north arrow. No fonts or images are loaded.
function M.svg(ctx, values, opts)
  opts = opts or {}
  local pipes = ctx.data.pipes
  local x0, y0, x1, y1 = bounds(pipes)
  local Wd = 960
  local pad = 40
  local scale = (Wd - 2 * pad) / (x1 - x0)
  local Hd = floor((y1 - y0) * scale + 2 * pad + 110)
  local function X(x) return ("%.1f"):format(pad + (x - x0) * scale) end
  local function Y(y) return ("%.1f"):format(pad + (y1 - y) * scale) end
  local vmax = 0
  for _, v in pairs(values) do if v > vmax then vmax = v end end
  local out = {}
  local function add(s) out[#out + 1] = s end
  add(('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" role="img" aria-labelledby="t d">')
    :format(Wd, Hd, Wd, Hd))
  add(('<title id="t">%s</title><desc id="d">%s</desc>'):format(xml(opts.title or "Burstkin risk plan"),
    xml(opts.desc or "Water mains drawn with line weight proportional to forecast risk")))
  add('<defs><pattern id="g" width="20" height="20" patternUnits="userSpaceOnUse">' ..
    '<path d="M20 0H0V20" fill="none" stroke="#3d6fb5" stroke-width="0.5" opacity="0.55"/></pattern></defs>')
  add(('<rect width="%d" height="%d" fill="#0f3b7a"/><rect width="%d" height="%d" fill="url(#g)"/>'):format(Wd, Hd, Wd, Hd))
  add(('<rect x="12" y="12" width="%d" height="%d" fill="none" stroke="#e8f1ff" stroke-width="1.5"/>'):format(Wd - 24, Hd - 24))
  add('<g stroke-linecap="round" fill="none">')
  local chosen = opts.chosen or {}
  for i, p in ipairs(pipes) do
    local active = not p.removed or p.removed > ctx.T1
    local v = values[i] or 0
    local wgt = active and (0.6 + 5.5 * (vmax > 0 and math.sqrt(v / vmax) or 0)) or 0.5
    local op = active and (0.45 + 0.55 * (vmax > 0 and math.sqrt(v / vmax) or 0)) or 0.25
    local dash = active and "" or ' stroke-dasharray="3 4"'
    add(('<line x1="%s" y1="%s" x2="%s" y2="%s" stroke="#e8f1ff" stroke-width="%.2f" opacity="%.2f"%s><title>%s %s %d mm, %d</title></line>')
      :format(X(p.x1), Y(p.y1), X(p.x2), Y(p.y2), wgt, op, dash, xml(p.id), xml(p.material), p.diameter, floor(p.installed)))
    if chosen[i] then
      add(('<line x1="%s" y1="%s" x2="%s" y2="%s" stroke="#ffd166" stroke-width="7" opacity="0.9"/>'):format(X(p.x1), Y(p.y1), X(p.x2), Y(p.y2)))
      add(('<line x1="%s" y1="%s" x2="%s" y2="%s" stroke="#0f3b7a" stroke-width="3"/>'):format(X(p.x1), Y(p.y1), X(p.x2), Y(p.y2)))
    end
  end
  add('</g><g stroke="#ff9e9e" stroke-width="1.2">')
  for b = 1, ctx.nb do
    if ctx.bt[b] >= ctx.T1 - (opts.recent_years or 2) then
      local p = pipes[ctx.bp[b]]
      local cx, cy = pad + ((p.x1 + p.x2) / 2 - x0) * scale, pad + (y1 - (p.y1 + p.y2) / 2) * scale
      add(('<path d="M%.1f %.1fl6 6m0 -6l-6 6"/>'):format(cx - 3, cy - 3))
    end
  end
  add('</g>')
  -- scale bar and north arrow
  local sb = 10 ^ floor(math.log(x1 - x0, 10))
  if sb * scale > 300 then sb = sb / 2 end
  local by = Hd - 70
  add(('<g fill="#e8f1ff" stroke="#e8f1ff" font-family="ui-monospace, Menlo, Consolas, monospace" font-size="12">' ..
    '<line x1="%d" y1="%d" x2="%.1f" y2="%d" stroke-width="2"/><text x="%d" y="%d" stroke="none">%d m</text>' ..
    '<path d="M%d %d l8 22 l-8 -6 l-8 6z" stroke="none"/><text x="%d" y="%d" stroke="none">N</text></g>')
    :format(pad, by, pad + sb * scale, by, pad, by + 18, floor(sb), pad + 380, by - 28, pad + 376, by + 10))
  -- title block
  local tbw, tbh = 420, 84
  local tx, ty = Wd - tbw - 24, Hd - tbh - 24
  add(('<g font-family="ui-monospace, Menlo, Consolas, monospace" fill="#e8f1ff"><rect x="%d" y="%d" width="%d" height="%d" fill="#0f3b7a" stroke="#e8f1ff"/>')
    :format(tx, ty, tbw, tbh))
  add(('<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="#e8f1ff"/>'):format(tx, ty + 30, tx + tbw, ty + 30))
  add(('<text x="%d" y="%d" font-size="16" font-weight="700" letter-spacing="2">%s</text>'):format(tx + 10, ty + 21, xml(opts.heading or "BURSTKIN")))
  local lines = opts.lines or {}
  for k, s in ipairs(lines) do
    if k <= 3 then add(('<text x="%d" y="%d" font-size="11">%s</text>'):format(tx + 10, ty + 30 + 16 * k, xml(s))) end
  end
  add('</g></svg>')
  return table.concat(out, "\n") .. "\n"
end

return M
