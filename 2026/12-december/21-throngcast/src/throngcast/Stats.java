package throngcast;

/** Scoring and interval statistics: quantiles, CRPS, Clopper-Pearson bounds and the scenario-approach bound. */
final class Stats {
    private Stats() { }

    /** Linear-interpolation quantile (Hyndman and Fan type 7) of an already sorted array. */
    static double quantileSorted(double[] s, double q) {
        if (s.length == 0) return Double.NaN;
        double h = (s.length - 1) * q;
        int i = (int) Math.floor(h);
        if (i >= s.length - 1) return s[s.length - 1];
        return s[i] + (h - i) * (s[i + 1] - s[i]);
    }

    /**
     * Continuous ranked probability score of an ensemble against an outcome, CRPS = E|X - y| - ½ E|X - X'|,
     * computed exactly in O(m log m) from the sorted ensemble (Gneiting and Raftery 2007).
     */
    static double crps(double[] ens, double y) {
        double[] s = ens.clone();
        java.util.Arrays.sort(s);
        int m = s.length;
        double a = 0, b = 0;
        for (int i = 0; i < m; i++) {
            a += Math.abs(s[i] - y);
            b += s[i] * (2.0 * (i + 1) - m - 1);
        }
        return a / m - b / ((double) m * m);
    }

    /** ln Γ(x) by Lanczos (g = 7, n = 9), accurate to ~1e-15 for x &gt; 0. */
    static double lnGamma(double x) {
        double[] c = {0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
            -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7};
        if (x < 0.5) return Math.log(Math.PI / Math.abs(Math.sin(Math.PI * x))) - lnGamma(1 - x);
        x -= 1;
        double a = c[0], t = x + 7.5;
        for (int i = 1; i < 9; i++) a += c[i] / (x + i);
        return 0.5 * Math.log(2 * Math.PI) + (x + 0.5) * Math.log(t) - t + Math.log(a);
    }

    /** Regularised incomplete beta I_x(a, b) by Lentz's continued fraction (Numerical Recipes 6.4). */
    static double betaInc(double a, double b, double x) {
        if (x <= 0) return 0;
        if (x >= 1) return 1;
        double lbt = lnGamma(a + b) - lnGamma(a) - lnGamma(b) + a * Math.log(x) + b * Math.log(1 - x);
        if (x < (a + 1) / (a + b + 2)) return Math.exp(lbt) * betaCf(a, b, x) / a;
        return 1 - Math.exp(lbt) * betaCf(b, a, 1 - x) / b;
    }

    private static double betaCf(double a, double b, double x) {
        double tiny = 1e-300, qab = a + b, qap = a + 1, qam = a - 1, c = 1, d = 1 - qab * x / qap;
        if (Math.abs(d) < tiny) d = tiny;
        d = 1 / d;
        double h = d;
        for (int m = 1; m <= 1000; m++) {
            int m2 = 2 * m;
            double aa = m * (b - m) * x / ((qam + m2) * (a + m2));
            d = 1 + aa * d; if (Math.abs(d) < tiny) d = tiny;
            c = 1 + aa / c; if (Math.abs(c) < tiny) c = tiny;
            d = 1 / d; h *= d * c;
            aa = -(a + m) * (qab + m) * x / ((a + m2) * (qap + m2));
            d = 1 + aa * d; if (Math.abs(d) < tiny) d = tiny;
            c = 1 + aa / c; if (Math.abs(c) < tiny) c = tiny;
            d = 1 / d;
            double del = d * c;
            h *= del;
            if (Math.abs(del - 1) < 1e-15) break;
        }
        return h;
    }

    /** Inverse of I_x(a, b) in x, by bisection (monotone, so 100 halvings reach machine precision). */
    static double betaInv(double p, double a, double b) {
        double lo = 0, hi = 1;
        for (int i = 0; i < 100; i++) {
            double mid = 0.5 * (lo + hi);
            if (betaInc(a, b, mid) < p) lo = mid; else hi = mid;
        }
        return 0.5 * (lo + hi);
    }

    /** One-sided Clopper-Pearson upper bound on a binomial proportion with k successes in n trials. */
    static double clopperPearsonUpper(int k, int n, double conf) {
        if (k >= n) return 1;
        return betaInv(conf, k + 1, n - k);
    }

    /** P(Binomial(n, p) ≤ k-1) = Σ_{i=0}^{k-1} C(n,i) p^i (1-p)^(n-i), each term in log space. */
    static double binomLowerTail(int n, int k, double p) {
        if (k <= 0) return 0;
        if (p <= 0) return 1;
        if (p >= 1) return k > n ? 1 : 0;
        double s = 0;
        for (int i = 0; i < Math.min(k, n + 1); i++) {
            double lt = lnGamma(n + 1.0) - lnGamma(i + 1.0) - lnGamma(n - i + 1.0) + i * Math.log(p) + (n - i) * Math.log1p(-p);
            s += Math.exp(lt);
        }
        return Math.min(1, s);
    }

    /**
     * Scenario approach (Campi and Garatti 2008, Theorem 1): with N scenarios and d decision variables the
     * scenario solution violates a fresh scenario with probability above ε with confidence at most
     * Σ_{i&lt;d} C(N,i) ε^i (1-ε)^(N-i). Returns the smallest ε for which that is ≤ β.
     */
    static double scenarioEpsilon(int scenarios, int d, double beta) {
        if (scenarios <= d) return 1;
        double lo = 0, hi = 1;
        for (int i = 0; i < 80; i++) {
            double mid = 0.5 * (lo + hi);
            if (binomLowerTail(scenarios, d, mid) <= beta) hi = mid; else lo = mid;
        }
        return hi;
    }
}
