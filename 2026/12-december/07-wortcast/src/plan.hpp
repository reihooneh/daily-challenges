// Robust temperature planning: pick a block-wise beer temperature profile that
// gets the beer ready soonest while keeping esters under a chance constraint.
#pragma once

#include <functional>
#include <vector>

#include "model.hpp"
#include "ukf.hpp"

namespace wc {

// Beer temperature from block setpoints: each block ramps from the previous
// setpoint at the recipe's ramp rate, then holds.
TempFn block_profile(const Vec& temps, double t0, double block_h, double ramp_c_per_h);

struct Scenario {
    Vec x;
    double w;
};
// Cubature points of the posterior restricted to the states that matter most
// for timing (pitch, live yeast, sugar, dextrins, vigour); others stay at the mean.
std::vector<Scenario> scenarios_from(const Gaussian& g);

struct PlanEval {
    double ready_mean = 0, ready_sd = 0;   // hours
    double ester_mean = 0, ester_sd = 0;   // mg/L
    double objective = 0;                  // days: mean + z_time * sd
    Vec g;                                 // constraints, feasible when all <= 0
    bool all_ready = true;
};

struct PlanProblem {
    Recipe r;
    std::vector<Scenario> scen;
    double t0 = 0.0;
    double z_time = 1.0;     // risk aversion on the finish time
    double z_ester = 1.645;  // one-sided 95 % on esters
    double step_h = 1.0;     // RK4 step for planning
};

PlanEval evaluate_plan(const PlanProblem& p, const Vec& temps);

struct PlanResult {
    Vec temps;
    PlanEval eval;
    int outer_iterations = 0;
    int evaluations = 0;
    bool feasible = false;
};

// Augmented Lagrangian (Powell-Hestenes-Rockafellar) outer loop around a
// spectral projected gradient inner solver (Birgin, Martinez & Raydan 2000) on
// the temperature box, from several starts.
PlanResult optimise_plan(const PlanProblem& p);

// Exhaustive search on a whole-degree grid: the reference the optimiser is checked against.
PlanResult brute_force_plan(const PlanProblem& p, double grid_step = 1.0);

}  // namespace wc
