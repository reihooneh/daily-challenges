# frozen_string_literal: true

module Spanreckon
  # Eurocode 3 fatigue resistance (EN 1993-1-9, section 7) and Miner's rule.
  module SN
    ND = 5.0e6
    NL = 1.0e8

    module_function

    # Characteristic cycles to failure at stress range s for detail category cat.
    def char_life(cat, s)
      return Float::INFINITY if s <= 0

      sd = cat * (2.0 / 5.0)**(1.0 / 3.0) # constant-amplitude fatigue limit, 0.737 x cat
      sl = sd * (5.0 / 100.0)**(1.0 / 5.0) # cut-off limit, 0.549 x sd
      if s >= sd
        2.0e6 * (cat / s)**3
      elsif s >= sl
        ND * (sd / s)**5
      else
        Float::INFINITY
      end
    end

    # Miner damage per year with partial factors on load (gff) and resistance (gmf).
    def annual_damage(spectrum, cat, gff: 1.0, gmf: 1.35)
      spectrum.cycles.sum do |r, c|
        n = char_life(cat / gmf, r * gff)
        n.finite? ? c / n : 0.0
      end * spectrum.per_year_factor
    end
  end

  # Crack growth at a welded toe: Paris law with a geometry function.
  #
  # da/dN = C (dK)^m,  dK = Yf * Y(a) * S * sqrt(pi a)
  #
  # Separating variables gives G(a) = integral da / (Y(a) sqrt(pi a))^m, and the crack
  # after a damage sum D = sum S^m is G^-1(G(a0) + C Yf^m D), which is exact for any
  # load sequence when there is no threshold or retardation.
  class Crack
    A_LO = 1.0e-5 # mm, smallest crack depth tabulated
    TABLE = 700

    attr_reader :m, :thickness, :critical_depth, :g_crit

    def initialize(thickness, critical_depth, mk_coef: 0.51, m: 3.0)
      @thickness = thickness.to_f
      @critical_depth = critical_depth.to_f
      @mk_coef = mk_coef
      @m = m
      build_table
    end

    # Edge crack in a finite plate (Tada / Brown-Srawley, a/t <= 0.6) times the
    # weld-toe magnification Mk = max(1, k (a/t)^-0.31) after BS 7910's simplified form.
    def y(depth)
      r = depth / @thickness
      f = 1.12 - 0.231 * r + 10.55 * r**2 - 21.72 * r**3 + 30.39 * r**4
      mk = @mk_coef.positive? ? [1.0, @mk_coef * r**-0.31].max : 1.0
      f * mk
    end

    def integrand_s(s)
      a = Math.exp(s)
      a / (y(a) * Math.sqrt(Math::PI * a))**@m
    end

    # G(a) relative to A_LO.
    def g(depth)
      depth = depth.clamp(A_LO, @critical_depth)
      s = Math.log(depth)
      pos = (s - @s0) / @ds
      i = pos.floor.clamp(0, TABLE - 2)
      f = pos - i
      @gs[i] + (@gs[i + 1] - @gs[i]) * f
    end

    # Crack depth with G(depth) = gval; critical depth when gval passes G(ac).
    def ginv(gval)
      return A_LO if gval <= 0
      return @critical_depth if gval >= @g_crit

      lo = 0
      hi = TABLE - 1
      while hi - lo > 1
        mid = (lo + hi) >> 1
        if @gs[mid] <= gval
          lo = mid
        else
          hi = mid
        end
      end
      f = (gval - @gs[lo]) / (@gs[hi] - @gs[lo])
      Math.exp(@s0 + (lo + f) * @ds)
    end

    # Same as ginv for an increasing list, in one sweep through the table.
    def ginv_sorted(gvals)
      out = Array.new(gvals.size)
      lo = 0
      gvals.each_with_index do |gv, k|
        if gv <= 0
          out[k] = A_LO
          next
        end
        if gv >= @g_crit
          out[k] = @critical_depth
          next
        end
        lo += 1 while lo < TABLE - 2 && @gs[lo + 1] <= gv
        f = (gv - @gs[lo]) / (@gs[lo + 1] - @gs[lo])
        out[k] = Math.exp(@s0 + (lo + f) * @ds)
      end
      out
    end

    private

    # Cumulative Simpson rule in s = ln a on a uniform grid.
    def build_table
      @s0 = Math.log(A_LO)
      s1 = Math.log(@critical_depth)
      @ds = (s1 - @s0) / (TABLE - 1)
      @gs = Array.new(TABLE, 0.0)
      prev = integrand_s(@s0)
      (1...TABLE).each do |i|
        sa = @s0 + (i - 1) * @ds
        cur = integrand_s(sa + @ds)
        @gs[i] = @gs[i - 1] + @ds / 6.0 * (prev + 4 * integrand_s(sa + 0.5 * @ds) + cur)
        prev = cur
      end
      @g_crit = @gs[-1]
    end
  end

  # Everything uncertain about one welded detail, written in standard-normal
  # coordinates so samplers can move freely:
  #   x_a0 -> initial flaw depth (exponential), x_b -> stress model error (lognormal),
  #   x_y -> geometry factor error (lognormal), u -> ln C (normal, calibrated to S-N),
  # plus the bridge-wide traffic growth g (normal), shared by all details.
  class DetailModel
    attr_reader :detail, :crack, :moment, :mu, :sigma, :calib, :spectrum, :record_year, :growth

    # moment: sum of S^m per year at the detail in the record year (MPa^m)
    def initialize(detail, spectrum, cfg, calibrate: true)
      @detail = detail
      @spectrum = spectrum
      @crack = Crack.new(detail.thickness, detail.critical_depth, mk_coef: detail.mk_coef)
      @moment = spectrum.moment_per_year(@crack.m)
      @record_year = cfg.bridge['record_service_year']
      @growth = [cfg.bridge['traffic_growth'], cfg.bridge['traffic_growth_sd']]
      @sn_sd = cfg.bridge['sn_log10_sd']
      @sb = Math.sqrt(Math.log(1 + detail.b_cov**2))
      @sy = Math.sqrt(Math.log(1 + detail.y_cov**2))
      @g_a_lo = 0.0
      calibrate!(cfg.model['seed']) if calibrate
    end

    def a0(x)
      return [@detail.a0_mean, Crack::A_LO].max if @detail.a0_fixed

      tail = Stats.norm_sf(x)
      return @crack.critical_depth if tail <= 0

      (-@detail.a0_mean * Math.log(tail)).clamp(Crack::A_LO, @crack.critical_depth)
    end

    def b(x)
      Math.exp(@sb * x - 0.5 * @sb * @sb)
    end

    def yf(x)
      Math.exp(@sy * x - 0.5 * @sy * @sy)
    end

    def g_rate(xg)
      (@growth[0] + @growth[1] * xg).clamp(-0.04, 0.12)
    end

    def ln_c(u)
      @mu + @sigma * u
    end

    # Damage sum (sum of S^m) between service years t1 and t2 with traffic growing at g.
    def damage(t1, t2, g)
      return 0.0 if t2 <= t1

      lq = Stats.log1p(g)
      return @moment * (t2 - t1) if lq.abs < 1e-9

      @moment * (Math.exp(lq * (t2 - @record_year)) - Math.exp(lq * (t1 - @record_year))) / lq
    end

    # Per-sample constants: [G(a0), (B*Yf)^m, g, headroom G(ac) - G(a0)]
    def prepare(z, xg)
      ga0 = @crack.g(a0(z[0]))
      f = (b(z[1]) * yf(z[2]))**@crack.m
      [ga0, f, g_rate(xg), @crack.g_crit - ga0]
    end

    # Standardised ln C above which the crack is critical by service year t.
    def u_star(pre, t)
      d = damage(@detail.installed_year, t, pre[2])
      return Float::INFINITY if d <= 0 || pre[3] <= 0

      (Math.log(pre[3] / (pre[1] * d)) - @mu) / @sigma
    end

    # Crack depth at service year t for standardised ln C = u.
    def depth(pre, u, t)
      d = damage(@detail.installed_year, t, pre[2])
      @crack.ginv(pre[0] + Math.exp(ln_c(u)) * pre[1] * d)
    end

    # Service year at which the crack becomes critical (Infinity if never).
    def failure_year(pre, u)
      x = pre[3] / (Math.exp(ln_c(u)) * pre[1])
      return @detail.installed_year.to_f if x <= 0

      lq = Stats.log1p(pre[2])
      ti = @detail.installed_year
      return ti + x / @moment if lq.abs < 1e-9

      arg = Math.exp(lq * (ti - @record_year)) + x * lq / @moment
      return Float::INFINITY if arg <= 0

      @record_year + Math.log(arg) / lq
    end

    # Moment matching of the fracture model to the EN 1993-1-9 S-N curve (after
    # Straub 2004, ch. 4): constant-amplitude life at the category stress range must
    # have log10-mean = log10(2e6) + 2 sd and log10-sd = sn_log10_sd.
    def calibrate!(seed)
      zs = Stats.lhs_normal(4000, 2, seed ^ @detail.name.sum)
      m = @crack.m
      s_ref = @detail.category.to_f
      as = zs.map do |xa, xy|
        head = @crack.g_crit - @crack.g(a0(xa))
        Math.log([head, 1e-300].max) - m * Math.log(yf(xy)) - m * Math.log(s_ref)
      end
      ln10 = Math.log(10)
      target_mean = Math.log(2.0e6) + 2 * ln10 * @sn_sd
      target_var = (ln10 * @sn_sd)**2
      var_a = Stats.variance(as)
      @mu = Stats.mean(as) - target_mean
      s2 = target_var - var_a
      floor = 0.1
      @calib = { var_a: var_a, target_sd: Math.sqrt(target_var), floored: s2 < floor**2 }
      @sigma = Math.sqrt([s2, floor**2].max)
    end

    def set_c(mu, sigma)
      @mu = mu
      @sigma = sigma
    end
  end
end
