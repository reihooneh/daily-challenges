-- Numerical building blocks: random numbers, special functions, small dense linear algebra,
-- one-dimensional maximisation. Everything here is checked in test/test_burstkin.lua.
local M = {}

local exp, log, sqrt, abs, floor = math.exp, math.log, math.sqrt, math.abs, math.floor

---------------------------------------------------------------------------------------------
-- Random numbers: xoshiro256** (Blackman & Vigna 2018) seeded by splitmix64.
-- Lua 5.4 integers are 64-bit and wrap on overflow, which is exactly what both generators need.
---------------------------------------------------------------------------------------------
local Rng = {}
Rng.__index = Rng

local function rotl(x, k) return (x << k) | (x >> (64 - k)) end

function M.rng(seed)
  local s = math.tointeger(seed) or floor(seed)
  local state = {}
  for i = 1, 4 do
    s = s + 0x9E3779B97F4A7C15
    local z = s
    z = (z ~ (z >> 30)) * -4658895280553007687 -- 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * -7723592293110705685 -- 0x94D049BB133111EB
    state[i] = z ~ (z >> 31)
  end
  return setmetatable({ s = state, spare = nil }, Rng)
end

function Rng:next64()
  local s = self.s
  local result = rotl(s[2] * 5, 7) * 9
  local t = s[2] << 17
  s[3] = s[3] ~ s[1]; s[4] = s[4] ~ s[2]; s[2] = s[2] ~ s[3]; s[1] = s[1] ~ s[4]
  s[3] = s[3] ~ t; s[4] = rotl(s[4], 45)
  return result
end

-- Uniform on the open interval (0, 1): 53 random bits, never exactly 0 or 1.
function Rng:uniform()
  return ((self:next64() >> 11) + 0.5) * (1.0 / 9007199254740992.0)
end

function Rng:normal()
  if self.spare then local z = self.spare; self.spare = nil; return z end
  local u1, u2 = self:uniform(), self:uniform()
  local r = sqrt(-2 * log(u1))
  self.spare = r * math.sin(2 * math.pi * u2)
  return r * math.cos(2 * math.pi * u2)
end

-- Poisson by inversion; large means are split into exact Poisson pieces of mean <= 20
-- (a sum of independent Poissons is Poisson), so the sampler is exact at any mean.
function Rng:poisson(mean)
  if not (mean >= 0) then error("poisson mean must be non-negative") end
  if mean > 1e7 then error("poisson mean too large (" .. mean .. ")") end
  local total = 0
  while mean > 20 do
    total = total + self:poisson(20); mean = mean - 20
  end
  local L, k, p = exp(-mean), 0, self:uniform()
  local cdf, term = L, L
  while p > cdf do
    k = k + 1; term = term * mean / k; cdf = cdf + term
    if k > 200 then break end
  end
  return total + k
end

function Rng:int(n) return 1 + floor(self:uniform() * n) end

---------------------------------------------------------------------------------------------
-- Special functions
---------------------------------------------------------------------------------------------

-- Complementary error function, Numerical Recipes erfcc (fractional error < 1.2e-7).
function M.erfc(x)
  local z = abs(x)
  local t = 1 / (1 + 0.5 * z)
  local r = t * exp(-z * z - 1.26551223 + t * (1.00002368 + t * (0.37409196 + t * (0.09678418 +
    t * (-0.18628806 + t * (0.27886807 + t * (-1.13520398 + t * (1.48851587 +
    t * (-0.82215223 + t * 0.17087277)))))))))
  if x >= 0 then return r else return 2 - r end
end

function M.normal_cdf(x) return 0.5 * M.erfc(-x / sqrt(2)) end

-- Inverse normal CDF, Acklam's rational approximation refined by one Halley step.
function M.normal_quantile(p)
  if p <= 0 or p >= 1 then error("normal_quantile needs 0 < p < 1") end
  local a = { -3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02,
    1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00 }
  local b = { -5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02,
    6.680131188771972e+01, -1.328068155288572e+01 }
  local c = { -7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00,
    -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00 }
  local d = { 7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00,
    3.754408661907416e+00 }
  local q, x
  if p < 0.02425 then
    q = sqrt(-2 * log(p))
    x = (((((c[1] * q + c[2]) * q + c[3]) * q + c[4]) * q + c[5]) * q + c[6]) /
      ((((d[1] * q + d[2]) * q + d[3]) * q + d[4]) * q + 1)
  elseif p > 1 - 0.02425 then
    q = sqrt(-2 * log(1 - p))
    x = -(((((c[1] * q + c[2]) * q + c[3]) * q + c[4]) * q + c[5]) * q + c[6]) /
      ((((d[1] * q + d[2]) * q + d[3]) * q + d[4]) * q + 1)
  else
    q = p - 0.5
    local r = q * q
    x = (((((a[1] * r + a[2]) * r + a[3]) * r + a[4]) * r + a[5]) * r + a[6]) * q /
      (((((b[1] * r + b[2]) * r + b[3]) * r + b[4]) * r + b[5]) * r + 1)
  end
  local e = M.normal_cdf(x) - p
  local u = e * sqrt(2 * math.pi) * exp(x * x / 2)
  return x - u / (1 + x * u / 2)
end

-- Upper tail of chi-square with 1 or 2 degrees of freedom (all the boundary tests need).
function M.chi2_sf(x, df)
  if x <= 0 then return 1 end
  if df == 1 then return M.erfc(sqrt(x / 2)) end
  if df == 2 then return exp(-x / 2) end
  error("chi2_sf supports df 1 and 2")
end

-- Kolmogorov distribution: P(sqrt(n) D_n > lambda) asymptotically, with Stephens' (1970)
-- small-sample correction applied by the caller through `ks_pvalue`.
function M.kolmogorov_sf(lambda)
  if lambda < 0.2 then return 1 end
  local s = 0
  for j = 1, 100 do
    local term = 2 * (-1) ^ (j - 1) * exp(-2 * j * j * lambda * lambda)
    s = s + term
    if abs(term) < 1e-12 then break end
  end
  return math.max(0, math.min(1, s))
end

-- One-sample KS test of values in (0,1) against Uniform(0,1).
function M.ks_uniform(u)
  local n = #u
  if n == 0 then return 0, 1 end
  local v = {}
  for i = 1, n do v[i] = u[i] end
  table.sort(v)
  local D = 0
  for i = 1, n do
    D = math.max(D, i / n - v[i], v[i] - (i - 1) / n)
  end
  local sn = sqrt(n)
  return D, M.kolmogorov_sf((sn + 0.12 + 0.11 / sn) * D)
end

function M.quantile(sorted, p)
  local n = #sorted
  if n == 0 then return 0 / 0 end
  local h = (n - 1) * p + 1
  local lo = floor(h)
  local hi = math.min(n, lo + 1)
  return sorted[lo] + (h - lo) * (sorted[hi] - sorted[lo])
end

---------------------------------------------------------------------------------------------
-- Dense linear algebra (matrices are arrays of rows)
---------------------------------------------------------------------------------------------
function M.zeros(n, m)
  local A = {}
  for i = 1, n do
    local row = {}
    for j = 1, (m or n) do row[j] = 0 end
    A[i] = row
  end
  return A
end

-- Cholesky factor L (lower) of a symmetric positive definite matrix, or nil if not SPD.
function M.cholesky(A)
  local n = #A
  local L = M.zeros(n)
  for j = 1, n do
    local s = A[j][j]
    for k = 1, j - 1 do s = s - L[j][k] * L[j][k] end
    if not (s > 0) then return nil end
    local d = sqrt(s)
    L[j][j] = d
    for i = j + 1, n do
      local t = A[i][j]
      for k = 1, j - 1 do t = t - L[i][k] * L[j][k] end
      L[i][j] = t / d
    end
  end
  return L
end

function M.chol_solve(L, b)
  local n = #L
  local y = {}
  for i = 1, n do
    local s = b[i]
    for k = 1, i - 1 do s = s - L[i][k] * y[k] end
    y[i] = s / L[i][i]
  end
  local x = {}
  for i = n, 1, -1 do
    local s = y[i]
    for k = i + 1, n do s = s - L[k][i] * x[k] end
    x[i] = s / L[i][i]
  end
  return x
end

-- Inverse of an SPD matrix through its Cholesky factor.
function M.spd_inverse(A)
  local L = M.cholesky(A)
  if not L then return nil end
  local n = #A
  local inv = M.zeros(n)
  for j = 1, n do
    local e = {}
    for i = 1, n do e[i] = (i == j) and 1 or 0 end
    local col = M.chol_solve(L, e)
    for i = 1, n do inv[i][j] = col[i] end
  end
  return inv
end

-- Gaussian elimination with partial pivoting (used by tests as an independent check).
function M.gauss_solve(A0, b0)
  local n = #A0
  local A, b = {}, {}
  for i = 1, n do
    A[i] = {}
    for j = 1, n do A[i][j] = A0[i][j] end
    b[i] = b0[i]
  end
  for c = 1, n do
    local p = c
    for r = c + 1, n do if abs(A[r][c]) > abs(A[p][c]) then p = r end end
    A[c], A[p] = A[p], A[c]; b[c], b[p] = b[p], b[c]
    if A[c][c] == 0 then error("singular matrix") end
    for r = c + 1, n do
      local f = A[r][c] / A[c][c]
      for k = c, n do A[r][k] = A[r][k] - f * A[c][k] end
      b[r] = b[r] - f * b[c]
    end
  end
  local x = {}
  for i = n, 1, -1 do
    local s = b[i]
    for k = i + 1, n do s = s - A[i][k] * x[k] end
    x[i] = s / A[i][i]
  end
  return x
end

---------------------------------------------------------------------------------------------
-- Golden-section maximisation of a unimodal function on [a, b].
---------------------------------------------------------------------------------------------
function M.golden_max(f, a, b, tol, maxit)
  tol = tol or 1e-6
  local g = (sqrt(5) - 1) / 2
  local c, d = b - g * (b - a), a + g * (b - a)
  local fc, fd = f(c), f(d)
  for _ = 1, maxit or 200 do
    if abs(b - a) < tol then break end
    if fc >= fd then
      b, d, fd = d, c, fc
      c = b - g * (b - a); fc = f(c)
    else
      a, c, fc = c, d, fd
      d = a + g * (b - a); fd = f(d)
    end
  end
  if fc >= fd then return c, fc else return d, fd end
end

-- One safeguarded parabolic step for maximising f near x: evaluates x and x +- h, jumps to the
-- vertex of the parabola through them (at most 8h away, inside [lo, hi]) and returns the best
-- point seen. Never returns a point worse than x, which is all a generalised EM step needs.
function M.parabolic_max(f, x, h, lo, hi)
  local f0 = f(x)
  local bx, bf = x, f0
  local xp, xm = math.min(hi, x + h), math.max(lo, x - h)
  local fp, fm = f(xp), f(xm)
  if fp > bf then bx, bf = xp, fp end
  if fm > bf then bx, bf = xm, fm end
  local curv = fp - 2 * f0 + fm
  local xn
  if curv < 0 and xp - x == h and x - xm == h then
    xn = x - h * (fp - fm) / (2 * curv)
  else
    xn = (fp >= fm) and x + 4 * h or x - 4 * h
  end
  xn = M.clamp(M.clamp(xn, x - 8 * h, x + 8 * h), lo, hi)
  if xn ~= x and xn ~= xp and xn ~= xm then
    local fn = f(xn)
    if fn > bf then bx, bf = xn, fn end
  end
  return bx, bf
end

function M.clamp(x, lo, hi) if x < lo then return lo elseif x > hi then return hi end return x end

function M.copy(t)
  local r = {}
  for k, v in pairs(t) do r[k] = (type(v) == "table") and M.copy(v) or v end
  return r
end

function M.clock() return os.clock() end

return M
