// Input layer: every file and number is validated and bounded here.
#pragma once

#include <stdexcept>
#include <string>
#include <vector>

#include "model.hpp"

namespace wc {

struct Limits {
    static constexpr std::size_t kMaxFileBytes = 4u << 20;  // 4 MiB
    static constexpr std::size_t kMaxLineBytes = 512;
    static constexpr std::size_t kMaxRows = 20000;
    static constexpr double kMaxHours = 60.0 * 24.0;       // 60 days of log
};

class InputError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

// Strict number parsing: the whole token must be a finite number inside [lo, hi].
double parse_number(const std::string& token, double lo, double hi, const std::string& what);

// Reads a regular, non-symlink file no larger than the cap.
std::string read_text_file(const std::string& path, std::size_t max_bytes = Limits::kMaxFileBytes);
// Writes text, refusing to follow symlinks or replace anything that is not a regular file.
void write_text_file(const std::string& path, const std::string& text);

Recipe parse_recipe(const std::string& text);

enum class ReadingKind { Tilt, Hydrometer, Brix };
struct Reading {
    double hours = 0.0;
    ReadingKind kind = ReadingKind::Tilt;
    double value = 0.0;   // SG for tilt/hydrometer, Brix for refractometer
    double temp_c = 20.0;
};
std::vector<Reading> parse_log(const std::string& text);

struct ProfilePoint {
    double hours = 0.0;
    double beer_c = 20.0;
};
std::vector<ProfilePoint> parse_profile(const std::string& text);

struct CalPoint {
    double reading = 1.0, truth = 1.0;
};
std::vector<CalPoint> parse_calibration(const std::string& text);

// Splits on commas, trimming spaces; rejects over-long lines.
std::vector<std::string> split_csv_line(const std::string& line);
std::vector<std::string> split_lines(const std::string& text);

}  // namespace wc
