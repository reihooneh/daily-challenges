// Small dense linear algebra: just what the filters and fits need.
// Matrices are row-major and tiny (at most ~12 x 12), so clarity wins over speed.
#pragma once

#include <cmath>
#include <cstddef>
#include <stdexcept>
#include <vector>

namespace wc {

using Vec = std::vector<double>;

struct Mat {
    std::size_t rows = 0, cols = 0;
    std::vector<double> a;

    Mat() = default;
    Mat(std::size_t r, std::size_t c, double v = 0.0) : rows(r), cols(c), a(r * c, v) {}

    double& operator()(std::size_t i, std::size_t j) { return a[i * cols + j]; }
    double operator()(std::size_t i, std::size_t j) const { return a[i * cols + j]; }

    static Mat identity(std::size_t n) {
        Mat m(n, n);
        for (std::size_t i = 0; i < n; ++i) m(i, i) = 1.0;
        return m;
    }
    static Mat diag(const Vec& d) {
        Mat m(d.size(), d.size());
        for (std::size_t i = 0; i < d.size(); ++i) m(i, i) = d[i];
        return m;
    }
};

inline Mat operator*(const Mat& x, const Mat& y) {
    if (x.cols != y.rows) throw std::invalid_argument("matmul: shape mismatch");
    Mat r(x.rows, y.cols);
    for (std::size_t i = 0; i < x.rows; ++i)
        for (std::size_t k = 0; k < x.cols; ++k) {
            const double v = x(i, k);
            if (v == 0.0) continue;
            for (std::size_t j = 0; j < y.cols; ++j) r(i, j) += v * y(k, j);
        }
    return r;
}

inline Vec operator*(const Mat& x, const Vec& v) {
    if (x.cols != v.size()) throw std::invalid_argument("matvec: shape mismatch");
    Vec r(x.rows, 0.0);
    for (std::size_t i = 0; i < x.rows; ++i)
        for (std::size_t j = 0; j < x.cols; ++j) r[i] += x(i, j) * v[j];
    return r;
}

inline Mat operator+(Mat x, const Mat& y) {
    for (std::size_t i = 0; i < x.a.size(); ++i) x.a[i] += y.a[i];
    return x;
}
inline Mat operator-(Mat x, const Mat& y) {
    for (std::size_t i = 0; i < x.a.size(); ++i) x.a[i] -= y.a[i];
    return x;
}

inline Mat transpose(const Mat& x) {
    Mat r(x.cols, x.rows);
    for (std::size_t i = 0; i < x.rows; ++i)
        for (std::size_t j = 0; j < x.cols; ++j) r(j, i) = x(i, j);
    return r;
}

inline void symmetrize(Mat& m) {
    for (std::size_t i = 0; i < m.rows; ++i)
        for (std::size_t j = i + 1; j < m.cols; ++j) {
            const double s = 0.5 * (m(i, j) + m(j, i));
            m(i, j) = s;
            m(j, i) = s;
        }
}

// Lower Cholesky factor L with L L^T = m. If m is not numerically positive
// definite, a growing diagonal jitter is added (and reported through `jitter`).
inline Mat cholesky(const Mat& m, double* jitter = nullptr) {
    const std::size_t n = m.rows;
    double add = 0.0;
    double scale = 0.0;
    for (std::size_t i = 0; i < n; ++i) scale = std::max(scale, std::fabs(m(i, i)));
    if (scale == 0.0) scale = 1.0;
    for (int attempt = 0; attempt < 12; ++attempt) {
        Mat L(n, n);
        bool ok = true;
        for (std::size_t j = 0; j < n && ok; ++j) {
            double d = m(j, j) + add;
            for (std::size_t k = 0; k < j; ++k) d -= L(j, k) * L(j, k);
            if (!(d > 0.0) || !std::isfinite(d)) { ok = false; break; }
            L(j, j) = std::sqrt(d);
            for (std::size_t i = j + 1; i < n; ++i) {
                double s = m(i, j);
                for (std::size_t k = 0; k < j; ++k) s -= L(i, k) * L(j, k);
                L(i, j) = s / L(j, j);
            }
        }
        if (ok) {
            if (jitter) *jitter = add;
            return L;
        }
        add = (add == 0.0) ? 1e-12 * scale : add * 10.0;
    }
    throw std::runtime_error("cholesky: matrix is not positive definite");
}

// Solve (L L^T) x = b given the Cholesky factor.
inline Vec chol_solve(const Mat& L, const Vec& b) {
    const std::size_t n = L.rows;
    Vec y(b);
    for (std::size_t i = 0; i < n; ++i) {
        for (std::size_t k = 0; k < i; ++k) y[i] -= L(i, k) * y[k];
        y[i] /= L(i, i);
    }
    for (std::size_t ii = n; ii-- > 0;) {
        for (std::size_t k = ii + 1; k < n; ++k) y[ii] -= L(k, ii) * y[k];
        y[ii] /= L(ii, ii);
    }
    return y;
}

// Inverse of a symmetric positive definite matrix.
inline Mat spd_inverse(const Mat& m) {
    const Mat L = cholesky(m);
    const std::size_t n = m.rows;
    Mat inv(n, n);
    for (std::size_t j = 0; j < n; ++j) {
        Vec e(n, 0.0);
        e[j] = 1.0;
        const Vec col = chol_solve(L, e);
        for (std::size_t i = 0; i < n; ++i) inv(i, j) = col[i];
    }
    symmetrize(inv);
    return inv;
}

}  // namespace wc
