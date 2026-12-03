# frozen_string_literal: true

require_relative 'psychro'

module Ladlewise
  # The sauna and the bather as one set of ordinary differential equations.
  #
  # Room: well-mixed air (tracked as total enthalpy plus vapour mass so energy
  # bookkeeping is exact), a vertical temperature gradient, heater stones,
  # wood panelling that warms and leaks heat outward, ventilation, a lagging
  # thermostat bulb, and ladled water that flashes off the stones.
  #
  # Bather: the Gagge two-node model (core and skin) with skin blood flow and
  # sweating control, convection and radiation, sweat evaporation, and
  # condensation of steam onto the skin when the air's dew point climbs above
  # skin temperature, which is the physical "bite" of loyly.
  class Model
    include Math

    H, MV, TS, TP, MW, TCR, TSK, OMEGA, EIN, EOUT, EBATH, SWEAT, TSENS = (0..12).to_a
    N = 13
    NAMES = %w[air_enthalpy vapour stones panel water_on_stones core skin
               burn_integral heater_energy losses bather_heat sweat sensor].freeze
    ATOL = [200.0, 2e-5, 0.02, 0.02, 2e-5, 2e-3, 2e-3, 1e-5, 500.0, 500.0, 500.0, 1e-5, 0.02].freeze
    SKIP_ERROR = [EIN, EOUT, EBATH].freeze

    SIGMA = 5.670374419e-8
    C_WOOD = 1700.0         # J/(kg K)
    C_STONE = 840.0         # J/(kg K)
    C_BODY = 3492.0         # J/(kg K), Gagge's 0.97 Wh/(kg K)
    H_PANEL = 8.0           # W/(m2 K), air to panelling
    STONE_VIEW = 0.08       # share of the bather's radiant view taken by stones
    SENSOR_TAU = 60.0       # s, thermostat bulb lag
    R_EPI = 0.0015          # m2 K / W, outer skin layer resistance
    HENRIQUES_P = 3.1e98    # 1/s
    HENRIQUES_E_R = 75_415.0 # K, activation energy over R (Henriques 1947)

    Mode = Struct.new(:heater, :bather)

    attr_reader :cfg, :area, :head_offset, :sensor_offset, :m_da

    def initialize(cfg)
      @cfg = cfg
      r = cfg['room']
      h = cfg['heater']
      b = cfg['bather']
      @vol = r['volume_m3']
      # Dry air held at a fixed mass, evaluated at 70 °C (see HOW-IT-WORKS).
      @m_da = Psychro::P_ATM * @vol / (Psychro::R_DA * (70.0 + 273.15))
      @c_air = @m_da * Psychro::CP_A
      @aw = r['wall_area_m2']
      @u = r['wall_u']
      @c_panel = r['panel_kg'] * C_WOOD
      @mdot = r['ach'] * @m_da / 3600.0
      @t_out = r['outdoor_c']
      @w_out = Psychro.w_from_rh(@t_out, r['outdoor_rh'])
      @grad = r['gradient_k_per_m']
      mid = r['ceiling_m'] / 2.0
      @head_offset = @grad * (cfg.head_height - mid)
      @sensor_offset = @grad * (r['ceiling_m'] - 0.15 - mid)
      @power = h['power_kw'] * 1000.0
      @direct = h['direct_fraction']
      @c_stones = h['stones_kg'] * C_STONE
      @ua_stones = h['stones_ua_w_per_k']
      @tau_evap = h['evap_s']
      @t_water = cfg['session']['water_c']
      @mass = b['mass_kg']
      @area = 0.202 * (@mass**0.425) * (b['height_m']**0.725) # DuBois & DuBois 1916
      @metab = 58.2 * b['met']
      @hc = b['hc']
      @sweat_gain = b['sweat_gain']
    end

    def setpoint
      @cfg['heater']['setpoint_c']
    end

    def hysteresis
      @cfg['heater']['hysteresis_c']
    end

    def initial_state
      y = Array.new(N, 0.0)
      mv = @w_out * @m_da
      y[H] = @c_air * @t_out + mv * Psychro.h_vap(@t_out)
      y[MV] = mv
      y[TS] = @t_out
      y[TP] = @t_out
      y[TCR] = @cfg['bather']['core_start_c']
      y[TSK] = @cfg['bather']['skin_start_c']
      y[TSENS] = @t_out + @sensor_offset
      y
    end

    def air_temp(y)
      (y[H] - y[MV] * Psychro::L0) / (@c_air + y[MV] * Psychro::CP_V)
    end

    def vapour_pressure(y)
      Psychro.p_vap(y[MV] / @m_da)
    end

    # Energy stored in the room (air, stones, panelling, unboiled water).
    def stored_energy(y)
      y[H] + @c_stones * y[TS] + @c_panel * y[TP] + Psychro::CP_W * @t_water * y[MW]
    end

    def ladle_energy(kg)
      Psychro::CP_W * @t_water * kg
    end

    def rhs(_t, y, mode)
      d = Array.new(N, 0.0)
      ta = air_temp(y)
      w = y[MV] / @m_da
      hv = Psychro.h_vap(ta)
      q_heat = mode.heater ? @power : 0.0
      q_stones = @ua_stones * (y[TS] - ta)
      q_panel = H_PANEL * @aw * (y[TP] - ta)
      q_wall = @u * @aw * (y[TP] - @t_out)
      # Linear in the water mass on purpose: clipping negative water to zero
      # hides an explicit solver's overshoot from its error estimate and
      # creates phantom steam (the benchmark caught exactly that).
      boil = y[MW] / @tau_evap * ((y[TS] - 100.0) / 50.0).clamp(0.0, 1.0)
      vent_out = @mdot * (Psychro::CP_A * ta + w * hv)
      vent_in = @mdot * (Psychro::CP_A * @t_out + @w_out * Psychro.h_vap(@t_out))

      d[H] = @direct * q_heat + q_stones + q_panel + boil * hv - vent_out + vent_in
      d[MV] = boil + @mdot * (@w_out - w)
      d[TS] = ((1.0 - @direct) * q_heat - q_stones - boil * (hv - Psychro::CP_W * @t_water)) / @c_stones
      d[TP] = (-q_panel - q_wall) / @c_panel
      d[MW] = -boil
      d[EIN] = q_heat
      d[EOUT] = q_wall + vent_out - vent_in
      d[TSENS] = (ta + @sensor_offset - y[TSENS]) / SENSOR_TAU

      bather!(d, y, ta) if mode.bather
      d
    end

    # Observable quantities for a state (used for output and objectives).
    def observe(y, bather: true)
      ta = air_temp(y)
      pv = vapour_pressure(y)
      tb = ta + @head_offset
      o = { air: ta, bench: tb, sensor: y[TSENS], stones: y[TS], panel: y[TP],
            rh: Psychro.rh(tb, pv), dew: Psychro.dew_point(pv), pv: pv,
            core: y[TCR], skin: y[TSK] }
      if bather
        b = body(y, ta)
        o[:felt] = b[:felt]
        o[:surface] = b[:surface]
        o[:condensing] = b[:esk].negative?
        o[:sweat_rate] = b[:regsw]
      end
      o
    end

    private

    # Gagge, Fobelets & Berglund (1986) two-node model, nude and seated.
    def body(y, ta)
      tcr = y[TCR]
      tsk = y[TSK]
      tb_air = ta + @head_offset
      pa = vapour_pressure(y) / 1000.0
      tr = radiant(y)
      hr = 4.0 * 0.95 * SIGMA * 0.72 * ((((tsk + tr) / 2.0) + 273.15)**3)
      conv = @hc * (tsk - tb_air)
      rad = hr * (tsk - tr)
      warmc = [tcr - 36.8, 0.0].max
      colds = [33.7 - tsk, 0.0].max
      warms = [tsk - 33.7, 0.0].max
      skbf = ((6.3 + 200.0 * warmc) / (1.0 + 0.5 * colds)).clamp(0.5, 90.0)
      alpha = 0.0417737 + 0.7451833 / (skbf + 0.585417)
      warmb = [alpha * tsk + (1.0 - alpha) * tcr - 36.49, 0.0].max
      regsw = [@sweat_gain * 170.0 * warmb * exp(warms / 10.7), 500.0 * @sweat_gain].min
      psks = Psychro.p_sat(tsk) / 1000.0
      emax = 16.5 * @hc * (psks - pa)
      esk =
        if emax.positive?
          wet = [0.06 + 0.94 * (regsw * 0.68) / emax, 1.0].min
          wet * emax
        else
          emax # steam condenses on the skin and hands over its latent heat
        end
      res = 0.0014 * @metab * (34.0 - tb_air) + 0.0173 * @metab * (5.87 - pa)
      hfcs = (5.28 + 1.163 * skbf) * (tcr - tsk)
      felt = -(conv + rad + esk)
      { conv: conv, rad: rad, esk: esk, res: res, hfcs: hfcs, alpha: alpha, regsw: regsw,
        felt: felt, surface: tsk + [felt, 0.0].max * R_EPI }
    end

    def radiant(y)
      tp = y[TP] + 273.15
      ts = y[TS] + 273.15
      (((1.0 - STONE_VIEW) * (tp**4)) + (STONE_VIEW * (ts**4)))**0.25 - 273.15
    end

    def bather!(d, y, ta)
      b = body(y, ta)
      a = @area
      cap = @mass * C_BODY
      d[TSK] = (b[:hfcs] - b[:conv] - b[:rad] - b[:esk]) * a / (b[:alpha] * cap)
      d[TCR] = (@metab - b[:res] - b[:hfcs]) * a / ((1.0 - b[:alpha]) * cap)
      # What the bather loses (or gains) the room gains (or loses).
      d[H] += (b[:conv] + b[:res] + b[:esk]) * a
      d[TP] += b[:rad] * a / @c_panel
      d[MV] += b[:esk] * a / Psychro.latent(y[TSK])
      d[EBATH] = -(b[:conv] + b[:rad] + b[:esk] + b[:res]) * a
      d[SWEAT] = b[:regsw] * a / 3.6e6
      ts = b[:surface] + 273.15
      d[OMEGA] = b[:surface] > 44.0 ? HENRIQUES_P * exp(-HENRIQUES_E_R / ts) : 0.0
    end
  end
end
