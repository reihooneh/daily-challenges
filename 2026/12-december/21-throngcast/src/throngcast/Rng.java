package throngcast;

import java.util.SplittableRandom;

/** Seeded random numbers: normals, gammas (Marsaglia and Tsang 2000), Dirichlet draws and a Poisson-like count. */
final class Rng {
    final SplittableRandom r;

    Rng(long seed) { r = new SplittableRandom(seed); }
    private Rng(SplittableRandom r) { this.r = r; }

    /** An independent stream for member m, so results do not depend on the order members are processed. */
    Rng split() { return new Rng(r.split()); }

    double uniform() { return r.nextDouble(); }

    double normal() { return r.nextGaussian(); }

    /** Gamma(shape a, scale 1) by Marsaglia and Tsang, with the a &lt; 1 boost. */
    double gamma(double a) {
        if (!(a > 0)) throw new IllegalArgumentException("gamma shape must be positive");
        if (a < 1) return gamma(a + 1) * Math.pow(Math.max(uniform(), 1e-300), 1 / a);
        double d = a - 1.0 / 3, c = 1 / Math.sqrt(9 * d);
        while (true) {
            double x = normal(), v = 1 + c * x;
            if (v <= 0) continue;
            v = v * v * v;
            double u = uniform();
            if (u < 1 - 0.0331 * x * x * x * x) return d * v;
            if (Math.log(Math.max(u, 1e-300)) < 0.5 * x * x + d * (1 - v + Math.log(v))) return d * v;
        }
    }

    /** Dirichlet with concentration alpha (entries ≤ 0 stay exactly 0). */
    double[] dirichlet(double[] alpha) {
        double[] g = new double[alpha.length];
        double s = 0;
        for (int i = 0; i < alpha.length; i++) { g[i] = alpha[i] > 0 ? gamma(alpha[i]) : 0; s += g[i]; }
        if (s > 0) for (int i = 0; i < g.length; i++) g[i] /= s;
        return g;
    }

    /** A non-negative count with mean and variance mu: exact Poisson for small mu, normal approximation above. */
    double poisson(double mu) {
        if (mu <= 0) return 0;
        if (mu < 30) {
            double l = Math.exp(-mu), p = 1;
            int k = 0;
            do { k++; p *= uniform(); } while (p > l);
            return k - 1;
        }
        return Math.max(0, Math.rint(mu + Math.sqrt(mu) * normal()));
    }
}
