-- Small dense linear algebra and a reproducible random-number generator.
-- Matrices are tables of rows, 1-indexed: A[i][j].
local M = {}

-- Cholesky factor A = L L^T (lower triangular). Returns L, or nil and a message.
function M.cholesky(A, n)
  local L = {}
  for i = 1, n do
    local Li = {}
    for j = 1, n do Li[j] = 0.0 end
    L[i] = Li
  end
  for j = 1, n do
    local Lj = L[j]
    local s = A[j][j]
    for k = 1, j - 1 do s = s - Lj[k] * Lj[k] end
    if not (s > 0) then return nil, "matrix is not positive definite" end -- luacheck: ignore 581 (catches NaN)
    local d = math.sqrt(s)
    Lj[j] = d
    for i = j + 1, n do
      local Li = L[i]
      local t = A[i][j]
      for k = 1, j - 1 do t = t - Li[k] * Lj[k] end
      Li[j] = t / d
    end
  end
  return L
end

-- Cholesky with growing diagonal jitter for nearly singular covariance matrices.
function M.cholesky_jitter(A, n, base)
  local jitter = 0.0
  local scale = 0.0
  for i = 1, n do scale = math.max(scale, math.abs(A[i][i])) end
  if scale == 0 then scale = 1 end
  for attempt = 0, 8 do
    if attempt > 0 then jitter = (base or 1e-10) * scale * 10 ^ (attempt - 1) end
    local B = A
    if jitter > 0 then
      B = {}
      for i = 1, n do
        local row = {}
        for j = 1, n do row[j] = A[i][j] end
        row[i] = row[i] + jitter
        B[i] = row
      end
    end
    local L = M.cholesky(B, n)
    if L then return L, jitter end
  end
  return nil, "covariance could not be factorised"
end

-- Solve L y = b (forward substitution).
function M.forward(L, b, n)
  local y = {}
  for i = 1, n do
    local Li = L[i]
    local s = b[i]
    for k = 1, i - 1 do s = s - Li[k] * y[k] end
    y[i] = s / Li[i]
  end
  return y
end

-- Solve L^T x = y (back substitution).
function M.backward(L, y, n)
  local x = {}
  for i = n, 1, -1 do
    local s = y[i]
    for k = i + 1, n do s = s - L[k][i] * x[k] end
    x[i] = s / L[i][i]
  end
  return x
end

function M.chol_solve(L, b, n)
  return M.backward(L, M.forward(L, b, n), n)
end

function M.logdet_chol(L, n)
  local s = 0.0
  for i = 1, n do s = s + math.log(L[i][i]) end
  return 2 * s
end

-- Reference solver for tests: Gaussian elimination with partial pivoting. Returns x and log|det|.
function M.gauss_solve(A, b, n)
  local a, r = {}, {}
  for i = 1, n do
    a[i] = {}
    for j = 1, n do a[i][j] = A[i][j] end
    r[i] = b[i]
  end
  local logdet = 0.0
  for c = 1, n do
    local p, best = c, math.abs(a[c][c])
    for i = c + 1, n do
      if math.abs(a[i][c]) > best then p, best = i, math.abs(a[i][c]) end
    end
    if best == 0 then return nil end
    a[c], a[p] = a[p], a[c]
    r[c], r[p] = r[p], r[c]
    logdet = logdet + math.log(math.abs(a[c][c]))
    for i = c + 1, n do
      local f = a[i][c] / a[c][c]
      if f ~= 0 then
        for j = c, n do a[i][j] = a[i][j] - f * a[c][j] end
        r[i] = r[i] - f * r[c]
      end
    end
  end
  local x = {}
  for i = n, 1, -1 do
    local s = r[i]
    for j = i + 1, n do s = s - a[i][j] * x[j] end
    x[i] = s / a[i][i]
  end
  return x, logdet
end

-- Eigen-decomposition of a symmetric 2x2 matrix [[a, b], [b, c]]: values (big first) and the
-- angle of the first eigenvector from the x axis.
function M.eig2(a, b, c)
  local tr, det = a + c, a * c - b * b
  local disc = math.sqrt(math.max(0, tr * tr / 4 - det))
  local l1, l2 = tr / 2 + disc, tr / 2 - disc
  local ang
  if math.abs(b) > 1e-300 then
    ang = math.atan(l1 - a, b)
  else
    ang = (a >= c) and 0 or math.pi / 2
  end
  return l1, l2, ang
end

-- splitmix64: tiny, fast and statistically sound for simulation; Lua 5.4 integers wrap.
local RNG = {}
RNG.__index = RNG

function M.rng(seed)
  local s = math.tointeger(seed) or 0
  return setmetatable({ state = s ~ 0x5DEECE66D, spare = nil }, RNG)
end

function RNG:next()
  self.state = self.state + 0x9E3779B97F4A7C15
  local z = self.state
  z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
  z = (z ~ (z >> 27)) * 0x94D049BB133111EB
  return z ~ (z >> 31)
end

-- Uniform on the open interval (0, 1).
function RNG:uniform()
  return ((self:next() >> 11) + 0.5) * (1.0 / 9007199254740992.0)
end

-- Standard normal by Box-Muller, caching the second value.
function RNG:normal()
  if self.spare then
    local s = self.spare
    self.spare = nil
    return s
  end
  local u1, u2 = self:uniform(), self:uniform()
  local r = math.sqrt(-2 * math.log(u1))
  self.spare = r * math.sin(2 * math.pi * u2)
  return r * math.cos(2 * math.pi * u2)
end

return M
