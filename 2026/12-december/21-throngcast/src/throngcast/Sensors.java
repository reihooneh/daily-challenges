package throngcast;

import java.util.ArrayList;
import java.util.List;

/**
 * Where would one, two or three more sensors help most? Ensemble-based targeted observation
 * (Hamill and Snyder 2002; Ancell and Hakim 2007): for a candidate set of sensors with predicted readings h
 * and the quantity we care about z (the riskiest zone's peak density over the horizon), a linear-Gaussian
 * update would reduce the variance of z by cᵀ(C_hh + R)⁻¹c with c = cov(h, z), all read off the forecast
 * ensemble. Every subset up to size k is scored exactly (no greedy shortcut).
 */
final class Sensors {
    private Sensors() { }

    record Candidate(String label, Venue.Kind kind, int target, double sd) { }

    record Choice(List<Candidate> picks, double varianceReduction, double fraction) { }

    static List<Candidate> candidates(Venue v) {
        List<Candidate> c = new ArrayList<>();
        boolean[] counted = new boolean[v.nflows()], seen = new boolean[v.nz()];
        for (Venue.Sensor s : v.sensors) {
            if (s.kind() == Venue.Kind.COUNTER) counted[s.target()] = true; else seen[s.target()] = true;
        }
        for (int f = 0; f < v.nflows(); f++) if (!counted[f]) c.add(new Candidate("counter on " + v.flowName(f), Venue.Kind.COUNTER, f, 0.05));
        for (int z = 0; z < v.nz(); z++) if (!seen[z]) c.add(new Candidate("camera over " + v.zones.get(z).id(), Venue.Kind.CAMERA, z, 0.15));
        return c.size() > 60 ? c.subList(0, 60) : c;
    }

    /** Best subsets of size 1..k, each found by exhaustive search. */
    static List<Choice> best(Model m, double[][] ens, double t0, int window, int horizon, int zone, int k, long seed, Deadline dl) {
        if (k < 1 || k > 3) throw new IllegalArgumentException("can choose 1..3 new sensors");
        List<Candidate> cand = candidates(m.v);
        int mem = ens.length, nc = cand.size();
        double[][] h = new double[nc][mem];
        double[] z = new double[mem];
        Rng root = new Rng(seed);
        for (int i = 0; i < mem; i++) {
            double[] x = ens[i].clone();
            Rng r = root.split();
            for (int f = 0; f < m.nf; f++) x[m.oC + f] = 0;
            double peak = m.density(x, zone);
            for (int s = 0; s < horizon; s++) {
                m.step(x, t0 + s * m.dt, null, r);
                peak = Math.max(peak, m.density(x, zone));
                if (s + 1 == window) for (int c = 0; c < nc; c++) h[c][i] = observe(m, x, cand.get(c));
            }
            if (window > horizon) for (int c = 0; c < nc; c++) h[c][i] = observe(m, x, cand.get(c));
            z[i] = peak;
            if (dl != null) dl.check();
        }
        double zm = mean(z), vz = 0;
        for (double zi : z) vz += (zi - zm) * (zi - zm);
        vz /= (mem - 1);
        double[] hm = new double[nc];
        double[] cz = new double[nc];
        double[][] chh = new double[nc][nc];
        double[] rr = new double[nc];
        for (int a = 0; a < nc; a++) hm[a] = mean(h[a]);
        for (int a = 0; a < nc; a++) {
            for (int i = 0; i < mem; i++) cz[a] += (h[a][i] - hm[a]) * (z[i] - zm);
            cz[a] /= (mem - 1);
            for (int b = 0; b <= a; b++) {
                double s = 0;
                for (int i = 0; i < mem; i++) s += (h[a][i] - hm[a]) * (h[b][i] - hm[b]);
                chh[a][b] = chh[b][a] = s / (mem - 1);
            }
            Candidate c = cand.get(a);
            rr[a] = Enkf.obsVariance(new Venue.Sensor("x", c.kind(), c.target(), c.sd()), hm[a]);
        }
        List<Choice> out = new ArrayList<>();
        for (int size = 1; size <= Math.min(k, nc); size++) {
            int[] pick = new int[size];
            for (int i = 0; i < size; i++) pick[i] = i;
            double bestV = -1;
            int[] bestPick = null;
            while (true) {
                double vr = reduction(pick, cz, chh, rr);
                if (vr > bestV) { bestV = vr; bestPick = pick.clone(); }
                int i = size - 1;
                while (i >= 0 && pick[i] == nc - size + i) i--;
                if (i < 0) break;
                pick[i]++;
                for (int j = i + 1; j < size; j++) pick[j] = pick[j - 1] + 1;
            }
            List<Candidate> ps = new ArrayList<>();
            for (int i : bestPick) ps.add(cand.get(i));
            out.add(new Choice(ps, bestV, vz > 0 ? bestV / vz : 0));
        }
        return out;
    }

    /** cᵀ (C_hh + R)⁻¹ c for the chosen subset. */
    static double reduction(int[] pick, double[] cz, double[][] chh, double[] rr) {
        int p = pick.length;
        double[][] a = new double[p][p];
        double[] c = new double[p];
        for (int i = 0; i < p; i++) {
            c[i] = cz[pick[i]];
            for (int j = 0; j < p; j++) a[i][j] = chh[pick[i]][pick[j]];
            a[i][i] += rr[pick[i]];
        }
        double[] w = Linalg.cholSolve(Linalg.cholesky(a), c);
        double s = 0;
        for (int i = 0; i < p; i++) s += c[i] * w[i];
        return s;
    }

    private static double observe(Model m, double[] x, Candidate c) {
        return c.kind() == Venue.Kind.CAMERA ? x[m.oN + c.target()] : x[m.oC + c.target()];
    }

    private static double mean(double[] a) {
        double s = 0;
        for (double v : a) s += v;
        return s / a.length;
    }
}
