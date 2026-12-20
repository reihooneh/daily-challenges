package throngcast;

import java.util.ArrayList;
import java.util.List;

/**
 * Identical-twin experiments: draw a hidden "true" event from the prior (its own arrival multipliers,
 * dwell times and route shares), run it with random arrivals, and produce the sensor reports its sensors
 * would have sent, with realistic errors. The filter never sees the truth, only the reports; validation
 * then compares what the filter believed with what really happened.
 */
final class Twin {
    double[] trueState;           // state at the end of the observed window
    double[][] density;           // [step][zone] truth while observed
    double[] params;              // the hidden truth's full state at time 0
    final List<Counts.Report> reports = new ArrayList<>();
    double until;
    long noiseSeed;

    private Twin() { }

    /**
     * @param faultSensor index of a sensor that reports garbage (×4) from half-time on, or -1 for none
     */
    static Twin simulate(Model m, long seed, double until, double reportEvery, int faultSensor) {
        if (reportEvery < m.dt || reportEvery > 3600) throw new IllegalArgumentException("report interval must be step..3600 s");
        Twin tw = new Twin();
        Rng rng = new Rng(seed);
        Rng truthRng = rng.split(), obsRng = rng.split();
        tw.noiseSeed = rng.split().r.nextLong();
        double[] x = m.prior(truthRng);
        tw.params = x.clone();
        int steps = (int) Math.round(until / m.dt);
        int every = Math.max(1, (int) Math.round(reportEvery / m.dt));
        tw.density = new double[steps + 1][m.nz];
        for (int s = 0; s <= steps; s++) {
            if (s > 0) m.step(x, (s - 1) * m.dt, null, truthRng);
            for (int z = 0; z < m.nz; z++) tw.density[s][z] = m.density(x, z);
            if (s > 0 && s % every == 0 && !m.v.sensors.isEmpty()) {
                int ns = m.v.sensors.size();
                int[] id = new int[ns];
                double[] val = new double[ns];
                for (int i = 0; i < ns; i++) {
                    Venue.Sensor sn = m.v.sensors.get(i);
                    double truth = Enkf.observe(m, x, sn);
                    double y = sn.kind() == Venue.Kind.CAMERA
                            ? truth * Math.exp(sn.sd() * obsRng.normal() - 0.5 * sn.sd() * sn.sd())
                            : truth + Math.sqrt(Enkf.obsVariance(sn, truth)) * obsRng.normal();
                    if (i == faultSensor && s * 2 >= steps) y *= 4;
                    id[i] = i;
                    val[i] = Math.max(0, Math.rint(y));
                }
                tw.reports.add(new Counts.Report(s * m.dt, id, val));
                for (Venue.Sensor sn : m.v.sensors) if (sn.kind() == Venue.Kind.COUNTER) x[m.oC + sn.target()] = 0;
            }
        }
        tw.trueState = x;
        tw.until = steps * m.dt;
        return tw;
    }

    /** Continues the truth for {@code steps} more steps (same noise every call), optionally metered; returns peak density per zone. */
    double[] continuePeaks(Model m, int steps, double[][] meter) {
        double[] x = trueState.clone();
        Rng r = new Rng(noiseSeed);
        double[] peak = new double[m.nz];
        for (int z = 0; z < m.nz; z++) peak[z] = m.density(x, z);
        for (int s = 0; s < steps; s++) {
            m.step(x, until + s * m.dt, meter == null ? null : meter[s], r);
            for (int z = 0; z < m.nz; z++) peak[z] = Math.max(peak[z], m.density(x, z));
        }
        return peak;
    }
}
