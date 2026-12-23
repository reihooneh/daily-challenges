// report.cpp - see report.hpp. The HTML report is Art Deco: midnight navy,
// brass gold and ivory, a sunburst crest, stepped chamfered panels and
// condensed capitals. It carries no scripts, loads nothing from the network,
// and pins its one style block by hash in a strict Content-Security-Policy.
#include "report.hpp"

#include <algorithm>
#include <cmath>
#include <sstream>

#include "util.hpp"

namespace vf {

std::string text_table(const std::vector<std::string>& head, const std::vector<std::vector<std::string>>& rows,
                       const std::vector<bool>& right) {
    std::vector<std::size_t> w(head.size(), 0);
    auto width = [](const std::string& s) {
        std::size_t n = 0;  // count UTF-8 code points, not bytes
        for (unsigned char c : s) n += (c & 0xC0) != 0x80;
        return n;
    };
    for (std::size_t i = 0; i < head.size(); ++i) w[i] = width(head[i]);
    for (const auto& r : rows)
        for (std::size_t i = 0; i < r.size() && i < w.size(); ++i) w[i] = std::max(w[i], width(r[i]));
    auto cell = [&](const std::string& s, std::size_t i) {
        std::size_t pad = w[i] > width(s) ? w[i] - width(s) : 0;
        bool r = i < right.size() && right[i];
        return r ? std::string(pad, ' ') + s : s + std::string(pad, ' ');
    };
    std::ostringstream o;
    for (std::size_t i = 0; i < head.size(); ++i) o << (i ? "  " : "") << cell(head[i], i);
    o << "\n";
    for (std::size_t i = 0; i < head.size(); ++i) o << (i ? "  " : "") << std::string(w[i], '-');
    o << "\n";
    for (const auto& r : rows) {
        for (std::size_t i = 0; i < head.size(); ++i) o << (i ? "  " : "") << cell(i < r.size() ? r[i] : "", i);
        o << "\n";
    }
    return o.str();
}

std::string text_bars(const std::vector<std::string>& labels, const std::vector<double>& values, double vmax, int width,
                      double mark, const std::string& unit) {
    std::ostringstream o;
    std::size_t lw = 0;
    for (const auto& l : labels) lw = std::max(lw, l.size());
    const int markpos = vmax > 0 ? static_cast<int>(std::lround(mark / vmax * width)) : -1;
    for (std::size_t i = 0; i < labels.size(); ++i) {
        int len = vmax > 0 ? static_cast<int>(std::lround(std::clamp(values[i] / vmax, 0.0, 1.0) * width)) : 0;
        std::string bar;
        for (int k = 0; k < width; ++k) {
            if (k < len) bar += "█";
            else if (k == markpos) bar += "┊";
            else bar += " ";
        }
        o << pad_right(labels[i], lw) << " " << bar << " " << fmt(values[i], 2) << " " << unit << "\n";
    }
    return o.str();
}

std::string text_curve(const std::vector<double>& x, const std::vector<double>& y, double level, const std::string& xlabel,
                       const std::string& ylabel) {
    const int H = 10;
    std::ostringstream o;
    o << ylabel << "\n";
    for (int row = H; row >= 0; --row) {
        double yv = static_cast<double>(row) / H;
        o << pad_left(fmt(yv, 1), 4) << " │";
        int lrow = static_cast<int>(std::lround(level * H));
        for (std::size_t i = 0; i < x.size(); ++i) {
            int yr = static_cast<int>(std::lround(std::clamp(y[i], 0.0, 1.0) * H));
            if (yr == row) o << " ● ";
            else if (row == lrow) o << "╌╌╌";
            else o << "   ";
        }
        o << "\n";
    }
    o << "     └";
    for (std::size_t i = 0; i < x.size(); ++i) o << "───";
    o << "\n      ";
    for (std::size_t i = 0; i < x.size(); ++i) o << pad_left(fmt(x[i], 0), 2) << " ";
    o << "  " << xlabel << "\n";
    return o.str();
}

std::string csp_hash(const std::string& css) { return "'sha256-" + base64(sha256_raw(css)) + "'"; }

namespace {

const char* kGold = "#d4af37";
const char* kIvory = "#f3ead3";
const char* kTeal = "#3fa69b";
const char* kRed = "#d9534f";
const char* kNavy = "#0d1626";

std::string color_for(double frac) {
    // Red (no export) through brass to teal (full allowance).
    frac = std::clamp(frac, 0.0, 1.0);
    auto mix = [](int a, int b, double t) { return static_cast<int>(std::lround(a + (b - a) * t)); };
    int r, g, b;
    if (frac < 0.5) {
        double t = frac / 0.5;
        r = mix(0xd9, 0xd4, t); g = mix(0x53, 0xaf, t); b = mix(0x4f, 0x37, t);
    } else {
        double t = (frac - 0.5) / 0.5;
        r = mix(0xd4, 0x3f, t); g = mix(0xaf, 0xa6, t); b = mix(0x37, 0x9b, t);
    }
    char buf[16];
    (void)std::snprintf(buf, sizeof buf, "#%02x%02x%02x", r, g, b);
    return buf;
}

std::string sunburst() {
    std::ostringstream o;
    o << "<svg class=\"crest\" viewBox=\"0 0 600 150\" role=\"img\" aria-label=\"Sunburst crest\">";
    for (int k = 0; k <= 18; ++k) {
        double a = 3.14159265358979 * k / 18.0;
        double x = 300 - 290 * std::cos(a), y = 150 - 140 * std::sin(a);
        o << "<line x1=\"300\" y1=\"150\" x2=\"" << fmt(x, 1) << "\" y2=\"" << fmt(y, 1) << "\" stroke=\"" << kGold
          << "\" stroke-width=\"" << (k % 2 ? "1" : "2.5") << "\" opacity=\"" << (k % 2 ? "0.45" : "0.85") << "\"/>";
    }
    for (int r = 40; r <= 120; r += 40)
        o << "<path d=\"M" << 300 - r << " 150 A" << r << " " << r << " 0 0 1 " << 300 + r << " 150\" fill=\"none\" stroke=\""
          << kGold << "\" stroke-width=\"1.5\"/>";
    o << "<path d=\"M300 150 L300 20 M290 40 L300 20 L310 40\" stroke=\"" << kIvory << "\" stroke-width=\"3\" fill=\"none\"/>";
    o << "</svg>";
    return o.str();
}

std::string tree_svg(const Feeder& f, const std::vector<double>& limit, double cap, const std::vector<double>& conf) {
    auto ch = children_of(f.parent);
    auto depth = depth_of(f.parent);
    const std::size_t n = static_cast<std::size_t>(f.n());
    std::vector<double> xs(n, 0);
    // Leaves get consecutive columns; a parent sits over its children.
    int leaf = 0;
    std::vector<std::pair<int, bool>> st{{0, false}};
    while (!st.empty()) {
        auto [v, done] = st.back();
        st.pop_back();
        auto vi = static_cast<std::size_t>(v);
        if (done) {
            if (ch[vi].empty()) xs[vi] = leaf++;
            else {
                double s = 0;
                for (int c : ch[vi]) s += xs[static_cast<std::size_t>(c)];
                xs[vi] = s / static_cast<double>(ch[vi].size());
            }
            continue;
        }
        st.push_back({v, true});
        for (std::size_t k = ch[vi].size(); k-- > 0;) st.push_back({ch[vi][k], false});
    }
    int maxd = *std::max_element(depth.begin(), depth.end());
    const double colw = 56, rowh = 62, padx = 40, pady = 36;
    double W = padx * 2 + 24 + std::max(1, leaf - 1) * colw, H = pady * 2 + maxd * rowh + 20;
    std::ostringstream o;
    o << "<svg class=\"tree\" viewBox=\"0 0 " << fmt(W, 0) << " " << fmt(H, 0) << "\" role=\"img\" aria-label=\"Learned feeder tree, nodes coloured by export limit\">";
    auto X = [&](std::size_t i) { return padx + xs[i] * colw; };
    auto Y = [&](std::size_t i) { return pady + depth[i] * rowh; };
    for (std::size_t i = 1; i < n; ++i) {
        auto p = static_cast<std::size_t>(f.parent[i]);
        double c = i < conf.size() ? conf[i] : 1.0;
        o << "<path d=\"M" << fmt(X(p), 1) << " " << fmt(Y(p), 1) << " V" << fmt((Y(p) + Y(i)) / 2, 1) << " H" << fmt(X(i), 1)
          << " V" << fmt(Y(i), 1) << "\" fill=\"none\" stroke=\"" << kGold << "\" stroke-width=\"2\""
          << (c < 0.9 ? " stroke-dasharray=\"5 4\"" : "") << "/>";
    }
    for (std::size_t i = 0; i < n; ++i) {
        if (i == 0) {
            o << "<rect x=\"" << fmt(X(0) - 18, 1) << "\" y=\"" << fmt(Y(0) - 14, 1) << "\" width=\"36\" height=\"28\" fill=\"" << kNavy
              << "\" stroke=\"" << kGold << "\" stroke-width=\"2\"/><text x=\"" << fmt(X(0), 1) << "\" y=\"" << fmt(Y(0) + 5, 1)
              << "\" text-anchor=\"middle\" font-size=\"13\" fill=\"" << kIvory << "\">TX</text>";
            continue;
        }
        double frac = cap > 0 && i < limit.size() ? limit[i] / cap : 0;
        o << "<g><title>" << html_escape(f.names[i]) << ": " << fmt(i < limit.size() ? limit[i] : 0, 2) << " kW</title>";
        o << "<polygon points=\"" << fmt(X(i), 1) << "," << fmt(Y(i) - 13, 1) << " " << fmt(X(i) + 13, 1) << "," << fmt(Y(i), 1)
          << " " << fmt(X(i), 1) << "," << fmt(Y(i) + 13, 1) << " " << fmt(X(i) - 13, 1) << "," << fmt(Y(i), 1) << "\" fill=\""
          << color_for(frac) << "\" stroke=\"" << kIvory << "\" stroke-width=\"1.2\"/>";
        o << "<text x=\"" << fmt(X(i) + 16, 1) << "\" y=\"" << fmt(Y(i) - 6, 1) << "\" font-size=\"11\" fill=\""
          << kIvory << "\">" << html_escape(f.names[i]) << "</text></g>";
    }
    o << "</svg>";
    return o.str();
}

std::string bars_svg(const Feeder& f, const std::vector<double>& limit, double cap, double static_kw) {
    const auto order = topo_order(f.parent);
    std::vector<int> nodes;
    for (int v : order)
        if (v != 0) nodes.push_back(v);
    const double bw = 22, gap = 8, pl = 46, pb = 52, pt = 16, h = 220;
    double W = pl + static_cast<double>(nodes.size()) * (bw + gap) + 20, H = pt + h + pb;
    std::ostringstream o;
    o << "<svg class=\"bars\" viewBox=\"0 0 " << fmt(W, 0) << " " << fmt(H, 0) << "\" role=\"img\" aria-label=\"Export limit per customer\">";
    for (int k = 0; k <= 5; ++k) {
        double v = cap * k / 5.0, y = pt + h - h * k / 5.0;
        o << "<line x1=\"" << pl << "\" x2=\"" << fmt(W - 10, 0) << "\" y1=\"" << fmt(y, 1) << "\" y2=\"" << fmt(y, 1)
          << "\" stroke=\"" << kGold << "\" stroke-opacity=\"0.18\"/><text x=\"" << pl - 8 << "\" y=\"" << fmt(y + 4, 1)
          << "\" text-anchor=\"end\" font-size=\"11\" fill=\"" << kIvory << "\">" << fmt(v, 0) << "</text>";
    }
    for (std::size_t k = 0; k < nodes.size(); ++k) {
        auto i = static_cast<std::size_t>(nodes[k]);
        double x = pl + static_cast<double>(k) * (bw + gap) + gap / 2, bh = h * std::clamp(limit[i] / cap, 0.0, 1.0);
        o << "<g><title>" << html_escape(f.names[i]) << ": " << fmt(limit[i], 2) << " kW</title><rect x=\"" << fmt(x, 1) << "\" y=\""
          << fmt(pt + h - bh, 1) << "\" width=\"" << bw << "\" height=\"" << fmt(bh, 1) << "\" fill=\"" << color_for(limit[i] / cap)
          << "\"/></g>";
        o << "<text x=\"" << fmt(x + bw / 2, 1) << "\" y=\"" << fmt(pt + h + 14, 1) << "\" font-size=\"10\" fill=\"" << kIvory
          << "\" text-anchor=\"end\" transform=\"rotate(-60 " << fmt(x + bw / 2, 1) << " " << fmt(pt + h + 14, 1) << ")\">"
          << html_escape(f.names[i]) << "</text>";
    }
    double ys = pt + h - h * static_kw / cap;
    o << "<line x1=\"" << pl << "\" x2=\"" << fmt(W - 10, 0) << "\" y1=\"" << fmt(ys, 1) << "\" y2=\"" << fmt(ys, 1) << "\" stroke=\""
      << kRed << "\" stroke-width=\"2\" stroke-dasharray=\"7 5\"/>";
    o << "<text x=\"" << fmt(W - 12, 0) << "\" y=\"" << fmt(ys - 6, 1) << "\" text-anchor=\"end\" font-size=\"11\" fill=\"" << kRed
      << "\">fixed " << fmt(static_kw, 0) << " kW rule</text>";
    o << "<text x=\"12\" y=\"" << fmt(pt + h / 2, 0) << "\" font-size=\"11\" fill=\"" << kIvory << "\" transform=\"rotate(-90 12 "
      << fmt(pt + h / 2, 0) << ")\" text-anchor=\"middle\">kW</text>";
    o << "</svg>";
    return o.str();
}

std::string curve_svg(const std::vector<HostingPoint>& hp, double eps, double fair_uniform_hint) {
    const double pl = 52, pr = 16, pt = 16, pb = 44, w = 560, h = 240;
    double xmax = hp.empty() ? 1 : hp.back().kw;
    auto X = [&](double v) { return pl + w * v / xmax; };
    auto Y = [&](double p) { return pt + h * (1 - p); };
    std::ostringstream o;
    o << "<svg class=\"curve\" viewBox=\"0 0 " << fmt(pl + w + pr, 0) << " " << fmt(pt + h + pb, 0)
      << "\" role=\"img\" aria-label=\"Chance of over-voltage against equal export for everyone\">";
    for (int k = 0; k <= 4; ++k) {
        double p = k / 4.0;
        o << "<line x1=\"" << pl << "\" x2=\"" << pl + w << "\" y1=\"" << fmt(Y(p), 1) << "\" y2=\"" << fmt(Y(p), 1) << "\" stroke=\""
          << kGold << "\" stroke-opacity=\"0.18\"/><text x=\"" << pl - 8 << "\" y=\"" << fmt(Y(p) + 4, 1)
          << "\" text-anchor=\"end\" font-size=\"11\" fill=\"" << kIvory << "\">" << fmt(p * 100, 0) << "%</text>";
    }
    std::string band_top, band_bot, line;
    for (std::size_t i = 0; i < hp.size(); ++i) {
        band_top += (i ? " L" : "M") + fmt(X(hp[i].kw), 1) + " " + fmt(Y(hp[i].v.hi), 1);
        line += (i ? " L" : "M") + fmt(X(hp[i].kw), 1) + " " + fmt(Y(hp[i].v.p), 1);
    }
    for (std::size_t i = hp.size(); i-- > 0;) band_bot += " L" + fmt(X(hp[i].kw), 1) + " " + fmt(Y(hp[i].v.lo), 1);
    o << "<path d=\"" << band_top << band_bot << " Z\" fill=\"" << kGold << "\" fill-opacity=\"0.22\"/>";
    o << "<path d=\"" << line << "\" fill=\"none\" stroke=\"" << kGold << "\" stroke-width=\"2.5\"/>";
    for (const auto& p : hp)
        o << "<circle cx=\"" << fmt(X(p.kw), 1) << "\" cy=\"" << fmt(Y(p.v.p), 1) << "\" r=\"3.5\" fill=\"" << kIvory << "\"/>";
    o << "<line x1=\"" << pl << "\" x2=\"" << pl + w << "\" y1=\"" << fmt(Y(eps), 1) << "\" y2=\"" << fmt(Y(eps), 1)
      << "\" stroke=\"" << kTeal << "\" stroke-width=\"2\" stroke-dasharray=\"6 4\"/><text x=\"" << pl + w - 4 << "\" y=\""
      << fmt(Y(eps) - 6, 1) << "\" text-anchor=\"end\" font-size=\"11\" fill=\"" << kTeal << "\">target " << fmt(eps * 100, 0)
      << "%</text>";
    if (fair_uniform_hint > 0)
        o << "<line x1=\"" << fmt(X(fair_uniform_hint), 1) << "\" x2=\"" << fmt(X(fair_uniform_hint), 1) << "\" y1=\"" << pt
          << "\" y2=\"" << pt + h << "\" stroke=\"" << kTeal << "\" stroke-opacity=\"0.7\"/>";
    for (std::size_t i = 0; i < hp.size(); i += std::max<std::size_t>(1, hp.size() / 5))
        o << "<text x=\"" << fmt(X(hp[i].kw), 1) << "\" y=\"" << pt + h + 18 << "\" text-anchor=\"middle\" font-size=\"11\" fill=\""
          << kIvory << "\">" << fmt(hp[i].kw, xmax < 6 ? 1 : 0) << "</text>";
    o << "<text x=\"" << pl + w / 2 << "\" y=\"" << pt + h + 38 << "\" text-anchor=\"middle\" font-size=\"12\" fill=\"" << kIvory
      << "\">equal export for every customer (kW)</text></svg>";
    return o.str();
}

std::string pct(double p) { return fmt(100 * p, 1) + "%"; }

}  // namespace

std::string html_report(const ReportInput& in) {
    if (!in.data || !in.learned || !in.fair || !in.plugin || !in.watch) throw Error("internal: incomplete report input");
    const Feeder& m = in.learned->model;
    const Envelope& E = *in.fair;
    std::ostringstream css;
    if (!in.font_display.empty())
        css << "@font-face{font-family:'Anton';src:url(data:font/woff2;base64," << base64(in.font_display)
            << ") format('woff2');font-display:swap}";
    if (!in.font_body.empty())
        css << "@font-face{font-family:'Montserrat';src:url(data:font/woff2;base64," << base64(in.font_body)
            << ") format('woff2');font-weight:100 900;font-display:swap}";
    css << R"CSS(
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%}
body{margin:0;background:#0d1626;color:#f3ead3;font-family:'Montserrat',system-ui,sans-serif;font-size:16px;line-height:1.6;
background-image:repeating-linear-gradient(90deg,rgba(212,175,55,.05) 0 1px,transparent 1px 48px)}
main{max-width:1100px;margin:0 auto;padding:24px 16px 64px}
header{text-align:center;padding:8px 0 24px;border-bottom:3px double #d4af37}
.crest{width:min(560px,100%);height:auto;display:block;margin:0 auto}
h1{font-family:'Anton',Impact,sans-serif;font-weight:400;letter-spacing:.28em;font-size:clamp(2.4rem,9vw,4.6rem);margin:.1em 0 0;color:#d4af37;
text-transform:uppercase;line-height:1.05;padding-left:.28em}
.tag{letter-spacing:.18em;text-transform:uppercase;font-size:.78rem;color:#cdbf98;margin:.4em 0 0}
h2{font-family:'Anton',Impact,sans-serif;font-weight:400;letter-spacing:.2em;text-transform:uppercase;color:#d4af37;font-size:1.45rem;
margin:0 0 .6em;display:flex;align-items:center;gap:.7em}
h2::before,h2::after{content:"";flex:1;height:0;border-top:3px double #d4af37;min-width:16px}
.panel{position:relative;margin:28px 0;padding:24px clamp(14px,3vw,30px);background:#111d31;border:1px solid #d4af37;
clip-path:polygon(18px 0,calc(100% - 18px) 0,100% 18px,100% calc(100% - 18px),calc(100% - 18px) 100%,18px 100%,0 calc(100% - 18px),0 18px);
box-shadow:inset 0 0 0 6px #111d31,inset 0 0 0 7px rgba(212,175,55,.55)}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:16px;margin-top:24px}
.tile{background:#111d31;border:1px solid #d4af37;padding:16px 14px;text-align:center;
clip-path:polygon(12px 0,calc(100% - 12px) 0,100% 12px,100% 100%,0 100%,0 12px)}
.tile b{display:block;font-family:'Anton',Impact,sans-serif;font-weight:400;font-size:2.1rem;letter-spacing:.06em;color:#d4af37;line-height:1.2}
.tile span{font-size:.8rem;letter-spacing:.08em;text-transform:uppercase;color:#cdbf98}
.tile.warn b{color:#d9534f}.tile.ok b{color:#3fa69b}
p{max-width:72ch}
.scroll{overflow-x:auto;-webkit-overflow-scrolling:touch}
svg.tree{display:block;min-width:min(100%,520px);width:100%;height:auto}
svg.bars,svg.curve{display:block;width:100%;height:auto;min-width:320px}
table{border-collapse:collapse;width:100%;font-size:.9rem;font-variant-numeric:tabular-nums}
th{font-family:'Anton',Impact,sans-serif;font-weight:400;letter-spacing:.12em;text-transform:uppercase;color:#d4af37;text-align:left;
border-bottom:2px solid #d4af37;padding:8px 10px;white-space:nowrap}
td{padding:6px 10px;border-bottom:1px solid rgba(212,175,55,.25);white-space:nowrap}
td.n{text-align:right}
.alarm{color:#d9534f;font-weight:700}
.legend{display:flex;flex-wrap:wrap;gap:14px;font-size:.82rem;color:#cdbf98;margin:.6em 0 0}
.sw{display:inline-block;width:14px;height:14px;vertical-align:-2px;margin-right:6px;border:1px solid #f3ead3}
.s1{background:#d9534f}.s2{background:#d4af37}.s3{background:#3fa69b}
footer{margin-top:40px;text-align:center;font-size:.78rem;color:#cdbf98;letter-spacing:.06em}
footer::before{content:"";display:block;width:120px;margin:0 auto 14px;border-top:3px double #d4af37}
@media (max-width:600px){h2{font-size:1.15rem;letter-spacing:.12em}.tile b{font-size:1.7rem}body{font-size:15px}}
)CSS";
    const std::string style = css.str();
    std::ostringstream o;
    o << "<!DOCTYPE html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">"
      << "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
      << "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src " << csp_hash(style)
      << "; font-src data:; img-src data:; base-uri 'none'; form-action 'none'\">"
      << "<meta name=\"referrer\" content=\"no-referrer\"><title>" << html_escape(in.title) << "</title><style>" << style
      << "</style></head><body><main>";
    o << "<header>" << sunburst() << "<h1>Voltfair</h1><p class=\"tag\">" << html_escape(in.title)
      << "</p><p class=\"tag\">Fair solar export limits learned from smart meters</p></header>";
    // Headline tiles.
    o << "<section class=\"tiles\" aria-label=\"Summary\">";
    o << "<div class=\"tile\"><b>" << fmt(E.total_kw, 1) << " kW</b><span>fair export, whole street</span></div>";
    o << "<div class=\"tile\"><b>" << fmt(E.min_kw, 2) << " kW</b><span>smallest allowance</span></div>";
    o << "<div class=\"tile ok\"><b>" << pct(in.fair_check.p) << "</b><span>chance of over-voltage, fair limits</span></div>";
    o << "<div class=\"tile warn\"><b>" << pct(in.static_check.p) << "</b><span>same chance, fixed " << fmt(in.static_kw, 0)
      << " kW rule</span></div>";
    int alarms = 0;
    for (const auto& e : in.watch->edges) alarms += e.alarm;
    o << "<div class=\"tile" << (alarms ? " warn" : " ok") << "\"><b>" << alarms << "</b><span>impedance alarms</span></div>";
    o << "</section>";

    o << "<section class=\"panel\"><h2>The street, as the meters see it</h2><p>Learned only from " << in.data->T()
      << " half-hour readings of " << in.data->n() - 1
      << " smart meters and the transformer: who hangs off whom, and how much each span resists. Each diamond is a customer, "
         "coloured by the export they can be offered at "
      << (in.slot / 2 < 10 ? "0" : "") << in.slot / 2 << (in.slot % 2 ? ":30" : ":00")
      << ". Dashed lines are connections the data is less than 90% sure of.</p><div class=\"scroll\">"
      << tree_svg(m, E.limit_kw, in.env.cap_kw, in.learned->confidence) << "</div>";
    o << "<div class=\"legend\"><span><i class=\"sw s1\"></i>little or no export</span><span><i class=\"sw s2\"></i>about half</span>"
         "<span><i class=\"sw s3\"></i>full "
      << fmt(in.env.cap_kw, 0) << " kW</span></div></section>";

    const bool prop = in.env.policy == Policy::Proportional;
    o << "<section class=\"panel\"><h2>Fair export limits</h2><p>"
      << (prop ? "Limits maximise the sum of the logarithms of everyone's allowance (proportional fairness): nobody is left at zero, "
                 "and customers near the transformer, whose export lifts fewer neighbours' voltage, are allowed more. "
               : "Every customer gets the same allowance until someone's voltage would cross the limit; then the customers who push "
                 "that voltage stop rising and everyone else keeps going (lexicographic max-min fairness). ")
      << "No meter may go over " << fmt(in.env.vmax, 0) << " V with more than a " << pct(in.env.eps)
      << " chance, counting uncertainty in every span's impedance and in the transformer's voltage. An equal share would be "
      << fmt(E.equal_kw, 2) << " kW each.</p><div class=\"scroll\">"
      << bars_svg(m, E.limit_kw, in.env.cap_kw, in.static_kw) << "</div>";
    o << "<div class=\"scroll\"><table><thead><tr><th>Method</th><th>Total kW</th><th>Smallest kW</th><th>Over-voltage chance</th>"
         "<th>95% interval</th></tr></thead><tbody>";
    auto row = [&](const std::string& name, double tot, double mn, const ViolationEstimate& v) {
        o << "<tr><td>" << html_escape(name) << "</td><td class=\"n\">" << fmt(tot, 1) << "</td><td class=\"n\">" << fmt(mn, 2)
          << "</td><td class=\"n" << (v.p > in.env.eps * 1.5 ? " alarm" : "") << "\">" << pct(v.p) << "</td><td class=\"n\">"
          << pct(v.lo) << " – " << pct(v.hi) << "</td></tr>";
    };
    const double nn = static_cast<double>(m.n() - 1);
    row("Fixed " + fmt(in.static_kw, 0) + " kW for everyone", in.static_kw * nn, in.static_kw, in.static_check);
    row("Best guess, ignoring uncertainty", in.plugin->total_kw, in.plugin->min_kw, in.plugin_check);
    row("Voltfair (uncertainty priced in)", E.total_kw, E.min_kw, in.fair_check);
    o << "</tbody></table></div><p>Over-voltage chances are Monte Carlo estimates with the exact AC power flow, drawing impedances "
         "from their posterior and the transformer voltage from its history at this time of day.</p></section>";

    o << "<section class=\"panel\"><h2>Hosting capacity</h2><p>If every customer exported the same amount, how likely is at least one "
         "meter to go over "
      << fmt(in.env.vmax, 0) << " V? The band is a 95% interval.</p><div class=\"scroll\">"
      << curve_svg(in.hosting, in.env.eps, 0) << "</div></section>";

    o << "<section class=\"panel\"><h2>Spans and services</h2><div class=\"scroll\"><table><thead><tr><th>Meter</th><th>Fed from</th>"
         "<th>Sure</th><th>R (Ω)</th><th>90% interval</th><th>X (Ω)</th><th>Limit kW</th><th>Voltage at limit</th></tr></thead><tbody>";
    for (int v : topo_order(m.parent)) {
        if (v == 0) continue;
        auto i = static_cast<std::size_t>(v);
        double sr = std::sqrt(std::max(0.0, m.var_r[i]));
        o << "<tr><td>" << html_escape(m.names[i]) << "</td><td>" << html_escape(m.names[static_cast<std::size_t>(m.parent[i])])
          << "</td><td class=\"n\">" << pct(in.learned->confidence[i]) << "</td><td class=\"n\">" << fmt(m.r[i], 4)
          << "</td><td class=\"n\">" << fmt(m.r[i] - 1.645 * sr, 4) << " – " << fmt(m.r[i] + 1.645 * sr, 4) << "</td><td class=\"n\">"
          << fmt(m.x[i], 4) << "</td><td class=\"n\">" << fmt(E.limit_kw[i], 2) << "</td><td class=\"n\">" << fmt(E.mean_v[i], 1)
          << " ± " << fmt(E.sd_v[i], 2) << " V</td></tr>";
    }
    o << "</tbody></table></div></section>";

    o << "<section class=\"panel\"><h2>Neutral watch</h2><p>A loose or corroded neutral raises a service's loop impedance long before "
         "it gives someone a shock. Each span is tested for a step increase in resistance (generalised likelihood ratio, threshold "
      << fmt(in.watch->threshold, 1) << " from a day-block wild bootstrap, family-wise false-alarm rate 1%).</p>";
    if (alarms == 0) {
        o << "<p>No span shows a step increase.</p>";
    } else {
        o << "<div class=\"scroll\"><table><thead><tr><th>Meter</th><th>From day</th><th>R before</th><th>R after</th><th>Statistic</th>"
             "</tr></thead><tbody>";
        for (const auto& e : in.watch->edges)
            if (e.alarm)
                o << "<tr><td class=\"alarm\">" << html_escape(m.names[static_cast<std::size_t>(e.node)]) << "</td><td class=\"n\">"
                  << e.day << "</td><td class=\"n\">" << fmt(e.r_before, 4) << " Ω</td><td class=\"n\">" << fmt(e.r_after, 4)
                  << " Ω</td><td class=\"n\">" << fmt(e.stat, 1) << "</td></tr>";
        o << "</tbody></table></div><p>Send a crew to check these services' neutral connections.</p>";
    }
    o << "</section>";

    o << "<footer>Voltfair · Art Deco report · no scripts, nothing loaded from the network · Anton and Montserrat fonts under the SIL "
         "Open Font License · this is decision support, not a substitute for a network engineer</footer>";
    o << "</main></body></html>\n";
    return o.str();
}

}  // namespace vf
