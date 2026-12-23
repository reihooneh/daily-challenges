// util.hpp - small shared helpers: errors, bounded file I/O, parsing,
// statistics, random numbers, hashing.
#pragma once

#include <cstdint>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

namespace vf {

// Every user-facing failure is a vf::Error with a plain-language message.
struct Error : std::runtime_error {
    using std::runtime_error::runtime_error;
};

// Hard limits that keep hostile or broken input from exhausting memory.
constexpr std::size_t kMaxFileBytes = 64u * 1024u * 1024u;  // 64 MiB
constexpr std::size_t kMaxLineBytes = 4096;
constexpr int kMaxMeters = 200;
constexpr int kMaxIntervals = 50000;

// Reads a whole regular file (never a directory, device, fifo or symlink),
// refusing anything above max_bytes.
std::string read_file_bounded(const std::string& path, std::size_t max_bytes = kMaxFileBytes);

// Writes a file atomically-ish: refuses to follow a symlink or replace
// anything that is not a regular file.
void write_file_safe(const std::string& path, const std::string& content);

// Strict number parsing: the whole token must be a finite number.
double parse_double(const std::string& s, const std::string& what);
long parse_long(const std::string& s, const std::string& what, long lo, long hi);

// Splits on a single delimiter, trims spaces and tabs from each field.
std::vector<std::string> split_trim(const std::string& line, char delim);
std::vector<std::string> split_ws(const std::string& line);

// Identifiers: 1-32 characters from [A-Za-z0-9_-].
bool valid_id(const std::string& s);

// ---- statistics ----
double normal_quantile(double p);  // Wichura AS241, |rel err| < 1e-15
double normal_cdf(double x);
double mean(const std::vector<double>& v);
double stdev(const std::vector<double>& v);  // sample (n-1)
double quantile_sorted(const std::vector<double>& sorted, double p);

// Wilson score interval for a binomial proportion.
void wilson(int k, int n, double z, double& lo, double& hi);

// ---- random numbers ----
// A seeded engine so every run is reproducible.
using Rng = std::mt19937_64;

// ---- formatting ----
std::string fmt(double v, int decimals);
std::string pad_left(const std::string& s, std::size_t w);
std::string pad_right(const std::string& s, std::size_t w);
std::string html_escape(const std::string& s);

// ---- hashing for the report's Content-Security-Policy ----
std::string sha256_raw(const std::string& data);  // 32 raw bytes
std::string base64(const std::string& data);
std::string hex(const std::string& raw);

}  // namespace vf
