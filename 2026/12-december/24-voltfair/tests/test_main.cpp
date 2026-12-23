// test_main.cpp - Voltfair's test suite: closed forms, brute force,
// exact identities, property checks and fuzzing. No framework needed.
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <functional>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#include "data.hpp"
#include "envelope.hpp"
#include "feeder.hpp"
#include "learn.hpp"
#include "report.hpp"
#include "simulate.hpp"
#include "util.hpp"
#include "watch.hpp"

using namespace vf;

namespace {

int g_fail = 0, g_pass = 0;

void check(bool ok, const std::string& what) {
    if (ok) ++g_pass;
    else { ++g_fail; std::cerr << "  FAIL: " << what << "\n"; }
}

void near(double a, double b, double tol, const std::string& what) {
    bool ok = std::fabs(a - b) <= tol;
    if (!ok) std::cerr << "    got " << a << " expected " << b << " (tol " << tol << ")\n";
    check(ok, what);
}

template <class F>
void throws(F f, const std::string& what) {
    try { f(); check(false, what + " (no error)"); }
    catch (const Error&) { check(true, what); }
    catch (const std::exception& e) { check(false, what + " (wrong exception: " + e.what() + ")"); }
}

void run(const std::string& name, const std::function<void()>& f) {
    int before = g_fail;
    try { f(); }
    catch (const std::exception& e) { ++g_fail; std::cerr << "  FAIL: " << name << " threw " << e.what() << "\n"; }
    std::cout << (g_fail == before ? "ok   " : "FAIL ") << name << "\n";
}

std::string tmpdir() {
    static std::string d;
    if (d.empty()) {
        char buf[] = "/tmp/voltfair-test-XXXXXX";
        char* r = mkdtemp(buf);
        if (!r) throw std::runtime_error("mkdtemp failed");
        d = r;
    }
    return d;
}

Feeder chain_feeder(int n, double r, double x) {
    Feeder f;
    f.names.push_back("TX");
    f.parent.push_back(-1);
    f.r.push_back(0); f.x.push_back(0);
    for (int i = 1; i <= n; ++i) {
        f.names.push_back("M" + std::to_string(i));
        f.parent.push_back(i - 1);
        f.r.push_back(r); f.x.push_back(x);
    }
    f.var_r.assign(f.names.size(), 0); f.var_x.assign(f.names.size(), 0); f.cov_rx.assign(f.names.size(), 0);
    return f;
}

// All rooted labelled trees on nodes 0..n-1 with root 0, from Pruefer codes.
std::vector<std::vector<int>> all_trees(int n) {
    std::vector<std::vector<int>> out;
    const int len = n - 2;
    std::vector<int> code(static_cast<std::size_t>(std::max(len, 0)), 0);
    for (;;) {
        std::vector<int> deg(static_cast<std::size_t>(n), 1);
        for (int c : code) ++deg[static_cast<std::size_t>(c)];
        std::vector<std::pair<int, int>> edges;
        std::vector<int> dg = deg;
        for (int c : code) {
            int leaf = 0;
            while (dg[static_cast<std::size_t>(leaf)] != 1) ++leaf;
            edges.push_back({leaf, c});
            --dg[static_cast<std::size_t>(leaf)];
            --dg[static_cast<std::size_t>(c)];
        }
        int a = -1, b = -1;
        for (int i = 0; i < n; ++i)
            if (dg[static_cast<std::size_t>(i)] == 1) (a < 0 ? a : b) = i;
        edges.push_back({a, b});
        // Orient from root 0.
        std::vector<std::vector<int>> adj(static_cast<std::size_t>(n));
        for (auto [u, v] : edges) { adj[static_cast<std::size_t>(u)].push_back(v); adj[static_cast<std::size_t>(v)].push_back(u); }
        std::vector<int> par(static_cast<std::size_t>(n), -2), q{0};
        par[0] = -1;
        for (std::size_t k = 0; k < q.size(); ++k)
            for (int w : adj[static_cast<std::size_t>(q[k])])
                if (par[static_cast<std::size_t>(w)] == -2) { par[static_cast<std::size_t>(w)] = q[k]; q.push_back(w); }
        out.push_back(par);
        int k = len - 1;
        while (k >= 0 && code[static_cast<std::size_t>(k)] == n - 1) code[static_cast<std::size_t>(k--)] = 0;
        if (k < 0) break;
        ++code[static_cast<std::size_t>(k)];
    }
    return out;
}

}  // namespace

int main() {
    std::cout << "Voltfair tests\n";

    run("SHA-256 and base64 match the FIPS 180-4 / RFC 4648 vectors", [] {
        check(hex(sha256_raw("abc")) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256(abc)");
        check(hex(sha256_raw("")) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "sha256(empty)");
        check(hex(sha256_raw("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")) ==
                  "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
              "sha256 two blocks");
        check(base64("foobar") == "Zm9vYmFy" && base64("fooba") == "Zm9vYmE=" && base64("foob") == "Zm9vYg==", "base64");
    });

    run("normal quantile and Wilson interval", [] {
        near(normal_quantile(0.975), 1.959963984540054, 1e-12, "z 0.975");
        near(normal_quantile(1e-10), -6.361340902404056, 1e-9, "far tail");
        for (double p : {0.001, 0.2, 0.5, 0.77, 0.9999}) near(normal_cdf(normal_quantile(p)), p, 1e-12, "cdf(quantile)");
        double lo, hi;
        wilson(5, 100, 1.96, lo, hi);
        near(lo, 0.02154, 1e-4, "wilson lo");
        near(hi, 0.11175, 1e-4, "wilson hi");
    });

    run("strict number parsing rejects junk", [] {
        for (const char* bad : {"", "nan", "inf", "-inf", "1e999", "1.0x", "0x10", " 1", "1,0", "--1"})
            throws([&] { parse_double(bad, "t"); }, std::string("reject '") + bad + "'");
        near(parse_double("-2.5e-3", "t"), -0.0025, 0, "parse ok");
        throws([] { parse_long("99999999999999999999", "t", 0, 10); }, "overflow");
        throws([] { parse_long("11", "t", 0, 10); }, "out of range");
        check(valid_id("M01") && !valid_id("a b") && !valid_id("../x") && !valid_id(std::string(33, 'a')), "ids");
    });

    run("power flow matches the closed form for one line", [] {
        // Export P through resistance r: V2 = V0 + r P / V2  =>  V2 = (V0 + sqrt(V0^2 + 4 r P)) / 2.
        Feeder f = chain_feeder(1, 0.05, 0.0);
        for (double P : {0.0, 2.0, 7.5, -6.0}) {
            PowerFlow pf = power_flow(f, 240.0, {0.0, P}, {0.0, 0.0});
            double exact = (240.0 + std::sqrt(240.0 * 240.0 + 4 * 0.05 * P * 1000.0)) / 2;
            check(pf.converged, "converged");
            near(pf.vmag[1], exact, 1e-7, "closed form P=" + std::to_string(P));
        }
        // With reactance and vars, check the complex identity V2 = V0 + z conj(S/V2).
        Feeder g = chain_feeder(1, 0.04, 0.02);
        PowerFlow pf = power_flow(g, 240.0, {0.0, 5.0}, {0.0, -2.0});
        // |V2| from the fixed point solved independently by Newton on the quadratic in |V2|^2.
        double r = 0.04, x = 0.02, P = 5000, Q = -2000, V0 = 240;
        double a = r * P + x * Q, b = x * P - r * Q;  // |V2|^4 - (V0^2 + 2a)|V2|^2 + (a^2 + b^2) = 0
        double s = V0 * V0 + 2 * a, v2sq = (s + std::sqrt(s * s - 4 * (a * a + b * b))) / 2;
        near(pf.vmag[1], std::sqrt(v2sq), 1e-7, "complex closed form");
    });

    run("LinDistFlow agrees with the exact power flow to first order", [] {
        Feeder f = chain_feeder(5, 0.02, 0.008);
        std::vector<double> p(6, 0.05), q(6, -0.01);
        p[0] = q[0] = 0;
        PowerFlow pf = power_flow(f, 230.0, p, q);
        auto lin = lin_voltages(f, 230.0, p, q);
        for (int i = 1; i <= 5; ++i) near(pf.vmag[static_cast<std::size_t>(i)] - 230.0, lin[static_cast<std::size_t>(i)] - 230.0, 0.005 * (lin[static_cast<std::size_t>(i)] - 230.0), "small load: rise within 0.5%");
    });

    run("feeder files: parsing, round trip and hostile input", [] {
        Feeder f = parse_feeder("vnom 230\nedge TX A 0.02 0.01 0.001 0.002 0.3\nedge A B 0.03 0.01 0.001 0.001 -0.2\n"
                                "cov B A 1e-7 2e-8 -1e-8 3e-8\n");
        check(f.n() == 3 && f.parent[2] == 1, "parsed tree");
        auto blk = f.cov_block(1, 2);
        near(blk[0], 1e-7, 1e-15, "cov block transposed rr");
        near(blk[1], -1e-8, 1e-15, "cov block transposed rx");
        Feeder g = parse_feeder(feeder_to_text(f, "x"));
        near(g.r[2], f.r[2], 1e-9, "round trip r");
        near(g.var_x[1], f.var_x[1], 1e-12, "round trip var");
        near(g.cross.at({2, 1})[3], 3e-8, 1e-12, "round trip cov");
        throws([] { parse_feeder("edge TX A 0.1 0.1\nedge A TX 0.1 0.1\n"); }, "TX as child");
        throws([] { parse_feeder("edge TX A 0.1 0.1\nedge B C 0.1 0.1\nedge C B 0.1 0.1\n"); }, "loop / undefined parent");
        throws([] { parse_feeder("edge TX A 0.1 0.1\nedge TX A 0.1 0.1\n"); }, "duplicate child");
        throws([] { parse_feeder("edge TX A 99 0.1\n"); }, "absurd impedance");
        throws([] { parse_feeder("rm -rf /\n"); }, "unknown keyword");
        throws([] { parse_feeder(""); }, "empty");
        throws([] { parse_feeder("edge TX A nan 0.1\n"); }, "nan");
        throws([] { parse_feeder("edge TX A 0.1 0.1\ncov A A 1 0 0 1\n"); }, "self cov");
        throws([] { validate_tree({-1, 2, 1}); }, "validate loop");
    });

    run("meter CSV: validation and fuzzing never crash", [] {
        SimOptions so;
        so.customers = 4;
        so.days = 3;
        SimResult s = simulate(so);
        std::string good = meter_csv(s.data);
        MeterData d = parse_meter_csv(good, 48);
        check(d.n() == 5 && d.T() == 144, "parsed");
        near(d.v[2][7], s.data.v[2][7], 1e-9, "values survive the round trip");
        throws([] { parse_meter_csv("a,b,c\n", 48); }, "bad header");
        throws([&] { parse_meter_csv(good + "5,M01,240,0,0\n", 48); }, "duplicate reading");
        throws([] { parse_meter_csv("interval,meter,voltage_v,p_kw,q_kvar\n0,M1,240,0,0\n", 48); }, "no TX");
        throws([&] { parse_meter_csv(good + "999,M01,1e5,0,0\n", 48); }, "voltage out of range");
        throws([&] { parse_meter_csv(good + "999,M01,240,inf,0\n", 48); }, "inf power");
        throws([&] { parse_meter_csv(good + "-1,M01,240,0,0\n", 48); }, "negative interval");
        throws([&] { parse_meter_csv(good + "7,../../etc,240,0,0\n", 48); }, "path-like meter name");
        throws([&] { parse_meter_csv(good + std::string(5000, 'x') + "\n", 48); }, "overlong line");
        throws([&] { parse_meter_csv(std::string("interval,meter,voltage_v,p_kw,q_kvar\n0,TX,240,0,0\0", 50), 48); }, "NUL byte");
        // Missing meter in one interval: that interval is dropped, not invented.
        std::string holey = good;
        auto pos = holey.find("\n10,M02,");
        holey.erase(pos + 1, holey.find('\n', pos + 1) - pos);
        MeterData h = parse_meter_csv(holey, 48);
        check(h.T() == 143 && h.dropped_intervals == 1, "incomplete interval dropped");
        // Random mutations: every outcome is either a parse or a vf::Error.
        Rng rng(5);
        int parsed = 0, rejected = 0;
        const std::string alphabet = "0123456789,.-+eE\nTXM \t\r#nai\x01\xff";
        for (int it = 0; it < 3000; ++it) {
            std::string t = good.substr(0, 4000);
            int muts = 1 + static_cast<int>(rng() % 8);
            for (int k = 0; k < muts; ++k) {
                std::size_t at = rng() % t.size();
                switch (rng() % 3) {
                    case 0: t[at] = alphabet[rng() % alphabet.size()]; break;
                    case 1: t.erase(at, 1 + rng() % 5); break;
                    default: t.insert(at, 1, alphabet[rng() % alphabet.size()]);
                }
                if (t.empty()) t = "x";
            }
            try { parse_meter_csv(t, 48); ++parsed; }
            catch (const Error&) { ++rejected; }
        }
        check(parsed + rejected == 3000, "fuzz: no crashes or foreign exceptions");
    });

    run("files: symlinks, directories and oversize are refused", [] {
        std::string dir = tmpdir(), real = dir + "/real.txt", link = dir + "/link.txt";
        write_file_safe(real, "hello");
        check(read_file_bounded(real) == "hello", "read back");
        if (symlink(real.c_str(), link.c_str()) != 0) throw std::runtime_error("symlink failed");
        throws([&] { read_file_bounded(link); }, "read through symlink");
        throws([&] { write_file_safe(link, "x"); }, "write through symlink");
        throws([&] { read_file_bounded(dir); }, "directory");
        throws([&] { read_file_bounded(real, 3); }, "size cap");
        throws([&] { read_file_bounded(dir + "/missing"); }, "missing file");
    });

    run("NIG evidence equals the product of one-step-ahead predictives", [] {
        // Exact identity: log p(y_1..n) = sum_k log p(y_k | y_<k), each a Student-t.
        Rng rng(3);
        std::normal_distribution<double> N(0, 1);
        NIGPrior pr;
        Stats3 all;
        double chain = 0;
        for (int k = 0; k < 40; ++k) {
            double f[3] = {1.0, 20 * N(rng), 10 * N(rng)};
            double y = 0.3 + 0.02 * f[1] + 0.01 * f[2] + 0.15 * N(rng);
            // predictive from the current posterior (with no data, the prior)
            EdgeFit post = nig_posterior(all, pr);
            double an = pr.a0 + 0.5 * all.n;
            double bn = post.sigma * post.sigma * (an - 1.0);
            // cov = bn/(an-1) Vn  =>  Vn = cov * (an-1)/bn
            double mu = 0, q = 0;
            for (int i = 0; i < 3; ++i) {
                mu += f[i] * post.mean[static_cast<std::size_t>(i)];
                for (int j = 0; j < 3; ++j) q += f[i] * post.cov[static_cast<std::size_t>(i)][static_cast<std::size_t>(j)] * f[j];
            }
            double scale2 = bn / an * (1.0 + q * (an - 1.0) / bn), nu = 2 * an, z = (y - mu) * (y - mu) / scale2;
            chain += std::lgamma((nu + 1) / 2) - std::lgamma(nu / 2) - 0.5 * std::log(nu * 3.14159265358979323846 * scale2) -
                     (nu + 1) / 2 * std::log1p(z / nu);
            all.add(f, y);
        }
        near(nig_posterior(all, pr).log_evidence, chain, 1e-8, "chain rule");
    });

    run("incremental tree score equals a full rescore (random moves)", [] {
        SimOptions so;
        so.customers = 9;
        so.days = 4;
        so.seed = 11;
        SimResult s = simulate(so);
        TreeScorer sc(s.data, s.truth.parent, NIGPrior{});
        Rng rng(2);
        for (int it = 0; it < 60; ++it) {
            int u = 1 + static_cast<int>(rng() % 9), w = static_cast<int>(rng() % 10);
            if (w == u || in_subtree(sc.parent(), w, u)) continue;
            double dl = sc.delta_move(u, w);
            std::vector<int> np = sc.parent();
            np[static_cast<std::size_t>(u)] = w;
            near(dl, score_tree(s.data, np, NIGPrior{}) - sc.total(), 1e-6, "delta move");
            if (rng() % 2) sc.apply_move(u, w);
        }
    });

    run("joint model: Gram-matrix evidence equals a brute-force dense build", [] {
        SimOptions so;
        so.customers = 4;
        so.days = 2;
        so.seed = 21;
        SimResult s = simulate(so);
        const auto& d = s.data;
        std::vector<int> par = {-1, 0, 1, 1, 2};
        std::vector<Step> steps = {{3, 1}};
        JointPrior pr;
        JointFit jf = joint_fit(d, par, pr, true, steps);
        // Dense: rows = (t, node), columns = 4 offsets, 4 r, 4 x, 1 step.
        const int n = 5, m = 4, D = 3 * m + 1;
        std::vector<double> XtX(D * D, 0.0), Xty(D, 0.0);
        double yy = 0;
        for (int t = 0; t < d.T(); ++t) {
            auto ti = static_cast<std::size_t>(t);
            std::vector<std::vector<double>> X(n, std::vector<double>(D, 0.0));
            std::vector<double> y(n);
            std::vector<double> I(n), J(n);
            for (int i = 0; i < n; ++i) {
                I[static_cast<std::size_t>(i)] = d.p[static_cast<std::size_t>(i)][ti] * 1000 / d.v[static_cast<std::size_t>(i)][ti];
                J[static_cast<std::size_t>(i)] = d.q[static_cast<std::size_t>(i)][ti] * 1000 / d.v[static_cast<std::size_t>(i)][ti];
            }
            for (int i = 0; i < n; ++i) {
                y[static_cast<std::size_t>(i)] = d.v[static_cast<std::size_t>(i)][ti];
                if (i > 0) X[static_cast<std::size_t>(i)][static_cast<std::size_t>(i - 1)] = 1;
                for (int e = i; e != 0; e = par[static_cast<std::size_t>(e)]) {
                    double a = 0, b = 0;
                    for (int k = 1; k < n; ++k)
                        if (in_subtree(par, k, e)) { a += I[static_cast<std::size_t>(k)]; b += J[static_cast<std::size_t>(k)]; }
                    X[static_cast<std::size_t>(i)][static_cast<std::size_t>(m + e - 1)] = a;
                    X[static_cast<std::size_t>(i)][static_cast<std::size_t>(2 * m + e - 1)] = b;
                    if (e == 3 && d.day_of(t) >= 1) X[static_cast<std::size_t>(i)][static_cast<std::size_t>(3 * m)] = a;
                }
            }
            // Project out the common transformer voltage: C = I - 11'/n.
            for (int c = 0; c < D; ++c) {
                double mcol = 0;
                for (int i = 0; i < n; ++i) mcol += X[static_cast<std::size_t>(i)][static_cast<std::size_t>(c)];
                for (int i = 0; i < n; ++i) X[static_cast<std::size_t>(i)][static_cast<std::size_t>(c)] -= mcol / n;
            }
            double ym = 0;
            for (double v : y) ym += v;
            for (double& v : y) v -= ym / n;
            for (int i = 0; i < n; ++i) {
                for (int a = 0; a < D; ++a) {
                    Xty[static_cast<std::size_t>(a)] += X[static_cast<std::size_t>(i)][static_cast<std::size_t>(a)] * y[static_cast<std::size_t>(i)];
                    for (int b = 0; b < D; ++b)
                        XtX[static_cast<std::size_t>(a * D + b)] += X[static_cast<std::size_t>(i)][static_cast<std::size_t>(a)] * X[static_cast<std::size_t>(i)][static_cast<std::size_t>(b)];
                }
                yy += y[static_cast<std::size_t>(i)] * y[static_cast<std::size_t>(i)];
            }
        }
        // Posterior and evidence by Gaussian elimination (independent code path).
        std::vector<double> v0(D), m0(D);
        for (int i = 0; i < D; ++i) {
            v0[static_cast<std::size_t>(i)] = i < m ? pr.offset_v : pr.rx_v;
            m0[static_cast<std::size_t>(i)] = i < m ? 0 : (i < 2 * m ? pr.m_r : (i < 3 * m ? pr.m_x : 0));
        }
        std::vector<double> A = XtX, b(D);
        for (int i = 0; i < D; ++i) {
            A[static_cast<std::size_t>(i * D + i)] += 1 / v0[static_cast<std::size_t>(i)];
            b[static_cast<std::size_t>(i)] = Xty[static_cast<std::size_t>(i)] + m0[static_cast<std::size_t>(i)] / v0[static_cast<std::size_t>(i)];
        }
        std::vector<double> M = A, x = b;
        double logdet = 0;
        for (int c = 0; c < D; ++c) {
            int pv = c;
            for (int r = c + 1; r < D; ++r)
                if (std::fabs(M[static_cast<std::size_t>(r * D + c)]) > std::fabs(M[static_cast<std::size_t>(pv * D + c)])) pv = r;
            for (int k = 0; k < D; ++k) std::swap(M[static_cast<std::size_t>(c * D + k)], M[static_cast<std::size_t>(pv * D + k)]);
            std::swap(x[static_cast<std::size_t>(c)], x[static_cast<std::size_t>(pv)]);
            logdet += std::log(std::fabs(M[static_cast<std::size_t>(c * D + c)]));
            for (int r = c + 1; r < D; ++r) {
                double fct = M[static_cast<std::size_t>(r * D + c)] / M[static_cast<std::size_t>(c * D + c)];
                for (int k = c; k < D; ++k) M[static_cast<std::size_t>(r * D + k)] -= fct * M[static_cast<std::size_t>(c * D + k)];
                x[static_cast<std::size_t>(r)] -= fct * x[static_cast<std::size_t>(c)];
            }
        }
        for (int i = D - 1; i >= 0; --i) {
            double sm = x[static_cast<std::size_t>(i)];
            for (int k = i + 1; k < D; ++k) sm -= M[static_cast<std::size_t>(i * D + k)] * x[static_cast<std::size_t>(k)];
            x[static_cast<std::size_t>(i)] = sm / M[static_cast<std::size_t>(i * D + i)];
        }
        for (int i = 0; i < D; ++i) near(jf.mean[static_cast<std::size_t>(i)], x[static_cast<std::size_t>(i)], 1e-6 * (1 + std::fabs(x[static_cast<std::size_t>(i)])), "posterior mean " + std::to_string(i));
        double rss = yy, pen = 0, ld0 = 0;
        for (int i = 0; i < D; ++i) {
            rss -= 2 * x[static_cast<std::size_t>(i)] * Xty[static_cast<std::size_t>(i)];
            for (int j = 0; j < D; ++j) rss += x[static_cast<std::size_t>(i)] * XtX[static_cast<std::size_t>(i * D + j)] * x[static_cast<std::size_t>(j)];
            pen += std::pow(x[static_cast<std::size_t>(i)] - m0[static_cast<std::size_t>(i)], 2) / v0[static_cast<std::size_t>(i)];
            ld0 += std::log(v0[static_cast<std::size_t>(i)]);
        }
        double N = static_cast<double>(d.T()) * m, an = pr.a0 + N / 2, bn = pr.b0 + (rss + pen) / 2;
        double ev = -N / 2 * std::log(2 * 3.14159265358979323846) - 0.5 * logdet - 0.5 * ld0 + pr.a0 * std::log(pr.b0) - an * std::log(bn) +
                    std::lgamma(an) - std::lgamma(pr.a0);
        near(jf.log_evidence, ev, 1e-6 * std::fabs(ev), "log evidence");
    });

    run("tree search finds the exhaustive optimum (all 1296 trees on 6 nodes)", [] {
        auto trees = all_trees(6);
        check(trees.size() == 1296, "Cayley: 6^4 trees");
        int agree = 0, truth_best = 0;
        for (unsigned long long seed : {41ULL, 42ULL, 43ULL}) {
            SimOptions so;
            so.customers = 5;
            so.days = 10;
            so.seed = seed;
            SimResult s = simulate(so);
            double best = -1e300;
            std::vector<int> arg;
            for (const auto& t : trees) {
                double sc = joint_fit(s.data, t, JointPrior{}, false).log_evidence;
                if (sc > best) { best = sc; arg = t; }
            }
            LearnResult L = learn_feeder(s.data, 230, LearnOptions{});
            agree += L.parent == arg;
            truth_best += arg == s.truth.parent;
        }
        check(agree == 3, "search = brute-force argmax on all seeds");
        std::cout << "     (the true tree was the exhaustive maximiser on " << truth_best << " of 3 short data sets)\n";
    });

    run("equal policy is max-min fair: brute-force grid agrees", [] {
        // Two branches off TX: customers 1-2 on a long branch, 3 alone.
        Feeder f = parse_feeder("edge TX A 0.03 0.01\nedge A B 0.03 0.01\nedge TX C 0.01 0.005\n");
        V0Dist v0{246, 0.5};
        EnvOptions eo;
        eo.policy = Policy::Equal;
        eo.corrections = 0;
        eo.calibrate = false;
        eo.cap_kw = 8;
        Envelope E = compute_envelope(f, v0, eo);
        // Linear model margin check on a fine grid: the max-min allocation's
        // minimum equals the best achievable minimum.
        double z = E.z, best_min = 0;
        auto ok = [&](double a, double b, double c) {
            auto lin = lin_voltages(f, v0.mean, {0, a, b, c}, {0, 0, 0, 0});
            for (int j = 1; j < 4; ++j)
                if (lin[static_cast<std::size_t>(j)] + z * v0.sd > eo.vmax + 1e-9) return false;
            return true;
        };
        for (double a = 0; a <= 8; a += 0.02)
            for (double b = 0; b <= 8; b += 0.02) {
                double mn = std::min(a, b);
                if (mn <= best_min || !ok(a, b, mn)) continue;
                best_min = mn;
            }
        near(E.min_kw, best_min, 0.021, "max-min level");
        // Lexicographic: C is on its own branch, so it keeps rising to the cap.
        near(E.limit_kw[3], 8.0, 1e-6, "independent branch reaches the cap");
        check(ok(E.limit_kw[1], E.limit_kw[2], E.limit_kw[3]), "allocation feasible");
    });

    run("proportional policy maximises sum log E: grid search agrees", [] {
        Feeder f = parse_feeder("edge TX A 0.02 0.01\nedge A B 0.04 0.01\n");
        f.var_r = {0, 1e-6, 4e-6};
        f.var_x = {0, 1e-7, 1e-7};
        f.cov_rx = {0, 0, 0};
        V0Dist v0{246, 0.8};
        EnvOptions eo;
        eo.corrections = 0;
        eo.calibrate = false;
        eo.cap_kw = 30;
        Envelope E = compute_envelope(f, v0, eo);
        double z = E.z, best = -1e300, ba = 0, bb = 0;
        const double k = 1000.0 / 230.0;
        auto g = [&](double a, double b) {
            // node B: path A,B. node A: path A.
            double A1 = a + b, A2 = b;
            double mB = v0.mean + k * (0.02 * A1 + 0.04 * A2), vB = 0.64 + k * k * (1e-6 * A1 * A1 + 4e-6 * A2 * A2);
            double mA = v0.mean + k * 0.02 * A1, vA = 0.64 + k * k * 1e-6 * A1 * A1;
            return std::max(mB + z * std::sqrt(vB), mA + z * std::sqrt(vA)) - eo.vmax;
        };
        for (double a = 0.01; a < 30; a += 0.01)
            for (double b = 0.01; b < 30; b += 0.01) {
                if (g(a, b) > 0) continue;
                double o = std::log(a) + std::log(b);
                if (o > best) { best = o; ba = a; bb = b; }
            }
        near(E.limit_kw[1], ba, 0.03, "A");
        near(E.limit_kw[2], bb, 0.03, "B");
        check(g(E.limit_kw[1], E.limit_kw[2]) <= 1e-6, "feasible");
        check(E.limit_kw[1] > E.limit_kw[2], "nearer customer gets more");
    });

    run("chance constraint holds at the limits; MC agrees in the Gaussian case", [] {
        SimOptions so;
        so.customers = 12;
        so.seed = 8;
        SimResult s = simulate(so);
        LearnResult L = learn_feeder(s.data, 230, LearnOptions{});
        SlotStats st = tx_voltage_at_slot(s.data, 24);
        V0Dist v0 = predictive_v0(st.mean, st.sd, st.count, 0.3);
        EnvOptions eo;
        Envelope E = compute_envelope(L.model, v0, eo);
        for (int j = 1; j < L.model.n(); ++j)
            check(E.mean_v[static_cast<std::size_t>(j)] + E.z * E.sd_v[static_cast<std::size_t>(j)] <= eo.vmax + 1e-3, "per-meter constraint");
        check(E.calibrated && E.z < E.z_bonferroni, "joint calibration tightened Bonferroni");
        Rng rng(123);
        ViolationEstimate ve = violation_probability(L.model, v0, E.limit_kw, 1.0, eo.vmax, 4000, rng);
        check(ve.lo <= eo.eps + 0.01, "Monte Carlo joint chance within target");
        // Deterministic case: no uncertainty at all gives 0 or 1.
        Feeder c = chain_feeder(2, 0.03, 0.0);
        Rng r2(1);
        check(violation_probability(c, {240, 0}, {0, 1, 1}, 1.0, 253, 50, r2).p == 0.0, "certain safe");
        check(violation_probability(c, {252.9, 0}, {0, 10, 10}, 1.0, 253, 50, r2).p == 1.0, "certain unsafe");
    });

    run("no headroom gives zero limits, never negative", [] {
        Feeder f = chain_feeder(3, 0.02, 0.01);
        EnvOptions eo;
        Envelope E = compute_envelope(f, {253.5, 0.5}, eo);
        check(E.no_headroom && E.total_kw == 0, "zero");
        throws([&] { compute_envelope(f, {240, 1}, EnvOptions{Policy::Equal, 0.9}); }, "eps out of range");
    });

    run("watch finds a resistance step and stays quiet without one", [] {
        SimOptions so;
        so.customers = 10;
        so.seed = 31;
        so.fault_meter = "M04";
        so.fault_ohm = 0.12;
        so.fault_day = 15;
        SimResult s = simulate(so);
        WatchResult w = watch_neutrals(s.data, s.truth, WatchOptions{});
        int alarms = 0;
        for (const auto& e : w.edges) alarms += e.alarm;
        const auto& e4 = w.edges[4];
        check(e4.alarm && alarms == 1, "only the faulty span alarms");
        check(std::abs(e4.day - 15) <= 1, "dated");
        near(e4.r_after - e4.r_before, 0.12, 0.01, "step size");
        so.fault_meter.clear();
        SimResult c = simulate(so);
        WatchResult wc = watch_neutrals(c.data, c.truth, WatchOptions{});
        int quiet = 0;
        for (const auto& e : wc.edges) quiet += e.alarm;
        check(quiet == 0, "no false alarm");
        // learn_and_watch builds the step into the model: R now ~ R before + 0.12
        LearnWatch lw = learn_and_watch(s.data, 230, LearnOptions{}, WatchOptions{});
        int k = lw.learned.model.index_of("M04");
        near(lw.learned.model.r[static_cast<std::size_t>(k)], s.truth.r[4] + 0.12, 0.01, "current resistance");
    });

    run("HTML report: CSP hash, no scripts, escaped title", [] {
        SimOptions so;
        so.customers = 6;
        so.days = 6;
        SimResult s = simulate(so);
        LearnWatch lw = learn_and_watch(s.data, 230, LearnOptions{}, WatchOptions{});
        MeterData da = align_to(s.data, lw.learned.model);
        SlotStats st = tx_voltage_at_slot(da, 24);
        V0Dist v0 = predictive_v0(st.mean, st.sd, st.count, 0.3);
        EnvOptions eo;
        Envelope fair = compute_envelope(lw.learned.model, v0, eo);
        Envelope plug = fair;
        ReportInput in;
        in.title = "<script>alert(1)</script>";
        in.data = &da;
        in.learned = &lw.learned;
        in.fair = &fair;
        in.plugin = &plug;
        in.watch = &lw.watch;
        in.env = eo;
        in.v0 = st;
        std::string h = html_report(in);
        check(h.find("<script") == std::string::npos, "no script tag");
        check(h.find("&lt;script&gt;") != std::string::npos, "title escaped");
        auto a = h.find("<style>") + 7, b = h.find("</style>");
        check(h.find(csp_hash(h.substr(a, b - a))) != std::string::npos, "CSP pins the style hash");
        check(h.find("default-src 'none'") != std::string::npos, "default-src none");
        check(h.find("http://") == std::string::npos && h.find("https://") == std::string::npos, "nothing external");
    });

    std::cout << "\n" << g_pass << " checks passed, " << g_fail << " failed\n";
    return g_fail == 0 ? 0 : 1;
}
