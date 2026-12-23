// watch.hpp - finds a span or service whose loop impedance has jumped,
// the smart-meter signature of a loose or corroded neutral, by a
// generalised likelihood-ratio change-point test with a threshold set by
// parametric bootstrap.
#pragma once

#include <vector>

#include "data.hpp"
#include "feeder.hpp"
#include "learn.hpp"
#include "util.hpp"

namespace vf {

struct WatchOptions {
    double alpha = 0.01;      // family-wise false-alarm rate over all spans
    int min_days_before = 3;  // baseline days before a change can be dated
    int bootstrap = 500;      // null draws per span
    unsigned long long seed = 7;
};

struct WatchEdge {
    int node = 0;             // child node of the span
    double stat = 0;          // GLR statistic (max over change days)
    int day = -1;             // most likely first day of the change
    double r_before = 0, r_after = 0;
    bool alarm = false;
};

struct WatchResult {
    double threshold = 0;
    std::vector<WatchEdge> edges;   // one per span, index = child node
    int days = 0;
};

WatchResult watch_neutrals(const MeterData& d, const Feeder& model, const WatchOptions& opt);

// The alarms as resistance steps for joint_fit / apply_steps.
std::vector<Step> steps_from(const WatchResult& w);

// Learning and watching together: a span whose resistance stepped up makes
// the data non-stationary and can mislead the tree search, so alternate
// (learn the tree with the known steps -> test every span for steps) until
// the set of steps stops changing (at most `rounds` times).
struct LearnWatch { LearnResult learned; WatchResult watch; int rounds = 0; };
LearnWatch learn_and_watch(const MeterData& d, double vnom, const LearnOptions& lo, const WatchOptions& wo, int rounds = 4);

}  // namespace vf
