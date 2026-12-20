package throngcast;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Twin-experiment validation: many hidden "true" events, each watched only through its sensors.
 * The filter (EnKF) is compared against the same ensemble run without data (open loop, which is what a
 * plan made from the pre-event estimate amounts to), on nowcast error, interval coverage and CRPS; then the
 * forecast's crossing probabilities are scored by the Brier score against what the truth did next, and the
 * metering plan is applied to the truth itself.
 */
final class Validation {
    /** Aggregated metrics; each entry is {mean, standard error}. */
    static final class Summary {
        int runs, members, crossings;
        double[] rmseEnkf, rmseOpen, coverEnkf, coverOpen, crpsEnkf, crpsOpen;
        double[] thetaCover, brierEnkf, brierOpen, brierClim, peakCrpsEnkf, peakCrpsOpen;
        int meterRuns, overOpenTruth, overMeterTruth;
        double meterSeconds;
        final List<String> lines = new ArrayList<>();
    }

    private Validation() { }

    static Summary run(Venue v, int runs, int members, double until, int horizonSteps, boolean meter, long seed, Deadline dl) {
        if (runs < 2 || runs > 500) throw new IllegalArgumentException("validation runs must be 2..500");
        Model m = new Model(v);
        Enkf f = new Enkf();
        double[][] acc = new double[12][runs];
        Summary s = new Summary();
        s.runs = runs; s.members = members;
        int burn = (int) Math.round(600 / m.dt);
        double climHits = 0, climTotal = 0;
        List<double[]> brierPairs = new ArrayList<>();
        for (int r = 0; r < runs; r++) {
            Twin tw = Twin.simulate(m, seed + 7919L * r, until, 60, -1);
            Enkf.Run en = f.run(m, tw.reports, members, tw.until, seed + 104729L * r, true, dl);
            Enkf.Run op = f.run(m, tw.reports, members, tw.until, seed + 104729L * r, false, dl);
            double[] e = nowcast(m, en, tw, burn), o = nowcast(m, op, tw, burn);
            acc[0][r] = e[0]; acc[1][r] = o[0]; acc[2][r] = e[1]; acc[3][r] = o[1];
            acc[4][r] = endCrps(m, en.members, tw.trueState); acc[5][r] = endCrps(m, op.members, tw.trueState);
            int hit = 0;
            for (int g = 0; g < m.ng; g++) {
                double[] th = new double[members];
                for (int k = 0; k < members; k++) th[k] = en.members[k][m.oT + g];
                java.util.Arrays.sort(th);
                double t = tw.trueState[m.oT + g];
                if (t >= Stats.quantileSorted(th, 0.05) && t <= Stats.quantileSorted(th, 0.95)) hit++;
            }
            acc[6][r] = m.ng == 0 ? 1 : (double) hit / m.ng;
            double[] truthPeak = tw.continuePeaks(m, horizonSteps, null);
            Forecast fe = Forecast.run(m, en.members, tw.until, horizonSteps, null, seed + 31L * r, dl);
            Forecast fo = Forecast.run(m, op.members, tw.until, horizonSteps, null, seed + 31L * r, dl);
            double be = 0, bo = 0, ce = 0, co = 0;
            for (int z = 0; z < m.nz; z++) {
                double obs = truthPeak[z] > v.limit ? 1 : 0;
                be += sq(fe.pAny[z] - obs); bo += sq(fo.pAny[z] - obs);
                brierPairs.add(new double[]{z, obs});
                climHits += obs; climTotal++;
                if (obs > 0) s.crossings++;
                double[] pe = new double[members], po = new double[members];
                for (int k = 0; k < members; k++) { pe[k] = fe.peakDensity[k][z]; po[k] = fo.peakDensity[k][z]; }
                ce += Stats.crps(pe, truthPeak[z]); co += Stats.crps(po, truthPeak[z]);
            }
            acc[7][r] = be / m.nz; acc[8][r] = bo / m.nz; acc[10][r] = ce / m.nz; acc[11][r] = co / m.nz;
            if (meter && m.ng > 0) {
                long t0 = System.nanoTime();
                Meter.Plan p = Meter.plan(m, en.members, tw.until, horizonSteps, Math.max(1, (int) Math.round(300 / m.dt)), 0.1, seed + r, dl);
                s.meterSeconds += (System.nanoTime() - t0) / 1e9;
                double[] metered = tw.continuePeaks(m, horizonSteps, p.rate);
                boolean oo = false, mo = false;
                for (int z = 0; z < m.nz; z++) { oo |= truthPeak[z] > v.limit; mo |= metered[z] > v.limit; }
                s.meterRuns++;
                if (oo) s.overOpenTruth++;
                if (mo) s.overMeterTruth++;
            }
            if (dl != null) dl.check();
        }
        // climatological Brier: always forecast the base rate of crossings
        double base = climTotal > 0 ? climHits / climTotal : 0;
        double bc = 0;
        for (double[] pr : brierPairs) bc += sq(base - pr[1]);
        for (int r = 0; r < runs; r++) acc[9][r] = brierPairs.isEmpty() ? 0 : bc / brierPairs.size();
        s.rmseEnkf = ms(acc[0]); s.rmseOpen = ms(acc[1]); s.coverEnkf = ms(acc[2]); s.coverOpen = ms(acc[3]);
        s.crpsEnkf = ms(acc[4]); s.crpsOpen = ms(acc[5]); s.thetaCover = ms(acc[6]);
        s.brierEnkf = ms(acc[7]); s.brierOpen = ms(acc[8]); s.brierClim = ms(acc[9]);
        s.peakCrpsEnkf = ms(acc[10]); s.peakCrpsOpen = ms(acc[11]);
        return s;
    }

    /** {RMSE of the ensemble-mean density, coverage of the 90 % interval} after the burn-in. */
    static double[] nowcast(Model m, Enkf.Run run, Twin tw, int burn) {
        double se = 0;
        int n = 0, in = 0;
        for (int s = Math.min(burn, run.times.length - 1); s < run.times.length; s++)
            for (int z = 0; z < m.nz; z++) {
                double t = tw.density[s][z];
                se += sq(run.mean[s][z] - t);
                if (t >= run.lo[s][z] - 1e-9 && t <= run.hi[s][z] + 1e-9) in++;
                n++;
            }
        return new double[]{Math.sqrt(se / n), (double) in / n};
    }

    static double endCrps(Model m, double[][] ens, double[] truth) {
        double c = 0;
        double[] col = new double[ens.length];
        for (int z = 0; z < m.nz; z++) {
            for (int k = 0; k < ens.length; k++) col[k] = m.density(ens[k], z);
            c += Stats.crps(col, m.density(truth, z));
        }
        return c / m.nz;
    }

    static double sq(double a) { return a * a; }

    static double[] ms(double[] a) {
        double mu = 0;
        for (double x : a) mu += x;
        mu /= a.length;
        double v = 0;
        for (double x : a) v += (x - mu) * (x - mu);
        v /= Math.max(1, a.length - 1);
        return new double[]{mu, Math.sqrt(v / a.length)};
    }

    static String fmt(double[] a, String unit) { return String.format(Locale.ROOT, "%.3f ± %.3f%s", a[0], a[1], unit); }
}
