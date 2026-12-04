package moatwise;

/**
 * Limit-equilibrium stability of a circular slip surface by the method of slices.
 *
 * <p>Bishop's simplified method (Bishop 1955) balances moments about the circle's centre and the
 * vertical forces on each slice; the factor of safety appears on both sides, so it is found by
 * fixed-point iteration. The ordinary method (Fellenius 1936) ignores interslice forces and is kept
 * as a cross-check: for a frictionless soil the two agree exactly.
 */
public final class Slope {
    public enum Method { BISHOP, FELLENIUS }

    /** A slip circle that enters and leaves the surface at xa and xb. */
    public record Circle(double xc, double yc, double r, double xa, double xb) {
        /** Height of the circle's lower arc at x. */
        double arc(double x) {
            double d = x - xc;
            return yc - Math.sqrt(Math.max(0, r * r - d * d));
        }
    }

    static final int SLICES = 40;
    static final double INVALID = Double.POSITIVE_INFINITY;

    private Slope() {}

    /**
     * The circle through the surface points at xa and xb whose centre sits t chord-lengths above
     * the chord's midpoint, along the chord's upward normal. Returns null when the lower arc between
     * the two points would not stay between them.
     */
    public static Circle fromChord(Ground g, double xa, double xb, double t) {
        if (!(xb > xa) || !(t >= 0) || !Double.isFinite(t)) return null;
        double ya = g.surface(xa);
        double yb = g.surface(xb);
        double dx = xb - xa;
        double dy = yb - ya;
        double len = Math.hypot(dx, dy);
        double nxv = -dy / len;
        double nyv = dx / len;
        double xc = (xa + xb) / 2 + t * len * nxv;
        double yc = (ya + yb) / 2 + t * len * nyv;
        if (yc < Math.max(ya, yb) - 1e-12) return null;
        double r = Math.hypot(xa - xc, ya - yc);
        return new Circle(xc, yc, r, xa, xb);
    }

    /** Thickest part of the sliding mass (m). */
    public static double thickness(Ground g, Circle c) {
        double best = 0;
        for (int s = 0; s < SLICES; s++) {
            double x = c.xa + (s + 0.5) * (c.xb - c.xa) / SLICES;
            best = Math.max(best, g.surface(x) - c.arc(x));
        }
        return best;
    }

    /** Factor of safety; infinity for a circle that is not a valid mechanism. */
    public static double factor(Ground g, Circle c, Method method, double minThickness) {
        if (c == null) return INVALID;
        int n = SLICES;
        double b = (c.xb - c.xa) / n;
        double[] w = new double[n];
        double[] sin = new double[n];
        double[] cos = new double[n];
        double[] coh = new double[n];
        double[] u = new double[n];
        boolean[] on = new boolean[n];
        double drive = 0;
        double thick = 0;
        for (int s = 0; s < n; s++) {
            double x = c.xa + (s + 0.5) * b;
            double top = g.surface(x);
            double base = c.arc(x);
            if (base < g.floor() - 1e-9) return INVALID;
            double hgt = top - base;
            if (hgt <= 0) continue;
            thick = Math.max(thick, hgt);
            on[s] = true;
            double weight;
            if (g.uniform()) {
                weight = g.gamma(x, base) * hgt;
            } else {
                final int k = 8;
                double acc = 0;
                for (int q = 0; q < k; q++) acc += g.gamma(x, base + (q + 0.5) * hgt / k);
                weight = acc / k * hgt;
            }
            weight += g.pond(x) * Soil.GAMMA_W;
            w[s] = weight * b;
            double sa = Math.max(-1, Math.min(1, (x - c.xc) / c.r));
            sin[s] = sa;
            cos[s] = Math.sqrt(1 - sa * sa);
            coh[s] = g.cohesion(x, base);
            u[s] = g.pore(x, base);
            drive += w[s] * sa;
        }
        if (thick < minThickness) return INVALID;
        if (Math.abs(drive) < 1e-12) return INVALID;
        if (drive < 0) { // the mass slides towards -x: mirror the angles
            for (int s = 0; s < n; s++) sin[s] = -sin[s];
            drive = -drive;
        }
        double tan = g.tanPhi();
        if (method == Method.FELLENIUS) {
            double resist = 0;
            for (int s = 0; s < n; s++) {
                if (!on[s] || cos[s] < 1e-9) continue;
                double l = b / cos[s];
                resist += coh[s] * l + Math.max(0, w[s] * cos[s] - u[s] * l) * tan;
            }
            return resist / drive;
        }
        double fs = 1.0;
        for (int it = 0; it < 200; it++) {
            double resist = 0;
            for (int s = 0; s < n; s++) {
                if (!on[s]) continue;
                double ma = cos[s] + sin[s] * tan / fs;
                ma = Math.max(ma, 0.2); // Whitman and Bailey (1967): keep m_alpha away from zero
                resist += (coh[s] * b + Math.max(0, w[s] - u[s] * b) * tan) / ma;
            }
            double next = resist / drive;
            if (Math.abs(next - fs) < 1e-9 * Math.max(1, fs)) return next;
            fs = next;
        }
        return fs;
    }
}
