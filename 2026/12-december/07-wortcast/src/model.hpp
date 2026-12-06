// Fermentation kinetics and brewing arithmetic.
#pragma once

#include <array>
#include <functional>
#include <vector>

#include "linalg.hpp"

namespace wc {

// --- brewing conversions -------------------------------------------------
double sg_from_plato(double plato);
double plato_from_sg(double sg);
// Balling: real extract from original and apparent extract (all in degrees Plato).
double real_extract(double oe_plato, double ae_plato);
double apparent_extract(double oe_plato, double re_plato);
// Alcohol by volume (%) from original and apparent gravity.
double abv_from_gravities(double og, double apparent_sg);
// Terrill's cubic: final gravity from original and current refractometer Brix
// (wort correction factor applied inside).
double fg_from_refractometer(double brix_original, double brix_now, double wcf = 1.04);

// --- state vector --------------------------------------------------------
// Physical states are concentrations; the last two are per-batch unknowns the
// filter learns alongside them.
enum Idx : std::size_t {
    XL = 0,   // lag-phase yeast, g/L
    XA,       // active yeast in suspension, g/L
    XS,       // settled / flocculated yeast, g/L
    S,        // fermentable sugar, g/L
    U,        // unfermentable extract (dextrins), g/L
    E,        // ethanol, g/L
    AL,       // alpha-acetolactate (diacetyl precursor), mg/L
    D,        // diacetyl, mg/L
    ES,       // ethyl acetate (fruity ester), mg/L
    LTH,      // log of yeast vigour multiplier
    BIAS,     // hydrometer bias, specific-gravity units
    NSTATE
};
constexpr std::size_t kPhysical = 9;  // XL..ES are clipped at zero

struct Kinetics {
    // Rates at 20 C and activation energies (J/mol) for the Arrhenius law.
    double mu_lag = 0.08, ea_lag = 70e3;      // 1/h, lag -> active
    double mu_grow = 0.12, ea_grow = 60e3;    // 1/h, growth
    double q_sugar = 0.60, ea_sugar = 55e3;   // g sugar / g yeast / h
    double k_settle = 0.04, ea_settle = 40e3; // 1/h, once sugar runs low
    double k_conv = 0.025, ea_conv = 90e3;    // 1/h, acetolactate -> diacetyl (non-enzymatic)
    double k_red = 0.05, ea_red = 50e3;       // L/g/h, diacetyl reduction by yeast
    double ks_sugar = 5.0;                    // g/L half-saturation for uptake
    double kx_sugar = 2.0;                    // g/L half-saturation for growth
    double ki_ethanol = 60.0;                 // g/L ethanol inhibition
    double kf_settle = 3.0;                   // g/L sugar below which yeast drops out
    double x_max = 3.5;                       // g/L biomass ceiling (oxygen limited)
    double yield_ethanol = 0.46;              // g ethanol per g sugar
    double y_acetolactate = 0.5;              // mg per g of new yeast
    double y_ester20 = 0.25;                  // mg ethyl acetate per g sugar at 20 C
    double ester_temp_slope = 0.10;           // per C
    double settled_activity = 0.15;           // share of settled yeast still fermenting and reducing diacetyl
    double heat_per_gram = 590.0;             // J released per g sugar fermented
};

struct Recipe {
    double og = 1.050;               // original gravity
    double volume_l = 20.0;          // batch volume
    double pitch_gpl = 0.5;          // dry yeast mass pitched, g/L
    double attenuation = 0.76;       // expected apparent attenuation
    double attenuation_sd = 0.03;
    double temp_min = 15.0, temp_max = 23.0;
    double ramp_c_per_h = 0.25;      // fastest the beer can be moved
    double block_hours = 48.0;       // planning block length
    int blocks = 4;
    double ester_max = 18.0;         // mg/L ethyl acetate for a clean beer
    double max_step_c = 4.0;         // largest change between planning blocks
    double vdk_max = 0.10;           // mg/L total diacetyl + precursor
    double sugar_done = 1.0;         // g/L fermentable sugar left = "fermented out"
    double horizon_h = 21 * 24.0;
    double ua_w_per_k = 2.5;         // fermenter heat loss to the chamber air
    double chamber_min = 1.0, chamber_max = 35.0;
    std::array<double, 3> tilt_cal{0.0, 1.0, 0.0};  // true points = c0 + c1 p + c2 p^2
    double tilt_sd = 0.0015;
    double hydrometer_sd = 0.0005;
    double brix_sd = 0.0025;
    Kinetics k;
};

double arrhenius(double k20, double ea, double temp_c);

// Time derivative of the state at beer temperature temp_c.
Vec derivative(const Vec& x, double temp_c, const Kinetics& k);
// Instantaneous sugar uptake rate, g/L/h (for heat release).
double sugar_rate(const Vec& x, double temp_c, const Kinetics& k);

using TempFn = std::function<double(double)>;  // hours -> beer temperature C

// Classic fourth-order Runge-Kutta from t0 to t1 with steps no larger than h.
Vec integrate(Vec x, const TempFn& temp, double t0, double t1, const Kinetics& k, double h = 0.5);

// Observation: apparent specific gravity a hydrometer would read (bias excluded).
double apparent_sg(const Vec& x, double og);
double total_vdk(const Vec& x);

// Starting state from the recipe (prior mean) and its prior covariance.
Vec initial_state(const Recipe& r);
Mat initial_covariance(const Recipe& r);

struct Trajectory {
    std::vector<double> t;
    std::vector<Vec> x;
};
// Samples every sample_h hours; stops early once `stop` (if given) returns true.
Trajectory simulate(const Vec& x0, const TempFn& temp, double t0, double t1, const Kinetics& k,
                    double sample_h = 1.0, double step_h = 0.5,
                    const std::function<bool(const Vec&)>& stop = nullptr);

struct Readiness {
    double t_done = -1.0;   // sugar below sugar_done (h), -1 if never
    double t_ready = -1.0;  // done AND total VDK below limit
    double ester = 0.0;     // ester at ready time (or end)
    double fg = 0.0;        // apparent gravity at ready time (or end)
};
Readiness readiness(const Trajectory& tr, const Recipe& r);

}  // namespace wc
