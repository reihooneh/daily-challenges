package moatwise;

import java.util.Arrays;

/**
 * The castle's cross-section: the height of the sand surface y = S(x) as a polyline, with the beach
 * at y = 0. A vertical face is written as two points with the same x.
 */
public final class Profile {
    static final int MAX_POINTS = 64;
    final double[] xs;
    final double[] ys;

    public Profile(double[] xs, double[] ys) {
        if (xs.length != ys.length || xs.length < 2 || xs.length > MAX_POINTS) {
            throw new IllegalArgumentException("a profile needs 2 to " + MAX_POINTS + " points");
        }
        for (int i = 0; i < xs.length; i++) {
            if (!Double.isFinite(xs[i]) || !Double.isFinite(ys[i])) throw new IllegalArgumentException("profile point is not a number");
            if (ys[i] < -0.5 || ys[i] > 2.0) throw new IllegalArgumentException("profile heights must be -0.5 m (a moat) to 2 m");
            if (Math.abs(xs[i]) > 5.0) throw new IllegalArgumentException("profile x must be within 5 m");
            if (i > 0 && xs[i] < xs[i - 1]) throw new IllegalArgumentException("profile x must not decrease");
            if (i > 1 && xs[i] == xs[i - 1] && xs[i - 1] == xs[i - 2]) throw new IllegalArgumentException("three points share one x");
        }
        if (xs[xs.length - 1] - xs[0] < 0.05) throw new IllegalArgumentException("profile is narrower than 5 cm");
        this.xs = xs.clone();
        this.ys = ys.clone();
    }

    public double xmin() { return xs[0]; }
    public double xmax() { return xs[xs.length - 1]; }
    public double top() { return Arrays.stream(ys).max().orElse(0); }
    public double lowest() { return Arrays.stream(ys).min().orElse(0); }

    /** Surface height at x; on a vertical face the lower side is taken, so S is right-continuous. */
    public double surface(double x) {
        if (x <= xs[0]) return ys[0];
        if (x >= xs[xs.length - 1]) return ys[ys.length - 1];
        int lo = 0;
        int hi = xs.length - 1;
        while (hi - lo > 1) {
            int mid = (lo + hi) >>> 1;
            if (xs[mid] <= x) lo = mid; else hi = mid;
        }
        double w = xs[hi] - xs[lo];
        if (w <= 0) return ys[hi];
        double f = (x - xs[lo]) / w;
        return ys[lo] + f * (ys[hi] - ys[lo]);
    }

    /** Area of sand above the beach (moats not subtracted) (m^2 per metre of castle). */
    public double castleArea() {
        double a = 0;
        for (int i = 1; i < xs.length; i++) a += (xs[i] - xs[i - 1]) * (Math.max(0, ys[i]) + Math.max(0, ys[i - 1])) / 2;
        return a;
    }

    /** The same castle with every height multiplied by s. */
    public Profile scaled(double s) {
        double[] y = ys.clone();
        for (int i = 0; i < y.length; i++) if (y[i] > 0) y[i] *= s;
        return new Profile(xs, y);
    }
}
