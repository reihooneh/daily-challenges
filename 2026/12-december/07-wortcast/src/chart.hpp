// Terminal fan charts and line charts (UTF-8 block shading).
#pragma once

#include <string>
#include <vector>

namespace wc {

class Canvas {
public:
    Canvas(int width, int height, double x0, double x1, double y0, double y1);
    // Shade the cells of one column between two y values.
    void band(double x, double ylo, double yhi, const char* glyph);
    void point(double x, double y, const char* glyph);
    void hline(double y, const char* glyph);
    // y_fmt is a printf format for the axis labels, x labels are in days.
    std::string render(const std::string& title, const char* y_fmt, const std::string& legend) const;
    int column(double x) const;
    int row(double y) const;

private:
    std::size_t idx(int r, int c) const {
        return static_cast<std::size_t>(r) * static_cast<std::size_t>(w_) + static_cast<std::size_t>(c);
    }
    int w_, h_;
    double x0_, x1_, y0_, y1_;
    std::vector<std::string> cells_;
};

std::string format(const char* fmt, double v);

}  // namespace wc
