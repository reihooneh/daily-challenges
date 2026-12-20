package throngcast;

import java.util.Arrays;

/**
 * Dense tableau primal simplex for max cᵀx subject to Ax ≤ b, x ≥ 0 with b ≥ 0, so the slack basis is
 * feasible from the start (Dantzig; Chvátal, "Linear Programming", 1983, ch. 2–3). Pivots by Dantzig's
 * largest-coefficient rule and falls back to Bland's rule after a run of degenerate pivots, which
 * guarantees termination.
 */
final class Simplex {
    enum Status { OPTIMAL, UNBOUNDED }

    record Result(Status status, double[] x, double value, int pivots) { }

    private Simplex() { }

    static Result maximise(double[] c, double[][] a, double[] b) {
        int m = a.length, n = c.length;
        for (int i = 0; i < m; i++) {
            if (a[i].length != n) throw new IllegalArgumentException("row " + i + " has the wrong length");
            if (!(b[i] >= 0) || !Double.isFinite(b[i])) throw new IllegalArgumentException("right-hand sides must be finite and >= 0");
        }
        int w = n + m + 1;
        double[][] t = new double[m + 1][w];
        int[] basis = new int[m];
        for (int i = 0; i < m; i++) {
            System.arraycopy(a[i], 0, t[i], 0, n);
            t[i][n + i] = 1;
            t[i][w - 1] = b[i];
            basis[i] = n + i;
        }
        for (int j = 0; j < n; j++) t[m][j] = -c[j];
        int pivots = 0, degenerate = 0;
        final double eps = 1e-10;
        while (true) {
            boolean bland = degenerate > 50;
            int enter = -1;
            double best = -eps;
            for (int j = 0; j < w - 1; j++) {
                if (t[m][j] < -eps) {
                    if (bland) { enter = j; break; }
                    if (t[m][j] < best) { best = t[m][j]; enter = j; }
                }
            }
            if (enter < 0) break;
            int leave = -1;
            double ratio = Double.POSITIVE_INFINITY;
            for (int i = 0; i < m; i++) {
                if (t[i][enter] > eps) {
                    double r = t[i][w - 1] / t[i][enter];
                    if (r < ratio - 1e-12 || (Math.abs(r - ratio) <= 1e-12 && leave >= 0 && basis[i] < basis[leave])) { ratio = r; leave = i; }
                }
            }
            if (leave < 0) return new Result(Status.UNBOUNDED, null, Double.POSITIVE_INFINITY, pivots);
            degenerate = ratio < 1e-12 ? degenerate + 1 : 0;
            pivot(t, leave, enter);
            basis[leave] = enter;
            if (++pivots > 100_000) throw new IllegalStateException("simplex did not converge");
        }
        double[] x = new double[n];
        for (int i = 0; i < m; i++) if (basis[i] < n) x[basis[i]] = Math.max(0, t[i][w - 1]);
        double val = 0;
        for (int j = 0; j < n; j++) val += c[j] * x[j];
        return new Result(Status.OPTIMAL, x, val, pivots);
    }

    private static void pivot(double[][] t, int r, int c) {
        double p = t[r][c];
        double[] row = t[r];
        for (int j = 0; j < row.length; j++) row[j] /= p;
        row[c] = 1;
        for (int i = 0; i < t.length; i++) {
            if (i == r) continue;
            double f = t[i][c];
            if (f == 0) continue;
            double[] ti = t[i];
            for (int j = 0; j < ti.length; j++) ti[j] -= f * row[j];
            ti[c] = 0;
        }
    }

    /**
     * Brute force for tests: enumerates every basic solution (every choice of n tight constraints among the m
     * rows and n bounds), keeps the feasible ones and returns the best value. Exponential; tiny problems only.
     */
    static double bruteForce(double[] c, double[][] a, double[] b) {
        int m = a.length, n = c.length, tot = m + n;
        double best = Double.NEGATIVE_INFINITY;
        int[] pick = new int[n];
        for (int i = 0; i < n; i++) pick[i] = i;
        while (true) {
            double[][] mat = new double[n][n];
            double[] rhs = new double[n];
            for (int k = 0; k < n; k++) {
                int r = pick[k];
                if (r < m) { mat[k] = a[r].clone(); rhs[k] = b[r]; }
                else { mat[k] = new double[n]; mat[k][r - m] = 1; rhs[k] = 0; }
            }
            double[] x = Linalg.solve(mat, rhs);
            if (x != null) {
                boolean ok = true;
                for (int j = 0; j < n && ok; j++) ok = x[j] >= -1e-9;
                for (int i = 0; i < m && ok; i++) {
                    double s = 0;
                    for (int j = 0; j < n; j++) s += a[i][j] * x[j];
                    ok = s <= b[i] + 1e-9;
                }
                if (ok) {
                    double v = 0;
                    for (int j = 0; j < n; j++) v += c[j] * x[j];
                    best = Math.max(best, v);
                }
            }
            int k = n - 1;
            while (k >= 0 && pick[k] == tot - n + k) k--;
            if (k < 0) break;
            pick[k]++;
            for (int j = k + 1; j < n; j++) pick[j] = pick[j - 1] + 1;
        }
        return best;
    }

    static String describe(Result r) {
        return r.status() + " value=" + r.value() + " x=" + Arrays.toString(r.x());
    }
}
