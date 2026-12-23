// validate.hpp - the calibration study on synthetic feeders whose true
// network is known.
#pragma once

#include <string>

namespace vf {

struct ValidateOptions {
    int feeders = 20;
    unsigned long long seed = 1000;
    int days = 28;
    int draws = 1000;      // Monte Carlo draws per violation estimate
    double eps = 0.05;
    double fault_ohm = 0.12;
    bool quiet = false;
};

// Runs the study and returns the printed summary.
std::string run_validation(const ValidateOptions& opt);

}  // namespace vf
