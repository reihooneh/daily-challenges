// Inference and analysis: tracking a live batch, forecasting it, calibrating a
// floating hydrometer and translating a beer profile into chamber setpoints.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include "io.hpp"
#include "model.hpp"
#include "ukf.hpp"

namespace wc {

// Process noise per hour for each state (diagonal).
Vec process_noise_per_hour();

// Converts one reading into the apparent gravity the model predicts, its
// variance, and whether the tilt bias applies.
struct Measurement {
    double z = 1.0;
    double var = 1e-6;
    bool biased = false;
};
Measurement to_measurement(const Reading& rd, const Recipe& r);

// Temperature between readings, linearly interpolated (held flat outside).
TempFn reading_temperature(const std::vector<Reading>& log);

struct Outlier {
    std::size_t row = 0;
    double hours = 0.0, value = 0.0, nis = 0.0;
};

struct TrackResult {
    std::vector<double> t;
    Vec sg_filt, sg_filt_sd;      // apparent SG (no sensor bias)
    Vec sg_smooth, sg_smooth_sd;
    Vec vdk_smooth, vigour_smooth;
    Vec observed;                  // measurement as apparent SG
    std::vector<Outlier> outliers;
    Gaussian final_state;
    double t_end = 0.0;
    double last_temp = 20.0;
    double mean_nis = 0.0;         // ~1 when the noise model is honest
};

TrackResult track(const Recipe& r, const std::vector<Reading>& log, bool smooth = true,
                  double gate = 10.83);

struct Quantiles {
    double q05 = 0, q25 = 0, q50 = 0, q75 = 0, q95 = 0;
};
Quantiles quantiles(std::vector<double> v);

struct ForecastResult {
    std::vector<double> t;                 // hours since pitch
    std::vector<Quantiles> sg, vdk;
    Quantiles days_done, days_ready, fg, abv, ester;
    double never_ready = 0.0;              // share of runs not ready by the horizon
    double p_ready_by_deadline = -1.0;
    std::size_t runs = 0;
};

ForecastResult forecast(const Recipe& r, const Gaussian& now, double t_now, const TempFn& temp,
                        double horizon_h, std::size_t runs, std::uint64_t seed,
                        double deadline_h = -1.0);

struct CalibrationFit {
    int degree = 1;
    std::array<double, 3> coef{0.0, 1.0, 0.0};  // truth points = c0 + c1 p + c2 p^2
    double rmse_points = 0.0;
    double loocv_points = 0.0;                    // leave-one-out RMS error (PRESS)
    std::vector<double> press_by_degree;
};
CalibrationFit calibrate(const std::vector<CalPoint>& pts);
double apply_calibration(const std::array<double, 3>& c, double reading_sg);

struct ChamberRow {
    double hours = 0, beer_c = 0, heat_w = 0, chamber_c = 0;
    bool clipped = false;
};
struct ChamberPlan {
    std::vector<ChamberRow> rows;
    double peak_heat_w = 0, peak_hours = 0;
    double max_lift_c = 0;  // largest beer-above-chamber difference needed
    std::size_t clipped = 0;
};
ChamberPlan chamber_plan(const Recipe& r, const Vec& x0, const TempFn& beer, double t0, double t1,
                         double step_h = 1.0);

TempFn profile_function(const std::vector<ProfilePoint>& p);

// Synthetic Tilt log for demos and tests: truth simulated from the recipe with a
// chosen vigour, plus noise, a sensor offset, and krausen spikes.
std::vector<Reading> synthesise_log(const Recipe& r, const TempFn& temp, double hours,
                                    double every_h, double log_vigour, double bias,
                                    double spike_rate, std::uint64_t seed);
std::string log_to_csv(const std::vector<Reading>& log);

}  // namespace wc
