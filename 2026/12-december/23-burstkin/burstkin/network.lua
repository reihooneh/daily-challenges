-- Pipe geometry: exact segment-to-segment distances and neighbour lists found through a
-- uniform spatial hash, so building them costs O(n) for a street network instead of O(n^2).
local M = {}

local sqrt, floor, min, max = math.sqrt, math.floor, math.min, math.max

local function point_seg(px, py, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local L2 = dx * dx + dy * dy
  local t = 0
  if L2 > 0 then t = ((px - ax) * dx + (py - ay) * dy) / L2 end
  if t < 0 then t = 0 elseif t > 1 then t = 1 end
  local qx, qy = ax + t * dx - px, ay + t * dy - py
  return sqrt(qx * qx + qy * qy)
end
M.point_seg = point_seg

local function orient(ax, ay, bx, by, cx, cy)
  local v = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
  if v > 0 then return 1 elseif v < 0 then return -1 end
  return 0
end

-- Exact distance between segments AB and CD: zero if they cross, otherwise the smallest of the
-- four endpoint-to-segment distances (the minimum of a convex function on a parallelogram).
function M.seg_seg(ax, ay, bx, by, cx, cy, dx, dy)
  local o1, o2 = orient(ax, ay, bx, by, cx, cy), orient(ax, ay, bx, by, dx, dy)
  local o3, o4 = orient(cx, cy, dx, dy, ax, ay), orient(cx, cy, dx, dy, bx, by)
  if o1 * o2 < 0 and o3 * o4 < 0 then return 0 end
  return min(point_seg(ax, ay, cx, cy, dx, dy), point_seg(bx, by, cx, cy, dx, dy),
    point_seg(cx, cy, ax, ay, bx, by), point_seg(dx, dy, ax, ay, bx, by))
end

-- Neighbour lists within `radius` metres. Each entry: { j = index, d = distance }.
-- Pipes whose service lives never overlap still count: the model handles timing itself.
function M.neighbours(pipes, radius, max_pairs)
  max_pairs = max_pairs or 2000000
  local cell = max(radius, 100)
  local grid = {}
  local function key(ix, iy) return ix * 1000003 + iy end
  for i, p in ipairs(pipes) do
    local x0 = floor((min(p.x1, p.x2) - radius) / cell)
    local x1 = floor((max(p.x1, p.x2) + radius) / cell)
    local y0 = floor((min(p.y1, p.y2) - radius) / cell)
    local y1 = floor((max(p.y1, p.y2) + radius) / cell)
    if (x1 - x0 + 1) * (y1 - y0 + 1) > 4000 then
      error(("pipe %s is too long for neighbour radius %g m"):format(p.id, radius))
    end
    for ix = x0, x1 do
      for iy = y0, y1 do
        local k = key(ix, iy)
        local bucket = grid[k]
        if not bucket then bucket = {}; grid[k] = bucket end
        bucket[#bucket + 1] = i
      end
    end
  end
  local nb = {}
  local pairs_found = 0
  for i = 1, #pipes do nb[i] = {} end
  for i, p in ipairs(pipes) do
    local seen = {}
    local x0 = floor(min(p.x1, p.x2) / cell)
    local x1 = floor(max(p.x1, p.x2) / cell)
    local y0 = floor(min(p.y1, p.y2) / cell)
    local y1 = floor(max(p.y1, p.y2) / cell)
    for ix = x0, x1 do
      for iy = y0, y1 do
        local bucket = grid[key(ix, iy)]
        if bucket then
          for _, j in ipairs(bucket) do
            if j > i and not seen[j] then
              seen[j] = true
              local q = pipes[j]
              local d = M.seg_seg(p.x1, p.y1, p.x2, p.y2, q.x1, q.y1, q.x2, q.y2)
              if d <= radius then
                nb[i][#nb[i] + 1] = { j = j, d = d }
                nb[j][#nb[j] + 1] = { j = i, d = d }
                pairs_found = pairs_found + 1
                if pairs_found > max_pairs then error("too many neighbour pairs; lower --radius") end
              end
            end
          end
        end
      end
    end
  end
  for i = 1, #pipes do table.sort(nb[i], function(a, b) return a.j < b.j end) end
  return nb
end

-- Brute-force neighbour lists, used by the tests to check the spatial hash.
function M.neighbours_brute(pipes, radius)
  local nb = {}
  for i = 1, #pipes do nb[i] = {} end
  for i = 1, #pipes do
    for j = 1, #pipes do
      if i ~= j then
        local p, q = pipes[i], pipes[j]
        local d = M.seg_seg(p.x1, p.y1, p.x2, p.y2, q.x1, q.y1, q.x2, q.y2)
        if d <= radius then nb[i][#nb[i] + 1] = { j = j, d = d } end
      end
    end
  end
  return nb
end

return M
