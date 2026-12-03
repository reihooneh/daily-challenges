# frozen_string_literal: true

module Ladlewise
  # Moist-air properties. Saturation pressure uses the Hyland-Wexler
  # correlation over liquid water (ASHRAE Handbook of Fundamentals), which is
  # valid from 0 to 200 °C, so it covers sauna air comfortably.
  module Psychro
    P_ATM = 101_325.0      # Pa
    EPS   = 0.621945       # ratio of molar masses, water / dry air
    L0    = 2_501_000.0    # J/kg, latent heat of vaporisation at 0 °C
    CP_V  = 1_860.0        # J/(kg K), water vapour
    CP_A  = 1_006.0        # J/(kg K), dry air
    CP_W  = 4_186.0        # J/(kg K), liquid water
    R_DA  = 287.055        # J/(kg K), dry air gas constant

    C8  = -5.8002206e3
    C9  = 1.3914993
    C10 = -4.8640239e-2
    C11 = 4.1764768e-5
    C12 = -1.4452093e-8
    C13 = 6.5459673

    module_function

    # Saturation vapour pressure in Pa at t_c °C. Temperatures are clamped to
    # the correlation's range so a wild Newton iterate can never blow up.
    def p_sat(t_c)
      t = t_c.clamp(-40.0, 220.0) + 273.15
      Math.exp(C8 / t + C9 + C10 * t + C11 * t * t + C12 * t * t * t + C13 * Math.log(t))
    end

    # Specific enthalpy of water vapour at t_c °C, referenced to liquid at 0 °C.
    def h_vap(t_c)
      L0 + CP_V * t_c
    end

    # Latent heat of vaporisation at t_c °C (Watson-style linearisation).
    def latent(t_c)
      L0 - 2_370.0 * t_c
    end

    def humidity_ratio(p_v)
      p_v = p_v.clamp(0.0, P_ATM * 0.99)
      EPS * p_v / (P_ATM - p_v)
    end

    def p_vap(w)
      w = [w, 0.0].max
      w * P_ATM / (EPS + w)
    end

    def w_from_rh(t_c, rh_percent)
      humidity_ratio(rh_percent / 100.0 * p_sat(t_c))
    end

    def rh(t_c, p_v)
      100.0 * p_v / p_sat(t_c)
    end

    # Dew point by bisection: p_sat is strictly increasing, so 60 halvings
    # pin it far below the precision anyone reads.
    def dew_point(p_v)
      return -40.0 if p_v <= p_sat(-40.0)

      lo = -40.0
      hi = 220.0
      60.times do
        mid = 0.5 * (lo + hi)
        if p_sat(mid) < p_v
          lo = mid
        else
          hi = mid
        end
      end
      0.5 * (lo + hi)
    end
  end
end
