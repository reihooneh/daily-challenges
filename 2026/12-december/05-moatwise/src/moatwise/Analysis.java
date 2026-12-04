package moatwise;

import java.util.ArrayList;
import java.util.List;

/** Couples the moisture solver to the slip-circle search: the castle's factor of safety through time. */
public final class Analysis {
    /** One checkpoint: time, tide, mean castle saturation, critical circle and its factor of safety. */
    public record Point(double hours, double tide, double saturation, double fs, Slope.Circle circle,
                        double[] theta) {}

    /** A whole run. collapseHours and belowTargetHours are NaN when the castle never got there. */
    public record Run(List<Point> points, Moisture field, Point worst, double collapseHours,
                      double belowTargetHours, double massError) {}

    /** How finely to work: the CLI uses NORMAL, inner loops of the optimiser and reliability use FAST. */
    public record Fidelity(double cellScale, double dtSeconds, double checkEveryHours, Search.Options search) {
        public static final Fidelity NORMAL = new Fidelity(1.0, 120, 0.5, Search.Options.NORMAL);
        public static final Fidelity FAST = new Fidelity(2.0, 180, 1.0, Search.Options.FAST);
    }

    private Analysis() {}

    public static Moisture field(Config c, double cellScale) {
        Soil soil = c.soil();
        double cell = Math.min(0.1, c.get("cell_m") * cellScale);
        return new Moisture(c.profile, soil, cell, c.get("depth_m"), c.get("water"), c::tide, c.get("evap_mm_per_h") / 1000 / 3600,
                c.get("evap_mm_per_h") * c.get("side_evap_ratio") / 1000 / 3600, true);
    }

    public static Ground ground(Config c, Moisture f, double level) {
        return new Ground.Moist(f, c.soil(), level);
    }

    public static Run run(Config c, Fidelity fid, Slope.Method method) {
        return run(c, fid, method, c.get("hours"));
    }

    public static Run run(Config c, Fidelity fid, Slope.Method method, double hours) {
        Moisture f = field(c, fid.cellScale());
        double minSlip = c.get("min_slip_m");
        double target = c.get("target_fs");
        List<Point> pts = new ArrayList<>();
        double w0 = f.totalWater();
        int checks = (int) Math.round(hours / fid.checkEveryHours());
        int sub = Math.max(1, (int) Math.ceil(fid.checkEveryHours() * 3600 / fid.dtSeconds()));
        double dt = fid.checkEveryHours() * 3600 / sub;
        Slope.Circle hint = null;
        double collapse = Double.NaN;
        double below = Double.NaN;
        Point worst = null;
        for (int k = 0; k <= checks; k++) {
            if (k > 0) for (int s = 0; s < sub; s++) f.step(dt);
            double level = c.tide(f.time);
            Search.Result r = Search.critical(ground(c, f, level), method, minSlip, fid.search(), hint);
            hint = r.circle();
            Point p = new Point(f.time / 3600, level, f.castleSaturation(), r.fs(), r.circle(), f.theta.clone());
            if (!pts.isEmpty()) {
                Point prev = pts.get(pts.size() - 1);
                if (Double.isNaN(collapse) && r.fs() < 1.0) collapse = cross(prev, p, 1.0);
                if (Double.isNaN(below) && r.fs() < target) below = cross(prev, p, target);
            } else {
                if (r.fs() < 1.0) collapse = 0;
                if (r.fs() < target) below = 0;
            }
            pts.add(p);
            if (worst == null || p.fs() < worst.fs()) worst = p;
        }
        double massError = Math.abs(f.totalWater() - w0 + f.evaporated - f.exchanged) / Math.max(1e-12, w0);
        return new Run(pts, f, worst, collapse, below, massError);
    }

    /** Factor of safety of one given circle at one checkpoint time (the moisture is re-run, the circle is not searched). */
    public static double factorOn(Config c, Fidelity fid, Slope.Circle circle, double hours) {
        Moisture f = field(c, fid.cellScale());
        int checks = (int) Math.round(hours / fid.checkEveryHours());
        int sub = Math.max(1, (int) Math.ceil(fid.checkEveryHours() * 3600 / fid.dtSeconds()));
        double dt = fid.checkEveryHours() * 3600 / sub;
        for (int k = 0; k < checks * sub; k++) f.step(dt);
        Ground g = ground(c, f, c.tide(f.time));
        double fs = Slope.factor(g, circle, Slope.Method.BISHOP, 0);
        return Double.isFinite(fs) ? Math.min(fs, 10) : 10;
    }

    /** Time at which the factor of safety crosses a level, by linear interpolation between checkpoints. */
    static double cross(Point a, Point b, double level) {
        if (a.fs() <= level) return a.hours();
        if (!Double.isFinite(a.fs())) return b.hours();
        double f = (a.fs() - level) / (a.fs() - b.fs());
        return a.hours() + f * (b.hours() - a.hours());
    }
}
