#include "io.hpp"

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <map>
#include <sstream>

namespace wc {

namespace fs = std::filesystem;

namespace {
std::string trim(const std::string& s) {
    const auto b = s.find_first_not_of(" \t\r");
    if (b == std::string::npos) return "";
    const auto e = s.find_last_not_of(" \t\r");
    return s.substr(b, e - b + 1);
}

std::string lower(std::string s) {
    for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

bool printable(const std::string& s) {
    return std::all_of(s.begin(), s.end(), [](char c) {
        const auto u = static_cast<unsigned char>(c);
        return u == '\t' || (u >= 0x20 && u < 0x7f);
    });
}
}  // namespace

double parse_number(const std::string& token, double lo, double hi, const std::string& what) {
    const std::string t = trim(token);
    if (t.empty() || t.size() > 32) throw InputError(what + ": expected a number");
    // Plain decimal notation only: no hex, inf, nan or locale surprises.
    if (t.find_first_not_of("0123456789+-.eE") != std::string::npos)
        throw InputError(what + ": '" + t + "' is not a number");
    errno = 0;
    char* end = nullptr;
    const double v = std::strtod(t.c_str(), &end);
    if (end != t.c_str() + t.size() || errno == ERANGE || !std::isfinite(v))
        throw InputError(what + ": '" + t + "' is not a number");
    if (v < lo || v > hi) {
        std::ostringstream os;
        os << what << ": " << v << " is outside [" << lo << ", " << hi << "]";
        throw InputError(os.str());
    }
    return v;
}

std::string read_text_file(const std::string& path, std::size_t max_bytes) {
    if (path.empty() || path.find('\0') != std::string::npos) throw InputError("empty file name");
    std::error_code ec;
    const auto st = fs::symlink_status(path, ec);
    if (ec) throw InputError("cannot open " + path);
    if (fs::is_symlink(st)) throw InputError(path + ": refusing to follow a symbolic link");
    if (!fs::is_regular_file(st)) throw InputError(path + ": not a regular file");
    const auto size = fs::file_size(path, ec);
    if (ec || size > max_bytes) throw InputError(path + ": file is larger than the limit");
    std::ifstream in(path, std::ios::binary);
    if (!in) throw InputError("cannot open " + path);
    std::string text(static_cast<std::size_t>(size), '\0');
    in.read(text.data(), static_cast<std::streamsize>(size));
    text.resize(static_cast<std::size_t>(in.gcount()));
    return text;
}

void write_text_file(const std::string& path, const std::string& text) {
    if (path.empty() || path.find('\0') != std::string::npos) throw InputError("empty output name");
    std::error_code ec;
    const auto st = fs::symlink_status(path, ec);
    if (!ec && fs::exists(st)) {
        if (fs::is_symlink(st) || !fs::is_regular_file(st))
            throw InputError(path + ": will only replace a regular file");
    }
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    if (!out) throw InputError("cannot write " + path);
    out << text;
    if (!out) throw InputError("write failed: " + path);
}

std::vector<std::string> split_lines(const std::string& text) {
    if (text.size() > Limits::kMaxFileBytes) throw InputError("input too large");
    std::vector<std::string> lines;
    std::string cur;
    for (char c : text) {
        if (c == '\n') {
            lines.push_back(cur);
            cur.clear();
            if (lines.size() > Limits::kMaxRows + 1) throw InputError("too many lines");
        } else {
            cur.push_back(c);
            if (cur.size() > Limits::kMaxLineBytes) throw InputError("line too long");
        }
    }
    if (!cur.empty()) lines.push_back(cur);
    for (const auto& l : lines)
        if (!printable(trim(l))) throw InputError("non-printable characters in input");
    return lines;
}

std::vector<std::string> split_csv_line(const std::string& line) {
    if (line.size() > Limits::kMaxLineBytes) throw InputError("line too long");
    std::vector<std::string> out;
    std::string cur;
    for (char c : line) {
        if (c == ',') {
            out.push_back(trim(cur));
            cur.clear();
        } else {
            cur.push_back(c);
        }
    }
    out.push_back(trim(cur));
    return out;
}

Recipe parse_recipe(const std::string& text) {
    Recipe r;
    std::map<std::string, bool> seen;
    int lineno = 0;
    for (const std::string& raw : split_lines(text)) {
        ++lineno;
        std::string line = raw;
        const auto hash = line.find('#');
        if (hash != std::string::npos) line = line.substr(0, hash);
        line = trim(line);
        if (line.empty()) continue;
        const auto eq = line.find('=');
        if (eq == std::string::npos)
            throw InputError("recipe line " + std::to_string(lineno) + ": expected key = value");
        const std::string key = lower(trim(line.substr(0, eq)));
        const std::string val = trim(line.substr(eq + 1));
        if (seen[key]) throw InputError("recipe: '" + key + "' given twice");
        seen[key] = true;
        const std::string w = "recipe " + key;
        if (key == "og") r.og = parse_number(val, 1.010, 1.150, w);
        else if (key == "volume_l") r.volume_l = parse_number(val, 0.5, 2000, w);
        else if (key == "pitch_gpl") r.pitch_gpl = parse_number(val, 0.02, 3.0, w);
        else if (key == "attenuation") r.attenuation = parse_number(val, 0.4, 0.95, w);
        else if (key == "attenuation_sd") r.attenuation_sd = parse_number(val, 0.005, 0.15, w);
        else if (key == "temp_min") r.temp_min = parse_number(val, 2, 35, w);
        else if (key == "temp_max") r.temp_max = parse_number(val, 2, 35, w);
        else if (key == "ramp_c_per_h") r.ramp_c_per_h = parse_number(val, 0.02, 5, w);
        else if (key == "block_hours") r.block_hours = parse_number(val, 6, 240, w);
        else if (key == "blocks") r.blocks = static_cast<int>(parse_number(val, 1, 8, w));
        else if (key == "max_step_c") r.max_step_c = parse_number(val, 0.5, 20, w);
        else if (key == "ester_max") r.ester_max = parse_number(val, 1, 200, w);
        else if (key == "vdk_max") r.vdk_max = parse_number(val, 0.01, 2, w);
        else if (key == "sugar_done") r.sugar_done = parse_number(val, 0.1, 20, w);
        else if (key == "horizon_days") r.horizon_h = 24.0 * parse_number(val, 2, 60, w);
        else if (key == "ua_w_per_k") r.ua_w_per_k = parse_number(val, 0.1, 500, w);
        else if (key == "chamber_min") r.chamber_min = parse_number(val, -10, 40, w);
        else if (key == "chamber_max") r.chamber_max = parse_number(val, -10, 45, w);
        else if (key == "tilt_sd") r.tilt_sd = parse_number(val, 1e-4, 0.02, w);
        else if (key == "tilt_cal") {
            std::istringstream is(val);
            std::string tok;
            std::size_t i = 0;
            while (is >> tok) {
                if (i >= 3) throw InputError("recipe tilt_cal: at most 3 coefficients");
                r.tilt_cal[i++] = parse_number(tok, -1e3, 1e3, w);
            }
            if (i == 0) throw InputError("recipe tilt_cal: no coefficients");
            for (; i < 3; ++i) r.tilt_cal[i] = 0.0;
        } else {
            throw InputError("recipe: unknown key '" + key + "'");
        }
    }
    if (r.temp_min >= r.temp_max) throw InputError("recipe: temp_min must be below temp_max");
    if (r.chamber_min >= r.chamber_max) throw InputError("recipe: chamber_min must be below chamber_max");
    if (std::isfinite(r.og) && r.og < 1.010) throw InputError("recipe: og too low");
    return r;
}

namespace {
std::vector<std::vector<std::string>> read_table(const std::string& text,
                                                 const std::vector<std::string>& header,
                                                 std::size_t min_cols) {
    const auto lines = split_lines(text);
    std::vector<std::vector<std::string>> rows;
    bool have_header = false;
    for (const auto& raw : lines) {
        const std::string line = trim(raw);
        if (line.empty() || line[0] == '#') continue;
        auto cols = split_csv_line(line);
        if (!have_header) {
            for (auto& c : cols) c = lower(c);
            if (cols.size() < min_cols || !std::equal(header.begin(), header.begin() + static_cast<long>(min_cols), cols.begin()))
                throw InputError("expected header starting: " + [&] {
                    std::string h;
                    for (std::size_t i = 0; i < min_cols; ++i) h += (i ? "," : "") + header[i];
                    return h;
                }());
            have_header = true;
            continue;
        }
        if (cols.size() < min_cols || cols.size() > header.size())
            throw InputError("row " + std::to_string(rows.size() + 1) + ": wrong number of columns");
        rows.push_back(std::move(cols));
        if (rows.size() > Limits::kMaxRows) throw InputError("too many rows");
    }
    if (!have_header) throw InputError("empty table");
    return rows;
}
}  // namespace

std::vector<Reading> parse_log(const std::string& text) {
    const auto rows = read_table(text, {"hours", "kind", "value", "temp_c"}, 4);
    std::vector<Reading> out;
    double last = -1.0;
    for (std::size_t i = 0; i < rows.size(); ++i) {
        const auto& c = rows[i];
        const std::string w = "log row " + std::to_string(i + 1);
        Reading r;
        r.hours = parse_number(c[0], 0.0, Limits::kMaxHours, w + " hours");
        if (r.hours < last) throw InputError(w + ": hours must not go backwards");
        last = r.hours;
        const std::string k = lower(c[1]);
        if (k == "tilt") {
            r.kind = ReadingKind::Tilt;
            r.value = parse_number(c[2], 0.980, 1.200, w + " gravity");
        } else if (k == "hydrometer") {
            r.kind = ReadingKind::Hydrometer;
            r.value = parse_number(c[2], 0.980, 1.200, w + " gravity");
        } else if (k == "brix") {
            r.kind = ReadingKind::Brix;
            r.value = parse_number(c[2], 0.0, 40.0, w + " brix");
        } else {
            throw InputError(w + ": kind must be tilt, hydrometer or brix");
        }
        r.temp_c = parse_number(c[3], -2.0, 40.0, w + " temperature");
        out.push_back(r);
    }
    if (out.empty()) throw InputError("log has no readings");
    return out;
}

std::vector<ProfilePoint> parse_profile(const std::string& text) {
    const auto rows = read_table(text, {"hours", "beer_c", "chamber_c"}, 2);
    std::vector<ProfilePoint> out;
    double last = -1.0;
    for (std::size_t i = 0; i < rows.size(); ++i) {
        const std::string w = "profile row " + std::to_string(i + 1);
        ProfilePoint p;
        p.hours = parse_number(rows[i][0], 0.0, Limits::kMaxHours, w + " hours");
        if (p.hours <= last) throw InputError(w + ": hours must increase");
        last = p.hours;
        p.beer_c = parse_number(rows[i][1], 0.0, 40.0, w + " beer_c");
        out.push_back(p);
    }
    if (out.size() < 2) throw InputError("profile needs at least two points");
    return out;
}

std::vector<CalPoint> parse_calibration(const std::string& text) {
    const auto rows = read_table(text, {"reading", "truth"}, 2);
    std::vector<CalPoint> out;
    for (std::size_t i = 0; i < rows.size(); ++i) {
        const std::string w = "calibration row " + std::to_string(i + 1);
        CalPoint p;
        p.reading = parse_number(rows[i][0], 0.980, 1.200, w + " reading");
        p.truth = parse_number(rows[i][1], 0.980, 1.200, w + " truth");
        out.push_back(p);
    }
    if (out.size() < 3) throw InputError("calibration needs at least 3 points");
    return out;
}

}  // namespace wc
