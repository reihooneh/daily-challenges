package moatwise;

import java.util.ArrayList;
import java.util.List;
import java.util.SplittableRandom;
import java.util.stream.IntStream;

/**
 * Structural reliability: how likely the castle is to fall when the sand is not exactly what you
 * think it is.
 *
 * <p>The first-order reliability method (FORM) maps the uncertain inputs to independent standard
 * normals u, then finds the design point: the most likely combination that just brings the castle
 * down, i.e. the point on g(u) = 0 nearest the origin, by the Hasofer-Lind-Rackwitz-Fiessler
 * iteration (Hasofer and Lind 1974; Rackwitz and Fiessler 1978). Its distance is the reliability
 * index beta and P(fall) is about Phi(-beta). Because FORM linearises, the answer is then checked
 * by importance sampling centred on the design point (Melchers 1989), and on request by plain
 * Monte Carlo.
 */
public final class Reliability {
    /** An uncertain input: normal, or lognormal (always positive). */
    public record Var(String key, String label, boolean lognormal, double mean, double cov) {
        double sd() { return Math.abs(mean) * cov; }

        double toX(double u) {
            if (!lognormal) return mean + sd() * u;
            double z = Math.sqrt(Math.log(1 + cov * cov));
            double l = Math.log(mean) - z * z / 2;
            return Math.exp(l + z * u);
        }

        double dxdu(double u) {
            if (!lognormal) return sd();
            double z = Math.sqrt(Math.log(1 + cov * cov));
            return z * toX(u);
        }
    }

    /** g(x) &lt; 0 means failure. The gradient defaults to central differences. */
    public interface LimitState {
        double g(double[] x);

        default double[] gradient(double[] x, double gx) {
            double[] grad = new double[x.length];
            for (int i = 0; i < x.length; i++) {
                double h = 1e-4 * Math.max(1e-3, Math.abs(x[i]));
                double[] a = x.clone();
                double[] b = x.clone();
                a[i] += h;
                b[i] -= h;
                grad[i] = (g(a) - g(b)) / (2 * h);
            }
            return grad;
        }
    }

    public record Form(double beta, double pf, double[] u, double[] x, double[] alpha, int iterations,
                       boolean converged) {}

    public record Sampled(double pf, double stdError, int samples, int failures) {}

    private Reliability() {}

    public static Form form(List<Var> vars, LimitState ls) {
        int n = vars.size();
        double[] u = new double[n];
        double[] alpha = new double[n];
        double[] x = toX(vars, u);
        double gx = ls.g(x);
        double g0 = gx;
        boolean converged = false;
        int it;
        for (it = 1; it <= 40; it++) {
            double[] gradX = ls.gradient(x, gx);
            double[] gu = new double[n];
            double norm2 = 0;
            for (int i = 0; i < n; i++) {
                gu[i] = gradX[i] * vars.get(i).dxdu(u[i]);
                norm2 += gu[i] * gu[i];
            }
            if (!(norm2 > 1e-30)) break;
            double dot = 0;
            for (int i = 0; i < n; i++) dot += gu[i] * u[i];
            double[] next = new double[n];
            for (int i = 0; i < n; i++) next[i] = (dot - gx) / norm2 * gu[i];
            double norm = Math.sqrt(norm2);
            for (int i = 0; i < n; i++) alpha[i] = -gu[i] / norm;
            // Damped step: halve until |g| stops growing badly (a simple merit-function safeguard).
            double[] trial = next;
            double gt = ls.g(toX(vars, trial));
            for (int k = 0; k < 6 && Math.abs(gt) > Math.abs(gx) * 1.5 + 0.02 * Math.abs(g0); k++) {
                for (int i = 0; i < n; i++) trial[i] = (u[i] + trial[i]) / 2;
                gt = ls.g(toX(vars, trial));
            }
            double nOld = 0;
            double nNew = 0;
            for (int i = 0; i < n; i++) { nOld += u[i] * u[i]; nNew += trial[i] * trial[i]; }
            double move = Math.abs(Math.sqrt(nNew) - Math.sqrt(nOld)); // change in beta
            u = trial;
            x = toX(vars, u);
            gx = gt;
            // beta to about 0.05 is all a castle needs: its g carries a little noise from the circle search.
            if (move < 0.05 && Math.abs(gx) < 1e-2 * Math.max(1, Math.abs(g0))) { converged = true; break; }
        }
        double beta = 0;
        for (double v : u) beta += v * v;
        beta = Math.sqrt(beta) * (g0 >= 0 ? 1 : -1);
        return new Form(beta, phi(-beta), u, x, alpha, Math.min(it, 40), converged);
    }

    public static double[] toX(List<Var> vars, double[] u) {
        double[] x = new double[u.length];
        for (int i = 0; i < u.length; i++) x[i] = vars.get(i).toX(u[i]);
        return x;
    }

    /** Importance sampling with a unit-normal density centred on the design point. */
    public static Sampled importance(List<Var> vars, LimitState ls, double[] center, int samples, long seed) {
        int n = vars.size();
        SplittableRandom root = new SplittableRandom(seed);
        long[] seeds = new long[samples];
        for (int s = 0; s < samples; s++) seeds[s] = root.nextLong();
        double[] w = IntStream.range(0, samples).parallel().mapToDouble(s -> {
            SplittableRandom r = new SplittableRandom(seeds[s]);
            double[] v = new double[n];
            double logw = 0;
            for (int i = 0; i < n; i++) {
                v[i] = center[i] + r.nextGaussian();
                logw += -0.5 * v[i] * v[i] + 0.5 * (v[i] - center[i]) * (v[i] - center[i]);
            }
            return ls.g(toX(vars, v)) < 0 ? Math.exp(logw) : 0.0;
        }).toArray();
        return summarise(w);
    }

    /** Plain Monte Carlo: unbiased, but needs about 100 / P(fall) samples to say much. */
    public static Sampled monteCarlo(List<Var> vars, LimitState ls, int samples, long seed) {
        int n = vars.size();
        SplittableRandom root = new SplittableRandom(seed);
        long[] seeds = new long[samples];
        for (int s = 0; s < samples; s++) seeds[s] = root.nextLong();
        double[] w = IntStream.range(0, samples).parallel().mapToDouble(s -> {
            SplittableRandom r = new SplittableRandom(seeds[s]);
            double[] v = new double[n];
            for (int i = 0; i < n; i++) v[i] = r.nextGaussian();
            return ls.g(toX(vars, v)) < 0 ? 1.0 : 0.0;
        }).toArray();
        return summarise(w);
    }

    private static Sampled summarise(double[] w) {
        int n = w.length;
        double mean = 0;
        int fails = 0;
        for (double v : w) { mean += v; if (v > 0) fails++; }
        mean /= n;
        double var = 0;
        for (double v : w) var += (v - mean) * (v - mean);
        var /= Math.max(1, n - 1);
        return new Sampled(mean, Math.sqrt(var / n), n, fails);
    }

    /** Standard normal CDF via erfc (Numerical Recipes' Chebyshev fit, relative error below 1.2e-7). */
    public static double phi(double z) { return 0.5 * erfc(-z / Math.sqrt(2)); }

    static double erfc(double x) {
        double z = Math.abs(x);
        double t = 1 / (1 + 0.5 * z);
        double r = t * Math.exp(-z * z - 1.26551223 + t * (1.00002368 + t * (0.37409196 + t * (0.09678418
                + t * (-0.18628806 + t * (0.27886807 + t * (-1.13520398 + t * (1.48851587
                + t * (-0.82215223 + t * 0.17087277)))))))));
        return x >= 0 ? r : 2 - r;
    }

    /** The castle's uncertain inputs, taken from the castle file (those with a zero spread are fixed). */
    public static List<Var> castleVars(Config c) {
        List<Var> v = new ArrayList<>();
        add(v, c, "phi_deg", "friction angle", false, "cov_phi");
        add(v, c, "water", "water mixed in", true, "cov_water");
        add(v, c, "vg_alpha", "grain size (vG alpha)", true, "cov_alpha");
        add(v, c, "porosity", "packing (porosity)", false, "cov_porosity");
        add(v, c, "evap_mm_per_h", "sun and wind (evaporation)", true, "cov_evap");
        return v;
    }

    private static void add(List<Var> v, Config c, String key, String label, boolean log, String cov) {
        double cv = c.get(cov);
        double mean = c.get(key);
        if (cv > 0 && mean > 0) v.add(new Var(key, label, log, mean, cv));
    }

    /**
     * g = (lowest factor of safety over the castle's life) - 1. Its gradient uses the envelope
     * theorem: at the minimum, moving an input changes g only through the factor of safety of the
     * critical circle at the critical time, so those two are frozen and only the moisture re-run.
     */
    public static final class Castle implements LimitState {
        final Config base;
        final List<Var> vars;
        final Analysis.Fidelity fid;
        final double hours;
        private volatile Analysis.Point lastWorst;
        private volatile double[] lastX;

        public Castle(Config base, List<Var> vars, Analysis.Fidelity fid, double hours) {
            this.base = base;
            this.vars = vars;
            this.fid = fid;
            this.hours = hours;
        }

        Config at(double[] x) {
            Config c = base;
            for (int i = 0; i < x.length; i++) c = c.with(vars.get(i).key(), x[i]);
            double pmax = c.get("porosity") - 0.01;
            if (c.get("water") > pmax) c = c.with("water", pmax);
            return c;
        }

        @Override
        public double g(double[] x) {
            Analysis.Run run = Analysis.run(at(x), fid, Slope.Method.BISHOP, hours);
            Analysis.Point w = run.worst();
            lastWorst = w;
            lastX = x.clone();
            return Math.min(w.fs(), 10) - 1;
        }

        @Override
        public double[] gradient(double[] x, double gx) {
            Analysis.Point w = lastWorst;
            if (w == null || w.circle() == null || !java.util.Arrays.equals(x, lastX)) {
                g(x);
                w = lastWorst;
            }
            if (w.circle() == null) return LimitState.super.gradient(x, gx);
            double f0 = Analysis.factorOn(at(x), fid, w.circle(), w.hours());
            double[] grad = new double[x.length];
            for (int i = 0; i < x.length; i++) {
                double h = 1e-3 * Math.max(1e-3, Math.abs(x[i]));
                double[] a = x.clone();
                a[i] += h;
                grad[i] = (Analysis.factorOn(at(a), fid, w.circle(), w.hours()) - f0) / h;
            }
            return grad;
        }
    }
}
