// simulate.hpp - synthetic low-voltage feeders and smart-meter data,
// generated with the exact AC power flow, used for the demo and for
// validation where the true network is known.
#pragma once

#include <string>
#include <vector>

#include "data.hpp"
#include "feeder.hpp"
#include "util.hpp"

namespace vf {

struct SimOptions {
    int customers = 20;
    int days = 28;
    int slots_per_day = 48;
    unsigned long long seed = 1;
    double meter_sd = 0.1;      // V, random meter noise before 0.1 V rounding
    double offset_sd = 0.3;     // V, fixed calibration offset of each meter
    std::string fault_meter;    // service whose loop impedance degrades
    double fault_ohm = 0.0;     // added resistance (a loose or corroded neutral)
    int fault_day = -1;         // first day of the fault
};

struct SimResult {
    Feeder truth;
    MeterData data;
    std::vector<double> pv_kw;  // installed PV per node
};

// A random radial feeder: a backbone with branches and service spurs.
Feeder random_feeder(int customers, Rng& rng);

SimResult simulate(const SimOptions& opt);

// The transformer's LV voltage model used by the simulator, so validation
// can draw fresh days at a given time of day.
double tx_voltage_base(int slot, int slots_per_day);
double draw_tx_voltage(int slot, int slots_per_day, Rng& rng);

}  // namespace vf
