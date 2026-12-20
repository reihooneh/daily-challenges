package throngcast;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;

/**
 * Stochastic ensemble Kalman filter with perturbed observations (Evensen 1994; Burgers, van Leeuwen and
 * Evensen 1998) on the augmented crowd state, with
 * <ul>
 *   <li>multiplicative inflation of the parameter anomalies (Anderson and Anderson 1999) so the unknown
 *       arrival multipliers, dwell times and route shares do not collapse;</li>
 *   <li>a background quality check that rejects a reading whose innovation is more than {@code gate}
 *       predicted standard deviations away (the "gross error check" of operational data assimilation);</li>
 *   <li>projection back onto the physical set (no negative people, no zone above jam density).</li>
 * </ul>
 */
final class Enkf {
    double inflation = 1.03;
    double gate = 5.0;

    /** What the filter did over a run. */
    static final class Run {
        double[] times;
        double[][] mean, lo, hi;   // [step][zone] density, 5 % and 95 % ensemble quantiles
        double[][] members;        // final ensemble [m][state]
        double endTime;
        int analyses, readingsUsed;
        final List<String> rejected = new ArrayList<>();
    }

    /** Observation operator: what a sensor would report for this member. */
    static double observe(Model m, double[] x, Venue.Sensor s) {
        return s.kind() == Venue.Kind.CAMERA ? x[m.oN + s.target()] : x[m.oC + s.target()];
    }

    /** Observation error variance: relative error plus a Poisson-like floor for counts. */
    static double obsVariance(Venue.Sensor s, double y) {
        double base = Math.max(y, 1);
        double rel = s.sd() * base;
        return rel * rel + (s.kind() == Venue.Kind.COUNTER ? base : 1);
    }

    /**
     * One analysis with the readings in {@code r}. Returns the number of readings used; rejected readings are
     * described in {@code rejected}.
     */
    int analyse(Model m, double[][] x, Counts.Report r, Rng rng, List<String> rejected) {
        int mem = x.length, n = m.n;
        // inflate parameter anomalies
        if (inflation != 1) {
            for (int j = m.oT; j < n; j++) {
                double mu = 0;
                for (double[] xm : x) mu += xm[j];
                mu /= mem;
                for (double[] xm : x) xm[j] = mu + inflation * (xm[j] - mu);
            }
        }
        List<Integer> use = new ArrayList<>();
        int p0 = r.sensor().length;
        double[][] yAll = new double[p0][mem];
        for (int i = 0; i < p0; i++) {
            Venue.Sensor s = m.v.sensors.get(r.sensor()[i]);
            double mu = 0, var = 0;
            for (int k = 0; k < mem; k++) { yAll[i][k] = observe(m, x[k], s); mu += yAll[i][k]; }
            mu /= mem;
            for (int k = 0; k < mem; k++) var += (yAll[i][k] - mu) * (yAll[i][k] - mu);
            var /= (mem - 1);
            double z = (r.value()[i] - mu) / Math.sqrt(var + obsVariance(s, r.value()[i]));
            if (Math.abs(z) > gate) {
                rejected.add(String.format(Locale.ROOT, "t=%.0fs %s reported %.0f, expected %.0f (%.1f sd): rejected",
                        r.time(), s.id(), r.value()[i], mu, z));
            } else use.add(i);
        }
        int p = use.size();
        if (p > 0) {
            double[][] y = new double[p][];
            double[] obs = new double[p], rr = new double[p], ym = new double[p];
            for (int a = 0; a < p; a++) {
                int i = use.get(a);
                y[a] = yAll[i];
                obs[a] = r.value()[i];
                rr[a] = obsVariance(m.v.sensors.get(r.sensor()[i]), obs[a]);
                for (int k = 0; k < mem; k++) ym[a] += y[a][k];
                ym[a] /= mem;
            }
            double[] xm = new double[n];
            for (double[] xk : x) for (int j = 0; j < n; j++) xm[j] += xk[j];
            for (int j = 0; j < n; j++) xm[j] /= mem;
            double[][] pyy = new double[p][p];
            double[][] pxy = new double[n][p];
            for (int k = 0; k < mem; k++) {
                for (int a = 0; a < p; a++) {
                    double da = y[a][k] - ym[a];
                    for (int b = 0; b <= a; b++) pyy[a][b] += da * (y[b][k] - ym[b]);
                    for (int j = 0; j < n; j++) pxy[j][a] += (x[k][j] - xm[j]) * da;
                }
            }
            for (int a = 0; a < p; a++) {
                for (int b = 0; b <= a; b++) { pyy[a][b] /= (mem - 1); pyy[b][a] = pyy[a][b]; }
                pyy[a][a] += rr[a];
                for (int j = 0; j < n; j++) pxy[j][a] /= (mem - 1);
            }
            double[][] l = Linalg.cholesky(pyy);
            for (int k = 0; k < mem; k++) {
                double[] d = new double[p];
                for (int a = 0; a < p; a++) d[a] = obs[a] + Math.sqrt(rr[a]) * rng.normal() - y[a][k];
                double[] w = Linalg.cholSolve(l, d);
                for (int j = 0; j < n; j++) {
                    double s = 0;
                    for (int a = 0; a < p; a++) s += pxy[j][a] * w[a];
                    x[k][j] += s;
                }
            }
        }
        for (double[] xk : x) m.project(xk);
        // counters restart counting after they report (whether or not the reading was used)
        for (int i = 0; i < p0; i++) {
            Venue.Sensor s = m.v.sensors.get(r.sensor()[i]);
            if (s.kind() == Venue.Kind.COUNTER) for (double[] xk : x) xk[m.oC + s.target()] = 0;
        }
        return p;
    }

    /** Runs the ensemble from the prior to {@code until}, assimilating reports on the way if asked. */
    Run run(Model m, List<Counts.Report> reports, int members, double until, long seed, boolean assimilate, Deadline dl) {
        if (members < 10 || members > 5000) throw new IllegalArgumentException("ensemble size must be 10..5000");
        Rng root = new Rng(seed);
        Rng[] streams = new Rng[members];
        double[][] x = new double[members][];
        for (int k = 0; k < members; k++) { streams[k] = root.split(); x[k] = m.prior(streams[k]); }
        Rng obsRng = root.split();
        int steps = (int) Math.round(until / m.dt);
        if (steps < 0 || steps > 50_000) throw new IllegalArgumentException("run length must be 0..50000 steps");
        Run run = new Run();
        run.times = new double[steps + 1];
        run.mean = new double[steps + 1][]; run.lo = new double[steps + 1][]; run.hi = new double[steps + 1][];
        int ri = 0;
        for (int s = 0; s <= steps; s++) {
            double t = s * m.dt;
            if (s > 0) for (int k = 0; k < members; k++) m.step(x[k], t - m.dt, null, streams[k]);
            while (ri < reports.size() && Math.round(reports.get(ri).time() / m.dt) <= s) {
                if (assimilate && Math.round(reports.get(ri).time() / m.dt) == s) {
                    run.readingsUsed += analyse(m, x, reports.get(ri), obsRng, run.rejected);
                    run.analyses++;
                } else if (!assimilate) {
                    for (int i = 0; i < reports.get(ri).sensor().length; i++) {
                        Venue.Sensor sn = m.v.sensors.get(reports.get(ri).sensor()[i]);
                        if (sn.kind() == Venue.Kind.COUNTER) for (double[] xk : x) xk[m.oC + sn.target()] = 0;
                    }
                }
                ri++;
            }
            run.times[s] = t;
            summarise(m, x, run, s);
            if (dl != null) dl.check();
        }
        run.members = x;
        run.endTime = steps * m.dt;
        return run;
    }

    static void summarise(Model m, double[][] x, Run run, int s) {
        int mem = x.length;
        run.mean[s] = new double[m.nz]; run.lo[s] = new double[m.nz]; run.hi[s] = new double[m.nz];
        double[] col = new double[mem];
        for (int z = 0; z < m.nz; z++) {
            double mu = 0;
            for (int k = 0; k < mem; k++) { col[k] = m.density(x[k], z); mu += col[k]; }
            Arrays.sort(col);
            run.mean[s][z] = mu / mem;
            run.lo[s][z] = Stats.quantileSorted(col, 0.05);
            run.hi[s][z] = Stats.quantileSorted(col, 0.95);
        }
    }
}
