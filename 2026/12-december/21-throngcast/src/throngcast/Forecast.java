package throngcast;

import java.util.Arrays;

/**
 * Ensemble forecast from the analysed state: every member runs on with its own learned parameters and its
 * own random arrivals, so the spread covers both what we do not know and what has not happened yet.
 * Gives density quantiles, the probability each zone is above the limit at each time, the chance it
 * crosses at all within the horizon, and when.
 */
final class Forecast {
    double t0;
    double[] times;
    double[][] mean, lo, hi, pOver;   // [step][zone]
    double[][] queue;                 // [step][entrance] mean queue outside
    double[] pAny;                    // [zone] P(density > limit at some time in the horizon)
    double[] firstMedian;             // [zone] median first crossing time among members that cross (NaN if none)
    double[] peakP50, peakP90;        // [zone] peak density quantiles
    double[][] finalMembers;
    double[][] peakDensity;           // [member][zone]

    /**
     * @param meter optional admission-rate plan [step][entrance] in people/s (null = gates at capacity)
     */
    static Forecast run(Model m, double[][] ens, double t0, int steps, double[][] meter, long seed, Deadline dl) {
        if (steps < 1 || steps > 20_000) throw new IllegalArgumentException("horizon must be 1..20000 steps");
        int mem = ens.length;
        double limit = m.v.limit;
        Forecast f = new Forecast();
        f.t0 = t0;
        f.times = new double[steps + 1];
        f.mean = new double[steps + 1][m.nz]; f.lo = new double[steps + 1][m.nz]; f.hi = new double[steps + 1][m.nz];
        f.pOver = new double[steps + 1][m.nz]; f.queue = new double[steps + 1][m.ng];
        double[][] x = new double[mem][];
        Rng root = new Rng(seed);
        Rng[] r = new Rng[mem];
        for (int k = 0; k < mem; k++) { x[k] = ens[k].clone(); r[k] = root.split(); }
        double[][] first = new double[mem][m.nz];
        for (double[] a : first) Arrays.fill(a, Double.NaN);
        f.peakDensity = new double[mem][m.nz];
        double[] col = new double[mem];
        for (int s = 0; s <= steps; s++) {
            double t = t0 + s * m.dt;
            if (s > 0) for (int k = 0; k < mem; k++) m.step(x[k], t - m.dt, meter == null ? null : meter[s - 1], r[k]);
            f.times[s] = t;
            for (int z = 0; z < m.nz; z++) {
                double mu = 0;
                int over = 0;
                for (int k = 0; k < mem; k++) {
                    double d = m.density(x[k], z);
                    col[k] = d; mu += d;
                    if (d > limit) { over++; if (Double.isNaN(first[k][z])) first[k][z] = t; }
                    if (d > f.peakDensity[k][z]) f.peakDensity[k][z] = d;
                }
                Arrays.sort(col);
                f.mean[s][z] = mu / mem;
                f.lo[s][z] = Stats.quantileSorted(col, 0.05);
                f.hi[s][z] = Stats.quantileSorted(col, 0.95);
                f.pOver[s][z] = (double) over / mem;
            }
            for (int g = 0; g < m.ng; g++) {
                double q = 0;
                for (double[] xk : x) q += xk[m.oQ + g];
                f.queue[s][g] = q / mem;
            }
            if (dl != null) dl.check();
        }
        f.pAny = new double[m.nz]; f.firstMedian = new double[m.nz]; f.peakP50 = new double[m.nz]; f.peakP90 = new double[m.nz];
        for (int z = 0; z < m.nz; z++) {
            double[] ft = new double[mem];
            int c = 0;
            for (int k = 0; k < mem; k++) if (!Double.isNaN(first[k][z])) ft[c++] = first[k][z];
            f.pAny[z] = (double) c / mem;
            double[] fs = Arrays.copyOf(ft, c);
            Arrays.sort(fs);
            f.firstMedian[z] = c == 0 ? Double.NaN : Stats.quantileSorted(fs, 0.5);
            for (int k = 0; k < mem; k++) col[k] = f.peakDensity[k][z];
            Arrays.sort(col);
            f.peakP50[z] = Stats.quantileSorted(col, 0.5);
            f.peakP90[z] = Stats.quantileSorted(col, 0.9);
        }
        f.finalMembers = x;
        return f;
    }

    /** Index of the zone most likely to cross the limit (ties broken by the higher 90th-percentile peak). */
    int riskiestZone() {
        int best = 0;
        for (int z = 1; z < pAny.length; z++)
            if (pAny[z] > pAny[best] || (pAny[z] == pAny[best] && peakP90[z] > peakP90[best])) best = z;
        return best;
    }
}
