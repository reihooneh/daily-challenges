package throngcast;

/**
 * Pedestrian fundamental diagrams: how walking speed and flow depend on crowd density.
 *
 * <p>Weidmann (1993), "Transporttechnik der Fussgänger", ETH Zürich, Schriftenreihe IVT 90:
 * v(k) = v0 [1 - exp(-γ (1/k - 1/kmax))] with v0 = 1.34 m/s, γ = 1.913 p/m², kmax = 5.4 p/m².
 *
 * <p>SFPE hydraulic model (Gwynne and Rosenbaum, SFPE Handbook of Fire Protection Engineering, ch. 64; after
 * Nelson and Mowrer): S = k (1 - 0.266 D) for 0.54 ≤ D ≤ 3.8 p/m², specific flow Fs = S·D, with k = 1.40 for
 * level corridors and doorways.
 */
final class Diagram {
    static final double V0 = 1.34, GAMMA = 1.913, KMAX = 5.4;
    /** Critical density (argmax of the Weidmann flow) and the capacity it gives, found once by golden section. */
    static final double KCRIT, QMAX;
    static final double SFPE_K = 1.40, SFPE_A = 0.266;

    static {
        double a = 0.5, b = 4.5, g = (Math.sqrt(5) - 1) / 2;
        double c = b - g * (b - a), d = a + g * (b - a);
        for (int i = 0; i < 200; i++) {
            if (flow(c) > flow(d)) { b = d; d = c; c = b - g * (b - a); }
            else { a = c; c = d; d = a + g * (b - a); }
        }
        KCRIT = 0.5 * (a + b);
        QMAX = flow(KCRIT);
    }

    private Diagram() { }

    /** Weidmann walking speed (m/s) at density k (p/m²); 0 at or above kmax, v0 as k → 0. */
    static double speed(double k) {
        if (k >= KMAX) return 0;
        if (k <= 1e-9) return V0;
        return V0 * (1 - Math.exp(-GAMMA * (1 / k - 1 / KMAX)));
    }

    /** Weidmann specific flow q = k·v(k) in people per metre of width per second. */
    static double flow(double k) { return k <= 0 ? 0 : k * speed(k); }

    /**
     * CTM receiving function per metre of width: full capacity while the zone is below critical density,
     * then the congested branch of the diagram, falling to zero at kmax (Daganzo 1994; Hänseler et al. 2014).
     */
    static double supply(double k) { return k <= KCRIT ? QMAX : flow(k); }

    /** SFPE specific flow (p/s/m) at density D, clamped to the model's validity range. */
    static double sfpeFlow(double d) {
        double dd = Math.max(0, Math.min(d, 1 / SFPE_A));
        return SFPE_K * (1 - SFPE_A * dd) * dd;
    }

    /** SFPE maximum specific flow, at D = 1/(2a): k/(4a) ≈ 1.316 p/s/m for k = 1.40. */
    static double sfpeMaxFlow() { return SFPE_K / (4 * SFPE_A); }

    /**
     * Fruin (1971) level of service for queuing/standing areas. Fruin gives space per person:
     * A ≥ 1.2, B 0.9–1.2, C 0.65–0.9, D 0.28–0.65, E 0.19–0.28, F &lt; 0.19 m²/p; here as density 1/space.
     */
    static char fruinQueue(double k) {
        if (k <= 1 / 1.2) return 'A';
        if (k <= 1 / 0.9) return 'B';
        if (k <= 1 / 0.65) return 'C';
        if (k <= 1 / 0.28) return 'D';
        if (k <= 1 / 0.19) return 'E';
        return 'F';
    }
}
