#include "chart.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <sstream>

namespace wc {

std::string format(const char* fmt, double v) {
    char buf[64];
    if (std::snprintf(buf, sizeof buf, fmt, v) < 0) return "?";
    return buf;
}

Canvas::Canvas(int width, int height, double x0, double x1, double y0, double y1)
    : w_(std::clamp(width, 10, 200)),
      h_(std::clamp(height, 4, 80)),
      x0_(x0),
      x1_(x1 > x0 ? x1 : x0 + 1),
      y0_(y0),
      y1_(y1 > y0 ? y1 : y0 + 1e-9),
      cells_(static_cast<std::size_t>(w_) * static_cast<std::size_t>(h_), " ") {}

int Canvas::column(double x) const {
    // Clamp in floating point first: casting a huge double to int is undefined.
    const double f = std::clamp((x - x0_) / (x1_ - x0_), 0.0, 1.0);
    return static_cast<int>(std::floor(f * (w_ - 1) + 0.5));
}

int Canvas::row(double y) const {
    // Row 0 is the top.
    const double f = std::clamp((y - y0_) / (y1_ - y0_), 0.0, 1.0);
    return h_ - 1 - static_cast<int>(std::floor(f * (h_ - 1) + 0.5));
}

void Canvas::band(double x, double ylo, double yhi, const char* glyph) {
    if (!std::isfinite(x) || !std::isfinite(ylo) || !std::isfinite(yhi)) return;
    if (x < x0_ || x > x1_) return;
    const int c = column(x);
    int ra = row(yhi), rb = row(ylo);
    if (ra > rb) std::swap(ra, rb);
    for (int r = ra; r <= rb; ++r) cells_[idx(r, c)] = glyph;
}

void Canvas::point(double x, double y, const char* glyph) {
    if (!std::isfinite(x) || !std::isfinite(y) || x < x0_ || x > x1_ || y < y0_ || y > y1_) return;
    cells_[idx(row(y), column(x))] = glyph;
}

void Canvas::hline(double y, const char* glyph) {
    if (y < y0_ || y > y1_) return;
    const int r = row(y);
    for (int c = 0; c < w_; ++c) {
        auto& cell = cells_[idx(r, c)];
        if (cell == " ") cell = glyph;
    }
}

std::string Canvas::render(const std::string& title, const char* y_fmt, const std::string& legend) const {
    std::ostringstream os;
    os << title << '\n';
    const int label_w = 8;
    for (int r = 0; r < h_; ++r) {
        const double y = y1_ - (y1_ - y0_) * r / (h_ - 1);
        std::string lab = (r % 3 == 0 || r == h_ - 1) ? format(y_fmt, y) : "";
        if (static_cast<int>(lab.size()) < label_w) lab.insert(0, static_cast<std::size_t>(label_w) - lab.size(), ' ');
        os << lab << " │";
        for (int c = 0; c < w_; ++c) os << cells_[idx(r, c)];
        os << '\n';
    }
    os << std::string(label_w + 1, ' ') << "└";
    for (int c = 0; c < w_; ++c) os << "─";
    os << '\n';
    // Day ticks.
    std::string ticks(static_cast<std::size_t>(w_ + label_w + 2), ' ');
    const double days0 = x0_ / 24.0, days1 = x1_ / 24.0;
    const double span = days1 - days0;
    const double every = span > 30 ? 5 : span > 12 ? 2 : 1;
    const long first = static_cast<long>(std::ceil(days0 / every));
    const long last = static_cast<long>(std::floor(days1 / every + 1e-9));
    for (long n = first; n <= last; ++n) {
        const double d = static_cast<double>(n) * every;
        const std::string s = format("%.0f", d);
        const std::size_t pos = static_cast<std::size_t>(label_w + 2) + static_cast<std::size_t>(column(d * 24.0));
        for (std::size_t i = 0; i < s.size() && pos + i < ticks.size(); ++i) ticks[pos + i] = s[i];
    }
    os << ticks << " days\n";
    if (!legend.empty()) os << std::string(label_w + 2, ' ') << legend << '\n';
    return os.str();
}

}  // namespace wc
