// report.hpp - terminal tables and charts, and the self-contained HTML report.
#pragma once

#include <string>
#include <vector>

#include "data.hpp"
#include "envelope.hpp"
#include "learn.hpp"
#include "watch.hpp"

namespace vf {

// A plain text table; `right` marks right-aligned columns.
std::string text_table(const std::vector<std::string>& head, const std::vector<std::vector<std::string>>& rows,
                       const std::vector<bool>& right);

// Horizontal bars, one per label, scaled to `vmax`.
std::string text_bars(const std::vector<std::string>& labels, const std::vector<double>& values, double vmax,
                      int width, double mark, const std::string& unit);

// A small text plot of y against x (y in [0,1]) with a dashed level line.
std::string text_curve(const std::vector<double>& x, const std::vector<double>& y, double level,
                       const std::string& xlabel, const std::string& ylabel);

struct ReportInput {
    std::string title;
    const MeterData* data = nullptr;
    const LearnResult* learned = nullptr;
    const Envelope* fair = nullptr;
    const Envelope* plugin = nullptr;
    ViolationEstimate fair_check, plugin_check, static_check;
    double static_kw = 5.0;
    std::vector<HostingPoint> hosting;
    const WatchResult* watch = nullptr;
    EnvOptions env;
    SlotStats v0;
    int slot = 24;
    std::string font_display, font_body;  // raw woff2 bytes (may be empty)
};

std::string html_report(const ReportInput& in);

// The Content-Security-Policy hash of a style block, as 'sha256-...'.
std::string csp_hash(const std::string& css);

}  // namespace vf
