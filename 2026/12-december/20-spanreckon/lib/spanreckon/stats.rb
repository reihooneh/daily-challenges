# frozen_string_literal: true

module Spanreckon
  # Small numerical toolkit: normal distribution, quadrature nodes,
  # seeded sampling, weighted summaries. Pure Ruby, no dependencies.
  module Stats
    SQRT2 = Math.sqrt(2.0)
    INV_SQRT_2PI = 1.0 / Math.sqrt(2.0 * Math::PI)

    module_function

    # log(1 + x), accurate for small x (Ruby's Math has no log1p).
    def log1p(x)
      u = 1.0 + x
      return x if u == 1.0

      Math.log(u) * x / (u - 1.0)
    end

    def norm_pdf(x)
      INV_SQRT_2PI * Math.exp(-0.5 * x * x)
    end

    # Phi(x) through erfc, accurate deep into both tails.
    def norm_cdf(x)
      0.5 * Math.erfc(-x / SQRT2)
    end

    # 1 - Phi(x) without cancellation.
    def norm_sf(x)
      0.5 * Math.erfc(x / SQRT2)
    end

    # log(1 - Phi(x)), with the asymptotic series where erfc underflows.
    def log_sf(x)
      return Math.log(norm_sf(x)) if x < 8

      x2 = x * x
      -0.5 * x2 - Math.log(x) - 0.5 * Math.log(2 * Math::PI) + Math.log(1 - 1 / x2 + 3 / (x2 * x2))
    end

    # Inverse normal CDF: Acklam's rational approximation followed by one
    # Halley step, giving close to full double precision.
    A = [-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02,
         1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00].freeze
    B = [-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02,
         6.680131188771972e+01, -1.328068155288572e+01].freeze
    C = [-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00,
         -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00].freeze
    D = [7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00,
         3.754408661907416e+00].freeze

    def norm_ppf(p)
      raise ArgumentError, 'probability must be in (0, 1)' unless p.is_a?(Numeric) && p.positive? && p < 1

      plow = 0.02425
      x =
        if p < plow
          q = Math.sqrt(-2 * Math.log(p))
          (((((C[0] * q + C[1]) * q + C[2]) * q + C[3]) * q + C[4]) * q + C[5]) /
            ((((D[0] * q + D[1]) * q + D[2]) * q + D[3]) * q + 1)
        elsif p <= 1 - plow
          q = p - 0.5
          r = q * q
          (((((A[0] * r + A[1]) * r + A[2]) * r + A[3]) * r + A[4]) * r + A[5]) * q /
            (((((B[0] * r + B[1]) * r + B[2]) * r + B[3]) * r + B[4]) * r + 1)
        else
          q = Math.sqrt(-2 * Stats.log1p(-p))
          -(((((C[0] * q + C[1]) * q + C[2]) * q + C[3]) * q + C[4]) * q + C[5]) /
            ((((D[0] * q + D[1]) * q + D[2]) * q + D[3]) * q + 1)
        end
      e = (p < 0.5 ? norm_cdf(x) - p : -(norm_sf(x) - (1 - p)))
      u = e * Math.sqrt(2 * Math::PI) * Math.exp(0.5 * x * x)
      x - u / (1 + 0.5 * x * u)
    end

    # Reliability index for a probability of failure (beta = -Phi^-1(pf)).
    def beta(pf)
      return Float::INFINITY if pf <= 0
      return -Float::INFINITY if pf >= 1

      -norm_ppf(pf)
    end

    # A seeded standard-normal stream (Box-Muller with a cached spare).
    class Normal
      def initialize(seed)
        @rng = Random.new(seed)
        @spare = nil
      end

      attr_reader :rng

      def uniform
        @rng.rand
      end

      def draw
        if @spare
          v = @spare
          @spare = nil
          return v
        end
        u1 = 1.0 - @rng.rand
        u2 = @rng.rand
        r = Math.sqrt(-2.0 * Math.log(u1))
        @spare = r * Math.sin(2 * Math::PI * u2)
        r * Math.cos(2 * Math::PI * u2)
      end

      def vector(dim)
        Array.new(dim) { draw }
      end
    end

    # Latin hypercube sample of n points in d standard-normal dimensions.
    def lhs_normal(n, dim, seed)
      rng = Random.new(seed)
      cols = Array.new(dim) do
        perm = (0...n).to_a.shuffle(random: rng)
        perm.map { |k| norm_ppf((k + rng.rand.clamp(1e-12, 1 - 1e-12)) / n) }
      end
      Array.new(n) { |i| Array.new(dim) { |j| cols[j][i] } }
    end

    PRIMES = [2, 3, 5, 7, 11, 13, 17, 19].freeze

    # Randomly shifted Halton points (Cranley-Patterson rotation) mapped to standard
    # normals: a quasi-Monte Carlo design whose error falls close to 1/n for smooth
    # integrands, against 1/sqrt(n) for plain sampling.
    def halton_normal(n, dim, seed)
      raise ArgumentError, "at most #{PRIMES.size} dimensions" if dim > PRIMES.size

      rng = Random.new(seed)
      shift = Array.new(dim) { rng.rand }
      Array.new(n) do |i|
        Array.new(dim) do |d|
          u = (radical_inverse(i + 1, PRIMES[d]) + shift[d]) % 1.0
          norm_ppf(u.clamp(1e-15, 1 - 1e-15))
        end
      end
    end

    def radical_inverse(i, base)
      f = 1.0
      r = 0.0
      while i.positive?
        f /= base
        r += f * (i % base)
        i /= base
      end
      r
    end

    def mean(xs)
      xs.sum / xs.size.to_f
    end

    def variance(xs)
      m = mean(xs)
      xs.sum { |x| (x - m)**2 } / (xs.size - 1).to_f
    end

    def quantile(xs, q)
      s = xs.sort
      pos = q * (s.size - 1)
      lo = pos.floor
      hi = pos.ceil
      s[lo] + (s[hi] - s[lo]) * (pos - lo)
    end

    # Weighted quantile (weights need not be normalised).
    def wquantile(xs, ws, q)
      pairs = xs.zip(ws).sort_by(&:first)
      total = ws.sum
      acc = 0.0
      pairs.each do |x, w|
        acc += w
        return x if acc >= q * total
      end
      pairs.last.first
    end

    def logsumexp(xs)
      m = xs.max
      return m if m == -Float::INFINITY

      m + Math.log(xs.sum { |x| Math.exp(x - m) })
    end

    # Effective sample size of normalised weights.
    def ess(ws)
      s = ws.sum
      return 0.0 if s <= 0

      s * s / ws.sum { |w| w * w }
    end

    # Systematic resampling: returns indices.
    def systematic_resample(ws, rng)
      n = ws.size
      total = ws.sum
      step = total / n
      u = rng.rand * step
      out = []
      acc = ws[0]
      i = 0
      n.times do
        while u > acc && i < n - 1
          i += 1
          acc += ws[i]
        end
        out << i
        u += step
      end
      out
    end
  end
end
