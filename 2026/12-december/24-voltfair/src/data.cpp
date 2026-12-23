// data.cpp - see data.hpp.
#include "data.hpp"

#include <algorithm>
#include <cmath>
#include <map>
#include <sstream>
#include <unordered_map>

#include "util.hpp"

namespace vf {

int MeterData::index_of(const std::string& name) const {
    for (int i = 0; i < n(); ++i)
        if (meters[static_cast<std::size_t>(i)] == name) return i;
    return -1;
}

MeterData parse_meter_csv(const std::string& text, int slots_per_day) {
    if (slots_per_day < 1 || slots_per_day > 1440) throw Error("slots per day must be 1-1440");
    if (text.find('\0') != std::string::npos) throw Error("meter file contains NUL bytes; is it really CSV?");
    struct Rec { double v, p, q; };
    std::map<long, std::unordered_map<int, Rec>> rows;  // interval -> meter -> reading
    std::vector<std::string> names;
    std::unordered_map<std::string, int> idx;
    std::istringstream is(text);
    std::string line;
    int lineno = 0;
    bool header = false;
    std::size_t records = 0;
    while (std::getline(is, line)) {
        ++lineno;
        if (line.size() > kMaxLineBytes) throw Error("line " + std::to_string(lineno) + " is too long");
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty() || line[0] == '#') continue;
        auto c = split_trim(line, ',');
        const std::string where = "line " + std::to_string(lineno);
        if (!header) {
            if (c.size() != 5 || c[0] != "interval" || c[1] != "meter" || c[2] != "voltage_v" || c[3] != "p_kw" || c[4] != "q_kvar")
                throw Error("the header must be: interval,meter,voltage_v,p_kw,q_kvar");
            header = true;
            continue;
        }
        if (c.size() != 5) throw Error(where + ": expected 5 fields, found " + std::to_string(c.size()));
        long t = parse_long(c[0], where + " interval", 0, 100000000L);
        if (!valid_id(c[1])) throw Error(where + ": meter names must be 1-32 letters, digits, _ or -");
        double v = parse_double(c[2], where + " voltage");
        double p = parse_double(c[3], where + " p_kw");
        double q = parse_double(c[4], where + " q_kvar");
        if (v < 150 || v > 300) throw Error(where + ": voltage " + c[2] + " V is outside 150-300 V");
        if (std::fabs(p) > 200 || std::fabs(q) > 200) throw Error(where + ": power must be within +/-200 kW or kvar");
        auto it = idx.find(c[1]);
        int m;
        if (it == idx.end()) {
            if (static_cast<int>(names.size()) >= kMaxMeters + 1) throw Error("too many meters (limit " + std::to_string(kMaxMeters) + ")");
            m = static_cast<int>(names.size());
            idx[c[1]] = m;
            names.push_back(c[1]);
        } else {
            m = it->second;
        }
        auto& slot = rows[t];
        if (slot.count(m)) throw Error(where + ": duplicate reading for meter " + c[1] + " at interval " + c[0]);
        if (rows.size() > static_cast<std::size_t>(kMaxIntervals)) throw Error("too many intervals (limit " + std::to_string(kMaxIntervals) + ")");
        slot[m] = {v, p, q};
        ++records;
    }
    if (!header) throw Error("meter file is empty");
    auto tx = idx.find("TX");
    if (tx == idx.end()) throw Error("no readings for meter TX (the transformer)");
    if (names.size() < 2) throw Error("need at least one customer meter besides TX");

    // Put TX first, customers in order of first appearance.
    MeterData d;
    d.slots_per_day = slots_per_day;
    std::vector<int> order{tx->second};
    for (int i = 0; i < static_cast<int>(names.size()); ++i)
        if (i != tx->second) order.push_back(i);
    for (int i : order) d.meters.push_back(names[static_cast<std::size_t>(i)]);
    const std::size_t n = d.meters.size();
    d.v.assign(n, {}); d.p.assign(n, {}); d.q.assign(n, {});
    for (const auto& [t, recs] : rows) {
        if (recs.size() != n) { ++d.dropped_intervals; continue; }
        d.interval.push_back(t);
        for (std::size_t k = 0; k < n; ++k) {
            const Rec& r = recs.at(order[k]);
            d.v[k].push_back(r.v);
            d.p[k].push_back(k == 0 ? 0.0 : r.p);
            d.q[k].push_back(k == 0 ? 0.0 : r.q);
        }
    }
    if (d.T() < 2 * slots_per_day)
        throw Error("need at least two full days of intervals in which every meter reported (have " + std::to_string(d.T()) + ")");
    if (d.dropped_intervals > d.T())
        throw Error("more than half of the intervals are missing a meter; check the export");
    (void)records;
    return d;
}

std::string meter_csv(const MeterData& d) {
    std::ostringstream o;
    o << "interval,meter,voltage_v,p_kw,q_kvar\n";
    for (int t = 0; t < d.T(); ++t)
        for (int m = 0; m < d.n(); ++m) {
            auto mi = static_cast<std::size_t>(m), ti = static_cast<std::size_t>(t);
            o << d.interval[ti] << ',' << d.meters[mi] << ',' << fmt(d.v[mi][ti], 1) << ',' << fmt(d.p[mi][ti], 3) << ','
              << fmt(d.q[mi][ti], 3) << '\n';
        }
    return o.str();
}

MeterData align_to(const MeterData& d, const Feeder& f) {
    MeterData o = d;
    o.meters = f.names;
    const std::size_t n = f.names.size();
    o.v.assign(n, {}); o.p.assign(n, {}); o.q.assign(n, {});
    for (std::size_t i = 0; i < n; ++i) {
        int k = d.index_of(f.names[i]);
        if (k < 0) throw Error("the model has meter '" + f.names[i] + "' but the data does not");
        auto ki = static_cast<std::size_t>(k);
        o.v[i] = d.v[ki]; o.p[i] = d.p[ki]; o.q[i] = d.q[ki];
    }
    return o;
}

SlotStats tx_voltage_at_slot(const MeterData& d, int slot) {
    SlotStats s;
    for (int t = 0; t < d.T(); ++t)
        if (d.slot_of(t) == slot) s.values.push_back(d.v[0][static_cast<std::size_t>(t)]);
    s.count = static_cast<int>(s.values.size());
    if (s.count < 2) throw Error("fewer than two days of data at time slot " + std::to_string(slot));
    s.mean = mean(s.values);
    s.sd = stdev(s.values);
    return s;
}

}  // namespace vf
