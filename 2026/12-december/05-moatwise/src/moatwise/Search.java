package moatwise;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/**
 * Finds the critical slip circle: the one with the lowest factor of safety. A grid over the entry
 * point, exit point and centre height finds the right valley; Nelder-Mead (Nelder and Mead 1965)
 * then polishes the best few. The tests compare it with a dense brute-force grid.
 */
public final class Search {
    public record Options(int points, int heights, int starts, double maxT) {
        public static final Options FAST = new Options(14, 8, 3, 3.0);
        public static final Options NORMAL = new Options(24, 12, 4, 3.0);
        public static final Options BRUTE = new Options(90, 40, 0, 3.0);
    }

    public record Result(Slope.Circle circle, double fs, int evaluations) {}

    private Search() {}

    public static Result critical(Ground g, Slope.Method method, double minThickness, Options o,
                                  Slope.Circle hint) {
        if (hint != null) {
            // Warm start: the critical circle moves little between checkpoints, so a coarser grid
            // (still covering the whole section, to catch a new mechanism) plus a polish from the
            // previous circle does the job.
            o = new Options(Math.max(6, o.points() / 2), Math.max(4, o.heights() / 2), o.starts(), o.maxT());
        }
        double lo = g.xmin();
        double hi = g.xmax();
        double span = hi - lo;
        record Cand(double xa, double xb, double t, double fs) {}
        List<Cand> cands = new ArrayList<>();
        int evals = 0;
        for (int a = 0; a <= o.points(); a++) {
            for (int b = a + 1; b <= o.points(); b++) {
                double xa = lo + span * a / o.points();
                double xb = lo + span * b / o.points();
                for (int k = 0; k < o.heights(); k++) {
                    double t = o.maxT() * Math.pow((double) k / Math.max(1, o.heights() - 1), 2);
                    double fs = Slope.factor(g, Slope.fromChord(g, xa, xb, t), method, minThickness);
                    evals++;
                    if (Double.isFinite(fs)) cands.add(new Cand(xa, xb, t, fs));
                }
            }
        }
        if (hint != null) {
            double t = tOf(g, hint);
            double fs = Slope.factor(g, Slope.fromChord(g, hint.xa(), hint.xb(), t), method, minThickness);
            evals++;
            if (Double.isFinite(fs)) cands.add(new Cand(hint.xa(), hint.xb(), t, fs));
        }
        if (cands.isEmpty()) return new Result(null, Double.POSITIVE_INFINITY, evals);
        cands.sort(Comparator.comparingDouble(Cand::fs));
        Cand best = cands.get(0);
        double bestFs = best.fs();
        double[] bestX = {best.xa(), best.xb(), best.t()};
        double step = span / Math.max(4, o.points());
        int starts = Math.min(o.starts(), cands.size());
        for (int s = 0; s < starts; s++) {
            Cand c = cands.get(s);
            double[] x0 = {c.xa(), c.xb(), c.t()};
            double[] res = new double[3];
            int[] count = {0};
            double f = nelderMead(v -> objective(g, v, method, minThickness, lo, hi, count), x0,
                    new double[]{step, step, 0.15}, 400, res);
            evals += count[0];
            if (f < bestFs) { bestFs = f; bestX = res; }
        }
        Slope.Circle circle = Slope.fromChord(g, bestX[0], bestX[1], bestX[2]);
        return new Result(circle, bestFs, evals);
    }

    /** Recovers the centre-height parameter of a circle built by fromChord. */
    static double tOf(Ground g, Slope.Circle c) {
        double ya = g.surface(c.xa());
        double yb = g.surface(c.xb());
        double len = Math.hypot(c.xb() - c.xa(), yb - ya);
        double mx = (c.xa() + c.xb()) / 2;
        double my = (ya + yb) / 2;
        return Math.max(0, Math.hypot(c.xc() - mx, c.yc() - my) / len);
    }

    private static double objective(Ground g, double[] v, Slope.Method m, double minThick,
                                    double lo, double hi, int[] count) {
        count[0]++;
        if (v[0] < lo || v[1] > hi || v[2] < 0 || v[2] > 6) return 1e9;
        double fs = Slope.factor(g, Slope.fromChord(g, v[0], v[1], v[2]), m, minThick);
        return Double.isFinite(fs) ? fs : 1e9;
    }

    interface Fn { double at(double[] v); }

    /** Nelder-Mead simplex minimisation with the standard coefficients; returns the minimum value. */
    static double nelderMead(Fn f, double[] x0, double[] steps, int maxEval, double[] out) {
        int n = x0.length;
        double[][] p = new double[n + 1][];
        double[] fv = new double[n + 1];
        for (int i = 0; i <= n; i++) {
            p[i] = x0.clone();
            if (i > 0) p[i][i - 1] += steps[i - 1];
            fv[i] = f.at(p[i]);
        }
        int evals = n + 1;
        while (evals < maxEval) {
            Integer[] ord = new Integer[n + 1];
            for (int i = 0; i <= n; i++) ord[i] = i;
            final double[] fvv = fv;
            java.util.Arrays.sort(ord, Comparator.comparingDouble(i -> fvv[i]));
            double[][] ps = new double[n + 1][];
            double[] fs = new double[n + 1];
            for (int i = 0; i <= n; i++) { ps[i] = p[ord[i]]; fs[i] = fv[ord[i]]; }
            p = ps;
            fv = fs;
            if (Math.abs(fv[n] - fv[0]) < 1e-10 * Math.max(1, Math.abs(fv[0]))) {
                double size = 0;
                for (int i = 1; i <= n; i++) for (int d = 0; d < n; d++) size = Math.max(size, Math.abs(p[i][d] - p[0][d]));
                if (size < 1e-6) break;
            }
            double[] cen = new double[n];
            for (int i = 0; i < n; i++) for (int d = 0; d < n; d++) cen[d] += p[i][d] / n;
            double[] xr = lin(cen, p[n], -1.0);
            double fr = f.at(xr);
            evals++;
            if (fr < fv[0]) {
                double[] xe = lin(cen, p[n], -2.0);
                double fe = f.at(xe);
                evals++;
                if (fe < fr) { p[n] = xe; fv[n] = fe; } else { p[n] = xr; fv[n] = fr; }
            } else if (fr < fv[n - 1]) {
                p[n] = xr;
                fv[n] = fr;
            } else {
                boolean outside = fr < fv[n];
                double[] xc = outside ? lin(cen, p[n], -0.5) : lin(cen, p[n], 0.5);
                double fc = f.at(xc);
                evals++;
                if (fc < Math.min(fr, fv[n])) {
                    p[n] = xc;
                    fv[n] = fc;
                } else {
                    for (int i = 1; i <= n; i++) {
                        p[i] = lin(p[0], p[i], 0.5);
                        fv[i] = f.at(p[i]);
                        evals++;
                    }
                }
            }
        }
        int best = 0;
        for (int i = 1; i <= n; i++) if (fv[i] < fv[best]) best = i;
        System.arraycopy(p[best], 0, out, 0, n);
        return fv[best];
    }

    /** cen + s * (x - cen). */
    private static double[] lin(double[] cen, double[] x, double s) {
        double[] r = new double[cen.length];
        for (int d = 0; d < r.length; d++) r[d] = cen[d] + s * (x[d] - cen[d]);
        return r;
    }
}
