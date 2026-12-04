package moatwise;

import java.util.ArrayList;
import java.util.List;

/** Design helpers: the water to mix in, and how tall this castle can be built. */
public final class Design {
    private Design() {}

    /** One row of the water-mix table. */
    public record MixRow(double water, double suctionHead, double suctionStress, double cohesion,
                         double tallestWall) {}

    /**
     * The tallest vertical sand wall that stands (factor of safety 1) at a uniform water content,
     * found by bisection on the height with a slip-circle search at each step. Taylor's chart gives
     * 3.83 c / gamma for frictionless soil; friction adds to it.
     */
    public static double tallestWall(Soil soil, double theta, Search.Options opt) {
        double c = soil.cohesion(theta);
        if (c <= 0) return 0;
        double gamma = soil.unitWeight(theta);
        double lo = 0;
        double hi = 3.83 * c / gamma;
        while (wallFs(soil, theta, hi, opt) >= 1.0 && hi < 2.0) { lo = hi; hi *= 1.6; }
        if (hi >= 2.0 && wallFs(soil, theta, hi, opt) >= 1.0) return hi;
        for (int i = 0; i < 30 && hi - lo > 1e-4; i++) {
            double mid = (lo + hi) / 2;
            if (wallFs(soil, theta, mid, opt) >= 1.0) lo = mid; else hi = mid;
        }
        return lo;
    }

    static double wallFs(Soil soil, double theta, double height, Search.Options opt) {
        Profile p = new Profile(new double[]{-2.5 * height, 0, 0, 2.5 * height},
                new double[]{height, height, 0, 0});
        Ground g = new Ground.Uniform(p, soil.unitWeight(theta), soil.cohesion(theta), soil.tanPhi, -1e-6);
        return Search.critical(g, Slope.Method.BISHOP, 0, opt, null).fs();
    }

    public static List<MixRow> mixTable(Soil soil, int rows, Search.Options opt) {
        List<MixRow> out = new ArrayList<>();
        double lo = soil.thetaR + 0.01;
        double hi = soil.porosity - 0.005;
        for (int i = 0; i < rows; i++) {
            double t = lo + (hi - lo) * i / (rows - 1);
            double se = soil.se(t);
            out.add(new MixRow(t, soil.suctionHead(se), soil.suctionStress(t), soil.cohesion(t),
                    tallestWall(soil, t, opt)));
        }
        return out;
    }

    /** The result of optimising the water mixed into the castle. */
    public record Mix(double water, double minFs, double belowTargetHours, int runs) {}

    /**
     * The water content that keeps the castle's weakest moment strongest over its life, once the
     * sand has drained and dried. A coarse scan brackets the best value, then golden-section search
     * refines it (the curve is checked to be unimodal only on the scan grid, so the scan comes first).
     */
    public static Mix bestMix(Config c, Analysis.Fidelity fid) {
        double lo = c.get("theta_r") + 0.02;
        double hi = c.get("porosity") - 0.02;
        int n = 9;
        double[] ws = new double[n];
        double[] fs = new double[n];
        int runs = 0;
        int best = 0;
        for (int i = 0; i < n; i++) {
            ws[i] = lo + (hi - lo) * i / (n - 1);
            fs[i] = minFs(c, ws[i], fid);
            runs++;
            if (fs[i] > fs[best]) best = i;
        }
        double a = ws[Math.max(0, best - 1)];
        double b = ws[Math.min(n - 1, best + 1)];
        final double r = (Math.sqrt(5) - 1) / 2;
        double x1 = b - r * (b - a);
        double x2 = a + r * (b - a);
        double f1 = minFs(c, x1, fid);
        double f2 = minFs(c, x2, fid);
        runs += 2;
        for (int i = 0; i < 12 && b - a > 0.002; i++) {
            if (f1 > f2) { b = x2; x2 = x1; f2 = f1; x1 = b - r * (b - a); f1 = minFs(c, x1, fid); }
            else { a = x1; x1 = x2; f1 = f2; x2 = a + r * (b - a); f2 = minFs(c, x2, fid); }
            runs++;
        }
        double w = f1 > f2 ? x1 : x2;
        double bestFs = Math.max(f1, f2);
        if (fs[best] > bestFs) { w = ws[best]; bestFs = fs[best]; }
        Analysis.Run run = Analysis.run(c.with("water", w), fid, Slope.Method.BISHOP);
        return new Mix(w, bestFs, run.belowTargetHours(), runs + 1);
    }

    static double minFs(Config c, double water, Analysis.Fidelity fid) {
        double fs = Analysis.run(c.with("water", water), fid, Slope.Method.BISHOP).worst().fs();
        return Double.isFinite(fs) ? fs : 10;
    }

    /** How much the castle's heights can be scaled while keeping the target factor of safety throughout. */
    public record Height(double scale, double height, double minFs, int runs) {}

    public static Height tallest(Config c, Analysis.Fidelity fid) {
        double target = c.get("target_fs");
        double top = c.profile.top();
        if (top <= 0) throw new IllegalArgumentException("the profile has nothing above the beach to scale");
        double maxScale = Math.min(4.0, 1.9 / top);
        double lo = 0.05;
        double hi = maxScale;
        int runs = 0;
        double fsHi = minFsScaled(c, hi, fid);
        runs++;
        if (fsHi >= target) return new Height(hi, hi * top, fsHi, runs);
        double fsLo = minFsScaled(c, lo, fid);
        runs++;
        if (fsLo < target) return new Height(0, 0, fsLo, runs);
        for (int i = 0; i < 18 && hi - lo > 0.005; i++) {
            double mid = (lo + hi) / 2;
            double f = minFsScaled(c, mid, fid);
            runs++;
            if (f >= target) { lo = mid; fsLo = f; } else hi = mid;
        }
        return new Height(lo, lo * top, fsLo, runs);
    }

    static double minFsScaled(Config c, double s, Analysis.Fidelity fid) {
        double fs = Analysis.run(c.withProfile(c.profile.scaled(s)), fid, Slope.Method.BISHOP).worst().fs();
        return Double.isFinite(fs) ? fs : 10;
    }
}
