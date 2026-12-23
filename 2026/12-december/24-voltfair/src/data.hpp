// data.hpp - smart-meter interval data: parsing with strict validation,
// alignment of meters, and per-time-of-day statistics.
#pragma once

#include <string>
#include <vector>

#include "feeder.hpp"

namespace vf {

// Long-form CSV:  interval,meter,voltage_v,p_kw,q_kvar
// p and q are net EXPORT (positive when the customer sends power out).
// Meter "TX" is the transformer's LV meter; its p and q are ignored.
struct MeterData {
    std::vector<std::string> meters;          // meters[0] == "TX"
    std::vector<long> interval;               // interval number of each column
    std::vector<std::vector<double>> v, p, q; // [meter][t]
    int slots_per_day = 48;
    int dropped_intervals = 0;                // intervals missing some meter

    int n() const { return static_cast<int>(meters.size()); }
    int T() const { return static_cast<int>(interval.size()); }
    int day_of(int t) const { return static_cast<int>(interval[static_cast<std::size_t>(t)] / slots_per_day); }
    int slot_of(int t) const { return static_cast<int>(interval[static_cast<std::size_t>(t)] % slots_per_day); }
    int index_of(const std::string& name) const;
};

MeterData parse_meter_csv(const std::string& text, int slots_per_day);
std::string meter_csv(const MeterData& d);

// Reorders `d` so its meters follow the feeder's node order. Throws if a
// feeder node has no data.
MeterData align_to(const MeterData& d, const Feeder& f);

// The transformer voltage at one time of day across all days.
struct SlotStats {
    double mean = 0, sd = 0;
    int count = 0;
    std::vector<double> values;
};
SlotStats tx_voltage_at_slot(const MeterData& d, int slot);

}  // namespace vf
